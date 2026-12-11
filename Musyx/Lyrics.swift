import SwiftUI
import Foundation
import Combine
import Network
import NaturalLanguage
import AVFoundation
#if !MUSYX_VISUAL_TEST
import SherpaOnnx
#endif
#if canImport(SafariServices)
import SafariServices
#endif

extension String {
    /// 3.0.17: one shared Locale (a new one was built for every title/artist/album compared on every search keystroke).
    private static let musixSearchLocale = Locale(identifier: "es_ES")
    func musixContains(_ query: String) -> Bool {
        range(of: query, options: [.caseInsensitive, .diacriticInsensitive], locale: String.musixSearchLocale) != nil
    }
}

struct LyricLine: Identifiable {
    let id: Int
    let time: Double
    let text: String
}

enum LRCParser {
    static func lines(_ text: String) -> [LyricLine] {
        let pattern = #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var offset = 0.0
        if let re = try? NSRegularExpression(pattern: #"(?i)\[offset:([+-]?\d+)\]"#),
           let hit = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(hit.range(at: 1), in: text), let value = Double(text[r]) { offset = value / 1000 }
        var result: [(Double, String)] = []
        for raw in text.components(separatedBy: .newlines) {
            let hits = regex.matches(in: raw, range: NSRange(raw.startIndex..., in: raw))
            guard let last = hits.last, let end = Range(last.range, in: raw)?.upperBound else { continue }
            let body = String(raw[end...]).trimmingCharacters(in: .whitespaces)
            for hit in hits {
                guard let m = Range(hit.range(at: 1), in: raw), let s = Range(hit.range(at: 2), in: raw),
                      let minute = Double(raw[m]), let second = Double(raw[s]), second < 60 else { continue }
                var fraction = 0.0
                if let f = Range(hit.range(at: 3), in: raw) { fraction = Double("0." + String(raw[f])) ?? 0 }
                result.append((max(0, minute * 60 + second + fraction + offset), body))
            }
        }
        let ordered = result.enumerated().sorted { a, b in
            a.element.0 == b.element.0 ? a.offset < b.offset : a.element.0 < b.element.0
        }
        return ordered.enumerated().map { index, entry in
            LyricLine(id: index, time: entry.element.0, text: entry.element.1)
        }
    }
}

/// 3.0.0 Alpha 6: tiempos por PALABRA para el karaoke. Solo existen cuando Better Lyrics da un
/// TTML con tiempos por palabra; con LRC de LRCLIB o con texto plano no los hay y la línea se
/// ilumina entera, como antes. Nunca se inventan tiempos: sin datos por palabra no hay karaoke.
struct WordLine: Codable, Equatable {
    /// time = begin, end = end (los TTML de Better Lyrics traen los dos; comprobado con su API).
    struct Word: Codable, Equatable { let text: String; let time: Double; let end: Double }
    let time: Double
    let words: [Word]
}

/// Better Lyrics returns raw TTML. Preserve text between syllable spans; never pretty-print it.
/// Convert each paragraph to one LRC line so the existing display and offline cache stay unchanged.
private final class BetterTTMLParser: NSObject, XMLParserDelegate {
    private var bodyDepth = 0
    private var paragraphDepth = 0
    private var text = ""
    private var time: Double?
    private var rows: [(Double?, String)] = []
    /// 3.0.0 Alpha 6: palabras con su tiempo del párrafo actual, y las de todas las líneas (paralelo a rows).
    private var words: [(text: String, time: Double, end: Double)] = []
    private var rowWords: [[(text: String, time: Double, end: Double)]] = []
    private var wordDepth = 0
    private var wordText = ""
    private var wordTime: Double?
    private var wordEnd: Double?

    static func parse(_ ttml: String) -> (lrc: String, words: [WordLine]?)? {
        guard ttml.utf8.count <= 2_000_000,
              !ttml.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !ttml.localizedCaseInsensitiveContains("<!ENTITY") else { return nil }
        let delegate = BetterTTMLParser()
        let parser = XMLParser(data: Data(ttml.utf8))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.rows.isEmpty else { return nil }
        // Untimed TTML remains readable rather than inventing timestamps or losing lines.
        guard delegate.rows.allSatisfy({ $0.0 != nil }) else {
            return (delegate.rows.map { $0.1 }.joined(separator: "\n"), nil)
        }
        let ordered = delegate.rows.enumerated().sorted {
            let a = $0.element.0 ?? 0, b = $1.element.0 ?? 0
            return a == b ? $0.offset < $1.offset : a < b
        }
        let lrc = ordered.map { row in
            let milliseconds = Int(((row.element.0 ?? 0) * 1000).rounded())
            let stamp = String(format: "[%02d:%02d.%03d]", milliseconds / 60000, (milliseconds / 1000) % 60, milliseconds % 1000)
            return stamp + row.element.1
        }.joined(separator: "\n")
        let words = ordered.map { row in
            WordLine(time: row.element.0 ?? 0,
                     words: delegate.rowWords[row.offset].map { WordLine.Word(text: $0.text, time: $0.time, end: $0.end) })
        }
        return (lrc, words)
    }

