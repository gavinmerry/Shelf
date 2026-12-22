import Testing

import ShelfCore

@Suite("Scale table and time signature decoding")
struct ALSScaleTableTests {
    @Test("All 35 scale names are present")
    func thirtyFiveScales() {
        #expect(ALSScaleTable.scaleNames.count == 35)
        #expect(ALSScaleTable.scaleName(0) == "Major")
        #expect(ALSScaleTable.scaleName(1) == "Minor")
        #expect(ALSScaleTable.scaleName(34) == "Messiaen 7")
    }

    @Test("Indices 21-23 follow the interval table, not the LOM docstring")
    func contestedIndices() {
        // The docstring order prints Bhairav, Hungarian Minor, 8-Tone Spanish here.
        #expect(ALSScaleTable.scaleName(20) == "Super Locrian")
        #expect(ALSScaleTable.scaleName(21) == "8-Tone Spanish")
        #expect(ALSScaleTable.scaleName(22) == "Bhairav")
        #expect(ALSScaleTable.scaleName(23) == "Hungarian Minor")
        #expect(ALSScaleTable.scaleName(24) == "Hirajoshi")
    }

    @Test("An out-of-range index is unknown")
    func outOfRange() {
        #expect(ALSScaleTable.scaleName(-1) == nil)
        #expect(ALSScaleTable.scaleName(35) == nil)
        #expect(ALSScaleTable.scaleName(999) == nil)
    }

    @Test("Root note names run C to B")
    func rootNotes() {
        #expect(ALSScaleTable.rootNoteNames.count == 12)
        #expect(ALSScaleTable.rootNoteName(0) == "C")
        #expect(ALSScaleTable.rootNoteName(11) == "B")
        #expect(ALSScaleTable.rootNoteName(12) == nil)
        #expect(ALSScaleTable.rootNoteName(-1) == nil)
    }

    @Test("Time signature decoding uses integer division")
    func timeSignatureDecoding() throws {
        let fourFour = try #require(ALSTimeSignature(encodedValue: 201))
        #expect(fourFour.numerator == 4)
        #expect(fourFour.denominator == 4)

        let oneOne = try #require(ALSTimeSignature(encodedValue: 0))
        #expect(oneOne.displayName == "1/1")

        let sixEight = try #require(ALSTimeSignature(encodedValue: 302))
        #expect(sixEight.displayName == "6/8")

        let sevenSixteen = try #require(ALSTimeSignature(encodedValue: 402))
        #expect(sevenSixteen.displayName == "7/16")

        let threeFour = try #require(ALSTimeSignature(encodedValue: 200))
        #expect(threeFour.displayName == "3/4")

        #expect(ALSTimeSignature(encodedValue: -1) == nil)
        #expect(ALSTimeSignature(encodedValue: 10_000) == nil)
    }

    @Test("AU component codes decode from signed Int32")
    func fourCharCodes() {
        #expect(ALSFourCharCode.string(from: 1_635_085_670) == "aumf")
        #expect(ALSFourCharCode.string(from: 1_179_726_704) == "FQ3p")
        #expect(ALSFourCharCode.string(from: 1_180_787_270) == "FabF")
        // Negative values are real: a UInt32(value) init would trap on this.
        #expect(ALSFourCharCode.string(from: -290_184_549) == nil)
        #expect(ALSFourCharCode.vst3UID([-290_184_549, 3_295_186, 7_612_914, 7_187_282])
            == "EEB4229B003247D2007429F2006DAB52")
        #expect(ALSFourCharCode.vst3UID([1, 2, 3, nil]) == nil)
    }
}
