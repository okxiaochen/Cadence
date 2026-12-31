import Foundation

/// The page's own files, for whoever is showing it: the window, or a browser.
enum WebAssets {
    /// `CADENCE_WEB_DIR` points at the source folder while working on the
    /// page, so an edit is a reload rather than a build.
    static let root: URL = {
        if let override = ProcessInfo.processInfo.environment["CADENCE_WEB_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
            .appendingPathComponent("WebUI", isDirectory: true)
    }()

    static func file(at path: String) -> (data: Data, type: String)? {
        var name = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if name.isEmpty { name = "index.html" }
        // Nothing outside the folder, however the path is spelled.
        guard !name.split(separator: "/").contains(".."), !name.contains("\\") else { return nil }
        let url = root.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (data, mimeType(for: url.pathExtension))
    }

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "json": "application/json"
        default: "application/octet-stream"
        }
    }
}

/// What an action answers with.
enum WebReply {
    /// Replies are JSON text rather than bridged objects, so the page parses
    /// one format whichever transport it is on.
    static func make(result: Any) -> String { encode(["ok": true, "result": result]) }
    static func make(error: String) -> String { encode(["ok": false, "error": error]) }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]) else {
            return "{\"ok\":false,\"error\":\"Could not encode the reply.\"}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
