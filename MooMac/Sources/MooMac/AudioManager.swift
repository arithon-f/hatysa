import Foundation
import AVFoundation
import Combine

/// Música y efectos con el audio del juego original (extraído por tools/extraer_audio.py a ~/Builds/MOO2016/extracted/audio).
/// Como el AudioManager del juego, todo se pide por clave de las LinkTables (Music.csv, SoundsStrategy.csv…):
/// la clave elige al azar uno de sus clips y la música va por canal, con fundido entre pistas.
/// - MOO_MUTE=1: no crea reproductores ni suena; solo deja los logs «[audio] …» (lo usan los arneses).
/// - ⌘⇧M (menú de la app) silencia o reactiva todo; se guarda en UserDefaults junto a los volúmenes.
/// - El clic de botón general lo disparan los estilos de botón de Theme.swift (`click()`).
@MainActor
final class AudioManager: NSObject, AVAudioPlayerDelegate, ObservableObject {
    static let shared = AudioManager()

    private let root = MooPaths.extracted + "/audio"
    private let disabled = ProcessInfo.processInfo.environment["MOO_MUTE"] == "1"
    private var keys: [String: [String]] = [:]
    /// Ganancia de cada clave (0…1) según su grupo del mezclador del juego; «clave:raza» en los que cambian con el parámetro.
    /// El clic general queda en 1 y nada lo supera: lo que en el original suena más bajo que él, aquí también.
    private var gains: [String: Float] = [:]
    nonisolated private static let clickGain: Float = -11.81   // SFX/UI/GenClick
    /// Ganancia con que suena cada reproductor de `pool` (dos claves pueden compartir clip).
    private var playerGain: [ObjectIdentifier: Float] = [:]

    static let defaultMaster: Float = 0.8
    static let defaultMusic: Float = 0.55
    static let defaultSfx: Float = 0.8
    static let defaultVoice: Float = 0.85

