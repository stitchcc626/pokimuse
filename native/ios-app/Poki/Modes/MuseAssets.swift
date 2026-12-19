// MuseAssets.swift — pokimuse
// The bundled nanoMuse Web UI is served to WKWebView through a custom scheme handler that only
// reads files listed in MuseStaticManifest.json from the app bundle. The web view never loads
// file:// URLs and never proxies network requests to the relay.
import Foundation
import WebKit

enum MuseScheme {
    static let urlScheme = "pokimuse-muse"
    static let host = "app"
    static let startURL = URL(string: "\(urlScheme)://\(host)/index.html")!
}

/// Read-only allowlisted access to the bundled Muse static files. Xcode copies resource files
/// flat into the bundle; a folder reference keeps the `MuseStatic/` directory. Both layouts are
/// supported, but only paths present in the manifest can be resolved.
struct MuseStaticStore {
    static let folderName = "MuseStatic"
    static let manifestName = "MuseStaticManifest"
    static let entry = "index.html"

    let resourceRoot: URL
    let allowedPaths: Set<String>

    init(bundle: Bundle = .main) {
        self.resourceRoot = bundle.resourceURL ?? bundle.bundleURL
        if let url = bundle.url(forResource: Self.manifestName, withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            self.allowedPaths = Set(list)
        } else {
            self.allowedPaths = []
        }
    }

