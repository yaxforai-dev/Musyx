import Foundation
import SwiftUI
import AVFoundation

/// : finds, for each local song, the second where the song gets less interesting (a quiet or flat section in its
/// second half) so the transition can start there instead of waiting for the very end.
/// Energy per second only (loudness). It does not understand lyrics or melody. Done once per song, in the background, and saved.
enum MixBeatAnalyzer {
    /// Returns the second where the transition should start, or nil when the song has no clearly weaker part (then the normal end is used).
    static func exitPoint(url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate > 0, file.length > Int64(rate * 75), file.length < Int64(rate * 60 * 25) else { return nil }
        let chunk: AVAudioFrameCount = 32768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }
        let perSecond = Int(rate)
        var sums: [Double] = []
        var acc = 0.0
        var counted = 0
        var seen = 0
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: chunk) } catch { return nil }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let channels = buffer.floatChannelData else { return nil }
            let data = channels[0]
            var index = 0
            while index < n {
                let v = Double(data[index])
                acc += v * v
                counted += 1
                index += 4
            }
            seen += n
            while seen >= perSecond {
                sums.append(counted > 0 ? (acc / Double(counted)).squareRoot() : 0)
                acc = 0; counted = 0; seen -= perSecond
            }
        }
        let count = sums.count
        guard count >= 75 else { return nil }
        // Smooth over 5 seconds so a single drum hit or a short pause does not count.
        var smooth = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let lo = max(0, i - 2), hi = min(count - 1, i + 2)
            var total = 0.0
            for j in lo...hi { total += sums[j] }
            smooth[i] = total / Double(hi - lo + 1)
        }
        let ordered = smooth.sorted()
        let loud = ordered[Int(Double(count) * 0.8)]
        guard loud > 0.003 else { return nil }
        let startSearch = max(60, Int(Double(count) * 0.55))
        let endSearch = count - 20
        guard startSearch < endSearch else { return nil }
        for i in startSearch..<endSearch {
            var weak = true
            for j in i..<(i + 5) where smooth[j] >= loud * 0.55 { weak = false; break }
            if weak { return Double(i) }
        }
        return nil
    }
}

/// : what the analysis learns about one local song. Everything here is approximate and comes from loudness and rhythm only.
struct MixBeatProfile: Codable, Equatable, Sendable {
    /// Second where the transition should start (a weak section, or the start of the outro). 0 = none found.
    var exit: Double = 0
    /// Same point moved onto the nearest beat. 0 = no reliable beat.
    var exitBeat: Double = 0
    /// Seconds per beat. 0 = no steady beat found (live, rubato, ambient).
    var period: Double = 0
    /// First beat near the start of the song (where the next song's beat grid starts).
    var startBeat: Double = 0
    var bpm: Double { period > 0 ? 60 / period : 0 }
}

/// 2.7.0 / Mixes: the Camelot wheel code for a detected key ("Do mayor" -> "8B", "La menor" -> "8A").
/// Nearby codes sound good together: same code, same letter one step up or down, or same number with the other letter.
enum MixCamelot {
    /// Index = tonic (Do = 0). C major = 8B, A minor = 8A.
    static let majorCodes = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1]
    static let minorCodes = [5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10]
    static func code(for key: String) -> String? {
        for (index, name) in MixAnalyzer.noteNames.enumerated() where key == name || key.hasPrefix(name + " ") {
            return key.contains("menor") ? String(minorCodes[index]) + "A" : String(majorCodes[index]) + "B"
        }
        return nil
    }
    /// "Do mayor (8B)" for detail lines; the plain name when the code is unknown.
    static func label(_ key: String) -> String {
        guard let code = code(for: key) else { return key }
        return key + " (" + code + ")"
    }
    /// Camelot adjacency, for the "casan / pueden chirriar" note in Mixes. Unknown keys never block anything.
    static func compatible(_ a: String, _ b: String) -> Bool {
        guard let x = parse(a), let y = parse(b) else { return true }
        if x == y { return true }
        if x.major == y.major {
            let gap = (y.number - x.number + 12) % 12
            return gap == 1 || gap == 11
        }
        return x.number == y.number
    }
    /// 2.7.1: badge color per Camelot code, like the colored key chips in Spotify's mix editor.
    static func color(for code: String) -> Color {
        guard let parsed = parse(code) else { return .gray }
        let hue = Double((parsed.number - 1) % 12) / 12.0
        return Color(hue: hue, saturation: 0.65, brightness: parsed.major ? 0.85 : 0.7)
    }
    private static func parse(_ code: String) -> (number: Int, major: Bool)? {
        let letter = code.hasSuffix("A") ? false : code.hasSuffix("B") ? true : nil
        guard let major = letter, let number = Int(code.dropLast()), number >= 1, number <= 12 else { return nil }
        return (number, major)
    }
}

