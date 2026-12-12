import EngineCore
import Foundation

struct Input {
    let words: [String]
    func at(_ position: Int, _ name: String) throws -> String {
        guard words.indices.contains(position) else { throw StudioError.invalid("Missing \(name). Run video-engine help.") }
        return words[position]
    }
    func option(_ key: String) throws -> String? {
        guard let index = words.firstIndex(of: key) else { return nil }
        return try at(index + 1, key)
    }
    func int(_ value: String) throws -> Int {
        guard let parsed = Int(value) else { throw StudioError.invalid("Expected an integer, received \(value).") }
        return parsed
    }
    func url(_ position: Int, _ name: String) throws -> URL { URL(fileURLWithPath: try at(position, name)) }
    func store() throws -> Store { try Store(url(1, "project directory")) }
}

struct RenderResult: Encodable { let output: String; let receipt: RenderReceipt }
struct ToolInfo: Encodable { let name: String; let installed: Bool }

func emit<T: Encodable>(_ value: T) throws {
    try FileHandle.standardOutput.write(contentsOf: StudioJSON.encode(value))
    print()
}

func select(_ value: String, from snapshot: Snapshot) throws -> Sequence {
    if let id = UUID(uuidString: value), let result = snapshot.project.sequences.first(where: { $0.id == id }) { return result }
    let matches = snapshot.project.sequences.filter { $0.name == value }
    guard matches.count == 1 else { throw StudioError.invalid("Use a unique sequence name or its UUID.") }
    return matches[0]
}

func defaultScratch() -> URL {
    URL.temporaryDirectory.appendingPathComponent("video-engine-\(getuid())", isDirectory: true)
}

