import Foundation

public enum Fixtures {
    /// Purpose-built synthetic sources. Nothing here reads the user's media.
    public static func create(at root: URL) throws -> Snapshot {
        let store = try Store(root, create: Project("Studio test project"))
        let temp = URL.temporaryDirectory.appendingPathComponent("video-engine-fixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let first = temp.appendingPathComponent("Test camera.mov")
        let second = temp.appendingPathComponent("Test screen.mov")
        let tone = temp.appendingPathComponent("Test sync tone.wav")
        let codec = ["-t", "14", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2", "-pix_fmt", "yuv420p"]
        try MediaTools.run("ffmpeg", ["-v", "error", "-f", "lavfi", "-i",
                                      "testsrc2=s=864x486:r=25",
                                      "-vf", "hue=s=0.48,eq=brightness=-0.06"] + codec + [first.path])
        try MediaTools.run("ffmpeg", ["-v", "error", "-f", "lavfi", "-i",
                                      "smptebars=s=864x486:r=25",
                                      "-vf", "hue=s=0.55"] + codec + [second.path])
        try MediaTools.run("ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                                      "-af", "volume=0.23", "-t", "14", "-c:a", "pcm_s16le", tone.path])
        var snapshot = try store.read()
        let initial = snapshot.project.sequences[0]
        let sources = [first, second, tone]
        for source in sources {
            snapshot = try MediaTools.importFile(source, into: store, base: snapshot.revision, origin: .simulation,
                                                 credit: "FFmpeg signal generated for the Video Engine test project.")
        }
        let media = try sources.map { try MediaTools.sha256($0) }
        var left = Appearance()
        left.frame = Rect(0, 1.0 / 18.0, 0.5, 8.0 / 9.0)
        left.fit = .cover
        var right = left
        right.frame.x = 0.5
        let picture = Clip(track: initial.tracks[0].id, asset: media[0], start: 0, duration: 350, appearance: right)
        let evidence = Clip(track: initial.tracks[1].id, asset: media[1], start: 0, duration: 350, appearance: left)
        var audioAppearance = Appearance()
        audioAppearance.fadeIn = 8
        audioAppearance.fadeOut = 16
        let audio = Clip(track: initial.tracks[2].id, asset: media[2], start: 0, duration: 350, appearance: audioAppearance)
        let title1 = Clip(track: initial.tracks[3].id, text: "Camera and screen alignment", start: 12, duration: 74)
        let title2 = Clip(track: initial.tracks[3].id, text: "Check the join at 00:12", start: 274, duration: 63)
        var editorial = Editorial()
        editorial.brief = "Compare a camera signal and a screen signal, then inspect the join near the end."
        editorial.research = "Purpose-built test patterns and a sync tone. Neither panel represents a real screen or person."
        editorial.script = "Silent picture and audio alignment test with a steady sync tone."
        editorial.notes = "The 14-second timeline crosses a render segment boundary. Both project variants share the sources."

        let alternate = UUID()
        snapshot = try store.apply([
            .setEditorial(editorial),
            .insert(initial.id, picture), .insert(initial.id, evidence), .insert(initial.id, audio),
            .insert(initial.id, title1), .insert(initial.id, title2),
            .addMarker(initial.id, Marker("Open both sources", at: 0, kind: .chapter)),
            .addMarker(initial.id, Marker("Render boundary", at: 300, kind: .cue)),
            .branch(initial.id, "Portrait sequence", alternate, .portrait),
        ], base: snapshot.revision, label: "Assemble calibration edit")

        var portraitPicture = picture
        portraitPicture.appearance.frame = Rect(0, 0.5, 1, 0.5)
        var portraitEvidence = evidence
        portraitEvidence.appearance.frame = Rect(0, 0, 1, 0.5)
        return try store.apply([.replace(alternate, portraitPicture), .replace(alternate, portraitEvidence)],
                               base: snapshot.revision, label: "Compose portrait format")
    }
}
