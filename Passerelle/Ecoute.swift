import AVFoundation
import Speech

/// Reçoit le son du micro sur le fil audio : le convertit pour la reconnaissance et décide quand on parle.
final class Capteur: @unchecked Sendable {
    enum Fait { case niveau(Double, Bool), debut, silence }
    private let sortie: AVAudioFormat, versAnalyse: AsyncStream<AnalyzerInput>.Continuation, dire: @Sendable (Fait) -> Void
    private var conv: AVAudioConverter?, mono: AVAudioFormat?
    private let verrou = NSLock()
    private var _donne = 0.0, _attente = 0.55, _parle = false
    /// secondes de son déjà données à la reconnaissance
    var donne: Double { verrou.withLock { _donne } }
    /// silence qui termine une phrase
    var attente: Double { get { verrou.withLock { _attente } } set { verrou.withLock { _attente = newValue } } }
    /// l'appli est en train de parler : il faut une voix plus nette pour la couper
    var parle: Bool { get { verrou.withLock { _parle } } set { verrou.withLock { _parle = newValue } } }

    init(_ f: AVAudioFormat, _ c: AsyncStream<AnalyzerInput>.Continuation, _ d: @escaping @Sendable (Fait) -> Void) { sortie = f; versAnalyse = c; dire = d }

    // voix ou pas : bande de la parole, plancher de bruit qui suit la pièce
    private var y: Float = 0, x0: Float = 0, z: Float = 0, hist: [Float] = [], voix = false, recents = 0, calme = 0.0, dernierNiveau = 0.0, horloge = 0.0, fond: Float = 0.002
    private func ecouter(_ p: UnsafePointer<Float>, _ n: Int, _ hz: Double) {
        let bloc = max(1, Int(hz * 0.03)), a = Float(exp(-2 * Double.pi * 220 / hz)), b = Float(1 - exp(-2 * Double.pi * 3800 / hz)), dur = parle, att = attente; var i = 0
        while i < n {
            let m = min(bloc, n - i); var s: Float = 0
            for k in i..<(i + m) { let v = p[k]; y = a * (y + v - x0); x0 = v; z += b * (y - z); s += z * z }
            let v = (s / Float(m)).squareRoot(), d = Double(m) / hz; i += m; horloge += d
            hist.append(v); if hist.count > 110 { hist.removeFirst(hist.count - 110) }
            let l = hist.sorted(); fond = max(0.0003, l[Int(Double(l.count) * (l.count < 30 ? 0.3 : 0.2))])
            let fort = v > (dur ? max(0.010, fond * 3) : max(0.0012, fond * (voix ? 1.9 : 2.6)))
            recents = ((recents << 1) | (fort ? 1 : 0)) & 31; calme = fort ? 0 : calme + d
            if !voix, recents.nonzeroBitCount >= (dur ? 4 : 3) { voix = true; dire(.debut) } else if voix, calme >= att { voix = false; recents = 0; dire(.silence) }
            if horloge - dernierNiveau > 0.08 { dernierNiveau = horloge; dire(.niveau(Double(min(1, v * 9)), fort)) }
        }
    }
    func recevoir(_ b: AVAudioPCMBuffer) {
        guard let d = b.floatChannelData, b.frameLength > 0 else { return }; let hz = b.format.sampleRate, n = b.frameLength
        ecouter(d[0], Int(n), hz)
        if mono?.sampleRate != hz { mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hz, channels: 1, interleaved: false); conv = mono.flatMap { AVAudioConverter(from: $0, to: sortie) }; conv?.primeMethod = .none }
        guard let mono, let conv, let e = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: n) else { return }
        e.frameLength = n; e.floatChannelData![0].update(from: d[0], count: Int(n))
        guard let o = AVAudioPCMBuffer(pcmFormat: sortie, frameCapacity: AVAudioFrameCount(Double(n) * sortie.sampleRate / hz) + 64) else { return }
        var servi = false; var err: NSError?
        conv.convert(to: o, error: &err) { _, etat in if servi { etat.pointee = .noDataNow; return nil }; servi = true; etat.pointee = .haveData; return e }
        guard err == nil, o.frameLength > 0 else { return }
        verrou.withLock { _donne += Double(o.frameLength) / sortie.sampleRate }
        versAnalyse.yield(AnalyzerInput(buffer: o))
    }
}

