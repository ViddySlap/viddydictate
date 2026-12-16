import Foundation

enum ScreenshotFolder {
    static func realPath(_ folder: URL) -> URL { folder.resolvingSymlinksInPath().standardizedFileURL }
    // Reject relative overrides; existence is deliberately checked by the watcher, not
    // resolution, so a missing custom directory never redirects watching to Desktop.
    static func customFolder(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let expanded: String
        if path == "~" { expanded = home.path }
        else if path.hasPrefix("~/") { expanded = home.appendingPathComponent(String(path.dropFirst(2))).path }
        else { expanded = path }
        guard !path.isEmpty, expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }
    static func status(custom: String, enabled: Bool, readable: Bool?) -> String {
        guard enabled else { return "" }
        if !custom.isEmpty && customFolder(custom) == nil { return "Screenshots folder path must be absolute" }
        switch readable {
        case false?: return "Can't read the screenshots folder"
        case true?: return "Screenshots folder is readable"
        case nil: return "Checking screenshots folder…"
        }
    }
    static var lastListingReadable: Bool?
    static func resolve(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture"),
                        custom: String = "") -> URL? {
        if !custom.isEmpty { return customFolder(custom, home: home) }
        let stored = defaults?.string(forKey: "location")
        guard let location = stored, !location.isEmpty else { return home.appendingPathComponent("Desktop",isDirectory:true).standardizedFileURL }
        let expanded: String
        if location == "~" { expanded = home.path }
        else if location.hasPrefix("~/") { expanded = home.appendingPathComponent(String(location.dropFirst(2))).path }
        else if location.hasPrefix("~") { expanded = NSString(string: location).expandingTildeInPath }
        else { expanded = location }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }
}
