import FoundationModels

/// Le modèle d'Apple Intelligence, sur l'iPhone, gratuit et sans réseau : il prend le relais quand le PC est éteint.
@MainActor enum Penseur {
    private static var s: LanguageModelSession?, consigne = ""
    static var etat: String {
        switch SystemLanguageModel.default.availability {
        case .available: "ok"
        case .unavailable(.appleIntelligenceNotEnabled): "eteint"
        case .unavailable(.modelNotReady): "charge"
        default: "non"
        }
    }
    static func penser(_ t: String, _ c: String, neuf: Bool) async throws -> String {
        guard etat == "ok" else { throw Erreur.texte(etat == "eteint" ? "Ton PC est éteint. Active Apple Intelligence dans Réglages pour que je réponde quand même." : etat == "charge" ? "Ton PC est éteint, et l’iPhone prépare encore son propre modèle. Réessaie plus tard." : "Ton PC est éteint, et cet iPhone ne peut pas répondre seul.") }
        if s == nil || neuf || c != consigne { s = LanguageModelSession(instructions: c); consigne = c }
        do { return try await s!.respond(to: t).content } catch {
            // conversation trop longue pour le petit modèle : on repart à neuf une fois
            let n = LanguageModelSession(instructions: c); s = n; return try await n.respond(to: t).content
        }
    }
}