    /// Normalizes a URL path into a manifest-relative path. Returns nil for traversal, NUL,
    /// backslashes, or anything that tries to leave the bundled set. Empty becomes index.html.
    static func sanitized(_ rawPath: String) -> String? {
        var value = rawPath
        if let cut = value.firstIndex(where: { $0 == "?" || $0 == "#" }) { value = String(value[..<cut]) }
        if let decoded = value.removingPercentEncoding { value = decoded }
        guard !value.contains("\\"), !value.contains("\0") else { return nil }
        while value.hasPrefix("/") { value.removeFirst() }
        guard !value.isEmpty else { return entry }
        var clean: [String] = []
        for part in value.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            if part == ".." { return nil }
            clean.append(String(part))
        }
        if clean.isEmpty { return entry }
        return clean.joined(separator: "/")
    }

    /// Resolves a manifest-relative path to a regular file inside the bundle, or nil.
    func fileURL(for relativePath: String) -> URL? {
        guard let relative = Self.sanitized(relativePath), !relative.isEmpty,
              allowedPaths.contains(relative) else { return nil }
        let nested = resourceRoot
            .appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent(relative)
        if let url = Self.regularFile(nested, under: resourceRoot) { return url }
        let flat = resourceRoot.appendingPathComponent((relative as NSString).lastPathComponent)
        return Self.regularFile(flat, under: resourceRoot)
    }

    private static func regularFile(_ url: URL, under root: URL) -> URL? {
        let standardized = url.standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        guard standardized.path.hasPrefix(rootPath + "/") else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return standardized
    }

    static func hasExtension(_ relative: String) -> Bool {
        let last = relative.split(separator: "/").last.map(String.init) ?? relative
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return false }
        return dot < last.index(before: last.endIndex)
    }

    static func mimeType(for relative: String) -> String {
        let ext = (relative as NSString).pathExtension.lowercased()
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "webmanifest": return "application/manifest+json; charset=utf-8"
        case "svg": return "image/svg+xml; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "mp4": return "video/mp4"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ico": return "image/x-icon"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

struct MuseHTTPResponse {
    var status: Int
    var headers: [String: String]
    var body: Data
}

/// Pure request → response mapping for the bundled Muse web app. Kept free of WebKit so unit
/// tests can exercise every route without a web view.
struct MuseAssetResponder {
    let store: MuseStaticStore

    func response(method: String, path: String, rangeHeader: String? = nil) -> MuseHTTPResponse {
        let verb = method.uppercased()
        guard verb == "GET" || verb == "HEAD" else {
            return text(405, "Method Not Allowed", extra: ["Allow": "GET, HEAD"])
        }
        let decoded = path.removingPercentEncoding ?? path
        let trimmed = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : decoded
        // The static preview has no relay bridge: API calls answer an honest JSON error instead
        // of falling back to the SPA shell. No request leaves the device from this handler.
        if trimmed == "api" || trimmed.hasPrefix("api/") || trimmed == "__pokimuse" || trimmed.hasPrefix("__pokimuse/") {
            return json(503, ["ok": false, "error": "Muse relay bridge is not available in this bundled preview."])
        }
        guard let relative = MuseStaticStore.sanitized(decoded) else { return text(404, "Not Found") }
        let target: String
        if relative == MuseStaticStore.entry || MuseStaticStore.hasExtension(relative) {
            target = relative
        } else {
            // Client-side route without an extension: serve the app shell; its URL stays put.
            target = MuseStaticStore.entry
        }
        guard let fileURL = store.fileURL(for: target), let full = try? Data(contentsOf: fileURL) else {
            return text(404, "Not Found")
        }
        var headers = [
            "Content-Type": MuseStaticStore.mimeType(for: target),
            "Cache-Control": target == MuseStaticStore.entry ? "no-cache" : "public, max-age=3600",
            "X-Content-Type-Options": "nosniff",
        ]
        var status = 200
        var body = full
        if let rangeHeader, !rangeHeader.isEmpty {
            guard let range = Self.parseRange(rangeHeader, total: full.count) else {
                headers["Content-Range"] = "bytes */\(full.count)"
                headers["Content-Length"] = "0"
                return MuseHTTPResponse(status: 416, headers: headers, body: Data())
            }
            status = 206
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(full.count)"
            body = full.subdata(in: range)
        }
        headers["Content-Length"] = "\(body.count)"
        if verb == "HEAD" { body = Data() }
        return MuseHTTPResponse(status: status, headers: headers, body: body)
    }

    /// One `Range: bytes=…` spec; returns nil for malformed or out-of-bounds ranges (→ 416).
    static func parseRange(_ header: String, total: Int) -> Range<Int>? {
        guard total > 0 else { return nil }
        let value = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard value.hasPrefix("bytes=") else { return nil }
        let spec = value.dropFirst("bytes=".count)
        guard !spec.contains(",") else { return nil }
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let startText = parts[0].trimmingCharacters(in: .whitespaces)
        let endText = parts[1].trimmingCharacters(in: .whitespaces)
        if startText.isEmpty {
            guard let suffix = Int(endText), suffix > 0 else { return nil }
            return max(0, total - suffix)..<total
        }
        guard let start = Int(startText), start >= 0, start < total else { return nil }
        let end: Int
        if endText.isEmpty {
            end = total - 1
        } else {
            guard let parsed = Int(endText), parsed >= start else { return nil }
            end = min(parsed, total - 1)
        }
        return start..<(end + 1)
    }

    private func text(_ status: Int, _ message: String, extra: [String: String] = [:]) -> MuseHTTPResponse {
        var headers = ["Content-Type": "text/plain; charset=utf-8"]
        for (name, value) in extra { headers[name] = value }
        let body = Data(message.utf8)
        headers["Content-Length"] = "\(body.count)"
        return MuseHTTPResponse(status: status, headers: headers, body: body)
    }

    private func json(_ status: Int, _ object: [String: Any]) -> MuseHTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        let headers = [
            "Content-Type": "application/json; charset=utf-8",
            "Content-Length": "\(body.count)",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        return MuseHTTPResponse(status: status, headers: headers, body: body)
    }
}

/// Serves the bundled files to the Muse WKWebView. Only `pokimuse-muse://app/...` is handled.
final class MuseSchemeHandler: NSObject, WKURLSchemeHandler {
    private let responder: MuseAssetResponder
    private let queue = DispatchQueue(label: "pokimuse.muse.assets", qos: .userInitiated)
    private let lock = NSRecursiveLock()
    private var activeTasks: Set<ObjectIdentifier> = []

    init(responder: MuseAssetResponder) {
        self.responder = responder
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask as AnyObject)
        lock.lock()
        activeTasks.insert(id)
        lock.unlock()
        let request = urlSchemeTask.request
        queue.async { [weak self] in
            guard let self else { return }
            let path = request.url?.path ?? "/"
            let response = self.responder.response(
                method: request.httpMethod ?? "GET",
                path: path,
                rangeHeader: request.value(forHTTPHeaderField: "Range"))
            self.lock.lock()
            defer { self.lock.unlock() }
            // WebKit throws if a task receives callbacks after it was stopped.
            guard self.activeTasks.contains(id) else { return }
            let url = request.url ?? MuseScheme.startURL
            guard let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers) else {
                self.activeTasks.remove(id)
                return
            }
            urlSchemeTask.didReceive(http)
            if !response.body.isEmpty { urlSchemeTask.didReceive(response.body) }
            urlSchemeTask.didFinish()
            self.activeTasks.remove(id)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask as AnyObject)
        lock.lock()
        activeTasks.remove(id)
        lock.unlock()
    }
}

/// External links the embedded page may hand to the system. Only http, https, and mailto are
/// safe; file, data, javascript, tel, custom app schemes, and anything else stay blocked.
enum MuseExternalLink {
    static func allowed(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "https", "http":
            guard let host = url.host, !host.isEmpty else { return nil }
            return url
        case "mailto":
            return url
        default:
            return nil
        }
    }
}
