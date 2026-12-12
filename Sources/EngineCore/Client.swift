import Foundation

/// HTTPS on a paired tailnet URL. Loopback HTTP is also supported for a
/// local worker and installation qualification.
public struct StudioClient {
    let base: URL
    private let credential: String

    public init(base: URL, tokenFile: URL) throws {
        guard let host = base.host, !host.isEmpty, base.user == nil, base.password == nil,
              base.query == nil, base.fragment == nil, base.path.isEmpty || base.path == "/",
              base.scheme == "https" || (base.scheme == "http" && host == "127.0.0.1") else {
            throw StudioError.invalid("Use the paired HTTPS Studio URL or private loopback for a local test.")
        }
        let mode = (try FileManager.default.attributesOfItem(atPath: tokenFile.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        let attributes = try tokenFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard mode & 0o077 == 0, attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (64...128).contains(attributes.fileSize ?? 0) else {
            throw StudioError.invalid("Use a private token file for the paired client.")
        }
        let token = try String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count == 64, token.allSatisfy({ "0123456789abcdef".contains($0) }) else {
            throw StudioError.invalid("The paired credential has an invalid format.")
        }
        self.base = base
        credential = token
    }

    public func get(_ path: String) async throws -> Data { try await send(path, method: "GET") }

    public func post(_ path: String, json: Data) async throws -> Data {
        try await send(path, method: "POST", body: json, headers: ["Content-Type": "application/json"])
    }

    public func importMedia(_ path: URL, to project: UUID, base revision: Int64) async throws -> Data {
        let size = try path.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...(32 * 1024 * 1024)).contains(size) else {
            throw StudioError.invalid("This worker accepts up to 32 MiB in one source upload.")
        }
        let filename = path.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics
            .union(CharacterSet(charactersIn: "._-"))) ?? ""
        return try await send("/v1/projects/\(project.uuidString)/media", method: "POST",
                              body: Data(contentsOf: path), headers: [
                                "Content-Type": "application/octet-stream",
                                "X-Filename": filename,
                                "X-Base-Revision": String(revision),
                                "X-Content-SHA256": MediaTools.sha256(path),
                              ])
    }

    public func download(job: UUID, to file: URL) async throws -> String {
        let request = try makeRequest("/v1/jobs/\(job.uuidString)/artifact", method: "GET")
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(for: request)
        let http = try checked(response)
        guard let hash = http.value(forHTTPHeaderField: "X-Artifact-SHA256"),
              try MediaTools.sha256(temporary) == hash else {
            throw StudioError.io("The remote artifact failed SHA256 verification.")
        }
        let stage = file.deletingLastPathComponent().appendingPathComponent(".download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stage) }
        try FileManager.default.copyItem(at: temporary, to: stage)
        try FileManager.default.moveItem(at: stage, to: file)
        return hash
    }

    private func send(_ path: String, method: String, body: Data? = nil, headers: [String: String] = [:]) async throws -> Data {
        var request = try makeRequest(path, method: method)
        request.httpBody = body
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        _ = try checked(response, errorBody: data)
        return data
    }

    private func makeRequest(_ path: String, method: String) throws -> URLRequest {
        guard path.hasPrefix("/v1/"), !path.contains(".."),
              path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "/" || $0 == "-") }),
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw StudioError.invalid("Use a versioned Studio API path.")
        }
        parts.path = path
        guard let url = parts.url else { throw StudioError.invalid("Malformed Studio URL.") }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = method
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        return request
    }

    private func checked(_ response: URLResponse, errorBody: Data? = nil) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw StudioError.io("The Studio answered with an invalid response.") }
        guard (200...299).contains(http.statusCode) else {
            let reason = errorBody.flatMap { try? StudioJSON.decode([String: String].self, from: $0) }?["error"]
            throw StudioError.io("Studio HTTP \(http.statusCode). \(reason ?? "The request was not accepted.")")
        }
        return http
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
