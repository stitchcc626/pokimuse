import SwiftUI

/// Retained for source compatibility with existing tests; the Signing page no longer offers app
/// updates, and built-in update checks are disabled.
enum UpdateStep: Equatable {
    /// One tap downloads it, signs it and installs it.
    case download
    /// A signed copy of it is ready.
    case install
    /// No Apple Account: sign in here, or install it with Poki Setup on a Mac.
    case signIn

    init?(updateAvailable: Bool, copyReady: Bool, signedIn: Bool) {
        guard updateAvailable else { return nil }
        self = copyReady ? .install : signedIn ? .download : .signIn
    }
}

/// Retained for source compatibility with existing tests; no user-facing surface shows this
/// warning anymore.
struct ExpiryWarning {
    let expiry: Date

    init?(expiry: Date?, now: Date = .now) {
        guard let expiry, expiry.timeIntervalSince(now) <= SelfSigner.warnWithDaysLeft * 86_400 else { return nil }
        self.expiry = expiry
    }

    var message: String {
        let when = expiry.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLocalization.locale))
        return AppLocalization.text(LocalizedStringResource("Poki stops opening after \(when). Connect this iPhone to your Mac and ask your agent to renew it."))
    }
}

extension EnvironmentValues {
    @Entry var pokiDetailsOpen = false
}
