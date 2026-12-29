import UserNotifications

/// Notifications posées d'avance sur l'iPhone, avec des boutons sur l'écran verrouillé.
enum Notifs {
    private static let cle = "reports"
    static func categories() {
        let b = [("fait", "Fait"), ("p10", "Dans 10 minutes"), ("p60", "Dans 1 heure")].map { UNNotificationAction(identifier: $0.0, title: $0.1, options: []) }
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: "rappel", actions: b, intentIdentifiers: [])])
    }
    static func poser(_ l: [[String: Any]]) async throws -> [String] {
        let g = UNUserNotificationCenter.current(); g.removeAllPendingNotificationRequests(); var mis: [String] = []
        for x in l.prefix(60) {
            guard let k = x["cle"] as? String, let t = x["titre"] as? String, let q = (x["quand"] as? NSNumber)?.doubleValue else { continue }
            let s = q / 1000 - Date().timeIntervalSince1970; guard s > 2 else { continue }
            let c = UNMutableNotificationContent(); c.title = String(t.prefix(120)); c.body = String((x["texte"] as? String ?? "").prefix(400)); c.sound = .default
            c.userInfo = ["v": x["vers"] as? String ?? "outils:rappels", "id": (x["id"] as? NSNumber)?.intValue ?? 0]; if x["id"] is NSNumber { c.categoryIdentifier = "rappel" }
            try await g.add(UNNotificationRequest(identifier: k, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: s, repeats: false))); mis.append(k)
        }
        return mis
    }
    /// bouton touché sans ouvrir l'appli : reposée tout de suite ici, et racontée à Passerelle à la prochaine ouverture
    static func repondre(_ r: UNNotificationResponse) async -> Bool {
        let m = ["p10": 600.0, "p60": 3600.0][r.actionIdentifier]; guard m != nil || r.actionIdentifier == "fait" else { return false }
        if let m, let c = r.notification.request.content.mutableCopy() as? UNMutableNotificationContent {
            let id = c.userInfo["id"] as? Int ?? 0, q = Date().timeIntervalSince1970 + m
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "report\(id)", content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: m, repeats: false)))
            var l = UserDefaults.standard.array(forKey: cle) as? [[String: Double]] ?? []; l.append(["id": Double(id), "quand": q * 1000]); UserDefaults.standard.set(Array(l.suffix(30)), forKey: cle)
        }
        return true
    }
    static func faites() -> [[String: Double]] { let l = UserDefaults.standard.array(forKey: cle) as? [[String: Double]] ?? []; UserDefaults.standard.removeObject(forKey: cle); return l }
}
