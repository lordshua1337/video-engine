import CryptoKit
import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct RenderRequest: Codable, Equatable {
    public enum Encoder: String, Codable { case software, videoToolbox }
    public var sequence: UUID
    public var from: Int
    public var to: Int?
    public var proxy: Bool
    public var encoder: Encoder
    public init(sequence: UUID, from: Int = 0, to: Int? = nil, proxy: Bool = false, encoder: Encoder = .software) {
        self.sequence = sequence; self.from = from; self.to = to; self.proxy = proxy; self.encoder = encoder
    }
}

public struct RenderReceipt: Codable, Equatable {
    public var revision: Int64
    public var sequence: UUID
    public var startFrame: Int
    public var endFrame: Int
    public var decodedFrames: Int
    public var audioSamples: Int
    public var dimensions: Canvas
    public var rate: Rate
    public var encoder: RenderRequest.Encoder
    public var artifactSHA256: String
    public var cacheHits: Int
    public var engineVersion: String
}

private struct Segment: Codable {
    let frames: Int
    let audioBytes: Int
    let videoSHA256: String
    let audioSHA256: String
}

public struct Renderer {
    private static let version = "video-engine-0.1.0-reel-1"
    public let scratch: URL
    public init(scratch: URL) { self.scratch = scratch }

