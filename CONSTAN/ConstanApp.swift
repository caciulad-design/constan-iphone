import SwiftUI
import WebKit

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

final class ConstanViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private static let home = URL(string: "https://app.constan.ro/")!
    private let browser = WKWebView(frame: .zero)
    private var failed = false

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
        browser.load(URLRequest(url: Self.home))
    }

    @objc private func reloadPage() {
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
        navigationItem.leftBarButtonItem = webView.canGoBack ?
            UIBarButtonItem(title: "Înapoi", style: .plain, target: self, action: #selector(back)) : nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let problem = error as NSError
        guard problem.domain != NSURLErrorDomain || problem.code != NSURLErrorCancelled,
              presentedViewController == nil else { return }
        failed = true
        let alert = UIAlertController(title: "Conexiune indisponibilă",
                                      message: "Verifică internetul și încearcă din nou.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Reîncearcă", style: .default) { [weak self] _ in self?.reloadPage() })
        alert.addAction(UIAlertAction(title: "Închide", style: .cancel))
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        let isConstan = url.scheme == "https" && url.host == Self.home.host && (url.port == nil || url.port == 443)
        if isConstan {
            if action.targetFrame == nil {
                decisionHandler(.cancel)
                webView.load(action.request)
            } else {
                decisionHandler(.allow)
            }
        } else {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated && ["https", "mailto", "tel"].contains(url.scheme ?? "") {
                UIApplication.shared.open(url)
            }
        }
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