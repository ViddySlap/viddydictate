import Foundation

enum ScreenshotFolder {
    static func realPath(_ folder: URL) -> URL { folder.resolvingSymlinksInPath().standardizedFileURL }
    static var lastListingReadable: Bool?
    static func resolve(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture")) -> URL {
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
