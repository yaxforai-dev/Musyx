import Foundation
import SwiftUI
import Combine
import AVFoundation

enum MixStyle: String, Codable, CaseIterable, Identifiable {
    case auto, crossfade, fade, rise, bass, filter, cut, echo, backspin, drop, wash, silence, hardCut
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return L("Auto")
        case .crossfade: return "Crossfade"
        case .fade: return "Fade"
        case .rise: return "Rise"
        case .cut: return L("Corte al ritmo")
        case .echo: return L("Eco")
        case .backspin: return L("Freno de disco")
        case .drop: return L("Cambio brusco (drop)")
        case .wash: return L("Nube de reverb")
        case .bass: return L("Cambio de graves")
        case .filter: return L("Filtro")
        case .silence: return L("Silencio")
        case .hardCut: return L("Corte seco")
        }
    }
    var icon: String {
        switch self {
        case .auto: return "wand.and.stars"
        case .crossfade: return "arrow.left.arrow.right"
        case .fade: return "waveform.path"
        case .rise: return "chart.line.uptrend.xyaxis"
        case .bass: return "speaker.wave.3.fill"
        case .filter: return "slider.horizontal.3"
        case .cut: return "scissors"
        case .echo: return "dot.radiowaves.left.and.right"
        case .backspin: return "opticaldisc"
        case .drop: return "arrow.down.to.line"
        case .wash: return "cloud.fill"
        case .silence: return "speaker.slash.fill"
        case .hardCut: return "bolt.horizontal.fill"
        }
    }
    static func symbol(for title: String) -> String { allCases.first { $0.title == title }?.icon ?? "waveform" }
    var detail: String {
        switch self {
        case .auto: return L("Elige el estilo y la duración según el BPM y la tonalidad aproximados de cada pareja de canciones.")
        case .crossfade: return L("Crossfade normal: una baja mientras la otra sube a la vez, con volumen constante.")
        case .fade: return L("Fundido clásico: una baja mientras la otra sube.")
        case .cut: return L("Corte casi directo de 1 o 2 segundos: un eco corto al salir y la siguiente entra rápido sin salto de volumen.")
        case .echo: return L("Eco real: la que sale se convierte en repeticiones al ritmo de su tempo que se van apagando, y entra la siguiente.")
        case .backspin: return L("Freno de disco real: la que sale baja de velocidad y de tono hasta pararse, y la siguiente entra de golpe sin hueco.")
        case .drop: return L("Se quitan los graves de la que sale con un eco, y a mitad la siguiente cae con todos sus graves.")
        case .wash: return L("La que sale se disuelve en una nube de reverb mientras la siguiente se abre poco a poco, de apagada a nítida.")
        case .rise: return L("La siguiente canción va creciendo despacio mientras se le abren los agudos, y entra con fuerza al final.")
        case .bass: return L("Los graves de una canción se quitan y entran los de la otra, para que no choquen.")
        case .filter: return L("La que sale se va apagando (menos agudos) con un toque de eco y la que entra se va abriendo.")
        case .silence: return L("Pausa breve entre canciones: la que sale baja rápido, hay un momento de silencio y la siguiente entra de golpe.")
        case .hardCut: return L("Corte instantáneo: la que sale se detiene y la siguiente entra en el mismo momento, sin fundido.")
        }
    }
}

struct MixOverride: Codable, Equatable {
    var style: MixStyle = .auto
    var seconds: Double = 0
    /// 2.7.2: the mix point marked with the handle in the Mixes editor, in seconds before the end of the
    /// leaving song. nil = automatic (the engine picks it, snapped to an 8-bar phrase line when it can).
    var startFromEnd: Double? = nil
}

/// 2.7.0 MIX Playlist ("Mixes"): the custom sound of ONE transition, edited in the Mixes screen of a playlist.
/// The EQ moves the song that is LEAVING, with a bell curve over the transition (nothing at the ends, full in the middle).
struct MixShape: Codable, Equatable {
    /// dB, -12...+12.
    var bass: Double = 0
    var mid: Double = 0
    var treble: Double = 0
    /// Volume of the incoming song, 0.5...1.5 (1 = normal).
    var level: Double = 1
}

struct MixPlan {
    var style: MixStyle
    var seconds: Double
}

struct MixInfo: Codable, Equatable, Sendable {
    var bpm: Double
    var key: String
}

/// Approximate tempo and key from a short middle section of a local file. Not studio-grade: label it as approximate.
enum MixAnalyzer {
    static let noteNames = ["Do", "Do#", "Re", "Re#", "Mi", "Fa", "Fa#", "Sol", "Sol#", "La", "La#", "Si"]
    static let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    static func analyze(url: URL) -> MixInfo? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate > 0, file.length > Int64(rate * 8) else { return nil }
        let wanted = Int64(min(Double(file.length), rate * 40))
        let startFrame = max(0, (file.length - wanted) / 2)
        file.framePosition = startFrame
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(wanted)) else { return nil }
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(wanted)) } catch { return nil }
        guard let channels = buffer.floatChannelData else { return nil }
        let count = Int(buffer.frameLength)
        let channelCount = max(1, Int(format.channelCount))
        let factor = max(1, Int((rate / 11025).rounded()))
        let total = count / factor
        guard total > 16384 else { return nil }
        let newRate = rate / Double(factor)
        var mono = [Float](repeating: 0, count: total)
        for index in 0..<total {
            var sum: Float = 0
            for offset in 0..<factor {
                let position = index * factor + offset
                for channel in 0..<channelCount { sum += channels[channel][position] }
            }
            mono[index] = sum / Float(factor * channelCount)
        }
        guard let bpm = tempo(mono, rate: newRate), let key = keyName(mono, rate: newRate) else { return nil }
        return MixInfo(bpm: bpm, key: key)
    }

    private static func tempo(_ mono: [Float], rate: Double) -> Double? {
        let hop = max(1, Int(rate / 200))
        let blocks = mono.count / hop
        guard blocks > 400 else { return nil }
        var envelope = [Double](repeating: 0, count: blocks)
        for block in 0..<blocks {
            var sum = 0.0
            for offset in 0..<hop { sum += Double(abs(mono[block * hop + offset])) }
            envelope[block] = sum / Double(hop)
        }
        var onset = [Double](repeating: 0, count: blocks)
        for block in 1..<blocks { onset[block] = max(0, envelope[block] - envelope[block - 1]) }
        let framesPerSecond = rate / Double(hop)
        let minLag = Int(framesPerSecond * 60 / 180)
        let maxLag = Int(framesPerSecond * 60 / 70)
        guard maxLag > minLag, blocks > maxLag * 2 else { return nil }
        var bestLag = 0
        var bestScore = 0.0
        for lag in minLag...maxLag {
            var score = 0.0
            for block in lag..<blocks { score += onset[block] * onset[block - lag] }
            score /= Double(blocks - lag)
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        guard bestLag > 0, bestScore > 0 else { return nil }
        return (framesPerSecond * 60 / Double(bestLag)).rounded()
    }

    private static func keyName(_ mono: [Float], rate: Double) -> String? {
        let window = 8192
        guard mono.count > window * 2 else { return nil }
        var chroma = [Double](repeating: 0, count: 12)
        var start = 0
        var windows = 0
        while start + window <= mono.count && windows < 40 {
            for midi in 48...83 {
                let frequency = 440.0 * pow(2.0, Double(midi - 69) / 12.0)
                let omega = 2.0 * Double.pi * frequency / rate
                let coefficient = 2.0 * cos(omega)
                var s1 = 0.0
                var s2 = 0.0
                for index in 0..<window {
                    let s = Double(mono[start + index]) + coefficient * s1 - s2
                    s2 = s1
                    s1 = s
                }
                let power = s1 * s1 + s2 * s2 - coefficient * s1 * s2
                chroma[midi % 12] += max(0, power).squareRoot()
            }
            start += 11025
            windows += 1
        }
        var bestScore = -2.0
        var bestName = ""
        for tonic in 0..<12 {
            for isMajor in [true, false] {
                let profile = isMajor ? major : minor
                var rotated = [Double](repeating: 0, count: 12)
                for index in 0..<12 { rotated[index] = profile[(index - tonic + 12) % 12] }
                let score = correlation(chroma, rotated)
                if score > bestScore {
                    bestScore = score
                    bestName = noteNames[tonic] + (isMajor ? L(" mayor") : L(" menor"))
                }
            }
        }
        return bestName.isEmpty ? nil : bestName
    }

    private static func correlation(_ x: [Double], _ y: [Double]) -> Double {
        let n = Double(x.count)
        let meanX = x.reduce(0, +) / n
        let meanY = y.reduce(0, +) / n
        var num = 0.0
        var dx = 0.0
        var dy = 0.0
        for index in 0..<x.count {
            let a = x[index] - meanX
            let b = y[index] - meanY
            num += a * b
            dx += a * a
            dy += b * b
        }
        let denominator = (dx * dy).squareRoot()
        return denominator > 0 ? num / denominator : 0
    }
}

