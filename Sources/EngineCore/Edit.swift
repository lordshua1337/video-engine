import Foundation

public enum Edit: Codable {
    case addSequence(Sequence)
    case branch(UUID, String, UUID, Canvas?)
    case setSequence(UUID, String, Canvas)
    case setReel(UUID, ReelSettings?)
    case setEditorial(Editorial)
    case registerAsset(Asset)
    case addTrack(UUID, Track)
    case updateTrack(UUID, Track)
    case insert(UUID, Clip)
    case replace(UUID, Clip)
    case setMotion(UUID, UUID, [MotionChannel])
    case remove(UUID, UUID)
    case split(UUID, UUID, Int, UUID)
    case rippleDelete(UUID, Int, Int)
    case addMarker(UUID, Marker)
    case removeMarker(UUID, UUID)

    public func apply(to project: inout Project) throws {
        switch self {
        case let .addSequence(sequence):
            project.sequences.append(sequence)
        case let .branch(source, name, id, canvas):
            var child = try get(source, from: project)
            child.id = id
            child.name = name
            if let canvas {
                child.canvas = canvas
                if canvas != .portrait { child.reel = nil }
            }
            project.sequences.append(child)
        case let .setSequence(id, name, canvas):
            try mutate(id, in: &project) { $0.name = name; $0.canvas = canvas }
        case let .setReel(id, settings):
            try mutate(id, in: &project) { $0.reel = settings }
        case let .setEditorial(editorial):
            project.editorial = editorial
        case let .registerAsset(asset):
            if let existing = project.assets[asset.id], existing.file != asset.file {
                throw StudioError.conflict("This asset was independently imported. Reload the current version.")
            }
            project.assets[asset.id] = project.assets[asset.id] ?? asset
        case let .addTrack(id, track):
            try mutate(id, in: &project) { $0.tracks.append(track) }
        case let .updateTrack(id, track):
            try mutate(id, in: &project) { sequence in
                guard let index = sequence.tracks.firstIndex(where: { $0.id == track.id }),
                      sequence.tracks[index].role == track.role else {
                    throw StudioError.invalid("This track does not exist or has a different media type.")
                }
                sequence.tracks[index] = track
            }
        case let .insert(id, clip):
            try mutate(id, in: &project) { sequence in
                try unlocked(clip.track, in: sequence)
                sequence.clips.append(clip)
            }
        case let .replace(id, clip):
            try mutate(id, in: &project) { sequence in
                let index = try clipIndex(clip.id, in: sequence)
                try unlocked(sequence.clips[index].track, in: sequence)
                try unlocked(clip.track, in: sequence)
                sequence.clips[index] = clip
            }
        case let .setMotion(id, clip, channels):
            try mutate(id, in: &project) { sequence in
                let index = try clipIndex(clip, in: sequence)
                try unlocked(sequence.clips[index].track, in: sequence)
                sequence.clips[index].motion = channels.isEmpty ? nil : channels
            }
        case let .remove(id, clip):
            try mutate(id, in: &project) { sequence in
                let index = try clipIndex(clip, in: sequence)
                try unlocked(sequence.clips[index].track, in: sequence)
                sequence.clips.remove(at: index)
            }
        case let .split(id, clip, frame, newID):
            let sources = project.assets
            try mutate(id, in: &project) { sequence in
                let original = sequence.clips[try clipIndex(clip, in: sequence)]
                guard frame > original.start, frame < original.end else {
                    throw StudioError.invalid("Split inside the clip.")
                }
                let group = sequence.clips.indices.filter {
                    let item = sequence.clips[$0]
                    return item.id == clip || (original.link != nil && original.link == item.link &&
                                              item.start < frame && item.end > frame)
                }
                let newLink: UUID? = original.link == nil ? nil : newID
                var secondHalves: [Clip] = []
                for (position, index) in group.enumerated() {
                    let item = sequence.clips[index]
                    try unlocked(item.track, in: sequence)
                    let leftDuration = frame - item.start
                    let rightDuration = item.end - frame
                    guard item.motion?.isEmpty != false else {
                        throw StudioError.invalid("A split across animated layers requires a motion-aware split. Remove the animation or use separate layers.")
                    }
                    guard item.appearance.fadeIn <= leftDuration, item.appearance.fadeOut <= rightDuration else {
                        throw StudioError.invalid("The split crosses a fade. Move the split or revise the fade first.")
                    }
                    sequence.clips[index].duration = leftDuration
                    sequence.clips[index].appearance.fadeOut = 0
                    var right = item
                    if item.id == clip {
                        right.id = newID
                    } else {
                        var bytes = newID.uuid
                        bytes.14 = UInt8((position + 1) >> 8)
                        bytes.15 = UInt8(truncatingIfNeeded: position + 1)
                        right.id = UUID(uuid: bytes)
                    }
                    right.link = newLink
                    right.start = frame
                    right.duration = rightDuration
                    right.appearance.fadeIn = 0
                    if let asset = item.asset, sources[asset]?.kind != .image {
                        right.source += sequence.rate.seconds(leftDuration) * item.playbackRate
                    }
                    secondHalves.append(right)
                }
                sequence.clips.append(contentsOf: secondHalves)
            }
        case let .rippleDelete(id, start, end):
            try mutate(id, in: &project) { sequence in
                guard start >= 0, start < end, end <= sequence.duration else {
                    throw StudioError.invalid("The ripple range falls outside the sequence.")
                }
                let impacted = sequence.clips.filter { $0.end > start }
                for clip in impacted {
                    try unlocked(clip.track, in: sequence)
                    guard (clip.end <= end && clip.start >= start) || clip.start >= end else {
                        throw StudioError.invalid("Split clips at the ripple boundaries before deleting.")
                    }
                }
                sequence.clips.removeAll { $0.start >= start && $0.end <= end }
                let shift = end - start
                for index in sequence.clips.indices where sequence.clips[index].start >= end {
                    sequence.clips[index].start -= shift
                }
                sequence.markers.removeAll { $0.frame >= start && $0.frame < end }
                for index in sequence.markers.indices where sequence.markers[index].frame >= end {
                    sequence.markers[index].frame -= shift
                }
            }
        case let .addMarker(id, marker):
            try mutate(id, in: &project) { $0.markers.append(marker) }
        case let .removeMarker(id, marker):
            try mutate(id, in: &project) { $0.markers.removeAll { $0.id == marker } }
        }
    }

    private func get(_ id: UUID, from project: Project) throws -> Sequence {
        guard let sequence = project.sequences.first(where: { $0.id == id }) else {
            throw StudioError.invalid("Unknown sequence.")
        }
        return sequence
    }

    private func mutate(_ id: UUID, in project: inout Project, _ body: (inout Sequence) throws -> Void) throws {
        guard let index = project.sequences.firstIndex(where: { $0.id == id }) else {
            throw StudioError.invalid("Unknown sequence.")
        }
        try body(&project.sequences[index])
    }

    private func unlocked(_ id: UUID, in sequence: Sequence) throws {
        guard let track = sequence.tracks.first(where: { $0.id == id }), !track.locked else {
            throw StudioError.conflict("The destination track is missing or locked.")
        }
    }

    private func clipIndex(_ id: UUID, in sequence: Sequence) throws -> Int {
        guard let index = sequence.clips.firstIndex(where: { $0.id == id }) else {
            throw StudioError.invalid("Unknown clip.")
        }
        return index
    }
}

public struct Snapshot: Codable, Equatable {
    public var revision: Int64
    public var label: String
    public var project: Project
}
