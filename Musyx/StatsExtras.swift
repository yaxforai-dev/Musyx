import Foundation
import SwiftUI
import Charts

// MusiX 3.0.0 alpha 1: estadísticas más completas e interactivas.
// Se apoyan en los mismos datos locales de ListeningStats (días, horas, canciones, artistas). No se envía nada.

struct StatsExtras: View {
    @ObservedObject var stats: ListeningStats
    let accent: Color
    @State private var range = 14
    @State private var selectedDay: String?
    @State private var selectedHour: Int?
    @State private var selectedArtist: String?

    private struct DayPoint: Identifiable { let id: String; let date: Date; let minutes: Double }
    private func points() -> [DayPoint] {
        let calendar = Calendar.current
        return (0..<range).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: Date()) else { return nil }
            let key = ListeningStats.dayKey(date)
            return DayPoint(id: key, date: date, minutes: (stats.daily[key] ?? 0) / 60)
        }
    }
    private func minutesText(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
    }
    private var dayDetail: String {
        let list = points()
        if let selectedDay, let p = list.first(where: { $0.id == selectedDay }) {
            let f = DateFormatter(); f.dateFormat = "EEEE d MMM"
            return f.string(from: p.date).capitalized + ": " + minutesText(p.minutes)
        }
        let total = list.reduce(0) { $0 + $1.minutes }
        return String(format: L("Total %lld días: %@ · media %@ al día"), range, minutesText(total), minutesText(total / Double(max(1, range))))
    }
    private var daysCard: some View {
        let list = points()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tiempo por día").font(.headline)
                Picker("Periodo", selection: $range) {
                    Text("7 d").tag(7); Text("14 d").tag(14); Text("30 d").tag(30)
                }.pickerStyle(.segmented).frame(width: 170)
            }
            Text(dayDetail).font(.caption).foregroundStyle(.secondary).animation(.easeInOut(duration: 0.2), value: selectedDay)
            Chart(list) { p in
                BarMark(x: .value("Día", p.date, unit: .day), y: .value("Minutos", p.minutes))
                    .foregroundStyle(selectedDay == nil || selectedDay == p.id ? accent : accent.opacity(0.3))
                    .cornerRadius(4)
            }
            .chartXSelection(value: Binding<Date?>(get: { nil }, set: { date in
                if let date { selectedDay = ListeningStats.dayKey(date) } else { selectedDay = nil }
            }))
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 170)
            .animation(.easeInOut(duration: 0.25), value: range)
            Text("Toca o arrastra sobre las barras para ver un día.").font(.caption2).foregroundStyle(.secondary)
        }.padding(14).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18))
    }
    private var hoursCard: some View {
        let values = stats.hourly
        let maxValue = max(1, values.max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            Text("A qué hora escuchas").font(.headline)
            Group {
                if let h = selectedHour, h >= 0, h < 24 {
                    Text(String(format: L("%02d:00 a %02d:59: %@ en total"), h, h, minutesText(values[h] / 60)))
                } else if let fav = stats.favoriteHour {
                    Text(String(format: L("Tu hora favorita: %02d:00"), fav))
                } else { Text("Aún no hay datos.") }
            }.font(.caption).foregroundStyle(.secondary)
            Chart(0..<24, id: \.self) { h in
                BarMark(x: .value("Hora", h), y: .value("Min", values[h] / 60))
                    .foregroundStyle(selectedHour == nil || selectedHour == h ? accent : accent.opacity(0.3))
                    .cornerRadius(3)
            }
            .chartXSelection(value: Binding(get: { selectedHour }, set: { selectedHour = $0 }))
            .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) }
            .chartYScale(domain: 0...(maxValue / 60 * 1.1 + 1))
            .frame(height: 140)
        }.padding(14).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18))
    }
    private var artistsCard: some View {
        let top = stats.topArtists(6)
        let total = max(1, top.reduce(0) { $0 + $1.seconds })
        return VStack(alignment: .leading, spacing: 10) {
            Text("Reparto por artista").font(.headline)
            if top.isEmpty {
                Text("Aún no hay datos.").font(.caption).foregroundStyle(.secondary)
            } else {
                let selected = top.first(where: { $0.id == selectedArtist })
                HStack(spacing: 16) {
                    Chart(top) { artist in
                        SectorMark(angle: .value("Tiempo", artist.seconds), innerRadius: .ratio(0.6), angularInset: 2)
                            .cornerRadius(4)
                            .foregroundStyle(by: .value("Artista", artist.name))
                            .opacity(selectedArtist == nil || selectedArtist == artist.id ? 1 : 0.35)
                    }
                    .chartLegend(.hidden)
                    .frame(width: 140, height: 140)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(top) { artist in
                            Button { withAnimation(.easeInOut(duration: 0.2)) { selectedArtist = selectedArtist == artist.id ? nil : artist.id } } label: {
                                HStack {
                                    Text(artist.name).font(.caption.weight(selectedArtist == artist.id ? .bold : .regular)).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text("\(Int((artist.seconds / total * 100).rounded())) %").font(.caption2).foregroundStyle(.secondary)
                                }.foregroundStyle(.primary)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if let selected {
                    Text("\(selected.name): \(minutesText(selected.seconds / 60)) y \(selected.plays) reproducciones").font(.caption).foregroundStyle(accent)
                } else {
                    Text("Toca un artista para destacarlo.").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }.padding(14).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18))
    }
    private var highlights: some View {
        let songs = stats.topSongs(1).first
        let avg = stats.averageSecondsPerDay / 60
        let bestKey = stats.daily.max(by: { $0.value < $1.value })
        return LazyVGrid(columns: IOSOnMac.columns(nil, minimum: 200), spacing: 10) {
            tile("flame.fill", "Racha", "\(stats.streak) días")
            tile("person.2.fill", "Artistas distintos", "\(stats.distinctArtists)")
            tile("clock.fill", "Media diaria", minutesText(avg))
            tile("trophy.fill", "Mejor día", bestKey.map { minutesText($0.value / 60) } ?? "-")
            tile("music.note", "Canción más escuchada", songs?.title ?? "-")
            tile("sun.max.fill", "Hoy", minutesText(stats.secondsToday / 60))
        }
    }
    private func tile(_ icon: String, _ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).foregroundStyle(accent)
            Text(value).font(.system(.headline, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 16))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            highlights
            daysCard
            hoursCard
            artistsCard
        }
    }
}
// MARK: - Wrapped (4.0.0 b185, BUILD 8 punto 1, petición suya: «Wrapped de Musyx», «tipo el de spoty»)
// Historias a pantalla completa con tu año de escucha, con tarjeta compartible por diapositiva.
// Solo datos locales de ListeningStats; nada sale del iPhone salvo la imagen que él decida compartir.
// HONESTIDAD DE DATOS: los minutos por día se conservaban solo 120 días (desde b185, 400): si el
// teléfono no tiene enero, los minutos dicen «en los últimos N días» y no «en 2026». Los tops no
// guardan fecha por escucha: son los totales de siempre y su diapositiva lo dice. Desde b185 se
// guardan plays/segundos por año (TrackStat.byYear): el Wrapped 2027 será exacto.
struct WrappedReport {
    struct SongRow { let title: String; let artist: String; let plays: Int; let cover: UIImage? }
    struct ArtistRow { let name: String; let seconds: Double; let cover: UIImage?; let share: Int; let topSong: String }
    let year: Int
    let periodLabel: String
    let minutes: Int
    let daysWithMusic: Int
    let bestDayText: String?
    let longestStreak: Int
    let favoriteHour: Int?
    let distinctSongs: Int
    let topSongs: [SongRow]
    let topArtists: [ArtistRow]
    let replay: (row: SongRow, count: Int)?
    // b189: más historias, siempre con datos reales del teléfono.
    let monthly: [(month: Int, minutes: Int)]
    let bestWeekday: String?
    let archetype: (title: String, icon: String, detail: String)?
    let quiz: (options: [String], answer: Int)?
    let topGenres: [String]
    let topArtistShare: Int?
    // b203 (BUILD 10): historias nuevas del Wrapped al estilo del vídeo de referencia.
    /// Primera canción guardada del año: la de fecha más antigua entre las que suenan ese año.
    let firstSong: (row: SongRow, dateText: String)?
    let distinctArtists: Int

