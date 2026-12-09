import Foundation
import SwiftUI
import AVFoundation
import UserNotifications
import Combine

// MusiX 3.0.0 alpha 2: modo ONLY (enfoque). Temporizador de estudio/trabajo, 10 sonidos ambiente,
// atajos propios y filtro de Enfoque (ver FocusIntents.swift).

enum FocusSound: String, CaseIterable, Identifiable {
    case rain, storm, cafe, white, brown, forest, waves, fire, library, crickets
    var id: String { rawValue }
    var index: Int { FocusSound.allCases.firstIndex(of: self) ?? 0 }
    var title: String {
        switch self {
        case .rain: return "Lluvia"; case .storm: return "Tormenta"; case .cafe: return "Cafetería"
        case .white: return "Ruido blanco"; case .brown: return "Ruido marrón"; case .forest: return "Bosque"
        case .waves: return "Olas"; case .fire: return "Fuego"; case .library: return "Biblioteca"; case .crickets: return "Noche con grillos"
        }
    }
    var icon: String {
        switch self {
        case .rain: return "cloud.rain.fill"; case .storm: return "cloud.bolt.rain.fill"; case .cafe: return "cup.and.saucer.fill"
        case .white: return "dot.radiowaves.left.and.right"; case .brown: return "waveform.path"; case .forest: return "tree.fill"
        case .waves: return "water.waves"; case .fire: return "flame.fill"; case .library: return "books.vertical.fill"; case .crickets: return "moon.stars.fill"
        }
    }
}

/// Sintetiza los sonidos en tiempo real (sin archivos de audio). Todo es ruido filtrado y eventos aleatorios.
final class FocusSoundState: @unchecked Sendable {
    var kind = 0
    private var rng: UInt64 = 0x9E3779B97F4A7C15
    private var phase = 0.0, phase2 = 0.0
    // filtros por canal (0 = izquierdo, 1 = derecho)
    private var lp1 = [0.0, 0.0], lp2 = [0.0, 0.0], lp3 = [0.0, 0.0], brownV = [0.0, 0.0]
    private var pk = [[0.0, 0.0, 0.0], [0.0, 0.0, 0.0]]
    // eventos
    private var dropEnv = [0.0, 0.0], dropFreq = [0.0, 0.0], dropPh = [0.0, 0.0]
    private var thunder = 0.0, thunderRising = false, thunderBrown = 0.0
    private var clink = 0.0, clinkF = 0.0, clinkPh = 0.0
    private var voiceA = 0.0, voiceB = 0.0, voiceC = 0.0, voiceTargetA = 0.5, voiceTargetB = 0.5, voiceTargetC = 0.5
    private var chirp = 0.0, chirpF = 0.0, chirpPh = 0.0, chirpSweep = 0.0
    private var crackle = [0.0, 0.0], crackleHP = [0.0, 0.0]
    private var page = 0.0, pageBP = 0.0
    private var cricketPh = [0.0, 0.0, 0.0, 0.0], pulsePh = [0.0, 0.0, 0.0, 0.0]
    private var counter = 0

