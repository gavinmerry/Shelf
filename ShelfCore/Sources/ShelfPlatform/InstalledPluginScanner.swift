import Foundation

public enum InstalledPluginFormat: String, Sendable, Hashable, Codable, CaseIterable {
    case audioUnit
    case vst3
    case vst2

    public var bundleExtension: String {
        switch self {
        case .audioUnit: "component"
        case .vst3: "vst3"
        case .vst2: "vst"
        }
    }
}

/// One plugin Shelf found on disk or in the AudioComponent registry.
///
/// `vendor` and `version` are best effort: plenty of bundles carry neither, so they
/// are optional rather than invented.
public struct InstalledPlugin: Sendable, Hashable {
    public let format: InstalledPluginFormat
    public let name: String
    public let vendor: String?
    public let version: String?
    public let bundlePath: String?
    /// Present for Audio Units only; the exact identity Live records in a `.als`.
    public let codes: AudioComponentCodes?
    /// Uppercased VST3 class IDs from `moduleinfo.json`, when the bundle ships one.
    public let classIDs: [String]

    public init(
        format: InstalledPluginFormat,
        name: String,
        vendor: String? = nil,
        version: String? = nil,
        bundlePath: String? = nil,
        codes: AudioComponentCodes? = nil,
        classIDs: [String] = []
    ) {
        self.format = format
        self.name = name
        self.vendor = vendor
        self.version = version
        self.bundlePath = bundlePath
        self.codes = codes
        self.classIDs = classIDs
    }

    public var isApple: Bool { codes?.isApple ?? false }
}

public struct InstalledPluginSearchPaths: Sendable, Hashable {
    public var componentDirectories: [URL]
    public var vst3Directories: [URL]
    public var vst2Directories: [URL]

    public init(componentDirectories: [URL] = [], vst3Directories: [URL] = [], vst2Directories: [URL] = []) {
        self.componentDirectories = componentDirectories
        self.vst3Directories = vst3Directories
        self.vst2Directories = vst2Directories
    }

    public static func standard(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> InstalledPluginSearchPaths {
        let systemRoot = URL(fileURLWithPath: "/Library/Audio/Plug-Ins", isDirectory: true)
        let userRoot = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Audio", isDirectory: true)
            .appendingPathComponent("Plug-Ins", isDirectory: true)

        func pair(_ leaf: String) -> [URL] {
            [
                systemRoot.appendingPathComponent(leaf, isDirectory: true),
                userRoot.appendingPathComponent(leaf, isDirectory: true)
            ]
        }

        return InstalledPluginSearchPaths(
            componentDirectories: pair("Components"),
            vst3Directories: pair("VST3"),
            vst2Directories: pair("VST")
        )
    }
}

public struct InstalledPluginScanResult: Sendable {
    public let plugins: [InstalledPlugin]
    /// Registry entries that could not be joined to a bundle, which is normal for
    /// the built-in Apple units.
    public let audioUnitsWithoutBundle: Int

    public init(plugins: [InstalledPlugin], audioUnitsWithoutBundle: Int) {
        self.plugins = plugins
        self.audioUnitsWithoutBundle = audioUnitsWithoutBundle
    }

    public func plugins(ofFormat format: InstalledPluginFormat) -> [InstalledPlugin] {
        plugins.filter { $0.format == format }
    }
}

public struct InstalledPluginScanner: Sendable {
    public let searchPaths: InstalledPluginSearchPaths
    public let includeAudioUnitRegistry: Bool
    public let maxDepth: Int

    public init(
        searchPaths: InstalledPluginSearchPaths = .standard(),
        includeAudioUnitRegistry: Bool = true,
        maxDepth: Int = PluginBundleLocator.defaultMaxDepth
    ) {
        self.searchPaths = searchPaths
        self.includeAudioUnitRegistry = includeAudioUnitRegistry
        self.maxDepth = maxDepth
    }

    public func scan() async -> InstalledPluginScanResult {
        async let registry: [AudioUnitComponent] = Self.registryComponents(enabled: includeAudioUnitRegistry)

        async let componentBundles = Self.readBundles(
            format: .audioUnit,
            roots: searchPaths.componentDirectories,
            maxDepth: maxDepth
        )
        async let vst3Bundles = Self.readBundles(
            format: .vst3,
            roots: searchPaths.vst3Directories,
            maxDepth: maxDepth
        )
        async let vst2Bundles = Self.readBundles(
            format: .vst2,
            roots: searchPaths.vst2Directories,
            maxDepth: maxDepth
        )

        let (components, vst3, vst2, registryComponents) =
            await (componentBundles, vst3Bundles, vst2Bundles, registry)

        let audioUnits = Self.mergeAudioUnits(
            registry: registryComponents,
            bundles: components.map(\.info)
        )
        let plugins = audioUnits.plugins + vst3.map(Self.makeVST3) + vst2.map(Self.makeVST2)

        return InstalledPluginScanResult(
            plugins: plugins,
            audioUnitsWithoutBundle: audioUnits.withoutBundle
        )
    }