@MainActor
final class MixAnalysis: ObservableObject {
    static let shared = MixAnalysis()
    @Published private(set) var info: [UUID: MixInfo] = [:]
    @Published private(set) var running = 0
    private var requested: Set<UUID> = []
    var lastAutoStyle: MixStyle?
    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Musix", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("mix-analysis.json")
        if let raw = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([UUID: MixInfo].self, from: raw) {
            info = saved
        }
    }

    func ensure(_ song: Song, url: URL?) {
        guard let url = url, info[song.id] == nil, !requested.contains(song.id) else { return }
        requested.insert(song.id)
        running += 1
        let id = song.id
        Task { @MainActor in
            let result = await Task.detached(priority: .utility) { MixAnalyzer.analyze(url: url) }.value
            self.running -= 1
            if let result = result {
                self.info[id] = result
                self.save()
            }
        }
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(info) {
            try? raw.write(to: fileURL, options: .atomic)
        }
    }

    /// BPM can be read at half or double speed, so compare the closest of the three.
    private func bpmGap(_ first: Double, _ second: Double) -> Double {
        var gap = abs(first - second)
        gap = min(gap, abs(first * 2 - second))
        gap = min(gap, abs(first - second * 2))
        return gap
    }

    func autoPlan(from: UUID, to: UUID, fallbackSeconds: Double) -> MixPlan {
        // The same pair always gets the same pick, but different pairs get different styles.
        let seed = (from.uuidString + to.uuidString).unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF }
                // Never the same style twice in a row, so Auto is audibly varied.
        func choose(_ styles: [MixStyle]) -> MixStyle {
            var index = seed % styles.count
            if styles[index] == lastAutoStyle { index = (index + 1) % styles.count }
            return styles[index]
        }
        guard let a = info[from], let b = info[to] else {
            let style = choose([.echo, .wash, .filter, .cut, .backspin])
            return MixPlan(style: style, seconds: Self.seconds(for: style, fallback: fallbackSeconds))
        }
        let gap = bpmGap(a.bpm, b.bpm)
        // 2.7.0 beta 4: long bass blends (bass swap, drop) only when the two keys get along; on a clash they sound muddy.
        let keyOK = MixKeys.compatible(a.key, b.key)
        let style: MixStyle
        if gap <= 6 { style = keyOK ? choose(a.key == b.key ? [.bass, .drop, .echo, .wash, .filter] : [.bass, .drop, .echo, .wash, .filter, .cut]) : choose([.echo, .wash, .filter, .cut]) }
        else if gap <= 15 { style = choose([.filter, .wash, .echo, .backspin, .cut]) }
        else { style = choose([.cut, .backspin, .echo, .wash]) }
        return MixPlan(style: style, seconds: Self.seconds(for: style, fallback: fallbackSeconds))
    }
    static func seconds(for style: MixStyle, fallback: Double) -> Double {
        switch style {
        case .cut: return 2
        case .backspin: return 5
        case .filter: return 6
        case .wash: return 9
        case .echo: return 8
        case .fade, .drop, .crossfade: return 8
        case .bass: return 10
        case .rise: return 8
        case .silence: return 4
        case .hardCut: return 1.5
        case .auto: return fallback
        }
    }
}

