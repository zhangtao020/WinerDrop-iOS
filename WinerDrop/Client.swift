import Foundation

struct DropError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Construct a new URL from canonical octets. Never navigate to or fetch the raw QR payload.
struct Computer: Equatable, Sendable {
    let url: URL
    let address: String

    init(_ input: String) throws {
        let invalid = DropError("请填写电脑上显示的局域网 IPv4 地址和端口，例如 192.168.1.8:8765。")
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 64 else { throw invalid }
        if text.hasPrefix("http://") { text.removeFirst(7) }
        if text.hasSuffix("/") { text.removeLast() }
        let pair = text.split(separator: ":", omittingEmptySubsequences: false)
        guard pair.count == 1 || pair.count == 2 else { throw invalid }
        let parts = pair[0].split(separator: ".", omittingEmptySubsequences: false)
        let ip = parts.compactMap { UInt8($0) }
        guard ip.count == 4, ip.map({ String($0) }).joined(separator: ".") == String(pair[0]),
              ip[0] == 10 || (ip[0] == 172 && (16...31).contains(ip[1])) || (ip[0] == 192 && ip[1] == 168)
        else { throw invalid }
        let port = pair.count == 2 ? String(pair[1]) : "8765"
        guard let number = UInt16(port), number > 0, String(number) == port else { throw invalid }
        let endpoint = "\(pair[0]):\(number)"
        guard let url = URL(string: "http://\(endpoint)") else { throw invalid }
        self.url = url
        self.address = endpoint
    }
}

struct Share: Decodable, Equatable, Sendable {
    let shareId: String
    let name: String
    let size: Int
    let sha256: String
    let targetClientId: String

    func isValid(for device: String) -> Bool {
        (targetClientId == "all" || targetClientId == device) && !shareId.isEmpty &&
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
        name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\").union(.controlCharacters)) == nil &&
        (0...Client.maxSize).contains(size) && sha256.utf8.count == 64 && sha256.allSatisfy(\.isHexDigit)
    }
}

// Also used for the per-download progress delegate. Do not follow a LAN endpoint to another host.
class LocalOnlyDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class Client: Sendable {
    static let maxSize = 16 * 1024 * 1024 * 1024
    static let chunkSize = 4 * 1024 * 1024
    let computer: Computer
    let device: String
    let session: URLSession

    init(computer: Computer, device: UUID) {
        self.computer = computer
        self.device = device.uuidString
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        session = URLSession(configuration: config, delegate: LocalOnlyDelegate(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func request(_ path: String, method: String = "GET", timeout: TimeInterval = 10) -> URLRequest {
        var request = URLRequest(url: computer.url.appending(path: "api/\(path)"))
        request.httpMethod = method
        request.timeoutInterval = timeout
        return request
    }

    // Only JSON metadata enters this buffer. Files use a disk-backed download or one PUT at a time.
    func response<T: Decodable>(_ request: URLRequest) async throws -> T {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw DropError("电脑返回了无效响应。") }
        let limit = 1024 * 1024
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else {
                bytes.task.cancel()
                throw DropError("电脑返回的文件列表过大，请先整理分享列表。")
            }
            data.append(byte)
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 422 { throw DropError("文件校验不一致，请重新发送。") }
            throw DropError("电脑未接受请求（HTTP \(http.statusCode)），请检查电脑端状态。")
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw DropError("无法识别电脑返回的数据，请确认地址来自 WinerDrop。") }
    }

    func post<T: Decodable>(_ path: String, _ body: [String: Any], timeout: TimeInterval = 10) async throws -> T {
        var req = request(path, method: "POST", timeout: timeout)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await response(req)
    }

    func check() async throws {
        struct Info: Decodable { let app: String; let chunkSize: Int }
        let info: Info = try await response(request("info"))
        guard info.app == "WinerDrop", info.chunkSize == Self.chunkSize else {
            throw DropError("请使用电脑上 WinerDrop 显示的地址。")
        }
    }

    private struct Acknowledgement: Decodable {}
    func poll() async throws -> [Share] {
        let _: Acknowledgement = try await post("presence", ["role": "phone", "name": "iPhone · App", "clientId": device], timeout: 5)
        struct Inbox: Decodable { let shares: [Share] }
        var req = request("shares", timeout: 5)
        req.url?.append(queryItems: [URLQueryItem(name: "clientId", value: device)])
        let inbox: Inbox = try await response(req)
        return inbox.shares.filter { $0.isValid(for: device) }
    }

    func leave() async {
        let _: Acknowledgement? = try? await response(request("presence/\(device)", method: "DELETE", timeout: 3))
    }
}
