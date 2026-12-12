import Foundation

public enum Captions {
    public static func srt(_ sequence: Sequence) -> String {
        let tracks = Set(sequence.tracks.filter { $0.role == .caption && $0.enabled }.map(\.id))
        return sequence.clips.filter { tracks.contains($0.track) }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.id.uuidString < $1.id.uuidString
        }.enumerated().map { index, clip in
            "\(index + 1)\n\(timestamp(clip.start, rate: sequence.rate)) --> \(timestamp(clip.end, rate: sequence.rate))\n\(clip.text ?? "")\n"
        }.joined(separator: "\n")
    }

    public static func write(_ sequence: Sequence, to path: URL) throws {
        try Data(srt(sequence).utf8).write(to: path, options: .withoutOverwriting)
    }

    private static func timestamp(_ frame: Int, rate: Rate) -> String {
        let milliseconds = Int((rate.seconds(frame) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", milliseconds / 3_600_000,
                      milliseconds / 60_000 % 60, milliseconds / 1000 % 60, milliseconds % 1000)
    }
}

public enum Packages {
    public static func write(store: Store, snapshot: Snapshot, destination: URL) throws {
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else {
            throw StudioError.conflict("The package destination already exists.")
        }
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".package-\(UUID().uuidString)")
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        let copy = try Store(stage, create: snapshot.project)
        for asset in snapshot.project.assets.values {
            let source = try store.media(for: asset)
            guard try MediaTools.sha256(source) == asset.id else {
                throw StudioError.io("Changed media cannot be packaged: \(asset.name).")
            }
            try files.copyItem(at: source, to: copy.mediaDirectory.appendingPathComponent(asset.file))
        }
        let scenes = store.root.appendingPathComponent("broll")
        if files.fileExists(atPath: scenes.path) {
            _ = try BRoll.list(store)
            try files.copyItem(at: scenes, to: stage.appendingPathComponent("broll"))
        }
        try StudioJSON.encode(snapshot).write(to: stage.appendingPathComponent("snapshot.json"))
        guard try copy.read().project == snapshot.project else { throw StudioError.io("Project package readback failed.") }
        try files.moveItem(at: stage, to: destination)
    }
}