    private static func seconds(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: Double?
        if value.hasSuffix("ms"), let n = Double(value.dropLast(2)) { result = n / 1000 }
        else if value.hasSuffix("s"), let n = Double(value.dropLast()) { result = n }
        else {
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            guard (1...3).contains(parts.count) else { return nil }
            var total = 0.0
            for part in parts {
                guard let n = Double(part), n.isFinite, n >= 0 else { return nil }
                total = total * 60 + n
            }
            result = total
        }
        guard let result, result.isFinite, result >= 0, result < 59999 else { return nil }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "body" { bodyDepth += 1 }
        guard bodyDepth > 0 else { return }
        if elementName == "p", paragraphDepth == 0 {
            paragraphDepth = 1; text = ""; time = Self.seconds(attributeDict["begin"]); words = []
        } else if paragraphDepth > 0 {
            paragraphDepth += 1
            if elementName == "br" { text += " " }
            if time == nil, elementName == "span" { time = Self.seconds(attributeDict["begin"]) }
            // 3.0.0 Alpha 6: el span con tiempo más externo de cada palabra (hay spans anidados que no cuentan).
            if elementName == "span", wordDepth == 0, let begin = Self.seconds(attributeDict["begin"]) {
                wordDepth = paragraphDepth; wordText = ""; wordTime = begin
                wordEnd = Self.seconds(attributeDict["end"])
            }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if paragraphDepth > 0 { text += string }
        if wordDepth > 0 { wordText += string }
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if paragraphDepth > 0, let value = String(data: CDATABlock, encoding: .utf8) {
            text += value
            if wordDepth > 0 { wordText += value }
        }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if paragraphDepth > 0 {
            if wordDepth == paragraphDepth, elementName == "span" {
                let word = wordText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !word.isEmpty, let t = wordTime { words.append((word, t, wordEnd ?? t)) }
                wordDepth = 0; wordText = ""; wordTime = nil; wordEnd = nil
            }
            paragraphDepth -= 1
            if paragraphDepth == 0 {
                wordDepth = 0; wordText = ""; wordTime = nil; wordEnd = nil
                let line = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
                if !line.isEmpty { rows.append((time, line)); rowWords.append(words) }
                words = []
            }
        }
        if elementName == "body" { bodyDepth = max(0, bodyDepth - 1) }
    }
}

private struct OVHLyricsRecord: Decodable {
    let lyrics: String?
}

private struct BetterLyricsRecord: Decodable {
    let ttml: String?
}

struct SavedLyrics: Codable {
    let signature: String
    let text: String
    let instrumental: Bool
    let manual: Bool
    /// 3.0.0 Alpha 6: tiempos por palabra cuando la fuente los da (karaoke). nil en letras antiguas o sin sincronizar.
    var words: [WordLine]? = nil
    /// 0.5.12: marca de «ya se intentó una actualización a tiempos por palabra y no había»: evita
    /// volver a pedirla en cada apertura. Las letras guardadas antes de esta versión la tienen nil.
    var wordLookupDone: Bool? = nil
    /// b162: true si los tiempos por palabra los calculó la detección con IA (audio + letra), no la fuente.
    var aiWords: Bool? = nil
}
private struct LyricsResponse: Decodable {
    var words: [WordLine]? = nil
    let plainLyrics: String?
    let syncedLyrics: String?
    let instrumental: Bool
}
private enum LyricsFailure: LocalizedError {
    case missing, wifi, throttled, server, betterThrottled, betterServer, ovhThrottled, ovhServer, invalid, disk
    var errorDescription: String? {
        switch self {
        case .missing: return "Sin letra disponible. Puedes pegarla desde Editar."
        case .wifi: return "Conéctate a una red wifi para descargar todas las letras."
        case .throttled: return "LRCLIB pide esperar. Vuelve a intentarlo más tarde."
        case .server: return "No se pudo conectar con LRCLIB. Inténtalo de nuevo."
        case .betterThrottled: return "Better Lyrics pide esperar. Vuelve a intentarlo más tarde."
        case .betterServer: return "No se pudo conectar con Better Lyrics. Inténtalo de nuevo."
        case .ovhThrottled: return "lyrics.ovh pide esperar. Vuelve a intentarlo más tarde."
        case .ovhServer: return "No se pudo conectar con lyrics.ovh. Inténtalo de nuevo."
        case .invalid: return "Faltan el título o el artista de la canción. Corrígelos y vuelve a intentarlo."
        case .disk: return "No se pudo guardar la letra en el dispositivo. Comprueba el espacio disponible."
        }
    }
}

/// 2.9.5: la búsqueda de letra ya no depende solo de los metadatos: la automática usa los de la
/// canción y la manual ("Buscar con estos datos" en el reproductor) usa el título y el artista
/// que escribas tú. Álbum y duración siguen saliendo de la canción como pista para las fuentes.
private struct LyricsQuery {
    let title: String
    let artist: String
    let album: String
    let seconds: Double?
    /// b162: false = solo coincidencias EXACTAS (la ficha o la ficha limpia). Sin coincidencia exacta no se elige
    /// ninguna al azar: el usuario elige la letra en la pantalla de selección.
    var allowFuzzy: Bool = true
    init(song: Song) {
        title = song.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        artist = song.displayArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        album = song.album ?? ""
        seconds = song.seconds
    }
    /// 3.4.7: quita de la búsqueda de versiones el ruido típico de YouTube: «(Official Video)», «[Lyrics]»,
    /// «ft./feat.» entre paréntesis, «- Topic», «VEVO» y los créditos extra del artista.
    static func cleanTitle(_ raw: String) -> String {
        var text = raw
        for pattern in ["\\((?:[^)]*)(?:official|video|lyric|letra|audio|visuali[sz]er|remaster|hd|4k|feat|ft\\.)(?:[^)]*)\\)",
                        "\\[(?:[^\\]]*)(?:official|video|lyric|letra|audio|visuali[sz]er|remaster|hd|4k|feat|ft\\.)(?:[^\\]]*)\\]"] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        // 0.5.12: también el sufijo suelto sin paréntesis («Tema - Official Video», «Tema - Lyrics»).
        text = text.replacingOccurrences(of: "\\s*[-–—]\\s*(?:official|lyrics?|video|audio|visuali[sz]er).*$", with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? raw : text
    }
    static func primaryArtist(_ raw: String) -> String {
        var text = raw
        for suffix in [" - Topic", "VEVO", "Vevo"] { text = text.replacingOccurrences(of: suffix, with: "") }
        for separator in [",", " & ", " feat.", " ft.", " x ", " con "] {
            if let range = text.range(of: separator, options: .caseInsensitive) { text = String(text[..<range.lowerBound]) }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? raw : text
    }
    static func fold(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// 0.5.12: reintento con metadatos limpios (mismo álbum/duración, otro título/artista).
    init(title: String, artist: String, album: String, seconds: Double?) {
        self.title = title; self.artist = artist; self.album = album; self.seconds = seconds
    }
    init(title: String, artist: String, song: Song) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        album = song.album ?? ""
        seconds = song.seconds
    }
}

/// 3.2.4: una versión real de la letra en LRCLIB (varias transcripciones/sincronizaciones del
/// mismo tema pueden coexistir). Los textos vienen dentro de la propia respuesta de búsqueda.
struct LyricsVersion: Identifiable, Decodable {
    let id: Int
    let trackName: String?
    let artistName: String?
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?
    var track: String { trackName ?? "" }
    var artist: String { artistName ?? "" }
    var album: String { albumName ?? "" }
    var synced: Bool { !(syncedLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var plain: Bool { !(plainLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// 3.4.7: envoltorio tolerante: si un elemento de la lista no se puede leer, queda nil en vez de fallar toda la lista.
private struct LossyLyricsVersion: Decodable {
    let value: LyricsVersion?
    init(from decoder: Decoder) throws { value = try? LyricsVersion(from: decoder) }
}

/// Serial queue shared by individual and bulk requests. No background polling.
private actor LyricsClient {
    static let shared = LyricsClient()
    private var tail: Task<LyricsResponse, Error>?
    private var nextRequest = Date.distantPast
    private var nextBetterRequest = Date.distantPast
    private var nextOVHRequest = Date.distantPast
    func fetch(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        let previous = tail
        let job = Task<LyricsResponse, Error> {
            _ = await previous?.result
            try Task.checkCancellation()
            return try await self.requestWithRetry(query: query, wifiOnly: wifiOnly)
        }
        tail = job
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
    }
    /// 2.9.5: reintento automático. Solo errores transitorios (red, servidor o límite 429): hasta
    /// 2 reintentos con espera creciente (~2 s y ~6 s). "Sin letra", datos inválidos, falta de wifi
    /// o fallo de disco no se repiten. No hay bucle: agotados los reintentos se devuelve el último error.
    private func requestWithRetry(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        var lastError: Error = LyricsFailure.missing
        for attempt in 0..<3 {
            if attempt > 0 {
                let backoff = (attempt == 1 ? 2.0 : 6.0) * Double.random(in: 0.8...1.2)
                try await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
                try Task.checkCancellation()
            }
            do {
                return try await request(query: query, wifiOnly: wifiOnly)
            } catch let failure as LyricsFailure {
                switch failure {
                case .server, .throttled, .betterServer, .betterThrottled, .ovhServer, .ovhThrottled:
                    lastError = failure
                case .missing, .wifi, .invalid, .disk:
                    throw failure
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
    private func request(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        // 2.9.5: si una fuente FALLA (red, servidor o 429) se prueba la siguiente, no solo cuando
        // no tiene letra. Solo cuenta como "sin letra" si las TRES fuentes responden sin letra.
        // Un título/artista inválido se devuelve enseguida: las demás fuentes fallarían igual.
        // 3.0.0 alpha 5: prioridad a la letra SINCRONIZADA. Si una fuente solo tiene la letra
        // entera, se guarda como reserva y se sigue probando; solo si NINGUNA fuente tiene
        // sincronizada se devuelve la entera (la primera que la tuviera).
        var transient: Error?
        var plainFallback: LyricsResponse?
        // 0.5.12: la vía yrc se ha retirado: la API pública ya no devuelve ese campo ni para su
        // propio catálogo (comprobado 2026-11-03): cada canción pagaba dos peticiones y nunca
        // llegaba karaoke. Los tiempos por palabra llegan de Better Lyrics.
        do {
            let result = try await requestLRCLIBSmart(query: query, wifiOnly: wifiOnly)
            let synced = result.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let plain = result.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if result.instrumental || !synced.isEmpty { return result }
            if !plain.isEmpty { plainFallback = result }
        } catch LyricsFailure.missing {
        } catch LyricsFailure.invalid {
            throw LyricsFailure.invalid
        } catch {
            transient = error
        }
        try Task.checkCancellation()
        do {
            let result = try await requestBetterSmart(query: query, wifiOnly: wifiOnly)
            let synced = result.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let plain = result.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !synced.isEmpty { return result }
            if !plain.isEmpty, plainFallback == nil { plainFallback = result }
        } catch LyricsFailure.missing {
            // Includes Better Lyrics cache misses that would require a key.
        } catch LyricsFailure.invalid {
            throw LyricsFailure.invalid
        } catch {
            if transient == nil { transient = error }
        }
        try Task.checkCancellation()
        do {
            let result = try await requestOVHSmart(query: query, wifiOnly: wifiOnly)
            let plain = result.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !plain.isEmpty, plainFallback == nil { plainFallback = result }
        } catch LyricsFailure.missing {
        } catch LyricsFailure.invalid {
            throw LyricsFailure.invalid
        } catch {
            if transient == nil { transient = error }
        }
        if let plainFallback { return plainFallback }
        throw transient ?? LyricsFailure.missing
    }
    /// 0.5.12 («hay veces que no detecta ninguna, aunque sí haya»): la cadena automática pedía con
    /// título y artista CRUDOS, y /api/get exige la ficha exacta: «Te Boté (Remix)» con todos los
    /// créditos devuelve 404 aunque LRCLIB tenga la letra (comprobado 2026-11-03: sucio = 404,
    /// «Te Boté» + «Nio García» = 200). Si el intento exacto no la encuentra se repite con el título
    /// limpio y el artista principal, y luego con la búsqueda de texto libre (que ya trae las letras
    /// en la respuesta), la misma escalera que el selector de versiones.
    private func requestLRCLIBSmart(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        do { return try await requestLRCLIB(query: query, wifiOnly: wifiOnly) }
        catch LyricsFailure.missing {}
        let cleanTitle = LyricsQuery.cleanTitle(query.title)
        let primary = LyricsQuery.primaryArtist(query.artist)
        if cleanTitle != query.title || primary != query.artist {
            let cleaned = LyricsQuery(title: cleanTitle, artist: primary, album: query.album, seconds: query.seconds)
            do { return try await requestLRCLIB(query: cleaned, wifiOnly: wifiOnly) }
            catch LyricsFailure.missing {}
        }
        // b162: sin coincidencia exacta no se adivina; la elige el usuario.
        if !query.allowFuzzy { throw LyricsFailure.missing }
        for items in [[URLQueryItem(name: "q", value: cleanTitle + " " + primary)],
                      [URLQueryItem(name: "track_name", value: cleanTitle)]] {
            try Task.checkCancellation()
            guard let found = try? await searchVersions(items: items, wifiOnly: wifiOnly), !found.isEmpty else { continue }
            let key = LyricsQuery.fold(primary)
            let best = found.first(where: { $0.synced && LyricsQuery.fold($0.artist).contains(key) })
                ?? found.first(where: { $0.synced })
                ?? found.first(where: { LyricsQuery.fold($0.artist).contains(key) })
                ?? found[0]
            return LyricsResponse(words: nil, plainLyrics: best.plainLyrics, syncedLyrics: best.syncedLyrics,
                                  instrumental: best.instrumental ?? false)
        }
        throw LyricsFailure.missing
    }
    /// 0.5.12: mismo reintento con metadatos limpios para Better Lyrics (su /getLyrics también casa
    /// por ficha exacta; con el título de YouTube tal cual fallaba aunque tenga la canción en caché).
    private func requestBetterSmart(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        do { return try await requestBetter(query: query, wifiOnly: wifiOnly) }
        catch LyricsFailure.missing {
            let cleanTitle = LyricsQuery.cleanTitle(query.title)
            let primary = LyricsQuery.primaryArtist(query.artist)
            guard cleanTitle != query.title || primary != query.artist else { throw LyricsFailure.missing }
            return try await requestBetter(query: LyricsQuery(title: cleanTitle, artist: primary, album: query.album, seconds: query.seconds), wifiOnly: wifiOnly)
        }
    }
    /// 0.5.12: y para lyrics.ovh (texto plano; la ruta URL lleva artista/título literales).
    private func requestOVHSmart(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        do { return try await requestOVH(query: query, wifiOnly: wifiOnly) }
        catch LyricsFailure.missing {
            let cleanTitle = LyricsQuery.cleanTitle(query.title)
            let primary = LyricsQuery.primaryArtist(query.artist)
            guard cleanTitle != query.title || primary != query.artist else { throw LyricsFailure.missing }
            return try await requestOVH(query: LyricsQuery(title: cleanTitle, artist: primary, album: query.album, seconds: query.seconds), wifiOnly: wifiOnly)
        }
    }
    private func requestLRCLIB(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        // On 429, do not keep a batch sending requests. A later explicit retry waits for Retry-After.
        // 2.9.5: si la espera supera el tope, esta fuente se salta en este intento (su Retry-After
        // se respeta sin tocar el servidor) y la cadena sigue con la siguiente fuente.
        let wait = nextRequest.timeIntervalSinceNow
        if wait > 8 { throw LyricsFailure.throttled }
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()
        guard !query.title.isEmpty, !query.artist.isEmpty, query.artist != "Archivo local" else { throw LyricsFailure.invalid }
        var url = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [URLQueryItem(name: "track_name", value: query.title), URLQueryItem(name: "artist_name", value: query.artist)]
        if !query.album.isEmpty, !query.album.hasPrefix("Online · "), !query.album.hasPrefix("Descargadas · ") {
            items.append(URLQueryItem(name: "album_name", value: query.album))
        }
        if let seconds = query.seconds, seconds.isFinite, seconds >= 1, seconds <= 3600 {
            items.append(URLQueryItem(name: "duration", value: String(Int(seconds.rounded()))))
        }
        url.queryItems = items
        var request = URLRequest(url: url.url!)
        request.timeoutInterval = 25
        request.setValue("MusiX/2.9.5 (iOS; personal-use lyrics client)", forHTTPHeaderField: "User-Agent")
        request.allowsCellularAccess = !wifiOnly
        request.allowsExpensiveNetworkAccess = !wifiOnly
        request.allowsConstrainedNetworkAccess = !wifiOnly
        nextRequest = Date().addingTimeInterval(0.85)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsFailure.server }
        if http.statusCode == 429 {
            let raw = http.value(forHTTPHeaderField: "Retry-After") ?? "60"
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let delay = Double(raw) ?? formatter.date(from: raw)?.timeIntervalSinceNow ?? 60
            nextRequest = Date().addingTimeInterval(max(1, delay) * Double.random(in: 1.0...1.3))
            throw LyricsFailure.throttled
        }
        guard http.statusCode != 404 else { throw LyricsFailure.missing }
        guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("json") == true else { throw LyricsFailure.server }
        return try JSONDecoder().decode(LyricsResponse.self, from: data)
    }
    /// 3.2.4: las versiones reales que LRCLIB tiene de esta canción, para que el usuario elija
    /// otra si la sincronización no encaja. Mismo ritmo de peticiones y mismos errores que /api/get.
    /// 3.4.7: la búsqueda ya no se rinde con el primer intento vacío. LRCLIB devuelve [] si el título trae
    /// «(Official Video)» o el artista varios créditos, y también si el título lleva tilde y su ficha no
    /// (comprobado contra LRCLIB: «Te Boté» exacto = vacío; con q= o solo el título sí hay resultados). Se prueba,
    /// por orden y parando en el primero con resultados: exacto, limpio, texto libre (q) y solo título.
    func versions(query: LyricsQuery, wifiOnly: Bool) async throws -> [LyricsVersion] {
        guard !query.title.isEmpty, !query.artist.isEmpty, query.artist != "Archivo local" else { throw LyricsFailure.invalid }
        let cleanTitle = LyricsQuery.cleanTitle(query.title)
        let primary = LyricsQuery.primaryArtist(query.artist)
        var attempts: [[URLQueryItem]] = [
            [URLQueryItem(name: "track_name", value: query.title), URLQueryItem(name: "artist_name", value: query.artist)]
        ]
        let cleaned = [URLQueryItem(name: "track_name", value: cleanTitle), URLQueryItem(name: "artist_name", value: primary)]
        if cleanTitle != query.title || primary != query.artist { attempts.append(cleaned) }
        attempts.append([URLQueryItem(name: "q", value: cleanTitle + " " + primary)])
        attempts.append([URLQueryItem(name: "track_name", value: cleanTitle)])
        var lastError: Error?
        for (index, items) in attempts.enumerated() {
            try Task.checkCancellation()
            do {
                let found = try await searchVersions(items: items, wifiOnly: wifiOnly)
                if index == attempts.count - 1 {
                    // Solo por título: se prefieren las que traen al artista; si ninguna, todas (el usuario elige).
                    let key = LyricsQuery.fold(primary)
                    let same = found.filter { LyricsQuery.fold($0.artist).contains(key) }
                    if !found.isEmpty { return same.isEmpty ? found : same }
                } else if !found.isEmpty {
                    return found
                }
            } catch LyricsFailure.missing {
            } catch LyricsFailure.invalid {
                throw LyricsFailure.invalid
            } catch {
                lastError = error
                if error is CancellationError { throw error }
            }
        }
        if let lastError { throw lastError }
        return []
    }
    private func searchVersions(items: [URLQueryItem], wifiOnly: Bool) async throws -> [LyricsVersion] {
        let wait = nextRequest.timeIntervalSinceNow
        if wait > 8 { throw LyricsFailure.throttled }
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()
        var url = URLComponents(string: "https://lrclib.net/api/search")!
        url.queryItems = items
        var request = URLRequest(url: url.url!)
        request.timeoutInterval = 25
        request.setValue("MusiX/2.9.5 (iOS; personal-use lyrics client)", forHTTPHeaderField: "User-Agent")
        request.allowsCellularAccess = !wifiOnly
        request.allowsExpensiveNetworkAccess = !wifiOnly
        request.allowsConstrainedNetworkAccess = !wifiOnly
        nextRequest = Date().addingTimeInterval(0.85)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsFailure.server }
        if http.statusCode == 429 {
            let raw = http.value(forHTTPHeaderField: "Retry-After") ?? "60"
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let delay = Double(raw) ?? formatter.date(from: raw)?.timeIntervalSinceNow ?? 60
            nextRequest = Date().addingTimeInterval(max(1, delay) * Double.random(in: 1.0...1.3))
            throw LyricsFailure.throttled
        }
        guard http.statusCode != 404 else { throw LyricsFailure.missing }
        guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("json") == true else { throw LyricsFailure.server }
        // Decodificación tolerante: un elemento raro ya no tira toda la lista.
        let lossy = try JSONDecoder().decode([LossyLyricsVersion].self, from: data)
        return lossy.compactMap { $0.value }
    }
    private func requestBetter(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        let wait = nextBetterRequest.timeIntervalSinceNow
        if wait > 8 { throw LyricsFailure.betterThrottled }
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()
        var url = URLComponents(string: "https://api.betterlyrics.org/getLyrics")!
        let realAlbum = query.album.hasPrefix("Online · ") || query.album.hasPrefix("Descargadas · ") ? "" : query.album
        let seconds = query.seconds ?? 0
        let duration = seconds.isFinite && seconds >= 1 && seconds <= 86400 ? String(Int(seconds.rounded())) : "0"
        url.queryItems = [
            URLQueryItem(name: "s", value: query.title),
            URLQueryItem(name: "a", value: query.artist),
            URLQueryItem(name: "al", value: realAlbum),
            URLQueryItem(name: "d", value: duration)
        ]
        var request = URLRequest(url: url.url!)
        request.timeoutInterval = 25
        request.setValue("MusiX/2.9.5 (iOS; personal-use lyrics client)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.allowsCellularAccess = !wifiOnly
        request.allowsExpensiveNetworkAccess = !wifiOnly
        request.allowsConstrainedNetworkAccess = !wifiOnly
        nextBetterRequest = Date().addingTimeInterval(0.85)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsFailure.betterServer }
        if http.statusCode == 429 {
            let raw = http.value(forHTTPHeaderField: "Retry-After") ?? "60"
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let delay = Double(raw) ?? formatter.date(from: raw)?.timeIntervalSinceNow ?? 60
            nextBetterRequest = Date().addingTimeInterval(max(1, delay) * Double.random(in: 1.0...1.3))
            throw LyricsFailure.betterThrottled
        }
        // A cache miss may need a key. No key is bundled or requested; try the next source.
        if [204, 401, 403, 404].contains(http.statusCode) { throw LyricsFailure.missing }
        guard http.statusCode == 200, data.count <= 2_000_000,
              let record = try? JSONDecoder().decode(BetterLyricsRecord.self, from: data) else { throw LyricsFailure.betterServer }
        guard let ttml = record.ttml, let parsed = BetterTTMLParser.parse(ttml), !parsed.lrc.isEmpty else { throw LyricsFailure.missing }
        return LyricsResponse(words: parsed.words, plainLyrics: parsed.lrc, syncedLyrics: LRCParser.lines(parsed.lrc).isEmpty ? nil : parsed.lrc, instrumental: false)
    }
    private func requestOVH(query: LyricsQuery, wifiOnly: Bool) async throws -> LyricsResponse {
        let wait = nextOVHRequest.timeIntervalSinceNow
        if wait > 8 { throw LyricsFailure.ovhThrottled }
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()
        // Encode each path component separately, including slashes, query and fragment characters.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard !query.title.isEmpty, !query.artist.isEmpty,
              let artist = query.artist.addingPercentEncoding(withAllowedCharacters: allowed),
              let title = query.title.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://api.lyrics.ovh/v1/" + artist + "/" + title) else { throw LyricsFailure.invalid }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("MusiX/2.9.5 (iOS; personal-use lyrics client)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.allowsCellularAccess = !wifiOnly
        request.allowsExpensiveNetworkAccess = !wifiOnly
        request.allowsConstrainedNetworkAccess = !wifiOnly
        nextOVHRequest = Date().addingTimeInterval(0.85)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsFailure.ovhServer }
        if http.statusCode == 429 {
            let raw = http.value(forHTTPHeaderField: "Retry-After") ?? "60"
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let delay = Double(raw) ?? formatter.date(from: raw)?.timeIntervalSinceNow ?? 60
            nextOVHRequest = Date().addingTimeInterval(max(1, delay) * Double.random(in: 1.0...1.3))
            throw LyricsFailure.ovhThrottled
        }
        if [204, 404].contains(http.statusCode) { throw LyricsFailure.missing }
        guard http.statusCode == 200, data.count <= 2_000_000,
              let record = try? JSONDecoder().decode(OVHLyricsRecord.self, from: data) else { throw LyricsFailure.ovhServer }
        let text = record.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { throw LyricsFailure.missing }
        return LyricsResponse(plainLyrics: text, syncedLyrics: nil, instrumental: false)
    }
}

@MainActor final class LyricsStore: ObservableObject {
    static let shared = LyricsStore()
    @Published private(set) var records: [UUID: SavedLyrics] = [:]
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var loading: Set<UUID> = []
    @Published private(set) var wifi = false
    @Published private(set) var bulkRunning = false
    /// 3.2.4 (2º pase): revisión propia de las letras guardadas; sube al guardar/borrar una, para
    /// que la búsqueda por letra de Buscar vea los cambios sin tocar la biblioteca.
    @Published private(set) var lyricsRevision = 0
    @Published private(set) var bulkStatus = ""
    /// b162: canciones cuya letra se está alineando palabra por palabra con el audio (IA).
    @Published private(set) var aligning: Set<UUID> = []
    /// b204: progreso real de la detección por canción (0...1), para la barra del botón.
    @Published private(set) var alignProgress: [UUID: Double] = [:]
    /// b206: progreso/errores de la descarga de los modelos Kroko (Ajustes > Letras), por idioma.
    @Published private(set) var krokoProgress: [String: Double] = [:]
    @Published private(set) var krokoError: [String: String] = [:]
    func krokoInstalled(_ lang: String) -> Bool { KrokoModel.installed(lang) }
    func installKroko(_ lang: String) {
        guard krokoProgress[lang] == nil, !KrokoModel.installed(lang) else { return }
        krokoProgress[lang] = 0; krokoError[lang] = nil
        Task { [weak self] in
            do {
                try await KrokoModel.download(lang) { fraction in
                    Task { @MainActor [weak self] in self?.krokoProgress[lang] = fraction }
                }
                await MainActor.run { [weak self] in self?.krokoProgress[lang] = nil }
            } catch {
                await MainActor.run { [weak self] in
                    self?.krokoProgress[lang] = nil
                    self?.krokoError[lang] = "No se pudo descargar: " + error.localizedDescription
                }
            }
        }
    }
    private let monitor = NWPathMonitor()
    private var bulkTask: Task<Void, Never>?
    private var inFlight: [UUID: Task<SavedLyrics?, Never>] = [:]
    private var searchTickets: [UUID: Int] = [:]
    private let folder: URL
    init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MusiXLyrics", isDirectory: true)
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in self?.wifi = available }
        }
        monitor.start(queue: DispatchQueue(label: "musix.lyrics.wifi"))
    }
    // MARK: - 3.2.4 (petición suya): buscar canciones Offline por una frase parecida de su letra
    /// Índice perezoso de las letras YA guardadas en este iPhone: por canción, pares de cada línea
    /// plegada para comparar y su ORIGINAL legible (sin marcas LRC) para mostrarla. Solo archivos
    /// locales (una pista de streaming guardada en Biblioteca no es contenido offline). Se
    /// reconstruye al cambiar la revisión de letras, no en cada tecla.
    private var lyricIndexRevision = -1
    /// 3.2.4 (3er pase): el índice guarda Songs; también ha de invalidarse cuando cambia la
    /// BIBLIOTECA (importar, restaurar, metadatos, online→descargada), no solo al guardar una letra.
    private var lyricIndexSongsRevision = -1
    private var lyricIndex: [UUID: [(folded: String, shown: String)]] = [:]
    /// Quita las marcas de tiempo LRC («[01:23.45]») dejando la línea tal como se canta.
    private static func stripLRCTags(_ line: String) -> String {
        line.replacingOccurrences(of: #"\[[\d:.\[\]]+\]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func rebuildLyricIndex(library: MusicLibrary) {
        lyricIndexRevision = lyricsRevision
        lyricIndexSongsRevision = library.songsRevision
        var index: [UUID: [(folded: String, shown: String)]] = [:]
        for song in library.songs where song.onlineTrack == nil {
            guard let saved = cached(song) else { continue }
            let lines = saved.text.components(separatedBy: .newlines).map(Self.stripLRCTags).filter { !$0.isEmpty }
            if !lines.isEmpty {
                index[song.id] = lines.map { ($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_ES")), $0) }
            }
        }
        lyricIndex = index
    }
    /// Canciones cuya letra guardada contiene la frase (o, si no está entera, una línea con TODAS
    /// las palabras de 4+ letras de la frase: la búsqueda «parecida» que pidió, con evidencia por
    /// línea, no palabras dispersas por toda la letra). Devuelve la línea ORIGINAL donde aparece,
    /// para mostrar «se parece la letra a…» con evidencia real. Sin coincidencia no hay fila.
    func lyricHits(_ query: String, library: MusicLibrary, excluding: Set<UUID>) -> [(song: Song, line: String)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 4 else { return [] } // frases de 1-3 letras no dicen nada de una letra
        if lyricIndexRevision != lyricsRevision || lyricIndexSongsRevision != library.songsRevision { rebuildLyricIndex(library: library) }
        let folded = q.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_ES"))
        let words = folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 }
        var hits: [(song: Song, line: String)] = []
        for song in library.songs where !excluding.contains(song.id) && song.onlineTrack == nil {
            guard let lines = lyricIndex[song.id] else { continue }
            if let hit = lines.first(where: { $0.folded.contains(folded) }) {
                hits.append((song, hit.shown))
                continue
            }
            // «Parecida»: la frase entera no está, pero UNA línea junta todas las palabras.
            guard words.count >= 2, let hit = lines.first(where: { line in words.allSatisfy({ line.folded.contains($0) }) }) else { continue }
            hits.append((song, hit.shown))
        }
        return hits
    }

    static func signature(_ song: Song) -> String {
        [ArtistCredit.key(song.displayTitle), ArtistCredit.key(song.displayArtist), ArtistCredit.key(song.album ?? ""), String(song.seconds ?? 0)].joined(separator: "|")
    }
    private func url(_ song: Song) -> URL { folder.appendingPathComponent(song.id.uuidString).appendingPathExtension("json") }
    func cached(_ song: Song) -> SavedLyrics? {
        if let value = records[song.id], value.manual || value.signature == Self.signature(song) { return value }
        guard let data = try? Data(contentsOf: url(song)), let value = try? JSONDecoder().decode(SavedLyrics.self, from: data),
              value.manual || value.signature == Self.signature(song) else { return nil }
        return value
    }
    private func persist(_ value: SavedLyrics, for song: Song) throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url(song), options: .atomic)
        } catch { throw LyricsFailure.disk }
        records[song.id] = value
        errors[song.id] = nil
        lyricsRevision += 1
    }
    func save(_ text: String, for song: Song) throws {
        try persist(SavedLyrics(signature: Self.signature(song), text: text, instrumental: false, manual: true), for: song)
    }
    @discardableResult func load(_ song: Song, wifiOnly: Bool = false) async -> SavedLyrics? {
        if let value = cached(song) {
            records[song.id] = value
            // 0.5.12 («las letras palabra por palabra no van»): una letra guardada ANTES de los
            // tiempos por palabra se quedaba sin karaoke para siempre. Si está sincronizada pero sin
            // palabras y no se ha intentado aún, se pide UNA vez más en segundo plano (Better Lyrics
            // da tiempos por palabra en su caché; comprobado 2026-11-03 con un tema popular). Si la
            // fuente no los tiene, se marca y no se vuelve a pedir. La letra por línea se ve igual
            // mientras tanto; si llegan palabras, persist() actualiza la pantalla.
            if !value.manual, value.words == nil, value.wordLookupDone != true, !LRCParser.lines(value.text).isEmpty {
                Task { [weak self] in
                    guard let self else { return }
                    var marked = value
                    marked.wordLookupDone = true
                    if let response = try? await LyricsClient.shared.fetch(query: LyricsQuery(song: song), wifiOnly: false),
                       let words = response.words, !words.isEmpty,
                       !(response.syncedLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        marked.words = words
                    }
                    try? self.persist(marked, for: song)
                }
            }
            return value
        }
        if let task = inFlight[song.id] { return await task.value }
        loading.insert(song.id); errors[song.id] = nil
        let task = Task<SavedLyrics?, Never> { [weak self] in
            guard let self else { return nil }
            defer { self.loading.remove(song.id); self.inFlight[song.id] = nil }
            do {
                if wifiOnly && !self.wifi { throw LyricsFailure.wifi }
                var exactQuery = LyricsQuery(song: song)
                exactQuery.allowFuzzy = false
                let response = try await LyricsClient.shared.fetch(query: exactQuery, wifiOnly: wifiOnly)
                // A hand edit made while downloading always wins.
                if let manual = self.cached(song), manual.manual { return manual }
                let synced = response.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let plain = response.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let text = synced.isEmpty ? plain : synced
                guard response.instrumental || !text.isEmpty else { throw LyricsFailure.missing }
                let value = SavedLyrics(signature: Self.signature(song), text: text, instrumental: response.instrumental, manual: false,
                                        words: synced.isEmpty ? nil : response.words)
                try self.persist(value, for: song)
                return value
            } catch {
                if let manual = self.cached(song), manual.manual { return manual }
                self.errors[song.id] = error.localizedDescription
                return nil
            }
        }
        inFlight[song.id] = task
        return await task.value
    }
    /// 2.9.5: búsqueda manual desde el reproductor ("Buscar con estos datos"). Misma cadena de
    /// fuentes y mismos reintentos que la automática, pero con el título y el artista que escriba
    /// él. Lo encontrado se guarda como letra manual de esta canción: ni la descarga por wifi ni
    /// la búsqueda automática la reemplazan después.
    @discardableResult func search(title: String, artist: String, for song: Song) async -> SavedLyrics? {
        let query = LyricsQuery(title: title, artist: artist, song: song)
        // 3.0.17: before, a search typed by hand while the automatic download of the same song was still running just
        // returned the automatic result and the title/artist the user typed were never searched. Wait for it, then search.
        // Several tasks waiting on the same download resume in no guaranteed order, so order is decided by a ticket taken
        // here: after waiting, only the NEWEST request for this song still runs; an older one that was overtaken returns
        // whatever is stored. A search that already started is waited for, so it can never save over a newer one.
        let ticket = (searchTickets[song.id] ?? 0) + 1
        searchTickets[song.id] = ticket
        while let task = inFlight[song.id] { _ = await task.value }
        guard searchTickets[song.id] == ticket else { return cached(song) }
        loading.insert(song.id); errors[song.id] = nil
        let task = Task<SavedLyrics?, Never> { [weak self] in
            guard let self else { return nil }
            defer { self.loading.remove(song.id); self.inFlight[song.id] = nil }
            do {
                let response = try await LyricsClient.shared.fetch(query: query, wifiOnly: false)
                let synced = response.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let plain = response.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let text = synced.isEmpty ? plain : synced
                guard response.instrumental || !text.isEmpty else { throw LyricsFailure.missing }
                let value = SavedLyrics(signature: Self.signature(song), text: text, instrumental: response.instrumental, manual: true,
                                        words: synced.isEmpty ? nil : response.words)
                try self.persist(value, for: song)
                return value
            } catch {
                self.errors[song.id] = error.localizedDescription
                return nil
            }
        }
        inFlight[song.id] = task
        return await task.value
    }
    /// 3.2.4: versiones reales disponibles en LRCLIB para esta canción (para elegir otra sincronización).
    func versions(for song: Song) async throws -> [LyricsVersion] {
        let found = try await LyricsClient.shared.versions(query: LyricsQuery(song: song), wifiOnly: false)
        let usable = found.filter { $0.instrumental == true || $0.synced || $0.plain }
        let target = song.seconds ?? 0
        // Sincronizadas primero; dentro de cada grupo, la duración más cercana a la de la canción primero.
        return usable.sorted { a, b in
            if a.synced != b.synced { return a.synced }
            guard target > 0 else { return false }
            return abs((a.duration ?? target) - target) < abs((b.duration ?? target) - target)
        }
    }
    /// 3.2.4: aplica la versión elegida. Se guarda como letra manual para que la descarga
    /// automática o la de wifi no la reemplacen después (igual que «Buscar con estos datos»).
    @discardableResult func useVersion(_ version: LyricsVersion, for song: Song) async -> SavedLyrics? {
        while let task = inFlight[song.id] { _ = await task.value }
        loading.insert(song.id); errors[song.id] = nil
        defer { loading.remove(song.id) }
        let synced = version.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plain = version.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = synced.isEmpty ? plain : synced
        guard version.instrumental == true || !text.isEmpty else {
            errors[song.id] = LyricsFailure.missing.localizedDescription
            return nil
        }
        let value = SavedLyrics(signature: Self.signature(song), text: text, instrumental: version.instrumental == true, manual: true, words: nil)
        do { try persist(value, for: song); return value }
        catch { errors[song.id] = error.localizedDescription; return nil }
    }
    /// b162: detecta palabra por palabra. Reconoce el audio EN EL DISPOSITIVO (b206: sherpa-onnx con el modelo Kroko), alinea lo oído con la
    /// letra guardada (frase a frase o texto entero) y guarda los tiempos por palabra. Devuelve un mensaje para el usuario.
    func detectWords(for song: Song, audioURL: URL?) async -> String {
        guard let value = cached(song), !value.instrumental else { return "Esta canción no tiene letra guardada." }
        guard let audioURL else {
            return "Solo funciona con canciones guardadas en el iPhone (hace falta el audio). En las de streaming se mantiene el avance de la fuente."
        }
        guard !aligning.contains(song.id) else { return "Ya se está detectando." }
        aligning.insert(song.id)
        alignProgress[song.id] = 0
        defer { aligning.remove(song.id); alignProgress[song.id] = nil }
        do {
            let result = try await LyricsWordAligner.align(text: value.text, audioURL: audioURL) { fraction in
                Task { @MainActor [weak self] in self?.alignProgress[song.id] = fraction }
            }
            var updated = SavedLyrics(signature: value.signature, text: (result.lrc.isEmpty ? value.text : result.lrc), instrumental: false, manual: value.manual, words: result.words)
            updated.wordLookupDone = true
            updated.aiWords = true
            try persist(updated, for: song)
            if result.estimated { return "El reconocimiento oyó muy pocas palabras (la música tapa la voz). He repartido las palabras de cada línea por su duración dentro del tiempo de la línea: no es exacto, pero se mueve palabra a palabra. Se puede repetir cuando quieras." }
            return "Listo: se detectaron " + String(result.matched) + " de " + String(result.total) + " palabras en el audio; el resto se reparte entre las detectadas."
        } catch {
            return error.localizedDescription
        }
    }
    func startBulk(_ songs: [Song]) {
        guard !bulkRunning else { return }
        guard wifi else { bulkStatus = LyricsFailure.wifi.localizedDescription; return }
        bulkRunning = true
        bulkTask = Task { [weak self] in
            guard let self else { return }
            defer { self.bulkRunning = false; self.bulkTask = nil }
            var saved = 0; var missing = 0; var failed = 0; var consecutiveErrors = 0
            for (index, song) in songs.enumerated() {
                guard !Task.isCancelled else { self.bulkStatus = "Descarga cancelada. Las letras guardadas se conservan."; return }
                guard self.wifi else { self.bulkStatus = "Descarga detenida: se perdió la red wifi. Las letras guardadas se conservan."; return }
                self.bulkStatus = "\(index + 1)/\(songs.count): \(song.displayTitle)"
                if self.cached(song) != nil { saved += 1; consecutiveErrors = 0; continue }
                if await self.load(song, wifiOnly: true) != nil { saved += 1; consecutiveErrors = 0 }
                else {
                    let error = self.errors[song.id] ?? ""
                    if error == LyricsFailure.missing.localizedDescription || error == LyricsFailure.invalid.localizedDescription {
                        missing += 1; consecutiveErrors = 0
                    } else {
                        // 2.9.5: un fallo puntual ya no para la lista. Solo se detiene si varias
                        // seguidas fallan (sin red o todos los servicios pidiendo esperar).
                        failed += 1; consecutiveErrors += 1
                        if consecutiveErrors >= 3 {
                            self.bulkStatus = "Descarga detenida tras varios fallos seguidos. \(saved) guardadas. " + error; return
                        }
                    }
                }
            }
            self.bulkStatus = "\(saved) letras disponibles offline; \(missing) sin letra" + (failed > 0 ? "; \(failed) con error de conexión." : ".")
        }
    }
    func cancelBulk() { bulkTask?.cancel() }
}

struct LyricsDownloadSection: View {
    let songs: [Song]
    @ObservedObject private var store = LyricsStore.shared
    var body: some View {
        Section("Letras offline") {
            Button { store.startBulk(songs) } label: { Label("Descargar todas las letras por wifi", systemImage: "text.badge.plus") }
                .disabled(store.bulkRunning || songs.isEmpty)
            if store.bulkRunning { ProgressView(); Button("Cancelar descarga", role: .cancel) { store.cancelBulk() } }
            if !store.bulkStatus.isEmpty { Text(store.bulkStatus).font(.caption).foregroundStyle(.secondary) }
            Text("Solo por wifi y con la app abierta. Las letras descargadas y tus cambios se guardan en el dispositivo. Busca en LRCLIB, Better Lyrics y lyrics.ovh: si una fuente falla o no tiene la letra, prueba la siguiente, y los errores de conexión se reintentan solos. No todas las canciones están disponibles.")
                .font(.caption).foregroundStyle(.secondary)
        }.listRowBackground(Color(white: 0.11))
    }
}

/// b206: Ajustes > Letras — modelos de la IA de detección palabra a palabra (español e inglés).
/// Se descargan una vez (~156 MB por idioma) con barra de progreso; después todo es local.
struct KrokoModelSection: View {
    @ObservedObject private var store = LyricsStore.shared
    var body: some View {
        Section("Detección de palabras (IA)") {
            ForEach(KrokoModel.langs) { lang in
                HStack {
                    Text(lang.name)
                    Spacer()
                    if store.krokoInstalled(lang.id) {
                        Label("Instalado", systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(.green)
                    } else if let fraction = store.krokoProgress[lang.id] {
                        ProgressView(value: fraction)
                    } else {
                        Button("Descargar (~156 MB)") { store.installKroko(lang.id) }
                    }
                }
                if let error = store.krokoError[lang.id] { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Text("Modelos Kroko (Banafo, CC-BY-SA) sobre sherpa-onnx: 100 % en el dispositivo, gratis y sin límites, sin cuenta. Se descargan una sola vez; después la detección funciona sin internet.")
                .font(.caption).foregroundStyle(.secondary)
        }.listRowBackground(Color(white: 0.11))
    }
}

struct LyricsEditor: View {
    let song: Song
    @ObservedObject private var store = LyricsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?
    @State private var loaded = false
    @State private var edited = false
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                explicitTitle(song).font(.headline)
                Text("Pega o corrige la letra. Con tiempos LRC, por ejemplo [00:12.50] Hola, se sincroniza. Sin tiempos se muestra como texto.").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $text).scrollContentBackground(.hidden).padding(8).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .autocorrectionDisabled().accessibilityLabel(L("Letra de la canción"))
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                Text("Solo cambia tu copia local, no se publica en LRCLIB, Better Lyrics ni lyrics.ovh.").font(.caption).foregroundStyle(.secondary)
            }.padding().background(Color.black).navigationTitle("Letras").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Guardar") {
                            do { try store.save(text, for: song); dismiss() } catch { self.error = error.localizedDescription }
                        }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .onAppear { if !loaded { text = store.cached(song)?.text ?? ""; loaded = true } }
                .onChange(of: text) { _, _ in edited = true }
                .task {
                    guard store.cached(song) == nil else { return }
                    let result = await store.load(song)
                    if !edited, text.isEmpty { text = result?.text ?? "" }
                }
        }.preferredColorScheme(.dark).tint(Accent.ivory.color)
    }
}

// MARK: - 2.9.5: buscar la letra en Google sin salir de la app

/// Navegador Safari dentro de la app: permite seleccionar y copiar el texto de la
/// página, para pegar la letra en "Pegar mi letra".
#if os(iOS)
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#else
import WebKit
/// Mac: navegador embebido (WKWebView) dentro de la app. Permite seleccionar y copiar el texto de la
/// página, igual que en iOS, para pegar la letra en "Pegar mi letra". Con barra mínima para cerrar.
struct SafariView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(url.host ?? url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Listo") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            MusyxWebView(url: url)
        }.frame(minWidth: 520, minHeight: 600)
    }
}
private struct MusyxWebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.load(URLRequest(url: url))
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif

enum GoogleLyrics {
    /// Busca "nombre de la canción + artista + letra" en Google, como pidió Yitxhak.
    static func url(title: String, artist: String) -> URL? {
        let query = [title, artist, "letra"]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !query.isEmpty, var components = URLComponents(string: "https://www.google.com/search") else { return nil }
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        return components.url
    }
}

struct LyricsScreen: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var store = LyricsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editor: Song?
    @State private var showGoogle = false
    @State private var showVersions = false
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let song = library.currentSong {
                    HStack(spacing: 12) {
                        CoverView(image: library.artwork[song.id], size: 50, accent: Accent.ivory.color)
                        VStack(alignment: .leading, spacing: 4) {
                            explicitTitle(song).font(.headline).lineLimit(2)
                            Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }.padding(20)
                    if let value = store.cached(song) {
                        if value.instrumental { Spacer(); Text("Instrumental · Sin letra").foregroundStyle(.secondary); Spacer() }
                        else { LyricsBody(text: value.text, words: value.words, clock: library.clock, playing: library.isPlaying).id(song.id) }
                    } else if store.loading.contains(song.id) { Spacer(); ProgressView("Buscando letra…"); Spacer() }
                    else {
                        Spacer()
                        ScrollView { LyricsCandidatesPicker(song: song, onGoogle: { showGoogle = true }, onPaste: { editor = song }).padding(.horizontal, 20) }
                        Spacer()
                    }
                } else { Spacer(); Text("No hay ninguna canción reproduciéndose"); Spacer() }
            }.frame(maxWidth: .infinity).background { PlayerBackdrop(library: library) }
                .navigationTitle("Letras").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Cerrar") { dismiss() } }
                    // 3.2.4 (petición suya): «Versiones» abre otras transcripciones reales de esta
                    // canción (LRCLIB) para elegir otra sincronización si la actual no encaja.
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 18) {
                            Button("Versiones") { showVersions = true }.disabled(library.currentSong == nil)
                            Button("Editar") { editor = library.currentSong }.disabled(library.currentSong == nil)
                        }
                    }
                }
                .task(id: library.currentSong?.id) { if let song = library.currentSong { await store.load(song) } }
                .sheet(isPresented: $showVersions) {
                    if let song = library.currentSong { LyricsVersionsSheet(song: song) }
                }
                .sheet(item: $editor) { LyricsEditor(song: $0) }
                .sheet(isPresented: $showGoogle) {
                    if let song = library.currentSong, let url = GoogleLyrics.url(title: song.displayTitle, artist: song.displayArtist) {
                        SafariView(url: url).ignoresSafeArea()
                    }
                }
        }.preferredColorScheme(.dark).tint(Accent.ivory.color)
    }
}

