import AppKit
import AVFoundation
import CoreImage
import CoreVideo
import EngineCore
import SwiftUI

@main
struct VideoStudioApp: App {
    @StateObject private var editor = Editor()

    var body: some Scene {
        WindowGroup("Video Engine") {
            Workspace(editor: editor)
                .preferredColorScheme(.dark)
                .frame(minWidth: 820, minHeight: 610)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New project…") { editor.newProject() }.keyboardShortcut("n")
                Button("Open project…") { editor.openProject() }.keyboardShortcut("o")
                Button("Import media…") { editor.importMedia() }.keyboardShortcut("i").disabled(editor.snapshot == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo edit") { editor.history(redo: false) }.keyboardShortcut("z").disabled(editor.snapshot == nil)
                Button("Redo edit") { editor.history(redo: true) }.keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(editor.snapshot == nil)
            }
        }
    }
}

@MainActor
final class Editor: ObservableObject {
    @Published var snapshot: Snapshot?
    @Published var sequenceID: UUID?
    @Published var selected: UUID?
    @Published var frame = 0
    @Published var status = "Open a project or load the test project."
    @Published var failure: String?
    @Published var rendering = false
    @Published var progress = 0.0
    @Published var previewURL: URL?
    @Published var previewFrame: CGImage?
    @Published var sourcePreview = false
    @Published var sourceName: String?
    @Published var previewRevision: Int64?
    @Published var showingInspector = true
    @Published var showingLibrary = true
    @Published var opening = false
    @Published var workspaceArea = "Media"
    @Published var timelineZoom = 1.0
    @Published var scenes: [ScreenScene] = []
    @Published var activeScene: ScreenScene?
    @Published var sceneConfig = ""
    @Published var brollReady = BRollSettings.environment != nil

    private var brollSettings = BRollSettings.environment

    let player = AVPlayer()
    private var projectURL: URL?
    private var control: RenderControl?
    private var seekOrigin = 0
    private var timeObserver: Any?
    private var pictureOutput: AVPlayerItemVideoOutput?
    private var frameIdentity = UUID()
    private var imageGenerator: AVAssetImageGenerator?
    private let frameContext = CIContext(options: [.cacheIntermediates: false])
    private var scratch: URL {
        URL.temporaryDirectory.appendingPathComponent("video-engine-studio", isDirectory: true)
    }

