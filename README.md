# WinerDrop for iPhone · Phase 0

WinerDrop 的 iPhone 客户端，面向 iOS 16 及以上版本。与运行 WinerDrop 的 Windows 电脑在同一局域网内收发文件，使用 App 内扫码或手动输入地址，无需打开 Safari。此仓库只含 iOS 工程，Windows 服务需另外运行。真机兼容性仍待验证。

## GitHub Actions 打包

1. 在 **Actions → Build iOS IPA** 选择 **Run workflow**，或向 `main` 推送客户端、测试、打包脚本或工作流的改动。
   如果一直排队，可在手动运行时切换 `host`（Intel 或 Apple Silicon）。这只改变编译机器，不改变真机包的 arm64 架构。
2. 工作流先运行 Swift 检查，编译模拟器版，再使用 `iphoneos` SDK 构建真机 Release 版，检查平台、架构及界面资源。
3. 打开成功的运行记录，下载 **Artifacts** 中的 `WinerDrop-iOS-unsigned-…` 并解压。包含 `WinerDrop-unsigned.ipa` 和 `SHA256SUMS`，保留 30 天。可用 `shasum -a 256 -c SHA256SUMS` 或 PowerShell `Get-FileHash .\WinerDrop-unsigned.ipa` 核对摘要。

**这是未签名的真机包，不能直接安装，也不是 TestFlight 包。** 工作流不读取 Apple 证书、私钥或账户信息。安装测试请按下方步骤用自己的 Apple 开发团队签名。不要把签名文件提交到仓库。

## 在 Mac 上构建和安装

1. 下载或克隆本仓库到 Mac（如果拿到的是源码 ZIP，先解压）。使用含 iOS SDK 的 Xcode 打开 `WinerDrop.xcodeproj`。不需要 CocoaPods、Node 或第三方运行库。
2. 建议先在该目录运行 `sh check.sh`：在 macOS 13+ 编译并执行地址、分享元数据及哈希检查，再构建未签名的 iOS 模拟器版本。如果 Xcode 尚未选中，先在 Xcode 的 Settings → Locations 中选择 Command Line Tools；如缺少 iOS 平台，请安装对应组件。
3. 在 Xcode 的 Settings → Accounts 登录 Apple 账户。点 WinerDrop target → Signing & Capabilities，选择自己的 Team，保留自动签名。若 `com.winerdrop.ios` 不可用，改为自己的唯一 Bundle Identifier。
4. 用数据线连接并信任 iPhone，按设备提示开启开发者模式，在 Xcode 选这台 iPhone，按 ⌘R。模拟器不替代真机扫码、局域网权限和文件选择测试。

## 使用

- Windows 打开原有 WinerDrop 桌面端。手机和电脑连接到同一可信局域网。
- 在 **App 内** 点“扫码连接电脑”，允许相机访问，只扫描自己电脑上 WinerDrop 显示的二维码。识别有效地址后自动连接，首次联网按系统提示允许“本地网络”。连接成功后直接进入收发文件页；失败时可点“连接”重试或重新扫码。系统相机扫描 HTTP 码仍会去浏览器。
- 相机不可用时，填电脑端显示的 `192.168.x.x:端口` 或完整 HTTP 根地址。未填端口时默认 8765；若端口已变，请以电脑显示为准。只识别 10/8、172.16/12、192.168/16 的规范 IPv4 地址，拒绝域名、附加路径、查询串和重定向。
- 连接成功才保存上次地址。下次打开可以点“重新连接”，不自动联网。地址改变后重新扫码或手动修改。
- **发到电脑：**点“选择文件发到电脑”，从系统“文件”选择一个文件后开始发送。先计算 SHA-256，再串行上传 4 MiB 分片，按电脑确认字节更新，最后比对电脑返回的整文件摘要。照片或视频请先把所需原文件放入“文件”；此验证版不直接读取相册。
- **从电脑接收：**在桌面端选择 `iPhone · App` 或所有手机并发送。App 前台每约 3 秒刷新。检测到新文件时自动弹出 AirDrop 风格提示，显示文件名、大小、来源以及同批还有几个待接收：点“接收”立即开始；点“稍后”、遮罩或按 Esc 只关闭提示，文件仍留在列表。同一文件不会重复弹，传输进行中不打扰、结束后补弹。随后下载到临时文件并校验 SHA-256，再点“存储到‘文件’”选择保存位置。取消系统保存后可再次保存或放弃。只需本地文件时请选择“我的 iPhone”，不要选择云盘。

## 使用边界

- 纯 HTTP，**无加密、无设备认证**。手机 UUID 用于在线显示和列表筛选，不是身份凭据。不要在公共或不可信网络中运行。校验可检查文件是否与对端声明一致，不能证明对端身份。
- 一次传一个文件。请保持前台；锁屏、断网或被系统终止可能中断。只对超时或连接丢失的同一上传分片最多重试 2 次，不做跨重启续传。失败后请先检查电脑上是否已保存再重试。
- 当前服务没有取消接口。停止上传只取消本机操作，未完成的服务端任务可能占用临时空间并阻止切换接收目录。确认其他传输均已结束后，按原 POC 行为重启电脑端可清除未完成状态；会丢失所有内存任务与分享列表。
- 电脑端“已下载”只表示完整 HTTP 响应已发出，并不证明 iPhone 已校验或用户已保存。App 仅在临时文件校验匹配后允许导出。系统保存后仍需独立比对最终副本。未承诺文件修改时间、后台持续传输或超大文件可用性。

## 实现与验收

- `WinerDrop/App.swift`：窗口、生命周期、VisionKit 扫码与相机权限。`AppViewController.swift`：仅加载包内 `Interface/`，处理受限消息、系统文件选择及保存。App 不跳转 Safari，也不把网络页面接入原生桥。
- `Client.swift`：局域网地址、`URLSession`、在场心跳和定向收件列表。`Transfer.swift`：CryptoKit 流式 SHA-256、上传与下载。文件字节不通过 JavaScript 桥。
- 在包含 `.xcodeproj` 的目录运行 `sh check.sh` 检查 Swift 与模拟器构建；运行 `sh package-unsigned.sh` 生成未签名真机包。
- 自动连接与到达提示在 `WinerDrop/Interface/app.js`：运行 `node --test tests/unit/ios-connection.test.js` 以模拟桥验证页面行为（扫码只连一次、自动进入收发页、新文件弹窗与去重）。弹层动画、遮罩模糊和 VoiceOver 朗读仍以 iPhone 真机为准。
- 真机最少验收：相机允许/拒绝、手输地址、首次联网允许/拒绝、无效二维码、上次地址重连；两台手机的定向列表；0 B、中文/特殊字符、同名、100 MB 与 1 GB 双向传输；取消、弱网、锁屏再恢复；校验失败不弹保存；取消保存再导出。双向对最终副本独立计算 SHA-256，记录设备、系统、网络、耗时、峰值内存、重试及结果。不要把桌面浏览器截图用作真机通过证据。