struct LyricsBody: View {
    let text: String
    /// 3.0.0 Alpha 6: tiempos por palabra (solo si la fuente los daba). Sin ellos, resaltado por línea como siempre.
    var words: [WordLine]? = nil
    @ObservedObject var clock: PlaybackClock
    let playing: Bool
    /// Falso cuando el reproductor esta cerrado (panel aparcado fuera de pantalla).
    var visible: Bool = true
    /// 2.9.5: tocar una línea sincronizada lleva la canción a ese momento (como en Apple Music).
    var onSeek: ((Double) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @State private var follow = true
    @State private var lines: [LyricLine] = []
    /// b209 (BUILD 11): tamaño de la letra (Ajustes > Aspecto): 0 pequeña, 1 normal, 2 grande.
    @AppStorage("lyricsSize") private var lyricsSize = 1
    private var sizeScale: CGFloat { lyricsSize == 0 ? 0.85 : (lyricsSize == 2 ? 1.2 : 1) }
    /// b209 (BUILD 11): las líneas entran con un ligero ascenso escalonado y fundido cuando aparece la letra.
    @State private var entered = false
    private var active: Int? { lines.last(where: { $0.time <= clock.elapsed })?.id }
    /// 4.0.0 build 3: la línea que suena nítida y el resto cada vez más difuminado según su distancia (como Apple Music).
    private func lyricBlur(_ id: Int) -> CGFloat {
        guard let active else { return 1.6 }
        let distance = abs(id - active)
        return distance == 0 ? 0 : min(4.5, 1.0 + CGFloat(distance) * 0.8)
    }
    /// Los tiempos por palabra solo valen si hay uno por línea y sus tiempos cuadran con los de la línea.
    private var wordLines: [WordLine]? {
        guard let words, words.count == lines.count else { return nil }
        for (index, line) in words.enumerated() where !line.words.isEmpty {
            if abs(line.time - lines[index].time) > 1 { return nil }
        }
        return words
    }
    /// 3.0.0 Alpha 6: karaoke real en la línea que suena. El blanco AVANZA DE FORMA CONTINUA dentro
    /// de cada palabra mientras se canta (sus tiempos begin/end reales de la fuente, sin inventar),
    /// y las palabras cantadas quedan ya blancas. TimelineView da el movimiento fino; el reloj de
    /// reproducción solo publica 4 veces por segundo.
    @ViewBuilder private func karaokeLine(_ line: WordLine) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !playing || !visible)) { context in
            let now = clock.live(at: context.date, playing: playing)
            KaraokeWords(line: line, now: now)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.words.map(\.text).joined(separator: " "))
    }
    /// 3.0.0 Alpha 7: letras con tiempos solo por LÍNEA. Antes la línea entera se ponía blanca de golpe;
    /// ahora el blanco la recorre poco a poco de izquierda a derecha entre su tiempo y el de la siguiente
    /// línea (aproximación honesta: la fuente no da tiempos por palabra para esa canción).
    @ViewBuilder private func progressiveLine(_ line: LyricLine, next: Double?) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !playing || !visible)) { context in
            let now = clock.live(at: context.date, playing: playing)
            let end = next ?? (clock.duration > line.time ? clock.duration : line.time + 4)
            let span = end - line.time
            let fraction = span > 0.2 ? min(1, max(0, (now - line.time) / span)) : 1
            ProgressiveLineWords(text: line.text.isEmpty ? "♪" : line.text, fraction: fraction)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }
    var body: some View {
        Group {
            if lines.isEmpty {
                // 3.0.0 Alpha 11.8: letra grande alineada a la IZQUIERDA, como en la referencia
                // (antes centrada y redondeada).
                ScrollView { Text(text).font(.system(size: 28 * sizeScale, weight: .bold)).multilineTextAlignment(.leading).lineSpacing(10).frame(maxWidth: .infinity, alignment: .leading).padding(24) }
            } else {
                VStack(spacing: 0) {
                    if !follow { Button("Seguir la canción") { follow = true }.padding(8) }
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 22) {
                                ForEach(lines) { line in
                                    // 0.6.3 (petición suya, punto 5): la línea que ya pasó se queda CANTADA
                                    // (palabras en blanco o línea entera recorrida); antes volvía a apagarse
                                    // al dejar de sonar y parecía que la letra no se guardaba.
                                    let entry = wordLines?[line.id]
                                    let isActive = line.id == active
                                    let isPast = !isActive && active != nil && line.id < active!
                                    let karaoke = isActive && entry?.words.isEmpty == false ? entry : nil
                                    ZStack(alignment: .leading) {
                                        if let karaoke { karaokeLine(karaoke).transition(.identity) }
                                        else if isActive {
                                            progressiveLine(line, next: line.id + 1 < lines.count ? lines[line.id + 1].time : nil).transition(.identity)
                                        } else if isPast, let entry, !entry.words.isEmpty {
                                            KaraokeWords(line: entry, now: .infinity).transition(.identity)
                                        } else if isPast {
                                            ProgressiveLineWords(text: line.text.isEmpty ? "♪" : line.text, fraction: 1).transition(.identity)
                                        } else {
                                            // 3.2.4 (petición suya: paso entre bloques más fluido): las líneas que
                                            // no suenan usan el MISMO reparto por palabras que la línea activa.
                                            // Antes eran un Text aparte y al cambiar de bloque la línea se
                                            // re-maquetaba de golpe (salto). Atenuadas como antes (0.55 x 0.58 ~ 0.32).
                                            ProgressiveLineWords(text: line.text.isEmpty ? "♪" : line.text, fraction: 0)
                                                .opacity(0.58).transition(.identity)
                                        }
                                    }
                                        // 3.0.0 Alpha 11.8: sincronizada también a la izquierda (referencia);
                                        // la línea activa va en blanco y el resto atenuado, como ya hacía.
                                        // 3.0.0 Beta 1 (petición suya): las líneas que NO suenan van
                                        // DESENFOCADAS para que destaque la blanca, y la blanca un poco
                                        // más grande (escala 1.05 en vez de 1).
                                        // 4.0.0 build 4: al pasar una línea de «apagada» a «sonando» a «cantada» cambia la VISTA que la dibuja; con la
                                        // animación de abajo SwiftUI fundía la antigua con la nueva a la vez (la letra salía duplicada unos instantes).
                                        // Sin transición: el cambio de vista es instantáneo y solo se anima el escalado, el desenfoque y la subida.
                                        .font(.system(size: 30 * sizeScale, weight: .bold))
                                        .blur(radius: lyricBlur(line.id))
                                        .scaleEffect(line.id == active ? 1.05 : 0.94, anchor: .leading)
                                        .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: active)
                                        // b215: entrada de la letra más rápida y distinta: antes cada línea subía 22 pt en 0,75 s con retraso escalonado;
                                        // ahora aparece con un escalado suave desde el borde izquierdo (muelle de 0,25 s, retraso mínimo).
                                        .opacity(entered ? 1 : 0)
                                        .scaleEffect(entered ? 1 : 0.9, anchor: .leading)
                                        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85).delay(Double(min(abs(line.id - (active ?? 0)), 6)) * 0.02), value: entered)
                                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).id(line.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture { follow = true; onSeek?(line.time) }
                                }
                            }.padding(.horizontal, 24).padding(.vertical, 100)
                        }
                        .simultaneousGesture(DragGesture(minimumDistance: 15).onChanged { _ in follow = false })
                        .onChange(of: active) { _, id in
                            if follow, let id { withAnimation(reduceMotion ? nil : .smooth(duration: 0.65)) { proxy.scrollTo(id, anchor: .center) } }
                        }
                        .onChange(of: follow) { _, enabled in if enabled, let id = active { proxy.scrollTo(id, anchor: .center) } }
                        .onChange(of: lines.count) { _, _ in if let id = active { proxy.scrollTo(id, anchor: .center) } }
                        .onAppear { if let id = active { proxy.scrollTo(id, anchor: .center) } }
                    }
                }
            }
        }.onAppear {
            lines = LRCParser.lines(text)
            if reduceMotion { entered = true } else { withAnimation { entered = true } }
        }.onChange(of: text) { _, value in lines = LRCParser.lines(value) }
    }
}