/// 2.6.8 : are two analyzed keys mixable (same key, same tonic, relative major/minor, or a fifth apart)?
/// Used to avoid the club style when the two songs would clash. Unknown keys never block anything.
enum MixKeys {
    static func compatible(_ a: String, _ b: String) -> Bool {
        guard let ka = parse(a), let kb = parse(b) else { return true }
        if ka == kb { return true }
        if ka.tonic == kb.tonic { return true }
        if ka.major != kb.major {
            let minorTonic = ka.major ? kb.tonic : ka.tonic
            let majorTonic = ka.major ? ka.tonic : kb.tonic
            if (minorTonic - majorTonic + 12) % 12 == 3 { return true }
        }
        if ka.major == kb.major {
            let gap = (kb.tonic - ka.tonic + 12) % 12
            if gap == 7 || gap == 5 { return true }
        }
        return false
    }
    private static func parse(_ key: String) -> (tonic: Int, major: Bool)? {
        for (index, name) in MixAnalyzer.noteNames.enumerated() where key == name || key.hasPrefix(name + " ") {
            return (index, !key.contains("menor"))
        }
        return nil
    }
}

/// Saved results of the beat analysis.
@MainActor
final class MixBeatStore {
    static let shared = MixBeatStore()
    /// Beta 1 data (song id -> second to start the transition, 0 = none). Still read, and still filled for new songs.
    private(set) var weakPoint: [UUID: Double] = [:]
    /// Beta 2 data: beat and exit point per song.
    private(set) var profiles: [UUID: MixBeatProfile] = [:]
    private var requested: Set<UUID> = []
    private let fileURL: URL
    private let profileURL: URL
    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Musix", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("mix-plus.json")
        profileURL = base.appendingPathComponent("mix-plus2.json")
        if let raw = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([UUID: Double].self, from: raw) {
            weakPoint = saved
        }
        if let raw = try? Data(contentsOf: profileURL), let saved = try? JSONDecoder().decode([UUID: MixBeatProfile].self, from: raw) {
            profiles = saved
        }
    }
    /// Where the transition should begin for this song (on a beat when there is one), or nil.
    func triggerPoint(for id: UUID) -> Double? {
        if let profile = profiles[id] {
            if profile.exitBeat > 0 {
                var point = profile.exitBeat
                // Beta 4: start on a phrase line, 8 bars (32 beats) when one is close, else 4 bars (16 beats),
                // so the change lands where the music naturally turns.
                if profile.period > 0 {
                    let bar = profile.period * 4
                    let phrase8 = bar * 8
                    let snap8 = profile.startBeat + ((profile.exitBeat - profile.startBeat) / phrase8).rounded() * phrase8
                    if abs(snap8 - profile.exitBeat) <= bar * 2, snap8 > 6 { point = snap8 }
                    else {
                        let phrase4 = bar * 4
                        let snap4 = profile.startBeat + ((profile.exitBeat - profile.startBeat) / phrase4).rounded() * phrase4
                        if abs(snap4 - profile.exitBeat) <= bar * 2, snap4 > 6 { point = snap4 }
                    }
                }
                return max(0, point - 0.35)
            }
            return profile.exit > 0 ? profile.exit : nil
        }
        if let old = weakPoint[id], old > 0 { return old }
        return nil
    }
    func ensure(_ song: Song, url: URL?) {
        guard let url, profiles[song.id] == nil, !requested.contains(song.id) else { return }
        requested.insert(song.id)
        let id = song.id
        Task { @MainActor in
            let found = await Task.detached(priority: .utility) { MixBeatAnalyzer.profile(url: url) }.value
            let result = found ?? MixBeatProfile()
            self.profiles[id] = result
            self.weakPoint[id] = result.exit
            if let raw = try? JSONEncoder().encode(self.weakPoint) { try? raw.write(to: self.fileURL, options: .atomic) }
            if let raw = try? JSONEncoder().encode(self.profiles) { try? raw.write(to: self.profileURL, options: .atomic) }
        }
    }
    var analyzedCount: Int { profiles.values.filter { $0.period > 0 }.count }
}

