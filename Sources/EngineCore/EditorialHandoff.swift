import Foundation

public enum EditorialHandoff {
    public static func write(store: Store, snapshot: Snapshot, sequence: Sequence, destination: URL) throws {
        let files = FileManager.default
        guard snapshot.project.sequences.contains(sequence) else {
            throw StudioError.invalid("The handoff sequence does not belong to the selected revision.")
        }
        guard !files.fileExists(atPath: destination.path) else {
            throw StudioError.conflict("The editorial handoff destination already exists.")
        }
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".handoff-\(UUID())")
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        let mediaDirectory = stage.appendingPathComponent("Media")
        try files.createDirectory(at: mediaDirectory, withIntermediateDirectories: false)

        let byTrack = Dictionary(grouping: sequence.clips, by: \.track)
        guard sequence.clips.contains(where: { $0.asset != nil }) else {
            throw StudioError.invalid("Add a picture or audio clip before exporting an editorial handoff.")
        }
        var copied = Set<String>()
        var tracks: [[String: Any]] = []
        let fps = sequence.rate.value
        for track in sequence.tracks where track.role != .caption {
            let ordered = (byTrack[track.id] ?? []).sorted {
                if $0.start != $1.start { return $0.start < $1.start }
                return $0.id.uuidString < $1.id.uuidString
            }
            var lanes = [Lane()]
            for clip in ordered {
                guard clip.playbackRate == 1 else {
                    throw StudioError.invalid("Editorial handoff needs clips at normal speed. Bake the retimed clip on \(track.name) before exporting.")
                }
                guard let id = clip.asset, let asset = snapshot.project.assets[id] else {
                    throw StudioError.invalid("An editorial handoff clip has no matching source.")
                }
                if copied.insert(id).inserted {
                    let copy = mediaDirectory.appendingPathComponent(asset.file)
                    try files.copyItem(at: store.media(for: asset), to: copy)
                    guard try MediaTools.sha256(copy) == id else {
                        throw StudioError.io("Media changed while preparing the handoff: \(asset.name).")
                    }
                }
                let lane: Int
                if let reusable = lanes.firstIndex(where: { $0.end <= clip.start }) {
                    lane = reusable
                } else {
                    lane = lanes.count
                    lanes.append(Lane())
                }
                lanes[lane].appendGap(until: clip.start, fps: fps)
                lanes[lane].items.append(try mediaClip(clip, asset: asset, fps: fps))
                lanes[lane].end = clip.end
            }
            for index in lanes.indices {
                lanes[index].appendGap(until: sequence.duration, fps: fps)
                let name = index == 0 ? track.name : "\(track.name) • \(index + 1)"
                var item = baseItem("Track.1", name: name, enabled: track.enabled, metadata: [
                    "video_engine": ["track_id": track.id.uuidString, "locked": track.locked, "lane": index],
                ])
                item["kind"] = track.role == .audio ? "Audio" : "Video"
                item["children"] = lanes[index].items
                tracks.append(item)
            }
        }

        let markers = sequence.markers.sorted { $0.frame < $1.frame }.map { marker -> [String: Any] in
            [
                "OTIO_SCHEMA": "Marker.2", "name": marker.name, "comment": "", "color": "GREEN",
                "marked_range": range(Double(marker.frame), 0, fps: fps),
                "metadata": ["video_engine": ["id": marker.id.uuidString, "kind": marker.kind.rawValue]],
            ]
        }
        var stack = baseItem("Stack.1", name: "Tracks")
        stack["markers"] = markers
        stack["children"] = tracks
        let timeline: [String: Any] = [
            "OTIO_SCHEMA": "Timeline.1", "name": sequence.name, "global_start_time": time(0, fps: fps),
            "tracks": stack,
            "metadata": ["video_engine": [
                "schema": 1, "revision": snapshot.revision, "sequence_id": sequence.id.uuidString,
                "frame_rate": sequence.rate.expression, "width": sequence.canvas.width, "height": sequence.canvas.height,
                "duration_frames": sequence.duration,
            ]],
        ]
        let data = try JSONSerialization.data(withJSONObject: timeline, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: stage.appendingPathComponent("timeline.otio"), options: .withoutOverwriting)
        let captions = Captions.srt(sequence)
        if !captions.isEmpty {
            try Data(captions.utf8).write(to: stage.appendingPathComponent("captions.srt"), options: .withoutOverwriting)
        }
        try files.moveItem(at: stage, to: destination)
    }

    private struct Lane {
        var items: [[String: Any]] = []
        var end = 0

        mutating func appendGap(until frame: Int, fps: Double) {
            guard frame > end else { return }
            var gap = EditorialHandoff.baseItem("Gap.1", name: "")
            gap["source_range"] = EditorialHandoff.range(0, Double(frame - end), fps: fps)
            items.append(gap)
            end = frame
        }
    }

    private static func mediaClip(_ clip: Clip, asset: Asset, fps: Double) throws -> [String: Any] {
        let clipData = try JSONSerialization.jsonObject(with: StudioJSON.encode(clip))
        var item = baseItem("Clip.2", name: asset.name, metadata: ["video_engine": clipData])
        item["source_range"] = range(clip.source * fps, Double(clip.duration), fps: fps)
        var reference: [String: Any] = [
            "OTIO_SCHEMA": "ExternalReference.1", "name": asset.name, "metadata": [:],
            "available_image_bounds": NSNull(), "available_range": NSNull(), "target_url": "Media/\(asset.file)",
        ]
        if let seconds = asset.duration, asset.kind != .image {
            reference["available_range"] = range(0, seconds * fps, fps: fps)
        }
        item["media_references"] = ["DEFAULT_MEDIA": reference]
        item["active_media_reference_key"] = "DEFAULT_MEDIA"
        return item
    }

    private static func baseItem(
        _ schema: String, name: String, enabled: Bool = true, metadata: [String: Any] = [:]
    ) -> [String: Any] {
        [
            "OTIO_SCHEMA": schema, "name": name, "metadata": metadata, "enabled": enabled,
            "color": NSNull(), "source_range": NSNull(), "effects": [], "markers": [],
        ]
    }

    private static func time(_ value: Double, fps: Double) -> [String: Any] {
        ["OTIO_SCHEMA": "RationalTime.1", "value": value, "rate": fps]
    }

    private static func range(_ start: Double, _ duration: Double, fps: Double) -> [String: Any] {
        ["OTIO_SCHEMA": "TimeRange.1", "start_time": time(start, fps: fps), "duration": time(duration, fps: fps)]
    }
}
