import UIKit
import AVFoundation
import Vision
import VisionKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = AppViewController()
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        (window?.rootViewController as? AppViewController)?.setForeground(false)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        (window?.rootViewController as? AppViewController)?.setForeground(true)
    }
}

extension AppViewController: DataScannerViewControllerDelegate {
    func openScanner() async {
        guard DataScannerViewController.isSupported else {
            send("failed", ["message": "此设备不支持扫码，请手动输入电脑地址。"])
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable else {
            send("failed", ["message": "相机不可用。请手动输入地址，或在“设置”中允许使用相机。"])
            return
        }
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false, isHighlightingEnabled: true
        )
        scanner.delegate = self
        scanner.title = "扫描电脑上的二维码"
        scanner.navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self, action: #selector(cancelScan)
        )
        let navigation = UINavigationController(rootViewController: scanner)
        navigation.modalPresentationStyle = .fullScreen
        present(navigation, animated: true) { [weak self] in
            do { try scanner.startScanning() }
            catch { self?.finishScan(scanner, payload: nil) }
        }
    }

    @objc private func cancelScan() {
        if let scanner = (presentedViewController as? UINavigationController)?.topViewController as? DataScannerViewController {
            scanner.delegate = nil
            scanner.stopScanning()
        }
        dismiss(animated: true)
    }

    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                     allItems: [RecognizedItem]) {
        for case .barcode(let code) in addedItems {
            if let text = code.payloadStringValue {
                finishScan(dataScanner, payload: text)
                return
            }
        }
    }

    func dataScanner(_ dataScanner: DataScannerViewController,
                     becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
        finishScan(dataScanner, payload: nil)
    }

    private func finishScan(_ scanner: DataScannerViewController, payload: String?) {
        guard scanner.delegate != nil else { return }
        scanner.delegate = nil
        scanner.stopScanning()
        dismiss(animated: true) { [weak self] in
            guard let payload else {
                self?.send("failed", ["message": "扫码已中断，请重试或手动输入地址。"])
                return
            }
            do {
                let computer = try Computer(payload)
                // Only a validated scan triggers auto-connect. Never pass the raw QR payload to WebKit.
                self?.send("address", ["address": computer.address])
            } catch {
                self?.send("failed", ["message": "不是 WinerDrop 局域网地址，请扫描电脑端的二维码。"])
            }
        }
    }
}