    /// Temporada del Wrapped: del 1 de diciembre al 31 de enero.
    static var inSeason: Bool {
        let c = Calendar.current.dateComponents([.month], from: Date())
        return c.month == 12 || c.month == 1
    }
    /// En enero el Wrapped es del año que acaba de terminar.
    static func seasonYear() -> Int {
        let c = Calendar.current.dateComponents([.year, .month], from: Date())
        let y = c.year ?? 2026
        return c.month == 1 ? y - 1 : y
    }
    @MainActor private static func coverFor(library: MusicLibrary, title: String, artist: String) -> UIImage? {
        let key = ListeningStats.key(title: title, artist: artist)
        guard let song = library.songs.first(where: { (song: Song) in ListeningStats.key(title: song.displayTitle, artist: song.displayArtist) == key }) else { return nil }
        return library.artwork[song.id]
    }
    /// @MainActor: ListeningStats y MusicLibrary son del actor principal (b186, error de compilación).
    @MainActor static func build(stats: ListeningStats, library: MusicLibrary) -> WrappedReport? {
        guard ListeningStats.enabled, inSeason else { return nil }
        guard stats.totalPlays > 0 || !stats.daily.isEmpty else { return nil }
        let year = seasonYear()
        let prefix = String(format: "%04d-", year)
        // b187: ventana del año con un pase explícito (sin filter/contains ambiguos: los cierres
        // con $0 sobre Dictionary.Keys confundían la sobrecarga de contains y cascaban errores).
        var pool: [String: Double] = [:]
        for (dayKey, secs) in stats.daily where dayKey.hasPrefix(prefix) { pool[dayKey] = secs }
        // Solo dice «en 2026» si el teléfono guarda datos desde enero; si no, ventana honesta.
        let coversYear = pool.keys.contains(where: { (dayKey: String) in dayKey.hasPrefix(prefix + "01") })
        if !coversYear { pool = stats.daily }
        let minutes = Int(pool.values.reduce(0, +) / 60)
        let periodLabel = coversYear ? "en \(year)" : "en los últimos \(pool.count) días"
        var bestDayText: String?
        if let best = pool.max(by: { (x: (key: String, value: Double), y: (key: String, value: Double)) in x.value < y.value }), best.value >= 60 {
            let p = best.key.split(separator: "-").compactMap { (piece: Substring) in Int(piece) }
            if p.count == 3, (1...12).contains(p[1]) {
                let months = ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"]
                bestDayText = "Tu mejor día: \(p[2]) de \(months[p[1] - 1]) (\(Int(best.value / 60)) min)"
            }
        }
        var dates: [Date] = []
        for dayKey in pool.keys {
            let p = dayKey.split(separator: "-").compactMap { (piece: Substring) in Int(piece) }
            if p.count == 3, let date = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) {
                dates.append(date)
            }
        }
        dates.sort()
        var longest = 0, run = 0
        var prev: Date?
        for date in dates {
            if let prev, Calendar.current.dateComponents([.day], from: prev, to: date).day == 1 { run += 1 } else { run = 1 }
            longest = max(longest, run)
            prev = date
        }
        let top200 = stats.topSongs(200)
        // b203: segundos totales, para el % de cada artista (tarjetas de artista y nº 1).
        var allSeconds = 0.0
        for t in stats.tracks.values { allSeconds += t.seconds }
        let songRows: [SongRow] = stats.topSongs(5).map { (t: TrackStat) in
            SongRow(title: t.title, artist: t.artist, plays: t.plays, cover: coverFor(library: library, title: t.title, artist: t.artist))
        }
        let artistRows: [ArtistRow] = stats.topArtists(5).map { (a: ArtistStat) in
            let stat = top200.first(where: { (t: TrackStat) in
                ListeningStats.artists(in: t.artist).contains { ArtistCredit.key($0) == a.id }
            })
            let share = allSeconds > 0 ? Int((a.seconds / allSeconds * 100).rounded()) : 0
            return ArtistRow(name: a.name, seconds: a.seconds,
                             cover: stat.flatMap { coverFor(library: library, title: $0.title, artist: $0.artist) },
                             share: share, topSong: stat?.title ?? "")
        }
        var replay: (row: SongRow, count: Int)?
        if let stat = stats.tracks.values.filter({ (t: TrackStat) in t.replays > 0 }).max(by: { (x: TrackStat, y: TrackStat) in x.replays < y.replays }) {
            replay = (SongRow(title: stat.title, artist: stat.artist, plays: stat.plays,
                              cover: coverFor(library: library, title: stat.title, artist: stat.artist)), stat.replays)
        }
        let distinctSongs = stats.tracks.values.filter { (t: TrackStat) in t.plays > 0 }.count
        // b203: primera canción del año (la de fecha «last» más antigua entre las que suenan
        // ese año según el desglose byYear; es la primera guardada, no juramos la primera real).
        let yearKey = String(format: "%04d", year)
        var firstStat: TrackStat?
        for t in stats.tracks.values where (t.byYear[yearKey]?.plays ?? 0) > 0 {
            if let cur = firstStat {
                if t.last < cur.last { firstStat = t }
            } else { firstStat = t }
        }
        var firstSong: (row: SongRow, dateText: String)?
        if let f = firstStat {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "es_ES")
            fmt.dateFormat = "d 'de' MMMM 'a las' HH:mm"
            firstSong = (row: SongRow(title: f.title, artist: f.artist, plays: f.plays,
                                      cover: coverFor(library: library, title: f.title, artist: f.artist)),
                         dateText: fmt.string(from: f.last))
        }
        // b203: artistas distintos escuchados (dato real de la biblioteca).
        var artistKeys = Set<String>()
        for t in stats.tracks.values where t.plays > 0 {
            for a in ListeningStats.artists(in: t.artist) { artistKeys.insert(ArtistCredit.key(a)) }
        }
        let distinctArtists = artistKeys.count
        // b189: actividad por mes (dato real: los días guardados del teléfono).
        var monthlySeconds: [Int: Double] = [:]
        for (dayKey, secs) in pool {
            let p = dayKey.split(separator: "-").compactMap { (piece: Substring) in Int(piece) }
            if p.count == 3 { monthlySeconds[p[1], default: 0] += secs }
        }
        let monthly: [(month: Int, minutes: Int)] = (1...12).map { (m: Int) in (month: m, minutes: Int((monthlySeconds[m] ?? 0) / 60)) }
        // b189: día de la semana con más escuchas (dato real).
        var weekdaySeconds: [Int: Double] = [:]
        for (dayKey, secs) in pool {
            let p = dayKey.split(separator: "-").compactMap { (piece: Substring) in Int(piece) }
            if p.count == 3, let date = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) {
                let w = Calendar.current.component(.weekday, from: date)
                weekdaySeconds[w, default: 0] += secs
            }
        }
        var bestWeekday: String?
        if let best = weekdaySeconds.max(by: { (x: (key: Int, value: Double), y: (key: Int, value: Double)) in x.value < y.value }), best.value >= 60, (1...7).contains(best.key) {
            let names = ["domingos", "lunes", "martes", "miércoles", "jueves", "viernes", "sábados"]
            bestWeekday = names[best.key - 1]
        }
        // b189: % de minutos del artista nº 1 (dato real, sobre totales de siempre).
        var topArtistShare: Int?
        if let first = stats.topArtists(1).first, allSeconds > 0 {
            topArtistShare = Int((first.seconds / allSeconds * 100).rounded())
        }
        // b189: personalidad musical, derivada de tus números reales.
        var archetype: (title: String, icon: String, detail: String)?
        if let hour = stats.favoriteHour {
            let title: String
            let icon: String
            switch hour {
            case 0..<6: title = "Noctámbulo"; icon = "moon.stars.fill"
            case 6..<10: title = "Madrugador"; icon = "sunrise.fill"
            case 10..<14: title = "De mediodía"; icon = "sun.max.fill"
            case 14..<20: title = "De tardes"; icon = "sunset.fill"
            default: title = "De noche"; icon = "moon.fill"
            }
            let detail: String
            if let share = topArtistShare, share >= 30, let first = artistRows.first {
                detail = "El \(share)% de tu música fue de \(first.name)"
            } else if let rep = replay, rep.count >= 5 {
                detail = "Repetiste \"\(rep.row.title)\" \(rep.count) veces"
            } else {
                detail = "\(distinctSongs) canciones distintas sonando"
            }
            archetype = (title: title, icon: icon, detail: detail)
        }
        // b189: quiz "adivina tu #1" con opciones reales de tu top (orden determinista).
        var quiz: (options: [String], answer: Int)?
        if top200.count >= 3 {
            let winner = top200[0].title
            let second = top200[1].title
            let third = top200[2].title
            let seed = top200[0].plays % 3
            if seed == 0 { quiz = (options: [winner, second, third], answer: 0) }
            else if seed == 1 { quiz = (options: [second, winner, third], answer: 1) }
            else { quiz = (options: [second, third, winner], answer: 2) }
        }
        // b189: géneros más escuchados (dato real: metadatos de género de tu biblioteca).
        var genrePlays: [String: Int] = [:]
        for t in stats.topSongs(60) {
            let key = ListeningStats.key(title: t.title, artist: t.artist)
            if let song = library.songs.first(where: { (song: Song) in ListeningStats.key(title: song.displayTitle, artist: song.displayArtist) == key }),
               let genre = song.genre, !genre.isEmpty {
                genrePlays[genre, default: 0] += t.plays
            }
        }
        let topGenres = genrePlays.sorted { (x: (key: String, value: Int), y: (key: String, value: Int)) in x.value > y.value }
            .prefix(5).map { (kv: (key: String, value: Int)) in kv.key }
        return WrappedReport(year: year, periodLabel: periodLabel, minutes: minutes,
                             daysWithMusic: pool.count, bestDayText: bestDayText, longestStreak: longest,
                             favoriteHour: stats.favoriteHour,
                             distinctSongs: distinctSongs,
                             topSongs: songRows, topArtists: artistRows, replay: replay,
                             monthly: monthly, bestWeekday: bestWeekday, archetype: archetype,
                             quiz: quiz, topGenres: topGenres, topArtistShare: topArtistShare,
                             firstSong: firstSong, distinctArtists: distinctArtists)
    }
}

