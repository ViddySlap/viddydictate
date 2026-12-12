import Foundation

enum ScreenshotFolder {
    static func resolve(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture")) -> URL {
        let location = defaults?.string(forKey: "location") ?? "~/Desktop"
        let expanded = location.hasPrefix("~") ? NSString(string: location).expandingTildeInPath : location
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }
}