    // Volúmenes (0…1). El juego trae todo en 100 sobre su mezclador; aquí se baja la música para que no tape la interfaz.
    private let defaults = UserDefaults.standard
    var master: Float {
        get { volume("audio.master", Self.defaultMaster) }
        set {
            let clamped = min(max(newValue, 0), 1)
            objectWillChange.send()
            defaults.set(clamped, forKey: "audio.master")
            applyVolumes()
        }
    }
    var music: Float {
        get { volume("audio.music", Self.defaultMusic) }
        set {
            let clamped = min(max(newValue, 0), 1)
            objectWillChange.send()
            defaults.set(clamped, forKey: "audio.music")
            applyVolumes()
        }
    }
    var sfx: Float {
        get { volume("audio.sfx", Self.defaultSfx) }
        set {
            let clamped = min(max(newValue, 0), 1)
            objectWillChange.send()
            defaults.set(clamped, forKey: "audio.sfx")
            applyVolumes()
        }
    }
    var voice: Float {
        get { volume("audio.voice", Self.defaultVoice) }
        set {
            let clamped = min(max(newValue, 0), 1)
            objectWillChange.send()
            defaults.set(clamped, forKey: "audio.voice")
            applyVolumes()
        }
    }
    var muted: Bool {
        get { defaults.bool(forKey: "audio.muted") }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: "audio.muted")
            applyVolumes(logState: true)
        }
    }

    func resetDefaults() {
        objectWillChange.send()
        defaults.set(Self.defaultMaster, forKey: "audio.master")
        defaults.set(Self.defaultMusic, forKey: "audio.music")
        defaults.set(Self.defaultSfx, forKey: "audio.sfx")
        defaults.set(Self.defaultVoice, forKey: "audio.voice")
        defaults.set(false, forKey: "audio.muted")
        applyVolumes(logState: true)
    }

    private func volume(_ k: String, _ d: Float) -> Float { defaults.object(forKey: k) == nil ? d : defaults.float(forKey: k) }
    private var musicGain: Float { muted ? 0 : master * music }
    private var sfxGain: Float { muted ? 0 : master * sfx }
    private var voiceGain: Float { muted ? 0 : master * voice }
    /// Para el sonido de la batalla táctica, que lleva sus propias voces: volumen de los efectos ahora (0 = callado) y ganancia de una clave.
    var effectsLevel: Float { disabled ? 0 : sfxGain }
    var isDisabled: Bool { disabled }
    nonisolated static func gain(_ decibels: Float) -> Float { pow(10, min(0, decibels - clickGain) / 20) }

    // Canal de música (uno a la vez, con fundido) y ambiente de audiencia
    private var musicKey: String?
    private var musicPlayer: AVAudioPlayer?
    private var musicClip: String?
    /// Como el canal StarMap del juego (resume): la música del mapa se pausa al salir y sigue donde iba al volver.
    private var pausedStarmap: (key: String, clip: String, player: AVAudioPlayer?)?
    private var ambiencePlayer: AVAudioPlayer?
    /// Voz en curso (canal VO de la GNN: una a la vez). La corta el silencio (⌘⇧M) y stopVoice().
    private var voicePlayer: AVAudioPlayer?
    /// La voz quedó en pausa por pauseVoice(): resumeVoice() solo reanuda esa (play() sobre una voz ya terminada la repetiría).
    private var voicePaused = false
    /// Número de la última voz pedida (dueño de `voicePlayer`): una pantalla que se cierra solo corta la suya.
    private var voiceToken = 0
    private let fade: TimeInterval = 1.5
    /// Reproductores salientes que siguen sonando durante su fundido (1,5 s): al silenciar se llevan a cero de inmediato.
    private var fading: [AVAudioPlayer] = []

    // Efectos: varios reproductores por clip para que no se corten entre sí
    private var pool: [String: [AVAudioPlayer]] = [:]
    /// Como uniqueSndTimeframe (0,1 s): una clave no suena dos veces en el mismo instante.
    private var lastPlayed: [String: TimeInterval] = [:]

    /// Música pedida por una pantalla que el store no expone (audiencia, Consejo, victoria): manda sobre la del contexto.
    private var override: (key: String, params: [String])?
    private weak var store: GameStore?
    private var bag = Set<AnyCancellable>()
    private var lastTurn: Int?
    /// `sessionGeneration` de la partida a la que pertenece `lastTurn`.
    private var baselineSession = 0

    private override init() {
        super.init()
        if let data = try? Data(contentsOf: URL(fileURLWithPath: root + "/index.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let k = json["keys"] as? [String: [String: Any]] {
            keys = k.compactMapValues { $0["clips"] as? [String] }
            func linear(_ db: Double) -> Float { pow(10, min(0, Float(db) - Self.clickGain) / 20) }
            for (key, v) in k {
                if let db = v["gain"] as? Double { gains[key] = linear(db) }
                for (param, db) in v["gains"] as? [String: Double] ?? [:] { gains["\(key):\(param)"] = linear(db) }
            }
        }
        log("\(keys.count) claves\(disabled ? " (MOO_MUTE=1: sin sonido)" : "")\(muted ? " (silenciado)" : "")")
    }

    // MARK: - Conexión con el store

    /// Observa el store: música según la pantalla y los eventos del turno.
    func attach(_ store: GameStore) {
        guard self.store == nil else { return }
        self.store = store
        Publishers.CombineLatest4(store.$isBooting, store.$screen, store.$postTurnQueue, store.$snapshot)
            .combineLatest(store.$menuRoute)
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.updateMusic() }
            .store(in: &bag)
        store.$snapshot.sink { [weak self] s in self?.snapshotChanged(s) }.store(in: &bag)
        // Íconos animados del mapa (CombatVisualization): un sonido por tipo de evento nuevo
        store.$galaxyEventsToken.dropFirst().sink { [weak self, weak store] _ in
            DispatchQueue.main.async {
                for type in Set(store?.galaxyEvents.map(\.type) ?? []) {
                    switch type {
                    case "Fleet": self?.play("SFX_IA_ATTACK")
                    case "Invasion": self?.play("SFX_IA_INVADE")
                    case "Colonization": self?.play("SFX_IA_COLONIZE")
                    case "NuclearBombardment", "BiologicalBombardment": self?.play("SFX_IA_BOMBARD")
                    case "PlanetDestroy": self?.play("SFX_IA_DESTROY")
                    default: break
                    }
                }
            }
        }.store(in: &bag)
    }

    /// Música que corresponde al contexto (como cada Stage/SWF del juego llama a AudioManager.Play al abrirse).
    private func updateMusic() {
        guard let store else { return }
        // Un menú que tapa todo (principal, Cargar, partida nueva) manda sobre la música que pida la pantalla de abajo (audiencia, Consejo…)
        if store.isBooting || store.snapshot == nil || (store.menuRoute != nil && store.menuRoute?.overlaysGame == false) {
            return playMusic(store.menuRoute == .credits ? "MUSIC_CREDITS_MAIN_THEME" : "MUSIC_MAIN_MENU")   // SWFCredits
        }
        if let o = override { return playMusic(o.key, params: o.params) }
        switch store.postTurnQueue.first {
        case .battle(let b)?: return playMusic(b.kind == "colony" ? "MUSIC_COLONY_COMBAT" : "MUSIC_FLEET_COMBAT")
        case .assault?: return playMusic("MUSIC_COLONY_COMBAT")
        case .research?: return playMusic("MUSIC_RESEARCH")      // SWFResearchSelectBranch
        case .council?: return playMusic("MUSIC_GALACTIC_COUNCIL")   // StageGalacticCouncilView
        default: break
        }
        if store.screen == .research { return playMusic("MUSIC_RESEARCH") }   // UIStateResearch
        // StageGalaxyView.OnMusicAmbientPlayed: en guerra suena MUSIC_WAR en lugar de MUSIC_AMBIENT
        let atWar = store.snapshot?.civilizations.contains { $0.atWarWithLocal } ?? false
        playMusic(atWar ? "MUSIC_WAR" : "MUSIC_AMBIENT")
    }

    /// Avisos del turno nuevo: suena uno solo, el de mayor prioridad (`NovSonidos`, GameSession.Novedades.cs).
    private func snapshotChanged(_ s: GalaxySnapshot?) {
        guard let s else { lastTurn = nil; return }
        // Otra partida (cargada o nueva): la primera instantánea es la línea base y no dispara avisos del turno
        if let gen = store?.sessionGeneration, gen != baselineSession {
            baselineSession = gen
            lastTurn = nil
        }
        defer { lastTurn = s.turn }
        guard let prev = lastTurn, s.turn > prev else { return }   // al cargar una partida no suena
        if let key = s.news?.sounds?.first(where: has) { play(key) }
    }

    /// Fin de turno: el juego lo hace sonar al apretar NEXT TURN (StageGalaxyView, MessageOnPlayerTurnEnded).
    func turnEnded() { play("STARMAP_ENDTURN") }

    /// Audiencia diplomática: música de la raza según el tono (AudienceCharacterController.PlayBackgroundMusic) y su ambiente.
    func audienceStarted(raceFolder: String, tone: String) {
        let race = raceFolder.capitalized
        let t = tone.lowercased()
        let hostile = race == "Antaran" || ["hat", "hostil", "tense", "guard", "uneas", "threat"].contains { t.contains($0) }
        override = ("MUSIC_DIPLOMACY", [race, hostile ? "Hostile" : "Friendly"])
        updateMusic()
        startAmbience(race)
    }

    func audienceEnded() {
        if override?.0 == "MUSIC_DIPLOMACY" { override = nil }   // la pantalla que la sigue pudo poner ya la suya
        stopAmbience()
        updateMusic()
    }

    /// Para pantallas que aún no tiene el store (Consejo galáctico, victoria): `setMusicOverride("MUSIC_GALACTIC_COUNCIL")`; nil vuelve al contexto.
    /// Suelta la música de una pantalla que se cierra, si la que la sigue no puso ya la suya.
    func endMusicOverride(_ key: String) { if override?.0 == key { setMusicOverride(nil) } }

    func setMusicOverride(_ key: String?) {
        override = key.map { ($0, []) }
        updateMusic()
    }

    // MARK: - Música

    private func playMusic(_ key: String, params: [String] = []) {
        let fullKey = ([key] + params).joined(separator: ":")
        guard fullKey != musicKey else { return }   // como unique: la misma clave no reinicia la pista
        let starmap = key == "MUSIC_AMBIENT" || key == "MUSIC_WAR"
        // La música del mapa vuelve donde iba (resume); otra pista nueva parte de cero
        if starmap, let p = pausedStarmap, p.key == fullKey {
            pausedStarmap = nil
            fadeOutCurrentMusic()
            musicKey = fullKey; musicClip = p.clip; musicPlayer = p.player
            log("música → \(p.clip) (sigue)")
            guard let player = p.player else { return }
            player.volume = 0
            player.play()
            player.setVolume(musicGain, fadeDuration: fade)
            return
        }
        guard let clip = pick(key, params: params) else { return log("música: clave sin clip \(fullKey)") }
        fadeOutCurrentMusic()
        musicKey = fullKey; musicClip = clip
        log("música → \(clip)")
        guard !disabled, let player = makePlayer(clip) else { musicPlayer = nil; return }
        // StarmapMusic cicla entre sus pistas (cycle); las demás se repiten (loop)
        player.numberOfLoops = starmap ? 0 : -1
        player.delegate = self
        player.volume = 0
        player.play()
        player.setVolume(musicGain, fadeDuration: fade)
        musicPlayer = player
        player.isMeteringEnabled = key == "MUSIC_MAIN_MENU"
    }

    /// Volumen en este instante de la música del menú (dB, sin contar los ajustes de volumen ni el silencio): la sigue el título.
    var menuMusicLevel: Double? {
        guard musicKey == "MUSIC_MAIN_MENU", let p = musicPlayer, p.isPlaying else { return nil }
        p.updateMeters()
        return Double(p.averagePower(forChannel: 0))
    }

    private func fadeOutCurrentMusic() {
        guard let key = musicKey else { return }
        let old = musicPlayer, clip = musicClip
        musicKey = nil; musicPlayer = nil; musicClip = nil
        let isStarmap = key.hasPrefix("MUSIC_AMBIENT") || key.hasPrefix("MUSIC_WAR")
        if isStarmap, let clip { pausedStarmap = (key, clip, old) }
        guard let old else { return }   // MOO_MUTE=1: no hay reproductor, pero la lógica es la misma
        old.setVolume(0, fadeDuration: fade)
        fading.append(old)
        DispatchQueue.main.asyncAfter(deadline: .now() + fade) { [weak self] in
            self?.fading.removeAll { $0 === old }
            if isStarmap, self?.pausedStarmap?.player === old { old.pause() } else if self?.musicPlayer !== old { old.stop() }
        }
    }

    /// Fin de una pista del mapa: sigue otra al azar, distinta de la que terminó (ChannelSourceConfig.OnClipEnded).
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.musicPlayer, let full = self.musicKey else { return }
            let key = String(full.split(separator: ":")[0])
            guard let clip = self.pick(key, params: [], avoiding: self.musicClip), let next = self.makePlayer(clip) else { return }
            self.log("música → \(clip) (siguiente)")
            next.delegate = self
            next.volume = self.musicGain
            next.play()
            self.musicPlayer = next
            self.musicClip = clip
        }
    }

    private func startAmbience(_ race: String) {
        stopAmbience()
        guard let clip = pick("MUSIC_DIPLOMACY_AMBIENCE", params: [race]) else { return }
        log("ambiente → \(clip)")
        guard !disabled, let p = makePlayer(clip) else { return }
        p.numberOfLoops = -1
        p.volume = 0
        p.play()
        p.setVolume(sfxGain, fadeDuration: fade)
        ambiencePlayer = p
    }

    private func stopAmbience() {
        guard let p = ambiencePlayer else { return }
        ambiencePlayer = nil
        p.setVolume(0, fadeDuration: fade)
        fading.append(p)
        DispatchQueue.main.asyncAfter(deadline: .now() + fade) { [weak self] in
            self?.fading.removeAll { $0 === p }
            p.stop()
        }
    }

    // MARK: - Efectos

    func has(_ key: String) -> Bool { !(keys[key] ?? []).isEmpty }

    /// Efecto por clave de las LinkTables, p. ej. play("STARMAP_CLICK").
    func play(_ key: String, params: [String] = []) {
        let now = ProcessInfo.processInfo.systemUptime
        if let t = lastPlayed[key], now - t < 0.1 { return }
        lastPlayed[key] = now
        guard let clip = pick(key, params: params) else { return log("sfx: clave sin clip \(key)") }
        let gain = gains[key] ?? params.first.flatMap { gains["\(key):\($0.lowercased())"] } ?? 1
        log("sfx → \(key) (\(clip)) ×\(String(format: "%.2f", gain))")
        guard !disabled, !muted else { return }
        var players = pool[clip] ?? []
        let player: AVAudioPlayer
        if let free = players.first(where: { !$0.isPlaying }) {
            player = free
        } else if players.count < 4, let p = makePlayer(clip) {
            players.append(p); pool[clip] = players
            player = p
        } else if let oldest = players.first {
            player = oldest   // los cuatro suenan: se reutiliza el primero
        } else { return }
        player.currentTime = 0
        playerGain[ObjectIdentifier(player)] = gain
        player.volume = sfxGain * gain
        player.play()
    }

    /// Corta un efecto largo que sigue sonando (ambiente y nave de la cinemática de colonización al saltarla).
    func stop(_ key: String, params: [String] = []) {
        // Todos los clips de la clave: el que suena puede no ser el que elegiría pick() ahora
        for clip in expandir(key, params) { pool[clip]?.forEach { $0.stop() } }
    }

    /// Clic de botón general (STARMAP_CLICK = ui_general_click, el que usa la interfaz Flash del juego).
    /// Lo llaman los estilos de botón de Theme.swift al activarse un botón.
    func click() { play("STARMAP_CLICK") }

    /// Voz por su ruta en el índice de audio (p. ej. «gnn/anchor1/growth/…», extraídas por tools/extraer_gnn.py --voces).
    /// Corta la anterior, como el canal VO del juego. Va con el volumen de efectos.
    /// Devuelve el token de esa voz: quien la pidió lo pasa a stopVoice/pauseVoice/resumeVoice para no tocar la voz de otra pantalla.
    @discardableResult
    func playVoice(_ clip: String) -> Int {
        stopVoice()
        voiceToken += 1
        let token = voiceToken
        log("voz → \(clip) (token \(token))")
        guard !disabled, !muted, let p = makePlayer(clip) else { return token }
        p.volume = voiceGain
        p.play()
        voicePlayer = p
        return token
    }

    /// Segundos que dura una voz (0 si no está): para esperar a que termine aunque el juego esté en silencio.
    func voiceDuration(_ clip: String) -> Double {
        (try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: "\(root)/\(clip).m4a")))?.duration ?? 0
    }

    /// Sin token corta cualquier voz (silencio global, cambio de partida); con token, solo si sigue siendo la suya.
    func stopVoice(token: Int? = nil) {
        if let token, token != voiceToken { return }
        voicePlayer?.stop()
        voicePlayer = nil
        voicePaused = false
    }

    /// Pausa y reanuda la voz en curso sin perder su posición (la GNN tapada por un menú de pantalla completa).
    /// Con token, solo si la voz vigente es la suya.
    func pauseVoice(token: Int? = nil) {
        if let token, token != voiceToken { return }
        guard let p = voicePlayer, p.isPlaying else { return }
        p.pause()
        voicePaused = true
    }
    func resumeVoice(token: Int? = nil) {
        if let token, token != voiceToken { return }
        guard voicePaused else { return }
        voicePaused = false
        voicePlayer?.play()
    }

    // MARK: - Utilidades

    /// Los clips de la clave con sus parámetros ya sustituidos.
    private func expandir(_ key: String, _ params: [String]) -> [String] {
        (keys[key] ?? []).map { c in params.enumerated().reduce(c) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element.lowercased()) } }
    }

    private func pick(_ key: String, params: [String], avoiding: String? = nil) -> String? {
        let clips = expandir(key, params)
        guard !clips.isEmpty else { return nil }
        let options = clips.count > 1 ? clips.filter { $0 != avoiding } : clips
        guard let clip = options.randomElement() else { return nil }
        return FileManager.default.fileExists(atPath: "\(root)/\(clip).m4a") ? clip : nil
    }

    private func makePlayer(_ clip: String) -> AVAudioPlayer? {
        let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: "\(root)/\(clip).m4a"))
        p?.prepareToPlay()
        return p
    }

    private func applyVolumes(logState: Bool = false) {
        musicPlayer?.volume = musicGain
        ambiencePlayer?.volume = sfxGain
        voicePlayer?.volume = voiceGain
        if muted {
            // Los efectos en curso se cortan y los fundidos de salida quedan en cero (si no, siguen sonando hasta 1,5 s)
            for p in pool.values.joined() where p.isPlaying { p.stop() }
            for p in fading { p.setVolume(0, fadeDuration: 0) }
            stopVoice()
        } else {
            for p in pool.values.joined() where p.isPlaying { p.volume = sfxGain * (playerGain[ObjectIdentifier(p)] ?? 1) }
        }
        if logState {
            log(muted ? "silenciado" : "sonido activo (master \(master), música \(music), efectos \(sfx), voz \(voice))")
        }
    }

    private func log(_ s: String) { fputs("[audio] \(s)\n", stderr) }
}
