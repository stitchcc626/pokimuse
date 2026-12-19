import AVFoundation
import CoreLocation
import Photos
import Speech
import UIKit
import UserNotifications

/// The four access words the Permissions page uses for every system permission row:
/// Authorized, Not Authorized, Restricted (by iOS or device policy), Not Requested.
/// Raw framework statuses are mapped here, in one place, so the mapping can be unit tested.
enum PermissionsAccess: String, CaseIterable, Equatable, Sendable {
    case authorized
    case denied
    case restricted
    case notRequested

    var word: String {
        switch self {
        case .authorized: AppLocalization.text(LocalizedStringResource("Authorized"))
        case .denied: AppLocalization.text(LocalizedStringResource("Not Authorized"))
        case .restricted: AppLocalization.text(LocalizedStringResource("Restricted"))
        case .notRequested: AppLocalization.text(LocalizedStringResource("Not Requested"))
        }
    }
}

/// Pure mappings from the system's own status values to `PermissionsAccess`.
/// Nothing here asks for a permission or changes any state; the page only reads.
enum PermissionsStatus {
    // MARK: Notifications

    static func notifications(_ status: UNAuthorizationStatus) -> PermissionsAccess {
        switch status {
        case .notDetermined: .notRequested
        case .denied: .denied
        // Provisional and ephemeral notices are delivered: the app is allowed to notify.
        case .authorized, .provisional, .ephemeral: .authorized
        @unknown default: .restricted
        }
    }

    /// Extra wording for the delivery modes that are authorized but not the ordinary state.
    static func notificationsNote(_ status: UNAuthorizationStatus) -> LocalizedStringResource? {
        switch status {
        case .provisional: LocalizedStringResource("Provisional: delivered quietly to Notification Center.")
        case .ephemeral: LocalizedStringResource("Temporary authorization for this session.")
        default: nil
        }
    }

    // MARK: Microphone (AVAudioApplication)

    static func microphone(_ permission: AVAudioApplication.recordPermission) -> PermissionsAccess {
        switch permission {
        case .undetermined: .notRequested
        case .denied: .denied
        case .granted: .authorized
        @unknown default: .restricted
        }
    }

    // MARK: Speech recognition

    static func speech(_ status: SFSpeechRecognizerAuthorizationStatus) -> PermissionsAccess {
        switch status {
        case .notDetermined: .notRequested
        case .denied: .denied
        case .restricted: .restricted
        case .authorized: .authorized
        @unknown default: .restricted
        }
    }

    // MARK: Camera

    static func camera(_ status: AVAuthorizationStatus) -> PermissionsAccess {
        switch status {
        case .notDetermined: .notRequested
        case .denied: .denied
        case .restricted: .restricted
        case .authorized: .authorized
        @unknown default: .restricted
        }
    }

    // MARK: Photos (add-only and library)

    static func photos(_ status: PHAuthorizationStatus) -> PermissionsAccess {
        switch status {
        case .notDetermined: .notRequested
        case .denied: .denied
        case .restricted: .restricted
        // Limited access grants the selected photos, so the app is authorized; the note says it is limited.
        case .authorized, .limited: .authorized
        @unknown default: .restricted
        }
    }

    static func photosNote(_ status: PHAuthorizationStatus) -> LocalizedStringResource? {
        status == .limited ? LocalizedStringResource("Limited: only the photos you selected are available.") : nil
    }

    // MARK: Location (background keeper only)

    static func location(_ status: CLAuthorizationStatus) -> PermissionsAccess {
        switch status {
        case .notDetermined: .notRequested
        case .denied: .denied
        case .restricted: .restricted
        case .authorizedWhenInUse, .authorizedAlways: .authorized
        @unknown default: .restricted
        }
    }

    static func locationNote(_ status: CLAuthorizationStatus) -> LocalizedStringResource? {
        status == .authorizedWhenInUse
            ? LocalizedStringResource("While Using only. Always Allow lets Poki stay connected in the background without the blue location indicator.")
            : nil
    }

    // MARK: Background App Refresh

    static func backgroundRefresh(_ status: UIBackgroundRefreshStatus) -> PermissionsAccess {
        switch status {
        case .available: .authorized
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .restricted
        }
    }

    // MARK: Local network

    /// iOS offers no API that reads Local Network access. Poki only has the signals it already
    /// collects: a refused Mac connection probe means denied; a working local connection or a
    /// successful Mac probe means allowed. With neither signal the permission is not known to be
    /// granted, so it reads as not requested rather than claiming a state.
    static func localNetwork(denied: Bool, connected: Bool) -> PermissionsAccess {
        if denied { return .denied }
        if connected { return .authorized }
        return .notRequested
    }
}
