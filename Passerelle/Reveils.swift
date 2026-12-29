import AlarmKit
import SwiftUI

struct Infos: AlarmMetadata {}

/// Une vraie alarme : elle sonne même en silencieux ou avec un mode de concentration.
enum Reveils {
    static func poser(heure: Int, minute: Int, nom: String) async throws {
        let g = AlarmManager.shared
        if g.authorizationState == .notDetermined { _ = try await g.requestAuthorization() }
        guard g.authorizationState == .authorized else { throw Erreur.texte("Autorise les réveils pour Passerelle dans Réglages.") }
        let arret = AlarmButton(text: "Arrêter", textColor: .white, systemImageName: "stop.fill")
        let alerte = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: nom), stopButton: arret)
        let attributs = AlarmAttributes<Infos>(presentation: AlarmPresentation(alert: alerte), metadata: Infos(), tintColor: .cyan)
        let quand = Alarm.Schedule.relative(.init(time: .init(hour: heure, minute: minute), repeats: .never))
        _ = try await g.schedule(id: UUID(), configuration: .alarm(schedule: quand, attributes: attributs))
    }
}