    public func render(_ request: RenderRequest, snapshot: Snapshot, store: Store, to destination: URL,
                       control: RenderControl = RenderControl(),
                       progress: (Double) -> Void = { _ in }) throws -> RenderReceipt {
        try snapshot.project.validate()
        guard let sequence = snapshot.project.sequences.first(where: { $0.id == request.sequence }) else {
            throw StudioError.invalid("Unknown render sequence.")
        }
        if sequence.reel != nil && !request.proxy {
            _ = try Reels.check(sequence, snapshot: snapshot, store: store, control: control)
        }
        let end = request.to ?? sequence.duration
        guard request.from >= 0, end > request.from, end <= sequence.duration else {
            throw StudioError.invalid("Select a nonempty render range inside the sequence.")
        }
        let width = sequence.canvas.width, height = sequence.canvas.height
        let ratio = request.proxy ? min(1, 960.0 / Double(max(width, height))) : 1
        let canvas = Canvas(max(64, Int(Double(width) * ratio) / 2 * 2),
                            max(64, Int(Double(height) * ratio) / 2 * 2))
        guard destination.pathExtension.lowercased() == "mp4",
              !FileManager.default.fileExists(atPath: destination.path) else {
            throw StudioError.invalid("Choose a new MP4 destination. Existing files are preserved.")
        }
        let targetFolder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        let frames = end - request.from
        let duration = sequence.rate.seconds(frames)
        let estimate = Int64(max(96 * 1024 * 1024, duration * Double(canvas.width * canvas.height) * 0.9))
        try ensureCapacity(scratch, need: estimate)
        try ensureCapacity(targetFolder, need: max(32 * 1024 * 1024, estimate / 2))
        // Encode seconds-long independently decodable chunks. Mix 48 kHz PCM on
        // the sequence's sample clock and encode AAC once after joining.
        let temporary = scratch.appendingPathComponent("job-\(UUID().uuidString)", isDirectory: true)
        let cache = scratch.appendingPathComponent("segments", isDirectory: true)
        let output = targetFolder.appendingPathComponent(".render-\(UUID().uuidString).mp4")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: temporary)
            try? FileManager.default.removeItem(at: output)
        }
        let listed = temporary.appendingPathComponent("video-list.txt")
        let pcmURL = temporary.appendingPathComponent("dialogue.s16")
        guard FileManager.default.createFile(atPath: pcmURL.path, contents: nil) else {
            throw StudioError.io("Could not create the audio render intermediate.")
        }
        let pcm = try FileHandle(forWritingTo: pcmURL)
        defer { try? pcm.close() }

        let ffmpegVersion = String(decoding: try MediaTools.run("ffmpeg", ["-version"]), as: UTF8.self)
        let active = sequence.tracks.filter(\.enabled)
        let roles = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0.role) })
        let trackOrder = Dictionary(uniqueKeysWithValues: active.enumerated().map { ($0.element.id, $0.offset) })
        let clips = sequence.clips.filter { roles[$0.track] != nil && $0.start < end && $0.end > request.from }
            .sorted {
                let a = trackOrder[$0.track] ?? 0, b = trackOrder[$1.track] ?? 0
                if a != b { return a < b }
                if $0.start != $1.start { return $0.start < $1.start }
                return $0.id.uuidString < $1.id.uuidString
            }
        var files: [String: URL] = [:]
        for id in Set(clips.compactMap(\.asset)) {
            let asset = snapshot.project.assets[id]!
            let file = try store.media(for: asset)
            guard try MediaTools.sha256(file) == id else { throw StudioError.io("Source bytes changed: \(asset.name).") }
            files[id] = file
        }
        var index = 0, hits = 0, cursor = request.from
        var manifest: [String] = []
        let framesPerSegment = Int((sequence.rate.value * 12).rounded())
        while cursor < end {
            try control.check()
            let bound = min(end, cursor + framesPerSegment)
            let here = clips.filter { $0.start < bound && $0.end > cursor }
            let signature = try StudioJSON.encode(here)
            var hash = Data("\(Self.version)\n\(ffmpegVersion)\n\(canvas.width)x\(canvas.height)@\(sequence.rate.expression)\n\(request.encoder.rawValue)\n\(cursor)\n\(bound)\n".utf8)
            hash.append(Data("reel-caption=\(sequence.reel != nil)\n".utf8))
            hash.append(signature)
            hash.append(try StudioJSON.encode(here.map { roles[$0.track]! }))
            let key = digest(hash)
            let cacheEntry = cache.appendingPathComponent(key, isDirectory: true)
            let built = temporary.appendingPathComponent("part-\(index)", isDirectory: true)
            let expectedAudioBytes = (sequence.rate.samples(bound) - sequence.rate.samples(cursor)) * 4
            let available: URL
            if try valid(cacheEntry, frames: bound - cursor, bytes: expectedAudioBytes) {
                available = cacheEntry
                hits += 1
            } else {
                try FileManager.default.createDirectory(at: built, withIntermediateDirectories: true)
                let graph = try makeGraph(here, roles: roles, files: files, project: snapshot.project, canvas: canvas,
                                          rate: sequence.rate, start: cursor, end: bound, folder: built,
                                          captionBand: sequence.reel == nil ? nil : Reels.captionBand)
                try renderSegment(graph, into: built, canvas: canvas, rate: sequence.rate, frames: bound - cursor,
                                  encoder: request.encoder, control: control)
                let video = built.appendingPathComponent("picture.mp4")
                let audio = built.appendingPathComponent("audio.s16")
                let probe = try MediaTools.probe(video, countFrames: true, monitor: control)
                guard let result = probe.video, result.width == canvas.width, result.height == canvas.height,
                      result.nb_read_frames.flatMap(Int.init) == bound - cursor,
                      try bytes(audio) == expectedAudioBytes else {
                    throw StudioError.io("Segment \(index + 1) failed frame or sample validation.")
                }
                let receipt = Segment(frames: bound - cursor, audioBytes: expectedAudioBytes,
                                      videoSHA256: try MediaTools.sha256(video), audioSHA256: try MediaTools.sha256(audio))
                try StudioJSON.encode(receipt).write(to: built.appendingPathComponent("receipt.json"), options: .atomic)
                try? FileManager.default.moveItem(at: built, to: cacheEntry)
                available = try valid(cacheEntry, frames: bound - cursor, bytes: expectedAudioBytes) ? cacheEntry : built
            }
            let clipAlias = temporary.appendingPathComponent("picture-\(index).mp4")
            try FileManager.default.linkItem(at: available.appendingPathComponent("picture.mp4"), to: clipAlias)
            manifest.append("file 'picture-\(index).mp4'\nduration \(number(sequence.rate.seconds(bound - request.from) - sequence.rate.seconds(cursor - request.from)))")
            try pcm.write(contentsOf: Data(contentsOf: available.appendingPathComponent("audio.s16")))
            cursor = bound
            index += 1
            progress(0.9 * Double(cursor - request.from) / Double(frames))
        }
        try pcm.synchronize()
        try manifest.joined(separator: "\n").write(to: listed, atomically: true, encoding: .utf8)
        try MediaTools.run("ffmpeg", ["-nostdin", "-hide_banner", "-loglevel", "error", "-protocol_whitelist", "file,pipe",
                                      "-f", "concat", "-safe", "1", "-i", listed.path,
                                      "-f", "s16le", "-ar", "48000", "-ac", "2", "-i", pcmURL.path,
                                      "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-c:a", "aac",
                                      "-b:a", "192k", "-movflags", "+faststart", "-video_track_timescale", "\(sequence.rate.numerator * 4)",
                                      output.path], cwd: temporary, monitor: control)
        let probe = try MediaTools.probe(output, countFrames: true, monitor: control)
        guard let result = probe.video, result.width == canvas.width, result.height == canvas.height,
              let decoded = result.nb_read_frames.flatMap(Int.init), decoded == frames, probe.audio != nil,
              let pictureEnd = result.duration.flatMap(Double.init),
              abs(pictureEnd - duration) <= sequence.rate.seconds(1) / 2,
              let soundEnd = probe.audio?.duration.flatMap(Double.init),
              abs(soundEnd - duration) <= max(0.025, sequence.rate.seconds(1)) else {
            throw StudioError.io("The assembled output failed decode, dimensions, frame count, or A/V duration checks.")
        }
        let receipt = RenderReceipt(revision: snapshot.revision, sequence: sequence.id, startFrame: request.from, endFrame: end,
                                    decodedFrames: decoded, audioSamples: sequence.rate.samples(end) - sequence.rate.samples(request.from),
                                    dimensions: canvas, rate: sequence.rate, encoder: request.encoder,
                                    artifactSHA256: try MediaTools.sha256(output), cacheHits: hits, engineVersion: Self.version)
        try control.check()
        try FileManager.default.moveItem(at: output, to: destination)
        progress(1)
        return receipt
    }

    private func valid(_ base: URL, frames: Int, bytes expected: Int) throws -> Bool {
        let path = base.appendingPathComponent("receipt.json")
        guard let data = try? Data(contentsOf: path),
              let receipt = try? StudioJSON.decode(Segment.self, from: data),
              receipt.frames == frames, receipt.audioBytes == expected
        else { return false }
        let audio = base.appendingPathComponent("audio.s16"), video = base.appendingPathComponent("picture.mp4")
        return (try? bytes(audio)) == expected && (try? MediaTools.sha256(audio)) == receipt.audioSHA256 &&
            (try? MediaTools.sha256(video)) == receipt.videoSHA256
    }

    private func ensureCapacity(_ directory: URL, need: Int64) throws {
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        let free = (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        let reserve: Int64 = 1024 * 1024 * 1024
        guard free > reserve + need else {
            throw StudioError.io("Rendering needs about \(need / 1_048_576) MiB of working space plus the 1 GiB reserve at this destination.")
        }
    }

    private func bytes(_ file: URL) throws -> Int {
        try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }
}

