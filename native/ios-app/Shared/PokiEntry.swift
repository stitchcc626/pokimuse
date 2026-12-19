import AppIntents
import Foundation
import Observation

// App Intents strings live in the Entry table, written below as `table: nil ?? "Entry"`. The `??`
// keeps the argument a runtime value in swiftc's const-values output: x86sim 0.15.0's App Intents
// metadata extractor safely ignores a runtime `table:` argument, while a literal `table: "Entry"`
// makes it refuse the intent and the build skip Metadata.appintents (App Shortcuts then do not
// register). At runtime `nil ?? "Entry"` is the same table as `table: "Entry"`.

/// What a system entry asked Poki to show. The intent only records it; RootView takes it when its
/// scene is up, so a cold launch, Poki in the background and Poki in front all go the same way.
@MainActor
@Observable
final class PokiEntry {
    enum Request: Equatable { case talk, show, recoverTalk(UUID) }

    static let shared = PokiEntry()
    private(set) var pending: Request?
    @ObservationIgnored private var deadline = ContinuousClock.now
    @ObservationIgnored private var recovery: UUID?
    var awaitingTalkRecovery: Bool { recovery != nil && .now < deadline }

    func ask(_ request: Request) {
        recovery = nil
        deadline = .now + .seconds(15)
        pending = request
    }

    /// The scene may become active while the system is still asking the user. Only publish a
    /// microphone request on success, without extending its lifetime by the time spent waiting.
    func requestTalkRecovery(open: @MainActor () async throws -> Void) async throws {
        let id = UUID()
        recovery = id
        deadline = .now + .seconds(15)
        pending = nil
        do {
            try Task.checkCancellation()
            try await open()
            try Task.checkCancellation()
        } catch {
            if recovery == id { recovery = nil }
            throw error
        }
        guard recovery == id else { return }
        pending = .recoverTalk(id)
    }

    @discardableResult
    func cancelTalkRecovery() -> Bool {
        let cancelled = recovery != nil && .now < deadline
        recovery = nil
        if case .recoverTalk = pending { pending = nil }
        return cancelled
    }

    /// A previous conversation may still be closing when the scene takes the request.
    func claimTalkRecovery(_ id: UUID) -> Bool {
        guard recovery == id else { return false }
        recovery = nil
        return .now < deadline
    }

    /// A Talk request that waited more than a few seconds only shows the chat: the microphone starts
    /// on a press, never later on its own.
    func take() -> Request? {
        defer { pending = nil }
        if let pending, pending != .show, .now >= deadline {
            recovery = nil
            return .show
        }
        return pending
    }
}

/// Keep the existing shortcut identifier when the control and Siri use the same voice action.
/// LiveActivityIntent runs in the app. Only the app target can continue in the foreground on iOS 18.
struct TalkHereIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title = LocalizedStringResource("Poki Voice", table: nil ?? "Entry")
    static let description = IntentDescription(
        LocalizedStringResource("Talk with Poki in the current app. Poki opens if needed. Run again to end the talk or send unconfirmed speech as text if the connection failed.", table: nil ?? "Entry"),
        searchKeywords: [LocalizedStringResource("Talk", table: nil ?? "Entry"), LocalizedStringResource("Microphone", table: nil ?? "Entry")]
    )
    static let isDiscoverable = true
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    init() {}

    #if !POKI_APP
    func perform() async throws -> some IntentResult { .result() }
    #endif
}

/// Keep saved shortcuts that reference the former foreground action working without offering a
/// second action in the picker. The app opens before this intent runs.
struct TalkToPokiIntent: DeprecatedAppIntent {
    static let title = LocalizedStringResource("Poki Voice", table: nil ?? "Entry")
    static let deprecation = IntentDeprecation(replacedBy: TalkHereIntent.self)
    static let isDiscoverable = false
    static let openAppWhenRun = true
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        PokiEntry.shared.ask(.talk)
        return .result()
    }
}

// The app-only App Intent conformances live in this file (guarded by POKI_APP, which the widget
// target does not define) so swiftc's const-values output for TalkHereIntent is written by one
// file only: an extension in a separate file emits a second, property-less Poki.TalkHereIntent
// entry that x86sim's App Intents metadata processor refuses.
#if POKI_APP
import AppIntents
import AVFAudio
import UIKit