    @inline(__always) private func white() -> Double {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return Double(rng >> 11) / 4503599627370496.0 - 1.0
    }
    @inline(__always) private func chance(_ p: Double) -> Bool { (white() + 1) * 0.5 < p }
    @inline(__always) private func pink(_ c: Int, _ w: Double) -> Double {
        pk[c][0] = 0.99765 * pk[c][0] + w * 0.0990460
        pk[c][1] = 0.96300 * pk[c][1] + w * 0.2965164
        pk[c][2] = 0.57000 * pk[c][2] + w * 1.0526913
        return (pk[c][0] + pk[c][1] + pk[c][2] + w * 0.1848) * 0.25
    }
    @inline(__always) private func brown(_ c: Int, _ w: Double) -> Double {
        brownV[c] = (brownV[c] + 0.02 * w) / 1.02
        return brownV[c] * 3.5
    }
    private func sample(_ c: Int, slow: Double, mid: Double) -> Double {
        let w = white()
        switch kind {
        case 0, 1: // lluvia / tormenta
            lp1[c] += 0.33 * (w - lp1[c])
            lp2[c] += 0.012 * (lp1[c] - lp2[c])
            var v = (lp1[c] - lp2[c]) * (0.85 + 0.15 * slow) * 1.6
            if chance(0.0003) { dropEnv[c] = 0.4 + 0.5 * abs(white()); dropFreq[c] = 0.05 + 0.12 * abs(white()) }
            dropPh[c] += dropFreq[c]
            if dropPh[c] > 6.2831853 { dropPh[c] -= 6.2831853 }
            v += sin(dropPh[c]) * dropEnv[c] * 0.2
            dropEnv[c] *= 0.998
            return v
        case 2: // cafetería: murmullo de voces + tintineo
            lp1[c] += 0.08 * (w - lp1[c])
            lp2[c] += 0.01 * (lp1[c] - lp2[c])
            let band = (lp1[c] - lp2[c]) * 3.0
            let voices = (0.35 + 0.65 * voiceA) * 0.5 + (0.35 + 0.65 * voiceB) * 0.3 + (0.35 + 0.65 * voiceC) * 0.2
            var v = band * voices * 1.5
            lp3[c] += 0.003 * (w - lp3[c])
            v += lp3[c] * 4.0
            if c == 0 {
                if chance(0.00002) { clink = 0.35 + 0.3 * abs(white()); clinkF = 0.35 + 0.25 * abs(white()) }
            }
            clinkPh += clinkF * 0.1
            if clinkPh > 6.2831853 { clinkPh -= 6.2831853 }
            v += sin(clinkPh) * clink * (c == 0 ? 0.6 : 0.4)
            return v
        case 3: return w * 0.3 // ruido blanco
        case 4: return brown(c, w) * 1.2 // ruido marrón
        case 5: // bosque: viento suave + pájaros
            let p = pink(c, w)
            lp3[c] += (0.01 + 0.03 * (0.5 + 0.5 * mid)) * (p - lp3[c])
            var v = lp3[c] * (3.0 + 2.0 * slow)
            if c == 0 && chance(0.00004) { chirp = 0.5 + 0.4 * abs(white()); chirpF = 0.18 + 0.12 * abs(white()); chirpSweep = (white()) * 0.00002 }
            chirpF = max(0.05, min(0.5, chirpF + chirpSweep))
            chirpPh += chirpF
            if chirpPh > 6.2831853 { chirpPh -= 6.2831853 }
            let trill = 0.5 + 0.5 * sin(phase2 * 9)
            v += sin(chirpPh) * chirp * trill * 0.12
            chirp *= 0.99992
            return v
        case 6: // olas
            let b = brown(c, w)
            let swell = 0.5 + 0.5 * slow
            lp1[c] += 0.2 * (w - lp1[c])
            return b * (0.25 + 0.75 * swell * swell) * 1.3 + lp1[c] * 0.25 * swell * swell * swell
        case 7: // fuego: grave constante + chasquidos
            var v = brown(c, w) * 0.8
            if chance(0.0006) { crackle[c] = 0.4 + 0.6 * abs(white()) }
            crackleHP[c] = w - lp2[c]
            lp2[c] += 0.2 * (w - lp2[c])
            v += crackleHP[c] * crackle[c] * 1.2
            crackle[c] *= 0.9
            return v
        case 8: // biblioteca: aire de sala muy suave + pasar páginas
            lp1[c] += 0.004 * (w - lp1[c])
            var v = lp1[c] * 6.0
            if c == 0 && chance(0.000012) { page = 0.5 }
            pageBP += 0.25 * (w - pageBP)
            v += (w - pageBP) * page * 0.5 * (c == 0 ? 1.0 : 0.7)
            page *= 0.99985
            return v
        default: // noche con grillos
            lp1[c] += 0.005 * (w - lp1[c])
            var v = lp1[c] * 2.5
            var total = 0.0
            for i in 0..<4 {
                let pulse = max(0, sin(pulsePh[i]))
                let gate = max(0, sin(phase * 0.25 + Double(i) * 1.9))
                let carrier = sin(cricketPh[i])
                total += carrier * pulse * pulse * gate * 0.07
            }
            v += total * (c == 0 ? 1.0 : 0.85)
            return v
        }
    }
    func render(frames: Int, buffers: UnsafeMutableAudioBufferListPointer) {
        guard buffers.count > 0, let raw0 = buffers[0].mData else { return }
        let out0 = raw0.assumingMemoryBound(to: Float.self)
        var out1: UnsafeMutablePointer<Float>?
        if buffers.count > 1, let raw1 = buffers[1].mData { out1 = raw1.assumingMemoryBound(to: Float.self) }
        for f in 0..<frames {
            phase += 0.0000157; if phase > 6.2831853 * 100 { phase -= 6.2831853 * 100 }
            phase2 += 0.0000527; if phase2 > 6.2831853 * 100 { phase2 -= 6.2831853 * 100 }
            for i in 0..<4 {
                cricketPh[i] += 0.62 + Double(i) * 0.027; if cricketPh[i] > 6.2831853 { cricketPh[i] -= 6.2831853 }
                pulsePh[i] += 0.004 + Double(i) * 0.0003; if pulsePh[i] > 6.2831853 { pulsePh[i] -= 6.2831853 }
            }
            counter += 1
            if counter % 22050 == 0 {
                voiceTargetA = abs(white()); voiceTargetB = abs(white()); voiceTargetC = abs(white())
            }
            voiceA += 0.00005 * (voiceTargetA - voiceA)
            voiceB += 0.00007 * (voiceTargetB - voiceB)
            voiceC += 0.00009 * (voiceTargetC - voiceC)
            let slow = sin(phase), mid = sin(phase2)
            var l = sample(0, slow: slow, mid: mid)
            var r = sample(1, slow: slow, mid: mid)
            if kind == 1 {
                if !thunderRising && thunder < 0.001 && chance(1.0 / (44100.0 * 35.0)) { thunderRising = true }
                if thunderRising { thunder += 0.00002; if thunder >= 1 { thunderRising = false } }
                else { thunder *= 0.999996 }
                thunderBrown = (thunderBrown + 0.02 * white()) / 1.02
                let rumble = thunderBrown * thunder * 2.2
                l += rumble; r += rumble
            }
            // limitador suave: el ambiente nunca satura ni se dispara
            let gain = 0.5
            l = tanh(l * gain); r = tanh(r * gain)
            out0[f] = Float(l)
            if let out1 { out1[f] = Float(r) }
        }
    }
}