/// Tarjeta de entrada al Wrapped (Inicio y Estadísticas).
struct WrappedBannerLabel: View {
    let accent: Color
    let year: Int
    var body: some View {
        HStack(spacing: 14) {
            Image(AppLogoChoice.inAppLogoAsset).resizable().scaledToFit().frame(width: 40, height: 40)
                .padding(9).background(Color.white.opacity(0.16)).clipShape(RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 3) {
                Text("Tu \(year) en Musyx").font(.headline.weight(.bold)).foregroundStyle(.white)
                Text("Tu año en historias: minutos, rachas y tus más escuchadas").font(.caption).foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.white.opacity(0.85))
        }
        .padding(14)
        .background(LinearGradient(colors: [accent, Color(red: 0.0, green: 0.1, blue: 0.28)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 16)
    }
}

private enum WrappedSlide: Equatable {
    case intro, firstSong, minutes, months, streak, hour, arquetipo, quiz, songCount, topSongCard, topSongs, genres, artistCount, artistCard(Int), topArtists, replay, summary, outro
    /// b203: historias con toques propios (quiz y tarjetas de artista que se giran): ahí no van
    /// las zonas invisibles de avance/retroceso para que los toques lleguen a sus botones.
    var needsOwnTaps: Bool {
        switch self {
        case .quiz, .artistCard: return true
        default: return false
        }
    }
    /// 4.0.0 b188: cada historia con su pareja de colores fuertes, estilo Wrapped de Spotify.
    /// b203: ahora tiñen el aura difuminada sobre fondo oscuro (estilo del vídeo de referencia).
    var colors: (Color, Color) {
        switch self {
        case .intro: return (Color(hue: 0.75, saturation: 0.75, brightness: 0.8), Color(hue: 0.58, saturation: 0.9, brightness: 0.45))
        case .firstSong: return (Color(hue: 0.08, saturation: 0.85, brightness: 0.98), Color(hue: 0.95, saturation: 0.8, brightness: 0.6))
        case .minutes: return (Color(hue: 0.05, saturation: 0.85, brightness: 0.95), Color(hue: 0.97, saturation: 0.8, brightness: 0.68))
        case .months: return (Color(hue: 0.42, saturation: 0.8, brightness: 0.78), Color(hue: 0.58, saturation: 0.85, brightness: 0.45))
        case .streak: return (Color(hue: 0.38, saturation: 0.8, brightness: 0.8), Color(hue: 0.52, saturation: 0.85, brightness: 0.5))
        case .hour: return (Color(hue: 0.62, saturation: 0.85, brightness: 0.75), Color(hue: 0.72, saturation: 0.9, brightness: 0.35))
        case .arquetipo: return (Color(hue: 0.83, saturation: 0.7, brightness: 0.9), Color(hue: 0.68, saturation: 0.85, brightness: 0.5))
        case .quiz: return (Color(hue: 0.09, saturation: 0.9, brightness: 0.98), Color(hue: 0.75, saturation: 0.8, brightness: 0.55))
        case .songCount: return (Color(hue: 0.52, saturation: 0.8, brightness: 0.85), Color(hue: 0.62, saturation: 0.85, brightness: 0.5))
        case .topSongCard: return (Color(hue: 0.11, saturation: 0.9, brightness: 1.0), Color(hue: 0.0, saturation: 0.85, brightness: 0.62))
        case .topSongs: return (Color(hue: 0.97, saturation: 0.8, brightness: 0.9), Color(hue: 0.85, saturation: 0.85, brightness: 0.5))
        case .genres: return (Color(hue: 0.93, saturation: 0.75, brightness: 0.9), Color(hue: 0.52, saturation: 0.8, brightness: 0.6))
        case .artistCount: return (Color(hue: 0.7, saturation: 0.75, brightness: 0.85), Color(hue: 0.58, saturation: 0.85, brightness: 0.5))
        case .artistCard: return (Color(hue: 0.78, saturation: 0.6, brightness: 0.95), Color(hue: 0.66, saturation: 0.8, brightness: 0.55))
        case .topArtists: return (Color(hue: 0.48, saturation: 0.8, brightness: 0.85), Color(hue: 0.62, saturation: 0.85, brightness: 0.48))
        case .replay: return (Color(hue: 0.11, saturation: 0.9, brightness: 0.95), Color(hue: 0.04, saturation: 0.9, brightness: 0.68))
        case .summary: return (Color(hue: 0.38, saturation: 0.75, brightness: 0.8), Color(hue: 0.55, saturation: 0.85, brightness: 0.5))
        case .outro: return (Color(hue: 0.58, saturation: 0.85, brightness: 0.9), Color(hue: 0.76, saturation: 0.8, brightness: 0.45))
        }
    }
}

// MARK: - Piezas animadas del Wrapped (b188, escaladas por unit en b189)

/// Entrada de cada elemento: aparece desde abajo con rebote, escalonada por delay.
/// instant = true (compartir imagen o Reducir movimiento): todo visible ya, sin animar.
private struct WrappedEntrance: ViewModifier {
    let delay: Double
    let instant: Bool
    @State private var entered = false
    func body(content: Content) -> some View {
        content
            .opacity(entered ? 1 : 0)
            .offset(y: entered ? 0 : 48)
            .scaleEffect(entered ? 1 : 0.8)
            .onAppear {
                if instant { entered = true } else {
                    withAnimation(.spring(response: 0.55, dampingFraction: 0.75).delay(delay)) { entered = true }
                }
            }
    }
}
private extension View {
    func wrappedEntrance(_ delay: Double, instant: Bool) -> some View {
        modifier(WrappedEntrance(delay: delay, instant: instant))
    }
}

/// Fondo de cada historia (b203, estilo del vídeo de referencia): fondo casi negro con un AURA
/// de color — aros concéntricos muy difuminados arriba y manchas de luz que respiran abajo.
/// Los colores de cada historia tiñen el aura; el texto blanco destaca sobre el oscuro.
private struct WrappedBackdrop: View {
    let slide: WrappedSlide
    let still: Bool
    @State private var drift = false
    @State private var pulse = false
    var body: some View {
        let colors = slide.colors
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let d = min(w, h)
            ZStack {
                Color(red: 0.045, green: 0.045, blue: 0.075)
                // Aros concéntricos difuminados (la firma visual del Wrapped de referencia).
                ZStack {
                    ForEach(0..<4, id: \.self) { i in
                        Circle()
                            .stroke(colors.0.opacity(0.55 - 0.11 * Double(i)), lineWidth: 30)
                            .frame(width: d * (0.42 + 0.3 * CGFloat(i)), height: d * (0.42 + 0.3 * CGFloat(i)))
                    }
                }
                .blur(radius: 44)
                .position(x: w * 0.5, y: h * 0.14)
                .rotationEffect(.degrees(drift ? 10 : -10))
                Circle().fill(colors.1.opacity(0.8)).frame(width: d * 0.95, height: d * 0.95)
                    .blur(radius: 90)
                    .position(x: w * 0.85, y: h * 0.92)
                    .scaleEffect(pulse ? 1.12 : 0.9)
                Circle().fill(colors.0.opacity(0.7)).frame(width: d * 0.85, height: d * 0.85)
                    .blur(radius: 90)
                    .position(x: w * 0.1, y: h * 0.72)
                    .scaleEffect(pulse ? 0.9 : 1.1)
                Circle().fill(Color.white.opacity(0.10)).frame(width: d * 0.5, height: d * 0.5)
                    .blur(radius: 70)
                    .position(x: w * 0.5, y: h * 0.48)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear {
            guard !still else { return }
            withAnimation(.easeInOut(duration: 8).repeatForever(autoreverses: true)) { drift = true }
            withAnimation(.easeInOut(duration: 3.4).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

/// Número grande que cuenta desde cero al entrar.
private struct WrappedCount: View {
    let value: Int
    let instant: Bool
    var size: CGFloat = 116
    @State private var shown = 0.0
    var body: some View {
        Text("\(Int((Double(value) * shown).rounded()))")
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .foregroundStyle(.white).minimumScaleFactor(0.4).lineLimit(1)
            .contentTransition(.numericText(countsDown: false))
            .onAppear {
                if instant || value == 0 { shown = 1 } else {
                    withAnimation(.easeOut(duration: 1.15)) { shown = 1 }
                }
            }
    }
}

/// Barras tipo ecualizador que respiran (minutos).
private struct WrappedBars: View {
    let still: Bool
    var unit: CGFloat = 1
    @State private var on = false
    private let heights: [CGFloat] = [0.35, 0.72, 0.5, 0.95, 0.62, 0.82, 0.44]
    var body: some View {
        HStack(alignment: .bottom, spacing: 10 * unit) {
            ForEach(0..<heights.count, id: \.self) { i in
                RoundedRectangle(cornerRadius: 9 * unit)
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 24 * unit, height: 130 * heights[i] * unit)
                    .scaleEffect(x: 1, y: on ? 1 : 0.5, anchor: .bottom)
                    .animation(still ? nil : .easeInOut(duration: 0.85 + 0.11 * Double(i)).repeatForever(autoreverses: true), value: on)
            }
        }
        .onAppear { on = true }
    }
}

/// Onda que se mueve (canciones).
private struct WrappedWaveShape: Shape {
    var phase: CGFloat
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let mid = rect.height * 0.4
        path.move(to: CGPoint(x: 0, y: mid))
        var x: CGFloat = 0
        while x <= rect.width {
            let y = mid + sin((x / max(1, rect.width)) * .pi * 4 + phase) * 24
            path.addLine(to: CGPoint(x: x, y: y))
            x += 8
        }
        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: rect.height))
        path.closeSubpath()
        return path
    }
}
private struct WrappedWave: View {
    let still: Bool
    @State private var phase: CGFloat = 0
    var body: some View {
        WrappedWaveShape(phase: phase)
            .fill(Color.white.opacity(0.18))
            .frame(height: 200)
            .onAppear {
                guard !still else { return }
                withAnimation(.linear(duration: 5).repeatForever(autoreverses: false)) { phase = .pi * 2 }
            }
    }
}

private struct WrappedPill: View {
    let text: String
    var body: some View {
        Text(text).font(.headline).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.55)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Color.white.opacity(0.22), in: Capsule())
    }
}

private struct WrappedHeadline: View {
    let text: String
    var body: some View {
        Text(text).font(.title3.weight(.black)).tracking(3).foregroundStyle(.white.opacity(0.9))
            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
    }
}

private struct WrappedFooter: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(AppLogoChoice.inAppLogoAsset).resizable().scaledToFit().frame(width: 18, height: 18)
            Text("Musyx").font(.system(size: 15, weight: .bold, design: .serif)).foregroundStyle(.white.opacity(0.9))
        }
    }
}

