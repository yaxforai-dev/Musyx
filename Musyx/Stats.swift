import Foundation
import SwiftUI
import Combine
import AVFoundation
import Security

/// 4.0.0 b185 (BUILD 8): plays y segundos POR AÑO por canción. Así el Wrapped de cada año
/// sale exacto; los totales de siempre no llevan fecha y no se pueden partir a posteriori.
struct YearSplit: Codable, Equatable { var plays = 0; var seconds = 0.0 }

struct TrackStat: Codable, Equatable {
    var title: String
    var artist: String
    var plays: Int = 0
    var seconds: Double = 0
    var last: Date = Date()
    // 0.5.7 (Yax IA: «que aprenda de lo que escucha, repite y salta»): señales nuevas. La
    // decodificación tolera estadísticas guardadas por versiones viejas (sin estas claves).
    var skips = 0
    var finishes = 0
    var replays = 0
    /// 4.0.0 b185: desglose por año («2026»: plays/seconds) para el Wrapped anual exacto.
    var byYear: [String: YearSplit] = [:]
    private enum CodingKeys: String, CodingKey { case title, artist, plays, seconds, last, skips, finishes, replays, byYear }
    init(title: String, artist: String) { self.title = title; self.artist = artist }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        plays = try c.decodeIfPresent(Int.self, forKey: .plays) ?? 0
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds) ?? 0
        last = try c.decodeIfPresent(Date.self, forKey: .last) ?? Date()
        skips = try c.decodeIfPresent(Int.self, forKey: .skips) ?? 0
        finishes = try c.decodeIfPresent(Int.self, forKey: .finishes) ?? 0
        replays = try c.decodeIfPresent(Int.self, forKey: .replays) ?? 0
        byYear = try c.decodeIfPresent([String: YearSplit].self, forKey: .byYear) ?? [:]
    }
}

/// Señal de exploración, separada de una escucha: abrir una ficha NO cuenta como reproducir.
struct ArtistVisit: Codable, Identifiable {
    var id: String
    var name: String
    var count: Int
    var last: Date
}

struct ArtistStat: Identifiable {
    let id: String
    let name: String
    let plays: Int
    let seconds: Double
}

/// 2.8.0 fix 4: the manual "Reproducir mas / menos" marks per song, stored on this iPhone.
/// Read both by MusicLibrary (to save) and by ListeningStats (to weight the shuffle), without coupling them.
enum PlayBiasStore {
    static let defaultsKey = "playBias"
    static func load() -> [UUID: Int] {
        guard let raw = UserDefaults.standard.data(forKey: defaultsKey),
              let map = try? JSONDecoder().decode([String: Int].self, from: raw) else { return [:] }
        var out: [UUID: Int] = [:]
        for (id, value) in map { if let uuid = UUID(uuidString: id), value != 0 { out[uuid] = value } }
        return out
    }
    static func save(_ map: [UUID: Int]) {
        var strings: [String: Int] = [:]
        for (id, value) in map where value != 0 { strings[id.uuidString] = value }
        if let raw = try? JSONEncoder().encode(strings) { UserDefaults.standard.set(raw, forKey: defaultsKey) }
    }
    /// How much the manual mark weighs: "mas" = 3x, "menos" = 0.2x (five times less), unmarked = 1x.
    static func weight(_ bias: Int) -> Double { bias > 0 ? 3.0 : (bias < 0 ? 0.2 : 1.0) }
}

/// Local-only listening statistics. Nothing leaves the iPhone. Can be turned off and wiped from Ajustes.
@MainActor
final class ListeningStats: ObservableObject {
    static let shared = ListeningStats()
    @Published private(set) var tracks: [String: TrackStat] = [:]
    /// 2.6.5: seconds listened per day ("yyyy-MM-dd") and per hour of the day. Local only, like the rest.
    @Published private(set) var daily: [String: Double] = [:]
    @Published private(set) var hourly: [Double] = Array(repeating: 0, count: 24)
    nonisolated static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    @Published private(set) var artistVisits: [String: ArtistVisit] = [:]
    @Published private(set) var recentArtistSeconds: [String: [String: Double]] = [:]
    private var playbackSampleAt: Date?
    private var timer: Timer?
    private weak var library: MusicLibrary?
    private var currentKey: String?
    private var sessionSeconds = 0.0
    private var counted = false
    private var lastElapsed = 0.0
    private var dirty = false
    /// 4.0.0 b185 (BUILD 8, fluidez): el espejo «listen.topArtists» recorría TODAS las pistas con
    /// regex en cada save() (cada 30 s sonando). Se actualiza como mucho cada 10 min: los
    /// recordatorios no necesitan más frescura y el hilo principal se ahorra el barrido.
    private var lastMirrorAt = Date.distantPast
    private var sampleCount = 0
    private let fileURL: URL
    private let interval = 5.0

