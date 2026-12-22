import Foundation
import ShelfCore

/// Decides whether a plugin a set uses is installed on this Mac (DESIGN.md §4.7, §3.4).
///
/// Provisional and deliberately small: it matches on the AU/VST codes when both sides have
/// them and falls back to a normalised name. The real matcher is being written in ShelfCore;
/// when it lands, replace the body of `isInstalled` and nothing else moves.
struct PluginAvailability: Sendable {
    private let namesInstalled: Set<String>
    private let codesInstalled: Set<String>

    init(installed: [InstalledPluginRecord]) {
        var names: Set<String> = []
        var codes: Set<String> = []
        for plugin in installed {
            names.insert(Self.normalise(plugin.name))
            if let code = plugin.codes, !code.isEmpty {
                codes.insert(code.lowercased())
            }
        }
        namesInstalled = names
        codesInstalled = codes
    }

    var hasInstalledPlugins: Bool { !namesInstalled.isEmpty }

    func isInstalled(_ use: PluginUseRecord) -> Bool {
        if let code = use.uidOrCodes, !code.isEmpty, codesInstalled.contains(code.lowercased()) {
            return true
        }
        return namesInstalled.contains(Self.normalise(use.name))
    }

    /// Lower-cased, with spaces and punctuation dropped: "Pro-Q 3" and "ProQ3" are one plugin.
    static func normalise(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
