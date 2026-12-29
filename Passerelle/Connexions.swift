import AVFoundation
import Contacts
import CoreLocation
import EventKit
import UIKit
import UserNotifications

/// Agenda, rappels, contacts, notifications, position et petits réglages de l'iPhone. Rien n'est lu sans l'accord donné à l'iPhone.
enum Connexions {
    private static let ek = EKEventStore()
    private static func mot(_ oui: Bool, _ jamais: Bool) -> String { oui ? "ok" : jamais ? "non" : "refus" }

    static func etat() async -> [String: String] {
        let ag = EKEventStore.authorizationStatus(for: .event), ra = EKEventStore.authorizationStatus(for: .reminder), co = CNContactStore.authorizationStatus(for: .contacts)
        let no = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus, po = CLLocationManager().authorizationStatus
        let mi = AVCaptureDevice.authorizationStatus(for: .audio), ca = AVCaptureDevice.authorizationStatus(for: .video)
        return ["agenda": mot(ag == .fullAccess, ag == .notDetermined), "rappels": mot(ra == .fullAccess, ra == .notDetermined), "contacts": mot(co == .authorized || co == .limited, co == .notDetermined),
                "notifs": mot(no == .authorized || no == .provisional, no == .notDetermined), "position": mot(po == .authorizedWhenInUse || po == .authorizedAlways, po == .notDetermined),
                "micro": mot(mi == .authorized, mi == .notDetermined), "camera": mot(ca == .authorized, ca == .notDetermined),
                "sante": await Sante.demande() ? "ok" : "non", "reveil": Reveils.etat]
    }
    static func autoriser(_ q: String) async throws -> String {
        switch q {
        case "agenda": _ = try await ek.requestFullAccessToEvents()
        case "rappels": _ = try await ek.requestFullAccessToReminders()
        case "contacts": _ = try? await CNContactStore().requestAccess(for: .contacts)
        case "notifs": _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        case "position": _ = try? await position()
        case "micro": _ = await AVCaptureDevice.requestAccess(for: .audio)
        case "camera": _ = await AVCaptureDevice.requestAccess(for: .video)
        case "sante": try await Sante.autoriser()
        case "reveil": _ = try await Reveils.autoriser()
        default: throw Erreur.texte("Connexion inconnue.")
        }
        return await etat()[q] ?? "non"
    }

