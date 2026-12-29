import UIKit
import WebKit

/// La page Passerelle, avec un pont limité vers l'iPhone : réveils et pas. Le pont ne répond qu'à notre adresse.
final class Navigateur: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    static let hote = "passerelle.mael-ia-80.workers.dev"
    let vue: WKWebView
    private var enAttente: String?
    private var pret = false

    override init() {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.applicationNameForUserAgent = "PasserelleNative/1"
        vue = WKWebView(frame: .zero, configuration: c)
        super.init()
        c.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "natif")
        vue.navigationDelegate = self
        vue.uiDelegate = self
        vue.isOpaque = false
        vue.backgroundColor = UIColor(named: "Fond")
        vue.scrollView.contentInsetAdjustmentBehavior = .never
        vue.scrollView.bounces = false
        charger("")
    }

    private func charger(_ v: String) {
        vue.load(URLRequest(url: URL(string: "https://\(Self.hote)/\(v.isEmpty ? "" : "#v=" + v)")!))
    }

    /// passerelle://v/cbem ou https://…/#v=cbem
    func ouvrir(_ u: URL) {
        let brut = u.scheme == "passerelle" ? u.lastPathComponent : (u.fragment ?? "").replacingOccurrences(of: "v=", with: "")
        guard brut.range(of: "^[a-z]{2,12}(:[a-z]{2,12})?$", options: .regularExpression) != nil else { return }
        if pret { vue.evaluateJavaScript("location.hash='v=\(brut)'") } else { enAttente = brut }
    }

    func revenir() { if pret { vue.evaluateJavaScript("window.dispatchEvent(new Event('retour-natif'))") } }

    // MARK: pont
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == Self.hote, let d = m.body as? [String: Any], let acte = d["acte"] as? String else { replyHandler(nil, "refusé"); return }
        Task { @MainActor in
            do {
                switch acte {
                case "reveil":
                    guard let h = d["heure"] as? Int, let mn = d["minute"] as? Int, (0..<24).contains(h), (0..<60).contains(mn) else { throw Erreur.texte("Heure non valable.") }
                    try await Reveils.poser(heure: h, minute: mn, nom: String((d["nom"] as? String ?? "Réveil").prefix(60)))
                    replyHandler(true, nil)
                case "sante": replyHandler(try await Sante.lire(), nil)
                default: throw Erreur.texte("Action inconnue.")
                }
            } catch { replyHandler(nil, error.localizedDescription) }
        }
    }

    // MARK: page
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        pret = true
        if let v = enAttente { enAttente = nil; vue.evaluateJavaScript("location.hash='v=\(v)'") }
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { pret = false; charger("") }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in if self?.vue.url == nil { self?.charger("") } }
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = a.request.url else { decisionHandler(.cancel); return }
        let cadre = a.targetFrame?.isMainFrame ?? true
        if !cadre || u.host == Self.hote || ["about", "blob", "data"].contains(u.scheme ?? "") { decisionHandler(.allow); return }
        if ["https", "tel", "sms", "mailto", "shortcuts"].contains(u.scheme ?? "") { UIApplication.shared.open(u) }
        decisionHandler(.cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url, u.scheme == "https" { UIApplication.shared.open(u) }
        return nil
    }
    // micro et caméra : l'iPhone demande une fois, la page ne redemande plus
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(o.host == Self.hote && f.isMainFrame ? .grant : .deny)
    }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage t: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: t, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Annuler", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "Oui", style: .default) { _ in completionHandler(true) })
        guard let r = vue.window?.rootViewController else { completionHandler(false); return }
        r.present(a, animated: true)
    }
}

enum Erreur: LocalizedError { case texte(String); var errorDescription: String? { if case .texte(let t) = self { return t }; return nil } }
