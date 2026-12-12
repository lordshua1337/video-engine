import Foundation

public struct BRollSettings {
    public let runner: URL
    public let archive: URL

    public init(runner: URL, archive: URL) {
        self.runner = runner; self.archive = archive
    }

    public static var environment: BRollSettings? {
        let env = ProcessInfo.processInfo.environment
        guard let runner = env["VIDEO_ENGINE_BROLL_RUNNER"], let archive = env["VIDEO_ENGINE_BROLL_ARCHIVE"] else { return nil }
        return BRollSettings(runner: URL(fileURLWithPath: runner), archive: URL(fileURLWithPath: archive))
    }
}

public struct ScreenScene: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var format: String
    public var frames: Int
    public var config: Data
}

public enum BRoll {
    private static let formats = ["16:9", "9:16", "1:1"]
    private static let stages = ["entrance", "develop", "focus", "support", "exit"]

    public static func importConfig(from source: URL, name: String, into store: Store) throws -> ScreenScene {
        try save(config: Data(contentsOf: source), name: name, into: store)
    }

    public static func save(config data: Data, name: String, into store: Store) throws -> ScreenScene {
        guard data.count <= 1_048_576, (1...160).contains(name.count),
              let config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let format = config["format"] as? String, formats.contains(format),
              let timing = config["timing"] as? [String: Any] else {
            throw StudioError.invalid("Select a B-Roll Studio JSON configuration with an explicit format and timing.")
        }
        let times = try stages.map { stage -> Double in
            guard let time = timing[stage] as? Double, time.isFinite, (0...60).contains(time) else {
                throw StudioError.invalid("Invalid B-roll timing for \(stage).")
            }
            return time
        }
        let frames = Int((times.reduce(0, +) * 25).rounded())
        guard (1...1500).contains(frames) else { throw StudioError.invalid("B-roll must be between one frame and 60 seconds.") }
        let scene = ScreenScene(id: UUID().uuidString.lowercased(), name: name, format: format, frames: frames, config: data)
        let directory = store.root.appendingPathComponent("broll", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try StudioJSON.encode(scene).write(to: directory.appendingPathComponent(scene.id + ".json"), options: .withoutOverwriting)
        return scene
    }

    public static func list(_ store: Store) throws -> [ScreenScene] {
        let directory = store.root.appendingPathComponent("broll", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            .filter { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil && $0.pathExtension == "json" }
            .map { path in
                let type = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard type.isRegularFile == true, type.isSymbolicLink != true else {
                    throw StudioError.invalid("B-roll scene must be stored as a regular file.")
                }
                return try StudioJSON.decode(ScreenScene.self, from: Data(contentsOf: path))
            }.sorted { $0.name < $1.name }
    }

    public static func render(_ id: String, store: Store, destination: URL, settings: BRollSettings? = .environment,
                              control: RenderControl? = nil) throws {
        guard let scene = try list(store).first(where: { $0.id == id }) else {
            throw StudioError.invalid("No scene has that ID.")
        }
        guard let settings else {
            throw StudioError.io("Set the local B-roll adapter and its approved authoring archive before rendering.")
        }
        guard destination.pathExtension.lowercased() == "mov",
              !FileManager.default.fileExists(atPath: destination.path) else {
            throw StudioError.invalid("Choose a new .mov path for the B-roll plate.")
        }
        let temp = URL.temporaryDirectory.appendingPathComponent("screen-scene-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: temp) }
        let project = try store.read().project
        let references = try assetReferences(JSONSerialization.jsonObject(with: scene.config))
        var allowed: [String: String] = [:]
        for id in references {
            guard let asset = project.assets[id] else { throw StudioError.invalid("Import the scene's referenced media first.") }
            let file = try store.media(for: asset)
            guard try MediaTools.sha256(file) == id else { throw StudioError.io("The scene source media changed.") }
            allowed[id] = file.path
        }
        struct Payload: Encodable {
            let scene: ScreenScene
            let assets: [String: String]
        }
        try StudioJSON.encode(Payload(scene: scene, assets: allowed)).write(to: temp, options: .withoutOverwriting)
        try MediaTools.run("node", [settings.runner.path, settings.archive.path, temp.path, destination.path], monitor: control)
        let decoded = try MediaTools.probe(destination, countFrames: true, monitor: control)
        guard decoded.video?.nb_read_frames.flatMap(Int.init) == scene.frames else {
            throw StudioError.io("The B-roll plate did not decode to the specified frame count.")
        }
    }

    private static func assetReferences(_ value: Any) throws -> Set<String> {
        var result = Set<String>()
        if let array = value as? [Any] {
            for item in array { try result.formUnion(assetReferences(item)) }
        } else if let object = value as? [String: Any] {
            for (key, item) in object {
                if (key == "src" || key == "image"), let link = item as? String, !link.isEmpty {
                    guard link.hasPrefix("asset:") else { throw StudioError.invalid("Link B-roll to imported project assets.") }
                    result.insert(String(link.dropFirst(6)))
                } else {
                    try result.formUnion(assetReferences(item))
                }
            }
        }
        return result
    }
}
