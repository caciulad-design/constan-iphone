import SwiftUI
import WebKit
import Network
import QuickLook
import LocalAuthentication
import Security

// CONSTAN iPhone 1.2 (build 6)
// - conectare cu Face ID: utilizatorul și parola se păstrează în Keychain, protejate de Face ID;
//   dacă Face ID nu merge, se afișează formularul obișnuit cu utilizator și parolă
// - ecran propriu „Fără internet” cu reîncărcare automată când revine conexiunea
// - PDF-urile se deschid în previzualizarea iOS, cu buton de partajare (WhatsApp, Mail, Fișiere)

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

/// Datele de conectare salvate în Keychain, accesibile doar după Face ID pe acest telefon.
enum LoginVault {
    private static let service = "ro.constan.management.login"
    private static let account = "constan"
    private static let savedNameKey = "constan.faceIdLoginName"

    static var savedName: String? { UserDefaults.standard.string(forKey: savedNameKey) }

    static func save(name: String, password: String) -> Bool {
        remove()
        guard let data = try? JSONEncoder().encode([name, password]),
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .biometryCurrentSet, nil) else { return false }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessControl as String: access,
            kSecValueData as String: data
        ]
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { return false }
        UserDefaults.standard.set(name, forKey: savedNameKey)
        return true
    }

    static func read(using context: LAContext) -> (name: String, password: String)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecUseAuthenticationContext as String: context
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let values = try? JSONDecoder().decode([String].self, from: data), values.count == 2 else { return nil }
        return (values[0], values[1])
    }

    static func remove() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
        UserDefaults.standard.removeObject(forKey: savedNameKey)
    }
}

/// Evită ciclul de reținere dintre WKUserContentController și controller.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