    // MARK: agenda
    /// Les agendas de travail (Exchange) sont signalés, et laissés de côté tant que Maël ne les coche pas.
    static func agendaLire(inclus: [String]?) throws -> [String: Any] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw Erreur.texte("Autorise l’agenda pour Passerelle dans Réglages.") }
        let tous = ek.calendars(for: .event), choix = tous.filter { c in inclus?.contains(c.calendarIdentifier) ?? (c.source?.sourceType != .exchange) }
        let l = choix.isEmpty ? [] : ek.events(matching: ek.predicateForEvents(withStart: Date().addingTimeInterval(-2 * 86400), end: Date().addingTimeInterval(60 * 86400), calendars: choix))
        let evts: [[String: Any]] = l.filter { $0.status != .canceled }.prefix(400).map { e in
            ["titre": String((e.title ?? "Sans titre").prefix(200)), "lieu": String((e.location ?? "").prefix(200)), "debut": e.startDate.timeIntervalSince1970 * 1000, "fin": e.endDate.timeIntervalSince1970 * 1000, "jour": e.isAllDay]
        }
        let noms: [[String: Any]] = tous.map { c in ["id": c.calendarIdentifier, "nom": c.title, "compte": c.source?.title ?? "", "travail": c.source?.sourceType == .exchange, "pris": choix.contains(c)] }
        return ["evts": evts, "agendas": noms]
    }
    static func agendaAjouter(titre: String, debut: Double, fin: Double, lieu: String) throws -> String {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw Erreur.texte("Autorise l’agenda pour Passerelle dans Réglages.") }
        guard let c = ek.defaultCalendarForNewEvents, fin > debut else { throw Erreur.texte("Je ne peux pas écrire dans ton agenda.") }
        let e = EKEvent(eventStore: ek); e.title = titre; e.startDate = Date(timeIntervalSince1970: debut / 1000); e.endDate = Date(timeIntervalSince1970: fin / 1000)
        if !lieu.isEmpty { e.location = lieu }
        e.calendar = c; e.addAlarm(EKAlarm(relativeOffset: -1800)); try ek.save(e, span: .thisEvent); return c.title
    }

    // MARK: app Rappels
    static func rappelsLire() async throws -> [[String: Any]] {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { throw Erreur.texte("Autorise les rappels pour Passerelle dans Réglages.") }
        let p = ek.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { c in
            ek.fetchReminders(matching: p) { l in
                c.resume(returning: (l ?? []).prefix(100).map { r in
                    var d: [String: Any] = ["texte": r.title ?? "", "liste": r.calendar?.title ?? ""]
                    if let q = r.dueDateComponents.flatMap({ Calendar.current.date(from: $0) }) { d["quand"] = q.timeIntervalSince1970 * 1000 }
                    return d
                })
            }
        }
    }
    static func rappelAjouter(texte: String, quand: Double?) throws {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess, let c = ek.defaultCalendarForNewReminders() else { throw Erreur.texte("Autorise les rappels pour Passerelle dans Réglages.") }
        let r = EKReminder(eventStore: ek); r.title = texte; r.calendar = c
        if let q = quand { let d = Date(timeIntervalSince1970: q / 1000); r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d); r.addAlarm(EKAlarm(absoluteDate: d)) }
        try ek.save(r, commit: true)
    }

    // MARK: contacts, cherchés sur l'iPhone ; seule la fiche demandée arrive à la page
    static func contacts(_ nom: String) throws -> [[String: Any]] {
        let a = CNContactStore.authorizationStatus(for: .contacts); guard a == .authorized || a == .limited else { throw Erreur.texte("Autorise les contacts pour Passerelle dans Réglages.") }
        func net(_ t: String) -> String { t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR")).lowercased() }
        let mots = net(nom).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init); guard !mots.isEmpty else { return [] }
        let cles = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        var l: [(Int, [String: Any])] = []
        try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: cles)) { c, _ in
            let dit = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " "), tout = net([dit, c.nickname, c.organizationName].joined(separator: " ")).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            guard !(c.phoneNumbers.isEmpty && c.emailAddresses.isEmpty), mots.allSatisfy({ m in tout.contains { $0.hasPrefix(m) } }) else { return }
            let exact = mots.filter { tout.contains($0) }.count * 10 - tout.count
            let tels: [[String: String]] = c.phoneNumbers.map { ["type": $0.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "", "n": $0.value.stringValue] }
            l.append((exact, ["nom": dit.isEmpty ? c.organizationName : dit, "tels": tels, "mails": c.emailAddresses.map { $0.value as String }]))
        }
        return l.sorted { $0.0 > $1.0 }.prefix(5).map(\.1)
    }

    // MARK: notifications posées d'avance sur l'iPhone
    static func notifs(_ l: [[String: Any]]) async throws -> Int {
        let g = UNUserNotificationCenter.current(); g.removeAllPendingNotificationRequests(); var n = 0
        for x in l.prefix(60) {
            guard let t = x["texte"] as? String, let q = x["quand"] as? Double, let id = x["id"] else { continue }
            let s = q / 1000 - Date().timeIntervalSince1970; guard s > 1 else { continue }
            let c = UNMutableNotificationContent(); c.title = String(t.prefix(120)); c.body = "Ton rappel."; c.sound = .default; c.interruptionLevel = .active; c.userInfo = ["v": "outils:rappels"]
            try await g.add(UNNotificationRequest(identifier: "r\(id)", content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: s, repeats: false))); n += 1
        }
        return n
    }

    // MARK: position
    static func position() async throws -> [String: Any] {
        let session = CLServiceSession(authorization: .whenInUse); defer { session.invalidate() }
        let l: CLLocation = try await withThrowingTaskGroup(of: CLLocation.self) { g in
            g.addTask {
                for try await u in CLLocationUpdate.liveUpdates() {
                    if u.authorizationDenied { throw Erreur.texte("Autorise la position pour Passerelle dans Réglages.") }
                    if let x = u.location, x.horizontalAccuracy < 3000 { return x }
                }
                throw Erreur.texte("Position introuvable.")
            }
            g.addTask { try await Task.sleep(for: .seconds(40)); throw Erreur.texte("Position introuvable pour le moment.") }
            defer { g.cancelAll() }
            return try await g.next()!
        }
        let p = try? await CLGeocoder().reverseGeocodeLocation(l, preferredLocale: Locale(identifier: "fr_FR")).first
        return ["lat": l.coordinate.latitude, "lon": l.coordinate.longitude, "commune": p?.locality ?? "", "rue": p?.thoroughfare ?? ""]
    }

    // MARK: l'appareil
    static func lampe(_ oui: Bool) throws {
        guard let d = AVCaptureDevice.default(for: .video), d.hasTorch else { throw Erreur.texte("Pas de lampe sur cet appareil.") }
        try d.lockForConfiguration(); d.torchMode = oui ? .on : .off; d.unlockForConfiguration()
    }
    @MainActor static func batterie() -> [String: Any] { let d = UIDevice.current; d.isBatteryMonitoringEnabled = true; return ["v": Int((d.batteryLevel * 100).rounded()), "charge": d.batteryState == .charging || d.batteryState == .full] }
}