private struct Graph {
    var arguments: [String]
    var filter: String
}

extension Renderer {
    private func makeGraph(_ clips: [Clip], roles: [UUID: Role], files: [String: URL], project: Project,
                           canvas: Canvas, rate: Rate, start: Int, end: Int, folder: URL, captionBand: Rect?) throws -> Graph {
        let sampleCount = rate.samples(end) - rate.samples(start)
        var inputs = ["-f", "lavfi", "-i", "color=c=0x111417:s=\(canvas.width)x\(canvas.height):r=\(rate.expression)"]
        var filters = ["[0:v]format=yuv444p,trim=end_frame=\(end - start),setpts=PTS-STARTPTS[background]",
                       "anullsrc=r=48000:cl=stereo,atrim=end_sample=\(sampleCount)[silence]"]
        var videoOutput = "[background]"
        var audioOutputs = ["[silence]"]
        for (offset, clip) in clips.enumerated() {
            let input = offset + 1
            let role = roles[clip.track]!
            let first = max(start, clip.start), last = min(end, clip.end)
            let localOffset = first - start, clipOffset = first - clip.start
            let sourcePosition = clip.source + rate.seconds(clipOffset) * clip.playbackRate
            let span = last - first
            let source = clip.asset.flatMap { project.assets[$0] }
            let media: URL
            if role == .caption {
                media = folder.appendingPathComponent("caption-\(input).png")
                try textPlate(clip.text!, canvas: canvas, band: captionBand, at: media)
            } else {
                media = files[clip.asset!]!
            }
            inputs += ["-protocol_whitelist", "file,pipe", "-format_whitelist", MediaTools.demuxers]
            if role == .caption || source?.kind == .image {
                inputs += ["-loop", "1", "-framerate", rate.expression]
            } else if sourcePosition > 0 {
                inputs += ["-ss", number(sourcePosition)]
            }
            inputs += ["-i", media.path]
            let appearance = clip.appearance
            if role == .audio {
                let clipSamples = rate.samples(last) - rate.samples(first)
                let leadingSamples = rate.samples(first) - rate.samples(start)
                let totalClipSamples = rate.samples(clip.end) - rate.samples(clip.start)
                let traversedSamples = rate.samples(first) - rate.samples(clip.start)
                let fadeInSamples = rate.samples(clip.start + appearance.fadeIn) - rate.samples(clip.start)
                let fadeOutSamples = rate.samples(clip.end) - rate.samples(clip.end - appearance.fadeOut)
                let tempo = tempoFilters(clip.playbackRate)
                let fades = gainExpression(inFrames: fadeInSamples, outFrames: fadeOutSamples,
                                           length: totalClipSamples, offset: traversedSamples, variable: "t*48000")
                filters.append("[\(input):a:0]asetpts=PTS-STARTPTS,aresample=48000,aformat=channel_layouts=stereo\(tempo),volume=volume='\(number(clip.gain))*\(fades)':eval=frame,apad=whole_len=\(clipSamples),atrim=end_sample=\(clipSamples),adelay=\(leadingSamples)S:all=1,apad=whole_len=\(sampleCount),atrim=end_sample=\(sampleCount)[a\(input)]")
                audioOutputs.append("[a\(input)]")
                continue
            }

            let frame = appearance.frame.pixelFrame(on: canvas)
            let w = Int(frame.width), h = Int(frame.height)
            let x = Int(frame.minX), y = Int(frame.minY)
            let crop = appearance.crop
            let scaling = appearance.fit == .cover
                ? "scale=\(w):\(h):force_original_aspect_ratio=increase,crop=\(w):\(h)"
                : "scale=\(w):\(h):force_original_aspect_ratio=decrease,pad=\(w):\(h):(ow-iw)/2:(oh-ih)/2:color=black@0"
            let color = appearance.brightness == 0 && appearance.contrast == 1 && appearance.saturation == 1 ? "" :
                ",eq=brightness=\(number(appearance.brightness)):contrast=\(number(appearance.contrast)):saturation=\(number(appearance.saturation))"
            let alpha = gainExpression(inFrames: appearance.fadeIn, outFrames: appearance.fadeOut,
                                       length: clip.duration, offset: clipOffset, variable: "N")
            let timeInClip = "(N+\(clipOffset))"
            let motionOpacity = clip.motion?.first { $0.property == .opacity }?.ffmpegExpression(at: timeInClip)
            let effect = appearance.opacity == 1 && appearance.fadeIn == 0 && appearance.fadeOut == 0 && motionOpacity == nil ? "" :
                ",geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='alpha(X,Y)*\(number(appearance.opacity))*\(alpha)*(\(motionOpacity ?? "1"))'"
            let motionFrame = "(t*\(number(rate.value))+\(start - clip.start))"
            let motionX = clip.motion?.first { $0.property == .offsetX }?.ffmpegExpression(at: motionFrame) ?? "0"
            let motionY = clip.motion?.first { $0.property == .offsetY }?.ffmpegExpression(at: motionFrame) ?? "0"
            let plate = "[v\(input)]"
            let trackEnd = "[layer\(input)]"
            filters.append("[\(input):v:0]setpts=(PTS-STARTPTS)/\(number(clip.playbackRate)),fps=\(rate.expression),trim=end_frame=\(span),scale=trunc(iw*sar/2)*2:ih,setsar=1,crop=iw*\(number(crop.width)):ih*\(number(crop.height)):iw*\(number(crop.x)):ih*\(number(crop.y))\(color),format=rgba,\(scaling)\(effect),setpts=PTS-STARTPTS+\(localOffset)\(plate)")
            filters.append("\(videoOutput)\(plate)overlay=x='\(x)+\(canvas.width)*(\(motionX))':y='\(y)+\(canvas.height)*(\(motionY))':enable='gte(t,\(number(rate.seconds(localOffset) - 0.25 / rate.value)))*lt(t,\(number(rate.seconds(localOffset + span) - 0.25 / rate.value)))':eof_action=pass:repeatlast=0:format=yuv444\(trackEnd)")
            videoOutput = trackEnd
        }
        filters.append("\(videoOutput)format=yuv420p[outv]")
        filters.append("\(audioOutputs.joined())amix=inputs=\(audioOutputs.count):duration=first:normalize=0,alimiter=limit=0.95:level=0:latency=1,apad=whole_len=\(sampleCount),atrim=end_sample=\(sampleCount)[outa]")
        return Graph(arguments: inputs, filter: filters.joined(separator: ";"))
    }