    init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) {
            [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.displayFrame(at: time, force: false)
                if !self.sourcePreview, self.player.rate != 0,
                   let sequence = self.sequence, time.seconds.isFinite {
                    self.frame = min(sequence.duration, self.seekOrigin + Int((time.seconds * sequence.rate.value).rounded(.down)))
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["VIDEO_ENGINE_PROJECT"] {
            Task { self.open(URL(fileURLWithPath: path)) }
        } else if let index = CommandLine.arguments.firstIndex(of: "--project"),
                  CommandLine.arguments.indices.contains(index + 1) {
            let path = CommandLine.arguments[index + 1]
            Task { self.open(URL(fileURLWithPath: path)) }
        }
    }
    deinit { if let timeObserver { player.removeTimeObserver(timeObserver) } }

    var sequence: EngineCore.Sequence? { snapshot?.project.sequences.first { $0.id == sequenceID } }
    var selectedClip: Clip? { sequence?.clips.first { $0.id == selected } }
    var media: [Asset] { snapshot?.project.assets.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } ?? [] }
    var readiness: String {
        if let previewRevision, previewRevision != snapshot?.revision { return "Preview is from revision \(previewRevision)" }
        if sourcePreview { return sourceName ?? "Source viewer" }
        if let previewRevision { return "Preview of revision \(previewRevision)" }
        return "Sequence viewer"
    }

    private func set(_ version: Snapshot) {
        snapshot = version
        if !version.project.sequences.contains(where: { $0.id == sequenceID }) {
            sequenceID = version.project.sequences.first?.id
        }
        if selectedClip == nil { selected = nil }
        frame = min(frame, sequence?.duration ?? 0)
    }

    private func withProject(_ body: (Store, Snapshot) throws -> Snapshot) {
        guard let projectURL, let snapshot else { return }
        do {
            let current = try body(Store(projectURL), snapshot)
            set(current)
            status = current.label
        } catch { show(error) }
    }

    private func show(_ error: Error) {
        failure = error.localizedDescription
        status = error.localizedDescription
    }

    func open(_ url: URL) {
        do {
            let loaded = try Store(url).read()
            clearPreview()
            previewRevision = nil; sourcePreview = false
            frame = 0; selected = nil; sequenceID = nil
            projectURL = url
            set(loaded)
            scenes = try BRoll.list(Store(url))
            activeScene = nil
            sceneConfig = ""
            status = "Opened \(loaded.project.name)"
        } catch { show(error) }
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Select the Video Engine project folder."
        if panel.runModal() == .OK, let path = panel.url { open(path) }
    }

    func newProject() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Untitled.videoengine"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let path = panel.url {
            do {
                _ = try Store(path, create: Project(path.deletingPathExtension().lastPathComponent))
                open(path)
            } catch { show(error) }
        }
    }

    func testProject() {
        guard !opening else { return }
        opening = true
        status = "Building the synthetic test project…"
        let path = scratch.appendingPathComponent("fixture-\(UUID().uuidString).videoengine")
        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) { try Fixtures.create(at: path) }.value
                open(path)
                render(export: false)
            } catch { show(error) }
            opening = false
        }
    }

    func importMedia() {
        guard let projectURL, let snapshot, !opening else { return }
        let panel = NSOpenPanel()
        panel.prompt = "Import"
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let path = panel.url {
            opening = true
            status = "Importing \(path.lastPathComponent)…"
            Task {
                do {
                    let imported = try await Task.detached(priority: .userInitiated) {
                        try MediaTools.importFile(path, into: Store(projectURL), base: snapshot.revision)
                    }.value
                    if self.projectURL == projectURL { set(imported); status = imported.label }
                } catch { show(error) }
                opening = false
            }
        }
    }

    func preview(_ asset: Asset) {
        guard let projectURL else { return }
        do {
            let source = try Store(projectURL).media(for: asset)
            sourcePreview = true
            sourceName = asset.name
            previewRevision = nil
            loadVideo(source)
        } catch { show(error) }
    }

    func add(_ asset: Asset) {
        guard let sequence else { return }
        let role: Role = asset.hasVideo ? .video : .audio
        let eligible = sequence.tracks.filter { $0.role == role && !$0.locked }
        let targeted = selectedClip.flatMap { selected in eligible.first { $0.id == selected.track } }
        guard let track = targeted ?? eligible.first else {
            show(StudioError.invalid("Add or unlock a compatible track before inserting media."))
            return
        }
        let sourceLength = asset.duration.map { Int(($0 * sequence.rate.value).rounded(.down)) } ?? Int(sequence.rate.value * 4)
        let start = max(frame, sequence.clips.filter { $0.track == track.id }.map(\.end).max() ?? 0)
        let link = asset.hasVideo && asset.hasAudio ? UUID() : nil
        let clip = Clip(track: track.id, asset: asset.id, start: start, duration: max(1, sourceLength), link: link)
        var commands: [Edit] = [.insert(sequence.id, clip)]
        if link != nil, let audio = sequence.tracks.first(where: { $0.role == .audio && !$0.locked }) {
            commands.append(.insert(sequence.id, Clip(track: audio.id, asset: asset.id, start: start,
                                                      duration: clip.duration, link: link)))
        }
        edit(commands, label: "Add \(asset.name)")
        selected = clip.id
    }

    func changeSequence(_ id: UUID) {
        sequenceID = id
        selected = nil
        frame = 0
        clearPreview()
        sourcePreview = false
        previewRevision = nil
        status = sequence?.name ?? "Select a sequence"
    }

    func branch(to canvas: EngineCore.Canvas, name: String) {
        guard let sequence else { return }
        let id = UUID()
        edit([.branch(sequence.id, name, id, canvas)], label: "Create \(name)")
        if snapshot?.project.sequences.contains(where: { $0.id == id }) == true { changeSequence(id) }
    }

    func edit(_ actions: [Edit], label: String) {
        withProject { try $0.apply(actions, base: $1.revision, label: label) }
    }

    func history(redo: Bool) {
        withProject { store, current in
            try redo ? store.redo(base: current.revision) : store.undo(base: current.revision)
        }
    }

    func replace(_ clip: Clip) {
        guard let sequence else { return }
        edit([.replace(sequence.id, clip)], label: "Adjust clip")
    }

    func delete() {
        guard let sequence, let selected else { return }
        edit([.remove(sequence.id, selected)], label: "Remove clip")
    }

    func split() {
        guard let sequence, let selected else { return }
        edit([.split(sequence.id, selected, frame, UUID())], label: "Split clip")
    }

    func addTrack(_ role: Role) {
        guard let sequence else { return }
        let count = sequence.tracks.filter { $0.role == role }.count + 1
        edit([.addTrack(sequence.id, Track("\(role.rawValue.capitalized) \(count)", role))], label: "Add track")
    }

    func addMarker() {
        guard let sequence else { return }
        edit([.addMarker(sequence.id, Marker("Marker \(sequence.markers.count + 1)", at: frame))], label: "Add marker")
    }

    func addCaption() {
        guard let sequence, let track = sequence.tracks.first(where: { $0.role == .caption && !$0.locked }) else { return }
        let first = max(frame, sequence.clips.filter { $0.track == track.id }.map(\.end).max() ?? 0)
        let clip = Clip(track: track.id, text: "New caption", start: first, duration: Int(sequence.rate.value * 2))
        edit([.insert(sequence.id, clip)], label: "Add caption")
        selected = clip.id
    }

    func movePlayhead(to position: Int) {
        guard let sequence else { return }
        frame = min(sequence.duration, max(0, position))
        if previewURL != nil, !sourcePreview {
            let seconds = max(0, sequence.rate.seconds(frame - seekOrigin))
            let time = CMTime(seconds: seconds, preferredTimescale: 600_000)
            let identity = frameIdentity
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                Task { @MainActor in
                    guard finished, let self, self.frameIdentity == identity else { return }
                    self.displayFrame(at: time, force: true)
                    if self.player.rate == 0 { self.stillFrame(at: time) }
                }
            }
        }
    }

    func togglePlayback() {
        guard previewURL != nil else { render(export: false); return }
        if player.rate == 0 { player.play() } else { player.pause() }
    }

    func loadVideo(_ path: URL) {
        clearPreview()
        previewURL = path
        let asset = AVURLAsset(url: path)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        let item = AVPlayerItem(asset: asset)
        item.add(output)
        pictureOutput = output
        player.replaceCurrentItem(with: item)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        imageGenerator = generator
        stillFrame(at: .zero)
    }

    private func clearPreview() {
        frameIdentity = UUID()
        imageGenerator?.cancelAllCGImageGeneration()
        imageGenerator = nil
        pictureOutput = nil
        player.replaceCurrentItem(with: nil)
        previewURL = nil
        previewFrame = nil
    }

    private func displayFrame(at time: CMTime, force: Bool) {
        guard let pictureOutput, time.isNumeric, force || pictureOutput.hasNewPixelBuffer(forItemTime: time),
              let buffer = pictureOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        previewFrame = frameContext.createCGImage(image, from: image.extent)
    }

    private func stillFrame(at time: CMTime) {
        guard let imageGenerator else { return }
        imageGenerator.cancelAllCGImageGeneration()
        let identity = UUID()
        frameIdentity = identity
        imageGenerator.generateCGImageAsynchronously(for: time) { [weak self] image, _, _ in
            Task { @MainActor in
                guard let self, self.frameIdentity == identity, self.player.rate == 0, let image else { return }
                self.previewFrame = image
            }
        }
    }

    func checkReel() {
        guard !rendering, let sequence, let snapshot, let projectURL else { return }
        status = "Checking Reel placement and timing…"
        Task {
            do {
                let report = try await Task.detached {
                    try Reels.check(sequence, snapshot: snapshot, store: Store(projectURL))
                }.value
                guard self.projectURL == projectURL, self.snapshot?.revision == snapshot.revision,
                      self.sequenceID == sequence.id else { return }
                let size = report.maxPresenterFraction.formatted(.percent.precision(.fractionLength(1)))
                let seconds = report.longestUncoveredSeconds.formatted(.number.precision(.fractionLength(2)))
                status = "Reel checks passed · presenter up to \(size) · longest uncovered \(seconds) s"
            } catch {
                if self.projectURL == projectURL, self.snapshot?.revision == snapshot.revision,
                   self.sequenceID == sequence.id { show(error) }
            }
        }
    }

    func render(export: Bool) {
        guard !rendering, let sequence, sequence.duration > 0, let snapshot, let projectURL else { return }
        let destination: URL
        if export {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = sequence.name + ".mp4"
            if panel.runModal() != .OK { return }
            guard let url = panel.url else { return }
            destination = url
        } else {
            destination = scratch.appendingPathComponent("preview-\(UUID().uuidString).mp4")
        }
        let selection = sequence.id
        let request = RenderRequest(sequence: selection, proxy: !export)
        let worker = RenderControl()
        control = worker
        rendering = true
        progress = 0
        status = export ? "Exporting revision \(snapshot.revision)…" : "Rendering sequence preview…"
        let scratch = scratch
        Task { [self] in
            do {
                let receipt = try await Task.detached(priority: .userInitiated) { [weak self] in
                    try Renderer(scratch: scratch).render(request, snapshot: snapshot, store: Store(projectURL),
                                                          to: destination, control: worker) { value in
                        Task { @MainActor [weak self] in self?.progress = value }
                    }
                }.value
                if self.projectURL == projectURL, sequenceID == selection {
                    if !export {
                        sourcePreview = false
                        sourceName = nil
                        previewRevision = receipt.revision
                        seekOrigin = receipt.startFrame
                        loadVideo(destination)
                        movePlayhead(to: frame)
                    }
                    status = export ? "Exported \(destination.lastPathComponent)" : "Preview ready · \(receipt.decodedFrames) frames"
                }
            } catch StudioError.canceled {
                status = "Render canceled"
            } catch { show(error) }
            rendering = false
            control = nil
        }
    }

    func cancel() { control?.cancel() }

    func exportCaptions() {
        guard let sequence else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = sequence.name + ".srt"
        if panel.runModal() == .OK, let destination = panel.url {
            do { try Captions.write(sequence, to: destination); status = "Caption file exported" }
            catch { show(error) }
        }
    }

    func updateEditorial(_ value: Editorial) { edit([.setEditorial(value)], label: "Update production notes") }

    func selectScene(_ scene: ScreenScene) {
        activeScene = scene
        sceneConfig = String(decoding: scene.config, as: UTF8.self)
    }

    func importMotion() {
        guard let projectURL else { return }
        let panel = NSOpenPanel()
        panel.prompt = "Import motion scene"
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let path = panel.url {
            do {
                let store = try Store(projectURL)
                let scene = try BRoll.importConfig(from: path, name: path.deletingPathExtension().lastPathComponent, into: store)
                scenes = try BRoll.list(store)
                selectScene(scene)
                status = "Imported motion scene"
            } catch { show(error) }
        }
    }

    func saveMotion() {
        guard let projectURL, let activeScene else { return }
        do {
            let store = try Store(projectURL)
            let scene = try BRoll.save(config: Data(sceneConfig.utf8), name: activeScene.name, into: store)
            scenes = try BRoll.list(store)
            selectScene(scene)
            status = "Saved a new motion scene revision"
        } catch { show(error) }
    }

    func configureMotion() {
        let runner = NSOpenPanel()
        runner.prompt = "Select local render.mjs"
        guard runner.runModal() == .OK, let program = runner.url else { return }
        let archive = NSOpenPanel()
        archive.prompt = "Select B-Roll Studio archive"
        guard archive.runModal() == .OK, let bundle = archive.url else { return }
        brollSettings = BRollSettings(runner: program, archive: bundle)
        brollReady = true
        status = "B-roll adapter set for this session"
    }

    func renderMotion() {
        guard let projectURL, let scene = activeScene, let brollSettings, let snapshot, !rendering else { return }
        let root = scratch.appendingPathComponent("motion-\(UUID().uuidString)", isDirectory: true)
        let path = root.appendingPathComponent(scene.name.replacingOccurrences(of: "/", with: "-") + ".mov")
        let job = RenderControl()
        control = job
        rendering = true
        progress = 0
        status = "Rendering \(scene.name)…"
        Task {
            defer { rendering = false; control = nil }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: root) }
                    let store = try Store(projectURL)
                    try BRoll.render(scene.id, store: store, destination: path, settings: brollSettings, control: job)
                    let hash = try MediaTools.sha256(path)
                    let updated = try MediaTools.importFile(path, into: store, base: snapshot.revision, origin: .simulation,
                                                            credit: "B-Roll Studio authoring scene " + scene.id)
                    return (updated, hash)
                }.value
                if self.projectURL == projectURL {
                    set(result.0)
                    if let asset = result.0.project.assets[result.1] { add(asset) }
                    status = "Rendered motion and added to timeline"
                }
            } catch StudioError.canceled {
                status = "Render canceled"
            } catch { show(error) }
        }
    }

    func trackToggle(_ track: Track, lock: Bool) {
        guard let sequence else { return }
        var changed = track
        if lock { changed.locked.toggle() } else { changed.enabled.toggle() }
        edit([.updateTrack(sequence.id, changed)], label: lock ? "Set track lock" : "Set track visibility")
    }
}
