import UIKit
import WebKit
import UniformTypeIdentifiers

// The bridge receives only commands, not paths or arbitrary request URLs. WebKit never loads a remote page.
@MainActor
private final class Bridge: NSObject, WKScriptMessageHandler {
    weak var owner: AppViewController?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: String],
              let action = body["action"] else { return }
        owner?.handle(action, value: body["value"] ?? "")
    }
}

final class AppViewController: UIViewController, WKNavigationDelegate, UIDocumentPickerDelegate {
    private let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Interface")!
    private var web: WKWebView!
    private let addressKey = "lastComputer"
    private var foreground = true
    private var opening = false
    private var online = false
    private var client: Client?
    private var inbox: [Share] = []
    private var heartbeat: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var operationID: UUID?
    private var export: VerifiedFile?

    override func viewDidLoad() {
        super.viewDidLoad()
        let bridge = Bridge()
        bridge.owner = self
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(bridge, name: "drop")
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.isOpaque = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.keyboardDismissMode = .onDrag
        web.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(red: 38/255, green: 39/255, blue: 38/255, alpha: 1)
                : UIColor(red: 244/255, green: 245/255, blue: 244/255, alpha: 1)
        }
        view.addSubview(web)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: safe.leadingAnchor), web.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            web.topAnchor.constraint(equalTo: safe.topAnchor), web.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.targetFrame?.isMainFrame == true &&
                        navigationAction.request.url?.standardizedFileURL == page.standardizedFileURL ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { home() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        disconnect()
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func send(_ event: String, _ data: [String: Any] = [:]) {
        web.callAsyncJavaScript("window.dropEvent(eventName, payload)", arguments: ["eventName": event, "payload": data],
                                in: nil, in: .page, completionHandler: nil)
    }

    private func home() {
        send("home", ["address": UserDefaults.standard.string(forKey: addressKey) ?? ""])
    }

    fileprivate func handle(_ action: String, value: String) {
        guard !opening, presentedViewController == nil, web.url?.standardizedFileURL == page.standardizedFileURL else { return }
        if action == "cancel" { operation?.cancel(); return }
        guard operation == nil else { return }
        if let file = export {
            if action == "save" {
                let picker = UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
                picker.delegate = self
                present(picker, animated: true)
            } else if action == "discard" {
                export = nil
                send("done", ["message": "已取消保存。"])
            }
            return
        }
        switch action {
        case "scan" where client == nil:
            opening = true
            Task { await openScanner(); opening = false }
        case "connect" where client == nil:
            opening = true
            Task { await connect(value); opening = false }
        case "disconnect":
            disconnect()
            home()
        case "pick" where online:
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
            picker.delegate = self
            present(picker, animated: true)
        case "receive" where online:
            guard let item = inbox.first(where: { $0.shareId == value }) else {
                send("issue", ["message": "分享已失效，请让电脑重新发送。"])
                return
            }
            transfer(name: item.name) { client, report in
                let file = try await client.receive(item, report: report)
                try Task.checkCancellation()
                self.export = file
                self.send("verified", ["name": item.name, "size": item.size])
            }
        default: break
        }
    }

    private func connect(_ text: String) async {
        do {
            let computer = try Computer(text)
            send("connecting", ["address": computer.address])
            let defaults = UserDefaults.standard
            let device = defaults.string(forKey: "deviceID").flatMap(UUID.init(uuidString:)) ?? UUID()
            let link = Client(computer: computer, device: device)
            try await link.check()
            let shares = try await link.poll()
            defaults.set(device.uuidString, forKey: "deviceID")
            defaults.set(computer.address, forKey: addressKey)
            client = link
            send("connected", ["address": computer.address])
            updateInbox(shares)
            startPolling()
        } catch {
            send("failed", ["message": (error as? DropError)?.message ?? "连接失败。请确认电脑端已启动、两端在同一 Wi-Fi，且已允许本地网络访问。"])
        }
    }

    private func disconnect() {
        heartbeat?.cancel()
        heartbeat = nil
        operation?.cancel()
        operationID = nil
        operation = nil
        export = nil
        if let link = client { Task { await link.leave() } }
        client = nil
        inbox = []
        online = false
    }

    private func updateInbox(_ shares: [Share]) {
        guard !online || inbox != shares else { return }
        online = true
        inbox = shares
        let rows: [[String: Any]] = shares.map { ["id": $0.shareId, "name": $0.name, "size": $0.size] }
        send("inbox", ["items": rows])
    }

    func setForeground(_ isActive: Bool) {
        guard foreground != isActive else { return }
        foreground = isActive
        heartbeat?.cancel()
        heartbeat = nil
        if isActive { startPolling() }
    }

    private func startPolling() {
        guard let link = client, foreground, heartbeat == nil else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let rows = try await link.poll()
                    guard !Task.isCancelled else { return }
                    self?.updateInbox(rows)
                } catch {
                    guard !Task.isCancelled else { return }
                    if self?.online == true {
                        self?.online = false
                        self?.send("offline")
                    }
                }
                if self == nil { return }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let file = export {
            export = nil
            send("done", ["message": "已保存 \(file.url.lastPathComponent)，SHA-256 校验一致。"])
        } else if let file = urls.first, file.isFileURL {
            transfer(name: file.lastPathComponent) { client, report in
                let name = try await client.upload(file, report: report)
                self.send("done", ["message": "已发送 \(name)，电脑端 SHA-256 校验一致。"])
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        // The verified copy remains available for a second save attempt or explicit discard.
    }

    private func transfer(name: String, work: @escaping @MainActor (Client, @escaping Report) async throws -> Void) {
        guard let link = client, operation == nil else { return }
        let id = UUID()
        operationID = id
        send("start", ["name": name])
        let report: Report = { [weak self] phase, count, total in
            Task { @MainActor in
                guard self?.operationID == id else { return }
                self?.send("progress", ["phase": phase, "bytes": count, "total": total])
            }
        }
        operation = Task {
            defer {
                if operationID == id { operation = nil; operationID = nil }
            }
            do { try await work(link, report) }
            catch {
                guard operationID == id else { return }
                let message = Task.isCancelled ? "已停止传输，请在电脑端确认文件状态。" :
                    (error as? DropError)?.message ?? "传输未完成，请检查网络、文件访问权限和可用空间后重试。"
                send("issue", ["message": message])
            }
        }
    }
}
