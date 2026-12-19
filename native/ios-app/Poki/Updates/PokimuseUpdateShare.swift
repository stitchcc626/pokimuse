import UIKit

/// Opens the system share sheet for a stored IPA, so the user can hand the old or new package to
/// 全能签 (or another signer) to re-sign and install. It only shares the file: no signing key,
/// account or app data is touched, and the app never installs the package itself.
@MainActor
enum PokimuseUpdateShare {
    /// Returns nil when the sheet was presented, or a user-facing reason when it could not be.
    @discardableResult
    static func present(fileURL: URL) -> String? {
        let url = fileURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return "安装包文件不存在，可能已被删除。"
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive && $0.keyWindow != nil }?.keyWindow
            ?? scenes.flatMap(\.windows).first { $0.isKeyWindow }
        guard var presenter = window?.rootViewController else {
            return "请先将应用切回前台，再打开分享面板。"
        }
        while let next = presenter.presentedViewController { presenter = next }
        guard !(presenter is UIActivityViewController), !(presenter is UIAlertController),
              !presenter.isBeingDismissed, !presenter.isBeingPresented,
              presenter.viewIfLoaded?.window != nil else {
            return "请先关闭当前弹窗，再打开分享面板。"
        }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        presenter.present(sheet, animated: true)
        return nil
    }
}