/// Fila de lista (top canciones / artistas): tarjeta de cristal con rango grande.
private struct WrappedRow: View {
    let rank: Int
    let cover: UIImage?
    let title: String
    let subtitle: String
    let trailing: String
    let accent: Color
    var unit: CGFloat = 1
    var body: some View {
        HStack(spacing: 12 * unit) {
            Text("\(rank)").font(.system(size: 30 * unit, weight: .black, design: .rounded))
                .foregroundStyle(.white.opacity(0.85)).frame(width: 34 * unit)
            CoverView(image: cover, size: 56 * unit, accent: accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Text(trailing).font(.subheadline.weight(.bold)).foregroundStyle(.white)
        }
        .padding(.horizontal, 12 * unit).padding(.vertical, 10 * unit)
        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 18 * unit))
    }
}

/// b192: mide el contenido real de la historia y lo encoge para que quepa en el alto
/// disponible. Antes, si una historia medía más que la pantalla, el ZStack la dibujaba
/// fuera y "se veía cortada" (el ZStack no recorta). Ahora cabe siempre.
private struct WrappedHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 1
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct WrappedFit<Content: View>: View {
    private let content: Content
    @State private var natural: CGFloat = 1
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        GeometryReader { geo in
            content
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { inner in
                    Color.clear.preference(key: WrappedHeightKey.self, value: max(1, inner.size.height))
                })
                .onPreferenceChange(WrappedHeightKey.self) { (h: CGFloat) in natural = h }
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(min(1.0, geo.size.height / max(1, natural)))
        }
    }
}

// MARK: - Historias del Wrapped (b188/b189, todo escalado por unit)

