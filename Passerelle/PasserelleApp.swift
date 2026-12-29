import SwiftUI

@main
struct PasserelleApp: App {
    @StateObject private var web = Navigateur.partage
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Vue(web: web)
                .ignoresSafeArea()
                .background(Color("Fond"))
                .preferredColorScheme(.dark)
                .onOpenURL { web.ouvrir($0) }
                .onChange(of: phase) { _, p in if p == .active { web.revenir() } else if p == .background { Ecoute.ici.arreter() } }
        }
    }
}

struct Vue: UIViewRepresentable {
    let web: Navigateur
    func makeUIView(context: Context) -> UIView { web.vue }
    func updateUIView(_ v: UIView, context: Context) {}
}
