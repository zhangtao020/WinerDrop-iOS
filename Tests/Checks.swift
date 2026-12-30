import Foundation
import CryptoKit

// Runs on a Mac without a phone. Compile alongside the actual app networking / transfer sources.
@main
struct Checks {
    static func main() throws {
        let pc = try Computer("http://192.168.1.10:8766/")
        precondition(pc.address == "192.168.1.10:8766")
        let cases = ["10.0.0.1", "172.16.0.2", "172.31.255.1", "192.168.11.20"]
        for sample in cases {
            let parsed = try Computer(sample)
            precondition(parsed.address == sample + ":8765")
        }
        let rejected = ["", "127.0.0.1", "172.32.1.1", "192.168.1.300", "10.001.1.1", "10.0.0.8:0",
                        "10.0.0.8:65536", "http://10.0.0.1/abc", "https://10.0.0.1", "example.com",
                        "10.0.0.1?desktop=1", "10.0.0.1#fragment", "http://user@10.0.0.1/", "file:///tmp/"]
        for bad in rejected { precondition((try? Computer(bad)) == nil) }
        let client = Client(computer: pc, device: UUID())
        let request = client.request("transfers/abc/chunks/1", method: "PUT")
        precondition(request.url?.absoluteString == "http://192.168.1.10:8766/api/transfers/abc/chunks/1")
        let name = "收到的文件 #1 100%.pdf"
        let share = Share(shareId: "one", name: name, size: 123, sha256: String(repeating: "a", count: 64), targetClientId: client.device)
        precondition(share.isValid(for: client.device) && !share.isValid(for: "another-phone"))
        for badName in ["", ".", "..", "folder/name", "path\\name", "a\u{0}b"] {
            let bad = Share(shareId: "x", name: badName, size: 0, sha256: share.sha256, targetClientId: "all")
            precondition(!bad.isValid(for: client.device))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for sample in [Data(), Data("abc".utf8), Data(repeating: 0x7e, count: Client.chunkSize + 17)] {
            try sample.write(to: file)
            let actual = try Client.hash(file, size: sample.count) { _, _, _ in }
            let expected = SHA256.hash(data: sample).map { String(format: "%02x", $0) }.joined()
            precondition(actual == expected)
            precondition((try? Client.hash(file, size: sample.count + 1) { _, _, _ in }) == nil)
        }
        print("WinerDrop: endpoint, share metadata and streaming hash checks passed")
    }
}