private struct WrappedIntroSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .intro, still: instant)
            WrappedFit {
            VStack(spacing: 20 * unit) {
                Image(AppLogoChoice.inAppLogoAsset).resizable().scaledToFit().frame(width: 110 * unit, height: 110 * unit)
                    .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
                    .wrappedEntrance(0.0, instant: instant)
                Text("Tu \(report.year)\nen Musyx").font(.system(size: 52 * unit, weight: .black, design: .rounded))
                    .foregroundStyle(.white).multilineTextAlignment(.center).minimumScaleFactor(0.6).lineLimit(2)
                    .wrappedEntrance(0.15, instant: instant)
                Text("Tu año, en historias").font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                    .wrappedEntrance(0.3, instant: instant)
                WrappedFooter().wrappedEntrance(0.45, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

private struct WrappedMinutesSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .minutes, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "MINUTOS DE MÚSICA").wrappedEntrance(0.0, instant: instant)
                WrappedCount(value: report.minutes, instant: instant, size: 116 * unit).wrappedEntrance(0.1, instant: instant)
                Text(report.periodLabel).font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                    .wrappedEntrance(0.25, instant: instant)
                WrappedPill(text: report.daysWithMusic == 1 ? "1 día con música" : "\(report.daysWithMusic) días con música")
                    .wrappedEntrance(0.4, instant: instant)
                WrappedBars(still: instant, unit: unit).wrappedEntrance(0.5, instant: instant)
                WrappedFooter().wrappedEntrance(0.6, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// b189: gráfico de actividad por mes (dato real del teléfono).
private struct WrappedMonthsSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    private let initials = ["E", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
    private let monthNames = ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"]
    var body: some View {
        var best = 0
        var bestMonth = 0
        for m in report.monthly where m.minutes > best { best = m.minutes; bestMonth = m.month }
        return ZStack {
            WrappedBackdrop(slide: .months, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "TU AÑO EN MESES").wrappedEntrance(0.0, instant: instant)
                Text(report.periodLabel).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    .wrappedEntrance(0.08, instant: instant)
                HStack(alignment: .bottom, spacing: 5 * unit) {
                    ForEach(0..<report.monthly.count, id: \.self) { i in
                        let m = report.monthly[i]
                        VStack(spacing: 6 * unit) {
                            RoundedRectangle(cornerRadius: 6 * unit)
                                .fill(Color.white.opacity(m.minutes == best && best > 0 ? 1.0 : 0.55))
                                .frame(width: 18 * unit, height: max(8 * unit, 180 * unit * (best > 0 ? CGFloat(m.minutes) / CGFloat(best) : 0)))
                            Text(initials[i]).font(.system(size: 12 * unit, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .wrappedEntrance(0.15 + 0.05 * Double(i), instant: instant)
                    }
                }
                if bestMonth >= 1, bestMonth <= 12 {
                    WrappedPill(text: "Tu mes fuerte: \(monthNames[bestMonth - 1]) (\(best) min)")
                        .wrappedEntrance(0.8, instant: instant)
                }
                WrappedFooter().wrappedEntrance(0.85, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

private struct WrappedStreakSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .streak, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "TU RACHA MÁS LARGA").wrappedEntrance(0.0, instant: instant)
                WrappedCount(value: report.longestStreak, instant: instant, size: 116 * unit).wrappedEntrance(0.1, instant: instant)
                Text(report.longestStreak == 1 ? "día seguido escuchando" : "días seguidos escuchando")
                    .font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                    .wrappedEntrance(0.25, instant: instant)
                if let best = report.bestDayText {
                    WrappedPill(text: best).wrappedEntrance(0.4, instant: instant)
                }
                Image(systemName: "flame.fill").font(.system(size: 90 * unit)).foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                    .wrappedEntrance(0.5, instant: instant)
                WrappedFooter().wrappedEntrance(0.6, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

private struct WrappedHourSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .hour, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "TU HORA").wrappedEntrance(0.0, instant: instant)
                Text(String(format: "%02d:00", report.favoriteHour ?? 0))
                    .font(.system(size: 110 * unit, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white).minimumScaleFactor(0.5).lineLimit(1)
                    .wrappedEntrance(0.1, instant: instant)
                Text("Cuando más suena tu Musyx").font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                    .wrappedEntrance(0.25, instant: instant)
                Image(systemName: "moon.stars.fill").font(.system(size: 80 * unit)).foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                    .wrappedEntrance(0.4, instant: instant)
                WrappedFooter().wrappedEntrance(0.55, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// b189: personalidad musical (derivada de tus números reales).
private struct WrappedArchetypeSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .arquetipo, still: instant)
            WrappedFit {
            VStack(spacing: 16 * unit) {
                WrappedHeadline(text: "TU PERSONALIDAD MUSICAL").wrappedEntrance(0.0, instant: instant)
                if let a = report.archetype {
                    Image(systemName: a.icon).font(.system(size: 84 * unit)).foregroundStyle(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                        .wrappedEntrance(0.1, instant: instant)
                    Text(a.title).font(.system(size: 46 * unit, weight: .black, design: .rounded))
                        .foregroundStyle(.white).minimumScaleFactor(0.5).lineLimit(1)
                        .wrappedEntrance(0.22, instant: instant)
                    WrappedPill(text: a.detail).wrappedEntrance(0.36, instant: instant)
                }
                if let w = report.bestWeekday {
                    WrappedPill(text: "Tu día fuerte: los \(w)").wrappedEntrance(0.48, instant: instant)
                }
                WrappedFooter().wrappedEntrance(0.56, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// b189: quiz "adivina tu #1": toca tu apuesta y se revela la ganadora (opciones reales de tu top).
private struct WrappedQuizSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    @State private var chosen: Int?
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .quiz, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "¿ADIVINAS TU #1?").wrappedEntrance(0.0, instant: instant)
                Text("Toca tu apuesta").font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                    .wrappedEntrance(0.1, instant: instant)
                if let quiz = report.quiz {
                    let revealed = instant || chosen != nil
                    ForEach(0..<quiz.options.count, id: \.self) { i in
                        let isAnswer = i == quiz.answer
                        let picked = chosen == i
                        Button {
                            if chosen == nil {
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { chosen = i }
                            }
                        } label: {
                            HStack(spacing: 12 * unit) {
                                Text(quiz.options[i]).font(.headline.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                                Spacer(minLength: 0)
                                if revealed && isAnswer {
                                    Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.white)
                                } else if revealed && picked {
                                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.white.opacity(0.9))
                                }
                            }
                            .padding(.horizontal, 16 * unit).padding(.vertical, 14 * unit)
                            .background((revealed && isAnswer) ? Color(hue: 0.36, saturation: 0.7, brightness: 0.7) : (revealed && picked ? Color.black.opacity(0.35) : Color.white.opacity(0.18)),
                                        in: RoundedRectangle(cornerRadius: 16 * unit))
                        }
                        .buttonStyle(.plain)
                        .wrappedEntrance(0.18 + 0.1 * Double(i), instant: instant)
                    }
                    if revealed {
                        Text(chosen == quiz.answer ? "¡La clavaste! 🎯" : "Era \(quiz.options[quiz.answer])")
                            .font(.headline.weight(.bold)).foregroundStyle(.white)
                            .wrappedEntrance(0.0, instant: true)
                    }
                }
                WrappedFooter().wrappedEntrance(0.6, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

private struct WrappedTopSongsSlide: View {
    let report: WrappedReport
    let accent: Color
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .topSongs, still: instant)
            WrappedFit {
            VStack(spacing: 12 * unit) {
                WrappedHeadline(text: "TUS MÁS ESCUCHADAS").wrappedEntrance(0.0, instant: instant)
                Text("Tus totales de siempre").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    .wrappedEntrance(0.08, instant: instant)
                ForEach(0..<report.topSongs.count, id: \.self) { i in
                    let row = report.topSongs[i]
                    WrappedRow(rank: i + 1, cover: row.cover, title: row.title, subtitle: row.artist,
                               trailing: "\(row.plays)×", accent: accent, unit: unit)
                        .wrappedEntrance(0.15 + 0.1 * Double(i), instant: instant)
                }
                WrappedWave(still: instant).frame(height: 90 * unit).wrappedEntrance(0.55, instant: instant)
                WrappedFooter().wrappedEntrance(0.65, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

private struct WrappedTopArtistsSlide: View {
    let report: WrappedReport
    let accent: Color
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .topArtists, still: instant)
            WrappedFit {
            VStack(spacing: 12 * unit) {
                WrappedHeadline(text: "TUS ARTISTAS").wrappedEntrance(0.0, instant: instant)
                Text("Los que más han sonado").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    .wrappedEntrance(0.08, instant: instant)
                ForEach(0..<report.topArtists.count, id: \.self) { i in
                    let row = report.topArtists[i]
                    WrappedRow(rank: i + 1, cover: row.cover, title: row.name, subtitle: "",
                               trailing: "\(Int(row.seconds / 60)) min", accent: accent, unit: unit)
                        .wrappedEntrance(0.15 + 0.1 * Double(i), instant: instant)
                }
                if let share = report.topArtistShare, share > 0 {
                    WrappedPill(text: "El \(share)% de tu música fue tu nº 1")
                        .wrappedEntrance(0.6, instant: instant)
                }
                WrappedFooter().wrappedEntrance(0.65, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// Vinilo: la carátula gira dentro de un aro discontinuo.
private struct WrappedReplaySlide: View {
    let report: WrappedReport
    let accent: Color
    let instant: Bool
    var unit: CGFloat = 1
    @State private var spin = false
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .replay, still: instant)
            WrappedFit {
            VStack(spacing: 16 * unit) {
                WrappedHeadline(text: "LA QUE MÁS REPITES").wrappedEntrance(0.0, instant: instant)
                if let replay = report.replay {
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 3, dash: [3, 9]))
                            .frame(width: 220 * unit, height: 220 * unit)
                            .rotationEffect(.degrees(spin ? 360 : 0))
                        CoverView(image: replay.row.cover, size: 170 * unit, accent: accent)
                            .clipShape(Circle())
                            .rotationEffect(.degrees(spin ? 360 : 0))
                    }
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                    .wrappedEntrance(0.12, instant: instant)
                    .onAppear {
                        guard !instant else { return }
                        withAnimation(.linear(duration: 9).repeatForever(autoreverses: false)) { spin = true }
                    }
                    Text(replay.row.title).font(.system(size: 32 * unit, weight: .black, design: .rounded))
                        .foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2)
                        .wrappedEntrance(0.25, instant: instant)
                    Text(replay.row.artist).font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        .wrappedEntrance(0.35, instant: instant)
                    WrappedPill(text: replay.count == 1 ? "1 repetición" : "\(replay.count) repeticiones")
                        .wrappedEntrance(0.45, instant: instant)
                }
                WrappedFooter().wrappedEntrance(0.55, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// b189: géneros más escuchados (metadatos reales de la biblioteca).
private struct WrappedGenresSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .genres, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "TUS GÉNEROS").wrappedEntrance(0.0, instant: instant)
                Text("Según los metadatos de tu biblioteca").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    .wrappedEntrance(0.08, instant: instant)
                ForEach(0..<report.topGenres.count, id: \.self) { i in
                    HStack(spacing: 14 * unit) {
                        Text("\(i + 1)").font(.system(size: 30 * unit, weight: .black, design: .rounded))
                            .foregroundStyle(.white.opacity(0.85)).frame(width: 34 * unit)
                        Text(report.topGenres[i]).font(.system(size: 24 * unit, weight: .black, design: .rounded))
                            .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16 * unit).padding(.vertical, 14 * unit)
                    .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 18 * unit))
                    .wrappedEntrance(0.16 + 0.12 * Double(i), instant: instant)
                }
                WrappedFooter().wrappedEntrance(0.6, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

private struct WrappedOutroSlide: View {
    let report: WrappedReport
    let accent: Color
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .outro, still: instant)
            WrappedFit {
            VStack(spacing: 16 * unit) {
                WrappedHeadline(text: "ESTE HA SIDO TU \(report.year)").wrappedEntrance(0.0, instant: instant)
                if let first = report.topSongs.first {
                    CoverView(image: first.cover, size: 150 * unit, accent: accent)
                        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                        .wrappedEntrance(0.12, instant: instant)
                    Text(first.title).font(.system(size: 30 * unit, weight: .black, design: .rounded))
                        .foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2)
                        .wrappedEntrance(0.24, instant: instant)
                    Text(first.artist).font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        .wrappedEntrance(0.32, instant: instant)
                }
                WrappedPill(text: "\(report.minutes) min \(report.periodLabel) · \(report.distinctSongs) canciones distintas")
                    .wrappedEntrance(0.42, instant: instant)
                Text("Comparte tu historia con el botón de abajo").font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    .wrappedEntrance(0.5, instant: instant)
                WrappedFooter().wrappedEntrance(0.58, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

// MARK: - Historias nuevas del Wrapped (b203, estilo del vídeo de referencia)

/// «Así empezó tu año»: la primera canción guardada del año, con su fecha y hora reales.
private struct WrappedFirstSongSlide: View {
    let report: WrappedReport
    let accent: Color
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .firstSong, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "ASÍ EMPEZÓ TU AÑO").wrappedEntrance(0.0, instant: instant)
                if let first = report.firstSong {
                    CoverView(image: first.row.cover, size: 210 * unit, accent: accent)
                        .shadow(color: .black.opacity(0.4), radius: 22, y: 10)
                        .rotationEffect(.degrees(-3))
                        .wrappedEntrance(0.12, instant: instant)
                    WrappedPill(text: "El \(first.dateText)").wrappedEntrance(0.24, instant: instant)
                    Text(first.row.title).font(.system(size: 30 * unit, weight: .black, design: .rounded))
                        .foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                        .wrappedEntrance(0.32, instant: instant)
                    Text(first.row.artist).font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        .wrappedEntrance(0.4, instant: instant)
                }
                WrappedFooter().wrappedEntrance(0.5, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// «Te han hecho compañía N canciones».
private struct WrappedSongCountSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .songCount, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "TE HAN HECHO COMPAÑÍA").wrappedEntrance(0.0, instant: instant)
                WrappedCount(value: report.distinctSongs, instant: instant, size: 116 * unit).wrappedEntrance(0.1, instant: instant)
                Text(report.distinctSongs == 1 ? "canción distinta" : "canciones distintas")
                    .font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                    .wrappedEntrance(0.25, instant: instant)
                WrappedBars(still: instant, unit: unit).wrappedEntrance(0.4, instant: instant)
                WrappedFooter().wrappedEntrance(0.55, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// «Tu canción top»: tarjeta grande con la carátula, como en el vídeo.
private struct WrappedTopSongCardSlide: View {
    let report: WrappedReport
    let accent: Color
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .topSongCard, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "TU CANCIÓN TOP").wrappedEntrance(0.0, instant: instant)
                if let first = report.topSongs.first {
                    ZStack {
                        CoverView(image: first.cover, size: 220 * unit, accent: accent)
                            .shadow(color: .black.opacity(0.4), radius: 22, y: 10)
                        Image(systemName: "sparkle").font(.system(size: 26 * unit)).foregroundStyle(.white.opacity(0.95))
                            .offset(x: -118 * unit, y: -104 * unit)
                        Image(systemName: "sparkle").font(.system(size: 18 * unit)).foregroundStyle(.white.opacity(0.8))
                            .offset(x: 116 * unit, y: 96 * unit)
                    }
                    .wrappedEntrance(0.12, instant: instant)
                    Text(first.title).font(.system(size: 32 * unit, weight: .black, design: .rounded))
                        .foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                        .wrappedEntrance(0.24, instant: instant)
                    Text(first.artist).font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        .wrappedEntrance(0.32, instant: instant)
                    WrappedPill(text: first.plays == 1 ? "1 reproducción" : "\(first.plays) reproducciones")
                        .wrappedEntrance(0.42, instant: instant)
                }
                WrappedFooter().wrappedEntrance(0.52, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// «Has escuchado a N artistas / Tu top cinco está dentro».
private struct WrappedArtistCountSlide: View {
    let report: WrappedReport
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .artistCount, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "HAS ESCUCHADO A").wrappedEntrance(0.0, instant: instant)
                WrappedCount(value: report.distinctArtists, instant: instant, size: 116 * unit).wrappedEntrance(0.1, instant: instant)
                Text(report.distinctArtists == 1 ? "artista" : "artistas")
                    .font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                    .wrappedEntrance(0.25, instant: instant)
                if !report.topArtists.isEmpty {
                    WrappedPill(text: "Tu top cinco está dentro").wrappedEntrance(0.4, instant: instant)
                }
                WrappedFooter().wrappedEntrance(0.55, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// Tarjeta de artista top que SE GIRA al tocarla (como las del vídeo): delante foto redonda, nombre
/// y sello lateral «WRAPPED · ARTISTA TOP N.º X»; detrás tus números reales con ese artista.
/// Los números globales de fans del vídeo son de Spotify y aquí NO se inventan.
private struct WrappedArtistCardSlide: View {
    let report: WrappedReport
    let position: Int
    let accent: Color
    let instant: Bool
    var unit: CGFloat = 1
    @State private var flipped = false
    var body: some View {
        let row = report.topArtists[position]
        let cardW = 300 * unit
        let cardH = 430 * unit
        return ZStack {
            WrappedBackdrop(slide: .artistCard(position), still: instant)
            WrappedFit {
            VStack(spacing: 12 * unit) {
                Text("N.º \(position + 1)").font(.system(size: 32 * unit, weight: .black, design: .rounded))
                    .foregroundStyle(.white.opacity(0.9))
                    .wrappedEntrance(0.0, instant: instant)
                ZStack {
                    RoundedRectangle(cornerRadius: 26 * unit, style: .continuous)
                        .fill(Color(white: 0.13))
                        .overlay(RoundedRectangle(cornerRadius: 26 * unit, style: .continuous)
                            .stroke(Color.white.opacity(0.16), lineWidth: 1))
                    // Cara delantera: foto redonda + nombre grande + sello lateral.
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        VStack(spacing: 12 * unit) {
                            Spacer(minLength: 0)
                            CoverView(image: row.cover, size: 168 * unit, accent: accent)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.55), lineWidth: 3 * unit))
                                .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                            Text(row.name).font(.system(size: 34 * unit, weight: .black))
                                .foregroundStyle(.white).multilineTextAlignment(.center)
                                .lineLimit(2).minimumScaleFactor(0.5)
                            Text("ARTISTA TOP N.º \(position + 1)").font(.system(size: 11 * unit, weight: .black)).tracking(2)
                                .foregroundStyle(.white.opacity(0.65))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14 * unit)
                        Spacer(minLength: 0)
                        Text("WRAPPED \(report.year) · ARTISTA TOP N.º \(position + 1)")
                            .font(.system(size: 11 * unit, weight: .black)).tracking(1)
                            .foregroundStyle(Color(white: 0.12)).lineLimit(1).minimumScaleFactor(0.5)
                            .frame(width: cardH - 56 * unit, height: 30 * unit)
                            .rotationEffect(.degrees(-90))
                            .frame(width: 30 * unit, height: cardH - 56 * unit)
                            .background(Capsule().fill(Color.white.opacity(0.92)))
                            .padding(.trailing, 10 * unit)
                    }
                    .opacity(flipped ? 0 : 1)
                    // Cara de atrás: tus números reales con ese artista.
                    VStack(spacing: 14 * unit) {
                        Text("TU N.º \(position + 1)").font(.system(size: 13 * unit, weight: .black)).tracking(3)
                            .foregroundStyle(.white.opacity(0.7))
                        Text(row.name).font(.system(size: 24 * unit, weight: .black)).foregroundStyle(.white)
                            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                        VStack(spacing: 8 * unit) {
                            Text("\(Int(row.seconds / 60)) minutos tuyos")
                            Text("El \(row.share) % de tu música")
                            if !row.topSong.isEmpty {
                                Text("La suya que más suena:\n\(row.topSong)")
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .font(.system(size: 16 * unit, weight: .bold)).foregroundStyle(.white.opacity(0.92))
                        Text("Toca para volver").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.horizontal, 22 * unit)
                    .opacity(flipped ? 1 : 0)
                    .rotation3DEffect(.degrees(180), axis: (x: 0.0, y: 1.0, z: 0.0))
                }
                .frame(width: cardW, height: cardH)
                .rotation3DEffect(.degrees(flipped ? 180 : 0), axis: (x: 0.0, y: 1.0, z: 0.0), perspective: 0.5)
                .onTapGesture {
                    guard !instant else { return }
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { flipped.toggle() }
                }
                .wrappedEntrance(0.1, instant: instant)
                HStack(spacing: 6 * unit) {
                    ForEach(0..<report.topArtists.count, id: \.self) { i in
                        Circle().fill(Color.white.opacity(i == position ? 0.95 : 0.35))
                            .frame(width: 7 * unit, height: 7 * unit)
                    }
                }
                .wrappedEntrance(0.2, instant: instant)
                Text("Toca la tarjeta para darle la vuelta").font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .wrappedEntrance(0.25, instant: instant)
                WrappedFooter().wrappedEntrance(0.3, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

/// «La música de tu año»: tarjeta resumen final para compartir (artistas + canciones + cifras).
private struct WrappedSummarySlide: View {
    let report: WrappedReport
    let accent: Color
    let instant: Bool
    var unit: CGFloat = 1
    var body: some View {
        ZStack {
            WrappedBackdrop(slide: .summary, still: instant)
            WrappedFit {
            VStack(spacing: 14 * unit) {
                WrappedHeadline(text: "LA MÚSICA DE TU AÑO").wrappedEntrance(0.0, instant: instant)
                VStack(spacing: 12 * unit) {
                    if let first = report.topSongs.first {
                        CoverView(image: first.cover, size: 100 * unit, accent: accent)
                            .rotationEffect(.degrees(-4))
                            .shadow(color: .black.opacity(0.4), radius: 14, y: 7)
                    }
                    HStack(alignment: .top, spacing: 16 * unit) {
                        VStack(alignment: .leading, spacing: 5 * unit) {
                            Text("TOP DE ARTISTAS").font(.system(size: 10 * unit, weight: .black)).tracking(1)
                                .foregroundStyle(.white.opacity(0.6))
                            ForEach(0..<report.topArtists.count, id: \.self) { i in
                                Text("\(i + 1) \(report.topArtists[i].name)")
                                    .font(.system(size: 13 * unit, weight: .bold)).foregroundStyle(.white)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 5 * unit) {
                            Text("TOP DE CANCIONES").font(.system(size: 10 * unit, weight: .black)).tracking(1)
                                .foregroundStyle(.white.opacity(0.6))
                            ForEach(0..<report.topSongs.count, id: \.self) { i in
                                Text("\(i + 1) \(report.topSongs[i].title)")
                                    .font(.system(size: 13 * unit, weight: .bold)).foregroundStyle(.white)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 10 * unit) {
                        VStack(spacing: 2 * unit) {
                            Text("MINUTOS").font(.system(size: 9 * unit, weight: .black)).tracking(1).foregroundStyle(.white.opacity(0.6))
                            Text("\(report.minutes)").font(.system(size: 20 * unit, weight: .black, design: .rounded)).foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity)
                        VStack(spacing: 2 * unit) {
                            Text("GÉNERO TOP").font(.system(size: 9 * unit, weight: .black)).tracking(1).foregroundStyle(.white.opacity(0.6))
                            Text(report.topGenres.first ?? "—").font(.system(size: 15 * unit, weight: .black)).foregroundStyle(.white)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .frame(maxWidth: .infinity)
                        VStack(spacing: 2 * unit) {
                            Text("CANCIONES").font(.system(size: 9 * unit, weight: .black)).tracking(1).foregroundStyle(.white.opacity(0.6))
                            Text("\(report.distinctSongs)").font(.system(size: 20 * unit, weight: .black, design: .rounded)).foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(16 * unit)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 24 * unit, style: .continuous))
                .wrappedEntrance(0.12, instant: instant)
                Text("Compártela con el botón de abajo").font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    .wrappedEntrance(0.3, instant: instant)
                WrappedFooter().wrappedEntrance(0.4, instant: instant)
            }.padding(.horizontal, 24 * unit).padding(.top, 54).padding(.bottom, 84)
            }
        }
    }
}

// MARK: - Reproductor de historias
struct WrappedView: View {
    let report: WrappedReport
    let accent: Color
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @State private var index = 0
    @State private var progress = 0.0
    @State private var paused = false
    @State private var share: ShareItems?
    private let timer = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()
    private let slideSeconds = 6.0

    private var slides: [WrappedSlide] {
        var list: [WrappedSlide] = [.intro]
        if report.firstSong != nil { list.append(.firstSong) }
        list.append(.minutes)
        var monthsWithData = 0
        for m in report.monthly where m.minutes > 0 { monthsWithData += 1 }
        if monthsWithData >= 2 { list.append(.months) }
        if report.longestStreak >= 2 { list.append(.streak) }
        if report.favoriteHour != nil { list.append(.hour) }
        if report.archetype != nil { list.append(.arquetipo) }
        if report.quiz != nil { list.append(.quiz) }
        list.append(.songCount)
        if !report.topSongs.isEmpty { list.append(.topSongCard); list.append(.topSongs) }
        if !report.topGenres.isEmpty { list.append(.genres) }
        if report.distinctArtists > 0 { list.append(.artistCount) }
        // Tarjetas de artista del N.º 5 al N.º 1, como en el vídeo de referencia.
        var i = report.topArtists.count - 1
        while i >= 0 { list.append(.artistCard(i)); i -= 1 }
        if !report.topArtists.isEmpty { list.append(.topArtists) }
        if report.replay != nil { list.append(.replay) }
        list.append(.summary)
        list.append(.outro)
        return list
    }
    private func advance() {
        progress = 0
        if index >= slides.count - 1 { dismiss() } else if reduceMotion { index += 1 } else {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { index += 1 }
        }
    }
    private func back() {
        progress = 0
        guard index > 0 else { return }
        if reduceMotion { index -= 1 } else { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { index -= 1 } }
    }

    @ViewBuilder private func slideView(_ s: WrappedSlide, forShare: Bool, unit: CGFloat) -> some View {
        let still = forShare || reduceMotion
        switch s {
        case .intro: WrappedIntroSlide(report: report, instant: still, unit: unit)
        case .firstSong: WrappedFirstSongSlide(report: report, accent: accent, instant: still, unit: unit)
        case .minutes: WrappedMinutesSlide(report: report, instant: still, unit: unit)
        case .months: WrappedMonthsSlide(report: report, instant: still, unit: unit)
        case .streak: WrappedStreakSlide(report: report, instant: still, unit: unit)
        case .hour: WrappedHourSlide(report: report, instant: still, unit: unit)
        case .arquetipo: WrappedArchetypeSlide(report: report, instant: still, unit: unit)
        case .quiz: WrappedQuizSlide(report: report, instant: still, unit: unit)
        case .songCount: WrappedSongCountSlide(report: report, instant: still, unit: unit)
        case .topSongCard: WrappedTopSongCardSlide(report: report, accent: accent, instant: still, unit: unit)
        case .topSongs: WrappedTopSongsSlide(report: report, accent: accent, instant: still, unit: unit)
        case .genres: WrappedGenresSlide(report: report, instant: still, unit: unit)
        case .artistCount: WrappedArtistCountSlide(report: report, instant: still, unit: unit)
        case .artistCard(let i): WrappedArtistCardSlide(report: report, position: i, accent: accent, instant: still, unit: unit)
        case .topArtists: WrappedTopArtistsSlide(report: report, accent: accent, instant: still, unit: unit)
        case .replay: WrappedReplaySlide(report: report, accent: accent, instant: still, unit: unit)
        case .summary: WrappedSummarySlide(report: report, accent: accent, instant: still, unit: unit)
        case .outro: WrappedOutroSlide(report: report, accent: accent, instant: still, unit: unit)
        }
    }

    /// El contenido completo de la historia (navegación + diapositiva + cromo). Va dentro del
    /// recuadro con forma de teléfono cuando hay pantalla de sobra (ventana de Mac / iPad).
    @ViewBuilder private func storyBox(all: [WrappedSlide], current: Int, unit: CGFloat) -> some View {
        ZStack {
            slideView(all[current], forShare: false, unit: unit)
                .id(current)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
            // Zonas de navegación POR ENCIMA de la diapositiva (como en b188, que funcionaba):
            // si van detrás, el fondo opaco se traga los toques y no se puede pasar de historia
            // (fallo de b194). En la historia del quiz no se ponen para que sus botones reciban
            // los toques; el auto-avance sigue funcionando ahí. Toca izquierda/derecha para ir
            // atrás/adelante, desliza para cambiar de historia, mantén pulsado para pausar.
            if !all[current].needsOwnTaps {
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { back() }
                    Color.clear.contentShape(Rectangle()).onTapGesture { advance() }
                }
                .gesture(DragGesture(minimumDistance: 18).onEnded { (value: DragGesture.Value) in
                    if value.translation.width < -40 { advance() } else if value.translation.width > 40 { back() }
                })
                .onLongPressGesture(minimumDuration: 0.3, pressing: { (pressing: Bool) in paused = pressing }, perform: {})
            }
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    ForEach(0..<all.count, id: \.self) { i in
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.3))
                                Capsule().fill(Color.white)
                                    .frame(width: bar.size.width * CGFloat(i < current ? 1.0 : (i == current ? min(1.0, progress) : 0.0)))
                            }
                        }.frame(height: 3)
                    }
                }.padding(.horizontal, 16).padding(.top, 14)
                HStack {
                    Button { if index == 0 { dismiss() } else { back() } } label: {
                        Image(systemName: "chevron.left").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36).background(Color.black.opacity(0.3), in: Circle())
                    }.buttonStyle(.plain)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36).background(Color.black.opacity(0.3), in: Circle())
                    }.buttonStyle(.plain)
                }.padding(.horizontal, 16).padding(.top, 10)
                Spacer()
                HStack(spacing: 0) {
                    Button { advance() } label: {
                        VStack(spacing: 3) {
                            Text("Siguiente").font(.caption.weight(.semibold))
                            Image(systemName: "chevron.down").font(.caption.weight(.bold))
                        }
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 86, alignment: .leading)
                    }.buttonStyle(.plain)
                    Spacer(minLength: 0)
                    Button { shareCurrent(all[current]) } label: {
                        Text("Compartir esta historia").font(.subheadline.weight(.bold)).foregroundStyle(.black)
                            .padding(.horizontal, 18).padding(.vertical, 11)
                            .background(Color.white, in: Capsule())
                    }.buttonStyle(.plain)
                    Spacer(minLength: 0)
                    Text(paused ? "En pausa" : "").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                        .frame(width: 86, alignment: .trailing)
                }.padding(.horizontal, 20).padding(.bottom, 26)
            }
        }
    }

    var body: some View {
        let all = slides
        let current = min(index, all.count - 1)
        return GeometryReader { geo in
            // b193: el Wrapped es una historia de TELÉFONO y siempre se ve con forma de teléfono.
            // En un iPhone llena la pantalla entera: ningún iPhone mide más de 470 pt de ancho, así
            // que el recuadro equivale a pantalla completa y NO cambia nada respecto a antes
            // (sin frame, sin recorte: el fondo sigue llegando bajo el notch y el indicador).
            // En una ventana de Mac (app de iPhone en Mac, como donde compilas y pruebas) o en
            // iPad, antes se estiraba en horizontal y todo se veía cortado y a tamaño raro: ahora
            // se muestra como un recuadro vertical con forma de teléfono, centrado sobre negro,
            // igual que el reproductor ya limita su ancho en ventana de Mac.
            let storyWidth = min(geo.size.width, 470)
            let storyHeight = min(geo.size.height, storyWidth * 2.17)
            let unit = min(1.0, storyWidth / 390)
            ZStack {
                Color.black.ignoresSafeArea()
                if storyWidth < geo.size.width - 1 {
                    storyBox(all: all, current: current, unit: unit)
                        .frame(width: storyWidth, height: storyHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                } else {
                    storyBox(all: all, current: current, unit: unit)
                }
            }
        }
        .onReceive(timer) { _ in
            if paused { return }
            progress += (1.0 / 30) / slideSeconds
            if progress >= 1.0 { advance() }
        }
        .sheet(item: $share) { (items: ShareItems) in ActivityView(items: items.items) }
        // b194: el diseño del Wrapped es fijo (números gigantes, filas, píldoras); si el
        // iPhone tiene el texto agrandado, los estilos dinámicos crecían y lo desbordaban.
        // Se fija a la talla estándar para que siempre se vea como se diseñó.
        .dynamicTypeSize(.large)
    }

    /// @MainActor: ImageRenderer es del actor principal. forShare = true: la tarjeta sale con
    /// todo visible (sin esperar a las animaciones de entrada, que no corren en el render).
    @MainActor private func shareCurrent(_ s: WrappedSlide) {
        let renderer = ImageRenderer(content: slideView(s, forShare: true, unit: 1.0).frame(width: 540, height: 960))
        renderer.scale = 2
        #if os(iOS)
        if let image = renderer.uiImage { share = ShareItems(items: [image]) }
        #else
        if let image = renderer.nsImage { share = ShareItems(items: [image]) }
        #endif
    }
}
