import Foundation
import Testing

@testable import ShelfPlatform

@Suite("Four-char codes and packed versions")
struct OSTypeCodeTests {
    @Test("Fixture component codes decode to their documented spellings")
    func fixtureCodes() {
        #expect(OSTypeCode.string(1_635_085_670) == "aumf")
        #expect(OSTypeCode.string(1_179_726_704) == "FQ3p")
        #expect(OSTypeCode.string(1_180_787_270) == "FabF")
    }

    @Test("Codes above 0x7FFFFFFF arrive from .als as negative Int32")
    func negativeSignedCodes() {
        // "zzzz" = 0x7A7A7A7A is still positive; "\u{80}aaa" and "info" style codes
        // with the high bit set come back negative.
        let packed: UInt32 = 0x8000_0000 | 0x0061_6161
        let signed = Int32(bitPattern: packed)
        #expect(signed < 0)
        #expect(OSTypeCode.string(signed: signed) == OSTypeCode.string(packed))
        #expect(OSTypeCode.string(signed: signed).count == 4)

        #expect(OSTypeCode.string(signed: -1).count == 4)
        #expect(OSTypeCode.string(signed: Int32.min).count == 4)
    }

    @Test("A high-bit code the .als would store signed round-trips")
    func highBitRoundTrip() {
        guard let value = OSTypeCode.value("ÿÿÿÿ") else {
            Issue.record("MacRoman should encode four high bytes")
            return
        }
        #expect(value > 0x7FFF_FFFF)
        let signed = Int32(bitPattern: value)
        #expect(signed < 0)
        #expect(OSTypeCode.string(signed: signed) == "ÿÿÿÿ")
    }

    @Test("String to value round-trips and rejects wrong lengths")
    func valueRoundTrip() {
        #expect(OSTypeCode.value("aumf") == 1_635_085_670)
        #expect(OSTypeCode.value("FabF") == 1_180_787_270)
        #expect(OSTypeCode.value("aum") == nil)
        #expect(OSTypeCode.value("aumfx") == nil)
        #expect(OSTypeCode.value("") == nil)
        #expect(OSTypeCode.signedValue("aumf") == 1_635_085_670)
    }

    @Test("Every UInt32 produces exactly four characters")
    func alwaysFourCharacters() {
        for value: UInt32 in [0, 1, 0x7FFF_FFFF, 0x8000_0000, .max, 1_635_085_670] {
            #expect(OSTypeCode.string(value).count == 4, "value \(value)")
        }
    }

    @Test("Packed AU versions decode as 0xMMMMmmbb")
    func versionDecode() {
        #expect(AudioUnitVersion(packed: 0x0003_0207).description == "3.2.7")
        #expect(AudioUnitVersion(packed: 197_127).description == "3.2.7")
        #expect(AudioUnitVersion(packed: 328_964).description == "5.5.4")
        #expect(AudioUnitVersion(packed: 0).description == "0.0.0")
        #expect(AudioUnitVersion(packed: 0x0001_0000).description == "1.0.0")
        #expect(AudioUnitVersion(packed: 0x000A_FFFF).description == "10.255.255")
    }

    @Test("Packed version round-trips")
    func versionRoundTrip() {
        for packed: UInt32 in [0, 197_127, 328_964, 0x0001_0203] {
            #expect(AudioUnitVersion(packed: packed).packed == packed)
        }
    }

    @Test("AudioComponentCodes built from signed .als values do not trap")
    func signedCodesInitialiser() {
        let codes = AudioComponentCodes(
            signedType: 1_635_085_670,
            signedSubType: 1_179_726_704,
            signedManufacturer: -1
        )
        #expect(codes.typeCode == "aumf")
        #expect(codes.subTypeCode == "FQ3p")
        #expect(codes.manufacturer == UInt32.max)
        #expect(codes.isApple == false)

        let apple = AudioComponentCodes(type: 0, subType: 0, manufacturer: OSTypeCode.value("appl")!)
        #expect(apple.isApple)
    }
}