    private static func registryComponents(enabled: Bool) async -> [AudioUnitComponent] {
        guard enabled else { return [] }
        return await Task.detached(priority: .utility) { AudioUnitRegistry.components() }.value
    }

    private struct ScannedBundle: Sendable {
        let info: PluginBundleInfo
        let moduleInfo: VST3ModuleInfo?
    }

    /// Reads several hundred bundles off the main flow of control, in bounded parallel
    /// chunks so the cooperative pool is not flooded with blocking file reads.
    private static func readBundles(
        format: InstalledPluginFormat,
        roots: [URL],
        maxDepth: Int
    ) async -> [ScannedBundle] {
        let bundles = await Task.detached(priority: .utility) {
            PluginBundleLocator.bundles(withExtension: format.bundleExtension, under: roots, maxDepth: maxDepth)
        }.value
        guard !bundles.isEmpty else { return [] }

        let workers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, bundles.count))
        let chunkSize = (bundles.count + workers - 1) / workers
        let wantsModuleInfo = format == .vst3

        return await withTaskGroup(of: [ScannedBundle].self) { group in
            for start in stride(from: 0, to: bundles.count, by: chunkSize) {
                let chunk = Array(bundles[start..<min(start + chunkSize, bundles.count)])
                group.addTask(priority: .utility) {
                    chunk.compactMap { url in
                        guard let info = PluginBundleInfoReader.read(bundleAt: url) else { return nil }
                        let moduleInfo = wantsModuleInfo ? VST3ModuleInfoReader.read(bundleAt: url) : nil
                        return ScannedBundle(info: info, moduleInfo: moduleInfo)
                    }
                }
            }

            var all: [ScannedBundle] = []
            all.reserveCapacity(bundles.count)
            for await chunk in group {
                all.append(contentsOf: chunk)
            }
            return all
        }
    }

    static func mergeAudioUnits(
        registry: [AudioUnitComponent],
        bundles: [PluginBundleInfo]
    ) -> (plugins: [InstalledPlugin], withoutBundle: Int) {
        var bundlePaths: [AudioComponentCodes: String] = [:]
        var bundleNames: [AudioComponentCodes: String] = [:]

        for bundle in bundles {
            for entry in bundle.audioComponents {
                bundlePaths[entry.codes] = bundle.bundleURL.path
                if let name = entry.name, !name.isEmpty { bundleNames[entry.codes] = name }
            }
        }

        var plugins: [InstalledPlugin] = []
        var seen = Set<AudioComponentCodes>()
        var withoutBundle = 0

        for component in registry {
            guard seen.insert(component.codes).inserted else { continue }
            let path = bundlePaths[component.codes]
            if path == nil { withoutBundle += 1 }
            let fallbackName = bundleNames[component.codes] ?? component.codes.subTypeCode
            plugins.append(
                InstalledPlugin(
                    format: .audioUnit,
                    name: component.productName.isEmpty ? fallbackName : component.productName,
                    vendor: component.manufacturerName,
                    version: component.version.description,
                    bundlePath: path,
                    codes: component.codes
                )
            )
        }

        // A bundle the registry did not load is still installed; list it so the user
        // is not told a plugin they can see in Finder is missing.
        for bundle in bundles {
            for entry in bundle.audioComponents where seen.insert(entry.codes).inserted {
                let advertised = entry.name.flatMap { name -> (String?, String)? in
                    guard let range = name.range(of: ": ") else { return (nil, name) }
                    let vendor = String(name[name.startIndex..<range.lowerBound])
                    let product = String(name[range.upperBound...])
                    if vendor.isEmpty || product.isEmpty { return (nil, name) }
                    return (vendor, product)
                }
                plugins.append(
                    InstalledPlugin(
                        format: .audioUnit,
                        name: advertised?.1 ?? bundle.bestName,
                        vendor: advertised?.0,
                        version: entry.version.map { AudioUnitVersion(packed: $0).description }
                            ?? bundle.shortVersion,
                        bundlePath: bundle.bundleURL.path,
                        codes: entry.codes
                    )
                )
            }
        }

        return (plugins, withoutBundle)
    }

    private static func makeVST3(_ bundle: ScannedBundle) -> InstalledPlugin {
        InstalledPlugin(
            format: .vst3,
            name: bundle.moduleInfo?.name ?? bundle.info.bestName,
            vendor: bundle.moduleInfo?.vendor,
            version: bundle.info.shortVersion ?? bundle.moduleInfo?.version,
            bundlePath: bundle.info.bundleURL.path,
            classIDs: bundle.moduleInfo?.audioClassIDs ?? []
        )
    }

    private static func makeVST2(_ bundle: ScannedBundle) -> InstalledPlugin {
        InstalledPlugin(
            format: .vst2,
            name: bundle.info.bestName,
            vendor: nil,
            version: bundle.info.shortVersion,
            bundlePath: bundle.info.bundleURL.path
        )
    }
}
