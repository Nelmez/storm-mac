import Foundation

struct PBError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { status == 0 ? message : "Server said \(status): \(message)" }
    var isAuth: Bool { status == 401 || status == 403 }
    var isNotFound: Bool { status == 404 }
    /// A 4xx the server will keep refusing (bad data); retrying won't help.
    var isPermanent: Bool { (400..<500).contains(status) && !isAuth && status != 404 && status != 429 }
}

/// Minimal REST client for the parts of the PocketBase API that Storm uses.
/// Written against PocketBase v0.23+ (users auth collection, `_superusers`).
final class PocketBaseClient {
    var baseURL: URL
    var token: String?
    private let session: URLSession
    private let realtimeSession: URLSession

    init(baseURL: URL) {
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60 * 60 // big uploads
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
        let rt = URLSessionConfiguration.default
        rt.timeoutIntervalForRequest = 10 * 60 // the stream can sit quiet for a while
        rt.timeoutIntervalForResource = 24 * 60 * 60
        realtimeSession = URLSession(configuration: rt)
    }

    // MARK: Plumbing

    private func url(_ path: String, _ query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query
            // URLComponents leaves "+" alone, which servers read as a space.
            comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return comps.url!
    }

    private func makeRequest(_ method: String, _ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue(token, forHTTPHeaderField: "Authorization") }
        return req
    }

    private func decode(_ data: Data, _ response: URLResponse) throws -> [String: Any] {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            var message = obj["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: status)
            if let fieldErrors = obj["data"] as? [String: Any], !fieldErrors.isEmpty {
                let detail = fieldErrors.compactMap { k, v in ((v as? [String: Any])?["message"] as? String).map { "\(k): \($0)" } }
                if !detail.isEmpty { message += " (" + detail.joined(separator: "; ") + ")" }
            }
            throw PBError(status: status, message: message)
        }
        return obj
    }

    private func send(_ req: URLRequest) async throws -> [String: Any] {
        do {
            let (data, response) = try await session.data(for: req)
            return try decode(data, response)
        } catch let e as PBError {
            throw e
        } catch {
            throw PBError(status: 0, message: "Can't reach the server (\(error.localizedDescription))")
        }
    }

    func json(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> [String: Any] {
        var req = makeRequest(method, url(path, query))
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await send(req)
    }

    // MARK: Health and auth

    func health() async throws { _ = try await json("GET", "api/health") }

    func authWithPassword(email: String, password: String) async throws -> (token: String, record: [String: Any]) {
        let r = try await json("POST", "api/collections/users/auth-with-password", body: ["identity": email, "password": password])
        guard let t = r["token"] as? String else { throw PBError(status: 0, message: "No token in reply") }
        return (t, r["record"] as? [String: Any] ?? [:])
    }

    func authRefresh() async throws -> String {
        let r = try await json("POST", "api/collections/users/auth-refresh")
        guard let t = r["token"] as? String else { throw PBError(status: 0, message: "No token in reply") }
        return t
    }

    // MARK: Records

    func list(_ collection: String, filter: String?, sort: String, perPage: Int) async throws -> [[String: Any]] {
        var q = [URLQueryItem(name: "sort", value: sort),
                 URLQueryItem(name: "perPage", value: String(perPage)),
                 URLQueryItem(name: "page", value: "1"),
                 URLQueryItem(name: "skipTotal", value: "1")]
        if let filter { q.append(URLQueryItem(name: "filter", value: filter)) }
        let r = try await json("GET", "api/collections/\(collection)/records", query: q)
        return r["items"] as? [[String: Any]] ?? []
    }

    /// Update if the record exists, otherwise create it with our client-generated id.
    func upsert(_ collection: String, id: String, fields: [String: Any]) async throws -> [String: Any] {
        do {
            return try await json("PATCH", "api/collections/\(collection)/records/\(id)", body: fields)
        } catch let e as PBError where e.isNotFound {
            var body = fields
            body["id"] = id
            return try await json("POST", "api/collections/\(collection)/records", body: body)
        }
    }

    /// Same as `upsert`, but sends the file as multipart form data streamed from disk.
    func upsertWithFile(_ collection: String, id: String, fields: [String: Any], fileField: String, fileURL: URL, fileName: String) async throws -> [String: Any] {
        do {
            return try await multipart("PATCH", "api/collections/\(collection)/records/\(id)", fields: fields, fileField: fileField, fileURL: fileURL, fileName: fileName)
        } catch let e as PBError where e.isNotFound {
            var body = fields
            body["id"] = id
            return try await multipart("POST", "api/collections/\(collection)/records", fields: body, fileField: fileField, fileURL: fileURL, fileName: fileName)
        }
    }

    private func multipart(_ method: String, _ path: String, fields: [String: Any], fileField: String, fileURL: URL, fileName: String) async throws -> [String: Any] {
        let boundary = "storm-\(UUID().uuidString)"
        let bodyURL = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bodyURL) }

        FileManager.default.createFile(atPath: bodyURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: bodyURL)
        func write(_ s: String) { out.write(Data(s.utf8)) }
        for (key, value) in fields {
            let text: String
            if let s = value as? String { text = s }
            else if value is NSNull { text = "" }
            else if let n = value as? NSNumber { text = CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue }
            else if let d = try? JSONSerialization.data(withJSONObject: value) { text = String(decoding: d, as: UTF8.self) }
            else { text = "\(value)" }
            write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(text)\r\n")
        }
        let safeName = fileName.replacingOccurrences(of: "\"", with: "'")
        write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(safeName)\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        let input = try FileHandle(forReadingFrom: fileURL)
        while let chunk = try input.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty { out.write(chunk) }
        try input.close()
        write("\r\n--\(boundary)--\r\n")
        try out.close()

        var req = makeRequest(method, url(path))
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        do {
            let (data, response) = try await session.upload(for: req, fromFile: bodyURL)
            return try decode(data, response)
        } catch let e as PBError {
            throw e
        } catch {
            throw PBError(status: 0, message: "Upload failed (\(error.localizedDescription))")
        }
    }

    // MARK: Files

    /// PocketBase's 320x320 thumbnail of an image (a server without the drive-extras migration sends the full image).
    func thumbURL(collection: String, recordID: String, fileName: String) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent("api/files/\(collection)/\(recordID)").appendingPathComponent(fileName),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "thumb", value: "320x320")]
        return comps.url!
    }

    func download(collection: String, recordID: String, fileName: String, to dest: URL) async throws {
        let src = baseURL.appendingPathComponent("api/files/\(collection)/\(recordID)").appendingPathComponent(fileName)
        let req = makeRequest("GET", src)
        let (tmp, response) = try await session.download(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw PBError(status: status, message: "Download failed") }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    // MARK: Realtime (used only as a "something changed, pull now" signal)

    /// Connects to PocketBase's SSE endpoint, subscribes to the given collections and
    /// calls `onChange` for every event. Returns when the connection drops.
    func listenForChanges(collections: [String], onChange: @escaping () -> Void) async throws {
        var req = makeRequest("GET", url("api/realtime"))
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 10 * 60
        let (bytes, response) = try await realtimeSession.bytes(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PBError(status: 0, message: "Realtime refused") }

        var event = ""
        var dataLine = ""
        for try await line in bytes.lines {
            if line.hasPrefix("event:") { event = line.dropFirst(6).trimmingCharacters(in: .whitespaces) }
            else if line.hasPrefix("data:") { dataLine = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
            else if line.hasPrefix("id:") || line.hasPrefix(":") { continue }

            // `lines` skips blank lines, so act as soon as both parts of an event are in.
            guard !event.isEmpty, !dataLine.isEmpty else { continue }
            if event == "PB_CONNECT" {
                let obj = (try? JSONSerialization.jsonObject(with: Data(dataLine.utf8))) as? [String: Any]
                if let clientId = obj?["clientId"] as? String {
                    _ = try await json("POST", "api/realtime", body: [
                        "clientId": clientId,
                        "subscriptions": collections.map { "\($0)/*" },
                    ])
                }
            } else {
                onChange()
            }
            event = ""; dataLine = ""
        }
    }
}
