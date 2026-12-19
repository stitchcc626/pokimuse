import AVFoundation
import CoreLocation
import Foundation
import Photos
import PokiCore
import Speech
import UIKit
import UserNotifications

// MARK: - Snapshot

/// Screen History's lock as the Permissions page reports it (HistoryLock.State, restated so the
/// catalog tests do not need LocalAuthentication).
enum PermissionsHistoryLock: Equatable, Sendable {
    case locked, unlocked, unavailable, deviceLocked
}

/// The local connection to this iPhone's developer services (LoopbackMonitor.State).
enum PermissionsLoopback: Equatable, Sendable {
    case working, checking, noAnswer, off
}

/// The relay as the Permissions page reports it (RelayStatus, without its error sentence).
enum PermissionsRelay: Equatable, Sendable {
    case notSet, off, connecting, online, offline
}

/// Everything the Permissions page shows, read from the app's existing state and the system's own
/// authorization APIs. This is a read-only snapshot: no approval rule, request or setting is copied.
struct PermissionsSnapshot: Equatable {
    // Poki's own controls (read from AppModel / HistoryCapture / HistoryLock).
    var approvalMode: ApprovalMode = .off
    var approvalLevel: ApprovalLevel = .everything
    var setupReady: Bool = false
    var automationOn: Bool = false
    var automationPaused: Bool = false
    var screenHistoryOn: Bool = false
    var screenHistoryLock: PermissionsHistoryLock = .locked
    // System permissions.
    var notifications: UNAuthorizationStatus = .notDetermined
    var microphone: AVAudioApplication.recordPermission = .undetermined
    var speech: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    var camera: AVAuthorizationStatus = .notDetermined
    var photosAdd: PHAuthorizationStatus = .notDetermined
    var photosLibrary: PHAuthorizationStatus = .notDetermined
    var location: CLAuthorizationStatus = .notDetermined
    var backgroundRefresh: UIBackgroundRefreshStatus = .available
    // Local network and connections, inferred from existing probes only.
    var localNetworkDenied: Bool = false
    var localNetworkConnected: Bool = false
    var loopback: PermissionsLoopback = .off
    var relay: PermissionsRelay = .notSet
}

// MARK: - Model

/// Which row an item is; the raw value is also its accessibility identifier suffix.
enum PermissionsItemID: String, CaseIterable, Equatable, Sendable {
    case approvals, automation, screenHistory
    case notifications, microphone, speechRecognition, camera, photosAdd, photosLibrary
    case localNetwork, loopback, relay
    case filesSandbox, backgroundRefresh, location
}

/// Where a row leads: an existing Poki settings page (`DetailsRoute`), the app's page in the
/// iPhone Settings app, its Notifications page, or nowhere (an explanation row).
enum PermissionAction: Equatable {
    case appRoute(DetailsRoute)
    case systemSettings
    case notificationSettings
    case none
}

/// How the status word is drawn. Access rows use ok/blocked/caution/neutral; Poki's own modes use mode.
enum PermissionTone: Equatable, Sendable {
    case ok, blocked, caution, neutral, mode
}

struct PermissionItem: Identifiable, Equatable {
    let id: PermissionsItemID
    let symbol: String
    let title: LocalizedStringResource
    let detail: String
    /// The four-word access state for system-permission rows; nil for mode and explanation rows.
    let access: PermissionsAccess?
    /// The trailing word. For access rows this is always `access.word`.
    let statusWord: String
    let tone: PermissionTone
    let action: PermissionAction
}

struct PermissionsSection: Identifiable, Equatable {
    let id: String
    let title: LocalizedStringResource
    let footer: LocalizedStringResource?
    let items: [PermissionItem]
}

// MARK: - Catalog

/// Builds the page from a snapshot. Only reports state: the wording points at the pages and
/// system settings where a permission is changed.
enum PermissionsCatalog {
    static func sections(for snapshot: PermissionsSnapshot) -> [PermissionsSection] {
        [
            PermissionsSection(
                id: "poki",
                title: "Poki’s Own Controls",
                footer: "These are Poki’s own settings. This page only reports them and links to where they are changed.",
                items: [approvals(snapshot), automation(snapshot), screenHistory(snapshot)]
            ),
            PermissionsSection(
                id: "system",
                title: "System Permissions",
                footer: "iOS owns these permissions. When one is off, allow it in the iPhone’s Settings.",
                items: [
                    notifications(snapshot), microphone(snapshot), speechRecognition(snapshot),
                    camera(snapshot), photosAdd(snapshot), photosLibrary(snapshot),
                ]
            ),
            PermissionsSection(
                id: "network",
                title: "Local Network & Connection",
                footer: "iOS has no API that reports Local Network access. Poki shows Not Authorized only when its Mac connection probe is refused, and Authorized when its local connection works.",
                items: [localNetwork(snapshot), loopback(snapshot), relay(snapshot)]
            ),
            PermissionsSection(
                id: "files",
                title: "Files & Background",
                footer: "Poki never records or sends your location. Files stay in the app container unless you share them.",
                items: [filesSandbox(), backgroundRefresh(snapshot), location(snapshot)]
            ),
        ]
    }

