import UIKit
import UserNotifications
import WebKit

/// La page Passerelle, avec un pont limité vers l'iPhone (liste fermée d'actes). Le pont ne répond qu'à notre adresse.
final class Navigateur: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply, UNUserNotificationCenterDelegate {
    @MainActor static let partage = Navigateur()
    static let hote = "passerelle.mael-ia-80.workers.dev"
    let vue: WKWebView
    private var enAttente: String?
    private var pret = false

    override init() {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.applicationNameForUserAgent = "PasserelleNative/4"
        vue = WKWebView(frame: .zero, configuration: c)
        super.init()
        c.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "natif")
        UNUserNotificationCenter.current().delegate = self
        Notifs.categories()
        Ecoute.ici.evt = { [weak self] d in guard let self, let j = try? JSONSerialization.data(withJSONObject: d), let t = String(data: j, encoding: .utf8) else { return }; self.vue.evaluateJavaScript("window.natifEvt&&natifEvt(\(t))") }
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
        aller(brut)
    }
    func aller(_ brut: String) {
        guard brut.range(of: "^[a-z]{2,12}(:[a-z]{2,12})?$", options: .regularExpression) != nil else { return }
        if pret { vue.evaluateJavaScript("location.hash='v=\(brut)'") } else { enAttente = brut }
    }

    func revenir() { if pret { vue.evaluateJavaScript("window.dispatchEvent(new Event('retour-natif'))") } }

    // MARK: pont
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == Self.hote, let d = m.body as? [String: Any], let acte = d["acte"] as? String else { replyHandler(nil, "refusé"); return }
        func texte(_ k: String, _ n: Int = 200, _ sinon: String = "") -> String { let v = String((d[k] as? String ?? "").prefix(n)); return v.isEmpty ? sinon : v }
        func nombre(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        Task { @MainActor in
            do {
                switch acte {
                case "etat": replyHandler(await Connexions.etat(), nil)
                case "autoriser": replyHandler(try await Connexions.autoriser(texte("quoi")), nil)
                case "reveil":
                    guard let h = d["heure"] as? Int, let mn = d["minute"] as? Int, (0..<24).contains(h), (0..<60).contains(mn) else { throw Erreur.texte("Heure non valable.") }
                    try await Reveils.poser(heure: h, minute: mn, nom: texte("nom", 60, "Réveil"), jours: d["jours"] as? [Int] ?? []); replyHandler(true, nil)
                case "minuteur":
                    guard let s = nombre("secondes"), (5...86400).contains(s) else { throw Erreur.texte("Durée non valable.") }
                    try await Reveils.minuteur(secondes: s, nom: texte("nom", 60, "Minuteur")); replyHandler(true, nil)
                case "reveils": replyHandler(try Reveils.liste(), nil)
                case "reveilOter": try Reveils.oter(texte("id")); replyHandler(true, nil)
                case "sante": replyHandler(try await Sante.lire(), nil)
                case "poids": try await Sante.noterPoids(nombre("v") ?? 0, texte("j", 10)); replyHandler(true, nil)
                case "agendaLire": replyHandler(try Connexions.agendaLire(inclus: d["inclus"] as? [String]), nil)
                case "agendaAjouter": replyHandler(try Connexions.agendaAjouter(titre: texte("titre", 200, "Rendez-vous"), debut: nombre("debut") ?? 0, fin: nombre("fin") ?? 0, lieu: texte("lieu")), nil)
                case "rappelsLire": replyHandler(try await Connexions.rappelsLire(), nil)
                case "rappelAjouter": try Connexions.rappelAjouter(texte: texte("texte", 200, "Rappel"), quand: nombre("quand")); replyHandler(true, nil)
                case "contacts": replyHandler(try Connexions.contacts(texte("nom", 80)), nil)
                case "notifs": replyHandler(try await Notifs.poser(d["l"] as? [[String: Any]] ?? []), nil)
                case "notifsFaites": replyHandler(Notifs.faites(), nil)
                case "ecouter": try await Ecoute.ici.demarrer(d["mots"] as? [String] ?? []); replyHandler(true, nil)
                case "ecouterFin": Ecoute.ici.arreter(); replyHandler(true, nil)
                case "jouer": if let s = d["pcm"] as? String, let o = Data(base64Encoded: s) { await Ecoute.ici.jouer(o, min(48000, max(8000, nombre("hz") ?? 44100))) }; replyHandler(true, nil)
                case "dire": await Ecoute.ici.dire(texte("texte", 1500), nombre("debit") ?? 1); replyHandler(true, nil)
                case "taire": Ecoute.ici.taire(); replyHandler(true, nil)
                case "volume": Ecoute.ici.volume(nombre("v") ?? 1); replyHandler(true, nil)
                case "bip": Ecoute.ici.bip(min(4000, max(100, nombre("f") ?? 880))); replyHandler(true, nil)
                case "penseur": replyHandler(Penseur.etat, nil)
                case "penser": replyHandler(try await Penseur.penser(texte("texte", 1500), texte("consigne", 6000), neuf: d["neuf"] as? Bool ?? false), nil)
                case "position": replyHandler(try await Connexions.position(), nil)
                case "lampe": try Connexions.lampe(d["oui"] as? Bool ?? false); replyHandler(true, nil)
                case "luminosite": UIScreen.main.brightness = max(0.05, min(1, (nombre("v") ?? 50) / 100)); replyHandler(true, nil)
                case "batterie": replyHandler(Connexions.batterie(), nil)
                case "ouvrir":
                    guard let u = URL(string: texte("url", 4000)), ["https", "tel", "sms", "mailto", "shortcuts"].contains(u.scheme ?? "") else { throw Erreur.texte("Lien refusé.") }
                    replyHandler(await UIApplication.shared.open(u), nil)
                default: throw Erreur.texte("Action inconnue.")
                }
            } catch { replyHandler(nil, error.localizedDescription) }
        }
    }

    // MARK: notifications
    @MainActor func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound, .list] }
    @MainActor func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async { if await Notifs.repondre(r) { return }; let v = r.notification.request.content.userInfo["v"] as? String ?? ""; await MainActor.run { aller(v) } }

    // MARK: page
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        pret = true; if Ecoute.ici.actif { Ecoute.ici.arreter() }
        if let v = enAttente { enAttente = nil; vue.evaluateJavaScript("location.hash='v=\(v)'") }
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { Ecoute.ici.arreter(); pret = false; charger("") }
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