    nonisolated static var enabled: Bool { UserDefaults.standard.object(forKey: "statsEnabled") as? Bool ?? true }
    nonisolated static var smartShuffle: Bool { UserDefaults.standard.object(forKey: "smartShuffle") as? Bool ?? true }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Musix", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("stats.json")
        if let raw = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([String: TrackStat].self, from: raw) {
            tracks = saved
        }
        let d = UserDefaults.standard
        if let raw = d.data(forKey: "yax.artistVisits.v1"), let saved = try? JSONDecoder().decode([String: ArtistVisit].self, from: raw) { artistVisits = saved }
        if let raw = d.data(forKey: "yax.recentArtists.v1"), let saved = try? JSONDecoder().decode([String: [String: Double]].self, from: raw) { recentArtistSeconds = saved }
        if let raw = d.data(forKey: "stats.daily"), let saved = try? JSONDecoder().decode([String: Double].self, from: raw) { daily = saved }
        if let saved = d.array(forKey: "stats.hourly") as? [Double], saved.count == 24 { hourly = saved }
    }

    func attach(_ library: MusicLibrary) {
        self.library = library
        guard timer == nil else { return }
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.sample() }
        }
        newTimer.tolerance = 1.0
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    nonisolated static func key(title: String, artist: String) -> String {
        title.lowercased() + "|" + artist.lowercased()
    }

    /// Marcar o quitar una estrella enseña al recomendador: una favorita cuenta como señal fuerte de gusto (reutiliza «replays»).
    func teachFavorite(_ song: Song, favorite: Bool) {
        guard Self.enabled else { return }
        let key = Self.key(title: song.displayTitle, artist: song.displayArtist)
        var stat = tracks[key] ?? TrackStat(title: song.displayTitle, artist: song.displayArtist)
        if favorite { stat.replays += 1 } else { stat.replays = max(0, stat.replays - 1) }
        stat.last = Date()
        tracks[key] = stat
        save()
    }
    private var lastDuration = 0.0
    private func sample() {
        guard Self.enabled, let library = library else { playbackSampleAt = nil; return }
        // 0.5.7 (petición suya: «no solo en Yax Radio, en la app entera»): el muestreo también
        // cubre el STREAMING online, no solo la biblioteca local. Mismas señales para ambos.
        if library.online.isActive, let track = library.online.track, library.online.isPlaying {
            sampleTrack(key: Self.key(title: track.title, artist: track.artist), title: track.title, artist: track.artist,
                        elapsed: library.online.elapsed, duration: library.online.duration)
            return
        }
        guard library.isPlaying, let song = library.currentSong else { playbackSampleAt = nil; return }
        sampleTrack(key: Self.key(title: song.displayTitle, artist: song.displayArtist), title: song.displayTitle, artist: song.displayArtist,
                    elapsed: library.elapsed, duration: library.duration)
    }
    private func sampleTrack(key: String, title: String, artist: String, elapsed: Double, duration: Double) {
        // Un despertar tardío no inventa minutos de escucha. Solo se mide reproducción observada.
        let sampledAt = Date()
        let listened = currentKey == key ? (playbackSampleAt.map { min(interval, max(0, sampledAt.timeIntervalSince($0))) } ?? 0) : 0
        playbackSampleAt = sampledAt
        if key != currentKey {
            // 0.5.7: al cerrar la pista anterior se anota CÓMO acabó — salto (menos de 20 s
            // escuchadas) o terminada (85 % o más) — y si la NUEVA ya sonó hace menos de 15 min,
            // es una repetición voluntaria (la señal de gusto más fuerte que hay).
            if let prevKey = currentKey, var prev = tracks[prevKey], sessionSeconds > 0 {
                if sessionSeconds < 20 { prev.skips += 1 }
                else if lastDuration > 0, lastElapsed >= lastDuration * 0.85 { prev.finishes += 1 }
                tracks[prevKey] = prev
            }
            if var existing = tracks[key], existing.plays > 0, Date().timeIntervalSince(existing.last) < 15 * 60 {
                existing.replays += 1; tracks[key] = existing
            }
            currentKey = key
            sessionSeconds = 0
            counted = false
        } else if elapsed + 3 < lastElapsed {
            // Solo vuelta al inicio tras casi terminar cuenta como repetición. Un seek no prueba gusto.
            if lastDuration > 0, lastElapsed >= lastDuration * 0.85, elapsed < 5,
               var existing = tracks[key] {
                existing.replays += 1; existing.finishes += 1; tracks[key] = existing
            }
            sessionSeconds = 0
            counted = false
        }
        lastElapsed = elapsed
        lastDuration = duration
        sessionSeconds += listened
        var stat = tracks[key] ?? TrackStat(title: title, artist: artist)
        stat.seconds += listened
        stat.last = Date()
        let yearKey = String(Calendar.current.component(.year, from: sampledAt))
        var split = stat.byYear[yearKey] ?? YearSplit()
        split.seconds += listened
        if !counted && sessionSeconds >= 30 {
            stat.plays += 1
            split.plays += 1
            counted = true
        }
        stat.byYear[yearKey] = split
        tracks[key] = stat
        let now = Date()
        let day = Self.dayKey(now)
        daily[day, default: 0] += listened
        for name in Self.artists(in: artist) {
            recentArtistSeconds[day, default: [:]][ArtistCredit.key(name), default: 0] += listened
        }
        hourly[Calendar.current.component(.hour, from: now)] += listened
        dirty = true
        sampleCount += 1
        if sampleCount % 6 == 0 { save() }
    }

    func save() {
        // Mirror of the three top artists, read by the automatic reminders (stays on this iPhone).
        guard dirty else { return }
        dirty = false
        if Date().timeIntervalSince(lastMirrorAt) > 600 {
            lastMirrorAt = Date()
            UserDefaults.standard.set(topArtists(3).map { $0.name }, forKey: "listen.topArtists")
        }
        // 4.0.0 b185 (BUILD 8): 400 días en vez de 120 — el Wrapped anual necesita el año entero
        /// (el recorte de 120 ya tiró días viejos; desde ahora no se pierden más).
        if daily.count > 400 { for key in daily.keys.sorted().prefix(daily.count - 400) { daily.removeValue(forKey: key) } }
        if let raw = try? JSONEncoder().encode(daily) { UserDefaults.standard.set(raw, forKey: "stats.daily") }
        UserDefaults.standard.set(hourly, forKey: "stats.hourly")
        let keep = Set(recentArtistSeconds.keys.sorted().suffix(28))
        recentArtistSeconds = recentArtistSeconds.filter { keep.contains($0.key) }
        if let raw = try? JSONEncoder().encode(recentArtistSeconds) { UserDefaults.standard.set(raw, forKey: "yax.recentArtists.v1") }
        // Beta 4: encode and write off the main thread (less stutter and less heat while playing).
        let snapshot = tracks
        let url = fileURL
        Task.detached(priority: .utility) {
            if let raw = try? JSONEncoder().encode(snapshot) { try? raw.write(to: url, options: .atomic) }
        }
    }

    func reset() {
        tracks = [:]
        daily = [:]; hourly = Array(repeating: 0, count: 24)
        UserDefaults.standard.removeObject(forKey: "stats.daily"); UserDefaults.standard.removeObject(forKey: "stats.hourly")
        artistVisits = [:]; recentArtistSeconds = [:]; playbackSampleAt = nil
        UserDefaults.standard.removeObject(forKey: "yax.artistVisits.v1")
        UserDefaults.standard.removeObject(forKey: "yax.recentArtists.v1")
        currentKey = nil
        sessionSeconds = 0
        counted = false
        try? FileManager.default.removeItem(at: fileURL)
    }

    func recordArtistVisit(_ name: String) {
        guard Self.enabled else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ArtistCredit.key(clean)
        guard !key.isEmpty else { return }
        let now = Date()
        if let old = artistVisits[key], now.timeIntervalSince(old.last) < 60 { return }
        artistVisits[key] = ArtistVisit(id: key, name: clean, count: (artistVisits[key]?.count ?? 0) + 1, last: now)
        if artistVisits.count > 200 {
            let keep = Set(artistVisits.values.sorted { $0.last > $1.last }.prefix(200).map { $0.id })
            artistVisits = artistVisits.filter { keep.contains($0.key) }
        }
        if let raw = try? JSONEncoder().encode(artistVisits) { UserDefaults.standard.set(raw, forKey: "yax.artistVisits.v1") }
    }
    var mostVisitedArtists: [ArtistVisit] {
        artistVisits.values.sorted { $0.count == $1.count ? $0.last > $1.last : $0.count > $1.count }
    }
    /// Peso ligero y explicable: hábitos de los últimos 28 días, más recientes pesan más.
    /// Las visitas aportan un máximo del 25 %: mirar no equivale a escuchar.
    private func explorationFactors() -> [String: Double] {
        let now = Date(); let calendar = Calendar.current
        var scores: [String: Double] = [:]
        for daysAgo in 0..<28 {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: now) else { continue }
            for (key, seconds) in recentArtistSeconds[Self.dayKey(day)] ?? [:] {
                scores[key, default: 0] += seconds * pow(0.92, Double(daysAgo))
            }
        }
        let peak = max(1, scores.values.max() ?? 1)
        var factors = scores.mapValues { 1 + $0 / peak }
        for (key, visit) in artistVisits {
            let age = max(0, now.timeIntervalSince(visit.last) / 86400)
            factors[key, default: 1] += 0.25 * min(1, Double(visit.count) / 10) * pow(0.95, age)
        }
        return factors
    }
    private static func explorationFactor(_ credit: String, factors: [String: Double]) -> Double {
        Self.artists(in: credit).map { factors[ArtistCredit.key($0)] ?? 1 }.max() ?? 1
    }

    func cloudTasteSnapshot() -> TasteCloudSnapshot {
        TasteCloudSnapshot(tracks: tracks, daily: daily, hourly: hourly, visits: artistVisits, recentArtists: recentArtistSeconds)
    }
    func restoreCloudTaste(_ snapshot: TasteCloudSnapshot) {
        tracks = snapshot.tracks.filter { !$0.key.isEmpty && $0.value.seconds.isFinite && $0.value.seconds >= 0 && $0.value.plays >= 0 && $0.value.skips >= 0 && $0.value.finishes >= 0 && $0.value.replays >= 0 }
        daily = snapshot.daily.filter { $0.value.isFinite && $0.value >= 0 }
        hourly = snapshot.hourly.count == 24 && snapshot.hourly.allSatisfy({ $0.isFinite && $0 >= 0 }) ? snapshot.hourly : Array(repeating: 0, count: 24)
        artistVisits = snapshot.visits.filter { !$0.key.isEmpty && $0.value.count > 0 }
        recentArtistSeconds = snapshot.recentArtists.mapValues { $0.filter { $0.value.isFinite && $0.value >= 0 } }
        currentKey = nil; playbackSampleAt = nil; lastElapsed = 0; lastDuration = 0
        sessionSeconds = 0; counted = false; dirty = true
        if let raw = try? JSONEncoder().encode(artistVisits) { UserDefaults.standard.set(raw, forKey: "yax.artistVisits.v1") }
        save()
    }

    var totalSeconds: Double {
        var total = 0.0
        for stat in tracks.values { total += stat.seconds }
        return total
    }

    var secondsToday: Double { daily[Self.dayKey(Date())] ?? 0 }
    /// The last 7 days, oldest first.
    func lastDays(_ count: Int) -> [(label: String, seconds: Double, today: Bool)] {
        let calendar = Calendar.current
        let formatter = DateFormatter(); formatter.dateFormat = "EEEEE"
        return (0..<count).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: Date()) else { return nil }
            return (label: formatter.string(from: date).uppercased(), seconds: daily[Self.dayKey(date)] ?? 0, today: back == 0)
        }
    }
    /// Days in a row with at least one minute of music. Today only counts if it already has music; yesterday keeps the streak alive.
    var streak: Int {
        let calendar = Calendar.current
        var day = Date()
        if (daily[Self.dayKey(day)] ?? 0) < 60 { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        var count = 0
        while (daily[Self.dayKey(day)] ?? 0) >= 60, count < 400 {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }
    var favoriteHour: Int? {
        guard let best = hourly.enumerated().max(by: { $0.element < $1.element }), best.element >= 60 else { return nil }
        return best.offset
    }
    /// Average per day over the days that have music (last 30).
    var averageSecondsPerDay: Double {
        let recent = daily.sorted { $0.key > $1.key }.prefix(30).map { $0.value }.filter { $0 > 0 }
        return recent.isEmpty ? 0 : recent.reduce(0, +) / Double(recent.count)
    }
    var distinctArtists: Int { Set(tracks.values.flatMap { Self.artists(in: $0.artist).map { ArtistCredit.key($0) } }).count }
    func recentSongs(_ limit: Int) -> [TrackStat] { Array(tracks.values.sorted { $0.last > $1.last }.prefix(limit)) }
    var totalPlays: Int {
        var total = 0
        for stat in tracks.values { total += stat.plays }
        return total
    }

    func topSongs(_ limit: Int) -> [TrackStat] {
        let sorted = tracks.values.sorted { first, second in
            if first.plays != second.plays { return first.plays > second.plays }
            return first.seconds > second.seconds
        }
        return Array(sorted.prefix(limit))
    }

    /// Individual artists of a credit: "Bad Bunny, Myke Towers" counts for both, " - Topic" and unknown credits are cleaned or ignored.
    nonisolated static func artists(in credit: String) -> [String] {
        let cleaned = credit.replacingOccurrences(of: #"(?i)\s*-\s*topic$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let low = cleaned.lowercased()
        if low.isEmpty || low.contains("archivo local") || low.contains("desconocido") || low.contains("unknown") || low.hasPrefix("descargadas") { return [] }
        return ArtistCredit.names(cleaned).filter { !$0.isEmpty }
    }
    func topArtists(_ limit: Int) -> [ArtistStat] {
        var names: [String: String] = [:]
        var plays: [String: Int] = [:]
        var seconds: [String: Double] = [:]
        for stat in tracks.values {
            for name in Self.artists(in: stat.artist) {
                let key = ArtistCredit.key(name)
                names[key] = names[key] ?? name
                plays[key, default: 0] += stat.plays
                seconds[key, default: 0] += stat.seconds
            }
        }
        var out: [ArtistStat] = []
        for (key, name) in names {
            out.append(ArtistStat(id: key, name: name, plays: plays[key] ?? 0, seconds: seconds[key] ?? 0))
        }
        out.sort { $0.seconds > $1.seconds }
        return Array(out.prefix(limit))
    }

    /// Weighted random order: songs by artists you listen to most (and songs you replay) tend to come earlier.
    /// Efraimidis-Spirakis sampling: key = random^(1/weight), highest keys first.
    /// Fix 4: the "Reproducir mas / menos" marks weigh even with stats or smart shuffle turned off.
    func weightedOrder(_ list: [Song]) -> [Song] {
        let biasMap = PlayBiasStore.load()
        guard Self.enabled, Self.smartShuffle, (!tracks.isEmpty || !artistVisits.isEmpty) else {
            guard !biasMap.isEmpty else { return list.shuffled() }
            return list.map { (song: $0, key: pow(Double.random(in: 0.0001...1.0), 1.0 / PlayBiasStore.weight(biasMap[$0.id] ?? 0))) }
                .sorted { $0.key > $1.key }.map { $0.song }
        }
        var artistSeconds: [String: Double] = [:]
        for stat in tracks.values { for name in Self.artists(in: stat.artist) { artistSeconds[ArtistCredit.key(name), default: 0] += stat.seconds } }
        let factors = explorationFactors()
        let maxArtist = max(1, artistSeconds.values.max() ?? 1)
        var keyed: [(song: Song, key: Double)] = []
        for song in list {
            let own = tracks[Self.key(title: song.displayTitle, artist: song.displayArtist)]
            let artistShare = (Self.artists(in: song.displayArtist).map { artistSeconds[ArtistCredit.key($0)] ?? 0 }.max() ?? 0) / maxArtist
            let songShare = min(1.0, Double(own?.plays ?? 0) / 10.0)
            let weight = (1.0 + 3.0 * artistShare + 2.0 * songShare) * Self.tasteFactor(own) * Self.explorationFactor(song.displayArtist, factors: factors) * PlayBiasStore.weight(biasMap[song.id] ?? 0)
            let random = Double.random(in: 0.0001...1.0)
            keyed.append((song: song, key: pow(random, 1.0 / weight)))
        }
        keyed.sort { $0.key > $1.key }
        return keyed.map { $0.song }
    }

    /// 0.5.7: el factor «gusto aprendido» — lo que SALTAS pesa en contra; terminar canciones y
    /// repetirlas a favor. Sigue siendo aleatorio (Efraimidis-Spirakis): solo cambian los pesos.
    private static func tasteFactor(_ own: TrackStat?) -> Double {
        guard let own else { return 1.0 }
        let skipPenalty = 1.0 / (1.0 + 0.6 * Double(own.skips))
        let finishBoost = 1.0 + 0.8 * min(1.0, Double(own.finishes) / 5.0)
        let replayBoost = 1.0 + 1.2 * min(1.0, Double(own.replays) / 3.0)
        return skipPenalty * finishBoost * replayBoost
    }

    /// 0.5.7 (petición suya: recomendaciones según sus gustos): ordena una lista ONLINE por el
    /// gusto aprendido de forma DETERMINISTA (sin azar: es una lista visible, no puede bailar en
    /// cada pintado). Empate → se conserva el orden que traía de YouTube. Sin estadísticas aún,
    /// la lista queda igual.
    func tasteOrderedOnline(_ list: [OnlineTrack]) -> [OnlineTrack] {
        guard Self.enabled, Self.smartShuffle, (!tracks.isEmpty || !artistVisits.isEmpty) else { return list }
        var artistSeconds: [String: Double] = [:]
        for stat in tracks.values { for name in Self.artists(in: stat.artist) { artistSeconds[ArtistCredit.key(name), default: 0] += stat.seconds } }
        let factors = explorationFactors()
        let maxArtist = max(1, artistSeconds.values.max() ?? 1)
        // 0.5.8 (error de compilación): los pesos se calculan AQUÍ, en el contexto aislado del
        // actor. El comparador de sorted es NO aislado en Swift 6: no puede tocar `tracks` ni
        // llamar a `Self.tasteFactor`. El cierre solo lee este diccionario local (tipo valor).
        var weightByID: [String: Double] = [:]
        weightByID.reserveCapacity(list.count)
        for track in list {
            let own = tracks[Self.key(title: track.title, artist: track.artist)]
            let artistShare = (Self.artists(in: track.artist).map { artistSeconds[ArtistCredit.key($0)] ?? 0 }.max() ?? 0) / maxArtist
            let songShare = min(1.0, Double(own?.plays ?? 0) / 10.0)
            weightByID[track.id] = (1.0 + 3.0 * artistShare + 2.0 * songShare) * Self.tasteFactor(own) * Self.explorationFactor(track.artist, factors: factors)
        }
        return list.enumerated().sorted { a, b in
            let wa = weightByID[a.element.id] ?? 0, wb = weightByID[b.element.id] ?? 0
            return wa == wb ? a.offset < b.offset : wa > wb
        }.map { $0.element }
    }

    /// 0.5.7 (petición suya: que el aleatorio elija según SUS gustos en toda la app): el mismo
    /// orden ponderado para pistas ONLINE (botones «Aleatorio» del streaming).
    func weightedOrderOnline(_ list: [OnlineTrack]) -> [OnlineTrack] {
        guard Self.enabled, Self.smartShuffle, (!tracks.isEmpty || !artistVisits.isEmpty) else { return list.shuffled() }
        var artistSeconds: [String: Double] = [:]
        for stat in tracks.values { for name in Self.artists(in: stat.artist) { artistSeconds[ArtistCredit.key(name), default: 0] += stat.seconds } }
        let factors = explorationFactors()
        let maxArtist = max(1, artistSeconds.values.max() ?? 1)
        var keyed: [(track: OnlineTrack, key: Double)] = []
        for track in list {
            let own = tracks[Self.key(title: track.title, artist: track.artist)]
            let artistShare = (Self.artists(in: track.artist).map { artistSeconds[ArtistCredit.key($0)] ?? 0 }.max() ?? 0) / maxArtist
            let songShare = min(1.0, Double(own?.plays ?? 0) / 10.0)
            let weight = (1.0 + 3.0 * artistShare + 2.0 * songShare) * Self.tasteFactor(own) * Self.explorationFactor(track.artist, factors: factors)
            keyed.append((track: track, key: pow(Double.random(in: 0.0001...1.0), 1.0 / weight)))
        }
        keyed.sort { $0.key > $1.key }
        return keyed.map { $0.track }
    }
}

struct StatsView: View {
    @ObservedObject var stats: ListeningStats
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @AppStorage("statsEnabled") private var statsEnabled = true
    @AppStorage("smartShuffle") private var smartShuffle = true
    @State private var confirmReset = false
    /// 4.0.0 b185 (BUILD 8): entrada al Wrapped desde Estadísticas.
    @State private var wrappedOpen = false
    @State private var wrappedReport: WrappedReport?

    private func hours(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes >= 60 { return "\(minutes / 60) h \(minutes % 60) min" }
        return "\(minutes) min"
    }
    private func cover(title: String, artist: String) -> UIImage? {
        let key = ListeningStats.key(title: title, artist: artist)
        guard let song = library.songs.first(where: { ListeningStats.key(title: $0.displayTitle, artist: $0.displayArtist) == key }) else { return nil }
        return library.artwork[song.id]
    }
    /// Fix 4: manual "Reproducir mas / menos" mark of the library song that matches a stat row (0 = unmarked).
    private func biasMark(title: String, artist: String) -> Int {
        let key = ListeningStats.key(title: title, artist: artist)
        guard let song = library.songs.first(where: { ListeningStats.key(title: $0.displayTitle, artist: $0.displayArtist) == key }) else { return 0 }
        return library.playBias[song.id] ?? 0
    }
    private func artistCover(_ name: String) -> UIImage? {
        let wanted = ArtistCredit.key(name)
        let candidates = stats.topSongs(200).filter { ListeningStats.artists(in: $0.artist).contains { ArtistCredit.key($0) == wanted } }
        for stat in candidates { if let image = cover(title: stat.title, artist: stat.artist) { return image } }
        return nil
    }

    private var hero: some View {
        let top = stats.topSongs(1).first
        let topImage = top.flatMap { cover(title: $0.title, artist: $0.artist) }
        return ZStack(alignment: .bottomLeading) {
            if let topImage {
                Image(uiImage: topImage).resizable().scaledToFill().frame(height: 210).blur(radius: 36).opacity(0.55).clipped()
            }
            LinearGradient(colors: [accent.opacity(0.18), Color.black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TIEMPO ESCUCHADO").font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                    Text(hours(stats.totalSeconds)).font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(accent).minimumScaleFactor(0.6).lineLimit(1)
                    Text("\(stats.totalPlays) reproducciones").font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    if let top {
                        Text("Número 1: \(top.title)").font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let top {
                    CoverView(image: topImage, size: 110, accent: accent)
                        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
                        .accessibilityLabel(L("Carátula de ") + top.title)
                }
            }.padding(18)
        }
        .frame(height: 210).clipShape(RoundedRectangle(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26).stroke(Color.white.opacity(0.1), lineWidth: 1))
    }

    private func tile(_ icon: String, _ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(.subheadline).foregroundStyle(accent)
            Text(value).font(.system(.title3, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18))
    }
    private var weekCard: some View {
        let days = stats.lastDays(7)
        let most = max(60, days.map { $0.seconds }.max() ?? 60)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Esta semana").font(.title3.weight(.bold))
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array(days.enumerated()), id: \.offset) { pair in
                    VStack(spacing: 6) {
                        Text(pair.element.seconds >= 60 ? "\(Int(pair.element.seconds / 60))" : "").font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        Capsule().fill(pair.element.today ? accent : accent.opacity(0.45))
                            .frame(height: max(4, 90 * CGFloat(pair.element.seconds / most)))
                        Text(pair.element.label).font(.caption2.weight(pair.element.today ? .bold : .regular)).foregroundStyle(pair.element.today ? accent : .secondary)
                    }.frame(maxWidth: .infinity)
                }
            }.frame(height: 132, alignment: .bottom)
            Text("Minutos escuchados cada día.").font(.caption2).foregroundStyle(.secondary)
        }.padding(14).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18))
    }
    private var summaryGrid: some View {
        let hour = stats.favoriteHour
        return LazyVGrid(columns: IOSOnMac.columns(12, minimum: 200), spacing: 12) {
            tile("sun.max", hours(stats.secondsToday), L("Hoy"))
            tile("flame", stats.streak == 1 ? L("1 día") : LF("%lld días", stats.streak), L("Racha escuchando"))
            tile("clock", hour.map { String(format: "%02d:00", $0) } ?? "-", L("Tu hora favorita"))
            tile("chart.line.uptrend.xyaxis", hours(stats.averageSecondsPerDay), L("Media por día"))
            tile("music.note", "\(stats.tracks.count)", L("Canciones distintas"))
            tile("person.2", "\(stats.distinctArtists)", L("Artistas distintos"))
        }
    }
    private var recentList: some View {
        let recent = stats.recentSongs(5)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Escuchadas hace poco").font(.title3.weight(.bold))
            ForEach(Array(recent.enumerated()), id: \.offset) { pair in
                HStack(spacing: 12) {
                    CoverView(image: cover(title: pair.element.title, artist: pair.element.artist), size: 44, accent: accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pair.element.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(pair.element.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(pair.element.last, style: .relative).font(.caption2).foregroundStyle(.secondary)
                }.padding(10).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 16))
            }
            if recent.isEmpty { Text("Aún no hay datos.").foregroundStyle(.secondary) }
        }
    }

    private var artistsRow: some View {
        let artists = stats.topArtists(10)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Artistas más escuchados").font(.title3.weight(.bold))
            if artists.isEmpty {
                Text("Aún no hay datos. Escucha música y vuelve.").foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(Array(artists.enumerated()), id: \.element.id) { pair in
                            VStack(spacing: 6) {
                                ZStack(alignment: .topLeading) {
                                    CoverView(image: artistCover(pair.element.name), size: 96, accent: accent, round: true)
                                    Text("\(pair.offset + 1)").font(.caption.weight(.bold)).foregroundStyle(.black)
                                        .frame(width: 24, height: 24).background(accent, in: Circle())
                                }
                                Text(pair.element.name.isEmpty ? L("Artista desconocido") : pair.element.name).font(.caption.weight(.semibold)).lineLimit(1).frame(width: 96)
                                Text(hours(pair.element.seconds)).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private var songsList: some View {
        let songs = stats.topSongs(10)
        let most = Double(max(1, songs.first?.plays ?? 1))
        return VStack(alignment: .leading, spacing: 10) {
            Text("Canciones más escuchadas").font(.title3.weight(.bold))
            ForEach(Array(songs.enumerated()), id: \.offset) { pair in
                let item = pair.element
                HStack(spacing: 12) {
                    Text("\(pair.offset + 1)").font(.headline.monospacedDigit()).foregroundStyle(pair.offset < 3 ? accent : .secondary).frame(width: 24)
                    CoverView(image: cover(title: item.title, artist: item.artist), size: 52, accent: accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(item.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        GeometryReader { geo in
                            Capsule().fill(Color.white.opacity(0.08)).overlay(alignment: .leading) {
                                Capsule().fill(accent).frame(width: geo.size.width * CGFloat(Double(item.plays) / most))
                            }
                        }.frame(height: 4)
                    }
                    Text("\(item.plays)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    let mark = biasMark(title: item.title, artist: item.artist)
                    if mark != 0 {
                        Image(systemName: mark > 0 ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                            .font(.caption).foregroundStyle(mark > 0 ? accent : Color.secondary)
                            .accessibilityLabel(mark > 0 ? L("Reproducir más") : L("Reproducir menos"))
                    }
                }
                .padding(10).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 16))
            }
            if songs.isEmpty { Text("Aún no hay datos.").foregroundStyle(.secondary) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Guardar estadísticas de escucha", isOn: $statsEnabled)
                    Toggle("Aleatorio inteligente", isOn: $smartShuffle).disabled(!statsEnabled)
                    Text("Se guardan solo en este iPhone: qué canciones y artistas escuchas y durante cuánto tiempo. No se envían a ningún sitio. El aleatorio inteligente pone antes las canciones de tus artistas más escuchados.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Mantén pulsada una canción de tu biblioteca y elige \"Reproducir más\" o \"Reproducir menos\": saldrá más o menos en el aleatorio y quedará marcada aquí.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(14).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18))
                if statsEnabled {
                    if WrappedReport.inSeason, stats.totalPlays > 0 {
                        Button {
                            if let r = WrappedReport.build(stats: stats, library: library) { wrappedReport = r; wrappedOpen = true }
                        } label: { WrappedBannerLabel(accent: accent, year: WrappedReport.seasonYear()) }
                            .buttonStyle(.plain)
                    }
                    hero
                    YaxTastePanel(stats: stats, accent: accent)
                    summaryGrid
                    weekCard
                    StatsExtras(stats: stats, accent: accent)
                    Button {
                        let local = library.songs.filter { $0.onlineTrack == nil }
                        let ordered = stats.weightedOrder(local)
                        if let first = ordered.first { library.play(first, in: ordered) }
                    } label: {
                        Label("Reproducir mezcla para ti", systemImage: "sparkles").frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                    .disabled(library.songs.filter { $0.onlineTrack == nil }.isEmpty)
                    artistsRow
                    songsList
                    recentList
                    Button("Borrar estadísticas", role: .destructive) { confirmReset = true }.frame(maxWidth: .infinity)
                }
            }.padding(16)
        }
        .background(Color.black)
        .navigationTitle("Estadísticas").tint(accent)
        .fullScreenCover(isPresented: $wrappedOpen) { if let wrappedReport { WrappedView(report: wrappedReport, accent: accent) } }
        .confirmationDialog("¿Borrar todas las estadísticas?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Borrar", role: .destructive) { stats.reset() }
            Button("Cancelar", role: .cancel) {}
        }
    }
}


// MARK: - Yax IA (3.4, petición suya)
/// La locutora de Musyx: monta la cola con TUS estadísticas (más escuchadas de tu biblioteca y del
/// streaming que tienes guardado), la presenta con la voz de síntesis del iPhone y comenta algo
/// distinto cada 2 canciones usando datos reales (escuchas, favoritas, artista).
/// 3.4.3 (petición suya, «no quiero IA real, quiero tu voz»): FUERA Groq, la clave y la síntesis
/// del iPhone. La cola la ordenan tus estadísticas (más escuchadas y favoritas) y la voz de Yax
/// son frases GRABADAS con su voz que van dentro de la app: sin internet, sin claves, sin que
/// nada salga del teléfono y sin coste por uso.
// 3.4.1 (errores de compilación): la clase entera vive en el MainActor y los callbacks llegan
// como testigos nonisolated con salto explícito (3.5: AVAudioPlayerDelegate, mismo patrón).
@MainActor final class YaxDJ: NSObject, ObservableObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    static let shared = YaxDJ()
    @Published private(set) var active = false
    @Published private(set) var speaking = false
    /// 3.4.4: true mientras suena el segmento de Yax IA: la canción espera (en pausa) y el reproductor muestra su carátula.
    @Published private(set) var presenting = false
    private var player: AVAudioPlayer?
    private weak var library: MusicLibrary?
    private var bag = Set<AnyCancellable>()
    private var queueIDs = Set<UUID>()
    /// 3.4.8: contexto de reproducción que la sesión considera suyo (MusicLibrary.playContext).
    private var contextStamp: UUID?
    private var songsPlayed = 0
    private var duckRestore: Double?
    private var duckOnline = false
    private var pendingNext: Song?
    private var pendingQueue: [Song]?

    // MARK: Ajustes (Ajustes > Yax)
    static let streamingKey = "yaxStreaming"
    static let hueKey = "yaxHue"
    /// Tono elegido en Ajustes; el reproductor lo usa SOLO mientras la sesión Yax está activa.
    var tint: Color {
        let hue = UserDefaults.standard.object(forKey: Self.hueKey) as? Double ?? 0.78
        return Color(hue: hue, saturation: 0.6, brightness: 0.9)
    }
    struct HueChoice { let name: String; let hue: Double }
    static let hueChoices: [HueChoice] = [
        HueChoice(name: "Lila", hue: 0.78), HueChoice(name: "Rosa", hue: 0.95), HueChoice(name: "Azul", hue: 0.60),
        HueChoice(name: "Menta", hue: 0.42), HueChoice(name: "Naranja", hue: 0.07), HueChoice(name: "Marfil", hue: 0.12)
    ]

    private override init() { super.init() }

    /// La tarjeta de Radios alterna la sesión: tocar con sesión en marcha la cierra.
    @MainActor func toggle(library: MusicLibrary) {
        if active { stop() } else { start(library: library) }
    }
    @MainActor func start(library: MusicLibrary) {
        let queue = buildQueue(library: library)
        guard !queue.isEmpty else { return }
        self.library = library
        // 3.5: la cola manda el orden por estadísticas (sin IA); empieza al momento.
        beginSession(library: library, queue: queue)
    }
    @MainActor private func beginSession(library: MusicLibrary, queue: [Song]) {
        guard let first = queue.first, !active else { return }
        active = true; queueIDs = Set(queue.map(\.id)); songsPlayed = 0
        linesUsed = []
        if RadioPlayer.shared.isActive { RadioPlayer.shared.stop() }
        contextStamp = library.playContext
        observe(library)
        // 3.4.4: el saludo suena ANTES de la primera canción (segmento propio); si el clip falta o
        // no se puede reproducir, la canción empieza igual.
        pendingNext = first; pendingQueue = queue
        library.pause()
        if !speakGenerated(for: first, intro: true) {
            pendingNext = nil; pendingQueue = nil
            library.play(first, in: queue)
            contextStamp = library.playContext
        }
    }
    @MainActor func stop() {
        guard active else { return }
        active = false; bag.removeAll()
        player?.stop(); player = nil; synthesizer.stopSpeaking(at: .immediate); speaking = false; presenting = false
        pendingNext = nil; pendingQueue = nil
        restoreVolume()
    }

    /// Cola: lo más escuchado (biblioteca + streaming guardado si está activado en Ajustes) y las
    /// favoritas, barajado por bloques para que no salga siempre el mismo orden.
    private func buildQueue(library: MusicLibrary) -> [Song] {
        let streamingOK = UserDefaults.standard.object(forKey: Self.streamingKey) as? Bool ?? true
        let pool = library.songs.filter { streamingOK || $0.onlineTrack == nil }
        guard !pool.isEmpty else { return [] }
        // 3.4.4 (reporte suyo: «solo pone favoritas, no las más escuchadas ni todas»). Las
        // estadísticas se cruzan por título+artista SIN distinguir mayúsculas ni acentos (antes la
        // comparación exacta fallaba con cualquier diferencia y solo quedaban las favoritas), se
        // recorren todas las escuchadas, y al final entra el RESTO de la biblioteca.
        func norm(_ text: String) -> String {
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var byKey: [String: [Song]] = [:]
        for song in pool {
            let key: String = norm(song.displayTitle) + "|" + norm(song.displayArtist)
            byKey[key, default: []].append(song)
        }
        var top: [Song] = []; var used = Set<UUID>()
        for stat in ListeningStats.shared.topSongs(2000) where stat.plays > 0 {
            let statKey: String = norm(stat.title) + "|" + norm(stat.artist)
            guard let match = byKey[statKey]?.first(where: { !used.contains($0.id) }) else { continue }
            top.append(match); used.insert(match.id)
        }
        // Lo más escuchado abre la cola (bloques de 4 barajados para que el orden cambie cada sesión);
        // detrás van favoritas y el resto de la música, mezcladas.
        var mixed: [Song] = []
        for chunkStart in stride(from: 0, to: top.count, by: 4) {
            mixed.append(contentsOf: top[chunkStart..<min(chunkStart + 4, top.count)].shuffled())
        }
        mixed.append(contentsOf: pool.filter { !used.contains($0.id) }.shuffled())
        // Tope de 400 para no cargar la cola entera de golpe en bibliotecas enormes.
        return Array(mixed.prefix(400))
    }

    private func observe(_ library: MusicLibrary) {
        bag.removeAll()
        library.$currentID.dropFirst().sink { [weak self, weak library] id in
            // Los sinks de Combine llegan desde un contexto no aislado: todo lo que toca el
            // estado aislado va dentro del salto al MainActor.
            Task { @MainActor in
                guard let self, self.active, let library else { return }
                if let id, self.queueIDs.contains(id) {
                    // 3.4.4: la frase ya no suena aquí (con la canción empezada): la lanza
                    // interceptStart ANTES de que la siguiente empiece. Aquí solo se cuenta.
                    self.songsPlayed += 1
                } else if id != nil {
                    // Has puesto algo fuera de la cola de Yax: la sesión cede el control.
                    self.stop()
                }
            }
        }.store(in: &bag)
        // 3.4.8: si eliges reproducir desde otra lista (Canciones, una playlist, un álbum...), la sesión cede el
        // control y el aspecto de Yax IA se va con ella: ya no es su reproducción.
        library.$playContext.dropFirst().sink { [weak self] context in
            Task { @MainActor in
                guard let self, self.active, context != self.contextStamp else { return }
                self.stop()
            }
        }.store(in: &bag)
        // Si pones una radio, la sesión termina (la radio manda en el reproductor).
        RadioPlayer.shared.$station.sink { [weak self] station in
            guard station != nil else { return }
            Task { @MainActor in self?.stop() }
        }.store(in: &bag)
    }

    // MARK: Voz grabada de Yax (3.5)
    /// Saludo al abrir la sesión y frases cortas, GRABADAS con la voz de Yax y dentro de la app
    /// (catálogo de assets). Si falta un clip, no suena y ya (fallo abierto, sin sustituto
    /// robótico: petición suya, «tu voz, no eso»).
    private static let introClip = "yax00"
    /// Clips presentes en el catálogo de assets (se calcula una vez: la biblioteca pregunta en cada tick).
    /// 3.4.5: nombres yaxNN de un rango, con tipos explícitos (las sumas de literales con map hacían que el
    /// compilador no pudiera inferir la expresión en tiempo razonable).
    private static func clipNames(_ range: ClosedRange<Int>) -> [String] {
        var names: [String] = []
        for number in range { names.append(String(format: "yax%02d", number)) }
        return names
    }
    /// Clips presentes en el catálogo de assets (se calcula una vez: la biblioteca pregunta en cada tick).
    private static let availableClips: Set<String> = {
        var found = Set<String>()
        for name in clipNames(0...119) where NSDataAsset(name: name) != nil { found.insert(name) }
        return found
    }()
    /// Frases GENERALES: valen para cualquier canción.
    private static let genericClips: [String] = {
        var names: [String] = clipNames(40...79)
        names.append(contentsOf: clipNames(1...30))
        names.append(contentsOf: clipNames(96...119))
        return names
    }()
    /// Solo si la canción que empieza está en favoritas (disparador real).
    private static let favoriteClips: [String] = {
        var names: [String] = clipNames(31...34)
        names.append(contentsOf: clipNames(80...85))
        return names
    }()
    /// Solo si la canción que empieza tiene 5+ reproducciones en tus estadísticas (disparador real).
    private static let rotationClips: [String] = {
        var names: [String] = clipNames(35...39)
        names.append(contentsOf: clipNames(86...90))
        return names
    }()
    /// 3.4.4: solo si la canción NO figura aún en tus estadísticas (0 reproducciones contadas).
    /// Las grabaciones nuevas (yax40...yax95) solo suenan cuando existen en el catálogo.
    private static let freshClips: [String] = clipNames(91...95)
    /// Frases ya sonadas en ESTA sesión: no se repite ninguna elegible hasta agotar todas las
    /// elegibles. Las condicionadas fuera de su disparador no cuentan ni bloquean.
    private var linesUsed = Set<String>()

    /// 3.4.4: ¿hablará Yax justo antes de esta canción? Lo consulta la biblioteca para NO hacer
    /// crossfade hacia ella (la anterior termina entera, habla Yax y arranca la siguiente).
    func willIntroduce(_ song: Song) -> Bool {
        active && !presenting && queueIDs.contains(song.id) && Self.spokenTitlesEnabled
    }
    // MARK: Frases generadas con el título y el artista (4.0.0 build 3)
    /// Ajuste «yaxSpokenTitles» (por defecto activo): tras el clip grabado, Yax dice una frase construida con el título y
    /// el artista REALES de la canción que va a sonar (sirve para cualquier título o artista, también online).
    static let spokenTitlesKey = "yaxSpokenTitles"
    static var spokenTitlesEnabled: Bool { UserDefaults.standard.object(forKey: spokenTitlesKey) as? Bool ?? true }
    private let synthesizer = AVSpeechSynthesizer()
    private func generatedLine(for song: Song) -> String {
        let title = song.displayTitle, artist = song.displayArtist
        let known = !artist.isEmpty && artist != "Archivo local"
        var options: [String] = known
            ? ["Ahora, \(title), de \(artist).", "Esto es \(title), de \(artist).", "Sigue \(title), de \(artist).", "\(artist) con \(title).", "Te pongo \(title), de \(artist).", "Yax IA te recomienda \(title), de \(artist).", "Voy con \(title). Es de \(artist).", "Atento, ahora viene \(title), de \(artist).", "Suena \(artist). La canción es \(title)."]
            : ["Ahora, \(title).", "Esto es \(title).", "Sigue \(title).", "Te pongo \(title).", "Yax IA te recomienda \(title).", "Atento, ahora viene \(title)."]
        if song.favorite == true { options.append("Una de tus favoritas, \(title).") }
        let key = ListeningStats.enabled ? ListeningStats.shared.topSongs(2000).first(where: { $0.title == title && $0.artist == artist })?.plays ?? 0 : 0
        if key >= 5 { options.append("Otra vez \(title), que te gusta.") }
        return options.randomElement() ?? title
    }
    private func speakGenerated(for song: Song, intro: Bool = false) -> Bool {
        guard Self.spokenTitlesEnabled else { return false }
        let known = !song.displayArtist.isEmpty && song.displayArtist != "Archivo local"
        let text = intro ? "Hola, soy Yax IA. Empezamos con \(song.displayTitle)" + (known ? ", de \(song.displayArtist)." : ".") : generatedLine(for: song)
        let utterance = AVSpeechUtterance(string: text)
        let language = Locale.preferredLanguages.first?.hasPrefix("en") == true ? "en-US" : "es-ES"
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        speaking = true; presenting = true
        synthesizer.delegate = self
        synthesizer.speak(utterance)
        return true
    }
    /// 3.4.4: la biblioteca lo llama ANTES de empezar `song` por su cuenta. true = Yax toma el
    /// relevo: pausa lo que suene, presenta su segmento y al acabar empieza `song`.
    func interceptStart(_ song: Song, library: MusicLibrary) -> Bool {
        guard active, !presenting, queueIDs.contains(song.id) else { return false }
        let name = pickLine(for: song, consume: true)
        _ = name
        guard Self.spokenTitlesEnabled else { return false }
        pendingNext = song; pendingQueue = nil
        library.pause()
        if speakGenerated(for: song) { return true }
        pendingNext = nil
        return false
    }
    /// Elige la siguiente frase SIN decir nada que no sea verdad para la canción que va a empezar.
    /// Solo entran clips que EXISTEN en el catálogo de assets (así se pueden añadir grabaciones
    /// nuevas sin tocar el código: aparecen solas en la rotación).
    private func pickLine(for song: Song, consume: Bool) -> String? {
        func exists(_ name: String) -> Bool { Self.availableClips.contains(name) }
        var pool = Self.genericClips
        if song.favorite == true { pool += Self.favoriteClips }
        let stats = ListeningStats.shared.topSongs(2000)
        let plays = stats.first(where: { $0.title == song.displayTitle && $0.artist == song.displayArtist })?.plays ?? 0
        if plays >= 5 { pool += Self.rotationClips }
        if plays == 0, ListeningStats.enabled { pool += Self.freshClips }
        pool = pool.filter(exists)
        guard !pool.isEmpty else { return nil }
        var unseen = pool.filter { !linesUsed.contains($0) }
        if unseen.isEmpty {
            if consume { for name in pool { linesUsed.remove(name) } }
            unseen = pool
        }
        guard let name = unseen.randomElement() else { return nil }
        if consume { linesUsed.insert(name) }
        return name
    }

    /// 3.4.4 (petición suya, «tiene que poner como la carátula de una canción… y cuando termine de
    /// hablar, empiece a sonar la canción»): Yax habla como un segmento propio. La canción que iba a
    /// sonar se PAUSA, el reproductor muestra la carátula de Yax IA, suena la frase y al terminar
    /// la canción continúa. Antes la frase se solapaba con la canción bajándole el volumen.
    /// Pone la carátula de Yax, suena el clip entero (la canción espera) y al terminar arranca la
    /// canción en espera. false si el clip no existe o no se puede reproducir (nada queda a medias).
    @discardableResult
    private func present(clip name: String) -> Bool {
        guard library != nil, let asset = NSDataAsset(name: name),
              let clip = try? AVAudioPlayer(data: asset.data, fileTypeHint: AVFileType.m4a.rawValue) else { return false }
        clip.delegate = self
        player?.stop()
        player = clip
        speaking = true
        presenting = true
        if !clip.play() { finishSegment(); return true } // si no arranca, se sigue con la canción
        return true
    }
    private func finishSegment() {
        speaking = false
        guard presenting else { return }
        presenting = false
        guard active, let library, let next = pendingNext else { pendingNext = nil; pendingQueue = nil; return }
        let queue = pendingQueue
        pendingNext = nil; pendingQueue = nil
        if let queue { library.play(next, in: queue); contextStamp = library.playContext } else { library.startAfterYax(next) }
    }

    private func restoreVolume() {
        guard let restore = duckRestore, let library else { return }
        library.volume = restore
        if duckOnline { library.online.setVolume(restore); duckOnline = false }
        duckRestore = nil
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            // Tras el clip grabado, la frase con el título y el artista de la canción que viene.
            if self.presenting, let next = self.pendingNext, !self.synthesizer.isSpeaking, self.speakGenerated(for: next) { return }
            self.finishSegment()
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finishSegment() }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finishSegment() }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in self.finishSegment() }
    }
}

/// No chat, no modelo generativo: perfil local visible con señales observadas.
struct YaxTastePanel: View {
    @ObservedObject var stats: ListeningStats
    let accent: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Lo que Yax aprende de ti", systemImage: "sparkles").font(.headline).foregroundStyle(accent)
            Text("Tus gustos cambian contigo. Yax tiene en cuenta lo que escuchas, repites y exploras.")
                .font(.caption).foregroundStyle(.secondary)
            if !ListeningStats.enabled { Text("Aprendizaje pausado: estadísticas desactivadas.").font(.subheadline) }
            else {
                if let top = stats.topArtists(1).first {
                    Label(L("Más tiempo con ") + top.name, systemImage: "headphones").font(.subheadline)
                }
                if let repeated = stats.tracks.values.filter({ $0.replays > 0 }).sorted(by: { $0.replays > $1.replays }).first {
                    Label(repeated.title + " · " + String(repeated.replays) + L(" repeticiones"), systemImage: "repeat").font(.subheadline)
                }
                ForEach(Array(stats.mostVisitedArtists.prefix(3))) { visit in
                    HStack { Text(visit.name).lineLimit(1); Spacer(); Text(String(visit.count) + L(" visitas")).foregroundStyle(.secondary) }.font(.caption)
                }
                if stats.tracks.isEmpty && stats.artistVisits.isEmpty { Text("Escucha música o explora artistas para empezar.").font(.subheadline) }
                Text("La mezcla combina escuchas, repeticiones, saltos y gustos recientes (28 días). Las visitas pesan menos que escuchar. Puedes pausar o borrar los datos en Estadísticas.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
    }
}

/// Solo datos serializables autorizados. Nunca archivos, bookmarks, URLs de audio firmadas ni claves.
struct TasteCloudSnapshot: Codable {
    var tracks: [String: TrackStat]
    var daily: [String: Double]
    var hourly: [Double]
    var visits: [String: ArtistVisit]
    var recentArtists: [String: [String: Double]]
}
/// 4.0.0 build 1 (petición suya): referencia de una canción OFFLINE (archivo en el teléfono).
/// La copia guarda SOLO la referencia (título/artista/álbum), nunca el audio: al restaurar se
/// busca online para no perderla y no gastar espacio guardando los archivos.
struct OfflineCloudSong: Codable {
    var title: String
    var artist: String
    var album: String?
    var favorite: Bool
}
struct OnlineCloudSong: Codable {
    var reference: OnlineTrack
    var favorite: Bool
}
struct EQCloudSnapshot: Codable {
    var enabled: Bool
    var gains: [Double]
    var preamp: Double
    var bass: Double
    var treble: Double
    var versions: [EQVersion]
}
struct SettingsCloudSnapshot: Codable {
    var bools: [String: Bool]
    var strings: [String: String]
    var doubles: [String: Double]
}
struct MusyxCloudSnapshot: Codable {
    var schemaVersion = 1
    var online: [OnlineCloudSong]?
    var saved: [SavedStreamingItem]?
    var eq: EQCloudSnapshot?
    var yax: TasteCloudSnapshot?
    var settings: SettingsCloudSnapshot?
    /// Referencias de canciones offline (sin audio). Opcional: copias viejas no lo traen.
    var offline: [OfflineCloudSong]?
    /// 0.6.3 (petición suya, punto 2): la foto de perfil viaja con la copia de la cuenta Musyx
    /// (JPEG reducido en base64). Opcional: copias viejas no la traen y la restauración la salta.
    var avatarJPEG: String?
}

struct MusyxCloudSelection: Codable, Equatable {
    var online = false
    /// 0.6.3: el ecualizador se copia por defecto (punto 2); en copias viejas se respeta lo guardado.
    var eq = true
    /// 0.6.3: la foto de perfil se copia por defecto (punto 2).
    var avatar = true
    var yax = false
    var settings = false
    /// Referencias de canciones offline (la lista, no el audio).
    var offline = true
    /// 4.0.0 build 1: tolera selecciones guardadas por versiones viejas (sin la clave offline).
    init() {}
    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        eq = try c.decodeIfPresent(Bool.self, forKey: .eq) ?? false
        yax = try c.decodeIfPresent(Bool.self, forKey: .yax) ?? false
        settings = try c.decodeIfPresent(Bool.self, forKey: .settings) ?? false
        offline = try c.decodeIfPresent(Bool.self, forKey: .offline) ?? true
        avatar = try c.decodeIfPresent(Bool.self, forKey: .avatar) ?? true
    }
}
@MainActor enum MusyxCloudData {
    // Allowlist explícita. No se recorre UserDefaults entero: se excluyen tokens, rutas y permisos.
    static let boolKeys = ["hapticsOn", "nudgeEnabled", "smartShuffle", "statsEnabled", "crossfadeEnabled", "yaxStreaming", "view.albumsGrid", "view.artistsGrid"]
    static let stringKeys = ["home.order", "home.hidden", "radio.favorites.v1", "accent", "sort.songs", "sort.albums", "sort.artists", "sort.playlists"]
    static let doubleKeys = ["crossfadeSeconds", "yaxHue"]
    static func capture(_ selection: MusyxCloudSelection, library: MusicLibrary) -> MusyxCloudSnapshot {
        let defaults = UserDefaults.standard
        var config: SettingsCloudSnapshot?
        if selection.settings {
            var bools: [String: Bool] = [:]; var strings: [String: String] = [:]; var doubles: [String: Double] = [:]
            for key in boolKeys where defaults.object(forKey: key) != nil { bools[key] = defaults.bool(forKey: key) }
            for key in stringKeys { if let value = defaults.string(forKey: key) { strings[key] = value } }
            for key in doubleKeys where defaults.object(forKey: key) != nil { doubles[key] = defaults.double(forKey: key) }
            config = SettingsCloudSnapshot(bools: bools, strings: strings, doubles: doubles)
        }
        // 4.0.0 build 1 (corrección): ternarios fuera de la llamada; juntos ahogaban al type-checker.
        let snapOnline = selection.online ? library.cloudOnlineSongs() : nil
        let snapSaved = selection.online ? StreamingSavedItems.shared.items : nil
        let snapEQ = selection.eq ? library.cloudEQSnapshot() : nil
        let snapYax = selection.yax ? ListeningStats.shared.cloudTasteSnapshot() : nil
        let snapOffline = selection.offline ? library.cloudOfflineSongs() : nil
        let snapAvatar = selection.avatar ? MusyxCloudData.avatarJPEGForCloud() : nil
        return MusyxCloudSnapshot(online: snapOnline, saved: snapSaved, eq: snapEQ, yax: snapYax,
                                  settings: config, offline: snapOffline, avatarJPEG: snapAvatar)
    }
    /// 0.6.3 (punto 2): la foto de perfil se reduce a 256 px y se comprime antes de viajar,
    /// para que la copia siga cabiendo en una instantánea. Sin foto, no se envía nada.
    static func avatarJPEGForCloud() -> String? {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("musyx-profile-avatar.jpg")
        guard let raw = try? Data(contentsOf: url), let image = UIImage(data: raw) else { return nil }
        let maxSide: CGFloat = 256
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let target = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        let small = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let jpeg = small.jpegData(compressionQuality: 0.75), jpeg.count <= 200_000 else { return nil }
        return jpeg.base64EncodedString()
    }
    /// Preflight antes de enviar: límite claro y codificación completa, sin uploads parciales.
    static func encoded(_ snapshot: MusyxCloudSnapshot, maximumBytes: Int = 1_048_576) throws -> Data {
        guard snapshot.schemaVersion == 1 else { throw CocoaError(.coderReadCorrupt) }
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= maximumBytes else { throw CloudDataError.tooLarge }
        return data
    }
    static func decode(_ data: Data, maximumBytes: Int = 1_048_576) throws -> MusyxCloudSnapshot {
        guard data.count <= maximumBytes else { throw CloudDataError.tooLarge }
        let snapshot = try JSONDecoder().decode(MusyxCloudSnapshot.self, from: data)
        guard snapshot.schemaVersion == 1 else { throw CocoaError(.coderReadCorrupt) }
        return snapshot
    }
    enum CloudDataError: LocalizedError {
        case tooLarge
        var errorDescription: String? { L("La copia supera el tamaño permitido. Elige menos categorías y vuelve a intentarlo.") }
    }
    /// 4.0.0 build 1 (petición suya): las referencias offline de la copia se buscan online al
    /// restaurar (sin bajar audio). Devuelve (encontradas, total) para mostrarlo en pantalla.
    static func restoreOfflineRefs(_ snapshot: MusyxCloudSnapshot, selection: MusyxCloudSelection,
                                   library: MusicLibrary) async -> (Int, Int) {
        guard selection.offline, let refs = snapshot.offline, !refs.isEmpty else { return (0, 0) }
        return await library.restoreCloudOfflineRefs(refs)
    }
    static func restore(_ snapshot: MusyxCloudSnapshot, selection: MusyxCloudSelection, library: MusicLibrary) throws {
        guard snapshot.schemaVersion == 1 else { throw CocoaError(.coderReadCorrupt) }
        if selection.online {
            if let online = snapshot.online { try library.restoreCloudOnlineSongs(online) }
            if let saved = snapshot.saved { StreamingSavedItems.shared.restoreCloudItems(saved) }
        }
        if selection.eq, let eq = snapshot.eq { library.restoreCloudEQ(eq) }
        if selection.yax, let yax = snapshot.yax { ListeningStats.shared.restoreCloudTaste(yax) }
        if selection.settings, let config = snapshot.settings {
            let defaults = UserDefaults.standard
            for (key, value) in config.bools where boolKeys.contains(key) { defaults.set(value, forKey: key) }
            for (key, value) in config.strings where stringKeys.contains(key) { defaults.set(value, forKey: key) }
            for (key, value) in config.doubles where doubleKeys.contains(key) && value.isFinite {
                defaults.set(key == "crossfadeSeconds" ? min(15, max(1, value)) : min(1, max(0, value)), forKey: key)
            }
            if let enabled = config.bools["crossfadeEnabled"] { library.crossfadeEnabled = enabled }
            if let value = config.doubles["crossfadeSeconds"], value.isFinite { library.crossfadeSeconds = min(15, max(1, value)) }
        }
        // 0.6.3 (punto 2): la foto de perfil de la copia vuelve a este móvil.
        if selection.avatar, let base64 = snapshot.avatarJPEG, let jpeg = Data(base64Encoded: base64), jpeg.count <= 400_000 {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try? jpeg.write(to: support.appendingPathComponent("musyx-profile-avatar.jpg"), options: .atomic)
        }
    }
}

#if DEBUG && targetEnvironment(simulator) && MUSYX_VISUAL_TEST
extension ListeningStats {
    func seedInicioPreview(_ song: Song, plays: Int) {
        let key = Self.key(title: song.displayTitle, artist: song.displayArtist)
        var entry = TrackStat(title: song.displayTitle, artist: song.displayArtist)
        entry.plays = plays; entry.seconds = Double(plays * 120)
        entry.byYear[String(WrappedReport.seasonYear())] = YearSplit(plays: plays, seconds: entry.seconds)
        tracks[key] = entry
    }
}
#endif