    // MARK: Poki's own controls

    static func approvals(_ s: PermissionsSnapshot) -> PermissionItem {
        PermissionItem(
            id: .approvals,
            symbol: "checkmark.shield",
            title: "Approvals",
            detail: AppLocalization.text(LocalizedStringResource("Sensitivity: \(s.approvalLevel.title). Sensitive steps follow Poki’s existing approval rules.")),
            access: nil,
            statusWord: s.approvalMode.title,
            tone: s.approvalMode == .off ? .caution : .mode,
            action: .appRoute(.approvals)
        )
    }

    static func automation(_ s: PermissionsSnapshot) -> PermissionItem {
        let word: String
        let tone: PermissionTone
        let detail: LocalizedStringResource
        if !s.setupReady {
            word = AppLocalization.text(LocalizedStringResource("Finish Setup"))
            tone = .caution
            detail = "Setup isn’t finished yet. Complete it before Poki can act on this iPhone."
        } else if s.automationOn && s.automationPaused {
            word = AppLocalization.text(LocalizedStringResource("Paused"))
            tone = .caution
            detail = "Poki is on but paused. Resume it in Setup when you’re ready."
        } else if s.automationOn {
            word = AppLocalization.text(LocalizedStringResource("On"))
            tone = .ok
            detail = "Poki may act on this iPhone through its local developer connection."
        } else {
            word = AppLocalization.text(LocalizedStringResource("Off"))
            tone = .neutral
            detail = "Poki is off. Turn it on in Setup to let agents use this iPhone."
        }
        return PermissionItem(
            id: .automation,
            symbol: "hand.tap",
            title: "Automation",
            detail: AppLocalization.text(detail),
            access: nil,
            statusWord: word,
            tone: tone,
            action: .appRoute(.connection)
        )
    }

    static func screenHistory(_ s: PermissionsSnapshot) -> PermissionItem {
        let detail: LocalizedStringResource
        if !s.screenHistoryOn {
            detail = "Off. Turn it on in Screen History settings."
        } else {
            switch s.screenHistoryLock {
            case .unlocked: detail = "On. Unlocked for this session."
            case .locked: detail = "On. Protected by Face ID, Touch ID or the passcode."
            case .unavailable: detail = "On. This iPhone has no Face ID, Touch ID or passcode, so Screen History has no lock."
            case .deviceLocked: detail = "On. The iPhone is locked; unlock it to open Screen History."
            }
        }
        return PermissionItem(
            id: .screenHistory,
            symbol: "clock.arrow.circlepath",
            title: "Screen History",
            detail: AppLocalization.text(detail),
            access: nil,
            statusWord: AppLocalization.text(LocalizedStringResource(stringLiteral: s.screenHistoryOn ? "On" : "Off")),
            tone: s.screenHistoryOn ? .ok : .neutral,
            // The existing gate: the destination asks for Face ID or the passcode when it is locked.
            action: .appRoute(.screenHistorySettings)
        )
    }

    // MARK: System permissions

    static func notifications(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.notifications(s.notifications)
        return PermissionItem(
            id: .notifications,
            symbol: "bell.badge",
            title: "Notifications",
            detail: join("Approvals, finished tasks and other Poki notices.", note: PermissionsStatus.notificationsNote(s.notifications)),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            action: .notificationSettings
        )
    }

    static func microphone(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.microphone(s.microphone)
        return PermissionItem(
            id: .microphone,
            symbol: "mic",
            title: "Microphone",
            detail: AppLocalization.text(LocalizedStringResource("Used for Voice conversations and dictation.")),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            action: .systemSettings
        )
    }

    static func speechRecognition(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.speech(s.speech)
        return PermissionItem(
            id: .speechRecognition,
            symbol: "waveform",
            title: "Speech Recognition",
            detail: AppLocalization.text(LocalizedStringResource("Used for dictation and for turning speech or app audio into text.")),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            action: .systemSettings
        )
    }

    static func camera(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.camera(s.camera)
        return PermissionItem(
            id: .camera,
            symbol: "camera",
            title: "Camera",
            detail: AppLocalization.text(LocalizedStringResource("Used to take photos you send and to scan the pairing code from Poki Setup.")),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            action: .systemSettings
        )
    }

    static func photosAdd(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.photos(s.photosAdd)
        return PermissionItem(
            id: .photosAdd,
            symbol: "photo.badge.plus",
            title: "Add to Photos",
            detail: join("Used to save pictures fetched from your paired Mac to Photos.", note: PermissionsStatus.photosNote(s.photosAdd)),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            action: .systemSettings
        )
    }

    static func photosLibrary(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.photos(s.photosLibrary)
        return PermissionItem(
            id: .photosLibrary,
            symbol: "photo.on.rectangle",
            title: "Photo Library",
            detail: join("Used to pick photos for a message attachment. The system photo picker may not ask for this, so it can stay Not Requested.", note: PermissionsStatus.photosNote(s.photosLibrary)),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            action: .systemSettings
        )
    }

    // MARK: Local network and connection

