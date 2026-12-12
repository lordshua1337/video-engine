import CryptoKit
import Foundation

public enum MediaTools {
    public static let extensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "webm", "avi", "wav", "aif", "aiff", "flac", "mp3", "m4a",
        "aac", "ogg", "opus", "png", "jpeg", "jpg", "tif", "tiff", "bmp", "webp", "gif", "heic"
    ]
    static let images: Set<String> = ["png", "jpeg", "jpg", "tif", "tiff", "bmp", "webp", "heic"]
    static let demuxers = "mov,matroska,webm,avi,wav,aiff,flac,mp3,aac,ogg,image2,png_pipe,jpeg_pipe,tiff_pipe,bmp_pipe,webp_pipe,gif"

    public static func executable(_ name: String) throws -> URL {
        let currentPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for path in (["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] + currentPath.split(separator: ":").map(String.init))
            where path.hasPrefix("/") {
            let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: file.path) { return file }
        }
        throw StudioError.io("Could not find \(name). Install the qualified FFmpeg build and try again.")
    }

    @discardableResult
    public static func run(_ name: String, _ args: [String], cwd: URL? = nil,
                           monitor: RenderControl? = nil) throws -> Data {
        try run(executable(name), args, cwd: cwd, monitor: monitor)
    }

    @discardableResult
    static func run(_ binary: URL, _ args: [String], cwd: URL? = nil,
                    monitor: RenderControl? = nil) throws -> Data {
        try monitor?.check()
        let name = binary.lastPathComponent
        let process = Process()
        process.executableURL = binary
        process.arguments = args
        process.currentDirectoryURL = cwd
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        monitor?.attach(process)
        defer { monitor?.detach(process) }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try monitor?.check()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: output.suffix(3500), as: UTF8.self)
            throw StudioError.io("\(name) exited \(process.terminationStatus). \(detail)")
        }
        return output
    }

    public static func sha256(_ file: URL) throws -> String {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var hash = SHA256()
        while let data = try reader.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public struct Stream: Decodable {
        public let codec_type: String
        public let width: Int?
        public let height: Int?
        public let duration: String?
        public let nb_read_frames: String?
        public let pix_fmt: String?
        public let sample_aspect_ratio: String?
        public let side_data_list: [SideData]?
        public struct SideData: Decodable { let rotation: Int? }
        public let disposition: [String: Int]?
    }

    public struct Info: Decodable {
        public struct Container: Decodable { public let duration: String? }
        public let streams: [Stream]
        public let format: Container
        var video: Stream? { streams.first { $0.codec_type == "video" && $0.disposition?["attached_pic"] != 1 } }
        var audio: Stream? { streams.first { $0.codec_type == "audio" } }
        var duration: Double? { format.duration.flatMap(Double.init) }
    }

    public static func probe(_ path: URL, countFrames: Bool = false, monitor: RenderControl? = nil) throws -> Info {
        var args = ["-v", "error", "-protocol_whitelist", "file,pipe", "-format_whitelist", demuxers]
        if countFrames { args.append("-count_frames") }
        args += ["-show_streams", "-show_format", "-of", "json", path.path]
        return try StudioJSON.decode(Info.self, from: run("ffprobe", args, monitor: monitor))
    }

    public static func importFile(_ file: URL, into store: Store, base: Int64,
                                  origin: AssetOrigin = .imported, credit: String = "") throws -> Snapshot {
        let extensionName = file.pathExtension.lowercased()
        guard extensions.contains(extensionName) else { throw StudioError.invalid("Unsupported source extension.") }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let bytes = info.fileSize, bytes > 0 else {
            throw StudioError.invalid("Select a regular media file.")
        }
        let stage = store.mediaDirectory.appendingPathComponent(".import-\(UUID().uuidString).\(extensionName)")
        defer { try? FileManager.default.removeItem(at: stage) }
        try FileManager.default.copyItem(at: file, to: stage)
        let id = try sha256(stage)
        let current = try store.read()
        guard current.revision == base else { throw StudioError.conflict("The project changed before import.") }
        if let existing = current.project.assets[id] {
            _ = try store.media(for: existing)
            return current
        }
        let data = try probe(stage)
        guard data.video != nil || data.audio != nil else { throw StudioError.invalid("This file has no supported media stream.") }
        let kind: AssetKind = images.contains(extensionName) ? .image : (data.video == nil ? .audio : .video)
        let scopedDuration = data.video?.duration.flatMap(Double.init) ??
            data.audio?.duration.flatMap(Double.init) ?? data.duration
        let name = file.deletingPathExtension().lastPathComponent
        let asset = Asset(id: id, name: name, file: "\(id).\(extensionName)", kind: kind, origin: origin,
                          duration: kind == .image ? nil : scopedDuration, hasVideo: data.video != nil,
                          hasAudio: data.audio != nil, width: data.video?.width, height: data.video?.height,
                          bytes: Int64(bytes), credit: credit)
        try publishAsset(stage, as: asset, in: store)
        return try store.apply([.registerAsset(asset)], base: base, label: "Import source")
    }

    static func publishAsset(_ file: URL, as asset: Asset, in store: Store) throws {
        let destination = store.mediaDirectory.appendingPathComponent(asset.file)
        do {
            try FileManager.default.moveItem(at: file, to: destination)
        } catch {
            // An identical import can win the atomic move on another connection.
            let existing = try store.media(for: asset)
            guard try sha256(existing) == asset.id else { throw StudioError.io("The import destination was occupied by different bytes.") }
        }
    }
}

public final class RenderControl: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var running: Process?
    public init() {}

    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        if let running, running.isRunning { running.terminate() }
    }

    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if stopped { throw StudioError.canceled }
    }

    func attach(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        running = process
        if stopped, process.isRunning { process.terminate() }
    }

    func detach(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        if running === process { running = nil }
    }
}