// MARK: - 3.0.0 Alpha 6: karaoke continuo con tiempos por palabra reales

/// Las palabras de una línea colocadas como un texto normal (se parten en filas centradas),
/// para colorear cada palabra por separado sin romper las líneas largas.
private struct KaraokeWords: View {
    let line: WordLine
    let now: Double
    var body: some View {
        WordFlowLayout(spacing: 8, rowSpacing: 6) {
            ForEach(Array(line.words.enumerated()), id: \.offset) { pair in
                KaraokeWord(text: pair.element.text, fraction: fraction(pair.element))
            }
        }
    }
    /// 0 = no cantada, 1 = cantada, en medio = el blanco la va rellenando mientras se canta.
    private func fraction(_ word: WordLine.Word) -> Double {
        if now >= word.end { return 1 }
        if now <= word.time { return 0 }
        let span = word.end - word.time
        guard span > 0.05 else { return now >= word.time ? 1 : 0 }
        return min(1, max(0, (now - word.time) / span))
    }
}

private struct KaraokeWord: View {
    let text: String
    let fraction: Double
    var body: some View {
        Text(text)
            .foregroundStyle(Color.white.opacity(0.55))
            .overlay(alignment: .leading) {
                if fraction > 0 {
                    Text(text).foregroundStyle(.white)
                        .mask(alignment: .leading) {
                            GeometryReader { geo in
                                Rectangle().frame(width: geo.size.width * fraction)
                            }
                        }
                }
            }
            // Efecto tipo Apple, aplicado a la palabra ENTERA (texto base y blanco juntos, sin duplicar): sube un poco mientras se canta.
            // b215: la subida es continua con lo que se canta (antes saltaba en tres escalones) y se suaviza con un muelle corto.
            .offset(y: -2.5 * min(1, max(0, fraction) * 4))
            .animation(.smooth(duration: 0.35), value: (min(1, max(0, fraction) * 4) * 20).rounded())
    }
}