    static func localNetwork(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.localNetwork(denied: s.localNetworkDenied, connected: s.localNetworkConnected)
        return PermissionItem(
            id: .localNetwork,
            symbol: "network",
            title: "Local Network",
            detail: AppLocalization.text(LocalizedStringResource("Used to find and reach the voice bridge on your Mac. iOS has no API for its state, so Poki infers it from the Mac connection probe and the local connection.")),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            action: .appRoute(.mac)
        )
    }

    static func loopback(_ s: PermissionsSnapshot) -> PermissionItem {
        let word: String
        let tone: PermissionTone
        let detail: LocalizedStringResource
        switch s.loopback {
        case .working:
            word = AppLocalization.text(LocalizedStringResource("On"))
            tone = .ok
            detail = "The local connection is working. Poki can reach this iPhone’s developer services."
        case .checking:
            word = AppLocalization.text(LocalizedStringResource("Checking…"))
            tone = .neutral
            detail = "Checking the local connection."
        case .noAnswer:
            word = AppLocalization.text(LocalizedStringResource("No Answer"))
            tone = .blocked
            detail = "Nothing answered through the local connection. Open Setup to repair it."
        case .off:
            word = AppLocalization.text(LocalizedStringResource("Off"))
            tone = .neutral
            detail = "The local connection is off. Open Setup to turn it on."
        }
        return PermissionItem(
            id: .loopback,
            symbol: "arrow.triangle.2.circlepath",
            title: "Connection to This iPhone",
            detail: AppLocalization.text(detail),
            access: nil,
            statusWord: word,
            tone: tone,
            action: .appRoute(.connection)
        )
    }

    static func relay(_ s: PermissionsSnapshot) -> PermissionItem {
        let word: String
        let tone: PermissionTone
        let detail: LocalizedStringResource
        switch s.relay {
        case .notSet:
            word = AppLocalization.text(LocalizedStringResource("Not Set"))
            tone = .neutral
            detail = "No relay address is set. Outside agents cannot reach this iPhone yet."
        case .off:
            word = AppLocalization.text(LocalizedStringResource("Off"))
            tone = .neutral
            detail = "The relay is off. Outside agents cannot reach this iPhone."
        case .connecting:
            word = AppLocalization.text(LocalizedStringResource("Connecting"))
            tone = .neutral
            detail = "Connecting to your relay."
        case .online:
            word = AppLocalization.text(LocalizedStringResource("Online"))
            tone = .ok
            detail = "Outside agents can reach this iPhone through your relay."
        case .offline:
            word = AppLocalization.text(LocalizedStringResource("Offline"))
            tone = .blocked
            detail = "The relay is offline. Check the relay address and this iPhone’s connection."
        }
        return PermissionItem(
            id: .relay,
            symbol: "antenna.radiowaves.left.and.right",
            title: "Relay",
            detail: AppLocalization.text(detail),
            access: nil,
            statusWord: word,
            tone: tone,
            action: .appRoute(.agents)
        )
    }

    // MARK: Files and background

    static func filesSandbox() -> PermissionItem {
        PermissionItem(
            id: .filesSandbox,
            symbol: "folder",
            title: "Files & Sandbox",
            detail: AppLocalization.text(LocalizedStringResource("Poki keeps its files in its own app sandbox. Documents/PokiSetup exchanges setup files, files received from your Mac wait in the sandbox until shared, and pictures are saved through Add to Photos. The Files app can browse Documents.")),
            access: nil,
            statusWord: AppLocalization.text(LocalizedStringResource("Sandboxed")),
            tone: .neutral,
            action: .none
        )
    }

    static func backgroundRefresh(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.backgroundRefresh(s.backgroundRefresh)
        return PermissionItem(
            id: .backgroundRefresh,
            symbol: "arrow.clockwise",
            title: "Background App Refresh",
            detail: AppLocalization.text(LocalizedStringResource("iOS chooses when to wake Poki, no sooner than about 15 minutes apart. A wake lets Poki restart its background audio; without it, Poki relies on background audio and location.")),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            action: .systemSettings
        )
    }

    static func location(_ s: PermissionsSnapshot) -> PermissionItem {
        let access = PermissionsStatus.location(s.location)
        return PermissionItem(
            id: .location,
            symbol: "location",
            title: "Location",
            detail: join("Only keeps Poki running in the background. Poki never reads or sends your location.", note: PermissionsStatus.locationNote(s.location)),
            access: access,
            statusWord: access.word,
            tone: tone(for: access),
            // Before the first request, Setup is where Poki asks; afterwards only Settings can change it.
            action: s.location == .notDetermined ? .appRoute(.connection) : .systemSettings
        )
    }

    // MARK: Helpers

    static func tone(for access: PermissionsAccess) -> PermissionTone {
        switch access {
        case .authorized: .ok
        case .denied: .blocked
        case .restricted: .caution
        case .notRequested: .neutral
        }
    }

    /// The row's own sentence, plus the system's extra wording (limited, provisional, While Using) when it has one.
    private static func join(_ base: LocalizedStringResource, note: LocalizedStringResource?) -> String {
        let sentence = AppLocalization.text(base)
        guard let note else { return sentence }
        return sentence + " " + AppLocalization.text(note)
    }
}
