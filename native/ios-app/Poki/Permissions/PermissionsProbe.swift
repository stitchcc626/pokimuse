import AVFoundation
import Photos
import Speech
import UIKit
import UserNotifications

/// Reads the current permissions and connection state for the Permissions page. It only reads:
/// nothing here requests a permission, changes an approval mode or edits a setting.
@MainActor
enum PermissionsProbe {
    static func snapshot(
        model: AppModel,
        lock: HistoryLock = .shared,
        capture: HistoryCapture = .shared
    ) async -> PermissionsSnapshot {
        // The notification state is the one system status that is asynchronous.
        let notices = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus

        var snapshot = PermissionsSnapshot()
        snapshot.approvalMode = model.approvalMode
        snapshot.approvalLevel = model.classifierLevel
        snapshot.setupReady = model.setupReadyForUse
        snapshot.automationOn = model.sessionOn
        snapshot.automationPaused = model.sessionOn && model.ownerPaused
        snapshot.screenHistoryOn = capture.enabled
        snapshot.screenHistoryLock = switch lock.state {
        case .locked: .locked
        case .unlocked: .unlocked
        case .unavailable: .unavailable
        case .deviceLocked: .deviceLocked
        }
        snapshot.notifications = notices
        snapshot.microphone = AVAudioApplication.shared.recordPermission
        snapshot.speech = SFSpeechRecognizer.authorizationStatus()
        snapshot.camera = AVCaptureDevice.authorizationStatus(for: .video)
        snapshot.photosAdd = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        snapshot.photosLibrary = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        snapshot.location = model.background.authorization
        snapshot.backgroundRefresh = UIApplication.shared.backgroundRefreshStatus
        // Local Network has no readable status; use the existing Mac probe and local connection only.
        snapshot.localNetworkDenied = model.voice.macForward.probeState.localNetworkDenied
        snapshot.localNetworkConnected = model.voice.macForward.probeState.localNetworkConnected || model.loopback.isWorking
        snapshot.loopback = switch model.loopback.state {
        case .working: .working
        case .checking: .checking
        case .noAnswer: .noAnswer
        case .off: .off
        }
        snapshot.relay = relay(model)
        return snapshot
    }

    private static func relay(_ model: AppModel) -> PermissionsRelay {
        guard model.relayAddress != nil else { return .notSet }
        guard model.relayEnabled else { return .off }
        switch model.relayStatus {
        case .off: return .off
        case .connecting: return .connecting
        case .ready: return .online
        case .offline: return .offline
        }
    }
}

private extension MacForwardProbeState {
    /// The last Mac probe was answered with iOS refusing local network access.
    var localNetworkDenied: Bool {
        if case .finished(let result) = self, case .failed(.localNetworkDenied) = result.outcome { return true }
        return false
    }

    /// The last Mac probe reached the Mac, so local network access is working.
    var localNetworkConnected: Bool {
        if case .finished(let result) = self, case .connected = result.outcome { return true }
        return false
    }
}
