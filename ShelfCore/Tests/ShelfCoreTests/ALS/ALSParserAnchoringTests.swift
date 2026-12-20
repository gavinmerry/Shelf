import Foundation
import Testing

import ShelfCore

/// These documents are built so that a descendant search ("//Tempo", "//ScaleInformation",
/// "//FileRef") returns a *different, plausible* answer from the anchored one. The real
/// fixture cannot catch those mistakes: its decoys happen to hold the same values.
@Suite("ALS parser anchoring")
struct ALSParserAnchoringTests {
    private func parse(_ xml: String) throws -> ALSDocument {
        try ALSParser.parse(xml: Data(xml.utf8))
    }

    @Test("A naive //Tempo search would return the scene decoy, not the real tempo")
    func tempoIgnoresSceneDecoys() throws {
        let document = try parse(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <Ableton MajorVersion="5" Creator="Ableton Live 12.4.17">
              <LiveSet>
                <Tracks/>
                <MainTrack>
                  <DeviceChain>
                    <Mixer>
                      <Tempo><Manual Value="90.25" /></Tempo>
                      <TimeSignature><Manual Value="302" /></TimeSignature>
                    </Mixer>
                  </DeviceChain>
                </MainTrack>
                <Scenes>
                  <Scene Id="0">
                    <Tempo Value="120" />
                    <IsTempoEnabled Value="false" />
                    <TimeSignatureId Value="201" />
                  </Scene>
                  <Scene Id="1">
                    <Tempo Value="177" />
                    <IsTempoEnabled Value="false" />
                  </Scene>
                </Scenes>
              </LiveSet>
            </Ableton>
            """
        )
        #expect(document.tempo == 90.25)
        #expect(document.sceneCount == 2)
        #expect(document.timeSignature?.encodedValue == 302)
        #expect(document.timeSignature?.numerator == 6)
        #expect(document.timeSignature?.denominator == 8)
    }

    @Test("Clip-level TimeSignature uses an unencoded shape and must be skipped")
    func clipTimeSignatureIsSkipped() throws {
        let document = try parse(
            """
            <Ableton MajorVersion="5">
              <LiveSet>
                <Tracks>
                  <AudioTrack Id="1">
                    <Name><EffectiveName Value="A"/><UserName Value=""/></Name>
                    <DeviceChain><MainSequencer><ClipSlotList><ClipSlot Id="0"><ClipSlot>
                      <Value><AudioClip Id="0" Time="0">
                        <CurrentEnd Value="4" />
                        <TimeSignature><TimeSignatures><RemoteableTimeSignature Id="0">
                          <Numerator Value="7" /><Denominator Value="16" /><Time Value="0" />
                        </RemoteableTimeSignature></TimeSignatures></TimeSignature>
                      </AudioClip></Value>
                    </ClipSlot></ClipSlot></ClipSlotList></MainSequencer></DeviceChain>
                  </AudioTrack>
                </Tracks>
                <MainTrack><DeviceChain><Mixer>
                  <Tempo><Manual Value="128" /></Tempo>
                  <TimeSignature><Manual Value="201" /></TimeSignature>
                </Mixer></DeviceChain></MainTrack>
              </LiveSet>
            </Ableton>
            """
        )
        #expect(document.timeSignature?.displayName == "4/4")
        #expect(document.sessionClipCount == 1)
    }

    @Test("Only the LiveSet-level ScaleInformation is the project key")
    func scaleInformationIsAnchoredToLiveSet() throws {
        let document = try parse(
            """
            <Ableton MajorVersion="5">
              <LiveSet>
                <Tracks>
                  <MidiTrack Id="1">
                    <Name><EffectiveName Value="M"/><UserName Value=""/></Name>
                    <DeviceChain><MainSequencer><ClipSlotList><ClipSlot Id="0"><ClipSlot><Value>
                      <MidiClip Id="0">
                        <CurrentEnd Value="8" />
                        <ScaleInformation><Root Value="7" /><Name Value="23" /></ScaleInformation>
                      </MidiClip>
                    </Value></ClipSlot></ClipSlot></ClipSlotList></MainSequencer></DeviceChain>
                  </MidiTrack>
                </Tracks>
                <GroovePool><Grooves><Groove Id="0"><Clip><Value>
                  <MidiClip Id="1">
                    <ScaleInformation><Root Value="5" /><Name Value="11" /></ScaleInformation>
                  </MidiClip>
                </Value></Clip></Groove></Grooves></GroovePool>
                <ScaleInformation><Root Value="2" /><Name Value="2" /></ScaleInformation>
                <InKey Value="true" />
              </LiveSet>
            </Ableton>
            """
        )
        #expect(document.scaleInformation?.root == 2)
        #expect(document.scaleInformation?.nameIndex == 2)
        #expect(document.key?.displayName == "D Dorian")
        #expect(document.sessionClipCount == 1)
        #expect(document.grooveClipCount == 1)
    }

    @Test("No key when InKey is false, and none for an unknown scale index")
    func keyIsBlankWhenUnknown() throws {
        let notInKey = try parse(
            """
            <Ableton><LiveSet>
              <ScaleInformation><Root Value="0" /><Name Value="0" /></ScaleInformation>
              <InKey Value="false" />
            </LiveSet></Ableton>
            """
        )
        #expect(notInKey.inKey == false)
        #expect(notInKey.key == nil)

        let unknownScale = try parse(
            """
            <Ableton><LiveSet>
              <ScaleInformation><Root Value="0" /><Name Value="99" /></ScaleInformation>
              <InKey Value="true" />
            </LiveSet></Ableton>
            """
        )
        #expect(unknownScale.scaleInformation?.nameIndex == 99)
        #expect(unknownScale.key == nil)

        let unknownRoot = try parse(
            """
            <Ableton><LiveSet>
              <ScaleInformation><Root Value="42" /><Name Value="0" /></ScaleInformation>
              <InKey Value="true" />
            </LiveSet></Ableton>
            """
        )
        #expect(unknownRoot.key == nil)
    }

    @Test("Legacy RootNote and a string scale name")
    func legacyScaleShape() throws {
        let document = try parse(
            """
            <Ableton><LiveSet>
              <ScaleInformation><RootNote Value="9" /><Name Value="Minor" /></ScaleInformation>
              <InKey Value="true" />
            </LiveSet></Ableton>
            """
        )
        #expect(document.scaleInformation?.root == 9)
        #expect(document.scaleInformation?.nameIndex == nil)
        #expect(document.key?.displayName == "A Minor")
    }

    @Test("MasterTrack is accepted where Live 10/11 used it")
    func masterTrackIsAccepted() throws {
        let document = try parse(
            """
            <Ableton MajorVersion="5" Creator="Ableton Live 11.3.21">
              <LiveSet>
                <Tracks/>
                <MasterTrack><DeviceChain><Mixer>
                  <Tempo><Manual Value="174" /></Tempo>
                  <TimeSignature><Manual Value="201" /></TimeSignature>
                </Mixer></DeviceChain></MasterTrack>
              </LiveSet>
            </Ableton>
            """
        )
        #expect(document.tempo == 174)
        #expect(document.timeSignature?.displayName == "4/4")
        #expect(document.mainTrack?.elementName == "MasterTrack")
        #expect(document.trackCount == 0)
    }

    @Test("Only a FileRef whose immediate parent is SampleRef counts as a sample")
    func onlySampleRefChildrenAreSamples() throws {
        let document = try parse(
            """
            <Ableton><LiveSet>
              <Tracks>
                <MidiTrack Id="1">
                  <Name><EffectiveName Value="DRUMS"/><UserName Value=""/></Name>
                  <DeviceChain><DeviceChain><Devices>
                    <DrumGroupDevice>
                      <LastPresetRef><Value><FilePresetRef>
                        <FileRef><RelativePathType Value="1" /><RelativePath Value="" />
                          <Path Value="/Users/nsh/Live 11 Core Library/Preset.adv" /></FileRef>
                      </FilePresetRef></Value></LastPresetRef>
                      <Branches><DrumBranch Id="0"><DeviceChain><MidiToAudioDeviceChain><Devices>
                        <DrumCell>
                          <UserSample><Value><SampleRef Id="0">
                            <FileRef>
                              <RelativePathType Value="3" />
                              <RelativePath Value="Samples/Processed/Crop/kick.wav" />
                              <Path Value="/elsewhere/kick.wav" />
                              <Type Value="2" />
                              <LivePackName Value="" /><LivePackId Value="" />
                              <OriginalFileSize Value="1234" /><OriginalCrc Value="99" />
                              <SourceHint Value="" />
                            </FileRef>
                          </SampleRef></Value></UserSample>
                        </DrumCell>
                      </Devices></MidiToAudioDeviceChain></DeviceChain></DrumBranch></Branches>
                    </DrumGroupDevice>
                    <Limiter>
                      <SourceContext><Value><BranchSourceContext>
                        <OriginalFileRef><FileRef><RelativePathType Value="7" />
                          <Path Value="/Applications/Ableton Live 12 Suite.app/Builtin/Limiter" />
                        </FileRef></OriginalFileRef>
                        <PresetRef><AbletonDefaultPresetRef><FileRef>
                          <Path Value="/Limiter" /></FileRef></AbletonDefaultPresetRef></PresetRef>
                      </BranchSourceContext></Value></SourceContext>
                    </Limiter>
                  </Devices></DeviceChain></DeviceChain>
                </MidiTrack>
              </Tracks>
            </LiveSet></Ableton>
            """
        )
        #expect(document.sampleRefs.count == 1)
        #expect(document.nonSampleFileRefCount == 3)
        let sample = try #require(document.sampleRefs.first)
        #expect(sample.relativePathType == 3)
        #expect(sample.relativePath == "Samples/Processed/Crop/kick.wav")
        #expect(sample.originalFileSize == 1234)
        #expect(sample.originalCrc == 99)

        // The device walk must recurse into racks to reach that sample at all.
        #expect(document.devices.map(\.elementName) == ["DrumGroupDevice", "DrumCell", "Limiter"])
        #expect(document.devices.allSatisfy { $0.isPlugin == false })
        #expect(document.devices.allSatisfy { $0.trackName == "DRUMS" })
    }

    @Test("The direct Uid child wins over the one under Preset/Vst3Preset")
    func vst3UidIsTheDirectChild() throws {
        let document = try parse(
            """
            <Ableton><LiveSet><Tracks>
              <MidiTrack Id="1">
                <Name><EffectiveName Value="Synth"/><UserName Value=""/></Name>
                <DeviceChain><DeviceChain><Devices>
                  <PluginDevice><PluginDesc><Vst3PluginInfo>
                    <Preset><Vst3Preset>
                      <Uid>
                        <Fields.0 Value="1" /><Fields.1 Value="1" />
                        <Fields.2 Value="1" /><Fields.3 Value="1" />
                      </Uid>
                      <Name Value="Wrong Name" />
                    </Vst3Preset></Preset>
                    <Name Value="Right Name" />
                    <Uid>
                      <Fields.0 Value="-290184549" /><Fields.1 Value="3295186" />
                      <Fields.2 Value="7612914" /><Fields.3 Value="7187282" />
                    </Uid>
                    <DeviceType Value="1" />
                  </Vst3PluginInfo></PluginDesc></PluginDevice>
                </Devices></DeviceChain></DeviceChain>
              </MidiTrack>
            </Tracks></LiveSet></Ableton>
            """
        )
        #expect(document.plugins.count == 1)
        let plugin = try #require(document.plugins.first)
        #expect(plugin.name == "Right Name")
        #expect(plugin.uid == "EEB4229B003247D2007429F2006DAB52")
        #expect(plugin.identity.deviceType == 1)
    }

    @Test("A VST2 plugin reports its PlugName")
    func vst2PlugName() throws {
        let document = try parse(
            """
            <Ableton><LiveSet><Tracks>
              <AudioTrack Id="1">
                <Name><EffectiveName Value="Bus"/><UserName Value=""/></Name>
                <DeviceChain><DeviceChain><Devices>
                  <PluginDevice><PluginDesc><VstPluginInfo>
                    <PlugName Value="Old Compressor" />
                    <UniqueId Value="1097754472" /><!-- 0x416E6768 -->

                  </VstPluginInfo></PluginDesc></PluginDevice>
                </Devices></DeviceChain></DeviceChain>
              </AudioTrack>
            </Tracks></LiveSet></Ableton>
            """
        )
        let plugin = try #require(document.plugins.first)
        #expect(plugin.format == .vst2)
        #expect(plugin.name == "Old Compressor")
        #expect(plugin.uid == "Angh")
    }

    @Test("Group tracks and TrackGroupId")
    func groupedTracks() throws {
        let document = try parse(
            """
            <Ableton><LiveSet><Tracks>
              <GroupTrack Id="10">
                <Name><EffectiveName Value="Bus"/><UserName Value=""/></Name>
                <Color Value="3" /><TrackGroupId Value="-1" />
              </GroupTrack>
              <AudioTrack Id="11">
                <Name><EffectiveName Value="Kick"/><UserName Value=""/></Name>
                <Color Value="4" /><TrackGroupId Value="10" />
              </AudioTrack>
            </Tracks></LiveSet></Ableton>
            """
        )
        #expect(document.trackCount == 2)
        #expect(document.tracks[0].kind == .group)
        #expect(document.tracks[0].isGrouped == false)
        #expect(document.tracks[1].kind == .audio)
        #expect(document.tracks[1].trackGroupId == 10)
        #expect(document.tracks[1].isGrouped)
    }

    @Test("Rejects a document without an Ableton root")
    func rejectsForeignRoot() {
        #expect(throws: ALSParseError.missingAbletonRoot) {
            try ALSParser.parse(xml: Data("<plist><dict/></plist>".utf8))
        }
    }

    @Test("Reports malformed XML")
    func reportsMalformedXML() {
        #expect(throws: (any Error).self) {
            try ALSParser.parse(xml: Data("<Ableton><LiveSet>".utf8))
        }
    }
}