extension TalkHereIntent: ForegroundContinuableIntent {
    @MainActor
    func perform() async throws -> some IntentResult {
        let keeper = AskPoki.app?.background
        keeper?.beginRecordingIntent()
        defer { keeper?.endRecordingIntent() }
        try Task.checkCancellation()
        if PokiEntry.shared.cancelTalkRecovery() {
            AppLog.shared.add("voice", "Poki Voice: repeat cancelled foreground retry")
            return .result()
        }
        guard let app = AskPoki.app, let chat = AskPoki.chat else {
            return try await openPoki(LocalizedStringResource("Poki wasn’t ready. Try again in a moment.", table: nil ?? "Entry"))
        }
        if chat.running || ChatModel.delegatedBusy != nil || AskPoki.liveSessionID != nil {
            return try await openPoki(LocalizedStringResource("Poki is doing a task. Here it is.", table: nil ?? "Entry"), request: .show)
        }
        if app.voice.finishOpeningDictation() { return .result() }
        if app.voice.isOn {
            AppLog.shared.add("voice", "Poki Voice ended the talk")
            app.stopTalkByOwner()
            return .result()
        }
        if let why = Self.whyPokiOpens(app) { return try await openPoki(why) }
        VoiceOpeningFeedback.vibrate()
        AppLog.shared.add("voice", "Poki Voice: starting with Live Activity")
        app.prepareForTask()
        let outcome = await app.talkHere(presentSpeechPermission: presentSpeechPermission)
        switch outcome {
        case .liveActivityUnavailable, .microphoneUnavailable:
            let reason = outcome == .microphoneUnavailable ? "microphone" : "activity"
            AppLog.shared.add("voice", "Poki Voice: requesting foreground recovery (\(reason))")
            return try await recoverInForeground(captureFailure: outcome == .microphoneUnavailable ? app.voice.fastVoiceCaptureFailure : nil)
        case .lost(let why):
            throw TalkHereError(why: why)
        case .superseded, .ended, .started:
            return .result()
        }
    }

    @MainActor
    private func recoverInForeground(captureFailure: String?) async throws -> IntentResultContainer<Never, Never, Never, Never> {
        do {
            try await PokiEntry.shared.requestTalkRecovery {
                if UIApplication.shared.applicationState == .active { return }
                if #available(iOS 26.0, *) {
                    let mode = systemContext.currentMode
                    if mode == .foreground { return }
                    guard mode.canContinueInForeground else {
                        AppLog.shared.add("voice", "Poki Voice: foreground unavailable")
                        if let captureFailure { throw TalkHereError(why: captureFailure) }
                        throw CancellationError()
                    }
                    try await continueInForeground(alwaysConfirm: false)
                } else {
                    try await requestToContinueInForeground(continuation: {})
                }
            }
            if case .recoverTalk = PokiEntry.shared.pending {
                AppLog.shared.add("voice", "Poki Voice: waiting for active scene")
            } else {
                AppLog.shared.add("voice", "Poki Voice: recovery superseded")
            }
        } catch is CancellationError {
            AppLog.shared.add("voice", "Poki Voice: foreground continuation cancelled")
        } catch {
            AppLog.shared.add("voice", "Poki Voice: foreground continuation failed code=\((error as NSError).code)")
            if let captureFailure { throw TalkHereError(why: captureFailure) }
        }
        return .result()
    }

    @MainActor
    private func presentSpeechPermission(_ request: @MainActor () async -> Bool) async -> Bool {
        if UIApplication.shared.applicationState == .active { return await request() }
        let dialog = IntentDialog(LocalizedStringResource("Open Poki to allow on-device speech recognition for when voice can’t connect.", table: nil ?? "Entry"))
        do {
            if #available(iOS 26.0, *) {
                let mode = systemContext.currentMode
                if mode != .foreground {
                    guard mode.canContinueInForeground else { return false }
                    try await continueInForeground(dialog, alwaysConfirm: false)
                }
                return await request()
            }
            return try await requestToContinueInForeground(dialog, continuation: request)
        } catch {
            return false
        }
    }

    /// Why the talk has to start in Poki instead, in the words the shortcut shows; nil when it can start here.
    @MainActor
    private static func whyPokiOpens(_ app: AppModel) -> LocalizedStringResource? {
        if FirstRun.isDue() || app.pairingUnderWay { return LocalizedStringResource("Finish setting up Poki first.", table: nil ?? "Entry") }
        if !app.voice.canTalkLive { return LocalizedStringResource("Set up Poki’s voice first.", table: nil ?? "Entry") }
        if AVAudioApplication.shared.recordPermission != .granted { return LocalizedStringResource("Allow Poki to use the microphone first.", table: nil ?? "Entry") }
        return nil
    }

    @MainActor
    private func openPoki(_ words: LocalizedStringResource, request: PokiEntry.Request = .talk) async throws -> IntentResultContainer<Never, Never, Never, Never> {
        if UIApplication.shared.applicationState != .active {
            if #available(iOS 26.0, *) {
                if systemContext.currentMode != .foreground {
                    try await continueInForeground(IntentDialog(words), alwaysConfirm: false)
                }
            } else {
                try await requestToContinueInForeground(IntentDialog(words), continuation: {})
            }
        }
        try Task.checkCancellation()
        // Fast Voice explains a denied microphone in its normal start path.
        let denied = AVAudioApplication.shared.recordPermission == .denied
        let showOnly = denied && AskPoki.app?.voice.fastVoiceEnabled != true
        PokiEntry.shared.ask(showOnly ? .show : request)
        return .result()
    }
}

/// The talk could not connect: the shortcut says why, in the talk's own words.
private struct TalkHereError: LocalizedError {
    let why: String
    var errorDescription: String? { why }
}

#if POKI_SIRI_TOOLS
// A tool for Siri AI. This is what @AppIntent(.tool) adds, written out: the macro needs iOS 27.3,
// and Poki runs from iOS 18, so only the conformance is limited to 27.3 and the intent stays
// available (with its App Shortcut and control) on earlier versions.
@available(iOS 27.3, *)
extension TalkHereIntent: ToolIntent {}
#endif

#endif