/// 3.0.0 Alpha 8: el blanco recorre la línea PALABRA A PALABRA; si la frase ocupa dos renglones,
/// primero termina el de arriba y luego sigue por el de abajo (nunca los dos a la vez). Reparto por
/// número de letras: aproximación, la fuente solo da tiempos por línea.
private struct ProgressiveLineWords: View {
    let text: String
    /// 0...1 cuánto va recorrido de la línea entera.
    let fraction: Double
    private var words: [String] { text.split(separator: " ").map(String.init) }
    var body: some View {
        WordFlowLayout(spacing: 8, rowSpacing: 6) {
            ForEach(Array(words.enumerated()), id: \.offset) { pair in
                KaraokeWord(text: pair.element, fraction: wordFraction(pair.offset))
            }
        }
    }
    private func wordFraction(_ index: Int) -> Double {
        let counts = words.map { Double($0.count + 1) } // +1 por el espacio que la separa
        let total = counts.reduce(0, +)
        guard total > 0 else { return fraction }
        let before = counts.prefix(index).reduce(0, +)
        return min(1, max(0, (fraction * total - before) / counts[index]))
    }
}

/// Filas de palabras que se parten al llegar al borde. 3.0.0 Beta 1: alineadas a la IZQUIERDA
/// como todas las demás líneas (antes centradas, herencia de cuando las letras iban centradas:
/// por eso la línea blanca activa salía desplazada, queja suya).
private struct WordFlowLayout: Layout {
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat = 6
    private struct Row { var indices: [Int] = []; var sizes: [CGSize] = []; var width: CGFloat = 0; var height: CGFloat = 0 }
    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [Row] {
        var result: [Row] = []
        var row = Row()
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if row.width > 0, row.width + spacing + size.width > width {
                result.append(row); row = Row()
            }
            row.indices.append(index); row.sizes.append(size)
            row.width += (row.sizes.count > 1 ? spacing : 0) + size.width
            row.height = max(row.height, size.height)
        }
        if !row.indices.isEmpty { result.append(row) }
        return result
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let list = rows(width, subviews)
        let height = list.reduce(0) { $0 + $1.height } + CGFloat(max(0, list.count - 1)) * rowSpacing
        return CGSize(width: width, height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var x = bounds.minX
            for (position, index) in row.indices.enumerated() {
                let size = row.sizes[position]
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + rowSpacing
        }
    }
}