extension MixBeatAnalyzer {
    /// Beta 2: one pass over the file at 100 values per second. From it: loudness per second (weak section and outro),
    /// the steady tempo (autocorrelation of the onsets) and the beat positions near the exit point and near the start.
    static func profile(url: URL) -> MixBeatProfile? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate > 0, file.length > Int64(rate * 75), file.length < Int64(rate * 60 * 25) else { return nil }
        let chunk: AVAudioFrameCount = 32768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }
        let hop = max(1, Int(rate / 100))
        var env: [Double] = []
        env.reserveCapacity(Int(file.length) / hop + 2)
        var acc = 0.0
        var counted = 0
        var inHop = 0
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: chunk) } catch { return nil }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let channels = buffer.floatChannelData else { return nil }
            let data = channels[0]
            for i in 0..<n {
                if i & 1 == 0 { acc += Double(abs(data[i])); counted += 1 }
                inHop += 1
                if inHop >= hop {
                    env.append(counted > 0 ? acc / Double(counted) : 0)
                    acc = 0; counted = 0; inHop = 0
                }
            }
        }
        let envCount = env.count
        let count = envCount / 100
        guard count >= 75 else { return nil }
        var sums = [Double](repeating: 0, count: count)
        for s in 0..<count {
            var total = 0.0
            for k in 0..<100 { total += env[s * 100 + k] }
            sums[s] = total / 100
        }
        var smooth = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let lo = max(0, i - 2), hi = min(count - 1, i + 2)
            var total = 0.0
            for j in lo...hi { total += sums[j] }
            smooth[i] = total / Double(hi - lo + 1)
        }
        let ordered = smooth.sorted()
        let loud = ordered[Int(Double(count) * 0.8)]
        var result = MixBeatProfile()
        guard loud > 0.0025 else { return result }
        // Exit point 1: a weak section (5 s below 55% of the loud level) in the second half, at least 20 s before the end.
        let startSearch = max(60, Int(Double(count) * 0.55))
        let endSearch = count - 20
        var exitAt = 0.0
        if startSearch < endSearch {
            for i in startSearch..<endSearch {
                var weak = true
                for j in i..<(i + 5) where smooth[j] >= loud * 0.55 { weak = false; break }
                if weak { exitAt = Double(i); break }
            }
        }
        // Exit point 2: the outro. After the last second that is still at 60% of the loud level, the song fades or thins out for 8 to 60 s.
        if exitAt == 0 {
            var last = count - 1
            while last > 0, smooth[last] < loud * 0.6 { last -= 1 }
            let tail = count - (last + 1)
            if tail >= 8, tail <= 60, last + 1 > 60 { exitAt = Double(last + 1) }
        }
        result.exit = exitAt
        // Tempo from the onsets of a 60 s window in the middle.
        var flux = [Double](repeating: 0, count: envCount)
        if envCount > 1 { for i in 1..<envCount { flux[i] = max(0, env[i] - env[i - 1]) } }
        let winLen = min(6000, envCount)
        let s0 = max(0, (envCount - winLen) / 2)
        let minLag = 33, maxLag = 85
        guard winLen > maxLag * 4 else { return result }
        var scores = [Double](repeating: 0, count: maxLag + 2)
        var bestLag = 0
        var best = 0.0
        var lagTotal = 0.0
        for lag in minLag...maxLag {
            var sum = 0.0
            var i = s0 + lag
            while i < s0 + winLen { sum += flux[i] * flux[i - lag]; i += 1 }
            sum /= Double(winLen - lag)
            scores[lag] = sum
            lagTotal += sum
            if sum > best { best = sum; bestLag = lag }
        }
        let mean = lagTotal / Double(maxLag - minLag + 1)
        guard bestLag > minLag, bestLag < maxLag, best > mean * 1.35 else { return result }
        let a = scores[bestLag - 1], b = scores[bestLag], c = scores[bestLag + 1]
        let denom = a - 2 * b + c
        let shift = abs(denom) > 1e-12 ? 0.5 * (a - c) / denom : 0
        let period = (Double(bestLag) + max(-0.5, min(0.5, shift))) / 100
        guard period > 0.3, period < 0.9 else { return result }
        result.period = period
        // Beat grid near the start of the song (first 12 s).
        if let t0 = beatPhase(flux: flux, from: 0, to: min(envCount, 1200), period: period) {
            result.startBeat = t0.truncatingRemainder(dividingBy: period)
        }
        // Beat grid just before the exit point, so the exit lands on a beat (the tempo estimate drifts a little over a whole song).
        if exitAt > 0 {
            let from = max(0, Int(exitAt * 100) - 800)
            let to = min(envCount, from + 1000)
            if let t0 = beatPhase(flux: flux, from: from, to: to, period: period) {
                var snapped = t0 + ((exitAt - t0) / period).rounded() * period
                if snapped < exitAt - period { snapped += period }
                if snapped > 0, snapped < Double(count) - 12 { result.exitBeat = snapped }
            }
        }
        return result
    }

    /// Time (s) of one beat inside [from, to) hops: the offset of a grid with this period that collects the most onset energy.
    private static func beatPhase(flux: [Double], from: Int, to: Int, period: Double) -> Double? {
        let p = period * 100
        guard p >= 30, from >= 0, to <= flux.count, Double(to - from) > p * 4 else { return nil }
        var bestPhase = 0
        var best = -1.0
        for ph in 0..<Int(p) {
            var sum = 0.0
            var k = 0.0
            while true {
                let idx = from + ph + Int((k * p).rounded())
                if idx >= to { break }
                sum += flux[idx]
                k += 1
            }
            if sum > best { best = sum; bestPhase = ph }
        }
        return Double(from + bestPhase) / 100
    }
}

/// 2.6.6: play / pause icon morphs (replace transition) with a small spring bounce. Plain swap with Reduce Motion.
struct PlayMorph: ViewModifier {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace.downUp))
            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.62), value: playing)
            .symbolEffect(.bounce, value: reduceMotion ? false : playing)
    }
}
extension View {
    func playMorph(_ playing: Bool) -> some View { modifier(PlayMorph(playing: playing)) }
}
