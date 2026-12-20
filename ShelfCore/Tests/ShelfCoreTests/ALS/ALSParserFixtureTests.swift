import Foundation
import Testing

import ShelfCore

@Suite("ALS parser against the real fixture")
struct ALSParserFixtureTests {
    @Test("Root attributes: Creator is the saved-in version, MinorVersion is not")
    func rootAttributes() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.version.majorVersion == "5")
        #expect(document.version.minorVersion == "12.0_12402")
        #expect(document.version.schemaChangeCount == "5")
        #expect(document.version.creator == "Ableton Live 12.4.17")
        #expect(document.version.revision == "19ef3b958b18fd25287c45f7de46aef38d4a394a")
        #expect(document.version.liveVersion == "12.4.17")

        // MinorVersion is identical across 12.4.6 and 12.4.17, so it cannot be the
        // version shown to the user.
        let old = try ALSParser.parse(fileURL: ALSFixtures.backup(ALSFixtures.backupNames[0]))
        #expect(old.version.minorVersion == document.version.minorVersion)
        #expect(old.version.creator == "Ableton Live 12.4.6")
        #expect(old.version.liveVersion == "12.4.6")
    }

    @Test("Tempo comes from the Mixer, not from the eight decoy Scene tempos")
    func tempoIsAnchoredToTheMixer() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.tempo == 139.5)
        // A naive //Tempo/@Value search returns the scene tempo eight times.
        #expect(document.tempo != 120)
    }

    @Test("Time signature decodes with integer division")
    func timeSignature() throws {
        let document = try ALSFixtures.parseCurrentSet()
        let signature = try #require(document.timeSignature)
        #expect(signature.encodedValue == 201)
        #expect(signature.numerator == 4)
        // Float division of 201 / 99 gives 2^2.03 = 4.08, not 4.
        #expect(signature.denominator == 4)
        #expect(signature.displayName == "4/4")
    }

    @Test("Key comes from the LiveSet-level ScaleInformation")
    func key() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.inKey)
        #expect(document.scaleInformation?.root == 0)
        #expect(document.scaleInformation?.nameIndex == 0)
        let key = try #require(document.key)
        #expect(key.rootName == "C")
        #expect(key.scaleName == "Major")
        #expect(key.displayName == "C Major")
    }

    @Test("Nine tracks: 5 audio, 2 MIDI, 2 return; Main and PreHear are not among them")
    func tracks() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.trackCount == 9)
        #expect(document.tracks.filter { $0.kind == .audio }.count == 5)
        #expect(document.tracks.filter { $0.kind == .midi }.count == 2)
        #expect(document.tracks.filter { $0.kind == .returnTrack }.count == 2)
        #expect(document.tracks.filter { $0.kind == .group }.isEmpty)

        #expect(document.tracks.map(\.name) == [
            "DRUMS",
            "2-NA_DP2SG_132_open_hat_loop_diet",
            "3-TSP_PPSGUK_140_fx_soundclash_lazer_shot",
            "4-PLX_TPTP_128_synth_euroxpress_Emin",
            "5-TSP_PPNSG_135_fx_4b_shower_Dmin",
            "6-TSP_PPNSG_135_fx_clash_lazer",
            "7-Phase Plant",
            "A-Reverb | EchoBoy",
            "B-Delay",
        ])
        #expect(document.tracks.map(\.id) == [31, 22, 23, 25, 27, 28, 30, 2, 3])
        #expect(document.tracks.allSatisfy { $0.trackGroupId == -1 })
        #expect(document.tracks.allSatisfy { !$0.isGrouped })
        #expect(document.tracks.first?.colorIndex == 19)

        // Siblings of Tracks, parsed but not counted.
        #expect(document.mainTrack?.name == "Main")
        #expect(document.mainTrack?.elementName == "MainTrack")
        #expect(document.preHearTrack?.name == "0-Main")
        #expect(document.tracks.contains { $0.elementName == "MainTrack" } == false)
        #expect(document.tracks.contains { $0.elementName == "PreHearTrack" } == false)
    }

    @Test("Eight scenes")
    func scenes() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.sceneCount == 8)
    }

    @Test("Clips: 7 session, 3 arrangement, 1 groove, arrangement ends at beat 112")
    func clips() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.clips.count == 11)
        #expect(document.sessionClipCount == 7)
        #expect(document.arrangementClipCount == 3)
        #expect(document.grooveClipCount == 1)
        #expect(document.arrangementEndBeats == 112)

        let seconds = try #require(document.arrangementLengthSeconds)
        #expect(abs(seconds - 48.172) < 0.01)

        // The groove clip looks like an arrangement MIDI clip but lives in GroovePool.
        let groove = try #require(document.clips(.groove).first)
        #expect(groove.kind == .midi)
        #expect(groove.hasArrangerAutomationAncestor == false)

        // Arrangement clips are positively identified by their ArrangerAutomation ancestor,
        // which sits under Sample for audio and ClipTimeable for MIDI.
        #expect(document.clips(.arrangement).allSatisfy { $0.hasArrangerAutomationAncestor })
        #expect(document.clips(.arrangement).filter { $0.kind == .audio }.count == 2)
        #expect(document.clips(.arrangement).filter { $0.kind == .midi }.count == 1)
        #expect(document.clips(.session).allSatisfy { $0.hasArrangerAutomationAncestor == false })

        let ends = document.clips(.arrangement).compactMap(\.currentEnd).sorted()
        #expect(ends == [98.4375, 112, 112])
    }

    @Test("Devices are walked recursively, including MainTrack")
    func devices() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.devices.count == 13)
        #expect(document.devices.map(\.elementName) == [
            "DrumGroupDevice",
            "DrumCell", "DrumCell", "DrumCell", "DrumCell", "DrumCell",
            "AuPluginDevice",
            "PluginDevice",
            "Reverb", "PluginDevice",
            "Delay",
            "Limiter", "PluginDevice",
        ])

        // Built-ins have no PluginDesc; that is the only reliable discriminator.
        let builtInNames: Set<String> = ["Reverb", "Delay", "Limiter", "DrumGroupDevice", "DrumCell"]
        for device in document.devices where builtInNames.contains(device.elementName) {
            #expect(device.isPlugin == false, "\(device.elementName)")
            #expect(device.plugin == nil)
        }
        #expect(document.devices.filter { $0.isPlugin }.count == 4)

        // MainTrack is a sibling of Tracks, so a Tracks-only walk would miss these two.
        let mainTrackDevices = document.devices.filter { $0.location == .mainTrack }
        #expect(mainTrackDevices.map(\.elementName) == ["Limiter", "PluginDevice"])
        #expect(mainTrackDevices.allSatisfy { $0.trackName == "Main" })

        // The five DrumCells are nested inside the Drum Rack on the DRUMS track.
        #expect(document.devices.filter { $0.elementName == "DrumCell" }.count == 5)
        #expect(document.devices.filter { $0.elementName == "DrumCell" }
            .allSatisfy { $0.trackName == "DRUMS" })

        let renamedDelay = try #require(document.devices.first { $0.elementName == "Delay" })
        #expect(renamedDelay.userName == "Delay")
    }

    @Test("Four plugins with decoded identities and the tracks they sit on")
    func plugins() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.plugins.count == 4)
        #expect(Set(document.plugins.map(\.name)) == ["Pro-Q 3", "Phase Plant", "EchoBoy", "FASTERMASTER"])

        let phasePlant = try #require(document.plugins.first { $0.name == "Phase Plant" })
        #expect(phasePlant.format == .vst3)
        #expect(phasePlant.identity.deviceType == 1)
        // Fields.0 is -290184549; UInt32(value) would trap on it.
        #expect(phasePlant.uid == "EEB4229B003247D2007429F2006DAB52")
        #expect(phasePlant.instances.map(\.trackName) == ["7-Phase Plant"])

        let echoBoy = try #require(document.plugins.first { $0.name == "EchoBoy" })
        #expect(echoBoy.format == .vst3)
        #expect(echoBoy.identity.deviceType == 2)
        #expect(echoBoy.uid == "565354537445426563686F626F790000")
        #expect(echoBoy.instances.map(\.trackName) == ["A-Reverb | EchoBoy"])

        let fasterMaster = try #require(document.plugins.first { $0.name == "FASTERMASTER" })
        #expect(fasterMaster.uid == "5653544D61464D6661737465726D6173")
        #expect(fasterMaster.instances.map(\.location) == [.mainTrack])

        let proQ = try #require(document.plugins.first { $0.name == "Pro-Q 3" })
        #expect(proQ.format == .audioUnit)
        #expect(proQ.identity.manufacturer == "FabFilter")
        #expect(proQ.identity.componentType == "aumf")
        #expect(proQ.identity.componentSubType == "FQ3p")
        #expect(proQ.identity.componentManufacturer == "FabF")
        #expect(proQ.uid == "aumf:FQ3p:FabF")
        // Sibling of the Drum Rack in the DRUMS track's top-level Devices list.
        #expect(proQ.instances.map(\.trackName) == ["DRUMS"])
        #expect(document.plugins.allSatisfy { $0.identity.isPlaceholder == false })
    }

    @Test("Two Serum 2 devices de-duplicate to one plugin with two instances")
    func duplicatePluginsAreDeduplicated() throws {
        let document = try ALSParser.parse(fileURL: ALSFixtures.backup(ALSFixtures.backupNames[0]))
        #expect(document.devices.filter(\.isPlugin).count == 3)
        #expect(document.plugins.count == 2)
        let serum = try #require(document.plugins.first { $0.name == "Serum 2" })
        #expect(serum.instances.count == 2)
        #expect(serum.instances.map(\.trackName) == ["10-Serum 2", "11-Serum 2"])
    }

    @Test("Sample refs: 12 of 22 FileRefs, 10 unique files, 10 non-samples")
    func sampleReferences() throws {
        let document = try ALSFixtures.parseCurrentSet()
        #expect(document.sampleRefs.count == 12)
        #expect(document.uniqueSampleRefCount == 10)
        #expect(document.nonSampleFileRefCount == 10)

        #expect(document.sampleRefs.filter { $0.relativePathType == 3 }.count == 5)
        #expect(document.sampleRefs.filter { $0.relativePathType == 6 }.count == 7)
        #expect(document.sampleRefs.allSatisfy { $0.type == 2 })

        // Not one of the preset refs leaked in: those point at caches, the Live app
        // bundle, and another person's home folder.
        #expect(document.sampleRefs.allSatisfy { !($0.path ?? "").contains("/Users/nsh/") })
        #expect(document.sampleRefs.allSatisfy { !($0.path ?? "").contains(".app/Contents/") })
        #expect(document.sampleRefs.allSatisfy { !($0.path ?? "").hasSuffix(".adv") })
        #expect(document.sampleRefs.allSatisfy { !($0.path ?? "").hasSuffix(".aupreset") })

        let crop = try #require(document.sampleRefs.first { $0.relativePathType == 3 })
        #expect(crop.relativePath?.hasPrefix("Samples/Processed/Crop/") == true)
        #expect(crop.livePackName == "")
        #expect(crop.livePackId == "")
        #expect(crop.sourceHint == "")
        #expect(crop.isInsideLivePack == false)

        let splice = try #require(document.sampleRefs.first { $0.relativePathType == 6 })
        #expect(splice.relativePath?.hasPrefix("Samples/Splice/") == true)
        #expect(splice.sourceHint?.hasPrefix("splice:") == true)
        #expect(splice.originalFileSize == 1_924_454)
        #expect(splice.originalCrc == 40740)
    }

    @Test("Five samples are reachable only through the Drum Rack device tree")
    func drumRackSamplesAreFound() throws {
        let document = try ALSFixtures.parseCurrentSet()
        // The in-project Crop files hang off DrumCell/UserSample/Value/SampleRef and
        // off no clip at all, so a clip-only walk finds none of the present files.
        let cropPaths = Set(document.sampleRefs
            .filter { $0.relativePathType == 3 }
            .compactMap(\.relativePath))
        #expect(cropPaths.count == 5)
        for path in cropPaths {
            let onDisk = ALSFixtures.projectFolder.appendingPathComponent(path)
            #expect(FileManager.default.fileExists(atPath: onDisk.path), "\(path)")
        }
        // <SampleRef Id="0"> is used for those five; a literal "<SampleRef>" search
        // would find only the seven clip refs.
        #expect(document.sampleRefs.count - cropPaths.count == 7)
    }

    @Test("A set with no arrangement clips has no length at all")
    func zeroArrangementClips() throws {
        for name in ALSFixtures.backupNames.prefix(2) {
            let document = try ALSParser.parse(fileURL: ALSFixtures.backup(name))
            #expect(document.arrangementClipCount == 0, "\(name)")
            #expect(document.arrangementEndBeats == nil, "\(name)")
            #expect(document.arrangementLengthSeconds == nil, "\(name)")
            #expect(document.sessionClipCount == 15, "\(name)")
            #expect(document.grooveClipCount == 1, "\(name)")
        }
    }

    @Test("Version history across the four backups and the current set")
    func versionHistory() throws {
        struct Expected {
            let liveVersion: String
            let trackCount: Int
            let pluginNames: [String]
            let uniqueSamples: Int
        }

        let expected: [Expected] = [
            Expected(liveVersion: "12.4.6", trackCount: 22,
                     pluginNames: ["Phase Plant", "Serum 2"], uniqueSamples: 11),
            Expected(liveVersion: "12.4.6", trackCount: 22,
                     pluginNames: ["Phase Plant", "Serum 2"], uniqueSamples: 11),
            Expected(liveVersion: "12.4.17", trackCount: 9,
                     pluginNames: ["Phase Plant"], uniqueSamples: 10),
            Expected(liveVersion: "12.4.17", trackCount: 9,
                     pluginNames: ["EchoBoy", "Phase Plant", "Pro-Q 3"], uniqueSamples: 10),
            Expected(liveVersion: "12.4.17", trackCount: 9,
                     pluginNames: ["EchoBoy", "FASTERMASTER", "Phase Plant", "Pro-Q 3"],
                     uniqueSamples: 10),
        ]

        let urls = ALSFixtures.allSetsOldestFirst
        #expect(urls.count == expected.count)

        for (url, want) in zip(urls, expected) {
            let document = try ALSParser.parse(fileURL: url)
            let label = url.lastPathComponent
            #expect(document.version.liveVersion == want.liveVersion, "\(label) version")
            #expect(document.trackCount == want.trackCount, "\(label) tracks")
            #expect(document.plugins.map(\.name).sorted() == want.pluginNames, "\(label) plugins")
            #expect(document.uniqueSampleRefCount == want.uniqueSamples, "\(label) samples")
            #expect(document.tempo == 139.5, "\(label) tempo")
            #expect(document.sceneCount == 8, "\(label) scenes")
            #expect(document.timeSignature?.displayName == "4/4", "\(label) signature")
            #expect(document.key?.displayName == "C Major", "\(label) key")
        }
    }

    @Test("The 22-track backups count return tracks too")
    func oldBackupTrackBreakdown() throws {
        let document = try ALSParser.parse(fileURL: ALSFixtures.backup(ALSFixtures.backupNames[0]))
        #expect(document.trackCount == 22)
        #expect(document.tracks.filter { $0.kind == .audio }.count == 15)
        #expect(document.tracks.filter { $0.kind == .midi }.count == 5)
        #expect(document.tracks.filter { $0.kind == .returnTrack }.count == 2)
    }

    @Test("Parsing is deterministic across the gzip and plain-XML entry points")
    func entryPointsAgree() throws {
        let compressed = try Data(contentsOf: ALSFixtures.currentSet)
        let fromFile = try ALSParser.parse(fileURL: ALSFixtures.currentSet)
        let fromBytes = try ALSParser.parse(fileContents: compressed)
        let fromXML = try ALSParser.parse(xml: ALSGunzip.decompress(compressed))
        #expect(fromFile == fromBytes)
        #expect(fromFile == fromXML)
    }
}
