@preconcurrency import AVFoundation
import QuartzCore
import simd

/// Sonido de la batalla: disparos, impactos, explosiones y saltos, con las claves y las fuentes de fx.json. La música y las preferencias
/// de volumen siguen en AudioManager.
///
/// Las reglas para que cien láseres no sean ruido: una clave no se repite antes de 0,1 s (`uniqueSndTimeframe` del original), hay hasta
/// cuatro voces por clave y 32 en total; si no queda ninguna, cede la menos importante según la prioridad de su fuente.
@MainActor
final class TacticalAudio {
    private struct Source { let volume, pitch, variance, priority, near, far, spatial: Float }
    private struct Key { let source: Source; let clips: [String]; let gain: Float }
    private struct Clip { let duration: Double; let buffer: AVAudioPCMBuffer? }
    private struct Voice {
        let player = AVAudioPlayerNode(), speed = AVAudioUnitVarispeed()
        var key = "", priority: Float = 0, level: Float = 0, until = 0.0
    }
    private struct Shot { let info: TacticalCreated; let sounds: [String: String]; var fired = false, landed = false }

    private static let voices = 32, perKey = 4, music = "TACTICAL_AMBIENCE_1", loop = "tactical/shot_beam01_loop"
    private let field: TacticalField, camera: TacticalCamera
    let engine = AVAudioEngine()
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private let hum = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    /// Todo lo que toca al motor de sonido va por aquí: algunas llamadas esperan al siguiente ciclo de audio y frenarían el dibujo.
    let mixing = DispatchQueue(label: "tactico.mezcla", qos: .userInitiated)
    private let loading = DispatchQueue(label: "tactico.sonido", qos: .utility)
    private var keys: [String: Key] = [:]
    private var weapons: [String: [String: String]] = [:]
    private var clips: [String: Clip] = [:]
    private var requested: Set<String> = []
    private var pool: [Voice] = []
    private var shots: [Int: Shot] = [:]
    private var last: [String: Double] = [:]
    private var running = false, listening = false, level: Float = -1, ended = false, humming = false
    private var pausedAt: Double?
    private var change: NSObjectProtocol?
    /// Reloj de las voces; el arnés pone el suyo.
    var clock: () -> Double = { CACurrentMediaTime() }
    /// Clips que faltan por leer.
    private(set) var pending = 0
    var active: Int { let now = clock(); return pool.reduce(0) { $0 + ($1.until > now ? 1 : 0) } }

