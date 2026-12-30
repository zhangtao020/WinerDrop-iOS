import CryptoKit
import Foundation
import UniformTypeIdentifiers

typealias Report = @Sendable (_ phase: String, _ bytes: Int, _ total: Int) -> Void

// Hold the verified local copy until the user has finished with the iOS export picker.
final class VerifiedFile: Sendable {
    let url: URL
    private let directory: URL

    fileprivate init(temporary: URL, name: String) throws {
        let fm = FileManager.default
        directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent(name)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        do { try fm.moveItem(at: temporary, to: url) }
        catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private final class DownloadMonitor: LocalOnlyDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    let size: Int
    let report: Report
    // Updated only from the session's serial delegate queue.
    private var lastPercent = -1

    init(size: Int, report: @escaping Report) {
        self.size = size
        self.report = report
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= Int64(size), totalBytesExpectedToWrite <= Int64(size) else {
            downloadTask.cancel()
            return
        }
        let percent = Int(totalBytesWritten) * 100 / max(1, size)
        if percent != lastPercent {
            lastPercent = percent
            report("接收中", Int(totalBytesWritten), size)
        }
    }

    // URLSession.download(for:delegate:) returns the temporary URL to the awaiting task.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}

extension Client {
    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func hash(_ url: URL, size: Int, progress: Report) throws -> String {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        var hash = SHA256()
        var count = 0
        progress("校验中", 0, size)
        while count < size {
            try Task.checkCancellation()
            let data = try autoreleasepool { try source.read(upToCount: min(Self.chunkSize, size - count)) }
            guard let data, !data.isEmpty else { throw DropError("文件不完整，无法校验。") }
            hash.update(data: data)
            count += data.count
            progress("校验中", count, size)
        }
        guard (try source.read(upToCount: 1))?.isEmpty != false else { throw DropError("文件大小已变化。") }
        return hex(hash.finalize())
    }

    private struct Created: Decodable {
        let transferId: String, chunkSize: Int, totalChunks: Int, fileSize: Int
    }
    private struct Chunk: Decodable {
        let index: Int, receivedBytes: Int, sha256: String
    }
    private struct Completed: Decodable {
        let status: String, finalName: String, sha256: String, size: Int
    }

    private func put(_ data: Data, id: String, index: Int, confirmed: Int) async throws {
        let digest = Self.hex(SHA256.hash(data: data))
        var req = request("transfers/\(id)/chunks/\(index)", method: "PUT", timeout: 45)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(digest, forHTTPHeaderField: "X-Chunk-SHA256")
        req.httpBody = data
        // Retry only the same idempotent chunk. Never silently start a second task.
        for attempt in 0...2 {
            do {
                let ack: Chunk = try await response(req)
                guard ack.index == index, ack.receivedBytes == confirmed, ack.sha256 == digest else {
                    throw DropError("电脑确认的分片与发送内容不一致。")
                }
                return
            } catch let e as URLError where attempt < 2 && [.timedOut, .networkConnectionLost].contains(e.code) {
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000)
            }
        }
    }

    func upload(_ file: URL, report: @escaping Report) async throws -> String {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, let size = values.fileSize, (0...Self.maxSize).contains(size) else {
            throw DropError("请选择单个普通文件，大小不能超过电脑端上限。")
        }
        let digest = try Self.hash(file, size: size, progress: report)
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        let created: Created = try await post("transfers", [
            "fileName": file.lastPathComponent, "fileSize": size, "fileSha256": digest,
            "chunkSize": Self.chunkSize, "mimeType": UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
            "lastModified": Int((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
        ])
        let id = created.transferId
        guard id.range(of: "^[A-Za-z0-9_-]{8,64}$", options: .regularExpression) != nil,
              created.fileSize == size, created.chunkSize == Self.chunkSize,
              created.totalChunks == (size + Self.chunkSize - 1) / Self.chunkSize else {
            throw DropError("电脑返回的分片参数不匹配。")
        }
        report("发送中", 0, size)
        var sent = 0
        for index in 0..<created.totalChunks {
            try Task.checkCancellation()
            let length = min(Self.chunkSize, size - sent)
            let data = try autoreleasepool { try source.read(upToCount: length) }
            guard let data, data.count == length else { throw DropError("文件读取中断，请重新选择。") }
            try await put(data, id: id, index: index, confirmed: sent + length)
            sent += length
            report("发送中", sent, size)
        }
        try Task.checkCancellation()
        report("电脑正在校验", sent, size)
        let result: Completed = try await post("transfers/\(id)/complete", [:], timeout: 300)
        guard result.status == "completed", result.sha256 == digest, result.size == size else {
            throw DropError("未收到一致的 SHA-256 校验结果，请检查电脑端文件。")
        }
        return result.finalName
    }

    func receive(_ share: Share, report: @escaping Report) async throws -> VerifiedFile {
        guard share.isValid(for: device) else { throw DropError("无效的分享文件。") }
        var req = request("download", timeout: 45)
        req.url?.append(component: share.name)
        req.url?.append(queryItems: [URLQueryItem(name: "clientId", value: device)])
        report("接收中", 0, share.size)
        let monitor = DownloadMonitor(size: share.size, report: report)
        let (temporary, res) = try await session.download(for: req, delegate: monitor)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (res as? HTTPURLResponse)?.statusCode == 200, res.expectedContentLength == Int64(share.size) else {
            throw DropError("文件不存在或大小已变化，请在电脑上重新发送。")
        }
        try Task.checkCancellation()
        let digest = try Self.hash(temporary, size: share.size, progress: report)
        guard digest == share.sha256.lowercased() else { throw DropError("校验不一致，未保存。请从电脑重新发送。") }
        try Task.checkCancellation()
        return try VerifiedFile(temporary: temporary, name: share.name)
    }
}
