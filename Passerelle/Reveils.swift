import AlarmKit
import SwiftUI

struct Infos: AlarmMetadata {}

/// De vraies alarmes : elles sonnent même en silencieux ou avec un mode de concentration.
enum Reveils {
    private static let cle = "noms"
    private static var noms: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: cle) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: cle) }
    }
    static var etat: String { switch AlarmManager.shared.authorizationState { case .authorized: "ok"; case .notDetermined: "non"; default: "refus" } }
    static func autoriser() async throws -> Bool {
        let g = AlarmManager.shared
        if g.authorizationState == .notDetermined { _ = try await g.requestAuthorization() }
        return g.authorizationState == .authorized
    }
    private static func programmer(_ quand: Alarm.Schedule, _ nom: String) async throws {
        guard try await autoriser() else { throw Erreur.texte("Autorise les réveils pour Passerelle dans Réglages.") }
        let arret = AlarmButton(text: "Arrêter", textColor: .white, systemImageName: "stop.fill")
        let alerte = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: nom), stopButton: arret)
        let attributs = AlarmAttributes<Infos>(presentation: AlarmPresentation(alert: alerte), metadata: Infos(), tintColor: .cyan)
        let id = UUID()
        _ = try await AlarmManager.shared.schedule(id: id, configuration: .alarm(schedule: quand, attributes: attributs))
        noms[id.uuidString] = nom
    }
    static func poser(heure: Int, minute: Int, nom: String, jours: [Int]) async throws {
        let s: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        let l = jours.filter { (0..<7).contains($0) }.map { s[$0] }
        try await programmer(.relative(.init(time: .init(hour: heure, minute: minute), repeats: l.isEmpty ? .never : .weekly(l))), nom)
    }
    /// minuteur : une alarme à un instant précis, elle sonne appli fermée
    static func minuteur(secondes: Double, nom: String) async throws { try await programmer(.fixed(Date().addingTimeInterval(secondes)), nom) }
    static func liste() throws -> [[String: Any]] {
        let l = try AlarmManager.shared.alarms, n = noms, vivants = Set(l.map { $0.id.uuidString })
        noms = n.filter { vivants.contains($0.key) }
        return l.map { a in
            var d: [String: Any] = ["id": a.id.uuidString, "nom": n[a.id.uuidString] ?? "Réveil"]
            switch a.schedule {
            case .fixed(let q): d["quand"] = q.timeIntervalSince1970 * 1000
            case .relative(let r):
                d["heure"] = r.time.hour; d["minute"] = r.time.minute
                if case .weekly = r.repeats { d["repete"] = true }
            default: break
            }
            return d
        }
    }
    static func oter(_ id: String) throws { if let u = UUID(uuidString: id) { try AlarmManager.shared.cancel(id: u); noms[id] = nil } }
}