@MainActor
final class FocusAmbient: ObservableObject {
    static let shared = FocusAmbient()
    @Published private(set) var current: FocusSound?
    @Published var volume: Double = 0.6 { didSet { engine.mainMixerNode.outputVolume = Float(volume) } }
    private let engine = AVAudioEngine()
    private let state = FocusSoundState()
    private var node: AVAudioSourceNode?
    private func buildIfNeeded() {
        guard node == nil, let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else { return }
        let state = self.state
        let source = AVAudioSourceNode(format: format) { _, _, frames, list -> OSStatus in
            state.render(frames: Int(frames), buffers: UnsafeMutableAudioBufferListPointer(list))
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        node = source
    }
    func start(_ sound: FocusSound) {
        buildIfNeeded()
        guard node != nil else { return }
        state.kind = sound.index
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        engine.mainMixerNode.outputVolume = Float(volume)
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { return }
        }
        current = sound
    }
    func stop() {
        guard current != nil else { return }
        engine.stop()
        current = nil
    }
    func toggle(_ sound: FocusSound) { if current == sound { stop() } else { start(sound) } }
}

enum FocusPreset: String, CaseIterable, Identifiable {
    case study, work, long, custom
    var id: String { rawValue }
    var title: String {
        switch self { case .study: return "Estudio"; case .work: return "Trabajo"; case .long: return "Concentración"; case .custom: return "Libre" }
    }
    var detail: String {
        switch self { case .study: return "25 min + 5 de descanso"; case .work: return "50 min + 10 de descanso"; case .long: return "90 min + 15 de descanso"; case .custom: return "Tú eliges los minutos" }
    }
    var icon: String {
        switch self { case .study: return "book.fill"; case .work: return "briefcase.fill"; case .long: return "brain.head.profile"; case .custom: return "slider.horizontal.3" }
    }
    var focusMinutes: Int { switch self { case .study: return 25; case .work: return 50; case .long: return 90; case .custom: return 30 } }
    var breakMinutes: Int { switch self { case .study: return 5; case .work: return 10; case .long: return 15; case .custom: return 5 } }
}

