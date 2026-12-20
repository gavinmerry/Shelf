import Foundation

/// Name normalisation for plugin matching.
///
/// Two keys, deliberately: `exact` keeps version digits so "Ozone 9" can never match
/// "Ozone 11", and `familyStem` drops them. The family key is only ever used to
/// explain an "Older version"; it never declares a plugin installed.
public enum PluginNameKey {
    /// Minimum stem length before a family key is trusted. Stops "EQ 8" collapsing to
    /// "eq" and matching anything else that happens to start with those letters.
    public static let minimumFamilyStemLength = 3

    /// Lowercased alphanumeric runs, split at every letter/digit boundary so
    /// "Pro-Q3", "Pro-Q 3" and "pro q 3" all tokenise the same way.
    public static func tokens(_ name: String) -> [String] {
        let folded = name.folding(
            options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
            locale: nil
        )

        var tokens: [String] = []
        var current = ""
        var currentIsDigit = false

        for character in folded {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            let isDigit = character.isNumber
            if !current.isEmpty, isDigit != currentIsDigit {
                tokens.append(current)
                current = ""
            }
            current.append(character)
            currentIsDigit = isDigit
        }
        if !current.isEmpty { tokens.append(current) }

        return tokens
    }

    /// The exact-match key: insensitive to case, spacing, punctuation and accents,
    /// but **not** to version numbers. Empty when the name carries no letters or digits.
    public static func exact(_ name: String) -> String {
        tokens(name).joined()
    }

    /// A trailing all-digit token, if the name ends in one. "Ozone 9" → "9".
    public static func versionToken(_ name: String) -> String? {
        guard let last = tokens(name).last, last.allSatisfy(\.isNumber) else { return nil }
        return last
    }

    /// The product family: `exact` with a trailing version number removed. Nil when
    /// what is left is too short to identify anything.
    public static func familyStem(_ name: String) -> String? {
        let tokens = tokens(name)
        guard let last = tokens.last else { return nil }
        let kept = last.allSatisfy(\.isNumber) ? Array(tokens.dropLast()) : tokens
        let stem = kept.joined()
        guard stem.count >= minimumFamilyStemLength else { return nil }
        return stem
    }

    /// `exact(name)` with a leading vendor name removed, when the name is prefixed
    /// with it. "FabFilter Pro-Q 3" + vendor "FabFilter" → "proq3".
    ///
    /// Both the vendor and the remainder have to agree for this alias to match, so it
    /// is no weaker than a plain name match — and without it every vendor that
    /// prefixes its bundle name would be reported missing.
    public static func withoutVendorPrefix(_ name: String, vendor: String?) -> String? {
        guard let vendor else { return nil }
        let vendorKey = exact(vendor)
        guard vendorKey.count >= minimumFamilyStemLength else { return nil }
        let nameKey = exact(name)
        guard nameKey.count > vendorKey.count, nameKey.hasPrefix(vendorKey) else { return nil }
        let remainder = String(nameKey.dropFirst(vendorKey.count))
        guard remainder.count >= minimumFamilyStemLength else { return nil }
        return remainder
    }
}
