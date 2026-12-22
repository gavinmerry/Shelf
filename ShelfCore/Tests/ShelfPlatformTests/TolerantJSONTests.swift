import Foundation
import Testing

@testable import ShelfPlatform

/// The exact shape the VST3 SDK writes: trailing commas after the last member of
/// every object and array. Copied from an installed FASTERMASTER.vst3 bundle.
private let fasterMasterModuleInfo = """
{
  "Name": "FASTERMASTER",
  "Version": "1.0.4",
  "Factory Info": {
    "Vendor": "Mastering the Mix",
    "URL": "www.masteringthemix.com",
    "E-Mail": "",
    "Flags": {
      "Unicode": true,
      "Classes Discardable": false,
      "Component Non Discardable": false,
    },
  },
  "Classes": [
    {
      "CID": "5653544D61464D6661737465726D6173",
      "Category": "Audio Module Class",
      "Name": "FASTERMASTER",
      "Vendor": "Mastering the Mix",
      "Version": "1.0.4",
      "SDKVersion": "VST 3.7.12",
      "Sub Categories": [
        "Fx",
        "Mastering",
      ],
      "Class Flags": 0,
      "Cardinality": 2147483647,
      "Snapshots": [
      ],
    },
    {
      "CID": "5653454D61464D6661737465726D6173",
      "Category": "Component Controller Class",
      "Name": "FASTERMASTER",
      "Vendor": "Mastering the Mix",
      "Version": "1.0.4",
      "SDKVersion": "VST 3.7.12",
      "Class Flags": 0,
      "Cardinality": 2147483647,
      "Snapshots": [
      ],
    },
  ],
}
"""

@Suite("Tolerant JSON5 reading")
struct TolerantJSONTests {
    /// Strict JSON has no trailing commas. macOS 26+ Foundation happens to accept them,
    /// but Shelf targets macOS 14, whose parser does not, so they must still be stripped.
    @Test("The real VST3 SDK output carries trailing commas that sanitising removes")
    func sanitisingRemovesTheTrailingCommas() {
        #expect(fasterMasterModuleInfo.contains(",\n  },"))
        let sanitised = TolerantJSON.sanitize(fasterMasterModuleInfo)
        // Sanitising closes the gap, so a surviving trailing comma would read ",}" or ",]".
        #expect(!sanitised.contains(",}"))
        #expect(!sanitised.contains(",]"))
    }

    @Test("Sanitising makes the real VST3 SDK output parse")
    func sanitiseMakesItParse() throws {
        let data = try TolerantJSON.sanitizedData(from: Data(fasterMasterModuleInfo.utf8))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["Name"] as? String == "FASTERMASTER")
    }

    @Test("Trailing commas before } and ] are removed")
    func trailingCommas() {
        #expect(TolerantJSON.sanitize("[1, 2,]") == "[1, 2]")
        #expect(TolerantJSON.sanitize("{\"a\": 1,}") == "{\"a\": 1}")
        #expect(TolerantJSON.sanitize("{\"a\": [1,],}") == "{\"a\": [1]}")
        #expect(TolerantJSON.sanitize("[\n  1,\n  2,\n]") == "[\n  1,\n  2]")
    }

    @Test("Commas and braces inside strings survive")
    func stringsAreUntouched() throws {
        let raw = #"{"a": "x,}", "b": "trailing,", "c": "slash\\", "d": "// not a comment"}"#
        let sanitised = TolerantJSON.sanitize(raw)
        let object = try JSONSerialization.jsonObject(with: Data(sanitised.utf8)) as? [String: Any]
        #expect(object?["a"] as? String == "x,}")
        #expect(object?["b"] as? String == "trailing,")
        #expect(object?["c"] as? String == "slash\\")
        #expect(object?["d"] as? String == "// not a comment")
    }

    @Test("Line and block comments are stripped")
    func comments() throws {
        let raw = """
        {
          // a line comment
          "a": 1, /* inline */
          "b": 2 // trailing
          /* multi
             line */
        }
        """
        let object = try JSONSerialization.jsonObject(
            with: TolerantJSON.sanitizedData(from: Data(raw.utf8))
        ) as? [String: Any]
        #expect(object?["a"] as? Int == 1)
        #expect(object?["b"] as? Int == 2)
    }

    @Test("A lone slash is not treated as a comment")
    func loneSlash() {
        #expect(TolerantJSON.sanitize(#"{"a": "1/2"}"#) == #"{"a": "1/2"}"#)
    }

    @Test("Strict JSON is left alone")
    func strictJSONIsUnchanged() {
        let raw = #"{"a":[1,2],"b":{"c":true}}"#
        #expect(TolerantJSON.sanitize(raw) == raw)
    }

    @Test("Decoding falls back to the tolerant path")
    func decodeFallsBack() throws {
        let info = try TolerantJSON.decode(VST3ModuleInfo.self, from: Data(fasterMasterModuleInfo.utf8))
        #expect(info.name == "FASTERMASTER")
        #expect(info.version == "1.0.4")
        #expect(info.vendor == "Mastering the Mix")
        #expect(info.classes.count == 2)
        #expect(info.classes[0].cid == "5653544D61464D6661737465726D6173")
        #expect(info.classes[0].subCategories == ["Fx", "Mastering"])
        // The controller class has no "Sub Categories" key at all.
        #expect(info.classes[1].subCategories.isEmpty)
    }

    @Test("Only the audio module class is offered for CID matching")
    func audioClassIDs() throws {
        let info = try TolerantJSON.decode(VST3ModuleInfo.self, from: Data(fasterMasterModuleInfo.utf8))
        #expect(info.audioClassIDs == ["5653544D61464D6661737465726D6173"])
    }

    @Test("The .als Vst3PluginInfo Uid fields concatenate to the moduleinfo CID")
    func uidMatchesCID() throws {
        // FASTERMASTER in fixtures/Triple Point - UKG Idea 2: four signed Int32 fields.
        let fields: [Int32] = [1_448_301_645, 1_631_997_286, 1_634_956_389, 1_919_770_995]
        let cid = fields
            .map { String(format: "%08X", UInt32(bitPattern: $0)) }
            .joined()
        #expect(cid == "5653544D61464D6661737465726D6173")

        let info = try TolerantJSON.decode(VST3ModuleInfo.self, from: Data(fasterMasterModuleInfo.utf8))
        #expect(info.audioClassIDs.contains(cid))
    }

    @Test("Non-UTF8 input is reported, not crashed on")
    func nonUTF8() {
        let invalid = Data([0xFF, 0xFE, 0xFD])
        #expect(throws: TolerantJSON.Error.notUTF8) {
            _ = try TolerantJSON.sanitizedData(from: invalid)
        }
    }
}
