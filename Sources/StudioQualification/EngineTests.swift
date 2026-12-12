import Foundation
import EngineCore

final class EngineTests {
    private var failures: [String] = []
    private var cleanup: [() -> Void] = []

    @discardableResult
    func run(_ name: String, _ check: () throws -> Void) -> Bool {
        let before = failures.count
        defer {
            cleanup.forEach { $0() }
            cleanup.removeAll()
        }
        do { try check() } catch { failures.append(error.localizedDescription) }
        let errors = failures.dropFirst(before)
        if !errors.isEmpty {
            for error in errors { print("FAIL \(name): \(error)") }
            return false
        }
        print("PASS \(name)")
        return true
    }

    private func addTeardownBlock(_ action: @escaping () -> Void) { cleanup.append(action) }

    private func XCTAssertEqual<T: Equatable>(_ actual: @autoclosure () throws -> T, _ expected: T, line: UInt = #line) {
        do {
            let result = try actual()
            if result != expected { failures.append("Line \(line) expected \(expected), received \(result).") }
        } catch { failures.append("Line \(line) threw \(error.localizedDescription).") }
    }

    private func XCTAssertThrowsError<T>(_ result: @autoclosure () throws -> T, line: UInt = #line) {
        do { _ = try result(); failures.append("Line \(line) should have rejected the operation.") }
        catch { }
    }

    private func XCTAssertTrue(_ condition: Bool, line: UInt = #line) {
        if !condition { failures.append("Condition failed at line \(line).") }
    }

