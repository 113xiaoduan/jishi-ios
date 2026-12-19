import UIKit
import WebKit
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers
import ReplayKit

/// WKWebView 壳：加载远程页面，补齐 iOS 上缺的几件事——
/// 弹窗（alert/confirm/prompt）、文件选择（发图，支持多选且不强制转 JPEG）、摄像头/麦克风授权。
final class ViewController: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler,
                            UIImagePickerControllerDelegate, UINavigationControllerDelegate,
                            PHPickerViewControllerDelegate {

    private var webView: WKWebView!
    private var filePickerCallback: (([URL]?) -> Void)?
    private var pendingPick: UIImagePickerController?
    private var allowsMultiple = false
    private var lastRequest: URLRequest?
    private var kbObservers: [NSObjectProtocol] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white

        let conf = WKWebViewConfiguration()
        conf.allowsInlineMediaPlayback = true
        conf.mediaTypesRequiringUserActionForPlayback = []
        conf.preferences.javaScriptCanOpenWindowsAutomatically = true
        conf.defaultWebpagePreferences.allowsContentJavaScript = true

        webView = WKWebView(frame: view.bounds, configuration: conf)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        // automatic 才会避让刘海/状态栏；never 会把顶栏压到状态栏底下
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.isOpaque = true
        webView.backgroundColor = .white
        view.addSubview(webView)

        // 页面通过这个桥发消息（目前只用来触发系统权限请求）
        conf.userContentController.add(self, name: "app")
        // 屏幕共享桥：页面调用 window.IOSScreen.start(token, url) → 弹出系统屏幕广播面板
        conf.userContentController.add(self, name: "iosScreen")
        let shim = """
        window.IOSScreen = {
          available: true,
          start: function(token, url){ try { window.webkit.messageHandlers.iosScreen.postMessage({cmd:'start', token:token, url:url}); } catch(e){} },
          stop: function(){ try { window.webkit.messageHandlers.iosScreen.postMessage({cmd:'stop'}); } catch(e){} }
        };
        """
        conf.userContentController.addUserScript(WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: true))

        cleanTempPicks()
        observeKeyboard()

        // 没配 AppUrl 就别去连一个占位域名：直接告诉用户，而不是白屏等超时
        guard let s = Bundle.main.object(forInfoDictionaryKey: "AppUrl") as? String,
              let url = URL(string: s), url.host != nil else {
            showFatal("未配置服务器地址", "构建时没填 AppUrl，请联系打包的人。")
            return
        }
        load(url)
    }

    deinit {
        for o in kbObservers { NotificationCenter.default.removeObserver(o) }
        NotificationCenter.default.removeObserver(self)
        // 不摘掉的话 WKUserContentController 会强引用 self，ViewController 永远不释放
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "app")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "iosScreen")
    }

    private func load(_ url: URL) {
        let req = URLRequest(url: url)
        lastRequest = req
        webView.load(req)
    }

    // MARK: - 导航

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        // 页面自己的跳转/用户返回也会走这里，报 -999 时不要弹“连不上服务器”
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        showOffline(e.localizedDescription)
    }

    private func showOffline(_ msg: String) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "连不上服务器", message: msg + "\n请检查网络后重试", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
            guard let self = self else { return }
            // 初次加载失败时 webView.url 是 nil，必须用记住的那个请求
            if let req = self.lastRequest { self.webView.load(req) } else if let u = self.webView.url { self.load(u) }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func showFatal(_ title: String, _ msg: String) {
        let alert = UIAlertController(title: title, message: msg, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    // MARK: - 新窗口（页面里 target=_blank / window.open）

    /// 不实现这个的话，隐私政策/用户协议这类 target=_blank 链接在 iOS 壳里点了完全没反应
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { load(url) }
        return nil
    }

    // MARK: - JS 弹窗

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard presentedViewController == nil else { completionHandler(); return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard presentedViewController == nil else { completionHandler(false); return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        guard presentedViewController == nil else { completionHandler(nil); return }
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(a.textFields?.first?.text)
        })
        present(a, animated: true)
    }

    // MARK: - 文件选择（发图）

    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        filePickerCallback = completionHandler
        allowsMultiple = parameters.allowsMultipleSelection

        let sheet = UIAlertController(title: "发送图片", message: nil, preferredStyle: .actionSheet)
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            sheet.addAction(UIAlertAction(title: "拍照", style: .default) { [weak self] _ in self?.pick(.camera) })
        }
        sheet.addAction(UIAlertAction(title: "从相册选", style: .default) { [weak self] _ in self?.pickLibrary() })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.finishPick(nil)
        })
        if let pop = sheet.popoverPresentationController { pop.sourceView = view; pop.sourceRect = view.bounds }
        present(sheet, animated: true)
    }

    private func pick(_ type: UIImagePickerController.SourceType) {
        let p = UIImagePickerController()
        p.sourceType = type
        p.delegate = self
        pendingPick = p
        present(p, animated: true)
    }

    /// 相册走 PHPicker：能多选、能保留 GIF/PNG 原图，不像 UIImagePickerController 那样强制转 JPEG
    private func pickLibrary() {
        var cfg = PHPickerConfiguration()
        cfg.selectionLimit = allowsMultiple ? 0 : 1
        cfg.filter = .images
        let p = PHPickerViewController(configuration: cfg)
        p.delegate = self
        present(p, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            guard let cb = self.filePickerCallback else { return }
            if results.isEmpty { self.finishPick(nil); return }
            self.loadProviders(results.map { $0.itemProvider }, index: 0, acc: []) { urls in
                cb(urls.isEmpty ? nil : urls)
                self.filePickerCallback = nil
            }
        }
    }

    /// 顺序取，全部回到主线程累加，避免并发回调里 append 竞态
    private func loadProviders(_ providers: [NSItemProvider], index: Int, acc: [URL], done: @escaping ([URL]) -> Void) {
        if index >= providers.count { done(acc); return }
        let p = providers[index]
        guard p.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            loadProviders(providers, index: index + 1, acc: acc, done: done)
            return
        }
        p.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                var next = acc
                if let url = url {
                    // 这个 url 在回调返回后失效，必须立刻拷走
                    let dst = FileManager.default.temporaryDirectory
                        .appendingPathComponent("pick-\(UUID().uuidString)-\(url.lastPathComponent)")
                    if (try? FileManager.default.copyItem(at: url, to: dst)) != nil { next.append(dst) }
                }
                self.loadProviders(providers, index: index + 1, acc: next, done: done)
            }
        }
    }

    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let img = info[.originalImage] as? UIImage,
                  let data = img.jpegData(compressionQuality: 0.85) else { self?.finishPick(nil); return }
            // 相机只有 JPEG 一条路，文件名给它 .jpg
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(UUID().uuidString).jpg")
            try? data.write(to: tmp)
            self?.finishPick([tmp])
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { [weak self] in self?.finishPick(nil) }
    }

    private func finishPick(_ urls: [URL]?) {
        filePickerCallback?(urls)
        filePickerCallback = nil
        pendingPick = nil
    }

    /// 临时目录里的 pick-* 不会自己消失，启动时清一次
    private func cleanTempPicks() {
        let dir = FileManager.default.temporaryDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for u in items where u.lastPathComponent.hasPrefix("pick-") {
            try? FileManager.default.removeItem(at: u)
        }
    }

    // MARK: - 权限（摄像头 / 麦克风）

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // 只认主文档来源，任何 iframe 里的脚本都别想拉起权限弹窗/屏幕广播面板
        guard let host = Bundle.main.object(forInfoDictionaryKey: "AppUrl") as? String,
              let appURL = URL(string: host),
              message.frameInfo.securityOrigin.host == appURL.host else { return }
        if message.name == "iosScreen" {
            guard let b = message.body as? [String: Any], let cmd = b["cmd"] as? String else { return }
            if cmd == "start", let token = b["token"] as? String, let url = b["url"] as? String {
                showBroadcastPicker(token: token, url: url)
            } else if cmd == "stop" {
                closePicker()
            }
            return
        }
        if (message.body as? String) == "requestMedia" { requestMedia() }
    }

    // MARK: - 屏幕共享（ReplayKit 广播扩展）

    private var pickerPanel: UIView?

    /// 把令牌塞进系统剪贴板（扩展读它连服务器），并在页面上弹一个 RPSystemBroadcastPickerView 面板
    private func showBroadcastPicker(token: String, url: String) {
        UIPasteboard.general.string = "jishi-screen|" + token + "|" + url
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.pickerPanel?.removeFromSuperview()
            let panel = UIView(frame: CGRect(x: 0, y: 0, width: 250, height: 150))
            panel.backgroundColor = .white
            panel.layer.cornerRadius = 18
            panel.layer.shadowColor = UIColor.black.cgColor
            panel.layer.shadowOpacity = 0.2
            panel.layer.shadowRadius = 12
            panel.layer.shadowOffset = CGSize(width: 0, height: 4)
            panel.center = CGPoint(x: self.view.bounds.midX, y: self.view.bounds.midY)
            panel.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]

            let label = UILabel(frame: CGRect(x: 12, y: 100, width: 226, height: 40))
            label.text = "点下面按钮 → 开始直播\n结束后点顶部红色胶囊停止"
            label.textAlignment = .center
            label.numberOfLines = 2
            label.font = .systemFont(ofSize: 12)
            label.textColor = .darkGray
            panel.addSubview(label)

            let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 85, y: 14, width: 80, height: 80))
            let extId = (Bundle.main.bundleIdentifier ?? "com.im.app") + ".broadcast"
            picker.preferredExtension = extId
            picker.showsMicrophoneButton = false
            panel.addSubview(picker)

            let close = UIButton(type: .system)
            close.frame = CGRect(x: 212, y: 4, width: 34, height: 34)
            close.setTitle("✕", for: .normal)
            close.addTarget(self, action: #selector(self.closePicker), for: .touchUpInside)
            panel.addSubview(close)

            self.view.addSubview(panel)
            self.pickerPanel = panel
            NotificationCenter.default.addObserver(self, selector: #selector(self.captureChanged),
                                                   name: UIScreen.capturedDidChangeNotification, object: nil)
        }
    }

    @objc private func closePicker() {
        pickerPanel?.removeFromSuperview()
        pickerPanel = nil
    }

    @objc private func captureChanged() {
        if UIScreen.main.isCaptured { closePicker() }
    }

    private func requestMedia() {
        AVCaptureDevice.requestAccess(for: .video) { _ in }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
    }

    // MARK: - 键盘

    private func observeKeyboard() {
        let c = NotificationCenter.default
        kbObservers.append(c.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] n in
            self?.applyKeyboard(n, show: true)
        })
        kbObservers.append(c.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] n in
            self?.applyKeyboard(n, show: false)
        })
    }

    private func applyKeyboard(_ n: Notification, show: Bool) {
        guard let webView = webView else { return }
        var inset: CGFloat = 0
        if show, let f = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            let inView = view.convert(f, from: nil)
            inset = max(0, view.bounds.maxY - inView.minY)
        }
        webView.scrollView.contentInset.bottom = inset
        webView.scrollView.verticalScrollIndicatorInsets.bottom = inset
    }

    // MARK: - 状态栏

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }
}