struct MixView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var analysis: MixAnalysis
    @ObservedObject var visual = MixVisual.shared
    let accent: Color

    private var pairs: [(from: Song, to: Song)] {
        let queue = library.playbackQueue.filter { $0.onlineTrack == nil }
        var out: [(from: Song, to: Song)] = []
        if queue.count >= 2 {
            for index in 0..<(min(queue.count, 16) - 1) {
                out.append((from: queue[index], to: queue[index + 1]))
            }
        }
        return out
    }

    private func label(_ song: Song) -> String {
        guard let item = analysis.info[song.id] else { return song.displayTitle }
        // 2.7.0: the Camelot code first (8A, 8B...), the long key name stays in the detail screens.
        return song.displayTitle + " · ~" + String(Int(item.bpm)) + " BPM · " + (MixCamelot.code(for: item.key) ?? item.key)
    }

    var body: some View {
        List {
            Section {
                Toggle("Mix", isOn: $library.mixEnabled).listRowBackground(Color(white: 0.11))
                Text("Mix enlaza las canciones de tu lista con transiciones. Funciona con las canciones guardadas en el iPhone; las de Streaming se reproducen sin mezcla.")
                    .font(.caption).foregroundStyle(.secondary).listRowBackground(Color.black)
            }
            if library.mixEnabled {
                Section("Ahora mismo") {
                    Group {
                        if library.isFading {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(L("Mezclando: ") + library.currentFadeTitle, systemImage: MixStyle.symbol(for: library.currentFadeTitle)).font(.headline).foregroundStyle(accent)
                                // b204: la barra lee el reloj suave (sin publicar ticks al resto de la app).
                                TimelineView(.periodic(from: .now, by: 0.1)) { context in
                                    ProgressView(value: min(1, max(0, visual.live(at: context.date))))
                                }
                                Text(L("Dura ") + String(Int(library.currentFadeSeconds)) + " s").font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Sin transición en curso. Verás aquí el efecto cuando una canción se enlace con la siguiente.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.listRowBackground(Color(white: 0.11))
                Section("Intensidad de los efectos") {
                    Picker("Intensidad", selection: $library.mixIntensity) {
                        Text("Mínima").tag(0.25)
                        Text("Suave").tag(0.5)
                        Text("Normal").tag(1.0)
                        Text("Fuerte").tag(1.6)
                    }.pickerStyle(.segmented).listRowBackground(Color(white: 0.11))
                    Toggle("Limitador de volumen", isOn: $library.mixLimiter).listRowBackground(Color(white: 0.11))
                    if library.mixLimiter {
                        Picker("Refuerzo máximo de graves y agudos", selection: $library.mixBoostCap) {
                            Text("Nada").tag(0.0)
                            Text("Poco").tag(2.0)
                            Text("Normal").tag(4.0)
                            Text("Mucho").tag(8.0)
                        }.pickerStyle(.segmented).listRowBackground(Color(white: 0.11))
                        Text("Evita que algún efecto suba el volumen o sature durante la transición. Con «Nada» los efectos solo quitan, nunca refuerzan.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
                    }
                    Text("Cuánto se notan los filtros, ecos y reverb de cada transición.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
                    Button { library.previewMixTransition() } label: {
                        Label("Probar transición ahora", systemImage: "play.circle")
                    }.foregroundStyle(accent).listRowBackground(Color(white: 0.11))
                    Text("Salta a los últimos segundos de la canción que suena para que oigas el cambio a la siguiente.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
                }
                Section("Estilo de transición") {
                    ForEach(MixStyle.allCases) { style in
                        Button {
                            library.mixStyle = style
                        } label: {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Label(style.title, systemImage: style.icon).foregroundStyle(.primary).font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    Text(style.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                if library.mixStyle == style { Image(systemName: "checkmark").foregroundStyle(accent) }
                            }
                        }.listRowBackground(Color(white: 0.11))
                    }
                }
                Section("Duración de la transición") {
                    Toggle("Automática", isOn: $library.mixSecondsAuto).listRowBackground(Color(white: 0.11))
                    if library.mixSecondsAuto {
                        Text("Cada estilo elige su duración (de 2 a 10 s según el efecto).").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
                    } else {
                        VStack(alignment: .leading) {
                            Text("Duración: \(Int(library.mixSeconds)) s")
                            Slider(value: $library.mixSeconds, in: 3...20, step: 1)
                            Text("De 3 a 20 segundos para todas las transiciones. Una transición suelta que cambies en «Próximas transiciones» tiene prioridad. Si la canción es corta se limita a la mitad.").font(.caption).foregroundStyle(.secondary)
                        }.listRowBackground(Color(white: 0.11))
                    }
                }
                Section("Canción actual") {
                    if let song = library.currentSong, let item = analysis.info[song.id] {
                        Text("BPM ≈ \(Int(item.bpm)) · Tonalidad ≈ \(MixCamelot.label(item.key))")
                    } else {
                        Text("Sin datos todavía").foregroundStyle(.secondary)
                    }
                    Text("BPM y tonalidad son aproximados: se calculan en el iPhone con un trozo de cada archivo y pueden fallar.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button {
                        library.analyzeAllForMix()
                    } label: {
                        Label(analysis.running > 0 ? L("Analizando...") : L("Analizar mi biblioteca"), systemImage: "waveform.badge.magnifyingglass")
                    }
                    .foregroundStyle(accent)
                    .disabled(analysis.running > 0)
                }.listRowBackground(Color(white: 0.11))
                Section("Próximas transiciones") {
                    if pairs.isEmpty {
                        Text("Reproduce una lista para ver aquí las transiciones.").foregroundStyle(.secondary)
                            .listRowBackground(Color(white: 0.11))
                    }
                    ForEach(Array(pairs.enumerated()), id: \.offset) { pair in
                        let from = pair.element.from
                        let to = pair.element.to
                        let current = library.mixOverride(from: from.id, to: to.id)
                        Menu {
                            Section("Estilo") {
                                ForEach(MixStyle.allCases) { style in
                                    Button(style.title) { library.setMixOverride(from: from.id, to: to.id, style: style, seconds: nil) }
                                }
                            }
                            Section("Duración") {
                                Button("Automática") { library.setMixOverride(from: from.id, to: to.id, style: nil, seconds: 0) }
                                ForEach([3, 5, 8, 10, 12, 15, 20], id: \.self) { value in
                                    Button("\(value) s") { library.setMixOverride(from: from.id, to: to.id, style: nil, seconds: Double(value)) }
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(label(from)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                HStack {
                                    Image(systemName: "arrow.down")
                                    Image(systemName: (current?.style ?? .auto).icon); Text((current?.style ?? .auto).title)
                                    if let seconds = current?.seconds, seconds > 0 { Text("· \(Int(seconds)) s") }
                                }.font(.subheadline).foregroundStyle(accent)
                                Text(label(to)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.listRowBackground(Color(white: 0.11))
                    }
                    if !pairs.isEmpty {
                        Button("Quitar cambios por transición", role: .destructive) { library.clearMixOverrides(); library.clearMixShapes() }
                            .listRowBackground(Color(white: 0.11))
                    }
                }
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Color.black)
        .navigationTitle("Mix").tint(accent)
    }
}

// MARK: - Transition math shared by engine and editor (2.7.2)
/// ONE instant of a transition (progress 0...1): volume, EQ and effects of the leaving (out) and
/// incoming (in) songs. MusicLibrary.applyVolumes (the audio engine) and the Mixes editor both use
/// THIS function, so the curves drawn in the editor are exactly what plays.
struct MixFrame {
    var outG = 1.0, inG = 0.0
    var outLow = 0.0, outMid = 0.0, outHigh = 0.0
    var inLow = 0.0, inHigh = 0.0
    var outRate = 1.0, outDelay = 0.0, outReverb = 0.0
}
enum MixTransitionFrames {
    static func at(_ style: MixStyle, _ p: Double, length: Double) -> MixFrame {
        var f = MixFrame()
        // Default (crossfade / Blend): constant-power crossfade.
        f.outG = cos(p * .pi / 2); f.inG = sin(p * .pi / 2)
        switch style {
        case .fade:
            f.outG = 1 - p; f.inG = p
        case .cut:
            // Short and rhythmic: the old song throws one echo while the next enters in the middle, with no jump in volume.
            let s = mixSmooth(p, 0.35, 0.65)
            f.outG = cos(s * .pi / 2); f.inG = sin(s * .pi / 2)
            f.outDelay = 55 * mixSmooth(p, 0.22, 0.45); f.outHigh = -14 * mixSmooth(p, 0.3, 0.6)
        case .echo:
            // The old song turns into repeating echoes (real delay, in time with its tempo) that fade away while the next one comes in.
            f.outG = pow(1 - mixSmooth(p, 0.25, 0.97), 1.4)
            f.inG = pow(sin(min(1, p * 1.1) * .pi / 2), 1.5)
            f.outDelay = 70 * mixSmooth(p, 0.04, 0.28); f.outHigh = -26 * mixSmooth(p, 0.1, 0.8); f.outLow = -10 * p
        case .wash:
            // The old song dissolves into a big reverb cloud while the next one opens up from muffled to clear.
            f.outG = pow(1 - mixSmooth(p, 0.35, 1.0), 1.3)
            f.inG = sin(mixSmooth(p, 0.28, 0.9) * .pi / 2)
            f.outReverb = 80 * mixSmooth(p, 0.0, 0.45); f.outHigh = -18 * mixSmooth(p, 0.1, 0.7)
            f.inHigh = -26 * (1 - mixSmooth(p, 0.3, 0.85))
        case .backspin:
            // A real turntable brake: speed and pitch fall on the old song while it fades; the next one hits at about 55%.
            f.outRate = 1 - 0.75 * mixSmooth(p, 0.04, 0.62)
            f.outG = pow(max(0, 1 - p / 0.66), 1.5)
            f.inG = mixSmooth(p, 0.42, 0.72)
            f.outHigh = -30 * mixSmooth(p, 0.0, 0.4); f.outLow = 6 * min(1, p * 2)
            f.outReverb = 35 * mixSmooth(p, 0.3, 0.6)
        case .drop:
            // Bass out on the old song with an echo throw, then the next one lands with its full bass at the drop.
            f.outG = cos(mixSmooth(p, 0.30, 0.60) * .pi / 2)
            f.inG = sin(mixSmooth(p, 0.42, 0.58) * .pi / 2)
            f.outLow = -40 * min(1, p / 0.45); f.outHigh = -12 * min(1, p / 0.45)
            f.inLow = -40 + 46 * mixSmooth(p, 0.42, 0.58)
            f.outDelay = 50 * mixSmooth(p, 0.28, 0.4) * (1 - mixSmooth(p, 0.55, 0.8))
        case .rise:
            // The next song grows slowly while its brightness opens up; the old one drifts into a light reverb.
            f.outG = cos(min(1, p * 1.3) * .pi / 2)
            f.inG = pow(sin(p * .pi / 2), 2)
            f.inHigh = -30 * (1 - mixSmooth(p, 0.0, 0.85))
            f.outReverb = 30 * mixSmooth(p, 0.2, 0.7)
        case .bass:
            let swap = min(1, max(0, (p - 0.3) / 0.4))
            f.outLow = -30 * swap; f.inLow = -30 * (1 - swap)
        case .filter:
            f.outLow = -8 * p; f.outHigh = -45 * min(1, p * 1.6); f.inHigh = -45 * max(0, 1 - p * 1.6)
            f.outDelay = 25 * mixSmooth(p, 0.3, 0.6)
        case .silence:
            // The old song falls fast, a moment of real silence, and the next one enters from zero.
            f.outG = cos(mixSmooth(p, 0.02, 0.42) * .pi / 2)
            f.inG = sin(mixSmooth(p, 0.58, 0.98) * .pi / 2)
        case .hardCut:
            // Instant swap in the middle, with a very small cross zone so there is no click.
            let swap = mixSmooth(p, 0.48, 0.52)
            f.outG = 1 - swap; f.inG = swap
        default: break
        }
        return f
    }
}

// MARK: - MIX Playlist · Mixes (2.7.0, redesigned 2.7.1)
// The Spotify-style mix editor of ONE playlist: BPM and a colored Camelot badge per song, an "Auto"
// transition row between each pair, and a transition editor with two waveforms, a bar-length pill,
// Volumen/EQ/Efecto tabs and the Auto/Fade/Rise/Blend presets. Everything is local: the
// approximations come from MixAnalyzer / MixBeatAnalyzer.

/// 2.7.1: downsampled loudness outline of a local song, for the waveforms of the transition editor.
/// Read once per song and cached; a deterministic wave stands in for files that cannot be read.
/// 2.7.2: the wave is the part that really mixes - the END of the leaving song or the START of the
/// incoming one (2.7.1 showed a chunk from the middle, which was not what actually blends).
enum MixWaveform {
    enum Edge { case tail, head }
    private static var cache: [String: [Float]] = [:]
    static func bars(id: UUID, url: URL?, count: Int = 72, edge: Edge = .tail, window: Double = 20) -> [Float] {
        let key = id.uuidString + "-\(count)-\(edge)-\(Int(window))"
        if let hit = cache[key], hit.count == count { return hit }
        let result = read(url: url, count: count, edge: edge, window: window) ?? placeholder(id, count: count)
        cache[key] = result
        return result
    }
    private static func read(url: URL?, count: Int, edge: Edge, window: Double) -> [Float]? {
        guard let url, let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate > 0, file.length > Int64(rate * 4) else { return nil }
        let wanted = Int64(min(Double(file.length), rate * window))
        file.framePosition = edge == .tail ? max(0, file.length - wanted) : 0
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(wanted)) else { return nil }
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(wanted)) } catch { return nil }
        guard let channels = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let channelCount = max(1, Int(format.channelCount))
        let bucket = max(1, frames / count)
        let strideBy = max(1, bucket / 40)
        var bars = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let start = index * bucket
            let end = min(frames, start + bucket)
            guard start < end else { break }
            var sum: Float = 0
            var n = 0
            var frame = start
            while frame < end {
                for channel in 0..<channelCount { sum += abs(channels[channel][frame]) }
                n += channelCount
                frame += strideBy
            }
            bars[index] = n > 0 ? sum / Float(n) : 0
        }
        guard let peak = bars.max(), peak > 0 else { return nil }
        return bars.map { min(1, $0 / peak) }
    }
    /// Deterministic wave for a song with no readable file: the same shape every time.
    private static func placeholder(_ id: UUID, count: Int) -> [Float] {
        var seed = id.hashValue & 0x7fffffff
        return (0..<count).map { _ in
            seed = (seed &* 1103515245 &+ 12345) & 0x7fffffff
            return 0.25 + 0.75 * Float(seed % 1000) / 1000
        }
    }
}

/// 2.7.1: the colored Camelot chip of the Spotify mix editor ("10A" on a colored rounded square).
struct CamelotBadge: View {
    let code: String
    var body: some View {
        Text(code)
            .font(.caption2.bold().monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(MixCamelot.color(for: code), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// 2.7.1: one song row of the mix list / transition editor: cover, title, artist, and on the right
/// the approximate BPM, the colored Camelot badge and the duration, like Spotify's mix editor.
struct MixSongInfoRow: View {
    let song: Song
    let info: MixInfo?
    let image: UIImage?
    let accent: Color
    var body: some View {
        HStack(spacing: 12) {
            CoverView(image: image, size: 48, accent: accent)
            VStack(alignment: .leading, spacing: 3) {
                explicitTitle(song).font(.subheadline.bold()).foregroundStyle(.primary).lineLimit(1)
                Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if song.onlineTrack != nil {
                Text("Streaming").font(.caption2.bold()).foregroundStyle(.secondary)
            } else if let info {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(String(Int(info.bpm)) + " bpm").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        if let code = MixCamelot.code(for: info.key) { CamelotBadge(code: code) }
                        if let seconds = song.seconds {
                            Text(MixSongInfoRow.clock(seconds)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Text("...").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// 2.7.1: a waveform strip drawn from the loudness bars of MixWaveform. Bars outside the mixed
/// region (after `dimFrom` or before `dimUntil`, as a fraction) are drawn faint.
struct MixWaveView: View {
    let bars: [Float]
    var tint: Color
    var dimFrom: CGFloat? = nil
    var dimUntil: CGFloat? = nil
    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 2) {
                ForEach(Array(bars.enumerated()), id: \.offset) { item in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color(at: item.offset))
                        .frame(width: barWidth(in: geo.size), height: max(2.5, CGFloat(item.element) * geo.size.height * 0.92))
                }
            }.frame(width: geo.size.width, height: geo.size.height)
        }
    }
    private func barWidth(in size: CGSize) -> CGFloat {
        let n = CGFloat(max(1, bars.count))
        return max(1, (size.width - (n - 1) * 2) / n)
    }
    private func color(at index: Int) -> Color {
        let fraction = CGFloat(index) / CGFloat(max(1, bars.count - 1))
        if let dimFrom, fraction > dimFrom { return tint.opacity(0.22) }
        if let dimUntil, fraction < dimUntil { return tint.opacity(0.22) }
        return tint
    }
}

/// 2.7.2: the REAL gain curve of the chosen style, sampled from MixTransitionFrames (the same math the
/// audio engine runs), drawn over the exact region where the transition happens. What you see is what plays.
struct MixGainCurve: View {
    enum Side { case out, `in` }
    let style: MixStyle
    let side: Side
    /// Volume trim of the incoming song (the editor's Volumen slider). Only used for side .in.
    var level: Double = 1
    /// Fractions of the card width where the transition lives.
    let startFraction: CGFloat
    let fadeFraction: CGFloat
    var color: Color = .white
    var dashed = false
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let w = geo.size.width, h = geo.size.height
                for i in 0...40 {
                    let p = Double(i) / 40
                    let f = MixTransitionFrames.at(style, p, length: 4)
                    var v = side == .out ? f.outG : min(1.2, f.inG * level)
                    v = min(1.05, max(0, v))
                    let base = side == .out ? startFraction : 0
                    let x = (base + CGFloat(p) * fadeFraction) * w
                    let y = h * (1 - 0.9 * CGFloat(v))
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: dashed ? [6, 4] : []))
        }.allowsHitTesting(false)
    }
}

/// 2.7.2: the REAL EQ of the editor: the three bands of the leaving song, each with its bell curve
/// (nothing at the ends, full dB in the middle), exactly as the engine applies them.
struct MixEQCurve: View {
    let bass: Double
    let mid: Double
    let treble: Double
    let startFraction: CGFloat
    let fadeFraction: CGFloat
    private func path(for dB: Double, in size: CGSize) -> Path {
        Path { path in
            let w = size.width, h = size.height
            for i in 0...40 {
                let p = Double(i) / 40
                let bell = sin(p * .pi)
                let x = (startFraction + CGFloat(p) * fadeFraction) * w
                let y = h * 0.5 - CGFloat(dB / 12) * bell * h * 0.38
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
        }
    }
    var body: some View {
        GeometryReader { geo in
            ZStack {
                path(for: bass, in: geo.size).stroke(Color.orange, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                path(for: mid, in: geo.size).stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                path(for: treble, in: geo.size).stroke(Color.cyan, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }.allowsHitTesting(false)
    }
}

/// 2.7.2: the REAL effect envelope of the chosen style over the outgoing song (echo/reverb amount),
/// sampled from MixTransitionFrames.
struct MixEffectCurve: View {
    let style: MixStyle
    let startFraction: CGFloat
    let fadeFraction: CGFloat
    var color: Color
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let w = geo.size.width, h = geo.size.height
                for i in 0...40 {
                    let p = Double(i) / 40
                    let f = MixTransitionFrames.at(style, p, length: 4)
                    let v = min(1, max(0, (f.outDelay + f.outReverb) / 100))
                    let x = (startFraction + CGFloat(p) * fadeFraction) * w
                    let y = h * (1 - 0.9 * CGFloat(v))
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [6, 4]))
        }.allowsHitTesting(false)
    }
}

/// 2.7.2: the REAL filter opening of the incoming song (its high shelf, from closed to open).
struct MixFilterCurve: View {
    let style: MixStyle
    let fadeFraction: CGFloat
    var color: Color
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let w = geo.size.width, h = geo.size.height
                for i in 0...40 {
                    let p = Double(i) / 40
                    let f = MixTransitionFrames.at(style, p, length: 4)
                    let v = min(1, max(0, 1 + f.inHigh / 48))
                    let x = CGFloat(p) * fadeFraction * w
                    let y = h * (1 - 0.9 * CGFloat(v))
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [6, 4]))
        }.allowsHitTesting(false)
    }
}

struct PlaylistMixScreen: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var analysis: MixAnalysis
    let playlistID: UUID
    let accent: Color
    @State private var editing: MixPair?
    /// 2.7.8: modo "Ordenar" para reordenar la lista desde Mixes, como en el editor de mezclas de Spotify.
    @State private var editMode: EditMode = .inactive
    /// 2.8.0: true mientras "Ordenar por BPM y tono" espera a que terminen los análisis.
    @State private var sortingByBPM = false
    /// 2.7.4: the first time Mixes opens, a short tutorial explains how it works.
    @AppStorage("mixesTutorialSeen") private var tutorialSeen = false
    @State private var showTutorial = false

    /// The green of the transition icons, like Spotify's mix editor.
    static let mixGreen = Color(red: 0.11, green: 0.73, blue: 0.33)

    private var playlist: Playlist? { library.playlists.first(where: { $0.id == playlistID }) }
    private var songs: [Song] { playlist?.songIDs.compactMap { library.song(withID: $0) } ?? [] }

    var body: some View {
        List {
            if editMode == .active {
                reorderRows
            } else {
            Button { library.playListWithMix(songs) } label: {
                Label("Reproducir con Mix", systemImage: "play.fill")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Color(white: 0.13), in: Capsule())
                    .foregroundStyle(accent)
            }.buttonStyle(MusixPressStyle())
                .disabled(songs.filter { $0.onlineTrack == nil }.count < 2)
                .listRowBackground(Color.black).listRowSeparator(.hidden)
            // 2.8.0: ordena la lista para que las transiciones suenen bien (BPM cercanos y tonos que casan).
            Button { sortByBPMAndKey() } label: {
                Label(sortingByBPM ? L("Analizando y ordenando…") : L("Ordenar por BPM y tono"), systemImage: "arrow.up.arrow.down")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Color(white: 0.13), in: Capsule())
                    .foregroundStyle(accent)
            }.buttonStyle(MusixPressStyle())
                .disabled(songs.filter { $0.onlineTrack == nil }.count < 2 || sortingByBPM)
                .listRowBackground(Color.black).listRowSeparator(.hidden)
            Toggle("Mix", isOn: $library.mixEnabled).tint(accent)
                .listRowBackground(Color.black).listRowSeparator(.hidden)
            Text("Mix enlaza las canciones de esta lista con transiciones, como en Spotify: la nueva entra al empezar un bloque de 8 compases cuando se detecta el compás, y cada pareja lleva el estilo que elijas abajo. Solo canciones guardadas en el iPhone; las de Streaming suenan sin mezcla. BPM y tono son aproximados.")
                .font(.caption).foregroundStyle(.secondary)
                .listRowBackground(Color.black).listRowSeparator(.hidden)
            if songs.count < 2 {
                Text("Añade al menos dos canciones a la lista para mezclarla.").font(.caption).foregroundStyle(.secondary)
                    .listRowBackground(Color.black).listRowSeparator(.hidden)
            }
            ForEach(Array(songs.enumerated()), id: \.offset) { pair in
                let index = pair.offset
                let song = pair.element
                MixSongInfoRow(song: song, info: analysis.info[song.id], image: library.artwork[song.id], accent: accent)
                    .padding(.vertical, 4)
                    .listRowBackground(Color.black).listRowSeparator(.hidden)
                if index + 1 < songs.count {
                    let next = songs[index + 1]
                    if song.onlineTrack == nil, next.onlineTrack == nil {
                        transitionRow(from: song, to: next)
                    } else {
                        Text("Sin mezcla aquí: las canciones de Streaming no se mezclan.")
                            .font(.caption2).foregroundStyle(.secondary).padding(.leading, 60)
                            .listRowBackground(Color.black).listRowSeparator(.hidden)
                    }
                }
            }
            Text("Toca una transición para cambiar su estilo, duración, ecualización y el volumen de la que entra. Toca «Auto» y Musyx elige según el BPM y la tonalidad de cada pareja. Los cambios se guardan y se usan siempre que esas dos canciones suenen seguidas con Mix.")
                .font(.caption).foregroundStyle(.secondary)
                .listRowBackground(Color.black).listRowSeparator(.hidden)
            }
        }
        .environment(\.editMode, $editMode)
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.black)
        .navigationTitle(L("Mixes")).tint(accent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if songs.count > 1 {
                    Button(editMode == .active ? L("Listo") : L("Ordenar")) {
                        Haptics.tap()
                        withAnimation { editMode = editMode == .active ? .inactive : .active }
                    }
                }
            }
        }
        .onAppear {
            if !tutorialSeen { tutorialSeen = true; showTutorial = true }
            for song in songs where song.onlineTrack == nil {
                let url = library.fileURL(for: song)
                MixAnalysis.shared.ensure(song, url: url)
                MixBeatStore.shared.ensure(song, url: url)
            }
        }
        .sheet(item: $editing) { pair in
            MixTransitionEditor(library: library, from: pair.from, to: pair.to, accent: accent)
        }
        .sheet(isPresented: $showTutorial) { MixTutorialView(accent: accent) }
    }

    /// 2.7.8: modo "Ordenar", como el editor de mezclas de Spotify: arrastra para cambiar el orden de la
    /// lista (y por tanto el de la mezcla) o desliza una canción para quitarla de la lista.
    private var reorderRows: some View {
        ForEach(songs) { song in
            #if os(macOS)
            // Mac: sin modo de edición de iOS ni gesto de borrar, cada fila trae su botón "Quitar" y menú contextual;
            // reordenar se hace arrastrando la fila (onMove).
            HStack {
                MixSongInfoRow(song: song, info: analysis.info[song.id], image: library.artwork[song.id], accent: accent)
                Button(role: .destructive) { library.remove(song, from: playlistID) } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                }.buttonStyle(.plain).help("Quitar de la lista")
            }
            .padding(.vertical, 4)
            .contextMenu { Button("Quitar de la lista", role: .destructive) { library.remove(song, from: playlistID) } }
            .listRowBackground(Color.black).listRowSeparator(.hidden)
            #else
            MixSongInfoRow(song: song, info: analysis.info[song.id], image: library.artwork[song.id], accent: accent)
                .padding(.vertical, 4)
                .listRowBackground(Color.black).listRowSeparator(.hidden)
            #endif
        }
        .onMove { library.moveSong(in: playlistID, from: $0, to: $1) }
        .onDelete { offsets in
            for offset in offsets where offset < songs.count {
                library.remove(songs[offset], from: playlistID)
            }
        }
    }

    /// 2.8.0: "Casan" cuando el BPM queda cerca (contando mitad/doble) y los tonos Camelot son compatibles.
    private func pairChip(_ a: Song, _ b: Song) -> (text: String, ok: Bool)? {
        guard let ia = analysis.info[a.id], let ib = analysis.info[b.id] else { return nil }
        var gap = abs(ia.bpm - ib.bpm)
        gap = min(gap, abs(ia.bpm * 2 - ib.bpm))
        gap = min(gap, abs(ia.bpm - ib.bpm * 2))
        let keyOK = MixCamelot.compatible(MixCamelot.code(for: ia.key) ?? "", MixCamelot.code(for: ib.key) ?? "")
        let ok = keyOK && gap <= 6
        return (ok ? L("Casan") : L("Ojo"), ok)
    }
    /// 2.8.0: reorders the playlist so each song mixes well with the next: from the first song, each step picks
    /// the unused song with the closest BPM and a compatible Camelot key. Saves the new order in the playlist.
    private func sortByBPMAndKey() {
        let pool = songs.filter { $0.onlineTrack == nil }
        guard pool.count >= 2 else { return }
        sortingByBPM = true
        for song in pool { MixAnalysis.shared.ensure(song, url: library.fileURL(for: song)) }
        let streaming = songs.filter { $0.onlineTrack != nil }
        Task { @MainActor in
            var tries = 0
            while tries < 60, MixAnalysis.shared.running > 0, pool.contains(where: { MixAnalysis.shared.info[$0.id] == nil }) {
                tries += 1
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            let infos = MixAnalysis.shared.info
            var remaining = pool
            var ordered: [Song] = [remaining.removeFirst()]
            while !remaining.isEmpty {
                let last = ordered[ordered.count - 1]
                let infoLast = infos[last.id]
                var bestIndex = 0
                var bestScore = Double.greatestFiniteMagnitude
                for (index, candidate) in remaining.enumerated() {
                    guard let a = infoLast, let b = infos[candidate.id] else { continue }
                    var gap = abs(a.bpm - b.bpm)
                    gap = min(gap, abs(a.bpm * 2 - b.bpm))
                    gap = min(gap, abs(a.bpm - b.bpm * 2))
                    let keyOK = MixCamelot.compatible(MixCamelot.code(for: a.key) ?? "", MixCamelot.code(for: b.key) ?? "")
                    let score = gap + (keyOK ? 0 : 12)
                    if score < bestScore { bestScore = score; bestIndex = index }
                }
                ordered.append(remaining.remove(at: bestIndex))
            }
            library.reorderPlaylist(playlistID, orderedIDs: ordered.map(\.id) + streaming.map(\.id))
            sortingByBPM = false
            Haptics.success()
        }
    }

    /// The small row between two songs: green icon + style name + chevron, like Spotify's "Auto ›" row.
    private func transitionRow(from: Song, to: Song) -> some View {
        let current = library.mixOverride(from: from.id, to: to.id)
        let shape = library.mixShape(from: from.id, to: to.id)
        let style = current?.style ?? .auto
        return Button { editing = MixPair(from: from, to: to) } label: {
            HStack(spacing: 10) {
                Image(systemName: style == .auto ? "wand.and.stars" : style.icon)
                    .font(.caption.bold()).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Self.mixGreen, in: RoundedRectangle(cornerRadius: 6))
                Text(style == .auto ? L("Auto") : style.title).font(.subheadline).foregroundStyle(.primary)
                if let seconds = current?.seconds, seconds > 0 { Text("· \(Int(seconds)) s").font(.caption).foregroundStyle(.secondary) }
                if shape != nil { Text("· EQ").font(.caption).foregroundStyle(.secondary) }
                if current?.startFromEnd != nil { Text("· punto").font(.caption).foregroundStyle(.secondary) }
                // 2.8.0: aviso de si la pareja casa (BPM cercanos y tonos compatibles), con los análisis locales.
                if let chip = pairChip(from, to) {
                    Text(chip.text).font(.caption2.bold())
                        .foregroundStyle(chip.ok ? Color.green : Color.orange)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background((chip.ok ? Color.green : Color.orange).opacity(0.16), in: Capsule())
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }.padding(.leading, 60).padding(.vertical, 2).contentShape(Rectangle())
        }.buttonStyle(MusixPressStyle())
        .listRowBackground(Color.black).listRowSeparator(.hidden)
    }
}

/// Editing one transition needs an identifiable value for .sheet(item:).
private struct MixPair: Identifiable {
    let from: Song
    let to: Song
    var id: String { from.id.uuidString + ">" + to.id.uuidString }
}

/// 2.7.2: editor of one transition between two songs, like Spotify's mix editor and now fully real:
/// the waves are the end of the leaving song and the start of the incoming one (the part that actually
/// mixes), the curves are sampled from the same math the engine runs, the white handle marks where the
/// mix starts (and the engine starts exactly there), and "Probar" plays the transition as saved.
struct MixTransitionEditor: View {
    enum EditTab { case volume, eq, effect }
    @ObservedObject var library: MusicLibrary
    let from: Song
    let to: Song
    let accent: Color
    @Environment(\.dismiss) private var dismiss
    @State private var style: MixStyle
    @State private var seconds: Double
    @State private var bars: Int
    @State private var startPoint: Double   // seconds before the end of the leaving song; 0 = automatic
    @State private var bass: Double
    @State private var mid: Double
    @State private var treble: Double
    @State private var level: Double
    @State private var tab: EditTab = .volume
    @State private var waveFrom: [Float] = Array(repeating: 0.4, count: 72)
    @State private var waveTo: [Float] = Array(repeating: 0.4, count: 72)

    /// The blue of the selected tab, like Spotify's mix editor.
    static let tabBlue = Color(red: 0.35, green: 0.6, blue: 1.0)
    /// Seconds of audio each wave shows (the tail of the leaving song / the head of the incoming one).
    static let window: Double = 20

    init(library: MusicLibrary, from: Song, to: Song, accent: Color) {
        self.library = library; self.from = from; self.to = to; self.accent = accent
        let current = library.mixOverride(from: from.id, to: to.id)
        let shape = library.mixShape(from: from.id, to: to.id) ?? MixShape()
        let savedSeconds = current?.seconds ?? 0
        _style = State(initialValue: current?.style ?? .auto)
        _seconds = State(initialValue: savedSeconds)
        let knownBPM = MixAnalysis.shared.info[from.id]?.bpm ?? MixAnalysis.shared.info[to.id]?.bpm ?? 120
        _bars = State(initialValue: MixTransitionEditor.bars(forSeconds: savedSeconds, bpm: knownBPM))
        _startPoint = State(initialValue: current?.startFromEnd ?? 0)
        _bass = State(initialValue: shape.bass)
        _mid = State(initialValue: shape.mid)
        _treble = State(initialValue: shape.treble)
        _level = State(initialValue: shape.level)
    }

    private var bpm: Double {
        MixAnalysis.shared.info[from.id]?.bpm ?? MixAnalysis.shared.info[to.id]?.bpm ?? 120
    }

    /// Whole seconds for a bar count at the pair's BPM (4 beats per bar), inside the 2-20 s range.
    static func seconds(forBars bars: Int, bpm: Double) -> Double {
        min(20, max(2, (Double(bars) * 4 * 60 / bpm).rounded()))
    }
    /// The bar option that best matches a saved length in seconds (0 = automatic / no clean match).
    static func bars(forSeconds seconds: Double, bpm: Double) -> Int {
        guard seconds > 0 else { return 0 }
        let beats = seconds * bpm / 60
        var best = 0
        var bestGap = Double.greatestFiniteMagnitude
        for option in [1, 2, 4, 8, 16] {
            let gap = abs(Double(option * 4) - beats)
            if gap < bestGap { bestGap = gap; best = option }
        }
        return bestGap <= max(1, beats * 0.15) ? best : 0
    }

    // MARK: - What is really going to play

    /// The length the engine will use: the chosen one, or the automatic one for the style.
    private var effectiveSeconds: Double {
        seconds > 0 ? seconds : MixAnalysis.seconds(for: style == .auto ? .fade : style, fallback: 8)
    }
    /// Where the mix starts (seconds before the end): the marked point, or the automatic one.
    private var effectiveStart: Double { startPoint > 0 ? startPoint : effectiveSeconds }
    /// The fade region as fractions of the shown window: [startFraction, startFraction + fadeFraction].
    private var startFraction: CGFloat { CGFloat((Self.window - min(effectiveStart, Self.window)) / Self.window) }
    private var fadeFraction: CGFloat { CGFloat(min(effectiveSeconds, effectiveStart, Self.window) / Self.window) }
    private var endFraction: CGFloat { min(1, startFraction + fadeFraction) }

    private func save() {
        library.setMixOverride(from: from.id, to: to.id, style: style, seconds: seconds)
        library.setMixStartPoint(from: from.id, to: to.id, startFromEnd: startPoint > 0 ? startPoint : nil)
        library.setMixShape(from: from.id, to: to.id, shape: MixShape(bass: bass, mid: mid, treble: treble, level: level))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 8) {
                        MixSongInfoRow(song: from, info: MixAnalysis.shared.info[from.id], image: library.artwork[from.id], accent: accent)
                        Image(systemName: "arrow.down").font(.caption.bold()).foregroundStyle(accent)
                        MixSongInfoRow(song: to, info: MixAnalysis.shared.info[to.id], image: library.artwork[to.id], accent: accent)
                    }
                    waveCard
                    pointRow
                    barsMenu
                    tabsRow
                    tabPanel
                    presetsRow
                    previewButton
                    footerNotes
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
            .background(Color.black)
            .navigationTitle(L("Transición")).tint(accent)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        save()
                        Haptics.success()
                        dismiss()
                    }.bold()
                }
            }
            .task {
                let urlA = library.fileURL(for: from)
                let urlB = library.fileURL(for: to)
                let idA = from.id, idB = to.id
                let waves = await Task.detached { () -> ([Float], [Float]) in
                    (MixWaveform.bars(id: idA, url: urlA, edge: .tail, window: MixTransitionEditor.window),
                     MixWaveform.bars(id: idB, url: urlB, edge: .head, window: MixTransitionEditor.window))
                }.value
                waveFrom = waves.0
                waveTo = waves.1
            }
        }
    }

    /// The two real waveforms with the draggable mix-point handle and the curves the engine will play.
    private var waveCard: some View {
        VStack(spacing: 0) {
            // The leaving song: its last seconds. Bright until the mix ends; the handle marks the mix start.
            ZStack {
                MixWaveView(bars: waveFrom, tint: Color(white: 0.75), dimFrom: endFraction)
                switch tab {
                case .volume:
                    MixGainCurve(style: style, side: .out,
                                 startFraction: startFraction, fadeFraction: fadeFraction, color: .white)
                case .eq:
                    MixEQCurve(bass: bass, mid: mid, treble: treble,
                               startFraction: startFraction, fadeFraction: fadeFraction)
                case .effect:
                    MixEffectCurve(style: style,
                                   startFraction: startFraction, fadeFraction: fadeFraction, color: accent)
                }
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 4).onChanged { value in
                            let f = min(max(value.location.x / geo.size.width, 0), 1)
                            startPoint = ((1 - f) * Self.window * 10).rounded() / 10
                        })
                    RoundedRectangle(cornerRadius: 3).fill(Color.white)
                        .frame(width: 6)
                        .overlay(RoundedRectangle(cornerRadius: 1).fill(Color.black).frame(width: 2, height: 10))
                        .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                        .position(x: min(max(startFraction, 0.03), 0.97) * geo.size.width, y: geo.size.height / 2)
                        .allowsHitTesting(false)
                }
            }.frame(height: 84).padding(.horizontal, 10).padding(.top, 10)
            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1).padding(.vertical, 5)
            // The incoming song: its first seconds, all audible; the curve shows how it enters.
            ZStack {
                MixWaveView(bars: waveTo, tint: accent.opacity(0.9))
                switch tab {
                case .volume:
                    MixGainCurve(style: style, side: .in, level: level,
                                 startFraction: 0, fadeFraction: fadeFraction, color: accent)
                case .eq:
                    EmptyView()
                case .effect:
                    MixFilterCurve(style: style, fadeFraction: fadeFraction, color: accent)
                }
            }.frame(height: 84).padding(.horizontal, 10).padding(.bottom, 10)
        }
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 18))
    }

    /// Where the mix starts: automatic (bar line) or the marked point. Tap to go back to automatic.
    private var pointRow: some View {
        HStack(spacing: 8) {
            Image(systemName: startPoint > 0 ? "hand.point.up.left.fill" : "wand.and.stars")
                .font(.caption).foregroundStyle(.secondary)
            if startPoint > 0 {
                Text("Punto: a \(Int(startPoint)) s del final").font(.caption).foregroundStyle(.primary)
                Spacer()
                Button(L("Automático")) { startPoint = 0 }.font(.caption.bold()).foregroundStyle(Self.tabBlue)
            } else {
                Text("Punto automático (línea de compás)").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }.padding(.horizontal, 6)
    }

    private var barsLabel: String {
        if bars > 0 { return L(bars == 1 ? "1 compás" : "\(bars) compases") + " · " + String(Int(seconds)) + " s" }
        if seconds > 0 { return String(Int(seconds)) + " s" }
        return L("Auto")
    }

    /// The length pill under the waveforms ("2 compases ⌄"), measured in bars like Spotify.
    private var barsMenu: some View {
        Menu {
            Button(L("Automática")) { bars = 0; seconds = 0 }
            ForEach([1, 2, 4, 8, 16], id: \.self) { option in
                Button(L(option == 1 ? "1 compás" : "\(option) compases")) {
                    bars = option
                    seconds = MixTransitionEditor.seconds(forBars: option, bpm: bpm)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(barsLabel).font(.caption.bold())
                Image(systemName: "chevron.down").font(.caption2.bold())
            }.foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Color(white: 0.22), in: Capsule())
        }
    }

    private func tabButton(_ title: String, _ value: EditTab) -> some View {
        Button { tab = value; Haptics.tap() } label: {
            VStack(spacing: 4) {
                Text(title).font(.subheadline.bold()).foregroundStyle(tab == value ? Self.tabBlue : .secondary)
                Capsule().fill(tab == value ? Self.tabBlue : .clear).frame(height: 2)
            }
        }.buttonStyle(MusixPressStyle()).frame(maxWidth: .infinity)
    }

    private var tabsRow: some View {
        HStack(spacing: 0) {
            tabButton(L("Volumen"), .volume)
            tabButton("EQ", .eq)
            tabButton(L("Efecto"), .effect)
        }
    }

    @ViewBuilder private var tabPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch tab {
            case .volume:
                HStack {
                    Text(L("Volumen de la que entra")).font(.subheadline)
                    Spacer()
                    Text("\(Int((level * 100).rounded())) %").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(value: $level, in: 0.5...1.5, step: 0.05).tint(accent)
                Text("Las curvas de las ondas son las que va a sonar, con este estilo y este volumen.")
                    .font(.caption).foregroundStyle(.secondary)
            case .eq:
                eqRow(L("Graves"), value: $bass)
                eqRow(L("Medios"), value: $mid)
                eqRow(L("Agudos"), value: $treble)
                Text("Mueven la canción que sale, con más fuerza en el centro de la transición y nada en los extremos. Naranja: graves, blanco: medios, celeste: agudos.")
                    .font(.caption).foregroundStyle(.secondary)
            case .effect:
                Menu {
                    ForEach(MixStyle.allCases) { item in Button(item.title) { style = item } }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: style.icon)
                        Text(style.title).font(.subheadline.bold())
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }.foregroundStyle(accent)
                }
                Text(style.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .padding(.horizontal, 4)
    }

    private func eqRow(_ name: String, value: Binding<Double>) -> some View {
        HStack {
            Text(name).font(.caption).frame(width: 52, alignment: .leading)
            Slider(value: value, in: -12...12, step: 1).tint(accent)
            Text("\(Int(value.wrappedValue)) dB").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
        }
    }

    private func presetButton(_ title: String, _ value: MixStyle) -> some View {
        let selected = style == value
        return Button { style = value; Haptics.tap() } label: {
            Text(title).font(.subheadline.bold())
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(selected ? Color.white : Color(white: 0.17), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(selected ? Color.black : Color.white)
        }.buttonStyle(MusixPressStyle())
    }

    /// The four presets of Spotify's editor. "Blend" is the classic crossfade.
    private var presetsRow: some View {
        HStack(spacing: 8) {
            presetButton("Auto", .auto)
            presetButton("Fade", .fade)
            presetButton("Rise", .rise)
            presetButton("Blend", .crossfade)
        }
    }

    /// Saves and plays this exact transition right away, so what you just edited is what you hear.
    private var previewButton: some View {
        Button {
            save()
            library.previewMixPair(from, to, seconds: seconds, startFromEnd: startPoint)
        } label: {
            Label("Probar", systemImage: "play.fill")
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity).padding(.vertical, 11)
                .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(accent)
        }.buttonStyle(MusixPressStyle())
    }

    private var footerNotes: some View {
        VStack(spacing: 8) {
            Text("Las ondas son el final de la que sale y el principio de la que entra (lo que de verdad se mezcla). Arrastra el mango blanco para marcar dónde empieza la mezcla; en automático entra en una línea de compás.")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let a = MixAnalysis.shared.info[from.id], let b = MixAnalysis.shared.info[to.id] {
                Text(MixCamelot.compatible(MixCamelot.code(for: a.key) ?? "", MixCamelot.code(for: b.key) ?? "")
                     ? L("Los tonos casan") : L("Los tonos pueden chirriar"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button(L("Restablecer")) {
                style = .auto; seconds = 0; bars = 0; startPoint = 0; bass = 0; mid = 0; treble = 0; level = 1
            }.font(.caption).foregroundStyle(.red)
        }.padding(.top, 4)
    }
}


// MARK: - First-time tutorial (2.7.4)
/// Shown once, the first time the Mixes screen opens. Short and visual: what Mixes is, how to open
/// one transition, what the waves / handle / tabs / Probar do, and that BPM and key are approximate.
struct MixTutorialView: View {
    let accent: Color
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label("Cómo funciona Mixes", systemImage: "wand.and.stars")
                        .font(.system(.title2).weight(.bold))
                    tutorialRow("arrow.triangle.merge", "Mix enlaza las canciones de tu lista con transiciones, como en Spotify. Solo con las guardadas en el iPhone; las de Streaming suenan sin mezcla.")
                    tutorialRow("hand.tap", "Entre cada dos canciones hay una fila «Auto». Tócala para abrir el editor de esa transición.")
                    tutorialRow("waveform", "Las ondas son el trozo que se mezcla de verdad: el final de la que sale y el principio de la que entra. Arrastra el mango blanco para marcar dónde empieza la mezcla.")
                    tutorialRow("slider.horizontal.3", "En Volumen, EQ y Efecto ajustas cómo entra y sale cada canción. Las curvas que ves son exactamente las que suenan después.")
                    tutorialRow("play.circle", "Con «Probar» oyes la transición al momento, tal como quedó guardada.")
                    tutorialRow("sparkles", "El BPM y el tono son aproximados: úsalos como guía, no como verdad absoluta.")
                    Button { dismiss() } label: {
                        Text("Entendido").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(accent, in: Capsule()).foregroundStyle(.black)
                    }.buttonStyle(.plain).padding(.top, 8)
                }.padding(20)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
        }
    }
    private func tutorialRow(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.headline).foregroundStyle(accent).frame(width: 28)
            Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