    private func XCTAssertFalse(_ condition: Bool, line: UInt = #line) { XCTAssertTrue(!condition, line: line) }

    private func temporary() throws -> URL {
        let directory = URL.temporaryDirectory.appendingPathComponent("engine-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testProjectRoundTripAndUndoRedo() throws {
        let root = try temporary()
        let directory = root.appendingPathComponent("project")
        let store = try Store(directory, create: Project("Research cut"))
        let baseline = try store.read()
        var editorial = Editorial()
        editorial.brief = "Record one decision and its result."
        let working = try store.apply([.setEditorial(editorial)], base: baseline.revision, label: "Set brief")
        XCTAssertEqual(try Store(directory).read(), working)
        XCTAssertEqual(try store.undo(base: working.revision), baseline)
        XCTAssertEqual(try Store(directory).redo(base: baseline.revision), working)
        XCTAssertEqual(try store.read(revision: baseline.revision), baseline)
    }

    func testConcurrentBaseAndInvalidTransactionLeaveRevisionIntact() throws {
        let root = try temporary()
        let store = try Store(root, create: Project("Conflict"))
        let competing = try Store(root)
        let initial = try store.read()
        let id = initial.project.sequences[0].id
        let newTrack = Track("Music", .audio)
        let changed = try competing.apply([.addTrack(id, newTrack)], base: initial.revision, label: "Add music")
        XCTAssertThrowsError(try store.apply([.setSequence(id, "Old edit", .portrait)], base: initial.revision, label: "Old edit"))
        XCTAssertThrowsError(try store.apply([.setSequence(id, "Valid command", .portrait),
                                             .addTrack(id, newTrack)], base: changed.revision, label: "Two operations"))
        XCTAssertEqual(try store.read(), changed)
    }

    func testVariantOverridesAndLockedTrack() throws {
        let root = try temporary()
        let project = Project("Variants")
        let seq = project.sequences[0]
        let store = try Store(root, create: project)
        let initial = try store.read()
        let option = UUID()
        let changed = try store.apply([.branch(seq.id, "Vertical", option, .portrait)], base: initial.revision, label: "Branch")
        XCTAssertEqual(changed.project.sequences.map(\.canvas), [.landscape, .portrait])
        var captions = seq.tracks[3]
        captions.locked = true
        let locked = try store.apply([.updateTrack(option, captions)], base: changed.revision, label: "Lock")
        XCTAssertThrowsError(try store.apply([.insert(option, Clip(track: captions.id, text: "Caption", start: 0, duration: 10))],
                                              base: locked.revision, label: "Locked insert"))
        XCTAssertEqual(try store.read(), locked)
    }

    func testSplitAndRippleMoveTimelineCues() throws {
        let root = try temporary()
        let project = Project("Precision")
        let seq = project.sequences[0]
        let store = try Store(root, create: project)
        let initial = try store.read()
        let first = Clip(track: seq.tracks[3].id, text: "One", start: 0, duration: 50)
        let next = Clip(track: seq.tracks[3].id, text: "Two", start: 50, duration: 40)
        let marker = Marker("Cut", at: 52)
        let setup = try store.apply([.insert(seq.id, first), .insert(seq.id, next), .addMarker(seq.id, marker)],
                                    base: initial.revision, label: "Setup")
        let split = try store.apply([.split(seq.id, first.id, 25, UUID())], base: setup.revision, label: "Split")
        let trim = try store.apply([.rippleDelete(seq.id, 25, 50)], base: split.revision, label: "Ripple")
        let final = trim.project.sequences[0]
        XCTAssertEqual(final.clips.map(\.start), [0, 25])
        XCTAssertEqual(final.clips.map(\.end), [25, 65])
        XCTAssertEqual(final.markers[0].frame, 27)
        XCTAssertTrue(Captions.srt(final).contains("00:00:01,000 --> 00:00:02,600"))
    }

    func testRateSampleClockAcrossSegmentsHasNoRoundingLoss() {
        for rate in [Rate(25), Rate(24_000, 1001), Rate(30_000, 1001), Rate(60_000, 1001)] {
            var sum = 0
            for first in stride(from: 0, to: 135_000, by: 307) {
                let end = min(135_000, first + 307)
                sum += rate.samples(end) - rate.samples(first)
            }
            XCTAssertEqual(sum, rate.samples(135_000))
        }
    }

    func testValidationRejectsOverlappingPictureTitlesAndInvalidRect() throws {
        let root = try temporary()
        let project = Project("Overlap")
        let seq = project.sequences[0]
        let track = seq.tracks[3].id
        let store = try Store(root, create: project)
        let base = try store.read().revision
        let first = Clip(track: track, text: "First", start: 0, duration: 50)
        let second = Clip(track: track, text: "Second", start: 49, duration: 25)
        XCTAssertThrowsError(try store.apply([.insert(seq.id, first), .insert(seq.id, second)], base: base, label: "Overlap"))
        var outside = first
        outside.appearance.frame = Rect(-0.1, 0, 1, 1)
        XCTAssertThrowsError(try store.apply([.insert(seq.id, outside)], base: base, label: "Invalid crop"))
        XCTAssertEqual(try store.read().revision, base)
    }

    func testPhraseSearchAndSourceAnchoredCaptions() throws {
        var sequence = EngineCore.Sequence("Transcript")
        let audio = sequence.tracks[2].id
        let captions = sequence.tracks[3].id
        let source = String(repeating: "b", count: 64)
        let item = Clip(track: audio, asset: source, start: 100, duration: 75, source: 1, playbackRate: 2)
        sequence.clips.append(item)
        let result = Transcript(sourceSHA256: source, modelSHA256: "fixture", binarySHA256: "fixture", language: "en",
                                segments: [SpeechSegment(startMilliseconds: 0, endMilliseconds: 2000, text: "The payment"),
                                           SpeechSegment(startMilliseconds: 2000, endMilliseconds: 4000, text: "Control paused.")])
        let found = try result.matches("PAYMENT control")
        XCTAssertEqual(found.first?.endMilliseconds, 4000)
        XCTAssertEqual(found.first?.startMilliseconds, 0)
        XCTAssertEqual(try result.matches("cash"), [])
        let edits = try result.captionEdits(in: sequence, from: item.id, to: captions)
        XCTAssertEqual(edits.count, 2)
        for (edit, expected) in zip(edits, [100, 113]) {
            if case let .insert(_, caption) = edit { XCTAssertEqual(caption.start, expected) }
            else { XCTFail("Expected a caption insert.") }
        }
        XCTAssertThrowsError(try result.captionEdits(in: sequence, from: UUID(), to: captions))
    }

    private func XCTFail(_ description: String) { failures.append(description) }

    func testBrollScenePersistsOriginalJSON() throws {
        let root = try temporary()
        let project = try Store(root.appendingPathComponent("store"), create: Project("Screen"))
        let config = Data("""
          {"format":"9:16","timing":{"entrance":0.4,"develop":1,"focus":1,"support":0.4,"exit":0.2},
           "unrecognized":{"keep":"original"}}
          """.utf8)
        let path = root.appendingPathComponent("screen.json")
        try config.write(to: path)
        let result = try BRoll.importConfig(from: path, name: "Screen state", into: project)
        XCTAssertEqual(result.frames, 75)
        XCTAssertEqual(try BRoll.list(project), [result])
        XCTAssertEqual(result.config, config)
    }

    func testFixturePackageAndRenderWithCache() throws {
        _ = try MediaTools.executable("ffmpeg")
        let root = try temporary()
        let source = root.appendingPathComponent("source")
        let snapshot = try Fixtures.create(at: source)
        let project = try Store(source)
        let destination = root.appendingPathComponent("portable")
        try Packages.write(store: project, snapshot: snapshot, destination: destination)
        let reopened = try Store(destination)
        XCTAssertEqual(try reopened.read().project, snapshot.project)

        let renderer = Renderer(scratch: root.appendingPathComponent("cache"))
        let first = root.appendingPathComponent("one.mp4")
        let second = root.appendingPathComponent("two.mp4")
        let choice = snapshot.project.sequences[0]
        let request = RenderRequest(sequence: choice.id, proxy: true)
        let receipt = try renderer.render(request, snapshot: snapshot, store: project, to: first)
        XCTAssertEqual(receipt.decodedFrames, 350)
        XCTAssertEqual(receipt.audioSamples, 672_000)
        XCTAssertEqual(receipt.cacheHits, 0)
        let again = try renderer.render(request, snapshot: snapshot, store: project, to: second)
        XCTAssertEqual(again.cacheHits, 2)
        XCTAssertEqual(again.artifactSHA256, receipt.artifactSHA256)
        let portrait = try renderer.render(RenderRequest(sequence: snapshot.project.sequences[1].id, proxy: true),
                                           snapshot: snapshot, store: reopened, to: root.appendingPathComponent("portrait.mp4"))
        XCTAssertEqual(portrait.dimensions, Canvas(540, 960))
        XCTAssertThrowsError(try renderer.render(request, snapshot: snapshot, store: project, to: second))
    }

    func testMotionChannelsRenderOnSourceFrameClock() throws {
        let root = try temporary()
        let directory = root.appendingPathComponent("project")
        let snapshot = try Fixtures.create(at: directory)
        let store = try Store(directory)
        let shot = snapshot.project.sequences[0]
        var inactive = shot.tracks[0]
        inactive.enabled = false
        var screen = shot.clips.first { $0.track == shot.tracks[1].id }!
        screen.appearance.frame = Rect(0, 0, 0.25, 1)
        let translate = MotionChannel(.offsetX, points: [
            MotionPoint(0, 0, curve: .hold), MotionPoint(290, 0, curve: .smooth), MotionPoint(309, 0.75)
        ])
        let opacity = MotionChannel(.opacity, points: [
            MotionPoint(0, 1, curve: .hold), MotionPoint(310, 1, curve: .linear), MotionPoint(319, 0)
        ])
        XCTAssertEqual(translate.sample(at: 280), 0)
        XCTAssertEqual(translate.sample(at: 299.5), 0.375)
        XCTAssertEqual(translate.sample(at: 330), 0.75)
        let revision = try store.apply([.updateTrack(shot.id, inactive), .replace(shot.id, screen),
                                         .setMotion(shot.id, screen.id, [translate, opacity])],
                                        base: snapshot.revision, label: "Animate test layer")
        let output = root.appendingPathComponent("motion.mp4")
        let receipt = try Renderer(scratch: root.appendingPathComponent("cache")).render(
            RenderRequest(sequence: shot.id, from: 280, to: 330, proxy: true),
            snapshot: revision, store: store, to: output)
        XCTAssertEqual(receipt.decodedFrames, 50)

        func column(at x: Int, seconds: Double) throws -> Double {
            let sample = try MediaTools.run("ffmpeg", ["-v", "error", "-ss", String(seconds), "-i", output.path,
                "-frames:v", "1", "-vf", "crop=24:120:\(x):210,format=gray", "-f", "rawvideo", "pipe:1"])
            guard !sample.isEmpty else { throw StudioError.io("No decoded pixels at the motion probe.") }
            return Double(sample.reduce(0) { $0 + Int($1) }) / Double(sample.count)
        }

        let leftBefore = try column(at: 75, seconds: 0.2)
        let rightBefore = try column(at: 790, seconds: 0.2)
        let rightArrived = try column(at: 790, seconds: 1.20)
        let rightFaded = try column(at: 790, seconds: 1.92)
        XCTAssertTrue(leftBefore - rightBefore > 15)
        XCTAssertTrue(rightArrived - rightBefore > 15)
        XCTAssertTrue(abs(rightFaded - rightBefore) < 6)
        XCTAssertThrowsError(try store.apply([.setMotion(shot.id, screen.id, [
            MotionChannel(.opacity, points: [MotionPoint(0, 2)])
        ])], base: revision.revision, label: "Reject illegal opacity"))
    }

    func testCancelDoesNotDeliverAnArtifact() throws {
        let root = try temporary()
        let location = root.appendingPathComponent("project")
        let snapshot = try Fixtures.create(at: location)
        let control = RenderControl()
        control.cancel()
        let file = root.appendingPathComponent("canceled.mp4")
        XCTAssertThrowsError(try Renderer(scratch: root.appendingPathComponent("scratch")).render(
            RenderRequest(sequence: snapshot.project.sequences[0].id, proxy: true), snapshot: snapshot,
            store: Store(location), to: file, control: control))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}

@main
struct Qualification {
    static func main() {
        let checks = EngineTests()
        let results = [
            checks.run("Project, undo, redo, reopen", checks.testProjectRoundTripAndUndoRedo),
            checks.run("Concurrent stores and atomic edit rejection", checks.testConcurrentBaseAndInvalidTransactionLeaveRevisionIntact),
            checks.run("Independent variants and track locks", checks.testVariantOverridesAndLockedTrack),
            checks.run("Split, ripple and captions", checks.testSplitAndRippleMoveTimelineCues),
            checks.run("Exact segment sample clock", checks.testRateSampleClockAcrossSegmentsHasNoRoundingLoss),
            checks.run("Overlap and placement rejection", checks.testValidationRejectsOverlappingPictureTitlesAndInvalidRect),
            checks.run("Phrase search and source-anchored captions", checks.testPhraseSearchAndSourceAnchoredCaptions),
            checks.run("B-roll JSON round-trip", checks.testBrollScenePersistsOriginalJSON),
            checks.run("Dual render, cache, and portable project", checks.testFixturePackageAndRenderWithCache),
            checks.run("Motion curves and decoded frame placement", checks.testMotionChannelsRenderOnSourceFrameClock),
            checks.run("Canceled render creates no delivery", checks.testCancelDoesNotDeliverAnArtifact),
        ]
        print("\(results.filter { $0 }.count)/\(results.count) checks passed")
        if results.contains(false) { exit(1) }
    }
}
