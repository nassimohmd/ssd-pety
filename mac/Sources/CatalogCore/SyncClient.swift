import Foundation

public enum SyncError: Error, LocalizedError {
    case notRegistered
    case unauthorized
    case http(Int, String)
    case badURL

    public var errorDescription: String? {
        switch self {
        case .notRegistered: return "This Mac isn’t connected to a server yet."
        case .unauthorized: return "The server didn’t accept this Mac. It may have been removed; reconnect in Settings."
        case .http(let code, let msg): return msg.isEmpty ? "Server error \(code)." : msg
        case .badURL: return "The server address isn’t valid."
        }
    }
}

/// Talks to the sync server. See docs/API.md in the repository.
public final class SyncClient: @unchecked Sendable {
    public var baseURL: URL?
    public var token: String
    private let session: URLSession

    public init(serverURL: String, token: String) {
        self.baseURL = SyncClient.normalize(serverURL)
        self.token = token
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 70
        cfg.waitsForConnectivity = false
        cfg.httpAdditionalHeaders = ["Accept-Encoding": "gzip"]
        self.session = URLSession(configuration: cfg)
    }

    /// Accepts "studio-nas:8090", "100.64.1.2:8090" or a full URL.
    public static func normalize(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if !t.contains("://") { t = "http://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        guard let u = URL(string: t), u.host != nil else { return nil }
        return u
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                         encoding: String? = nil, auth: Bool = true, timeout: TimeInterval = 30) throws -> URLRequest {
        guard let base = baseURL, var comps = URLComponents(url: base.appendingPathComponent("api/catalog" + path), resolvingAgainstBaseURL: false) else { throw SyncError.badURL }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw SyncError.badURL }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        if auth {
            guard !token.isEmpty else { throw SyncError.notRegistered }
            r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let encoding { r.setValue(encoding, forHTTPHeaderField: "Content-Encoding") }
        }
        return r
    }

    private func send(_ r: URLRequest) async throws -> Data {
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw SyncError.unauthorized }
        guard (200..<300).contains(code) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? ""
            throw SyncError.http(code, msg)
        }
        return data
    }

    private func json<T: Encodable>(_ v: T) throws -> Data { try JSONEncoder().encode(v) }
    private func decode<T: Decodable>(_ t: T.Type, _ d: Data) throws -> T { try JSONDecoder().decode(T.self, from: d) }

    public func health() async throws {
        _ = try await send(request("GET", "/health", auth: false, timeout: 8))
    }

    public func register(teamKey: String, name: String, userName: String, machineId: String) async throws -> (deviceId: String, token: String) {
        struct Body: Encodable { let teamKey, name, userName, machineId: String }
        struct Resp: Decodable { let deviceId, token: String }
        let d = try await send(request("POST", "/register", body: json(Body(teamKey: teamKey, name: name, userName: userName, machineId: machineId)), auth: false))
        let r = try decode(Resp.self, d)
        return (r.deviceId, r.token)
    }

    public func heartbeat(state: String) async throws {
        _ = try await send(request("POST", "/heartbeat", body: json(["state": state]), timeout: 5))
    }

    @discardableResult
    public func mount(driveId: String, info: DriveInfo, at: Int64) async throws -> DriveRecord {
        struct Body: Encodable { let name, volumeUUID, hwSerial, fsType: String; let capacity, used, at: Int64 }
        let b = Body(name: info.name, volumeUUID: info.volumeUUID, hwSerial: info.hwSerial, fsType: info.fsType, capacity: info.capacity, used: info.used, at: at)
        return try decode(DriveRecord.self, await send(request("POST", "/drives/\(esc(driveId))/mount", body: json(b))))
    }

    @discardableResult
    public func unmount(driveId: String, used: Int64, at: Int64) async throws -> DriveRecord {
        try decode(DriveRecord.self, await send(request("POST", "/drives/\(esc(driveId))/unmount", body: json(["used": used, "at": at]))))
    }

    /// Uploads a full folder list, compressed (raw DEFLATE, which the server accepts as Content-Encoding: deflate).
    public func putSnapshot(driveId: String, body: SnapshotBody) async throws -> DriveRecord {
        let raw = try json(body)
        let compressed = (try? (raw as NSData).compressed(using: .zlib) as Data) ?? raw
        let enc = compressed.count < raw.count ? "deflate" : nil
        let r = try request("PUT", "/drives/\(esc(driveId))/snapshot", body: enc == nil ? raw : compressed, encoding: enc, timeout: 300)
        return try decode(DriveRecord.self, await send(r))
    }

    public func folders(driveId: String) async throws -> [FolderRecord] {
        try decode([FolderRecord].self, await send(request("GET", "/drives/\(esc(driveId))/folders", timeout: 120)))
    }

    public func changes(since: Int64, wait: Int) async throws -> ChangesResponse {
        let r = try request("GET", "/changes", query: [URLQueryItem(name: "since", value: String(since)), URLQueryItem(name: "wait", value: String(wait))],
                            timeout: TimeInterval(wait + 20))
        return try decode(ChangesResponse.self, await send(r))
    }

    @discardableResult
    public func putMark(_ m: MarkRecord) async throws -> MarkRecord {
        try decode(MarkRecord.self, await send(request("PUT", "/marks", body: json(m))))
    }

    @discardableResult
    public func setIgnored(driveId: String, ignored: Bool) async throws -> DriveRecord {
        try decode(DriveRecord.self, await send(request("POST", "/drives/\(esc(driveId))/ignore", body: json(["ignored": ignored]))))
    }

    // MARK: Updates

    /// The newest version on the server, or nil if none was uploaded yet.
    public func latestRelease() async throws -> ReleaseInfo? {
        do {
            return try decode(ReleaseInfo.self, await send(request("GET", "/releases/latest", timeout: 15)))
        } catch SyncError.http(404, _) {
            return nil
        }
    }

    /// Downloads a release zip to `destination`, reporting 0...1 as it goes.
    public func downloadRelease(build: Int, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let r = try request("GET", "/releases/\(build)/download", timeout: 120)
        let (tmp, resp) = try await session.download(for: r, delegate: DownloadProgress(progress))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw SyncError.unauthorized }
        guard (200..<300).contains(code) else { throw SyncError.http(code, "Couldn’t download the update (error \(code)).") }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tmp, to: destination)
    }

    private func esc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s }
}

private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { report(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