/// 2.9.1: letras dentro del propio reproductor (sin hoja aparte).
struct LyricsPane: View {
    @ObservedObject var library: MusicLibrary
    /// Falso cuando el reproductor esta cerrado: las letras dejan de repintarse a 30 fps.
    var visible: Bool = true
    @ObservedObject private var store = LyricsStore.shared
    var onEdit: () -> Void
    @State private var searchTitle = ""
    @State private var searchArtist = ""
    @State private var showGoogle = false
    @State private var showVersions = false
    @State private var alignNote: String?
    private func runDetection(_ song: Song) {
        if store.aligning.contains(song.id) { return }
        let audio: URL? = library.fileURL(for: song)
        Task { alignNote = await store.detectWords(for: song, audioURL: audio) }
    }
    private func sideCircle(_ icon: String) -> some View {
        Image(systemName: icon).font(.subheadline.weight(.semibold))
            .foregroundStyle(.white.opacity(0.85)).frame(width: 20, height: 20).padding(12)
            .background(Color(white: 0.22).opacity(0.85), in: Circle())
    }
    /// b162: botones flotantes: detectar palabra por palabra (IA) y elegir otra versión de la letra.
    private func sideButtons(_ song: Song) -> some View {
        let busy: Bool = store.aligning.contains(song.id)
        return VStack(spacing: 14) {
            Button { runDetection(song) } label: {
                if busy {
                    // b204: progreso real (el reconocimiento de Apple avisa según escucha).
                    ProgressView(value: store.alignProgress[song.id] ?? 0).controlSize(.small).tint(.white).frame(width: 20, height: 20).padding(12)
                        .background(Color(white: 0.22).opacity(0.85), in: Circle())
                } else {
                    sideCircle("waveform.badge.magnifyingglass")
                }
            }.buttonStyle(.plain)
                .accessibilityLabel(L("Detectar la letra palabra por palabra"))
            Menu {
                Button { showVersions = true } label: { Label("Elegir otra versión", systemImage: "text.badge.star") }
                Button { showGoogle = true } label: { Label("Buscar la letra en Google", systemImage: "magnifyingglass") }
                Button { onEdit() } label: { Label("Pegar mi letra", systemImage: "square.and.pencil") }
            } label: { sideCircle("text.badge.star") }
                .accessibilityLabel(L("Letras"))
        }.padding(.trailing, 14).padding(.bottom, 20)
    }
    var body: some View {
        Group {
            if let song = library.currentSong {
                if let value = store.cached(song) {
                    if value.instrumental { Text("Instrumental · Sin letra").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
                    else {
                        // 3.2.4: botón flotante discreto para elegir otra versión real de la letra.
                        LyricsBody(text: value.text, words: value.words, clock: library.clock, playing: library.isPlaying, visible: visible, onSeek: { time in library.seek(to: time) })
                            .overlay(alignment: .bottomTrailing) { sideButtons(song) }
                            .id(song.id)
                            // b209 (BUILD 11): al cambiar de canción la letra vieja se funde y la nueva entra con desenfoque suave.
                            .transition(.opacity.combined(with: .modifier(active: LyricsBlurIn(radius: 14), identity: LyricsBlurIn(radius: 0))))
                    }
                } else if store.loading.contains(song.id) {
                    ProgressView("Buscando letra…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            // b162: sin letra exacta, el usuario ELIGE entre las candidatas (o la busca en Google, la pega o la busca con otros datos).
                                                        LyricsCandidatesPicker(song: song, onGoogle: { showGoogle = true }, onPaste: { onEdit() })
                            Button("Buscar en línea otra vez") { Task { await store.load(song) } }.font(.footnote)
                            // 2.9.5: búscala tú con tus datos si los de la canción no la encuentran.
                            Text("¿No la encuentra? Búscala con otros datos").font(.caption).foregroundStyle(.secondary).padding(.top, 10)
                            TextField("Título", text: $searchTitle)
                                .autocorrectionDisabled()
                                .padding(10).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            TextField("Artista", text: $searchArtist)
                                .autocorrectionDisabled()
                                .padding(10).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            Button("Buscar con estos datos") { Task { await store.search(title: searchTitle, artist: searchArtist, for: song) } }
                                .disabled(searchTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searchArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }.padding(.horizontal, 32).padding(.vertical, 16).frame(maxWidth: .infinity)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Text("No hay ninguna canción reproduciéndose").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(.easeInOut(duration: 0.5), value: library.currentSong?.id)
        .task(id: library.currentSong?.id) {
            if let song = library.currentSong {
                searchTitle = song.displayTitle
                searchArtist = song.displayArtist
                await store.load(song)
            }
        }
        .sheet(isPresented: $showGoogle) {
            if let song = library.currentSong {
                let title = searchTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? song.displayTitle : searchTitle
                let artist = searchArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? song.displayArtist : searchArtist
                if let url = GoogleLyrics.url(title: title, artist: artist) {
                    SafariView(url: url).ignoresSafeArea()
                }
            }
        }
        .sheet(isPresented: $showVersions) {
            if let song = library.currentSong { LyricsVersionsSheet(song: song) }
        }
        .alert("Palabra por palabra", isPresented: Binding(get: { alignNote != nil }, set: { if !$0 { alignNote = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(alignNote ?? "") }
    }
}
// MARK: - 3.2.4: elegir otra versión real de la letra (LRCLIB)

/// Lista las versiones que LRCLIB tiene de ESTA canción (transcripciones y sincronizaciones
/// distintas, con su duración) y aplica la elegida. Nada inventado: solo lo que devuelve la
/// fuente; la elegida se guarda como letra manual para que no la pise la descarga automática.
private struct LyricsVersionsSheet: View {
    let song: Song
    @ObservedObject private var store = LyricsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [LyricsVersion] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var applying: Int?
    private static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(total / 60) + ":" + String(format: "%02d", total % 60)
    }
    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("Buscando versiones…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let failure {
                    Text(failure).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if versions.isEmpty {
                    Text("La fuente no tiene más versiones de esta canción.").font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(versions) { version in
                        Button {
                            guard applying == nil else { return }
                            applying = version.id
                            Task {
                                await store.useVersion(version, for: song)
                                applying = nil
                                if store.errors[song.id] == nil { dismiss() }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(version.track.isEmpty ? song.displayTitle : version.track).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text([version.artist, version.album].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(version.instrumental == true ? "Instrumental" : (version.synced ? "Sincronizada" : "Solo texto"))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(version.synced ? Accent.ivory.color : Color.secondary)
                                    if let duration = version.duration, duration > 0 { Text(Self.clock(duration)).font(.caption2).foregroundStyle(.secondary) }
                                }
                                if applying == version.id { ProgressView().controlSize(.small) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(applying != nil)
                    }
                }
            }
            .navigationTitle("Otras versiones").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cerrar") { dismiss() } } }
        }
        .preferredColorScheme(.dark).tint(Accent.ivory.color)
        .task {
            do {
                versions = try await store.versions(for: song)
                loading = false
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription; loading = false }
            }
        }
    }
}

// MARK: - b162: detección de la letra palabra por palabra (IA en el dispositivo)

/// Escucha el audio con el reconocimiento de voz de Apple (sin enviar nada fuera si el idioma lo permite en el dispositivo),
/// y alinea las palabras oídas con las de la letra: de la letra frase a frase (LRC) usa los tiempos de cada línea como
/// b206: modelos Kroko (Banafo, CC-BY-SA) para sherpa-onnx, uno por idioma (español e inglés).
/// Se descargan UNA vez (~156 MB cada uno) desde Hugging Face, con progreso real, y se guardan
/// en Application Support. La detección después es 100 % local, gratis y sin límites.
enum KrokoModel {
    struct Lang: Identifiable { let id: String; let name: String }
    static let langs: [Lang] = [Lang(id: "es", name: "Español"), Lang(id: "en", name: "Inglés")]
    /// Tamaños aproximados de cada archivo (para repartir la barra de progreso entre los 4).
    private static let files: [(name: String, bytes: Double)] = [("encoder.onnx", 155_600_000), ("decoder.onnx", 620_000), ("joiner.onnx", 340_000), ("tokens.txt", 6_400)]
    static func name(for lang: String) -> String { langs.first { $0.id == lang }?.name ?? lang }
    static func langID(for locale: Locale) -> String {
        let code: String = locale.language.languageCode?.identifier ?? "es"
        return code.hasPrefix("es") ? "es" : "en"
    }
    static func dir(_ lang: String) -> URL {
        let base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Musix/Kroko/" + lang, isDirectory: true)
    }
    static func installed(_ lang: String) -> Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: dir(lang).appendingPathComponent($0.name).path) }
    }
    private static func url(_ lang: String, _ file: String) -> URL {
        URL(string: "https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-" + lang + "-kroko-2025-08-06/resolve/main/" + file)!
    }
    static func download(_ lang: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        let base: URL = dir(lang)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let total: Double = files.reduce(0.0) { $0 + $1.bytes }
        var lower = 0.0
        for file in files {
            let share: Double = file.bytes / total
            let target: URL = base.appendingPathComponent(file.name)
            if !FileManager.default.fileExists(atPath: target.path) {
                let range: ClosedRange<Double> = lower...(lower + share)
                let downloader = KrokoFileDownload(range: range, onProgress: progress)
                let temp: URL = try await downloader.start(url: url(lang, file.name))
                if FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.removeItem(at: target) }
                try FileManager.default.moveItem(at: temp, to: target)
            }
            lower += share
            progress(lower)
        }
        progress(1)
    }
}
/// b206: descarga UN archivo del modelo con progreso real (URLSessionDownloadTask con delegado).
private final class KrokoFileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let range: ClosedRange<Double>
    private let onProgress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    init(range: ClosedRange<Double>, onProgress: @escaping @Sendable (Double) -> Void) {
        self.range = range; self.onProgress = onProgress
    }
    func start(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            self.continuation = continuation
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            self.session = session
            session.downloadTask(with: url).resume()
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction: Double = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        onProgress(range.lowerBound + fraction * (range.upperBound - range.lowerBound))
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let kept: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.moveItem(at: location, to: kept); continuation?.resume(returning: kept) }
        catch { continuation?.resume(throwing: error) }
        continuation = nil
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation?.resume(throwing: error); continuation = nil }
    }
}