func runStudioCLI() async throws {
    let input = Input(words: Array(CommandLine.arguments.dropFirst()))
    switch input.words.first ?? "help" {
    case "help", "--help", "-h":
        print("""
        Video Engine
        doctor
        fixture PROJECT
        create PROJECT NAME
        inspect PROJECT [--revision NUMBER]
        import PROJECT MEDIA [--base NUMBER] [--origin imported|captured|simulation|generated] [--credit TEXT]
        edit PROJECT BASE COMMANDS.json [--label TEXT]
        undo PROJECT BASE
        redo PROJECT BASE
        package PROJECT DESTINATION [--revision NUMBER]
        editorial-handoff PROJECT SEQUENCE DESTINATION [--revision NUMBER]
        captions PROJECT SEQUENCE DESTINATION.srt
        reel-check PROJECT SEQUENCE [--revision NUMBER]
        analyze MEDIA
        transcribe MEDIA WHISPER_CLI MODEL DESTINATION.json [--language en]
        find-phrase TRANSCRIPT.json "spoken phrase"
        captions-from PROJECT SEQUENCE AUDIO_CLIP_ID TRANSCRIPT.json CAPTION_TRACK_ID [--base NUMBER]
        render PROJECT SEQUENCE DESTINATION.mp4 [--revision NUMBER] [--from FRAME] [--to FRAME]
               [--proxy] [--hardware] [--scratch DIRECTORY]
        broll-import PROJECT CONFIG.json NAME
        broll-render PROJECT SCENE_ID OUTPUT.mov
        worker WORKSPACE PORT TOKEN_FILE [--scratch DIRECTORY] [--project PROJECT_ID]
        remote HTTPS_URL TOKEN_FILE get /v1/PATH
        remote HTTPS_URL TOKEN_FILE post /v1/PATH BODY.json
        remote HTTPS_URL TOKEN_FILE import PROJECT_ID BASE MEDIA
        remote HTTPS_URL TOKEN_FILE download JOB_ID NEW_DESTINATION
        """)
    case "doctor":
        try emit(["ffmpeg", "ffprobe", "swift", "tailscale"].map {
            ToolInfo(name: $0, installed: (try? MediaTools.executable($0)) != nil)
        })
    case "fixture":
        try emit(Fixtures.create(at: input.url(1, "project directory")))
    case "create":
        try emit(Store(input.url(1, "project directory"), create: Project(input.at(2, "project name"))).read())
    case "inspect":
        let revision = try input.option("--revision").map { Int64(try input.int($0)) }
        try emit(input.store().read(revision: revision))
    case "import":
        let store = try input.store()
        let base = try input.option("--base").map { Int64(try input.int($0)) } ?? store.read().revision
        let originName = try input.option("--origin") ?? "imported"
        guard let origin = AssetOrigin(rawValue: originName) else { throw StudioError.invalid("Unknown asset origin.") }
        try emit(MediaTools.importFile(input.url(2, "media path"), into: store, base: base,
                                       origin: origin, credit: input.option("--credit") ?? ""))
    case "edit":
        let edits = try StudioJSON.decode([Edit].self, from: Data(contentsOf: input.url(3, "command file")))
        try emit(input.store().apply(edits, base: Int64(input.int(input.at(2, "base revision"))),
                                     label: input.option("--label") ?? "Operator edit"))
    case "undo":
        try emit(input.store().undo(base: Int64(input.int(input.at(2, "base revision")))))
    case "redo":
        try emit(input.store().redo(base: Int64(input.int(input.at(2, "base revision")))))
    case "package":
        let store = try input.store()
        let revision = try input.option("--revision").map { Int64(try input.int($0)) }
        let snapshot = try store.read(revision: revision)
        try Packages.write(store: store, snapshot: snapshot, destination: input.url(2, "package destination"))
        try emit(snapshot)
    case "editorial-handoff":
        let store = try input.store()
        let revision = try input.option("--revision").map { Int64(try input.int($0)) }
        let snapshot = try store.read(revision: revision)
        let sequence = try select(input.at(2, "sequence"), from: snapshot)
        let destination = try input.url(3, "editorial handoff directory")
        try EditorialHandoff.write(store: store, snapshot: snapshot, sequence: sequence, destination: destination)
        try emit(["output": destination.path, "revision": String(snapshot.revision), "sequence": sequence.id.uuidString])
    case "captions-from":
        let store = try input.store()
        let current = try store.read()
        let sequence = try select(input.at(2, "sequence"), from: current)
        guard let clip = UUID(uuidString: try input.at(3, "audio clip ID")),
              let track = UUID(uuidString: try input.at(5, "caption track ID")) else {
            throw StudioError.invalid("Use the audio clip and caption track UUIDs from inspect.")
        }
        let transcript = try StudioJSON.decode(Transcript.self, from: Data(contentsOf: input.url(4, "transcript")))
        let base = try input.option("--base").map { Int64(try input.int($0)) } ?? current.revision
        let edits = try transcript.captionEdits(in: sequence, from: clip, to: track)
        try emit(store.apply(edits, base: base, label: "Create editable captions from transcript"))
    case "transcribe":
        let result = try Speech.transcribe(input.url(1, "media"), executable: input.url(2, "Whisper executable"),
                                           model: input.url(3, "model"), language: input.option("--language") ?? "en")
        let path = try input.url(4, "transcript output")
        try StudioJSON.encode(result).write(to: path, options: .withoutOverwriting)
        try emit(["output": path.path, "segments": String(result.segments.count)])
    case "find-phrase":
        let transcript = try StudioJSON.decode(Transcript.self, from: Data(contentsOf: input.url(1, "transcript")))
        try emit(transcript.matches(input.at(2, "spoken phrase")))
    case "analyze":
        try emit(Analysis.signals(input.url(1, "media")))
    case "captions":
        let snapshot = try input.store().read()
        let sequence = try select(input.at(2, "sequence"), from: snapshot)
        let path = try input.url(3, "caption destination")
        try Captions.write(sequence, to: path)
        try emit(["captions": path.path])
    case "reel-check":
        let store = try input.store()
        let revision = try input.option("--revision").map { Int64(try input.int($0)) }
        let snapshot = try store.read(revision: revision)
        let sequence = try select(input.at(2, "sequence"), from: snapshot)
        try emit(Reels.check(sequence, snapshot: snapshot, store: store))
    case "render":
        let store = try input.store()
        let revision = try input.option("--revision").map { Int64(try input.int($0)) }
        let snapshot = try store.read(revision: revision)
        let sequence = try select(input.at(2, "sequence"), from: snapshot)
        let destination = try input.url(3, "output")
        let start = try input.option("--from").map(input.int) ?? 0
        let end = try input.option("--to").map(input.int)
        let scratch = try input.option("--scratch").map { URL(fileURLWithPath: $0) } ?? defaultScratch()
        let request = RenderRequest(sequence: sequence.id, from: start, to: end, proxy: input.words.contains("--proxy"),
                                    encoder: input.words.contains("--hardware") ? .videoToolbox : .software)
        let receipt = try Renderer(scratch: scratch).render(request, snapshot: snapshot, store: store, to: destination)
        try emit(RenderResult(output: destination.path, receipt: receipt))
    case "broll-import":
        let store = try input.store()
        try emit(BRoll.importConfig(from: input.url(2, "B-roll JSON"), name: input.at(3, "scene name"), into: store))
    case "broll-render":
        let store = try input.store()
        let id = try input.at(2, "scene ID")
        let path = try input.url(3, "output")
        try BRoll.render(id, store: store, destination: path)
        try emit(["output": path.path])
    case "remote":
        guard let base = URL(string: try input.at(1, "Studio URL")) else {
            throw StudioError.invalid("Invalid Studio URL.")
        }
        let client = try StudioClient(base: base, tokenFile: input.url(2, "token file"))
        switch try input.at(3, "operator command") {
        case "get":
            try FileHandle.standardOutput.write(contentsOf: await client.get(input.at(4, "API path")))
            print()
        case "post":
            let body = try Data(contentsOf: input.url(5, "JSON file"))
            try FileHandle.standardOutput.write(contentsOf: await client.post(input.at(4, "API path"), json: body))
            print()
        case "import":
            guard let id = UUID(uuidString: try input.at(4, "project ID")) else {
                throw StudioError.invalid("Invalid project ID.")
            }
            let data = try await client.importMedia(input.url(6, "media"), to: id, base: Int64(input.int(input.at(5, "base revision"))))
            try FileHandle.standardOutput.write(contentsOf: data)
            print()
        case "download":
            guard let id = UUID(uuidString: try input.at(4, "job ID")) else {
                throw StudioError.invalid("Invalid job ID.")
            }
            let path = try input.url(5, "destination")
            try await emit(["output": path.path, "sha256": client.download(job: id, to: path)])
        default: throw StudioError.invalid("Unknown remote operator command.")
        }
    case "worker":
        let workspace = try input.url(1, "workspace")
        let port = try input.int(input.at(2, "port"))
        let tokenFile = try input.url(3, "token file")
        let scratch = try input.option("--scratch").map { URL(fileURLWithPath: $0) } ?? defaultScratch()
        let scopeID = try input.option("--project")
        let scope = scopeID.flatMap(UUID.init(uuidString:))
        guard scopeID == nil || scope != nil else { throw StudioError.invalid("Invalid project scope ID.") }
        try StudioWorker(workspace: workspace, scratch: scratch, tokenFile: tokenFile, projectScope: scope).run(port: port)
    default:
        throw StudioError.invalid("Unknown command. Run video-engine help.")
    }
}

do {
    try await runStudioCLI()
} catch {
    try? FileHandle.standardError.write(contentsOf: Data("Video Engine: \(error.localizedDescription)\n".utf8))
    exit(1)
}
