import Foundation

/// Minimal RFC 4180 writer. Fields containing a comma, a quote or a newline are quoted and
/// internal quotes doubled.
enum CSV {
    static func row(_ fields: [String]) -> String {
        fields.map(field).joined(separator: ",")
    }

    static func document(_ rows: [[String]]) -> String {
        rows.map(row).joined(separator: "\n") + (rows.isEmpty ? "" : "\n")
    }

    static func field(_ value: String) -> String {
        let needsQuoting = value.contains(",")
            || value.contains("\"")
            || value.contains("\n")
            || value.contains("\r")
        guard needsQuoting else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
