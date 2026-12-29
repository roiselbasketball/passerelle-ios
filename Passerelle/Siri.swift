import AppIntents

enum Rubrique: String, AppEnum {
    case scan = "outils:scanner", repas = "outils:repas", menus = "outils:menus", suivi = "outils:suivi", agenda = "agenda", rappels = "outils:rappels", courses = "outils:listes", programme = "programme", cbem = "cbem", revisions = "revisions"
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Rubrique"
    static let caseDisplayRepresentations: [Rubrique: DisplayRepresentation] = [.scan: "Scanner un produit", .repas: "Mes repas", .menus: "Mes menus", .suivi: "Mon suivi", .agenda: "Mon agenda", .rappels: "Mes rappels", .courses: "Mes courses", .programme: "Mon programme", .cbem: "CBEM", .revisions: "Révisions"]
}
struct Parler: AppIntent {
    static let title: LocalizedStringResource = "Parler à Passerelle"
    static let description = IntentDescription("Ouvre Passerelle et l’écoute tout de suite.")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { Navigateur.partage.aller("voix"); return .result() }
}
struct OuvrirRubrique: AppIntent {
    static let title: LocalizedStringResource = "Ouvrir une rubrique"
    static let description = IntentDescription("Ouvre Passerelle au bon endroit.")
    static let openAppWhenRun = true
    @Parameter(title: "Rubrique") var rubrique: Rubrique
    @MainActor func perform() async throws -> some IntentResult { Navigateur.partage.aller(rubrique.rawValue); return .result() }
}
struct Raccourcis: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: Parler(), phrases: ["Parler à \(.applicationName)", "Parle à \(.applicationName)", "Écoute \(.applicationName)", "Lance \(.applicationName)"], shortTitle: "Parler", systemImageName: "waveform")
        AppShortcut(intent: OuvrirRubrique(), phrases: ["Ouvre \(\.$rubrique) dans \(.applicationName)", "Affiche \(\.$rubrique) dans \(.applicationName)"], shortTitle: "Ouvrir une rubrique", systemImageName: "square.grid.2x2")
    }
}
