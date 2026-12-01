import SwiftUI
import WebKit
import Network
import QuickLook
import LocalAuthentication

// CONSTAN iPhone 1.1 (build 3)
// - ecran propriu „Fără internet” cu reîncărcare automată când revine conexiunea
// - PDF-urile se deschid în previzualizarea iOS, cu buton de partajare (WhatsApp, Mail, Fișiere)
// - blocare opțională cu Face ID / cod la deschidere și după 5 minute în fundal

@main
struct ConstanApp: App {
    var body: some Scene {
        WindowGroup {
            ConstanScreen()
        }
    }
}

struct ConstanScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: ConstanViewController())
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}

final class ConstanViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate,
                                   QLPreviewControllerDataSource {
    private static let home = URL(string: "https://app.constan.ro/")!
    private static let lockKey = "constan.faceIdLock"
    private static let lockAskedKey = "constan.faceIdAsked"
    private let browser = WKWebView(frame: .zero)
    private let offlineView = UIStackView()
    private let monitor = NWPathMonitor()
    private var failed = false
    private var online = true
    private var previewFile: URL?
    private var downloadTargets: [ObjectIdentifier: URL] = [:]
    private var backgroundSince: Date?
    private var lockCover: UIView?
    private var unlocking = false
    private var didInitialLock = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "CONSTAN"
        view.backgroundColor = .systemBackground
        browser.navigationDelegate = self
        browser.uiDelegate = self
        browser.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(browser)
        NSLayoutConstraint.activate([
            browser.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            browser.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            browser.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        browser.allowsBackForwardNavigationGestures = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .refresh, target: self, action: #selector(reloadPage)
        )
        let lockButton = UIBarButtonItem(
            image: UIImage(systemName: "lock"), style: .plain, target: self, action: #selector(openAppLock)
        )
        lockButton.accessibilityLabel = "Blocarea aplicației"
        navigationItem.leftBarButtonItem = lockButton
        buildOfflineView()
        startNetworkMonitor()
        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
        browser.load(URLRequest(url: Self.home))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didInitialLock else { return }
        didInitialLock = true
        if UserDefaults.standard.bool(forKey: Self.lockKey) {
            lockIfNeeded(force: true)
        } else if !UserDefaults.standard.bool(forKey: Self.lockAskedKey) {
            offerFaceId()
        }
    }

    // MARK: Fără internet

    private func buildOfflineView() {
        let icon = UIImageView(image: UIImage(systemName: "wifi.slash"))
        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44)
        let titleLabel = UILabel()
        titleLabel.text = "Fără conexiune la internet"
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        let message = UILabel()
        message.text = "CONSTAN se reîncarcă automat când revine conexiunea."
        message.font = .preferredFont(forTextStyle: .body)
        message.textColor = .secondaryLabel
        message.numberOfLines = 0
        message.textAlignment = .center
        let retry = UIButton(type: .system)
        retry.setTitle("Reîncearcă", for: .normal)
        retry.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        retry.addTarget(self, action: #selector(reloadPage), for: .touchUpInside)
        [icon, titleLabel, message, retry].forEach(offlineView.addArrangedSubview)
        offlineView.axis = .vertical
        offlineView.alignment = .center
        offlineView.spacing = 12
        offlineView.isHidden = true
        offlineView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(offlineView)
        NSLayoutConstraint.activate([
            offlineView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            offlineView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            offlineView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32)
        ])
    }

    private func showOffline(_ visible: Bool) {
        offlineView.isHidden = !visible
        browser.isHidden = visible
    }

    private func startNetworkMonitor() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                let nowOnline = path.status == .satisfied
                defer { self.online = nowOnline }
                if nowOnline && !self.online && self.failed { self.reloadPage() }
                if !nowOnline && self.browser.url == nil { self.showOffline(true) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "constan.network"))
    }

    @objc private func reloadPage() {
        showOffline(false)
        if failed || browser.url == nil {
            browser.load(URLRequest(url: Self.home))
        } else {
            browser.reload()
        }
    }

    @objc private func back() {
        browser.goBack()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        failed = false
        showOffline(false)
        navigationItem.leftBarButtonItem = webView.canGoBack ?
            UIBarButtonItem(title: "Înapoi", style: .plain, target: self, action: #selector(back)) : nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let problem = error as NSError
        guard problem.domain != NSURLErrorDomain || problem.code != NSURLErrorCancelled else { return }
        failed = true
        showOffline(true)
    }

    // MARK: Navigare și PDF

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.scheme == "blob" || url.scheme == "data" {
            decisionHandler(action.shouldPerformDownload ? .download : .allow)
            return
        }
        let isConstan = url.scheme == "https" && url.host == Self.home.host && (url.port == nil || url.port == 443)
        if isConstan {
            if url.path.hasPrefix("/api/doc/") {
                decisionHandler(.download)
            } else if action.targetFrame == nil {
                decisionHandler(.cancel)
                webView.load(action.request)
            } else {
                decisionHandler(action.shouldPerformDownload ? .download : .allow)
            }
        } else {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated && ["https", "mailto", "tel", "otpauth"].contains(url.scheme ?? "") {
                UIApplication.shared.open(url)
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let http = response.response as? HTTPURLResponse
        let disposition = http?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let isPdf = response.response.mimeType == "application/pdf"
        decisionHandler(isPdf || disposition.lowercased().hasPrefix("attachment") || !response.canShowMIMEType ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = suggestedFilename.isEmpty ? "document.pdf" : suggestedFilename
        if (name as NSString).pathExtension.isEmpty { name += ".pdf" }
        let target = folder.appendingPathComponent(name)
        downloadTargets[ObjectIdentifier(download)] = target
        completionHandler(target)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) else { return }
        previewFile = file
        let preview = QLPreviewController()
        preview.dataSource = self
        present(preview, animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadTargets.removeValue(forKey: ObjectIdentifier(download))
        showMessage("Documentul nu a putut fi deschis. Încearcă din nou.")
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { previewFile == nil ? 0 : 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        previewFile! as NSURL
    }

    // MARK: Face ID

    @objc private func openAppLock() {
        if UserDefaults.standard.bool(forKey: Self.lockKey) {
            showMessage("Blocarea aplicației este activă.")
        } else {
            offerFaceId(showUnavailable: true)
        }
    }

    private func offerFaceId(showUnavailable: Bool = false) {
        guard presentedViewController == nil else { return }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            if showUnavailable { showMessage("Configurează un cod de acces în Configurările iPhone, apoi încearcă din nou.") }
            return
        }
        UserDefaults.standard.set(true, forKey: Self.lockAskedKey)
        let method = context.biometryType == .faceID ? "Face ID" : context.biometryType == .touchID ? "Touch ID" : "codul telefonului"
        let alert = UIAlertController(title: "Protejezi CONSTAN cu \(method)?",
                                      message: "Aplicația va cere \(method) la deschidere și după 5 minute în fundal.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Nu acum", style: .cancel))
        alert.addAction(UIAlertAction(title: "Activează", style: .default) { _ in
            UserDefaults.standard.set(true, forKey: Self.lockKey)
        })
        present(alert, animated: true)
    }

    @objc private func didEnterBackground() {
        backgroundSince = Date()
        if UserDefaults.standard.bool(forKey: Self.lockKey) { showLockCover() }
    }

    @objc private func willEnterForeground() {
        lockIfNeeded(force: false)
    }

    private func showLockCover() {
        guard lockCover == nil, let window = view.window else { return }
        let cover = UIView(frame: window.bounds)
        cover.backgroundColor = .systemBackground
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let label = UILabel()
        label.text = "CONSTAN"
        label.font = .systemFont(ofSize: 28, weight: .bold)
        label.translatesAutoresizingMaskIntoConstraints = false
        let unlock = UIButton(type: .system)
        unlock.setTitle("Deblochează", for: .normal)
        unlock.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        unlock.addTarget(self, action: #selector(authenticate), for: .touchUpInside)
        unlock.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(label)
        cover.addSubview(unlock)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: cover.centerYAnchor, constant: -20),
            unlock.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            unlock.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 16)
        ])
        window.addSubview(cover)
        lockCover = cover
    }

    private func lockIfNeeded(force: Bool) {
        guard UserDefaults.standard.bool(forKey: Self.lockKey) else { hideLockCover(); return }
        let away = backgroundSince.map { Date().timeIntervalSince($0) } ?? .infinity
        if force || away > 300 {
            showLockCover()
            authenticate()
        } else {
            hideLockCover()
        }
    }

    @objc private func authenticate() {
        guard !unlocking else { return }
        unlocking = true
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Deblochează CONSTAN") { [weak self] success, _ in
            DispatchQueue.main.async {
                self?.unlocking = false
                if success { self?.hideLockCover() }
            }
        }
    }

    private func hideLockCover() {
        lockCover?.removeFromSuperview()
        lockCover = nil
    }

    // MARK: Dialoguri JavaScript

    private func showMessage(_ message: String) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "CONSTAN", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard presentedViewController == nil else { completionHandler(); return }
        let alert = UIAlertController(title: "CONSTAN", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard presentedViewController == nil else { completionHandler(false); return }
        let alert = UIAlertController(title: "CONSTAN", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Renunță", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "Confirmă", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        guard presentedViewController == nil else { completionHandler(nil); return }
        let alert = UIAlertController(title: "CONSTAN", message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Renunță", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "Confirmă", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        present(alert, animated: true)
    }
}
