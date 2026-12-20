import AppKit
import Foundation
import UniformTypeIdentifiers

struct LiveApplication: Identifiable, Hashable, Sendable {
    var path: String
    var name: String
    var version: String?

    var id: String { path }

    /// `Ableton Live 12 Suite (12.4.17)`, as the mockup's popup shows it.
    var displayName: String {
        guard let version, !version.isEmpty else { return name }
        return "\(name) (\(version))"
    }
}

/// Which copies of Live are on this Mac, and which one macOS hands a `.als` file to.
@MainActor
enum LiveApplications {
    static func installed() -> [LiveApplication] {
        var byPath: [String: LiveApplication] = [:]
        for url in candidateURLs() {
            guard let app = describe(url) else { continue }
            byPath[app.path] = app
        }
        return byPath.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The app macOS would actually open a set with today, which is what Shelf does when the
    /// Library screen hands a `.als` to `NSWorkspace`.
    static func defaultHandler() -> LiveApplication? {
        guard let type = setFileType(),
              let url = NSWorkspace.shared.urlForApplication(toOpen: type)
        else { return nil }
        return describe(url)
    }

    private static func setFileType() -> UTType? {
        UTType(filenameExtension: "als")
    }

    private static func candidateURLs() -> [URL] {
        var urls: [URL] = []
        if let type = setFileType() {
            urls += NSWorkspace.shared.urlsForApplications(toOpen: type)
        }
        urls += abletonAppsInApplicationFolders()
        return urls
    }

    private static func abletonAppsInApplicationFolders() -> [URL] {
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Applications", isDirectory: true),
        ]
        return roots.flatMap { root -> [URL] in
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles])) ?? []
            return contents.filter {
                $0.pathExtension == "app" && $0.lastPathComponent.localizedCaseInsensitiveContains("Ableton Live")
            }
        }
    }

    private static func describe(_ url: URL) -> LiveApplication? {
        let path = url.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let info = Bundle(url: url)?.infoDictionary
        let name = (info?["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let version = info?["CFBundleShortVersionString"] as? String
        return LiveApplication(path: path, name: name, version: version)
    }
}