/// ventana; de un texto entero, alinea todo el texto contra todo el audio. Las palabras que el reconocedor no oyó se
/// reparten entre las que sí. Hipótesis: con música muy fuerte el reconocedor oye menos palabras; si coinciden menos del 30 %
/// no se guarda nada.
enum LyricsWordAligner {
    struct Heard { let key: String; let time: Double; let end: Double }
    struct Output { let lrc: String; let words: [WordLine]; let matched: Int; let total: Int; var estimated: Bool = false }
    enum Failure: LocalizedError {
        case modelMissing(String), unavailable, noWords, lowMatch, tooLong, tooSlow
        var errorDescription: String? {
            switch self {
            case .modelMissing(let name): return "Falta el modelo de " + name + ": instálalo en Ajustes > Letras (una descarga única de ~156 MB con barra de progreso)."
            case .unavailable: return "No se pudo abrir el audio o cargar el modelo de detección."
            case .noWords: return "No se oyeron palabras en el audio."
            case .lowMatch: return "La IA apenas oyó palabras de la letra en el audio (la música tapa la voz). No se ha cambiado nada. Se escuchó la canción entera: si vuelve a salir, la letra guardada no es de esta versión de la canción."
            case .tooLong: return "La letra es demasiado larga para alinearla."
            case .tooSlow: return "La detección tardó demasiado y se detuvo sola. No se ha cambiado nada. Cierra otras apps y prueba otra vez."
            }
        }
    }
    fileprivate struct LWord { let text: String; let key: String; let line: Int }

    static func foldKey(_ value: String) -> String {
        let folded: String = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var out = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) { out.append(scalar) }
        return String(out)
    }
    static func locale(for text: String) -> Locale {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(2000)))
        let code: String = recognizer.dominantLanguage?.rawValue ?? "es"
        let map: [String: String] = ["es": "es-ES", "en": "en-US", "pt": "pt-BR", "fr": "fr-FR", "it": "it-IT", "de": "de-DE"]
        return Locale(identifier: map[code] ?? code)
    }
    private static func nearlyEqual(_ a: [Character], _ b: [Character]) -> Bool {
        let shorter: [Character] = a.count <= b.count ? a : b
        let longer: [Character] = a.count <= b.count ? b : a
        if longer.count - shorter.count > 1 { return false }
        var i = 0, j = 0, edits = 0
        while i < shorter.count && j < longer.count {
            if shorter[i] == longer[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if shorter.count == longer.count { i += 1; j += 1 } else { j += 1 }
        }
        return edits + (longer.count - j) + (shorter.count - i) <= 1
    }
    private static func similar(_ a: String, _ b: String) -> Bool {
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        if a.count >= 4, b.count >= 4, (a.hasPrefix(b) || b.hasPrefix(a)) { return true }
        guard a.count >= 5, b.count >= 5, abs(a.count - b.count) <= 1 else { return false }
        return nearlyEqual(Array(a), Array(b))
    }

    static func align(text: String, audioURL: URL, onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> Output {
        // Letra: por líneas con tiempos (LRC) o texto entero.
        let synced: [LyricLine] = LRCParser.lines(text)
        let lineTexts: [String]
        let lineTimes: [Double]?
        if !synced.isEmpty {
            lineTexts = synced.map { $0.text }
            lineTimes = synced.map { $0.time }
        } else {
            let rows: [String] = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            lineTexts = rows.filter { !$0.isEmpty }
            lineTimes = nil
        }
        var hints: [String] = []
        var seen = Set<String>()
        for line in lineTexts {
            for piece in line.split(whereSeparator: { $0.isWhitespace }) {
                let word: String = String(piece).trimmingCharacters(in: .punctuationCharacters)
                if word.count >= 3 && !seen.contains(word.lowercased()) && hints.count < 90 {
                    seen.insert(word.lowercased())
                    hints.append(word)
                }
            }
        }
        let heard: [Heard] = try await recognize(url: audioURL, locale: locale(for: lineTexts.joined(separator: " ")), hints: hints, onProgress: onProgress)
        guard !heard.isEmpty else { throw Failure.noWords }
        return try await Task.detached(priority: .userInitiated) {
            try LyricsWordAligner.compute(lineTexts: lineTexts, lineTimes: lineTimes, heard: heard)
        }.value
    }

    fileprivate static func compute(lineTexts: [String], lineTimes: [Double]?, heard: [Heard]) throws -> Output {
        var collected: [LWord] = []
        for (index, line) in lineTexts.enumerated() {
            for piece in line.split(whereSeparator: { $0.isWhitespace }) {
                let text: String = String(piece)
                collected.append(LWord(text: text, key: foldKey(text), line: index))
            }
        }
        let words: [LWord] = collected
        let n: Int = words.count
        let m: Int = heard.count
        guard n > 0 else { throw Failure.noWords }
        guard n * m <= 4_000_000 else { throw Failure.tooLong }
        // Ventana de tiempo de cada línea (solo con LRC): lo oído debe caer cerca de donde la línea suena.
        func compatible(_ i: Int, _ j: Int) -> Bool {
            if let times = lineTimes {
                let line = words[i].line
                let start = times[line] - 2.0
                let end: Double = line + 1 < times.count ? times[line + 1] + 2.0 : Double.infinity
                if heard[j].time < start || heard[j].time > end { return false }
            }
            return similar(words[i].key, heard[j].key)
        }
        // Subsecuencia común más larga entre palabras de la letra y palabras oídas.
        let width = m + 1
        var table = [Int32](repeating: 0, count: (n + 1) * width)
        for row in 1...n {
            for col in 1...m {
                let here: Int = row * width + col
                let diag: Int = (row - 1) * width + (col - 1)
                let up: Int = (row - 1) * width + col
                let left: Int = row * width + (col - 1)
                if compatible(row - 1, col - 1) {
                    table[here] = table[diag] + 1
                } else {
                    table[here] = max(table[up], table[left])
                }
            }
        }
        var starts = [Double?](repeating: nil, count: n)
        var ends = [Double?](repeating: nil, count: n)
        var wi: Int = n
        var hj: Int = m
        var matched: Int = 0
        while wi > 0 && hj > 0 {
            let here: Int = wi * width + hj
            let diag: Int = (wi - 1) * width + (hj - 1)
            let up: Int = (wi - 1) * width + hj
            let left: Int = wi * width + (hj - 1)
            if compatible(wi - 1, hj - 1) && table[here] == table[diag] + 1 {
                starts[wi - 1] = heard[hj - 1].time
                ends[wi - 1] = heard[hj - 1].end
                matched += 1
                wi -= 1
                hj -= 1
            } else if table[up] >= table[left] {
                wi -= 1
            } else {
                hj -= 1
            }
        }
        if matched * 100 < n * 12 {
            // b169: casi no se oyó nada. Con letra sincronizada se reparte cada línea por longitud de palabra (aproximado).
            if let times = lineTimes { return estimateByLine(lineTexts: lineTexts, lineTimes: times, words: words, total: n) }
            throw Failure.lowMatch
        }
        // Las palabras no oídas se reparten, según su longitud, entre la palabra oída anterior y la siguiente.
        var start = [Double](repeating: 0, count: n)
        var end = [Double](repeating: 0, count: n)
        var cursor = 0
        while cursor < n {
            if let s = starts[cursor], let e = ends[cursor] { start[cursor] = s; end[cursor] = max(e, s); cursor += 1; continue }
            var runEnd = cursor
            while runEnd < n && starts[runEnd] == nil { runEnd += 1 }
            let count = runEnd - cursor
            var lower: Double
            if cursor > 0 { lower = end[cursor - 1] } else if let times = lineTimes, let first = times.first { lower = first } else { lower = 0 }
            var upper: Double
            if runEnd < n, let next = starts[runEnd] { upper = next } else { upper = lower + 0.4 * Double(count) }
            if cursor == 0, runEnd < n, lineTimes == nil { lower = max(0, upper - 0.4 * Double(count)) }
            if upper < lower { upper = lower }
            var weights: [Double] = []
            for k in cursor..<runEnd { weights.append(Double(max(2, words[k].key.count))) }
            let total: Double = weights.reduce(0, +)
            var t = lower
            for (offset, k) in (cursor..<runEnd).enumerated() {
                let span: Double = (upper - lower) * weights[offset] / total
                start[k] = t; end[k] = t + span; t += span
            }
            cursor = runEnd
        }
        // Con LRC cada palabra se queda dentro de su línea; siempre en orden creciente.
        var previous = 0.0
        for k in 0..<n {
            if let times = lineTimes {
                let line = words[k].line
                let lo: Double = times[line]
                let hi: Double = line + 1 < times.count ? times[line + 1] : Double.infinity
                start[k] = min(max(start[k], lo), hi)
            }
            start[k] = max(start[k], previous)
            previous = start[k]
        }
        for k in 0..<n {
            var e: Double = max(end[k], start[k] + 0.08)
            if k + 1 < n, words[k + 1].line == words[k].line, start[k + 1] > start[k] { e = start[k + 1] }
            else if let times = lineTimes, words[k].line + 1 < times.count { e = min(e, max(times[words[k].line + 1], start[k] + 0.08)) }
            end[k] = e
        }
        // Salida: una WordLine por línea (mismo orden y mismos tiempos de línea que el LRC).
        var lines: [WordLine] = []
        var lrcRows: [String] = []
        var index = 0
        for (lineIndex, lineText) in lineTexts.enumerated() {
            var lineWords: [WordLine.Word] = []
            while index < n, words[index].line == lineIndex {
                lineWords.append(WordLine.Word(text: words[index].text, time: start[index], end: end[index]))
                index += 1
            }
            let lineTime: Double = lineTimes?[lineIndex] ?? (lineWords.first?.time ?? 0)
            lines.append(WordLine(time: lineTime, words: lineWords))
            if lineTimes == nil {
                let ms = Int((lineTime * 1000).rounded())
                let stamp = String(format: "[%02d:%02d.%03d]", ms / 60000, (ms / 1000) % 60, ms % 1000)
                lrcRows.append(stamp + lineText)
            }
        }
        let lrc: String = lineTimes == nil ? lrcRows.joined(separator: "\n") : ""
        return Output(lrc: lrc, words: lines, matched: matched, total: n)
    }

    /// b169: reparto aproximado dentro de cada línea del LRC (peso = longitud de la palabra). Marcado como estimado.
    fileprivate static func estimateByLine(lineTexts: [String], lineTimes: [Double], words: [LWord], total: Int) -> Output {
        var lines: [WordLine] = []
        var index: Int = 0
        for lineIndex in 0..<lineTexts.count {
            let begin: Double = lineTimes[lineIndex]
            var finish: Double = begin + 4.0
            if lineIndex + 1 < lineTimes.count { finish = lineTimes[lineIndex + 1] }
            var span: Double = (finish - begin) * 0.92
            if span > 8.0 { span = 8.0 }
            if span < 0.3 { span = 0.3 }
            var lineWords: [LWord] = []
            while index < words.count && words[index].line == lineIndex {
                lineWords.append(words[index])
                index += 1
            }
            var weights: [Double] = []
            for item in lineWords { weights.append(Double(max(2, item.key.count))) }
            let sum: Double = weights.reduce(0, +)
            var cursor: Double = begin
            var out: [WordLine.Word] = []
            for (offset, item) in lineWords.enumerated() {
                let part: Double = sum > 0 ? span * weights[offset] / sum : 0
                out.append(WordLine.Word(text: item.text, time: cursor, end: cursor + part))
                cursor += part
            }
            lines.append(WordLine(time: begin, words: out))
        }
        return Output(lrc: "", words: lines, matched: 0, total: total, estimated: true)
    }

    private final class Once: @unchecked Sendable { var done = false }

    /// b206: motor ÚNICO = sherpa-onnx (k2-fsa, Apache-2.0) con el modelo Kroko zipformer
    /// (Banafo, CC-BY-SA), 100 % EN EL DISPOSITIVO, gratis y sin límites. Ni Whisper ni Apple
    /// Speech (descartados por él). El modelo (~156 MB por idioma, español o inglés) se descarga
    /// UNA vez desde Ajustes > Letras con barra de progreso; si falta, se avisa claro y no se
    /// intenta nada: NUNCA cargando en silencio. La canción se procesa ENTERA, en orden.
    private static func recognize(url: URL, locale: Locale, hints: [String], onProgress: (@Sendable (Double) -> Void)?) async throws -> [Heard] {
        #if MUSYX_VISUAL_TEST
        throw Failure.unavailable
        #else
        let lang: String = KrokoModel.langID(for: locale)
        guard KrokoModel.installed(lang) else { throw Failure.modelMissing(KrokoModel.name(for: lang)) }
        let samples: [Float] = try loadPCM16k(url: url)
        let seconds: Double = Double(samples.count) / 16000.0
        guard seconds > 1 else { throw Failure.noWords }
        onProgress?(0.02)
        // Límite duro: el doble de la duración de la canción (mínimo 5 minutos). Si se supera se
        // cancela y se dice claro. La barra muestra el avance real el resto del tiempo.
        let limitSeconds: Double = max(300.0, seconds * 2)
        let modelDir: URL = KrokoModel.dir(lang)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Heard], Error>) in
            let once = Once()
            let work = Task.detached(priority: .userInitiated) {
                var config = sherpaOnnxOnlineRecognizerConfig(
                    featConfig: sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80),
                    modelConfig: sherpaOnnxOnlineModelConfig(
                        tokens: modelDir.appendingPathComponent("tokens.txt").path,
                        transducer: sherpaOnnxOnlineTransducerModelConfig(
                            encoder: modelDir.appendingPathComponent("encoder.onnx").path,
                            decoder: modelDir.appendingPathComponent("decoder.onnx").path,
                            joiner: modelDir.appendingPathComponent("joiner.onnx").path),
                        numThreads: 4,
                        debug: 0,
                        modelType: "zipformer2"),
                    enableEndpoint: false,
                    // b207: búsqueda por haz (4 caminos). Medido con su canción real: acierta
                    // más palabras (31,9 % frente a 30,4 % con greedy) sin coste apreciable.
                    decodingMethod: "modified_beam_search",
                    maxActivePaths: 4)
                let recognizer = SherpaOnnxRecognizer(config: &config)
                let chunk = 1600 // 0,1 s de audio por pasada
                var offset = 0
                while offset < samples.count {
                    if Task.isCancelled { return }
                    let end = min(offset + chunk, samples.count)
                    recognizer.acceptWaveform(samples: Array(samples[offset..<end]))
                    while recognizer.isReady() { recognizer.decode() }
                    offset = end
                    onProgress?(min(0.98, 0.02 + 0.96 * Double(offset) / Double(samples.count)))
                }
                recognizer.inputFinished()
                while recognizer.isReady() { recognizer.decode() }
                let result = recognizer.getResult()
                let heard: [Heard] = wordsFromTokens(tokens: result.tokens, timestamps: result.timestamps, fallbackSeconds: seconds)
                if once.done { return }
                once.done = true
                continuation.resume(returning: heard)
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(limitSeconds * 1_000_000_000))
                if once.done { return }
                once.done = true
                work.cancel()
                continuation.resume(throwing: Failure.tooSlow)
            }
        }
        #endif
    }
    /// Convierte los tokens BPE del modelo en palabras con su tiempo. El marcador de inicio de
    /// palabra es «▁» (sentencepiece) o «Ġ» (byte-level). Si el modelo no da tiempos por token,
    /// se reparten de forma uniforme por la duración (se nota menos al alinear contra la letra).
    private static func wordsFromTokens(tokens: [String], timestamps: [Float], fallbackSeconds: Double) -> [Heard] {
        let useStamps: Bool = timestamps.count == tokens.count && !timestamps.isEmpty
        var heard: [Heard] = []
        var current = ""
        var start = 0.0
        var index = 0
        let flush: (Double) -> Void = { endTime in
            let key: String = foldKey(current)
            if !key.isEmpty { heard.append(Heard(key: key, time: start, end: max(start + 0.05, endTime))) }
            current = ""
        }
        for token in tokens {
            let t: Double = useStamps ? Double(timestamps[index]) : fallbackSeconds * Double(index) / Double(max(1, tokens.count))
            index += 1
            var piece = token
            var startsWord = false
            if piece.hasPrefix("\u{2581}") { startsWord = true; piece = String(piece.dropFirst()) }
            else if piece.hasPrefix("\u{0120}") { startsWord = true; piece = String(piece.dropFirst()) }
            if startsWord, !current.isEmpty { flush(t) }
            if startsWord || current.isEmpty { start = t }
            current += piece
        }
        flush(useStamps ? Double(timestamps.last ?? 0) + 0.4 : fallbackSeconds)
        return heard
    }
    /// Audio del archivo a 16 kHz mono flotante, que es lo que pide el modelo.
    private static func loadPCM16k(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let srcFormat = file.processingFormat
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else { throw Failure.unavailable }
        guard let converter = AVAudioConverter(from: srcFormat, to: outFormat) else { throw Failure.unavailable }
        let outCapacity = AVAudioFrameCount(Double(file.length) * (16000.0 / srcFormat.sampleRate) + 4096)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else { throw Failure.unavailable }
        var conversionError: NSError?
        var provided = false
        let status = converter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
            if provided { outStatus.pointee = .endOfStream; return nil }
            guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(file.length)) else { outStatus.pointee = .endOfStream; return nil }
            do { try file.read(into: srcBuffer) } catch { outStatus.pointee = .endOfStream; return nil }
            provided = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        if status == .error { throw conversionError ?? Failure.unavailable }
        let n = Int(outBuffer.frameLength)
        guard n > 0, let channel = outBuffer.floatChannelData else { throw Failure.noWords }
        return Array(UnsafeBufferPointer(start: channel[0], count: n))
    }
}