final class ConstanViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate,
                                   QLPreviewControllerDataSource, WKScriptMessageHandler {
    private static let home = URL(string: "https://app.constan.ro/")!
    private static let offerDeclinedKey = "constan.faceIdLoginDeclined"
    // Raportează aplicației native rezultatul conectării din pagină (doar pe app.constan.ro).
    private static let loginWatcher = """
    (function () {
        if (location.hostname !== 'app.constan.ro') return;
        const original = window.fetch;
        window.fetch = async function (input, init) {
            const response = await original.apply(this, arguments);
            try {
                const url = typeof input === 'string' ? input : input.url;
                if (url.endsWith('/api/login') && init && init.body) {
                    const body = JSON.parse(init.body);
                    window.webkit.messageHandlers.constanLogin.postMessage({ok: response.ok, name: body.name, password: body.password});
                }
            } catch (error) {}
            return response;
        };
    })();
    """

    private var browser: WKWebView!
    private let offlineView = UIStackView()
    private let monitor = NWPathMonitor()
    private var failed = false
    private var online = true
    private var previewFile: URL?
    private var downloadTargets: [ObjectIdentifier: URL] = [:]
    private var backgroundSince: Date?
    private var cover: UIView?
    private var authenticating = false
    private var autoLoginName: String?
    private var didInitialCheck = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "CONSTAN"
        view.backgroundColor = .systemBackground
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.loginWatcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.add(WeakMessageHandler(self), name: "constanLogin")
        browser = WKWebView(frame: .zero, configuration: configuration)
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
        updateToolbar()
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
        guard !didInitialCheck else { return }
        didInitialCheck = true
        if LoginVault.savedName != nil { faceIdLogin() }
    }

    private func updateToolbar() {
        let refreshButton = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(reloadPage))
        var items = [refreshButton]
        if LoginVault.savedName != nil {
            let faceId = UIBarButtonItem(title: "Face ID", style: .plain, target: self, action: #selector(faceIdMenu))
            faceId.accessibilityLabel = "Conectare cu Face ID"
            items.append(faceId)
        }
        navigationItem.rightBarButtonItems = items
    }

    // MARK: Conectare cu Face ID

    @objc private func faceIdMenu() {
        guard presentedViewController == nil, let name = LoginVault.savedName else { return }
        let sheet = UIAlertController(title: "Face ID", message: "Conectare salvată pentru \(name).", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Conectează-te cu Face ID", style: .default) { [weak self] _ in self?.faceIdLogin() })
        sheet.addAction(UIAlertAction(title: "Nu mai folosi Face ID", style: .destructive) { [weak self] _ in
            LoginVault.remove()
            self?.updateToolbar()
        })
        sheet.addAction(UIAlertAction(title: "Renunță", style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.last
        present(sheet, animated: true)
    }

    /// Face ID reușit → conectare automată cu datele salvate; eșuat sau anulat → formularul cu utilizator și parolă.
    private func faceIdLogin() {
        guard !authenticating, LoginVault.savedName != nil else { return }
        authenticating = true
        showCover()
        let context = LAContext()
        context.localizedFallbackTitle = "Folosește parola"
        context.localizedCancelTitle = "Renunță"
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Conectare la CONSTAN") { [weak self] success, _ in
            let credentials = success ? LoginVault.read(using: context) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.authenticating = false
                self.hideCover()
                if let credentials {
                    self.submitLogin(name: credentials.name, password: credentials.password)
                } else {
                    self.showPasswordLogin()
                }
            }
        }
    }

    /// Completează formularul de autentificare din pagină și îl trimite. Dacă sesiunea e deja activă, nu face nimic.
    private func submitLogin(name: String, password: String) {
        autoLoginName = name
        let script = """
        for (let attempt = 0; attempt < 80; attempt++) {
            const form = document.querySelector('body.signedOut form');
            if (form && form.querySelector('[name=name]')) {
                form.querySelector('[name=name]').value = name;
                form.querySelector('[name=password]').value = password;
                form.requestSubmit();
                return 'submitted';
            }
            if (document.querySelector('.railAccount')) return 'active';
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        return 'timeout';
        """
        browser.callAsyncJavaScript(script, arguments: ["name": name, "password": password], in: nil, in: .page) { [weak self] result in
            if case .success(let value) = result, (value as? String) != "submitted" { self?.autoLoginName = nil }
        }
    }

    /// Fără Face ID: închide sesiunea activă și arată formularul cu utilizator și parolă.
    private func showPasswordLogin() {
        let script = """
        if (document.querySelector('.railAccount')) {
            await fetch('/api/logout', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: '{}'});
            location.reload();
            return 'logged-out';
        }
        return 'form';
        """
        browser.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page, completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "constanLogin", message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.host == Self.home.host,
              let body = message.body as? [String: Any],
              let ok = body["ok"] as? Bool, let name = body["name"] as? String,
              let password = body["password"] as? String else { return }
        let wasAutomatic = autoLoginName == name
        autoLoginName = nil
        if !ok {
            if wasAutomatic {
                LoginVault.remove()
                updateToolbar()
                showMessage("Parola salvată nu mai este valabilă. Conectează-te cu utilizatorul și parola; apoi poți activa din nou Face ID.")
            }
            return
        }
        if wasAutomatic {
            return
        }
        if LoginVault.savedName == name {
            _ = LoginVault.save(name: name, password: password)
            return
        }
        offerFaceIdLogin(name: name, password: password)
    }

    private func offerFaceIdLogin(name: String, password: String) {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
              presentedViewController == nil,
              UserDefaults.standard.string(forKey: Self.offerDeclinedKey) != name else { return }
        let method = context.biometryType == .touchID ? "Touch ID" : "Face ID"
        let alert = UIAlertController(title: "Te conectezi cu \(method) data viitoare?",
                                      message: "Utilizatorul și parola se păstrează doar pe acest iPhone, protejate de \(method). Dacă \(method) nu merge, te conectezi cu utilizatorul și parola.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Nu", style: .cancel) { _ in
            UserDefaults.standard.set(name, forKey: Self.offerDeclinedKey)
        })
        alert.addAction(UIAlertAction(title: "Activează", style: .default) { [weak self] _ in
            if LoginVault.save(name: name, password: password) {
                UserDefaults.standard.removeObject(forKey: Self.offerDeclinedKey)
                self?.updateToolbar()
            } else {
                self?.showMessage("\(method) nu a putut fi activat. Verifică dacă iPhone-ul are cod de acces și \(method) configurat.")
            }
        })
        present(alert, animated: true)
    }

    @objc private func didEnterBackground() {
        backgroundSince = Date()
    }

    @objc private func willEnterForeground() {
        guard LoginVault.savedName != nil, let since = backgroundSince, Date().timeIntervalSince(since) > 300 else { return }
        faceIdLogin()
    }

    private func showCover() {
        guard cover == nil else { return }
        let cover = UIView()
        cover.backgroundColor = .systemBackground
        cover.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = "CONSTAN"
        label.font = .systemFont(ofSize: 28, weight: .bold)
        label.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(label)
        view.addSubview(cover)
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: view.topAnchor),
            cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            cover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            label.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: cover.centerYAnchor)
        ])
        self.cover = cover
    }

    private func hideCover() {
        cover?.removeFromSuperview()
        cover = nil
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
            if action.navigationType == .linkActivated && ["https", "mailto", "tel"].contains(url.scheme ?? "") {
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
