import CryptoKit
import Foundation
import Network

public struct JobSubmission: Codable, Equatable {
    public var requestID: UUID
    public var project: UUID
    public var revision: Int64
    public var render: RenderRequest
    public init(requestID: UUID, project: UUID, revision: Int64, render: RenderRequest) {
        self.requestID = requestID; self.project = project; self.revision = revision; self.render = render
    }
}

public struct Job: Codable, Equatable {
    public enum State: String, Codable { case queued, running, succeeded, failed, canceled }
    public var request: JobSubmission
    public var state: State = .queued
    public var progress: Double = 0
    public var message: String?
    public var receipt: RenderReceipt?
}

private struct OperatorEdit: Codable {
    var base: Int64
    var label: String
    var edits: [Edit]
}
private struct OperatorHistory: Codable { var base: Int64 }
private struct ProjectName: Codable { var name: String }
private struct AssetState: Codable { var asset: String; var snapshot: Snapshot }

/// One Studio worker owns the queue. Every request names a project in its
/// dedicated workspace and authenticates before accessing a project.
public final class StudioWorker: @unchecked Sendable {
    private let workspace: URL
    private let scratch: URL
    private let tokenFile: URL
    private let projectScope: UUID?
    private let files = FileManager.default
    private let network = DispatchQueue(label: "video-engine.connections")
    private let writer = DispatchQueue(label: "video-engine.worker-state")
    private let renders = DispatchQueue(label: "video-engine.render-worker")
    private var controls: [UUID: RenderControl] = [:]
    private var active: UUID?
    private var liveHTTP = 0
    private let maximumBody = 32 * 1024 * 1024

