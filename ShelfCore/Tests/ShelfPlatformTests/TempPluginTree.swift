import Foundation

/// Builds throwaway plugin bundles in a temp folder. Nothing here ever touches
/// `fixtures/` or the user's real plug-in folders.
struct TempPluginTree {
    let root: URL

    init(name: String = "shelf-plugin-tree") throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func makeDirectory(_ relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Creates `<relativePath>/Contents/Info.plist` from `plist`.
    @discardableResult
    func makeBundle(_ relativePath: String, plist: [String: Any]) throws -> URL {
        let bundle = try makeDirectory(relativePath)
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return bundle
    }

    @discardableResult
    func makeBundleWithRawPlist(_ relativePath: String, plist: Data) throws -> URL {
        let bundle = try makeDirectory(relativePath)
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        return bundle
    }

    func writeModuleInfo(_ bundle: URL, json: String) throws {
        let resources = bundle
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: resources.appendingPathComponent("moduleinfo.json"))
    }
}