@MainActor
final class FocusTimer: ObservableObject {
    static let shared = FocusTimer()
    @Published private(set) var endDate: Date?
    @Published private(set) var pausedLeft: Double?
    @Published private(set) var onBreak = false
    @Published private(set) var rounds = 0
    @Published private(set) var totalSeconds = 25.0 * 60
    private var ticker: Timer?
    @Published private(set) var now = Date()
    var isRunning: Bool { endDate != nil }
    var isActive: Bool { endDate != nil || pausedLeft != nil }
    var left: Double {
        if let pausedLeft { return pausedLeft }
        guard let endDate else { return totalSeconds }
        return max(0, endDate.timeIntervalSince(now))
    }
    var progress: Double { totalSeconds > 0 ? 1 - left / totalSeconds : 0 }
    func prepare(minutes: Int) { guard !isActive else { return }; totalSeconds = Double(max(1, minutes) * 60); now = Date() }
    func start(minutes: Int, breakMinutes: Int) {
        self.breakMinutes = breakMinutes
        onBreak = false
        begin(seconds: Double(max(1, minutes) * 60))
    }
    private var breakMinutes = 5
    private func begin(seconds: Double) {
        totalSeconds = seconds
        pausedLeft = nil
        endDate = Date().addingTimeInterval(seconds)
        now = Date()
        schedule()
        startTicker()
    }
    func pause() {
        guard let endDate else { return }
        pausedLeft = max(0, endDate.timeIntervalSinceNow)
        self.endDate = nil
        ticker?.invalidate(); ticker = nil
        cancelNotification()
    }
    func resume() {
        guard let pausedLeft else { return }
        endDate = Date().addingTimeInterval(pausedLeft)
        self.pausedLeft = nil
        now = Date()
        schedule()
        startTicker()
    }
    func reset() {
        endDate = nil; pausedLeft = nil; onBreak = false; rounds = 0
        ticker?.invalidate(); ticker = nil
        cancelNotification()
    }
    private func startTicker() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }
    private func tick() {
        now = Date()
        guard let endDate else { return }
        if endDate.timeIntervalSinceNow <= 0 {
            if onBreak {
                onBreak = false
                begin(seconds: lastFocusSeconds)
            } else {
                rounds += 1
                onBreak = true
                lastFocusSeconds = totalSeconds
                begin(seconds: Double(breakMinutes * 60))
            }
            Haptics.tap()
        }
    }
    private var lastFocusSeconds = 25.0 * 60
    func rememberFocus(seconds: Double) { lastFocusSeconds = seconds }
    private func schedule() {
        guard let endDate else { return }
        let center = UNUserNotificationCenter.current()
        // b222: en las capturas del CI (-noPrompt) nunca se pide el permiso, para no tapar la app.
        #if DEBUG && targetEnvironment(simulator)
        if !UserDefaults.standard.bool(forKey: "noPrompt") { center.requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        #else
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        #endif
        center.removePendingNotificationRequests(withIdentifiers: ["musix.only.end"])
        let content = UNMutableNotificationContent()
        content.title = onBreak ? "Descanso terminado" : "Sesión terminada"
        content.body = onBreak ? "Vuelve a la música y al enfoque." : "Buen trabajo. Toca descansar."
        content.sound = .default
        let seconds = max(1, endDate.timeIntervalSinceNow)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        center.add(UNNotificationRequest(identifier: "musix.only.end", content: content, trigger: trigger))
    }
    private func cancelNotification() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["musix.only.end"])
    }
}

