// FilePreview.swift — pokimuse
// Bounded text/image previews shared by the app file browser and the sandbox browser.
// The caller must pass a URL that has already been canonicalized and confined.
import Foundation

enum FilePreviewContent: Equatable {
    case text(String, truncated: Bool)
    case image(Data)
    case unsupported(String)
}

enum FilePreviewReader {
    static let defaultMaxTextBytes = 256 * 1024
    static let defaultMaxImageBytes = 32 * 1024 * 1024

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff", "ico",
    ]

    private static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "json", "xml", "yaml", "yml", "toml", "ini", "cfg", "conf",
        "log", "csv", "tsv", "swift", "c", "h", "m", "mm", "cpp", "hpp", "js", "mjs", "ts", "tsx", "jsx",
        "html", "htm", "css", "scss", "py", "rb", "go", "rs", "java", "kt", "sh", "zsh", "bash", "sql",
        "plist", "strings", "xcstrings", "env", "gitignore", "pbxproj", "xcconfig", "entitlements",
    ]

    static func isImageName(_ name: String) -> Bool {
        imageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func isImageFile(_ url: URL) -> Bool {
        isImageName(url.lastPathComponent)
    }

    /// Reads at most `maxTextBytes` of text or `maxImageBytes` of image data.
    static func read(
        url: URL,
        maxTextBytes: Int = defaultMaxTextBytes,
        maxImageBytes: Int = defaultMaxImageBytes,
        fileManager: FileManager = .default
    ) throws -> FilePreviewContent {
        let attrs: [FileAttributeKey: Any]
        do { attrs = try fileManager.attributesOfItem(atPath: url.path) }
        catch { throw SandboxError.notFound(url.lastPathComponent) }
        if (attrs[.type] as? FileAttributeType) == .typeDirectory { return .unsupported("This is a folder.") }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        if isImageFile(url) {
            guard size <= Int64(maxImageBytes) else { return .unsupported("This image is too large to preview.") }
            do { return .image(try Data(contentsOf: url)) }
            catch { throw SandboxError.wrap(error, path: url.lastPathComponent) }
        }
        let truncated = size > Int64(maxTextBytes)
        let data: Data
        do {
            if truncated {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                data = try handle.read(upToCount: maxTextBytes) ?? Data()
            } else {
                data = try Data(contentsOf: url)
            }
        } catch {
            throw SandboxError.wrap(error, path: url.lastPathComponent)
        }
        if data.contains(0) { return .unsupported("No preview for this file type.") }
        let ext = url.pathExtension.lowercased()
        if let text = String(data: data, encoding: .utf8) {
            return .text(text, truncated: truncated)
        }
        if !textExtensions.contains(ext) {
            return .unsupported("No preview for this file type.")
        }
        return .text(String(decoding: data, as: UTF8.self), truncated: truncated)
    }
}
