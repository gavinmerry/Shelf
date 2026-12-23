import Foundation

/// Turns a parsed `.als` and its resolved samples into the rows the store writes (DESIGN.md 9).
public enum SetRecordBuilder {
    /// `contentHash` is the SHA-256 of the file's bytes. The caller supplies it because it has
    /// already read the whole file to parse it (DESIGN.md 4.5): it is the identity of one *save*,
    /// and it is what keeps the save log free of duplicate rows when a set is re-parsed.
    public static func setScanInput(
        document: ALSDocument,
        resolution: ALSSampleResolution,
        file: DiscoveredFile,
        isBackup: Bool,
        contentHash: String? = nil
    ) -> SetScanInput {
        SetScanInput(
            setFile: record(
                document: document,
                resolution: resolution,
                file: file,
                isBackup: isBackup,
                contentHash: contentHash),
            samples: resolution.samples.map(sampleRecord),
            plugins: document.plugins.map(pluginRecord),
            contentParsed: true)
    }

    public static func record(
        document: ALSDocument,
        resolution: ALSSampleResolution,
        file: DiscoveredFile,
        isBackup: Bool,
        contentHash: String? = nil
    ) -> SetFileRecord {
        SetFileRecord(
            path: PathKey.make(file.url),
            isBackup: isBackup,
            size: file.size,
            mtime: file.modified.timeIntervalSince1970,
            contentHash: contentHash,
            // DESIGN.md 4.2: `Creator` is the saved-in version, shown verbatim.
            liveVersion: document.version.creator,
            tempo: document.tempo,
            timeSig: document.timeSignature?.displayName,
            keyRoot: document.key?.root,
            keyScale: document.key?.scaleIndex,
            inKey: document.inKey,
            trackCount: document.trackCount,
            sceneCount: document.sceneCount,
            arrangementEndBeats: document.arrangementEndBeats,
            parsedJSON: details(document: document, resolution: resolution).json)
    }

    /// The row for a set that could not be parsed, or that the app has not parsed yet. `trackCount`
    /// stays nil, which is what marks the row as "never parsed" so a later run retries it.
    public static func unparsedRecord(file: DiscoveredFile, isBackup: Bool) -> SetFileRecord {
        SetFileRecord(
            path: PathKey.make(file.url),
            isBackup: isBackup,
            size: file.size,
            mtime: file.modified.timeIntervalSince1970)
    }

    public static func details(
        document: ALSDocument,
        resolution: ALSSampleResolution
    ) -> SetParsedDetails {
        SetParsedDetails(
            sessionClipCount: document.sessionClipCount,
            arrangementClipCount: document.arrangementClipCount,
            grooveClipCount: document.grooveClipCount,
            audioTrackCount: document.tracks.filter { $0.kind == .audio }.count,
            midiTrackCount: document.tracks.filter { $0.kind == .midi }.count,
            groupTrackCount: document.tracks.filter { $0.kind == .group }.count,
            returnTrackCount: document.tracks.filter { $0.kind == .returnTrack }.count,
            trackNames: document.tracks.map(\.name),
            uniqueSampleCount: resolution.uniqueCount,
            sampleRefCount: resolution.referenceCount,
            missingSampleCount: resolution.missingCount,
            keyName: document.key?.displayName,
            arrangementLengthSeconds: document.arrangementLengthSeconds)
    }

    static func sampleRecord(_ sample: ALSResolvedSample) -> SampleRefRecord {
        SampleRefRecord(
            path: sample.reference.path,
            relativePath: sample.reference.relativePath,
            relativePathType: sample.reference.relativePathType,
            resolvedPath: sample.resolvedPath,
            status: status(sample.location),
            originalSize: sample.reference.originalFileSize,
            originalCrc: sample.reference.originalCrc)
    }

    static func status(_ location: ALSSampleLocation) -> SampleRefRecord.Status {
        switch location {
        case .inProject: .inProject
        case .library: .library
        case .corePackOrLibrary: .pack
        case .missing: .missing
        case .unspecified: .unspecified
        }
    }

    static func pluginRecord(_ plugin: ALSPlugin) -> PluginUseRecord {
        var names: [String] = []
        for instance in plugin.instances {
            guard let name = instance.trackName, !name.isEmpty, !names.contains(name) else { continue }
            names.append(name)
        }
        return PluginUseRecord(
            format: format(plugin.format),
            name: plugin.name,
            maker: plugin.identity.manufacturer,
            uidOrCodes: plugin.uid,
            count: plugin.instances.count,
            trackNames: names)
    }

    static func format(_ format: ALSPluginFormat) -> PluginUseRecord.Format {
        switch format {
        case .vst3: .vst3
        case .audioUnit: .audioUnit
        case .vst2: .vst2
        }
    }
}