struct OnlyView: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @ObservedObject private var timer = FocusTimer.shared
    @ObservedObject private var ambient = FocusAmbient.shared
    @AppStorage("onlyPreset") private var presetRaw = FocusPreset.study.rawValue
    @AppStorage("onlyCustomMinutes") private var customMinutes = 30
    @State private var showGuide = false
    @AppStorage("onlyRunShortcut") private var runShortcut = false
    @AppStorage("onlyShortcutOn") private var shortcutOn = "ONLY"
    @AppStorage("onlyShortcutOff") private var shortcutOff = "ONLY fin"
    /// alpha 3: lanza un atajo del usuario (el que enciende su Enfoque) y vuelve a MusiX al terminar.
    private func runUserShortcut(_ name: String) {
        guard runShortcut, !name.isEmpty,
              let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let back = "musix://only".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "shortcuts://x-callback-url/run-shortcut?name=\(encoded)&x-success=\(back)&x-cancel=\(back)&x-error=\(back)") else { return }
        UIApplication.shared.open(url)
    }
    private var preset: FocusPreset { FocusPreset(rawValue: presetRaw) ?? .study }
    private var minutes: Int { preset == .custom ? customMinutes : preset.focusMinutes }
    private func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
    private func openURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        UIApplication.shared.open(url)
    }
    private var focusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "moon.fill").foregroundStyle(accent)
                Text("Modo Enfoque del iPhone").font(.headline)
                Spacer()
            }
            Text("Musyx ya ha preparado sus atajos solo: «Empezar ONLY» y «Parar ONLY». Salen en la app Atajos (dentro de Musyx) y con Siri: «Empieza ONLY en Musyx».")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button { Haptics.tap(); OnlyController.start(preset: preset == .custom ? nil : preset, sound: ambient.current ?? .rain); if preset == .custom { timer.start(minutes: minutes, breakMinutes: 5) }; runUserShortcut(shortcutOn) } label: {
                    Label("Empezar ONLY", systemImage: "play.fill").frame(maxWidth: .infinity).padding(.vertical, 12)
                }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                Button { Haptics.tap(); OnlyController.stop(); runUserShortcut(shortcutOff) } label: {
                    Label("Parar", systemImage: "stop.fill").frame(maxWidth: .infinity).padding(.vertical, 12)
                }.buttonStyle(.bordered).tint(accent)
            }
            Toggle(isOn: $runShortcut) {
                Text("Encender mi Enfoque al empezar y apagarlo al parar (con tus atajos «\(shortcutOn)» y «\(shortcutOff)»)").font(.footnote)
            }.tint(accent)
            Button { showGuide.toggle() } label: {
                Label(showGuide ? "Ocultar cómo enlazarlo con un Enfoque" : "Enlazarlo con un Enfoque (una vez)", systemImage: "link")
                    .font(.footnote)
            }
            if showGuide {
                VStack(alignment: .leading, spacing: 8) {
                    Text("iOS no deja que una app encienda un Enfoque por su cuenta. Lo que sí hace Musyx es seguir al Enfoque: cuando se activa, arranca el temporizador y el sonido, y al apagarlo los para.")
                    Text("1. Ajustes > Enfoque > elige o crea uno (Estudio, Trabajo...).")
                    Text("2. Filtros de Enfoque > Añadir filtro > Musyx ONLY. Elige temporizador y sonido.")
                    Text("3. Para que el Enfoque se encienda solo, actívalo por horario o lugar en ese mismo Enfoque (sin crear atajos).")
                    Text("MÁS AUTOMÁTICO (alpha 3): crea dos atajos tuyos una sola vez y Musyx los lanza solo con Empezar y Parar.").font(.caption.weight(.semibold)).padding(.top, 4)
                    Text("A. Atajos > + > añade la acción «Establecer Enfoque» > elige tu Enfoque y «Activar». Ponle de nombre exactamente: \(shortcutOn)")
                    Text("B. Otro atajo igual, pero con «Desactivar». Nombre exactamente: \(shortcutOff)")
                    Text("C. Aquí arriba, activa el interruptor «Encender mi Enfoque al empezar…». Al pulsar Empezar ONLY, iOS abrirá Atajos un instante y volverá a Musyx con tu Enfoque encendido.")
                    Text("Limite de iOS: un atajo no se puede entregar ya hecho con un toque desde la app (iOS rechaza los atajos sin firmar), así que los dos atajos de arriba los creas tú una vez. Tampoco puede hacerse en segundo plano: la pantalla de Atajos se ve un segundo.")
                    HStack(spacing: 16) {
                        Button { openURL("shortcuts://create-shortcut") } label: { Label("Crear atajo nuevo", systemImage: "plus.circle").font(.footnote) }
                        Button { openURL("shortcuts://") } label: { Label("Abrir Atajos", systemImage: "square.stack.3d.up.fill").font(.footnote) }
                    }
                    Text("Si prefieres lo 100% automático: en Atajos > Automatización > Personal > «Abrir app» > Musyx > «Establecer Enfoque». Así el Enfoque se enciende solo cada vez que abres Musyx, sin pasar por este interruptor.")
                }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).modifier(MusixGlass(accent: accent, radius: 24))
    }
    private var timerCard: some View {
        VStack(spacing: 16) {
            Picker("Tipo", selection: $presetRaw) {
                ForEach(FocusPreset.allCases) { p in Text(p.title).tag(p.rawValue) }
            }.pickerStyle(.segmented).disabled(timer.isActive)
                .onChange(of: presetRaw) { _, _ in timer.prepare(minutes: minutes) }
            ZStack {
                Circle().stroke(Color.white.opacity(0.1), lineWidth: 12)
                Circle().trim(from: 0, to: timer.progress).stroke(accent, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90)).animation(.easeInOut(duration: 0.4), value: timer.progress)
                VStack(spacing: 4) {
                    Text(clock(timer.left)).font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit()
                    Text(timer.onBreak ? "Descanso" : (timer.isActive ? "Enfoque" : preset.title)).font(.subheadline).foregroundStyle(.secondary)
                    if timer.rounds > 0 { Text("\(timer.rounds) rondas hechas").font(.caption).foregroundStyle(accent) }
                }
            }.frame(width: 240, height: 240).padding(.vertical, 6)
            if preset == .custom && !timer.isActive {
                Stepper("Minutos: \(customMinutes)", value: $customMinutes, in: 5...180, step: 5)
                    .onChange(of: customMinutes) { _, _ in timer.prepare(minutes: minutes) }
            } else if !timer.isActive {
                Text(preset.detail).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button {
                    Haptics.tap()
                    if timer.isRunning { timer.pause() }
                    else if timer.isActive { timer.resume() }
                    else { timer.rememberFocus(seconds: Double(minutes * 60)); timer.start(minutes: minutes, breakMinutes: preset == .custom ? 5 : preset.breakMinutes) }
                } label: {
                    Label(timer.isRunning ? "Pausar" : (timer.isActive ? "Seguir" : "Empezar"), systemImage: timer.isRunning ? "pause.fill" : "play.fill")
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                if timer.isActive {
                    Button { Haptics.tap(); timer.reset(); timer.prepare(minutes: minutes) } label: {
                        Image(systemName: "arrow.counterclockwise").padding(.vertical, 12).padding(.horizontal, 16)
                    }.buttonStyle(.bordered).tint(accent)
                }
            }
        }.padding(16).modifier(MusixGlass(accent: accent, radius: 24))
    }
    private var soundsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "waveform").foregroundStyle(accent)
                Text("Sonidos ambiente").font(.headline)
                Spacer()
                if ambient.current != nil {
                    Button("Parar") { Haptics.tap(); ambient.stop() }.font(.subheadline).tint(accent)
                }
            }
            LazyVGrid(columns: IOSOnMac.columns(nil, minimum: 200), spacing: 10) {
                ForEach(FocusSound.allCases) { sound in
                    let on = ambient.current == sound
                    Button { Haptics.select(); ambient.toggle(sound) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: sound.icon).frame(width: 22)
                            Text(sound.title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 12).padding(.horizontal, 12)
                        .foregroundStyle(on ? Color.black : Color.primary)
                        .background(on ? accent : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    }.buttonStyle(MusixPressStyle())
                }
            }
            HStack {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: $ambient.volume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            }.tint(accent)
            Text("Suenan a la vez que tu música. Baja el volumen del ambiente si quieres oír más la canción.").font(.caption).foregroundStyle(.secondary)
        }.padding(16).modifier(MusixGlass(accent: accent, radius: 24))
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                focusCard
                timerCard
                soundsCard
            }.padding(16)
        }
        .background(Color.black).navigationTitle("ONLY").tint(accent)
        .onAppear { if !timer.isActive { timer.prepare(minutes: minutes) } }
    }
}