    private func renderSegment(_ graph: Graph, into folder: URL, canvas: Canvas, rate: Rate, frames: Int,
                               encoder: RenderRequest.Encoder, control: RenderControl) throws {
        let file = folder.appendingPathComponent("graph.txt")
        try graph.filter.write(to: file, atomically: true, encoding: .utf8)
        let codec = encoder == .videoToolbox
            ? ["-c:v", "h264_videotoolbox", "-allow_sw", "0", "-b:v", "8M"]
            : ["-c:v", "libx264", "-preset", "veryfast", "-crf", "19", "-threads", "3"]
        let args = ["-nostdin", "-hide_banner", "-loglevel", "error", "-filter_complex_threads", "2"] +
            graph.arguments + ["-/filter_complex", file.path, "-map", "[outv]", "-frames:v", "\(frames)"] + codec +
            ["-r", rate.expression, "-g", "\(frames)", "-color_primaries", "bt709", "-color_trc", "bt709",
             "-colorspace", "bt709", "-video_track_timescale", "\(rate.numerator * 4)", "picture.mp4",
             "-map", "[outa]", "-c:a", "pcm_s16le", "-f", "s16le", "audio.s16"]
        try MediaTools.run("ffmpeg", args, cwd: folder, monitor: control)
    }
}

private func number(_ value: Double) -> String {
    String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), value)
}