/// Écouter et parler avec le même moteur audio : l'iPhone retire sa propre voix de ce qu'il entend, on peut donc le couper.
@MainActor final class Ecoute {
    static let ici = Ecoute()
    var evt: ([String: Any]) -> Void = { _ in }
    private var moteur = AVAudioEngine(), lecteur = AVAudioPlayerNode(), cloche = AVAudioPlayerNode(), hz = 0.0
    private var capteur: Capteur?, analyse: SpeechAnalyzer?, flux: AsyncStream<AnalyzerInput>.Continuation?, lecture: Task<Void, Never>?, fermeture: Task<Void, Never>?
    private var fini = "", provisoire = "", autres: [String] = [], coupe = 0.0, mots: [String] = [], tour = 0, reprises = 0, repris = Date.distantPast, veilleurs: [NSObjectProtocol] = []
    private(set) var actif = false
    private let langue = Locale(identifier: "fr_FR")

    func demarrer(_ m: [String]) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Erreur.texte("Micro refusé. Autorise-le dans Réglages, Apps, Passerelle.") }
        arreter(); mots = Array(m.prefix(100)); try await ouvrir(); actif = true; reprises = 0; surveiller()
    }
    private func ouvrir() async throws {
        tour += 1; let moi = tour
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]); try? s.setPreferredIOBufferDuration(0.02); try s.setActive(true)
        guard let loc = await DictationTranscriber.supportedLocale(equivalentTo: langue) else { throw Erreur.texte("La dictée française n’est pas disponible sur cet iPhone.") }
        let t = DictationTranscriber(locale: loc, contentHints: [.farField], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults, .alternativeTranscriptions, .frequentFinalization], attributeOptions: [])
        if let r = try await AssetInventory.assetInstallationRequest(supporting: [t]) { evt(["k": "charge"]); try await r.downloadAndInstall() }
        guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw Erreur.texte("La reconnaissance vocale n’est pas prête.") }
        let c = AnalysisContext(); c.contextualStrings = [.general: mots]
        let a = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .processLifetime)); try await a.setContext(c); try await a.prepareToAnalyze(in: f)
        let (suite, b) = AsyncStream.makeStream(of: AnalyzerInput.self); try await a.start(inputSequence: suite)
        guard moi == tour else { await a.cancelAndFinishNow(); throw Erreur.texte("Écoute arrêtée.") }
        analyse = a; flux = b; fini = ""; provisoire = ""; autres = []; coupe = 0
        lecture = Task { [weak self] in
            do { for try await r in t.results { self?.resultat(r) } } catch { if let self, self.tour == moi { self.relancer("\(error.localizedDescription)") } }
        }
        let k = Capteur(f, b) { x in Task { @MainActor in Ecoute.ici.fait(x) } }; capteur = k
        try monter()
    }
    /// le moteur audio seul, sans toucher à la reconnaissance
    private func monter() throws {
        guard let k = capteur else { return }
        if hz > 0 { moteur.inputNode.removeTap(onBus: 0); lecteur.stop(); cloche.stop(); moteur.stop() }
        moteur = AVAudioEngine(); lecteur = AVAudioPlayerNode(); cloche = AVAudioPlayerNode(); hz = 0
        // annulation d'écho ; si l'appareil la refuse ou ne la supporte pas, on écoute quand même
        if !sansEcho { try? moteur.inputNode.setVoiceProcessingEnabled(true) }
        moteur.attach(lecteur); moteur.attach(cloche); moteur.connect(cloche, to: moteur.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)); brancher(44100)
        moteur.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable b, _ in k.recevoir(b) }
        moteur.prepare(); try moteur.start()
    }
    /// iOS arrête le moteur quand le format du son change, y compris juste après l'ouverture : on le redémarre sur place,
    /// et s'il s'arrête encore, on se passe de l'annulation d'écho, qui est la cause la plus fréquente
    private var sansEcho = false, changements: [Date] = [], attenteMoteur: Task<Void, Never>?
    private func reglerMoteur() {
        guard actif else { return }; attenteMoteur?.cancel()
        attenteMoteur = Task {
            try? await Task.sleep(for: .milliseconds(250)); guard !Task.isCancelled, actif, !moteur.isRunning else { return }
            changements = changements.filter { Date().timeIntervalSince($0) < 20 } + [Date()]; let n = changements.count
            if n > 7 { arreter(); evt(["k": "perdu", "t": "moteur audio instable"]); return }
            do { if n <= 2 { do { try moteur.start(); if moteur.isRunning { return } } catch {} } else if !sansEcho { sansEcho = true; evt(["k": "repris", "t": "sans annulation d’écho"]) }; try monter() } catch { try? await Task.sleep(for: .milliseconds(500)); if actif { relancer(error.localizedDescription) } }
        }
    }
    private func brancher(_ h: Double) { guard h != hz else { return }; if hz > 0 { moteur.disconnectNodeOutput(lecteur) }; hz = h; moteur.connect(lecteur, to: moteur.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: h, channels: 1)) }

    private func resultat(_ r: DictationTranscriber.Result) {
        // une correction tardive de la phrase déjà envoyée ne pollue pas la suivante
        if r.range.end.seconds <= coupe + 0.05 { return }
        let t = String(r.text.characters)
        if r.isFinal { fini += t; provisoire = ""; if autres.isEmpty { autres = r.alternatives.prefix(3).map { String($0.characters) } } } else { provisoire = t }
        let tout = texte; guard !tout.isEmpty else { return }
        capteur?.attente = Self.patience(tout); evt(["k": "texte", "t": tout])
    }
    private var texte: String { (fini + provisoire).replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
    /// une phrase qui finit sur un petit mot n'est pas finie
    private static let suspens: Set<String> = ["et", "ou", "mais", "donc", "car", "que", "qui", "de", "du", "des", "le", "la", "les", "un", "une", "a", "à", "au", "aux", "pour", "avec", "dans", "sur", "par", "en", "si", "quand", "euh", "mon", "ma", "mes", "ton", "ta", "tes", "je", "tu", "il", "elle", "on"]
    private static func patience(_ t: String) -> Double {
        let m = t.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last.map(String.init) ?? ""
        return suspens.contains(m) ? 1.1 : t.hasSuffix("?") ? 0.4 : 0.55
    }
    private func fait(_ x: Capteur.Fait) {
        guard actif else { return }
        switch x {
        case .niveau(let v, let f): evt(["k": "niveau", "v": v, "f": f])
        case .debut: fermeture?.cancel(); evt(["k": "parole", "v": true])
        case .silence: evt(["k": "parole", "v": false]); clore()
        }
    }
    /// fin de phrase : on demande tout de suite le texte définitif, sans attendre
    private func clore() {
        guard let a = analyse, let k = capteur else { return }; let moi = tour, bout = k.donne, calme = k.attente
        fermeture = Task {
            try? await a.finalize(through: nil)
            for _ in 0..<12 { if Task.isCancelled || moi != tour { return }; if provisoire.isEmpty && !fini.isEmpty { break }; try? await Task.sleep(for: .milliseconds(25)) }
            guard !Task.isCancelled, moi == tour else { return }
            let t = texte; var l = autres; fini = ""; provisoire = ""; autres = []; coupe = bout; k.attente = 0.55; l.removeAll { $0 == t }
            if !t.isEmpty { evt(["k": "phrase", "t": t, "a": l, "s": calme]) }
        }
    }

    // MARK: parler
    private var parole = 0
    func jouer(_ d: Data, _ h: Double) async {
        guard actif, d.count > 1, let f = AVAudioFormat(standardFormatWithSampleRate: h, channels: 1), let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(d.count / 2)) else { return }
        b.frameLength = b.frameCapacity; let o = b.floatChannelData![0]
        d.withUnsafeBytes { r in for i in 0..<(d.count / 2) { o[i] = Float(Int16(littleEndian: r.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768 } }
        await sortir(b, h)
    }
    private func sortir(_ b: AVAudioPCMBuffer, _ h: Double) async {
        if !moteur.isRunning { try? moteur.start() }; guard moteur.isRunning else { return }; brancher(h); parole += 1; let moi = parole; capteur?.parle = true; lecteur.volume = 1; lecteur.play()
        await lecteur.scheduleBuffer(b, completionCallbackType: .dataPlayedBack); if moi == parole { capteur?.parle = false }
    }
    private let bouche = AVSpeechSynthesizer()
    /// voix d'Apple, sans le PC : la meilleure voix française installée
    func dire(_ t: String, _ debit: Double) async {
        let l = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("fr") }.sorted { ($0.quality.rawValue, $0.language == "fr-FR" ? 1 : 0) > ($1.quality.rawValue, $1.language == "fr-FR" ? 1 : 0) }
        let u = AVSpeechUtterance(string: t); u.voice = l.first ?? AVSpeechSynthesisVoice(language: "fr-FR"); u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(min(1.3, max(0.8, debit)))
        let moi = tour, p0 = parole; var bouts: [AVAudioPCMBuffer] = []
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var rendu = false; let finir = { if !rendu { rendu = true; c.resume() } }
            bouche.write(u) { b in guard let p = b as? AVAudioPCMBuffer, p.frameLength > 0 else { DispatchQueue.main.async(execute: finir); return }; DispatchQueue.main.async { bouts.append(p) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: finir)
        }
        guard moi == tour, p0 == parole, let f0 = bouts.first?.format, let f = AVAudioFormat(standardFormatWithSampleRate: f0.sampleRate, channels: 1), let g = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: bouts.reduce(0) { $0 + $1.frameLength }) else { return }
        for b in bouts { let n = Int(b.frameLength), o = g.floatChannelData![0] + Int(g.frameLength); if let x = b.floatChannelData { o.update(from: x[0], count: n) } else if let x = b.int16ChannelData { for i in 0..<n { o[i] = Float(x[0][i]) / 32768 } }; g.frameLength += b.frameLength }
        await sortir(g, f0.sampleRate)
    }
    func taire() { parole += 1; bouche.stopSpeaking(at: .immediate); lecteur.stop(); capteur?.parle = false }
    func volume(_ v: Double) { lecteur.volume = Float(max(0, min(1, v))) }
    func bip(_ f: Double) {
        guard moteur.isRunning, let m = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1), let b = AVAudioPCMBuffer(pcmFormat: m, frameCapacity: 7056) else { return }
        b.frameLength = 7056; for i in 0..<7056 { let t = Double(i) / 44100; b.floatChannelData![0][i] = Float(sin(2 * .pi * f * t) * 0.16 * min(1, t / 0.015) * exp(-t * 22)) }
        cloche.play(); cloche.scheduleBuffer(b, completionHandler: nil)
    }

    // MARK: rester ouvert
    func arreter() {
        tour += 1; parole += 1; actif = false; attenteMoteur?.cancel(); fermeture?.cancel(); lecture?.cancel(); lecture = nil; flux?.finish(); flux = nil; for v in veilleurs { NotificationCenter.default.removeObserver(v) }; veilleurs = []
        if hz > 0 { moteur.inputNode.removeTap(onBus: 0); lecteur.stop(); cloche.stop(); moteur.stop(); hz = 0 }
        capteur = nil; if let a = analyse { analyse = nil; Task { await a.cancelAndFinishNow() } }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    private func surveiller() {
        let c = NotificationCenter.default
        veilleurs = [
            c.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
                let fin = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
                Task { @MainActor in if fin { Ecoute.ici.relancer("interruption") } }
            },
            c.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { _ in Task { @MainActor in Ecoute.ici.reglerMoteur() } },
            c.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in Task { @MainActor in Ecoute.ici.relancer("son relancé") } },
        ]
    }
    /// casque branché, appel terminé, erreur : on rouvre tout seul, trois fois au plus
    private func relancer(_ pourquoi: String) {
        guard actif else { return }; let m = mots, n = Date().timeIntervalSince(repris) > 60 ? 1 : reprises + 1; repris = Date(); guard n <= 3 else { arreter(); evt(["k": "perdu", "t": pourquoi]); return }
        arreter()
        Task { try? await Task.sleep(for: .milliseconds(350)); do { mots = m; try await ouvrir(); actif = true; reprises = n; surveiller(); evt(["k": "repris", "t": pourquoi]) } catch { evt(["k": "perdu", "t": error.localizedDescription]) } }
    }
}