// MARK: - b162: selección de letra

/// Pantalla de selección cuando NINGUNA letra coincide exacta: lista las candidatas reales de LRCLIB para que el usuario elija
/// la suya (con su duración comparada con la de la canción), y debajo buscarla en Google o pegarla. Nada se elige solo.
/// b168: versión simplificada (sin `if let x {`, sin Self.estático, sin guard dentro de la acción, tipos explícitos).
struct LyricsCandidatesPicker: View {
    let song: Song
    let onGoogle: () -> Void
    let onPaste: () -> Void
    @ObservedObject var store: LyricsStore = LyricsStore.shared
    @State var versions: [LyricsVersion] = []
    @State var loading: Bool = true
    @State var failure: String? = nil
    @State var applying: Int? = nil
    @State var reloadTick: Int = 0

    init(song: Song, onGoogle: @escaping () -> Void, onPaste: @escaping () -> Void) {
        self.song = song
        self.onGoogle = onGoogle
        self.onPaste = onPaste
    }

    func clockText(_ seconds: Double) -> String {
        let total: Int = Int(seconds.rounded())
        let minutes: Int = total / 60
        let rest: Int = total % 60
        return String(minutes) + ":" + String(format: "%02d", rest)
    }

    func durationNote(_ version: LyricsVersion) -> String {
        let duration: Double = version.duration ?? 0
        if duration <= 0 { return "" }
        let base: String = clockText(duration)
        let target: Double = song.seconds ?? 0
        if target <= 0 { return base }
        let diff: Int = Int((duration - target).rounded())
        if abs(diff) <= 3 { return base + " · misma duración" }
        var delta: String = String(diff)
        if diff > 0 { delta = "+" + delta }
        return base + " · " + delta + " s"
    }

    func kindText(_ version: LyricsVersion) -> String {
        if version.instrumental == true { return "Instrumental" }
        if version.synced { return "Sincronizada" }
        return "Solo texto"
    }

    func choose(_ version: LyricsVersion) {
        if applying != nil { return }
        applying = version.id
        let target: Song = song
        Task {
            _ = await LyricsStore.shared.useVersion(version, for: target)
            applying = nil
        }
    }

    func candidateRow(_ version: LyricsVersion) -> some View {
        let title: String = version.track.isEmpty ? song.displayTitle : version.track
        var parts: [String] = []
        if !version.artist.isEmpty { parts.append(version.artist) }
        if !version.album.isEmpty { parts.append(version.album) }
        let sub: String = parts.joined(separator: " · ")
        let note: String = durationNote(version)
        let kind: String = kindText(version)
        let kindColor: Color = version.synced ? Accent.ivory.color : Color.secondary
        let busy: Bool = applying == version.id
        return Button(action: { choose(version) }) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1)
                    if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(Color.secondary).lineLimit(1) }
                    if !note.isEmpty { Text(note).font(.caption2).foregroundStyle(Color.secondary) }
                }
                Spacer(minLength: 8)
                Text(kind).font(.caption.weight(.semibold)).foregroundStyle(kindColor)
                if busy { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(applying != nil)
    }

    func pillButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Color.white)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(Color(white: 0.22), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    var headerView: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Elige la letra").font(.title3.weight(.bold))
            Text("No hay ninguna letra que coincida exacta con esta canción. Elige la que encaje o búscala tú en Google.")
                .font(.subheadline).foregroundStyle(Color.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var listView: some View {
        let shown: [LyricsVersion] = Array(versions.prefix(12))
        return VStack(spacing: 8) {
            ForEach(shown) { version in candidateRow(version) }
        }
    }

    var statusView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if loading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Buscando candidatas…").font(.subheadline).foregroundStyle(Color.secondary)
                }
            } else if failure != nil {
                Text(failure ?? "").font(.caption).foregroundStyle(Color.secondary)
                Button("Reintentar") { retry() }
            } else if versions.isEmpty {
                Text("No hay candidatas en LRCLIB para esta canción.").font(.subheadline).foregroundStyle(Color.secondary)
            } else {
                listView
            }
        }
    }

    func retry() {
        loading = true
        failure = nil
        reloadTick += 1
    }

    func loadVersions() async {
        loading = true
        do {
            let found: [LyricsVersion] = try await store.versions(for: song)
            versions = found
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        loading = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerView
            statusView
            pillButton("Buscar en Google", "magnifyingglass", onGoogle)
            pillButton("Pegar mi letra", "square.and.pencil", onPaste)
            Text("Google se abre aquí mismo. Copia la letra y pégala con «Pegar mi letra».").font(.caption).foregroundStyle(Color.secondary)
        }
        .padding(.vertical, 8)
        .task(id: reloadTick) { await loadVersions() }
    }
}