    init(field: TacticalField, camera: TacticalCamera) {
        self.field = field; self.camera = camera
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: TacticalAssets.manifest)), let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let audio = raw["audio"] as? [String: Any] else { return }
        var sources: [String: Source] = [:]
        for (name, s) in audio["sources"] as? [String: [String: Any]] ?? [:] {
            func n(_ k: String, _ d: Float) -> Float { (s[k] as? NSNumber)?.floatValue ?? d }
            sources[name] = Source(volume: n("volume", 1), pitch: n("pitch", 1), variance: n("pitchVariance", 0), priority: n("priority", 128), near: n("min", 3), far: n("max", 300), spatial: n("spatial", 1))
        }
        for (name, k) in audio["keys"] as? [String: [String: Any]] ?? [:] {
            guard let s = sources[k["config"] as? String ?? ""], let c = k["clips"] as? [String], !c.isEmpty else { continue }
            keys[name] = Key(source: s, clips: c, gain: AudioManager.gain((k["gain"] as? NSNumber)?.floatValue ?? 0) * s.volume)
        }
        for w in (raw["weapons"] as? [String: [String: Any]] ?? [:]).values {
            if let m = w["model"] as? String, let s = w["sounds"] as? [String: String] { weapons[m] = s }
        }
    }

    func start() {
        guard !running else { return }
        running = true
        AudioManager.shared.setMusicOverride(Self.music)
        pool = (0..<Self.voices).map { _ in Voice() }
        if !AudioManager.shared.isDisabled {
            for n in [limiter, hum] as [AVAudioNode] { engine.attach(n) }
            engine.connect(engine.mainMixerNode, to: limiter, format: nil)
            engine.connect(limiter, to: engine.outputNode, format: nil)
            engine.connect(hum, to: engine.mainMixerNode, format: format)
            for v in pool {
                engine.attach(v.player); engine.attach(v.speed)
                engine.connect(v.player, to: v.speed, format: format)
                engine.connect(v.speed, to: engine.mainMixerNode, format: format)
            }
            mixing.async { [engine] in engine.prepare() }
            resume()
        }
        // Al cambiar los parlantes el motor se detiene solo
        change = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
        }
        for o in field.objects.values where o.info.isProjectile { watch(o.info) }
        load([Self.loop]); preload(Array(field.designs.values))
        if !listening { listening = true; field.onFrame.append { [weak self] f, gone in self?.receive(f, gone) } }
        AudioManager.shared.play("TSND_START_GAME")
    }

    func stop() {
        guard running else { return }
        running = false; humming = false; pausedAt = nil
        if !silent { mixing.async { [engine] in engine.stop() } }
        pool = []; shots = [:]
        if let change { NotificationCenter.default.removeObserver(change) }
        AudioManager.shared.endMusicOverride(Self.music)
        log("fin")
    }

    /// En pausa se detiene todo, también las colas; al seguir continúan donde iban. La música no se corta.
    func setPaused(_ paused: Bool) {
        guard running, paused != (pausedAt != nil) else { return }
        if paused { pausedAt = clock(); if !silent { mixing.async { [engine] in engine.pause() } } }
        else {
            let gap = clock() - (pausedAt ?? clock())
            pausedAt = nil
            for i in pool.indices { pool[i].until += gap }
            resume()
        }
        log(paused ? "pausa" : "sigue")
    }

    private var silent: Bool { AudioManager.shared.isDisabled }

    /// Los reproductores quedan siempre andando; cada sonido nuevo reemplaza lo que tuviera el suyo.
    private func resume() {
        guard !silent, pausedAt == nil else { return }
        let players = pool.map(\.player) + [hum]
        mixing.async { [engine] in
            do { try engine.start() } catch { fputs("[audio] táctico: sin salida de sonido: \(error.localizedDescription)\n", stderr); return }
            for p in players { p.play() }
        }
    }

    // MARK: Lo que pasa en el campo

    private func receive(_ f: TacticalFrame, _ gone: [Int: TacticalField.Object]) {
        guard running else { return }
        if !silent, level != AudioManager.shared.effectsLevel {
            level = AudioManager.shared.effectsLevel
            mixing.async { [engine, level] in engine.mainMixerNode.outputVolume = level }
        }
        if !f.designs.isEmpty { preload(f.designs) }
        for c in f.created where c.isProjectile { watch(c) }
        for s in f.shots { fire(s.id, s.state) }
        for b in f.beams { fire(b.id, b.state) }
        for h in f.hits { hit(h) }
        for s in f.shots where s.state >= 48 { lost(s.id) }
        for e in f.events where e.type == "ftl_end" {
            guard let id = e.ship, let o = field.objects[id], field.isVisible(o) else { continue }
            play([hull(o) + "_WARP", "TSND_FRIGATE_WARP"], at: e.to.map(tacticalPoint) ?? o.to.p)
        }
        for r in f.removed {
            shots[r.id] = nil
            guard r.reason == "destroyed", let o = gone[r.id] else { continue }
            if o.info.isVessel { play([hull(o) + "_EXPLOSION", "TSND_FRIGATE_EXPLOSION"], at: o.to.p) }
            else if o.info.kind == "obstacle" {
                let m = o.info.model?.lowercased() ?? ""
                play(["TSND_ASTEROID_\(m.contains("small") ? "SMALL" : m.contains("medium") ? "MEDIUM" : "BIG")_EXPLOSION"], at: o.to.p)
            }
        }
        beams(f)
        if f.state == "end", !ended {
            ended = true
            AudioManager.shared.play(f.winnerSide == field.setup.playerSide ? "TACTICAL_VICTORY_ANIMATION" : "TACTICAL_DEFEAT_ANIMATION")
        }
    }

    private func hull(_ o: TacticalField.Object) -> String {
        "TSND_" + (o.info.kind == "fighter" ? "fighter" : field.design(o)?.hull.replacingOccurrences(of: "hull_", with: "") ?? "frigate").uppercased()
    }

    private func watch(_ c: TacticalCreated) {
        guard let m = c.model, let s = weapons[m] else { return }
        shots[c.id] = Shot(info: c, sounds: s)
    }

    /// Clave de un momento del disparo: fragmento, montaje pesado o sobrecargado, y si no la normal.
    private func names(_ s: Shot, _ slot: String, _ suffix: String) -> [String] {
        let mods = s.info.mods ?? []
        var out: [String?] = []
        if mods.contains("fragment") { out.append("TSND_\((s.info.model ?? "").uppercased())_MIRV_\(suffix)") }
        if mods.contains("modifier_heavy_mount") { out.append(s.sounds[slot + "HM"]) }
        if mods.contains("modifier_overloaded") { out.append(s.sounds[slot + "OV"]) }
        return (out + [s.sounds[slot]]).compactMap { $0 }
    }

    private func fire(_ id: Int, _ state: Int) {
        guard state >= 4, let s = shots[id], !s.fired else { return }
        shots[id]!.fired = true
        let owner = s.info.owner.flatMap { field.objects[$0] }
        if let owner, !field.isVisible(owner) { return }   // una nave oculta no se delata
        guard let p = (s.info.mods?.contains("fragment") == true ? nil : owner?.to.p) ?? field.objects[id]?.to.p else { return }
        play(names(s, "fire", "FIRE"), at: p)
    }

    private func hit(_ h: TacticalHit) {
        guard let s = shots[h.projectile], !h.missed, s.info.kind == "beam" || !s.landed else { return }
        shots[h.projectile]!.landed = true
        let list = h.onShield ? names(s, "shield", "HIT_SHIELD") : (s.sounds["hull"].map { [$0] } ?? []) + names(s, "hit", "HIT")
        play(list, at: field.objects[h.target]?.to.p ?? h.point)
    }

    private func lost(_ id: Int) {
        guard let s = shots[id], !s.landed, let k = s.sounds["destroyed"], let p = field.objects[id]?.to.p else { return }
        shots[id]!.landed = true
        play([k], at: p)
    }

    /// Un solo zumbido para todos los rayos encendidos, tan fuerte como el más cercano.
    private func beams(_ f: TacticalFrame) {
        let near = f.beams.filter { $0.state >= 4 && $0.state < 16 }.map { fall((($0.origin + $0.end) / 2), 3, 300) }.max() ?? 0
        if !silent, near > 0 || humming { mixing.async { [hum] in hum.volume = near * AudioManager.gain(-32) } }
        if near > 0, !humming, let c = clips[Self.loop] {
            humming = true; log("zumbido de rayos: empieza")
            if let b = c.buffer { mixing.async { [hum] in hum.scheduleBuffer(b, at: nil, options: [.loops, .interrupts]) } }
        } else if near == 0, humming {
            humming = false; log("zumbido de rayos: termina")
            if !silent { mixing.async { [hum] in hum.stop(); hum.play() } }
        }
    }

    // MARK: Voces

    /// Caída lineal como la de las fuentes del original, desde el centro de la vista y contando parte del alejamiento.
    private func fall(_ p: SIMD3<Float>, _ near: Float, _ far: Float) -> Float {
        let d = simd_distance(p, camera.focus) + simd_distance(camera.eye, camera.focus) * 0.5
        return 1 - min(max((d - near) / max(far - near, 1), 0), 1)
    }

    private func play(_ options: [String], at p: SIMD3<Float>) {
        guard let name = options.first(where: { keys[$0] != nil }), let key = keys[name], let file = key.clips.randomElement() else { return }
        let now = clock(), level = key.gain * simd_mix(1, fall(p, key.source.near, key.source.far), key.source.spatial)
        guard level > 0.003, now - (last[name] ?? -1) >= 0.1 else { return }
        guard let clip = clips[file] else { return load([file]) }
        guard pool.reduce(0, { $0 + ($1.key == name && $1.until > now ? 1 : 0) }) < Self.perKey else { return }
        var slot = pool.firstIndex { $0.until <= now }, stolen = ""
        if slot == nil {
            let worst = pool.indices.max { (pool[$0].priority, -pool[$0].level) < (pool[$1].priority, -pool[$1].level) }!
            guard (key.source.priority, -level) < (pool[worst].priority, -pool[worst].level) else { return }
            slot = worst; stolen = "  quita \(pool[worst].key)"
        }
        guard let slot else { return }
        last[name] = now
        let pitch = max(key.source.pitch + .random(in: -1...1) * key.source.variance, 0.25)
        pool[slot].key = name; pool[slot].priority = key.source.priority; pool[slot].level = level; pool[slot].until = now + clip.duration / Double(pitch)
        if let b = clip.buffer {
            let v = pool[slot], x = camera.project(p).map { $0.x / max(camera.viewport.x, 1) * 2 - 1 } ?? 0
            let pan = min(max(x, -1), 1) * 0.6 * key.source.spatial
            mixing.async {
                v.player.volume = level; v.player.pan = pan; v.speed.rate = pitch
                v.player.scheduleBuffer(b, at: nil, options: .interrupts)
            }
        }
        if Self.verbose { log(String(format: "%.2f %@ %@ vol %.3f tono %.2f voces %d%@", field.frame.time, name, file, level, pitch, active, stolen)) }
    }

    /// Los clips de todo lo que puede sonar con estas naves, para que el primer disparo no llegue mudo.
    private func preload(_ designs: [TacticalDesign]) {
        var names = Set(["TSND_FRIGATE_EXPLOSION", "TSND_FIGHTER_EXPLOSION"])
        for d in designs {
            let h = "TSND_" + d.hull.replacingOccurrences(of: "hull_", with: "").uppercased()
            names.formUnion([h + "_EXPLOSION", h + "_WARP"])
            for w in d.weapons {
                names.formUnion((weapons[w.model] ?? [:]).values)
                if w.mods.contains("modifier_mirv") { names.formUnion(["FIRE", "HIT", "HIT_SHIELD"].map { "TSND_\(w.model.uppercased())_MIRV_\($0)" }) }
            }
        }
        load(names.flatMap { keys[$0]?.clips ?? [] })
    }

    private func load(_ files: [String]) {
        let new = Set(files).subtracting(requested), format = format, silent = silent
        requested.formUnion(new)
        pending += new.count
        for f in new {
            loading.async { [weak self] in
                let c = Self.read(MooPaths.extracted + "/audio/\(f).m4a", format, silent)
                DispatchQueue.main.async { self?.pending -= 1; self?.clips[f] = c }
            }
        }
    }

    /// Un clip entero en memoria, a un canal: el lugar en el estéreo lo pone la batalla.
    nonisolated private static func read(_ path: String, _ format: AVAudioFormat, _ silent: Bool) -> Clip? {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
        let from = file.processingFormat, duration = Double(file.length) / from.sampleRate
        if silent { return Clip(duration: duration, buffer: nil) }
        guard let a = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: a)) != nil,
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(duration * format.sampleRate) + 1024), let c = AVAudioConverter(from: from, to: format) else { return nil }
        c.downmix = true
        nonisolated(unsafe) var given = false
        var error: NSError?
        c.convert(to: b, error: &error) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : a
        }
        return error == nil ? Clip(duration: duration, buffer: b) : nil
    }

    private static let verbose = ProcessInfo.processInfo.environment["MOO_TACTICAL_AUDIO_LOG"] == "1"
    private func log(_ s: String) { fputs("[audio] táctico: \(s)\n", stderr) }
}