private func tempoFilters(_ rate: Double) -> String {
    var factor = rate
    var ratios: [Double] = []
    while factor > 2 { ratios.append(2); factor /= 2 }
    while factor < 0.5 { ratios.append(0.5); factor *= 2 }
    if factor != 1 { ratios.append(factor) }
    return ratios.map { ",atempo=\(number($0))" }.joined()
}

private func gainExpression(inFrames: Int, outFrames: Int, length: Int, offset: Int, variable: String) -> String {
    let inRamp = inFrames == 0 ? "1" : "clip((\(variable)+\(offset))/\(inFrames),0,1)"
    let outRamp = outFrames == 0 ? "1" : "clip((\(length)-\(variable)-\(offset))/\(outFrames),0,1)"
    return "\(inRamp)*\(outRamp)"
}

private func textPlate(_ text: String, canvas: Canvas, band: Rect?, at destination: URL) throws {
    guard let context = CGContext(data: nil, width: canvas.width, height: canvas.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw StudioError.io("Could not allocate the caption layer.")
    }
    let width = CGFloat(canvas.width), height = CGFloat(canvas.height)
    let size = max(CGFloat(10), min(width, height) * 0.045)
    let font = CTFontCreateWithName((band == nil ? "HelveticaNeue-Medium" : "HelveticaNeue-Bold") as CFString, size, nil)
    let alignment = NSMutableParagraphStyle()
    alignment.alignment = band == nil ? .left : .center
    let attributed = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        .paragraphStyle: alignment,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
    ])
    let setter = CTFramesetterCreateWithAttributedString(attributed)
    let bandPixels = band?.pixelFrame(on: canvas)
    let margin = size * 0.48
    let maxWidth = bandPixels.map { $0.width - 2 * margin - 6 } ?? width * 0.76
    let measured = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil,
                                                               CGSize(width: maxWidth, height: height * 0.34), nil)
    let innerHeight = ceil(measured.height) + 4
    if let bandPixels {
        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        guard innerHeight <= lineHeight * 2 + 8, innerHeight + margin * 1.5 <= bandPixels.height else {
            throw StudioError.invalid("Split this Reel caption into phrases that fit in two lines.")
        }
    }
    let box = CGRect(x: (bandPixels?.midX ?? width / 2) - measured.width / 2,
                     y: bandPixels.map { height - $0.midY - innerHeight / 2 } ?? height * 0.10,
                     width: measured.width + 3, height: innerHeight)
    context.setFillColor(CGColor(gray: 0.045, alpha: 0.86))
    context.addPath(CGPath(roundedRect: box.insetBy(dx: -margin, dy: -margin * 0.75),
                           cornerWidth: margin * 0.55, cornerHeight: margin * 0.55, transform: nil))
    context.fillPath()
    let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box, transform: nil), nil)
    guard CTFrameGetVisibleStringRange(frame).length >= attributed.length else {
        throw StudioError.invalid("A caption is too long for the selected canvas. Split it into readable cues.")
    }
    context.textMatrix = .identity
    CTFrameDraw(frame, context)
    guard let image = context.makeImage(), let dest = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw StudioError.io("Could not create a caption image.")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw StudioError.io("Could not save the caption image.") }
}

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