    public init(workspace: URL, scratch: URL, tokenFile: URL, projectScope: UUID? = nil) throws {
        self.workspace = workspace.standardizedFileURL
        self.scratch = scratch.standardizedFileURL
        self.tokenFile = tokenFile.standardizedFileURL
        self.projectScope = projectScope
        _ = try suppliedToken()
        for directory in [self.workspace, projects, jobs] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw StudioError.invalid("Worker directories must be regular local directories.")
            }
        }
    }

    private var projects: URL { workspace.appendingPathComponent("projects", isDirectory: true) }
    private var jobs: URL { workspace.appendingPathComponent("jobs", isDirectory: true) }

    public func run(port: Int) throws {
        guard (1024...65535).contains(port), let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw StudioError.invalid("The worker port must be between 1024 and 65535.")
        }
        let lockPath = workspace.appendingPathComponent("worker.lock").path
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw StudioError.io("Could not open the worker lock.") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw StudioError.conflict("A worker already owns this workspace.")
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let exited = DispatchSemaphore(value: 0)
        let failure = ListenerFailure()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                try? FileHandle.standardError.write(contentsOf: Data("Video Engine worker is ready on loopback.\n".utf8))
            case let .failed(error):
                failure.error = error
                exited.signal()
            case .cancelled:
                exited.signal()
            default: break
            }
        }
        let recovering = try listJobs().filter { $0.state == .running && allows($0.request.project) }
        for var job in recovering {
            let video = artifact(job.request.requestID)
            if let data = try? Data(contentsOf: directory(job.request.requestID).appendingPathComponent("receipt.json")),
               let receipt = try? StudioJSON.decode(RenderReceipt.self, from: data),
               (try? MediaTools.sha256(video)) == receipt.artifactSHA256 {
                job.state = .succeeded; job.receipt = receipt; job.progress = 1
            } else {
                try? files.removeItem(at: video)
                job.state = .queued; job.progress = 0
            }
            try save(job)
        }
        listener.start(queue: network)
        writer.async { self.pump() }
        exited.wait()
        if let error = failure.error { throw error }
    }

    private func suppliedToken() throws -> String {
        let info = try tokenFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let attributes = try files.attributesOfItem(atPath: tokenFile.path)
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              (64...128).contains(info.fileSize ?? 0), mode & 0o077 == 0 else {
            throw StudioError.invalid("Use a private regular token file containing a 64-character random hex credential.")
        }
        let value = try String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count == 64, value.allSatisfy({ "0123456789abcdef".contains($0) }) else {
            throw StudioError.invalid("The worker token must contain exactly 64 lowercase hexadecimal characters.")
        }
        return value
    }

    private func authenticated(_ header: String?) -> Bool {
        guard let header, header.hasPrefix("Bearer "), let expected = try? suppliedToken() else { return false }
        let actual = Array(header.dropFirst(7).utf8)
        let desired = Array(expected.utf8)
        guard actual.count == desired.count else { return false }
        return zip(actual, desired).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func accept(_ connection: NWConnection) {
        guard liveHTTP < 8 else { connection.cancel(); return }
        liveHTTP += 1
        let session = HTTPSession(connection: connection, worker: self)
        connection.start(queue: network)
        network.asyncAfter(deadline: .now() + 30) { [weak session] in session?.timeout() }
        session.receive()
    }

    fileprivate func closed() { liveHTTP -= 1 }

    fileprivate func process(_ session: HTTPSession, request: HTTPRequest) {
        guard authenticated(request.fields["authorization"]) else {
            session.send(.error(401, "Pair this client before accessing the Studio."))
            return
        }
        writer.async {
            let response: HTTPResponse
            do { response = try self.route(request) }
            catch StudioError.conflict(let reason) { response = .error(409, reason) }
            catch StudioError.invalid(let reason) { response = .error(400, reason) }
            catch StudioError.io(let reason) { response = .error(422, reason) }
            catch { response = .error(422, "The studio could not complete this request.") }
            self.network.async { session.send(response) }
        }
    }

    fileprivate func verifyHeaders(_ fields: [String: String], size: Int) -> HTTPResponse? {
        guard authenticated(fields["authorization"]) else { return .error(401, "Pair this client before accessing the Studio.") }
        return size <= maximumBody ? nil : .error(413, "This request exceeds the worker transfer limit.")
    }

    private func route(_ request: HTTPRequest) throws -> HTTPResponse {
        let path = request.path.split(separator: "/").map(String.init)
        if request.method == "GET", path == ["v1", "health"] {
            return try .json(["service": "video-engine", "host": ProcessInfo.processInfo.hostName, "version": "0.1.0"])
        }
        if request.method == "GET", path == ["v1", "capabilities"] {
            return try .json(["project.create", "project.inspect", "project.import", "project.edit", "project.undo",
                              "project.redo", "render.submit", "render.status", "render.cancel", "render.artifact"])
        }
        if request.method == "POST", path == ["v1", "projects"] {
            guard projectScope == nil else { return .error(403, "This credential is scoped to an existing project.") }
            let name = try StudioJSON.decode(ProjectName.self, from: request.body).name
            let project = Project(name)
            return try .json(Store(projectURL(project.id), create: project).read(), status: 201)
        }
        if path.count >= 3, path[0...1] == ["v1", "projects"], let id = UUID(uuidString: path[2]) {
            guard allows(id) else { return .error(404, "Unknown project.") }
            let store = try existingProject(id)
            if request.method == "GET", path.count == 3 { return try .json(store.read()) }
            if request.method == "POST", path.count == 4 {
                switch path[3] {
                case "edits":
                    let edit = try StudioJSON.decode(OperatorEdit.self, from: request.body)
                    for action in edit.edits {
                        if case .registerAsset = action { throw StudioError.invalid("Import assets through the media endpoint.") }
                    }
                    return try .json(store.apply(edit.edits, base: edit.base, label: edit.label))
                case "undo", "redo":
                    let data = try StudioJSON.decode(OperatorHistory.self, from: request.body)
                    return try .json(path[3] == "undo" ? store.undo(base: data.base) : store.redo(base: data.base))
                case "media":
                    guard let raw = request.fields["x-filename"], let name = raw.removingPercentEncoding,
                          !name.isEmpty, name.count <= 160, name == URL(fileURLWithPath: name).lastPathComponent,
                          MediaTools.extensions.contains(URL(fileURLWithPath: name).pathExtension.lowercased()),
                          let hash = request.fields["x-content-sha256"],
                          let base = request.fields["x-base-revision"].flatMap(Int64.init) else {
                        throw StudioError.invalid("Supply a media file name, base revision, and SHA256.")
                    }
                    let actual = SHA256.hash(data: request.body).map { String(format: "%02x", $0) }.joined()
                    guard actual == hash else { throw StudioError.invalid("The transferred media does not match its hash.") }
                    let staging = store.root.appendingPathComponent(".upload-\(UUID().uuidString)", isDirectory: true)
                    try files.createDirectory(at: staging, withIntermediateDirectories: false)
                    defer { try? files.removeItem(at: staging) }
                    let source = staging.appendingPathComponent(name)
                    try request.body.write(to: source, options: .withoutOverwriting)
                    let result = try MediaTools.importFile(source, into: store, base: base)
                    return try .json(AssetState(asset: hash, snapshot: result), status: 201)
                default: break
                }
            }
        }
        if request.method == "POST", path == ["v1", "jobs"] {
            let submission = try StudioJSON.decode(JobSubmission.self, from: request.body)
            guard allows(submission.project) else { return .error(404, "Unknown project.") }
            if let old = try? read(submission.requestID) {
                guard allows(old.request.project) else { return .error(404, "Unknown job.") }
                guard old.request == submission else { throw StudioError.conflict("That request ID already has different inputs.") }
                return try .json(old)
            }
            let store = try existingProject(submission.project)
            let project = try store.read(revision: submission.revision).project
            guard let sequence = project.sequences.first(where: { $0.id == submission.render.sequence }),
                  submission.render.from >= 0,
                  (submission.render.to ?? sequence.duration) <= sequence.duration,
                  (submission.render.to ?? sequence.duration) > submission.render.from else {
                throw StudioError.invalid("The requested sequence or range does not exist in this revision.")
            }
            let pending = try listJobs().filter { $0.state == .queued || $0.state == .running }
            guard pending.count < 32 else { throw StudioError.conflict("The render queue is full.") }
            let job = Job(request: submission)
            try save(job)
            writer.async { self.pump() }
            return try .json(job, status: 202)
        }
        if path.count >= 3, path[0...1] == ["v1", "jobs"], let id = UUID(uuidString: path[2]) {
            guard var job = try? read(id), allows(job.request.project) else { return .error(404, "No job has that ID.") }
            if request.method == "GET", path.count == 3 { return try .json(job) }
            if request.method == "POST", path.count == 4, path[3] == "cancel" {
                if job.state == .queued || job.state == .running {
                    controls[id]?.cancel()
                    job.state = .canceled
                    job.message = "Canceled by the operator."
                    try save(job)
                    return try .json(job)
                }
                return .error(409, "This job has already finished.")
            }
            if request.method == "GET", path.count == 4, path[3] == "artifact", job.state == .succeeded {
                let location = artifact(id)
                guard let hashes = job.receipt?.artifactSHA256,
                      let bytes = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
                    return .error(404, "The rendered artifact is missing.")
                }
                return .file(location, length: bytes, hash: hashes)
            }
        }
        return .error(404, "Unknown Studio endpoint.")
    }

    private func pump() {
        guard active == nil else { return }
        do {
            guard var next = try listJobs().filter({ $0.state == .queued && allows($0.request.project) }).first else { return }
            let id = next.request.requestID
            let control = RenderControl()
            next.state = .running
            try save(next)
            controls[id] = control
            active = id
            let request = next.request
            renders.async {
                let result = Result { () throws -> RenderReceipt in
                    let store = try self.existingProject(request.project)
                    let snapshot = try store.read(revision: request.revision)
                    let destination = self.artifact(id)
                    return try Renderer(scratch: self.scratch).render(request.render, snapshot: snapshot, store: store,
                                                                       to: destination, control: control) { progress in
                        self.writer.async { self.updateProgress(id, progress) }
                    }
                }
                self.writer.async { self.finish(id, result) }
            }
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("Could not load the render queue.\n".utf8))
        }
    }

    private func updateProgress(_ id: UUID, _ progress: Double) {
        guard var job = try? read(id), job.state == .running else { return }
        job.progress = min(0.99, progress)
        try? save(job)
    }

    private func finish(_ id: UUID, _ result: Result<RenderReceipt, Error>) {
        defer { controls[id] = nil; active = nil; pump() }
        guard var job = try? read(id) else { return }
        guard job.state == .running else {
            try? files.removeItem(at: artifact(id))
            return
        }
        do {
            switch result {
            case let .success(receipt):
                try StudioJSON.encode(receipt).write(to: directory(id).appendingPathComponent("receipt.json"), options: .atomic)
                job.state = .succeeded; job.progress = 1; job.receipt = receipt
            case let .failure(error):
                job.state = .failed; job.message = error.localizedDescription
            }
            try save(job)
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("Could not finalize the render job record.\n".utf8))
        }
    }

    private func listJobs() throws -> [Job] {
        try files.contentsOfDirectory(at: jobs, includingPropertiesForKeys: [.creationDateKey])
            .filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .sorted {
                let one = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let two = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return one == two ? $0.lastPathComponent < $1.lastPathComponent : one < two
            }.compactMap { path in
                guard files.fileExists(atPath: path.appendingPathComponent("job.json").path),
                      let id = UUID(uuidString: path.lastPathComponent) else { return nil }
                return try read(id)
            }
    }

    private func allows(_ project: UUID) -> Bool { projectScope == nil || projectScope == project }
    private func projectURL(_ id: UUID) -> URL { projects.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func existingProject(_ id: UUID) throws -> Store {
        let location = projectURL(id)
        let values = try? location.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { throw StudioError.invalid("Unknown project.") }
        return try Store(location)
    }
    private func directory(_ id: UUID) -> URL { jobs.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func artifact(_ id: UUID) -> URL { directory(id).appendingPathComponent("output.mp4") }
    private func read(_ id: UUID) throws -> Job {
        try StudioJSON.decode(Job.self, from: Data(contentsOf: directory(id).appendingPathComponent("job.json")))
    }
    private func save(_ job: Job) throws {
        let path = directory(job.request.requestID)
        try files.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try StudioJSON.encode(job).write(to: path.appendingPathComponent("job.json"), options: .atomic)
    }
}

private final class ListenerFailure: @unchecked Sendable { var error: Error? }

fileprivate struct HTTPRequest {
    var method: String
    var path: String
    var fields: [String: String]
    var body: Data
}

fileprivate enum HTTPResponse {
    case bytes(Data, status: Int)
    case file(URL, length: Int, hash: String)

    static func json<T: Encodable>(_ item: T, status: Int = 200) throws -> HTTPResponse {
        .bytes(try StudioJSON.encode(item), status: status)
    }
    static func error(_ status: Int, _ reason: String) -> HTTPResponse {
        .bytes((try? StudioJSON.encode(["error": reason])) ?? Data(), status: status)
    }
}

fileprivate final class HTTPSession: @unchecked Sendable {
    private let connection: NWConnection
    private let worker: StudioWorker
    private var buffer = Data()
    private var header: HTTPRequest?
    private var required = 0
    private var closed = false
    private var handedOff = false

    init(connection: NWConnection, worker: StudioWorker) {
        self.connection = connection; self.worker = worker
    }

    func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
            if self.closed { return }
            if let data { self.buffer.append(data) }
            do {
                if self.header == nil, let split = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = try self.parse(Data(self.buffer[..<split.lowerBound]))
                    self.buffer = Data(self.buffer[split.upperBound...])
                    self.required = Int(head.fields["content-length"] ?? "0") ?? -1
                    guard self.required >= 0 else { throw StudioError.invalid("Invalid Content-Length.") }
                    if let denial = self.worker.verifyHeaders(head.fields, size: self.required) {
                        self.send(denial)
                        return
                    }
                    self.header = head
                }
                if var request = self.header, self.buffer.count >= self.required {
                    guard self.buffer.count == self.required else { throw StudioError.invalid("Unexpected trailing request data.") }
                    request.body = self.buffer
                    self.handedOff = true
                    self.worker.process(self, request: request)
                } else if (self.header == nil && self.buffer.count > 8192) || complete || error != nil {
                    self.close()
                } else {
                    self.receive()
                }
            } catch {
                self.send(.error(400, "Malformed Studio request."))
            }
        }
    }

    func timeout() { if !handedOff { close() } }

    private func parse(_ data: Data) throws -> HTTPRequest {
        guard data.count <= 8192, let text = String(data: data, encoding: .utf8) else {
            throw StudioError.invalid("Invalid header.")
        }
        let lines = text.components(separatedBy: "\r\n")
        let request = lines.first?.split(separator: " ").map(String.init) ?? []
        guard request.count == 3, ["GET", "POST"].contains(request[0]),
              request[1].hasPrefix("/"), !request[1].contains("?"),
              ["HTTP/1.1", "HTTP/1.0"].contains(request[2]) else {
            throw StudioError.invalid("Invalid request.")
        }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { throw StudioError.invalid("Invalid field.") }
            let name = pair[0].lowercased()
            guard fields[name] == nil, name != "transfer-encoding", name != "expect" else {
                throw StudioError.invalid("Unsupported header.")
            }
            fields[name] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        return HTTPRequest(method: request[0], path: request[1], fields: fields, body: Data())
    }

    func send(_ response: HTTPResponse) {
        guard !closed else { return }
        switch response {
        case let .bytes(body, status):
            let head = headers(status, type: "application/json", length: body.count)
            connection.send(content: head + body, completion: .contentProcessed { _ in self.close() })
        case let .file(url, length, hash):
            guard let handle = try? FileHandle(forReadingFrom: url) else { send(.error(404, "Missing file.")); return }
            let head = headers(200, type: "video/mp4", length: length, extra: "X-Artifact-SHA256: \(hash)\r\n")
            connection.send(content: head, completion: .contentProcessed { error in
                if error != nil { try? handle.close(); self.close() }
                else { self.sendFile(handle, left: length) }
            })
        }
    }

    private func sendFile(_ handle: FileHandle, left: Int) {
        guard left > 0, let block = try? handle.read(upToCount: min(left, 512 * 1024)), !block.isEmpty else {
            try? handle.close(); close(); return
        }
        connection.send(content: block, completion: .contentProcessed { error in
            if error != nil { try? handle.close(); self.close() }
            else { self.sendFile(handle, left: left - block.count) }
        })
    }

    private func headers(_ status: Int, type: String, length: Int, extra: String = "") -> Data {
        let reasons = [200: "OK", 201: "Created", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized",
                       403: "Forbidden", 404: "Not Found", 409: "Conflict", 413: "Content Too Large", 422: "Unprocessable Content"]
        return Data(("HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\nContent-Length: \(length)\r\n" +
                     "Content-Type: \(type)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n" +
                     "\(extra)Connection: close\r\n\r\n").utf8)
    }

    private func close() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        worker.closed()
    }
}
