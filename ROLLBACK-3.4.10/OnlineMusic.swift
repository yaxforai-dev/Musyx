import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import Combine
import SwiftUI
import AVFoundation
import AudioToolbox
import MediaPlayer
import AVKit
import YouTubeKit

enum OnlineSource: String, Codable, CaseIterable, Sendable { case youtube = "YouTube"; case audius = "Audius" }
struct OnlineTrack: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let source: OnlineSource
    var title: String
    var artist: String
    var seconds: Double?
    var artworkURL: URL?
    var streamURL: URL?
    var channelID: String? = nil
    var officialArtist: Bool? = nil
    /// 3.4.9: true SOLO si YouTube Music lo devolvió como «canción» (musicVideoType ATV, pista de audio). Nunca se deduce del título.
    var isSong: Bool? = nil
}
struct PublicPlaylist: Identifiable, Equatable, Codable {
    let id: String
    let title: String
    let owner: String
    let artworkURL: URL?
    let countLabel: String
    let ownerChannelID: String?
}
struct PublicPlaylistPage {
    let tracks: [OnlineTrack]
    let continuation: String?
}
struct PublicArtist: Identifiable {
    let id: String
    let name: String
    let artworkURL: URL?
    let official: Bool
}

struct CatalogArtist: Identifiable, Equatable, Codable {
    let id: String
    let name: String
    let pictureURL: URL?
    /// Seguidores en Deezer: entre homónimos exactos, el artista conocido suele ser el de más fans.
    var fans: Int = 0
    // Caches guardadas por betas anteriores no tienen «fans»: decodificar sin exigirlo.
    init(id: String, name: String, pictureURL: URL?, fans: Int = 0) {
        self.id = id; self.name = name; self.pictureURL = pictureURL; self.fans = fans
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        name = try box.decode(String.self, forKey: .name)
        pictureURL = try box.decodeIfPresent(URL.self, forKey: .pictureURL)
        fans = try box.decodeIfPresent(Int.self, forKey: .fans) ?? 0
    }
}
/// Artist names and photos from Deezer's public search (no key, no account). Used for photos and for artist search,
/// because YouTube channel search alone fails for many artists. It is a catalog, not YouTube Music.
actor ArtistDirectory {
    static let shared = ArtistDirectory()
    private var cache: [String: [CatalogArtist]] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()
    // 3.2.4: 15 candidatos (antes 8): con nombres incompletos el artista real puede quedar más
    // abajo en la respuesta de Deezer y antes no llegaba a entrar en la lista.
    func search(_ query: String, limit: Int = 15) async -> [CatalogArtist] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return [] }
        let key = ArtistCredit.key(text)
        if let hit = cache[key] { return hit }
        var comps = URLComponents(string: "https://api.deezer.com/search/artist")!
        comps.queryItems = [URLQueryItem(name: "q", value: text), URLQueryItem(name: "limit", value: String(limit))]
        guard let url = comps.url else { return [] }
        for attempt in 0..<2 {
            do {
                let (data, response) = try await session.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                      let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let items = root["data"] as? [[String: Any]] else { throw URLError(.badServerResponse) }
                var out: [CatalogArtist] = []
                for item in items {
                    guard let name = item["name"] as? String, !name.isEmpty else { continue }
                    let picture = (item["picture_xl"] as? String) ?? (item["picture_big"] as? String)
                    // Deezer answers with a blank placeholder when it has no photo: either an ".../artist//..."
                    // URL or the empty-content hash d41d8cd9… as the image id (verified against the live API).
                    let usable = picture.flatMap { ($0.contains("/artist//") || $0.contains("d41d8cd98f00b204e9800998ecf8427e")) ? nil : URL(string: $0) }
                    out.append(CatalogArtist(id: "deezer-" + String(describing: item["id"] ?? name), name: name, pictureURL: usable, fans: item["nb_fan"] as? Int ?? 0))
                }
                cache[key] = out
                return out
            } catch {
                if attempt == 0 { try? await Task.sleep(nanoseconds: 600_000_000) }
            }
        }
        return []
    }
    /// 3.2 beta 5: el candidato de nombre exacto con MÁS fans. La API no ordena por relevancia real:
    /// «rosalia» devuelve tres homónimas con decenas de fans antes que ROSALÍA (comprobado hoy en
    /// vivo), así que el primer nombre exacto puede ser la cara equivocada. Para artistas de la
    /// biblioteca del usuario NO basta esta heurística: ahí manda verifiedPhoto (prueba con sus temas).
    func bestPhoto(_ name: String) async -> URL? {
        let wanted = ArtistCredit.key(name)
        return await search(name, limit: 6)
            .filter { ArtistCredit.key($0.name) == wanted && $0.pictureURL != nil }
            .max(by: { $0.fans < $1.fans })?.pictureURL
    }
    /// 3.2 beta 5: una búsqueda por nombre exacto NO basta para ponerle la cara a un artista — Deezer
    /// devuelve homónimos (p. ej. «rosalia» devuelve 3 artistas llamadas igual antes que la famosa, que
    /// sale sexta; comprobado contra la API en vivo). verifiedPhoto solo acepta un candidato si sus
    /// temas más escuchados se corresponden con la biblioteca local con evidencia SUFICIENTE y sin
    /// ambigüedad; si no, devuelve nil y la interfaz mantiene la carátula de siempre.
    /// Fuerza de la evidencia: una sola coincidencia de título puede ser casual («Intro», «Amor»), así
    /// que se exige (a) 2+ títulos distintos, o (b) título + álbum, y en AMBOS casos que ningún otro
    /// candidato alcance el mismo nivel — dos coincidencias fuertes son ambigüedad y el contador de
    /// fans no desempata identidades. Además TODOS los candidatos tienen que poder evaluarse: con
    /// respuestas parciales (fallo de red, 429) no se adopta ningún retrato ni se cachea negativo.
    /// Devuelve la foto verificada, si hubo candidatos con ese nombre exacto y si TODOS pudieron
    /// evaluarse. allEvaluated = false significa fallo transitorio (red, 429, timeout): entonces no
    /// vale ni el negativo (no se puede cachear «sin retrato») ni el aceptado débil (un homónimo con
    /// una sola coincidencia no gana solo porque los demás candidatos no respondieron).
    func verifiedPhoto(_ name: String, titles: Set<String>, albums: Set<String>) async -> (photo: URL?, sawCandidates: Bool, allEvaluated: Bool) {
        let wanted = ArtistCredit.key(name)
        let candidates = await search(name, limit: 6)
            .filter { ArtistCredit.key($0.name) == wanted && $0.pictureURL != nil }
            .sorted { $0.fans > $1.fans }
        var scored: [(url: URL, titles: Int, albums: Int)] = []
        var evaluated = 0
        for candidate in candidates {
            guard let deezerID = Int(candidate.id.replacingOccurrences(of: "deezer-", with: "")),
                  let url = URL(string: "https://api.deezer.com/artist/\(deezerID)/top?limit=15") else { continue }
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? false,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tracks = root["data"] as? [[String: Any]] else { continue }
            evaluated += 1
            var titleHits = Set<String>()
            var albumHits = Set<String>()
            for track in tracks {
                if let title = track["title"] as? String {
                    let key = Self.titleKey(title)
                    if titles.contains(key) { titleHits.insert(key) }
                }
                if let album = (track["album"] as? [String: Any])?["title"] as? String {
                    let key = ArtistCredit.key(album)
                    if albums.contains(key) { albumHits.insert(key) }
                }
            }
            if !titleHits.isEmpty || !albumHits.isEmpty, let picture = candidate.pictureURL {
                scored.append((picture, titleHits.count, albumHits.count))
            }
        }
        let allEvaluated = evaluated == candidates.count
        guard allEvaluated else {
            // Con evaluación parcial no se puede descartar que otro candidato tuviera evidencia igual
            // o más fuerte: no se adopta ningún retrato (mejor la carátula de siempre que una cara
            // equivocada) y tampoco se cachea negativo.
            return (nil, !candidates.isEmpty, false)
        }
        // Fuerte (2+ títulos, o título + álbum) solo si hay EXACTAMENTE uno: dos candidatos fuertes
        // son ambigüedad real y el contador de fans NO es prueba de identidad para desempatar.
        let strong = scored.filter { $0.titles >= 2 || ($0.titles >= 1 && $0.albums >= 1) }
        if strong.count == 1 { return (strong[0].url, true, true) }
        // Débil (una sola coincidencia): solo si es el único candidato con alguna evidencia.
        if strong.isEmpty, scored.count == 1 { return (scored[0].url, true, true) }
        return (nil, !candidates.isEmpty, true)
    }
    /// Títulos comparables: sin acentos ni mayúsculas y sin la coletilla de colaboración «(feat. …)» / «[con …]».
    static func titleKey(_ title: String) -> String {
        var text = title
        for pattern in ["\\s*\\(\\s*(feat|ft|with|con)\\b[^)]*\\)", "\\s*\\[\\s*(feat|ft|with|con)\\b[^]]*\\]"] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return ArtistCredit.key(text)
    }
    /// 3.2.3: discografía, top y cifras desde Deezer para la página de artista.
    /// Identidad: ni el nombre exacto ni la diferencia de fans prueban identidad (homónimos).
    /// Se exige un VÍNCULO CONTRASTABLE entre catálogos independientes: el top del candidato debe
    /// compartir títulos/álbumes con las canciones del usuario (si está en su biblioteca, misma
    /// barra que verifiedPhoto) o con los álbumes de iTunes ya filtrados por identidad (si no).
    /// Empate entre candidatos o evaluación parcial (red/429) = ambiguo: nil y la página omite
    /// estos datos en vez de fusionar al artista equivocado.
    private var infoCache: [String: ArtistCatalogInfo] = [:]
    private func deezerJSON(_ urlString: String) async -> [String: Any]? {
        guard let url = URL(string: urlString),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? false else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
    /// libraryTitles/libraryAlbums vacíos = artista sin presencia en la biblioteca: entonces el
    /// vínculo se contrasta contra catalogAlbumTitles (álbumes iTunes de ESTA página). Sin una de
    /// las dos referencias no hay vínculo posible y se devuelve nil.
    func catalogInfo(_ name: String, libraryTitles: Set<String>, libraryAlbums: Set<String>, catalogAlbumTitles: Set<String>) async -> ArtistCatalogInfo? {
        let wanted = ArtistCredit.key(name)
        // La caché se clava al nombre Y a las referencias de validación: si la biblioteca o los
        // álbumes iTunes cambian, la validación se repite en vez de heredar la identidad anterior.
        let cacheKey = wanted + "|" + libraryTitles.sorted().joined(separator: "\u{1f}") + "|" + libraryAlbums.sorted().joined(separator: "\u{1f}") + "|" + catalogAlbumTitles.sorted().joined(separator: "\u{1f}")
        if let cached = infoCache[cacheKey] { return cached }
        let candidates = await search(name, limit: 6).filter { ArtistCredit.key($0.name) == wanted }.sorted { $0.fans > $1.fans }
        guard !candidates.isEmpty else { return nil }
        let useLibrary = !libraryTitles.isEmpty
        guard useLibrary || !catalogAlbumTitles.isEmpty else { return nil }
        var chosen: (candidate: CatalogArtist, titles: Set<String>, albums: Set<String>)?
        do {
            var scored: [(candidate: CatalogArtist, titles: Set<String>, albums: Set<String>)] = []
            var evaluated = 0
            for candidate in candidates {
                guard let deezerID = Int(candidate.id.replacingOccurrences(of: "deezer-", with: "")),
                      let root = await deezerJSON("https://api.deezer.com/artist/\(deezerID)/top?limit=15"),
                      let tracks = root["data"] as? [[String: Any]] else { continue }
                evaluated += 1
                var titleHits = Set<String>()
                var albumHits = Set<String>()
                for track in tracks {
                    if let title = track["title"] as? String {
                        let key = Self.titleKey(title)
                        // Sin biblioteca: el título de una canción solo cuenta si coincide con el
                        // título de un ÁLBUM de iTunes (tema homónimo del disco), una señal débil
                        // que nunca basta sola.
                        if useLibrary ? libraryTitles.contains(key) : catalogAlbumTitles.contains(key) { titleHits.insert(key) }
                    }
                    if let album = (track["album"] as? [String: Any])?["title"] as? String {
                        let key = ArtistCredit.key(album)
                        if useLibrary ? libraryAlbums.contains(key) : catalogAlbumTitles.contains(key) { albumHits.insert(key) }
                    }
                }
                if !titleHits.isEmpty || !albumHits.isEmpty { scored.append((candidate, titleHits, albumHits)) }
            }
            // Evaluación parcial (red/429): no se puede descartar al candidato que faltaba → omitir.
            guard evaluated == candidates.count else { return nil }
            // Barra FUERTE en ambas ramas (revisión 3.2.3): una sola coincidencia débil nunca basta.
            // Biblioteca: 2+ títulos, o título+álbum (misma barra que verifiedPhoto).
            // Catálogo: 2+ álbumes, o álbum + tema homónimo del disco.
            let strong = scored.filter { useLibrary ? ($0.titles.count >= 2 || ($0.titles.count >= 1 && $0.albums.count >= 1)) : ($0.albums.count >= 2 || ($0.albums.count >= 1 && $0.titles.count >= 1)) }
            if strong.count == 1 { chosen = strong[0] }
        }
        guard let accepted = chosen,
              let deezerID = Int(accepted.candidate.id.replacingOccurrences(of: "deezer-", with: "")) else { return nil }
        let candidate = accepted.candidate
        async let artistRoot = deezerJSON("https://api.deezer.com/artist/\(deezerID)")
        async let topRoot = deezerJSON("https://api.deezer.com/artist/\(deezerID)/top?limit=30")
        // Discografía paginada de verdad: hasta 3 páginas de 100; si una página falla se conserva
        // lo ya cargado (parcial, sin afirmar completitud).
        // 3.2.3 (revisión 2): tres estados — agotada (página corta o vacía: completa), limitada
        // (tope de 300 con página llena) o PARCIAL (una página falló: no se afirma completitud
        // y NO se cachea como completa, así un intento posterior la recarga entera).
        var albumItems: [[String: Any]] = []
        var limited = false
        var partial = false
        for offset in stride(from: 0, to: 300, by: 100) {
            guard let page = await deezerJSON("https://api.deezer.com/artist/\(deezerID)/albums?limit=100&index=\(offset)"),
                  let items = page["data"] as? [[String: Any]] else { partial = true; break }
            if items.isEmpty { break }
            albumItems.append(contentsOf: items)
            if items.count < 100 { break }
            if offset == 200 { limited = true }
        }
        let (artist, topRootValue) = await (artistRoot, topRoot)
        var albums: [ArtistAlbum] = []
        var seenIDs = Set<Int>()
        for item in albumItems {
            // 3.2.3 (revisión 3): dedupe SOLO por id de Deezer. Título+año NO es identidad:
            // colapsar por ellos puede perder ediciones distintas; una ficha repetida por Deezer
            // con otro id se muestra tal cual (es lo que el catálogo publica).
            guard let id = item["id"] as? Int, let title = item["title"] as? String, seenIDs.insert(id).inserted else { continue }
            let year = String((item["release_date"] as? String ?? "").prefix(4))
            let cover = (item["cover_xl"] as? String) ?? (item["cover_big"] as? String)
            // 3.2.3 (revisión): ids con namespace — los álbumes Deezer usan id NEGATIVO para no
            // colisionar con ids iTunes en SavedStreamingItem («album:<id>»). Sin migración: ninguna
            // versión entregada guardó álbumes Deezer y los guardados iTunes conservan id > 0.
            albums.append(ArtistAlbum(id: -id, title: title, artist: candidate.name, artworkURL: cover.flatMap { URL(string: $0) }, year: year, deezerID: id))
        }
        var songs: [AlbumSong] = []
        for (index, item) in ((topRootValue?["data"] as? [[String: Any]]) ?? []).enumerated() {
            guard let id = item["id"] as? Int, let title = item["title"] as? String else { continue }
            songs.append(AlbumSong(id: id, title: title, artist: candidate.name, number: index + 1, disc: 1))
        }
        let info = ArtistCatalogInfo(fans: (artist?["nb_fan"] as? Int) ?? candidate.fans, albumCount: artist?["nb_album"] as? Int, albums: albums, topSongs: songs, evidenceTitles: accepted.titles, evidenceAlbums: accepted.albums, albumsState: partial ? .partial : (limited ? .limited : .complete), deezerID: deezerID)
        // Una respuesta PARCIAL no se cachea: cachearla como completa congelaría el fallo de red.
        if !partial { infoCache[cacheKey] = info }
        return info
    }
}
/// 3.2.3: datos de catálogo del artista para su página (discografía, canciones más escuchadas, cifras).
/// evidenceTitles/evidenceAlbums: las coincidencias concretas que validaron la identidad; la
/// biografía solo se acepta si menciona alguna de ellas (vínculo del artículo con ESE artista).
struct ArtistCatalogInfo {
    let fans: Int
    let albumCount: Int?
    let albums: [ArtistAlbum]
    let topSongs: [AlbumSong]
    let evidenceTitles: Set<String>
    let evidenceAlbums: Set<String>
    /// Estado real de la paginación de la discografía (revisión 2): completa, limitada o parcial.
    enum AlbumsState { case complete, limited, partial }
    let albumsState: AlbumsState
    /// Id Deezer del artista validado: lo usa el vínculo estable Wikipedia/Wikidata (P2722).
    let deezerID: Int
}
/// 3.2.3: resumen biográfico desde la API REST pública de Wikipedia en español (sin clave).
/// Wikipedia exige un User-Agent identificable; sin él responde 403. Solo se muestra cuando el
/// resumen parece realmente de un artista musical: un artículo de un homónimo ajenjo a la música
/// sería peor que no mostrar nada.
enum ArtistInfoSource {
    /// 3.2.3 (revisión 2): títulos que aparecen en cualquier discografía y NO distinguen a un
    /// artista ni un artículo (claves normalizadas con ArtistCredit.key: minúsculas, sin acentos).
    static let genericAlbumKeys: Set<String> = ["greatest hits", "grandes exitos", "best of", "the best of", "the album", "the singles", "singles", "collection", "the collection", "the essential", "essential", "gold", "anthology", "en directo", "live", "unplugged", "remixes", "exitos", "lo mejor de", "sin titulo", "untitled"]
    /// Una obra solo DISCRIMINA si es suficientemente larga y no es un título genérico.
    static func discriminatingKey(_ key: String) -> Bool { key.count >= 8 && !genericAlbumKeys.contains(key) }
    /// Coincidencia por PALABRA COMPLETA: «sin titulo» no puede colar por el substring «sin».
    static func containsWholePhrase(_ text: String, _ phrase: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: "\\b" + NSRegularExpression.escapedPattern(for: phrase) + "\\b") else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
    private static func json(_ url: URL) async -> [String: Any]? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Musyx/3.2 (app personal de música)", forHTTPHeaderField: "User-Agent")
        let config = URLSessionConfiguration.ephemeral; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        let session = URLSession(configuration: config); defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? false else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
    private static func summaryExtract(_ pageTitle: String) async -> String? {
        guard let encoded = pageTitle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://es.wikipedia.org/api/rest_v1/page/summary/" + encoded),
              let root = await json(url),
              (root["type"] as? String) == "standard",
              let extract = root["extract"] as? String, !extract.isEmpty else { return nil }
        return extract
    }
    private static func musical(_ extract: String) -> Bool {
        extract.range(of: #"(?i)músic|cantante|rapero|rapera|compositor|cantautor|banda|grupo|discografía|álbum"#, options: .regularExpression) != nil
    }
    /// Vínculo ESTABLE: la entidad de Wikidata encontrada por nombre declara ESTE id de Deezer
    /// (propiedad P2722 «Deezer artist ID», comprobada hoy contra la API). Si enlaza, el sitelink
    /// de es.wikipedia de ESA entidad es el artículo del artista validado; un homónimo tiene otra
    /// entidad con otro id o ninguno.
    private static func wikidataLinkedTitle(_ name: String, deezerID: Int) async -> String? {
        var comps = URLComponents(string: "https://www.wikidata.org/w/api.php")!
        comps.queryItems = [URLQueryItem(name: "action", value: "wbsearchentities"), URLQueryItem(name: "search", value: name), URLQueryItem(name: "language", value: "es"), URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "limit", value: "3")]
        guard let url = comps.url, let root = await json(url) else { return nil }
        for hit in (root["search"] as? [[String: Any]]) ?? [] {
            guard let qid = hit["id"] as? String else { continue }
            var ecomps = URLComponents(string: "https://www.wikidata.org/w/api.php")!
            ecomps.queryItems = [URLQueryItem(name: "action", value: "wbgetentities"), URLQueryItem(name: "ids", value: qid), URLQueryItem(name: "props", value: "claims|sitelinks"), URLQueryItem(name: "format", value: "json")]
            guard let eurl = ecomps.url, let eroot = await json(eurl),
                  let entity = (eroot["entities"] as? [String: Any])?[qid] as? [String: Any] else { continue }
            // rank deprecated no cuenta: un id retirado no vincula nada.
            let claims = (((entity["claims"] as? [String: Any])?["P2722"] as? [[String: Any]]) ?? []).filter { ($0["rank"] as? String) != "deprecated" }
            let linked = claims.contains { ((($0["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? String) == String(deezerID) }
            if linked, let title = ((entity["sitelinks"] as? [String: Any])?["eswiki"] as? [String: Any])?["title"] as? String { return title }
        }
        return nil
    }
    /// La biografía SOLO se muestra con prueba de identidad: el vínculo estable Wikidata↔Deezer,
    /// o en su defecto ≥2 obras DISCRIMINANTES de las que validaron al artista, mencionadas por
    /// palabra completa en el resumen. Un umbral de caracteres o un título genérico NUNCA bastan.
    /// Sin prueba se omite el texto y quedan solo las cifras reales de Deezer.
    static func wikipediaSummary(_ name: String, deezerID: Int, evidence: Set<String>) async -> String? {
        if let linkedTitle = await wikidataLinkedTitle(name, deezerID: deezerID),
           let extract = await summaryExtract(linkedTitle), musical(extract) { return extract }
        let direct = name.replacingOccurrences(of: " ", with: "_")
        guard let extract = await summaryExtract(direct), musical(extract) else { return nil }
        let extractKey = ArtistCredit.key(extract)
        let hits = evidence.filter { discriminatingKey($0) && containsWholePhrase(extractKey, $0) }
        return hits.count >= 2 ? extract : nil
    }
}

private enum OnlineFailure: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let value) = self { return value }; return nil }
}

actor OnlineCatalog {
    /// 2.6.3: one shared catalog, so a link resolved ahead of time (prefetch) is reused by the player.
    static let shared = OnlineCatalog()
    private let session: URLSession
    private var visitorCache: String?
    private var lengthCache: [String: Double] = [:]
    private var urlCache: [String: (url: URL, until: Date)] = [:]
    private var inflight: [String: Task<URL, Error>] = [:]
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = 45
        session = URLSession(configuration: config)
    }
    private func data(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw OnlineFailure.message(L("El servicio no respondió. Prueba más tarde o cambia de fuente."))
        }
        return data
    }
    func search(_ query: String, source: OnlineSource) async throws -> [OnlineTrack] {
        if source == .audius { return try await audius(query) }
        if let id = Self.videoID(query) {
            return [OnlineTrack(id: id, source: .youtube, title: "YouTube · " + id, artist: "Enlace directo")]
        }
        var failures: [String] = []
        // 3.2 beta 5: ANDROID y WEB se consultan A LA VEZ (antes uno tras otro: cuando el primero
        // fallaba o venía vacío, la búsqueda tardaba el doble) y gana el PRIMERO que responde con
        // resultados. El perdedor se cancela con cancelAll(); el grupo sí espera a que el hijo
        // cancelado cierre, pero URLSession.data(for:) atiende la cancelación en vuelo. HTML: última vía.
        let outcomes: [(String, Result<[OnlineTrack], Error>)] = await withTaskGroup(of: (String, Result<[OnlineTrack], Error>).self) { group in
            for client in ["ANDROID", "WEB"] {
                group.addTask { (client, await self.searchAttempt(query, client: client)) }
            }
            var collected: [(String, Result<[OnlineTrack], Error>)] = []
            for await outcome in group {
                if case .success(let results) = outcome.1, !results.isEmpty {
                    // Gana el primero útil: se cancela el perdedor ANTES de devolver (sin cancelAll el
                    // grupo esperaría a que terminara solo, hasta su timeout); el grupo espera a que el
                    // hijo cancelado cierre, pero URLSession atiende la cancelación en vuelo.
                    group.cancelAll()
                    return [outcome]
                }
                collected.append(outcome)
            }
            return collected
        }
        try Task.checkCancellation()
        if let hit = outcomes.first, outcomes.count == 1, case .success(let results) = hit.1 { return results }
        for (client, outcome) in outcomes {
            switch outcome {
            case .success: failures.append("YT/SEARCH/" + client + ": sin vídeos reconocidos")
            case .failure(let error): failures.append("YT/SEARCH/" + client + ": " + Self.diagnostic(error))
            }
        }
        do {
            var components = URLComponents(string: "https://www.youtube.com/results")!
            components.queryItems = [URLQueryItem(name: "search_query", value: query), URLQueryItem(name: "hl", value: "es"), URLQueryItem(name: "gl", value: "ES")]
            var request = URLRequest(url: components.url!)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            request.setValue("es-ES,es;q=0.9", forHTTPHeaderField: "Accept-Language")
            let (bytes, response) = try await session.data(for: request)
            let destination = Self.destination(response)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw OnlineFailure.message("HTTP " + String(status) + " " + destination) }
            guard response.url?.host != "consent.youtube.com" else { throw OnlineFailure.message("pantalla de consentimiento " + destination + ". No se acepta seguimiento automáticamente") }
            guard let html = String(data: bytes, encoding: .utf8), let payload = Self.initialJSON(html),
                  let object = try? JSONSerialization.jsonObject(with: payload) else {
                throw OnlineFailure.message("HTML sin ytInitialData; HTTP " + String(status) + " " + destination)
            }
            let results = Self.videoResults(object)
            if !results.isEmpty { return results }
            throw OnlineFailure.message("JSON sin vídeos reconocidos; HTTP " + String(status) + " " + destination)
        } catch {
            try Task.checkCancellation()
            failures.append("YT/SEARCH/HTML: " + Self.diagnostic(error))
        }
        throw OnlineFailure.message(failures.joined(separator: " | ") + ". Puedes pegar un enlace de vídeo. No se usa una cuenta de Google.")
    }
    private func searchAttempt(_ query: String, client: String) async -> Result<[OnlineTrack], Error> {
        // checkCancellation antes de abrir la petición: un intento ya perdedor no gasta red.
        do { try Task.checkCancellation(); return .success(try await youtubeSearch(query, client: client)) }
        catch { return .failure(error) }
    }
    private static func destination(_ response: URLResponse) -> String {
        // No query strings, tracking tokens, signed media URLs or personal cookies in errors.
        return (response.url?.host ?? "sin host") + (response.url?.path ?? "")
    }
    // MARK: Canciones reales (3.4.9)
    /// Búsqueda de «Canciones» de YouTube Music (sin cuenta, sin clave). Es un endpoint web NO documentado: puede cambiar o bloquear
    /// sin aviso, por eso los llamadores la tratan como un añadido que puede fallar sin romper la búsqueda de YouTube de siempre.
    func musicSongs(_ query: String) async throws -> [OnlineTrack] {
        var request = URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")!)
        request.httpMethod = "POST"; request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        // params = filtro «Canciones» de YouTube Music.
        let body: [String: Any] = ["context": ["client": ["clientName": "WEB_REMIX", "clientVersion": "1.20260101.01.00", "hl": "es", "gl": "ES"]],
                                   "query": query, "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw OnlineFailure.message("YT/MUSIC: HTTP " + String(status)) }
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw OnlineFailure.message("YT/MUSIC: respuesta no JSON") }
        if let error = object["error"] as? [String: Any] { throw OnlineFailure.message("YT/MUSIC: API " + String(error["code"] as? Int ?? 0)) }
        guard let contents = object["contents"] else { throw OnlineFailure.message("YT/MUSIC: sin contents") }
        return Self.musicSongResults(contents)
    }
    /// Solo filas con musicVideoType ATV (pista de audio de estudio). Una fila sin ese tipo, sin id válido o sin título se descarta.
    static func musicSongResults(_ object: Any) -> [OnlineTrack] {
        var out: [OnlineTrack] = []; collectMusicSongs(object, into: &out)
        var seen: Set<String> = []
        return out.filter { seen.insert($0.id).inserted }
    }
    private static func collectMusicSongs(_ object: Any, into tracks: inout [OnlineTrack]) {
        if let dictionary = object as? [String: Any] {
            if let row = dictionary["musicResponsiveListItemRenderer"] as? [String: Any] {
                if let track = musicSong(row) { tracks.append(track) }
                return
            }
            for key in dictionary.keys.sorted() { if let value = dictionary[key] { collectMusicSongs(value, into: &tracks) } }
        } else if let array = object as? [Any] { for value in array { collectMusicSongs(value, into: &tracks) } }
    }
    private static func musicSong(_ row: [String: Any]) -> OnlineTrack? {
        let columns = (row["flexColumns"] as? [[String: Any]] ?? []).compactMap { ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any] }
        guard columns.count >= 2, let titleRuns = columns[0]["runs"] as? [[String: Any]], let first = titleRuns.first,
              let title = (first["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              let watch = (first["navigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any],
              let id = watch["videoId"] as? String, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil,
              let config = (watch["watchEndpointMusicSupportedConfigs"] as? [String: Any])?["watchEndpointMusicConfig"] as? [String: Any],
              config["musicVideoType"] as? String == "MUSIC_VIDEO_TYPE_ATV" else { return nil }
        // Segunda columna: «Artista • Álbum • 4:28» (el artista puede llevar varias partes: «A, B & C»).
        let runs = (columns[1]["runs"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        var groups: [String] = [""]
        for part in runs { if part == " • " { groups.append("") } else { groups[groups.count - 1] += part } }
        groups = groups.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var seconds: Double? = nil
        if let last = groups.last, last.range(of: "^\\d{1,2}(:\\d{2}){1,2}$", options: .regularExpression) != nil {
            seconds = last.split(separator: ":").compactMap { Double(String($0)) }.reduce(0) { $0 * 60 + $1 }
            groups.removeLast()
        }
        let artist = groups.first ?? ""
        guard !artist.isEmpty else { return nil }
        let thumbnail = (((row["thumbnail"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
        let image = (thumbnail?.last?["url"] as? String).flatMap(URL.init(string:))
        return OnlineTrack(id: id, source: .youtube, title: title, artist: artist, seconds: seconds, artworkURL: image, isSong: true)
    }
    /// Búsqueda de YouTube para las pantallas de Streaming/Buscar: canciones reales de YouTube Music primero y, detrás, los resultados de
    /// YouTube de siempre (vídeos incluidos, sin repetir id). Si YouTube Music falla o viene vacío, queda exactamente la búsqueda anterior;
    /// si falla la de YouTube pero hay canciones, se devuelven las canciones.
    private func musicSongsOrEmpty(_ query: String) async -> [OnlineTrack] { (try? await musicSongs(query)) ?? [] }
    func searchSongsAndVideos(_ query: String, source: OnlineSource) async throws -> [OnlineTrack] {
        if source != .youtube || Self.videoID(query) != nil { return try await search(query, source: source) }
        async let songsTask = musicSongsOrEmpty(query)
        let videos: [OnlineTrack]
        let failure: Error?
        do { videos = try await search(query, source: source); failure = nil } catch { videos = []; failure = error }
        let songs = await songsTask
        if let failure, songs.isEmpty { throw failure }
        let ids = Set(songs.map(\.id))
        return songs + videos.filter { !ids.contains($0.id) }
    }
    private static func videoResults(_ object: Any) -> [OnlineTrack] {
        var tracks: [OnlineTrack] = []; collectVideos(object, into: &tracks)
        var seen: Set<String> = []
        return Array(tracks.filter { seen.insert($0.id).inserted }.prefix(25))
    }
    private func youtubeSearch(_ query: String, client: String) async throws -> [OnlineTrack] {
        let android = client == "ANDROID"
        let version = android ? "20.10.38" : "2.20260708.00.00"
        var context: [String: Any] = ["clientName": client, "clientVersion": version, "hl": "es", "gl": "ES"]
        if android { context["androidSdkVersion"] = 30 }
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false")!)
        request.httpMethod = "POST"; request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(android ? "com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip" : "Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue(android ? "3" : "1", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue(version, forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["context": ["client": context], "query": query])
        let (bytes, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw OnlineFailure.message("HTTP " + String(status) + " " + Self.destination(response)) }
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw OnlineFailure.message("no es JSON; HTTP " + String(status) + " " + Self.destination(response))
        }
        if let error = object["error"] as? [String: Any] {
            throw OnlineFailure.message("API " + String(error["code"] as? Int ?? 0) + ": " + (error["message"] as? String ?? "sin motivo"))
        }
        // Only the results tree: do not turn tracking commands or ads into songs.
        guard let contents = object["contents"] else { throw OnlineFailure.message("JSON sin contents; " + Self.destination(response)) }
        return Self.videoResults(contents)
    }
    private func publicJSON(_ endpoint: String, fields: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/" + endpoint + "?prettyPrint=false")!)
        request.httpMethod = "POST"; request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("2.20260708.00.00", forHTTPHeaderField: "X-Youtube-Client-Version")
        var body = fields
        body["context"] = ["client": ["clientName": "WEB", "clientVersion": "2.20260708.00.00", "hl": "es", "gl": "ES"]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], object["error"] == nil else {
            throw OnlineFailure.message("YouTube no dejó consultar estos datos públicos. Prueba más tarde.")
        }
        return object
    }
    static func playlistID(_ value: String) -> String? {
        guard let url = URL(string: value), let host = url.host?.lowercased(), host == "youtube.com" || host.hasSuffix(".youtube.com"),
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "list" })?.value,
              id.range(of: "^[A-Za-z0-9_-]{10,100}$", options: .regularExpression) != nil else { return nil }
        return id
    }
    func publicPlaylists(_ query: String) async throws -> [PublicPlaylist] {
        if let id = Self.playlistID(query) {
            return [PublicPlaylist(id: id, title: "Playlist del enlace", owner: "Por comprobar", artworkURL: nil, countLabel: "Abrir lista pública", ownerChannelID: nil)]
        }
        let response = try await publicJSON("search", fields: ["query": query, "params": "EgIQAw%3D%3D"])
        var lists: [PublicPlaylist] = []
        Self.collectPlaylists(response["contents"] ?? [:], into: &lists)
        var seen = Set<String>()
        return lists.filter { seen.insert($0.id).inserted }
    }
    // 3.4 (petición suya: «los álbumes y todo eso con YouTube, no Deezer»): discografía REAL del
    // canal oficial — pestaña «Lanzamientos» de YouTube, donde cada álbum es una playlist oficial.
    // Verificado en vivo contra la API (canal de Bad Bunny: 30 lanzamientos con su lista OLAK5uy_).
    // Si el canal no tiene pestaña de lanzamientos devuelve [] y el llamador usa el catálogo de antes.
    func artistReleases(_ channel: PublicArtist) async throws -> [ArtistAlbum] {
        let page = try await publicJSON("browse", fields: ["browseId": channel.id])
        guard let params = Self.releasesTabParams(page) else { return [] }
        let tab = try await publicJSON("browse", fields: ["browseId": channel.id, "params": params])
        var albums: [ArtistAlbum] = []
        Self.collectReleaseAlbums(tab, into: &albums, artist: channel.name)
        var seen = Set<String>()
        return albums.filter { seen.insert($0.youtubePlaylistID ?? "").inserted }
    }
    /// Canciones del álbum EN ORDEN DE PISTA desde la propia playlist de YouTube: endpoint «next»
    /// con el primer vídeo y los parámetros de la lista, igual que hace la web (verificado en vivo:
    //  Un Verano Sin Ti devuelve sus 23 pistas en orden, con duración y canal oficial).
    func youtubeAlbumTracks(_ album: ArtistAlbum) async throws -> [OnlineTrack] {
        guard let playlist = album.youtubePlaylistID, let first = album.youtubeFirstVideoID else { return [] }
        let object = try await publicJSON("next", fields: ["videoId": first, "playlistId": playlist,
                                                           "playlistIndex": 0, "params": album.youtubeWatchParams ?? "OAI%3D"])
        var tracks: [OnlineTrack] = []
        Self.collectPanelTracks(object, into: &tracks, fallbackArtist: album.artist)
        return tracks
    }
    /// Parámetros de la pestaña «Lanzamientos» (Releases) del canal, leídos de la respuesta (no fijos:
    /// varían por canal y YouTube los rota). nil si el canal no tiene esa pestaña.
    private static func releasesTabParams(_ object: Any) -> String? {
        if let dict = object as? [String: Any] {
            if let tab = dict["tabRenderer"] as? [String: Any] {
                let title = (tab["title"] as? String ?? "").lowercased()
                if ["lanzamientos", "releases", "álbumes", "albums"].contains(title),
                   let params = ((tab["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["params"] as? String { return params }
            }
            for key in dict.keys.sorted() { if let v = dict[key], let found = releasesTabParams(v) { return found } }
        } else if let array = object as? [Any] { for v in array { if let found = releasesTabParams(v) { return found } } }
        return nil
    }
    /// Álbumes/EPs/singles de la pestaña Lanzamientos: playlistRenderer con playlist OLAK5uy_…
    private static func collectReleaseAlbums(_ object: Any, into albums: inout [ArtistAlbum], artist: String) {
        if let dict = object as? [String: Any] {
            if let model = dict["playlistRenderer"] as? [String: Any], let id = model["playlistId"] as? String, id.hasPrefix("OLAK5uy_") {
                let watch = (model["navigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any]
                let thumbs = model["thumbnails"] as? [[String: Any]]
                let image = (thumbs?.first?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
                // id ESTABLE (DJB2): hashValue cambia en cada ejecución y ArtistAlbum se guarda Codable.
                var stableID = 5381
                for u in id.utf8 { stableID = ((stableID << 5) &+ stableID) &+ Int(u) }
                var album = ArtistAlbum(id: stableID, title: text(model["title"]), artist: artist,
                                        artworkURL: image.flatMap(URL.init(string:)),
                                        year: text(model["publishedTimeText"]).filter { $0.isNumber })
                album.youtubePlaylistID = id
                album.youtubeFirstVideoID = watch?["videoId"] as? String
                album.youtubeWatchParams = watch?["params"] as? String
                if album.youtubeFirstVideoID != nil { albums.append(album) }
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectReleaseAlbums(v, into: &albums, artist: artist) } }
        } else if let array = object as? [Any] { for v in array { collectReleaseAlbums(v, into: &albums, artist: artist) } }
    }
    /// Pistas de playlistPanelVideoRenderer (la cola de la lista que manda la web con «next»).
    /// Título limpio para mostrar: se quita el prefijo «Artista - » y la decoración del vídeo.
    private static func collectPanelTracks(_ object: Any, into tracks: inout [OnlineTrack], fallbackArtist: String) {
        if let dict = object as? [String: Any] {
            if let video = dict["playlistPanelVideoRenderer"] as? [String: Any], let id = video["videoId"] as? String,
               id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil {
                let rawTitle = text(video["title"])
                let artist = text(video["shortBylineText"] ?? video["longBylineText"])
                var title = rawTitle
                if let dash = rawTitle.range(of: " - ") { title = String(rawTitle[dash.upperBound...]) }
                title = SongLookup.clean(title)
                let durationText = text(video["lengthText"])
                let parts = durationText.split(separator: ":").compactMap { Double(String($0)) }
                let seconds = parts.isEmpty ? nil : parts.reduce(0) { $0 * 60 + $1 }
                let thumbnail = ((video["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
                tracks.append(OnlineTrack(id: id, source: .youtube, title: title, artist: artist.isEmpty ? fallbackArtist : artist,
                                          seconds: seconds, artworkURL: thumbnail.flatMap(URL.init(string:)),
                                          channelID: firstString(video["shortBylineText"] ?? video["longBylineText"] ?? [:], key: "browseId"),
                                          officialArtist: true))
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectPanelTracks(v, into: &tracks, fallbackArtist: fallbackArtist) } }
        } else if let array = object as? [Any] { for v in array { collectPanelTracks(v, into: &tracks, fallbackArtist: fallbackArtist) } }
    }
    func playlistPage(_ id: String, continuation: String? = nil) async throws -> PublicPlaylistPage {
        let fields: [String: Any] = continuation.map { ["continuation": $0] } ?? ["browseId": "VL" + id]
        let object = try await publicJSON("browse", fields: fields)
        let tree = object["contents"] ?? object["onResponseReceivedActions"] ?? object["onResponseReceivedEndpoints"] ?? object["continuationContents"] ?? [:]
        var tracks: [OnlineTrack] = []; Self.collectVideos(tree, into: &tracks)
        var seen = Set<String>()
        return PublicPlaylistPage(tracks: tracks.filter { seen.insert($0.id).inserted }, continuation: Self.continuationToken(tree))
    }
    func artistChannel(_ name: String) async throws -> PublicArtist? {
        var object: [String: Any]
        do { object = try await publicJSON("search", fields: ["query": name, "params": "EgIQAg%3D%3D"]) }
        catch {
            // One retry: this endpoint fails now and then.
            try await Task.sleep(nanoseconds: 700_000_000)
            object = try await publicJSON("search", fields: ["query": name, "params": "EgIQAg%3D%3D"])
        }
        var artists: [PublicArtist] = []; Self.collectChannels(object["contents"] ?? [:], into: &artists)
        func normal(_ value: String) -> String {
            ArtistCredit.key(value).lowercased()
                .replacingOccurrences(of: #"(?i)\b(vevo|official|oficial|topic|music|channel)\b"#, with: "", options: .regularExpression)
                .filter { $0.isLetter || $0.isNumber }
        }
        let wanted = normal(name)
        guard !wanted.isEmpty else { return nil }
        let exact = artists.filter { normal($0.name) == wanted }
        if let hit = exact.first(where: { $0.official }) ?? exact.first { return hit }
        // No exact name: accept a channel whose name contains the artist (or the other way round), never an unrelated first result.
        let near = artists.filter { let other = normal($0.name); return !other.isEmpty && (other.contains(wanted) || wanted.contains(other)) }
        return near.first(where: { $0.official }) ?? near.first
    }
    private static func contentText(_ value: Any?) -> String {
        guard let dict = value as? [String: Any] else { return "" }
        return dict["content"] as? String ?? text(value)
    }
    private static func firstString(_ object: Any, key: String) -> String? {
        if let dict = object as? [String: Any] {
            if let value = dict[key] as? String { return value }
            for k in dict.keys.sorted() { if let v = dict[k], let found = firstString(v, key: key) { return found } }
        } else if let array = object as? [Any] { for value in array { if let found = firstString(value, key: key) { return found } } }
        return nil
    }
    private static func continuationToken(_ object: Any) -> String? {
        if let dict = object as? [String: Any] {
            if let command = dict["continuationCommand"] as? [String: Any], let token = command["token"] as? String { return token }
            for k in dict.keys.sorted() { if let v = dict[k], let found = continuationToken(v) { return found } }
        } else if let array = object as? [Any] { for value in array { if let found = continuationToken(value) { return found } } }
        return nil
    }
    private static func collectChannels(_ object: Any, into artists: inout [PublicArtist]) {
        if let dict = object as? [String: Any] {
            if let channel = dict["channelRenderer"] as? [String: Any], let id = channel["channelId"] as? String {
                let image = ((channel["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
                let badges = String(describing: channel["ownerBadges"] ?? "")
                artists.append(PublicArtist(id: id, name: text(channel["title"]), artworkURL: image.flatMap(URL.init(string:)), official: badges.contains("VERIFIED_ARTIST")))
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectChannels(v, into: &artists) } }
        } else if let array = object as? [Any] { for v in array { collectChannels(v, into: &artists) } }
    }
    private static func collectPlaylists(_ object: Any, into lists: inout [PublicPlaylist]) {
        if let dict = object as? [String: Any] {
            if let model = dict["lockupViewModel"] as? [String: Any], model["contentType"] as? String == "LOCKUP_CONTENT_TYPE_PLAYLIST", let id = model["contentId"] as? String {
                let metadata = (model["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any] ?? [:]
                let rows = (((metadata["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"] as? [[String: Any]] ?? [])
                let part = (rows.first?["metadataParts"] as? [[String: Any]])?.first
                let owner = contentText(part?["text"])
                let sources = (((((model["contentImage"] as? [String: Any])?["collectionThumbnailViewModel"] as? [String: Any])?["primaryThumbnail"] as? [String: Any])?["thumbnailViewModel"] as? [String: Any])?["image"] as? [String: Any])?["sources"] as? [[String: Any]]
                let image = sources?.last?["url"] as? String
                lists.append(PublicPlaylist(id: id, title: contentText(metadata["title"]), owner: owner, artworkURL: image.flatMap(URL.init(string:)), countLabel: firstString(model["contentImage"] ?? [:], key: "text") ?? "Lista pública", ownerChannelID: firstString(part ?? [:], key: "browseId")))
                return
            }
            if let model = (dict["playlistRenderer"] ?? dict["gridPlaylistRenderer"]) as? [String: Any], let id = model["playlistId"] as? String {
                let thumbs = model["thumbnails"] as? [[String: Any]]
                let image = (thumbs?.first?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
                lists.append(PublicPlaylist(id: id, title: text(model["title"]), owner: text(model["shortBylineText"] ?? model["longBylineText"]), artworkURL: image.flatMap(URL.init(string:)), countLabel: (model["videoCount"] as? String ?? "") + " vídeos", ownerChannelID: firstString(model["shortBylineText"] ?? [:], key: "browseId")))
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectPlaylists(v, into: &lists) } }
        } else if let array = object as? [Any] { for value in array { collectPlaylists(value, into: &lists) } }
    }
    static func videoID(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil { return text }
        guard let url = URL(string: text), let host = url.host?.lowercased() else { return nil }
        let id: String?
        if host == "youtu.be" { id = url.pathComponents.dropFirst().first }
        else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            if ["shorts", "embed", "live"].contains(url.pathComponents.dropFirst().first ?? "") { id = url.pathComponents.dropFirst(2).first }
            else { id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value }
        } else { return nil }
        guard let id, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return id
    }
    private static func initialJSON(_ html: String) -> Data? {
        guard let expression = try? NSRegularExpression(pattern: #"(?:var\s+)?ytInitialData\s*=|window\[\s*["']ytInitialData["']\s*\]\s*="#) else { return nil }
        for match in expression.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html), let start = html[range.upperBound...].firstIndex(of: "{") else { continue }
            var depth = 0; var quoted = false; var escape = false
            for index in html[start...].indices {
                let character = html[index]
                if quoted {
                    if escape { escape = false }
                    else if character == "\\" { escape = true }
                    else if character == "\"" { quoted = false }
                } else if character == "\"" { quoted = true }
                else if character == "{" { depth += 1 }
                else if character == "}" {
                    depth -= 1
                    if depth == 0 { return String(html[start...index]).data(using: .utf8) }
                }
            }
        }
        return nil
    }
    private static func text(_ object: Any?) -> String {
        guard let dictionary = object as? [String: Any] else { return "" }
        if let simple = dictionary["simpleText"] as? String { return simple }
        return (dictionary["runs"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
    }
    private static func collectVideos(_ object: Any, into tracks: inout [OnlineTrack]) {
        if let dictionary = object as? [String: Any] {
            if let video = (dictionary["videoRenderer"] ?? dictionary["compactVideoRenderer"] ?? dictionary["videoWithContextRenderer"] ?? dictionary["playlistVideoRenderer"]) as? [String: Any],
               let id = video["videoId"] as? String, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil {
                let title = text(video["title"]); let durationText = text(video["lengthText"])
                let parts = durationText.split(separator: ":").compactMap { Double(String($0)) }
                let seconds = parts.isEmpty ? nil : parts.reduce(0) { $0 * 60 + $1 }
                let thumbnail = ((video["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
                tracks.append(OnlineTrack(id: id, source: .youtube, title: title, artist: text(video["ownerText"] ?? video["shortBylineText"] ?? video["longBylineText"]), seconds: seconds, artworkURL: thumbnail.flatMap(URL.init(string:)), channelID: firstString(video["ownerText"] ?? video["shortBylineText"] ?? video["longBylineText"] ?? [:], key: "browseId"), officialArtist: String(describing: video["ownerBadges"] ?? "").contains("VERIFIED_ARTIST")))
                return
            }
            if let model = dictionary["lockupViewModel"] as? [String: Any], model["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO", let id = model["contentId"] as? String {
                let metadata = (model["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any] ?? [:]
                let rows = (((metadata["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"] as? [[String: Any]] ?? [])
                let part = (rows.first?["metadataParts"] as? [[String: Any]])?.first
                let thumb = (model["contentImage"] as? [String: Any])?["thumbnailViewModel"] as? [String: Any] ?? [:]
                let sources = (thumb["image"] as? [String: Any])?["sources"] as? [[String: Any]]
                let image = sources?.last?["url"] as? String
                let durationText = firstString(thumb["overlays"] ?? [:], key: "text") ?? ""
                let durationParts = durationText.split(separator: ":").compactMap { Double(String($0)) }
                let seconds: Double? = durationParts.isEmpty ? nil : durationParts.reduce(0) { $0 * 60 + $1 }
                tracks.append(OnlineTrack(id: id, source: .youtube, title: contentText(metadata["title"]), artist: contentText(part?["text"]), seconds: seconds, artworkURL: image.flatMap(URL.init(string:)), channelID: firstString(part ?? [:], key: "browseId"), officialArtist: String(describing: part ?? [:]).contains("AUDIO_BADGE")))
                return
            }
            for key in dictionary.keys.sorted() { if let value = dictionary[key] { collectVideos(value, into: &tracks) } }
        } else if let array = object as? [Any] { for value in array { collectVideos(value, into: &tracks) } }
    }
    private func audius(_ query: String) async throws -> [OnlineTrack] {
        var components = URLComponents(string: "https://api.audius.co/v1/tracks/search")!
        components.queryItems = [URLQueryItem(name: "query", value: query), URLQueryItem(name: "limit", value: "25"), URLQueryItem(name: "app_name", value: "MusiX")]
        let object = try JSONSerialization.jsonObject(with: try await data(components.url!)) as? [String: Any]
        return (object?["data"] as? [[String: Any]] ?? []).compactMap { track in
            guard track["is_streamable"] as? Bool == true, track["is_stream_gated"] as? Bool != true,
                  let id = track["id"] as? String, let title = track["title"] as? String else { return nil }
            let user = track["user"] as? [String: Any]; let artwork = track["artwork"] as? [String: Any]
            return OnlineTrack(id: id, source: .audius, title: title, artist: user?["name"] as? String ?? "Audius", seconds: (track["duration"] as? NSNumber)?.doubleValue, artworkURL: (artwork?["480x480"] as? String).flatMap(URL.init(string:)), streamURL: URL(string: "https://api.audius.co/v1/tracks/" + id + "/stream?app_name=Musix"))
        }
    }
    // Direct signed audio is tested before the JS-heavy library route.
    // This is anonymous transport, not a login or a remote extraction service.
    /// VISITOR_DATA de una página pública de YouTube (sin cuenta ni aceptación de seguimiento). Se guarda
    /// en memoria para las siguientes resoluciones de la sesión.
    private nonisolated static func fetchVisitor() async -> String? {
        guard let pageURL = URL(string: "https://www.youtube.com/") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (watchData, response) = try? await session.data(from: pageURL),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? false,
              let html = String(data: watchData, encoding: .utf8),
              let expression = try? NSRegularExpression(pattern: #""VISITOR_DATA"\s*:\s*"([^"\n]+)""#),
              let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { return nil }
        return String(html[range])
    }
    /// 3.2 beta 5: una sola descarga EN VUELO del visitor, compartida por el calentamiento y las
    /// resoluciones (antes, tocar varias canciones seguidas podía lanzar descargas duplicadas).
    private var visitorInflight: Task<String?, Never>?
    private func sharedVisitor() async -> String? {
        if let cached = visitorCache { return cached }
        if let running = visitorInflight { return await running.value }
        let task = Task { await Self.fetchVisitor() }
        visitorInflight = task
        let found = await task.value
        visitorInflight = nil
        if let found { visitorCache = found }
        return found
    }
    /// Calienta la resolución online al abrir la app, para que la primera canción online de la sesión
    /// no pague ese viaje extra de red.
    func warmUp() async { _ = await sharedVisitor() }
    private func iosAudio(_ id: String) async throws -> URL {
        let userAgent = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
        // 3.2 beta 5: antes la página de visita se descargaba ANTES de pedir el audio (un viaje de red
        // extra en la primera canción online de cada sesión). Ahora la petición de audio sale ya y el
        // visitor se pide EN PARALELO; solo se espera si el primer intento falla (algunas IP lo piden).
        let hadVisitor = visitorCache != nil
        // Petición de visitor COMPARTIDA (una descarga aunque se toquen varias canciones seguidas);
        // se guarda sola al completarse y solo se espera si el primer intento de audio falla.
        let pending: Task<String?, Never>? = hadVisitor ? nil : Task { await self.sharedVisitor() }
        do {
            return try await iosPlayer(id: id, userAgent: userAgent, visitor: visitorCache)
        } catch {
            try Task.checkCancellation()
            if let pending { _ = await pending.value }
            // Reintento único y solo si el primer intento NO tenía visitor: ciertas redes/IP lo exigen
            // para soltar el audio; con el mismo visitor ya fallado, repetir no aporta nada.
            guard !hadVisitor, let visitor = visitorCache else { throw error }
            return try await iosPlayer(id: id, userAgent: userAgent, visitor: visitor)
        }
    }
    private func iosPlayer(id: String, userAgent: String, visitor: String?) async throws -> URL {
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("5", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("20.10.4", forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let body: [String: Any] = ["context": ["client": ["clientName": "IOS", "clientVersion": "20.10.4", "deviceModel": "iPhone16,2"]],
                                  "videoId": id, "contentCheckOk": true, "racyCheckOk": true,
                                  "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw OnlineFailure.message("YT/IOS/PLAYER: HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw OnlineFailure.message("YT/IOS/JSON: respuesta inválida")
        }
        let playability = object["playabilityStatus"] as? [String: Any]
        guard playability?["status"] as? String == "OK" else {
            throw OnlineFailure.message("YT/IOS/PLAYER: " + (playability?["status"] as? String ?? "sin estado") + " - " + (playability?["reason"] as? String ?? "sin motivo"))
        }
        if let details = object["videoDetails"] as? [String: Any], let text = details["lengthSeconds"] as? String, let length = Double(text), length > 0 { lengthCache[id] = length }
        let streaming = object["streamingData"] as? [String: Any]
        let formats = (streaming?["adaptiveFormats"] as? [[String: Any]] ?? []).filter {
            let mime = $0["mimeType"] as? String ?? ""
            let audio = $0["audioTrack"] as? [String: Any]
            return mime.hasPrefix("audio/mp4") && $0["url"] is String && audio?["audioIsDefault"] as? Bool != false && $0["drmFamilies"] == nil
        }.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
        var failures: [String] = []
        for format in formats.prefix(2) {
            try Task.checkCancellation()
            guard let value = format["url"] as? String, let url = URL(string: value), url.scheme == "https",
                  let host = url.host?.lowercased(), host == "googlevideo.com" || host.hasSuffix(".googlevideo.com") else { continue }
            var probe = URLRequest(url: url); probe.timeoutInterval = 12
            probe.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
            // 2.6.3: start and end checks run at the same time when the format declares its size (one round trip less before playing).
            let declared = (format["contentLength"] as? String).flatMap { Int64($0) } ?? 0
            var tail = probe
            if declared > 4096 { tail.setValue("bytes=\(declared - 4096)-\(declared - 1)", forHTTPHeaderField: "Range") }
            let headRequest = probe, tailRequest = tail
            let headTask = Task { try await session.data(for: headRequest) }
            let tailTask: Task<(Data, URLResponse), Error>? = declared > 4096 ? Task { try await session.data(for: tailRequest) } : nil
            // Test without a forged playback header, matching AVPlayer's plain URL route.
            let (sample, probeResponse) = try await headTask.value
            let early: (Data, URLResponse)? = (try? await tailTask?.value) ?? nil
            let code = (probeResponse as? HTTPURLResponse)?.statusCode ?? 0
            let type = (probeResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
            if code == 206 && !sample.isEmpty && type.lowercased().hasPrefix("audio/") {
                let contentRange = (probeResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") ?? ""
                if let total = Int64(contentRange.split(separator: "/").last ?? ""), total > 4096 {
                    var tailPair = early
                    if declared != total { tailPair = nil }
                    if tailPair == nil {
                        var again = probe; again.setValue("bytes=\(total - 4096)-\(total - 1)", forHTTPHeaderField: "Range")
                        tailPair = try await session.data(for: again)
                    }
                    let tailCode = (tailPair?.1 as? HTTPURLResponse)?.statusCode ?? 0
                    guard tailCode == 206, tailPair?.0.count == 4096 else {
                        failures.append("itag " + String(format["itag"] as? Int ?? 0) + " inicio206, final HTTP " + String(tailCode) + " (posible acceso parcial)")
                        continue
                    }
                    rememberTotal(url, total)
                    // Reuse only exact byte ranges already accepted by the validation above.
                    if contentRange == "bytes 0-4095/\(total)", sample.count == 4096 {
                        InitialAudioSamples.shared.put(url: url, start: 0, bytes: sample, total: total)
                    }
                    if let tailPair,
                       (tailPair.1 as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") == "bytes \(total - 4096)-\(total - 1)/\(total)" {
                        InitialAudioSamples.shared.put(url: url, start: total - 4096, bytes: tailPair.0, total: total)
                    }
                }
                return url
            }
            failures.append("itag " + String(format["itag"] as? Int ?? 0) + " HTTP " + String(code))
        }
        throw OnlineFailure.message("YT/IOS/AUDIO: " + (failures.isEmpty ? "sin URL M4A directa" : failures.joined(separator: "; ")))
    }
    nonisolated static func diagnostic(_ error: Error) -> String {
        let value = error as NSError
        var message = value.localizedDescription + " [" + value.domain + "/" + String(value.code) + "]"
        var underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError
        for _ in 0..<3 {
            guard let next = underlying else { break }
            message += " > " + next.localizedDescription + " [" + next.domain + "/" + String(next.code) + "]"
            underlying = next.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return message
    }
    // The resolved signed URL is kept in memory only (never saved to disk) and reused for a short time.
    func stream(_ track: OnlineTrack) async throws -> URL {
        if let url = track.streamURL { return url }
        let key = track.source.rawValue + ":" + track.id
        // 3.2 beta 5: se reusa hasta la caducidad que trae el PROPIO enlace (parámetro «expire», con
        // 2 min de margen) en vez de una ventana fija; sin ese dato, la prudencia anterior (20 min).
        // Si un enlace caducó, el reintento automático con enlace fresco (ya existente) lo resuelve solo.
        if let cached = urlCache[key], Date() < cached.until { return cached.url }
        if let running = inflight[key] { return try await running.value }
        let task = Task { try await self.resolve(track) }
        inflight[key] = task
        do {
            let url = try await task.value
            urlCache[key] = (url: url, until: Self.cacheCutoff(for: url)); inflight[key] = nil
            return url
        } catch { inflight[key] = nil; throw error }
    }
    /// Los enlaces firmados de audio traen su caducidad en el parámetro «expire» (segundos desde 1970);
    /// se reusan hasta 2 min antes. Si no lo traen, ventana prudente de 20 min como antes.
    private nonisolated static func cacheCutoff(for url: URL) -> Date {
        if let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "expire" })?.value,
           let epoch = TimeInterval(value) { return Date(timeIntervalSince1970: epoch).addingTimeInterval(-120) }
        return Date().addingTimeInterval(1200)
    }
    private func rememberTotal(_ url: URL, _ total: Int64) { RangeTotals.shared.set(url, total) }
    func knownSeconds(_ id: String) -> Double? { lengthCache[id] }
    func forget(_ track: OnlineTrack) { urlCache[track.source.rawValue + ":" + track.id] = nil }
    func prefetch(_ track: OnlineTrack) async { _ = try? await stream(track) }
    private func resolve(_ track: OnlineTrack) async throws -> URL {
        if let url = track.streamURL { return url }
        try Task.checkCancellation()
        // Explicitly local-only. Never enable .remote or OAuth as a fallback.
        let directFailure: String
        do { return try await iosAudio(track.id) }
        catch {
            try Task.checkCancellation()
            directFailure = error.localizedDescription
        }
        do {
            let streams = try await YouTube(videoID: track.id, useOAuth: false, allowOAuthCache: false, methods: [.local]).streams
            guard let stream = streams.filterAudioOnly().filter({ $0.fileExtension == .m4a && $0.isNativelyPlayable }).highestAudioBitrateStream() else {
                throw OnlineFailure.message("sin flujo M4A compatible")
            }
            return stream.url
        } catch {
            throw OnlineFailure.message(directFailure + " | YT/KIT: " + Self.diagnostic(error) + " | vídeo " + track.id)
        }
    }
}

/// Only the already-validated 4KB head/tail. Bounded in-memory reuse, no offline file.
final class InitialAudioSamples: @unchecked Sendable {
    static let shared = InitialAudioSamples()
    private struct Piece { let start: Int64; let bytes: Data; let total: Int64; let at: Date }
    private let lock = NSLock()
    private var values: [String: [Piece]] = [:]
    func put(url: URL, start: Int64, bytes: Data, total: Int64) {
        guard bytes.count <= 4096, !bytes.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if values.count >= 8, values[url.absoluteString] == nil { values.removeAll(keepingCapacity: true) }
        var pieces = values[url.absoluteString] ?? []
        pieces.removeAll { $0.start == start }
        pieces.append(Piece(start: start, bytes: bytes, total: total, at: Date()))
        values[url.absoluteString] = pieces
    }
    func get(url: URL, start: Int64, end: Int64) -> (Data, Int64)? {
        lock.lock(); defer { lock.unlock() }
        guard let piece = values[url.absoluteString]?.first(where: {
            Date().timeIntervalSince($0.at) < 1200 && start >= $0.start && start < $0.start + Int64($0.bytes.count)
        }) else { return nil }
        let offset = Int(start - piece.start)
        let length = min(piece.bytes.count - offset, Int(end - start + 1))
        guard length > 0 else { return nil }
        return (piece.bytes.subdata(in: offset..<(offset + length)), piece.total)
    }
}
/// File sizes learned while a link was being checked, so the player does not ask for them again.
final class RangeTotals: @unchecked Sendable {
    static let shared = RangeTotals()
    private let lock = NSLock()
    private var values: [String: Int64] = [:]
    func set(_ url: URL, _ total: Int64) { lock.lock(); values[url.absoluteString] = total; if values.count > 40 { values.removeAll(keepingCapacity: true); values[url.absoluteString] = total }; lock.unlock() }
    func get(_ url: URL) -> Int64? { lock.lock(); defer { lock.unlock() }; return values[url.absoluteString] }
}
// AVPlayer can issue an un-ranged request to signed GVS URLs, which returned403
// in the tested track. Supply explicit byte ranges without saving media to disk.
final class OnlineRangeLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let url: URL
    private let session: URLSession
    private let queue = DispatchQueue(label: "Musix.online.ranges")
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    let asset: AVURLAsset
    init(url: URL) {
        self.url = url
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config)
        asset = AVURLAsset(url: URL(string: "musix-range://audio/stream.m4a")!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }
    func cancel() { queue.async { [weak self] in self?.tasks.values.forEach { $0.cancel() }; self?.tasks.removeAll() } }
    deinit { session.invalidateAndCancel() }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(request)
        tasks[key] = Task { [weak self] in
            guard let self else { return }
            var ahead: Task<(Data, Int64), Error>?
            defer { ahead?.cancel() }
            do {
                // 2.6.3: no separate 2-byte size probe. The size comes with the first real chunk (or from the link check).
                let startOffset = request.dataRequest.map { max($0.requestedOffset, $0.currentOffset) } ?? 0
                var total = RangeTotals.shared.get(self.url)
                var first: (Data, Int64)?
                if total == nil {
                    if request.dataRequest != nil {
                        let piece = try await self.chunk(start: startOffset, end: startOffset + 131_071)
                        first = piece; total = piece.1
                    } else { total = try await self.chunk(start: 0, end: 1).1 }
                    if let total { RangeTotals.shared.set(self.url, total) }
                }
                guard let size = total else { throw NSError(domain: "MusixRange", code: 0) }
                try Task.checkCancellation()
                await self.deliver {
                    if let information = request.contentInformationRequest {
                        information.contentType = "public.mpeg-4-audio"
                        information.contentLength = size
                        information.isByteRangeAccessSupported = true
                    }
                }
                if let dataRequest = request.dataRequest {
                    var offset = startOffset
                    let limit = dataRequest.requestsAllDataToEndOfResource ? size : min(size, dataRequest.requestedOffset + Int64(dataRequest.requestedLength))
                    func fetch(_ from: Int64, _ length: Int64) -> Task<(Data, Int64), Error> {
                        Task { try await self.chunk(start: from, end: min(limit - 1, from + length - 1)) }
                    }
                    if offset < limit { if first == nil { ahead = fetch(offset, 131_072) } }
                    while offset < limit {
                        try Task.checkCancellation()
                        let bytes: Data
                        if let piece = first { bytes = Data(piece.0.prefix(Int(max(1, limit - offset)))); first = nil } else { bytes = try await ahead!.value.0 }
                        let following = offset + Int64(bytes.count)
                        // Next chunk is requested while this one is handed to the player.
                        ahead = following < limit ? fetch(following, 524_288) : nil
                        try Task.checkCancellation()
                        await self.deliver { if !request.isCancelled { dataRequest.respond(with: bytes) } }
                        offset = following
                    }
                }
                await self.deliver { if !request.isCancelled { request.finishLoading() }; self.tasks.removeValue(forKey: key) }
            } catch {
                await self.deliver {
                    if !request.isCancelled { request.finishLoading(with: error) }
                    self.tasks.removeValue(forKey: key)
                }
            }
        }
        return true
    }
    private func deliver(_ work: @escaping () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { work(); continuation.resume() }
        }
    }
    private func chunk(start: Int64, end: Int64) async throws -> (Data, Int64) {
        try Task.checkCancellation()
        if let cached = InitialAudioSamples.shared.get(url: url, start: start, end: end) { return cached }
        var request = URLRequest(url: url)
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let range = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") ?? ""
        let fields = range.replacingOccurrences(of: "bytes ", with: "").split(separator: "/")
        let bounds = fields.first?.split(separator: "-") ?? []
        guard code == 206, fields.count == 2, bounds.count == 2,
              let receivedStart = Int64(bounds[0]), receivedStart == start,
              let receivedEnd = Int64(bounds[1]), receivedEnd <= end,
              let total = Int64(fields[1]), total > 0, !bytes.isEmpty,
              Int64(bytes.count) == receivedEnd - receivedStart + 1 else {
            throw NSError(domain: "MusixRange", code: code, userInfo: [NSLocalizedDescriptionKey: "YT/RANGE HTTP \(code), pedido \(start)-\(end), recibido \(range.isEmpty ? "sin Content-Range" : range)"])
        }
        return (bytes, total)
    }
}

@MainActor
final class OnlinePlayback: ObservableObject {
    @Published private(set) var track: OnlineTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var loading = false
    @Published private(set) var status = ""
    @Published private(set) var error: String?
    /// Elapsed/duration live in their own object, so the 4 updates per second only redraw the progress bar, not every Online screen.
    let clock = PlaybackClock()
    private(set) var elapsed: Double { get { clock.elapsed } set { clock.elapsed = newValue } }
    private(set) var duration: Double { get { clock.duration } set { clock.duration = newValue } }
    var isActive: Bool { track != nil }
    var currentList: [OnlineTrack] { playlist }
    var remaining: [OnlineTrack] { index < playlist.count ? Array(playlist[index...]) : [] }
    private let player = AVPlayer()
    private var rangeLoader: OnlineRangeLoader?
    private var artworkTask: Task<Void, Never>?
    @Published private(set) var cover: UIImage?
    var onEnded: (() -> Void)?
    let catalog = OnlineCatalog.shared
    private var playlist: [OnlineTrack] = []
    private var index = 0
    private var generation = UUID()
    // Real length from search/player metadata. AVPlayer's own estimate for a ranged DASH m4a can be wrong (e.g. 7:00 for a 3:00 song).
    private var knownDuration = 0.0
    private var endFired = false
    private var loadTask: Task<Void, Never>?
    private var observer: Any?
    private var statusObservation: NSKeyValueObservation?
    private var rateObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var lastNowPlaying = -1.0
    private var lastPublishedElapsed = 0.0
    private var lastPublishedAt = Date.distantPast
    private var lastPublishedRate = -1.0
    private var stallObserver: NSObjectProtocol?
    /// Up to `limit` tracks played before the current one in this streaming list (oldest first).
    func previousTracks(limit: Int) -> [OnlineTrack] {
        guard index > 0, index <= playlist.count else { return [] }
        return Array(playlist[max(0, index - limit)..<index])
    }
    /// What the user last asked for (play/pause), independent of the AVPlayer's own state. Used to resume after interruptions.
    @Published private(set) var wantsPlaying = false
    init() {
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.elapsed = max(0, time.seconds.isFinite ? time.seconds : 0)
                if self.knownDuration > 0 { self.duration = self.knownDuration }
                else if let seconds = self.player.currentItem?.duration.seconds, seconds.isFinite { self.duration = max(0, seconds) }
                // The lock screen extrapolates the position itself while rate is 1: only correct it when it drifts.
                let expected = self.lastPublishedElapsed + (self.lastPublishedRate > 0 ? Date().timeIntervalSince(self.lastPublishedAt) * self.lastPublishedRate : 0)
                if abs(self.elapsed - expected) >= 1.5 { self.nowPlaying() }
                if self.knownDuration > 0, self.isPlaying, !self.loading, self.elapsed >= self.knownDuration + 1.5 { self.finishPlayback() }
            }
        }
        rateObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.isPlaying = self.player.timeControlStatus == .playing
                self.loading = self.wantsPlaying && self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                if self.player.timeControlStatus == .playing { self.status = "" }
                self.nowPlaying()
            }
        }
    }
    /// 3.2 beta 3: a song that fails to resolve or to open is retried ONCE with a fresh link before an error is shown
    /// (a cached link can have expired). Cleared when a different song starts.
    private var retriedKey = ""
    private var retriedOnce = false
    private var internalRetry = false
    func start(_ track: OnlineTrack, list: [OnlineTrack]) {
        let attemptKey = track.source.rawValue + ":" + track.id
        if attemptKey != retriedKey || !internalRetry { retriedKey = attemptKey; retriedOnce = false }
        internalRetry = false
        stop(preservingTrack: true)
        // 5º pase: al CAMBIAR de pista el stream viejo se retira aquí (identidad global y
        // protección), no solo en el stop definitivo: su preparación en curso se cancela ya y
        // no gasta red/CPU durante la carga de la nueva.
        VocalStreamTap.clearCurrent()
        VocalVoiceStore.shared.setProtected([], owner: "stream")
        wantsPlaying = true; endFired = false; self.track = track; playlist = list; index = list.firstIndex(of: track) ?? 0
        loading = true; status = L("Buscando el audio…"); knownDuration = max(0, track.seconds ?? 0); duration = knownDuration
        // 2.6.3: the system player knows this song (title, artist, intent to play) right away, before the network answers.
        do { let session = AVAudioSession.sharedInstance(); try session.setCategory(.playback, mode: .default); try session.setActive(true) } catch {}
        nowPlaying()
        if let url = track.artworkURL {
            artworkTask = Task { [weak self] in
                let config = URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil; config.httpShouldSetCookies = false
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }
                guard let (data, _) = try? await session.data(from: url), !Task.isCancelled,
                      let self, self.track?.id == track.id, self.track?.source == track.source else { return }
                self.cover = ArtworkImage.load(data: data); self.nowPlaying()
            }
        }
        let token = generation
        loadTask = Task { [weak self, catalog] in
            do {
                let url: URL
                do { url = try await catalog.stream(track) }
                catch {
                    // One quiet retry with a fresh lookup before giving up.
                    try Task.checkCancellation()
                    await catalog.forget(track)
                    try await Task.sleep(nanoseconds: 700_000_000)
                    url = try await catalog.stream(track)
                }
                try Task.checkCancellation()
                guard let self, self.generation == token else { return }
                self.status = L("Cargando audio…")
                if self.knownDuration <= 0, let length = await catalog.knownSeconds(track.id) { self.knownDuration = length; self.duration = length }
                // The session was already activated when the tap happened (start); only repeat it if that failed.
                let session = AVAudioSession.sharedInstance()
                if session.category != .playback { try session.setCategory(.playback, mode: .default); try session.setActive(true) }
                let item: AVPlayerItem
                if track.source == .youtube {
                    let loader = OnlineRangeLoader(url: url); self.rangeLoader = loader
                    item = AVPlayerItem(asset: loader.asset)
                } else { item = AVPlayerItem(url: url) }
                // The stream can claim more audio than exists (silent tail). Never play past the real length.
                if self.knownDuration > 0 { item.forwardPlaybackEndTime = CMTime(seconds: self.knownDuration + 1, preferredTimescale: 600) }
                // 3.2.4 (función recuperada): la reducción de voz también en streaming, con un tap de
                // audio (API pública). Si no se puede montar, suena normal sin efecto (fallo abierto).
                // Revisión 3.2.4: el await del tap puede tardar; si mientras tanto se pidió OTRA
                // canción, esta ya NO se instala (antes podía montarse tarde encima de la nueva).
                // 4º pase: la validación va ANTES de CUALQUIER efecto (identidad/protección/prepare),
                // para que una tarea vieja no pise la voz de la nueva.
                try Task.checkCancellation()
                guard self.generation == token else { return }
                if VocalKaraokeLevel.unitAvailable {
                    let mix = await VocalStreamTap.makeMix(for: item.asset, voiceKey: VocalVoiceStore.key(stream: attemptKey), voiceSignature: VocalVoiceStore.streamSignature(trackID: attemptKey, url: url))
                    // 5º pase: guard INCONDICIONAL tras el await, haya mix o no (un nil también
                    // tardó y la tarea pudo quedar vieja mientras tanto).
                    try Task.checkCancellation()
                    guard self.generation == token else { return }
                    if let mix { item.audioMix = mix }
                }
                // 3.2.4 (4ª arquitectura): identidad del recurso para preparar bajo demanda si el
                // control ya está subido (una sola preparación por pista; el cambio de pista
                // cancela la anterior vía setProtected).
                VocalStreamTap.setCurrent(streamID: attemptKey, url: url)
                VocalVoiceStore.shared.setProtected([VocalVoiceStore.key(stream: attemptKey)], owner: "stream")
                VocalStreamTap.ensureForCurrentLevel()
                self.statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == token else { return }
                        if observed.status == .failed {
                            if !self.retriedOnce {
                                // The link may have expired: look it up again and start the same song once more.
                                self.retriedOnce = true
                                let list = self.playlist
                                Task { @MainActor [weak self] in
                                    await self?.catalog.forget(track)
                                    guard let self, self.generation == token, self.track?.id == track.id else { return }
                                    self.error = nil
                                    self.internalRetry = true
                                    self.start(track, list: list)
                                }
                                return
                            }
                            self.error = L("No se pudo reproducir: ") + (observed.error.map { OnlineCatalog.diagnostic($0) } ?? L("el servicio rechazó el audio")) + " | " + track.source.rawValue + " " + track.id + " | " + (observed.errorLog()?.events.last.map { "HTTP/OS " + String($0.errorStatusCode) + " " + ($0.errorComment ?? "") } ?? "sin errorLog")
                            Task { await self.catalog.forget(track) }
                            self.wantsPlaying = false; self.loading = false; self.status = ""; self.isPlaying = false; self.nowPlaying()
                        }
                    }
                }
                if let old = self.endObserver { NotificationCenter.default.removeObserver(old) }
                self.endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in guard let self, self.generation == token else { return }; self.finishPlayback() }
                }
                if let old = self.failedObserver { NotificationCenter.default.removeObserver(old) }
                self.failedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == token else { return }
                        let interruption = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                        Task { await self.catalog.forget(track) }
                        if !self.retriedOnce, self.wantsPlaying {
                            // First interruption of this song: look the link up again and restart the same song once before showing an error.
                            self.retriedOnce = true
                            let list = self.playlist
                            Task { @MainActor [weak self] in
                                try? await Task.sleep(nanoseconds: 400_000_000)
                                guard let self, self.generation == token, self.track?.id == track.id else { return }
                                self.error = nil
                                self.internalRetry = true
                                self.start(track, list: list)
                            }
                            return
                        }
                        self.pause(); self.error = "PLAYER/FIN: " + (interruption.map { OnlineCatalog.diagnostic($0) } ?? "flujo interrumpido") + " | " + track.source.rawValue + " " + track.id
                    }
                }
                if let old = self.stallObserver { NotificationCenter.default.removeObserver(old) }
                self.stallObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in guard let self, self.generation == token else { return }; self.resync() }
                }
                item.audioTimePitchAlgorithm = .timeDomain
                // 3.2 beta 5: PISTA de búfer corta (~3 s) para AVPlayer. Es una PREFERENCIA, no una
                // garantía de arranque: el sistema decide cuándo empezar. La protección anti-cortes
                // sigue activada (automaticallyWaitsToMinimizeStalling en true, su valor por defecto).
                item.preferredForwardBufferDuration = 3
                self.player.replaceCurrentItem(with: item)
                if self.wantsPlaying { self.player.play() }
                self.resync()
                // The next two songs are resolved while this one plays, so Next starts almost at once.
                let upcoming = Array(self.playlist.dropFirst(self.index + 1).prefix(2))
                if !upcoming.isEmpty { Task { for item in upcoming { await self.catalog.prefetch(item) } } }
            } catch {
                guard let self, self.generation == token else { return }
                self.wantsPlaying = false; self.loading = false; self.status = ""; self.isPlaying = false; self.nowPlaying()
                self.loadTask = nil
                self.error = L("No se pudo cargar el audio. ") + OnlineCatalog.diagnostic(error) + (track.source == .youtube ? L(" YouTube puede bloquear solicitudes sin cuenta; no se intentará iniciar sesión.") : L(" Prueba otra pista pública de Audius."))
            }
        }
    }
    private func finishPlayback() {
        guard !endFired else { return }
        endFired = true
        if let callback = onEnded { callback() } else { next() }
    }
    func setVolume(_ volume: Double) { player.volume = Float(min(1, max(0, volume))) }
    /// Soft pause: the intent flips now (button, lock screen), the library lowers the volume and then calls `pause()`.
    func beginSoftPause() { wantsPlaying = false; loading = false; status = ""; MPNowPlayingInfoCenter.default().playbackState = .paused }
    func pause() { wantsPlaying = false; player.pause(); isPlaying = false; loading = false; status = ""; nowPlaying() }
    func resume() {
        guard isActive else { return }
        if player.currentItem == nil {
            if loadTask == nil, let track { start(track, list: playlist) } else { wantsPlaying = true; loading = true; status = L("Buscando el audio…") }
            return
        }
        if player.currentItem?.status == .failed, let track { start(track, list: playlist); return }
        wantsPlaying = true; player.play(); resync()
    }
    func toggle() {
        PlaybackIntent.bump()
        if wantsPlaying || isPlaying { pause() }
        else { resume() }
    }
    func seek(_ seconds: Double) {
        guard duration > 0 else { return }
        let target = min(max(0, seconds), duration)
        elapsed = target; nowPlaying()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor [weak self] in self?.nowPlaying() }
        }
    }
    func next() {
        PlaybackIntent.bump()
        guard index + 1 < playlist.count else { pause(); return }
        let nextIndex = index + 1; let list = playlist; start(list[nextIndex], list: list)
    }
    func previous() {
        PlaybackIntent.bump()
        if elapsed > 3 { seek(0); return }
        guard index > 0 else { seek(0); return }
        let previousIndex = index - 1; let list = playlist; start(list[previousIndex], list: list)
    }
    /// 3.2 beta 2: `preservingTrack` keeps `track` set while a new song replaces the old one, so the fixed player and the selection never pass through an empty state.
    func stop(preservingTrack: Bool = false) {
        wantsPlaying = false; generation = UUID(); loadTask?.cancel(); loadTask = nil; rangeLoader?.cancel(); rangeLoader = nil; artworkTask?.cancel(); artworkTask = nil; cover = nil; player.pause(); player.replaceCurrentItem(with: nil)
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver); self.failedObserver = nil }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver); self.stallObserver = nil }
        if !preservingTrack {
            track = nil
            // 4º pase: al parar el streaming se limpia la identidad global y se desprotege su
            // artefacto (una preparación en curso se cancela; no se gasta red/CPU en lo viejo).
            VocalStreamTap.clearCurrent()
            VocalVoiceStore.shared.setProtected([], owner: "stream")
        }
        knownDuration = 0; isPlaying = false; loading = false; status = ""; elapsed = 0; duration = 0; error = nil; lastNowPlaying = -1
    }
    deinit {
        loadTask?.cancel(); rangeLoader?.cancel(); artworkTask?.cancel()
        if let observer { player.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver) }
    }
    /// Re-read the real AVPlayer state (after foreground, interruptions, route changes) so UI and system controls agree.
    func resync() {
        guard isActive else { return }
        if player.currentItem != nil {
            isPlaying = player.timeControlStatus == .playing
            loading = wantsPlaying && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        }
        nowPlaying()
    }
    private func nowPlaying() {
        // 3.2 beta 2: while a live radio is the source, the radio owns the system info (a paused song kept overwriting it).
        guard let track, !RadioPlayer.shared.isActive else { return }
        // Rate follows what is really sounding. The play/pause intent goes in playbackState, so a buffering song is shown as "playing".
        let rate = isPlaying ? 1.0 : 0.0
        var info: [String: Any] = [MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate, MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue, MPNowPlayingInfoPropertyIsLiveStream: false]
        if let cover { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork(for: cover) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = wantsPlaying ? .playing : .paused
        lastPublishedElapsed = elapsed; lastPublishedAt = Date(); lastPublishedRate = rate; lastNowPlaying = elapsed
    }
    private var artworkObject: MPMediaItemArtwork?
    private var artworkImageRef: UIImage?
    /// One artwork object per cover, not a new one at every update.
    private func nowPlayingArtwork(for image: UIImage) -> MPMediaItemArtwork {
        if let artworkObject, artworkImageRef === image { return artworkObject }
        let object = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        artworkObject = object; artworkImageRef = image
        return object
    }
}

enum OnlineFilter: String, CaseIterable {
    case all = "Todo", songs = "Canciones", videos = "Vídeos", artists = "Artistas"
}
extension OnlineTrack {
    /// Heuristic: YouTube search has no "songs" flag, so clips, lives and long videos are treated as videos.
    var looksLikeVideo: Bool {
        if isSong == true { return false }
        let length = seconds ?? 0
        if length > 600 || (length > 0 && length < 45) { return true }
        let text = title.lowercased()
        let words = ["official video", "video oficial", "videoclip", "video clip", "music video", "(live", "live)", "en vivo",
                     "concierto", "reaction", "reacción", "tutorial", "vlog", "entrevista", "podcast", "full album", "trailer"]
        return words.contains { text.contains($0) }
    }
}

#if os(macOS)
/// Mac: sin motor háptico; las llamadas existen y no hacen nada.
enum Haptics {
    static func tap() {}; static func select() {}; static func success() {}; static func soft() {}
    static func medium() {}; static func rigid() {}; static func warning() {}; static func warmUp() {}
}
#else
enum Haptics {
    private static var on: Bool { UserDefaults.standard.object(forKey: "hapticsOn") as? Bool ?? true }
    // 3.0.18: a new generator was created on every tap. The first haptic after creating one has to wake the Taptic engine
    // on the main thread before the tap's action can continue. One prepared generator per kind is reused instead.
    private static let selectionGen = UISelectionFeedbackGenerator()
    private static let lightGen = UIImpactFeedbackGenerator(style: .light)
    private static let softGen = UIImpactFeedbackGenerator(style: .soft)
    private static let mediumGen = UIImpactFeedbackGenerator(style: .medium)
    private static let rigidGen = UIImpactFeedbackGenerator(style: .rigid)
    private static let notifyGen = UINotificationFeedbackGenerator()
    static func tap() { guard on else { return }; lightGen.impactOccurred(); lightGen.prepare() }
    static func select() { guard on else { return }; selectionGen.selectionChanged(); selectionGen.prepare() }
    static func success() { guard on else { return }; notifyGen.notificationOccurred(.success); notifyGen.prepare() }
    static func soft() { guard on else { return }; softGen.impactOccurred(); softGen.prepare() }
    static func medium() { guard on else { return }; mediumGen.impactOccurred(); mediumGen.prepare() }
    static func rigid() { guard on else { return }; rigidGen.impactOccurred(); rigidGen.prepare() }
    static func warning() { guard on else { return }; notifyGen.notificationOccurred(.warning); notifyGen.prepare() }
    /// Called once at launch so the very first tap is already prepared.
    static func warmUp() { guard on else { return }; lightGen.prepare(); selectionGen.prepare() }
}
#endif

struct ArtistAvatar: View {
    let name: String
    let url: URL?
    let size: CGFloat
    let accent: Color
    /// 3.2 beta 5: si el retrato verificado del artista ya está resuelto (ArtistPhotoStore), manda
    /// sobre la foto del catálogo: es la única con identidad probada contra la biblioteca.
    @ObservedObject private var photoStore = ArtistPhotoStore.shared
    var body: some View {
        ZStack {
            LinearGradient(colors: [accent.opacity(0.55), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(name.prefix(1)).uppercased()).font(.system(size: size * 0.4, weight: .bold)).foregroundStyle(.white.opacity(0.9))
            if let photo = photoStore.images[ArtistCredit.key(name)] {
                Image(uiImage: photo).resizable().interpolation(.high).scaledToFill()
            } else if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill().transition(.opacity) } else { Color.clear }
                }
            }
        }.frame(width: size, height: size).clipShape(Circle())
        .onAppear { photoStore.setActive(ArtistCredit.key(name), true) }
        .onDisappear { photoStore.setActive(ArtistCredit.key(name), false) }
    }
}

/// 3.2 beta 5: retratos reales verificados para los artistas de la biblioteca. La foto se resuelve una
/// vez por artista (Deezer público, sin cuenta) y se guarda en disco, así sigue disponible SIN conexión.
/// Sin verificación de identidad (sus temas top comparten título o álbum con tus canciones) no se usa
/// ninguna foto: la interfaz mantiene la carátula de siempre, nunca la cara de un homónimo.
@MainActor final class ArtistPhotoStore: ObservableObject {
    static let shared = ArtistPhotoStore()
    /// Artista (clave normalizada) → retrato verificado ya en memoria. Acotada (60, salida por
    /// antigüedad): el retrato persiste en DISCO, así que una expulsión solo provoca una recarga
    /// local rápida si el artista vuelve a aparecer, nunca otra descarga.
    @Published private(set) var images: [String: UIImage] = [:]
    private var recentKeys: [String] = []
    private static let maxInMemory = 60
    /// Claves con alguna vista visible (recuento): NUNCA se expulsan — expulsar un retrato en pantalla
    /// lo cambiaría por la carátula sin que .task volviera a dispararse hasta reaparecer.
    private var activeCounts: [String: Int] = [:]
    func setActive(_ key: String, _ active: Bool) {
        guard !key.isEmpty else { return }
        let count = activeCounts[key] ?? 0
        let next = max(0, count + (active ? 1 : -1))
        activeCounts[key] = next > 0 ? next : nil
    }
    private func remember(_ key: String, _ image: UIImage) {
        images[key] = image
        recentKeys.removeAll { $0 == key }
        recentKeys.append(key)
        while recentKeys.count > Self.maxInMemory {
            guard let index = recentKeys.firstIndex(where: { (activeCounts[$0] ?? 0) <= 0 }) else { break }
            let evicted = recentKeys.remove(at: index)
            images.removeValue(forKey: evicted)
        }
    }
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    /// Negativos reales (candidatos encontrados pero ninguno verificado): no se reintentan en 7 días.
    /// Los fallos de red NO se guardan: se reintentan la próxima vez que el artista aparezca en pantalla.
    private var rejected: [String: Double] = [:]
    private var rejectedLoaded = false
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private static let maxConcurrent = 3
    private static let retryAfter: Double = 7 * 86_400
    private let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Musix/ArtistPhotos", isDirectory: true)
    }()
    private var rejectedFile: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Musix/artist-photos-rejected.json")
    }
    /// Devuelve el retrato si ya está resuelto; si no, lanza la resolución en segundo plano (una por
    /// artista) y devuelve nil: la vista sigue mostrando la carátula hasta que llegue (o para siempre).
    func image(forArtist name: String, songs: [Song]) -> UIImage? {
        let key = ArtistCredit.key(name)
        guard !key.isEmpty else { return nil }
        if let hit = images[key] { return hit }
        if inflight[key] == nil, !isRejected(key) {
            inflight[key] = Task { await self.resolve(name: name, key: key, songs: songs) }
        }
        return nil
    }
    private func isRejected(_ key: String) -> Bool {
        loadRejectedOnce()
        guard let day = rejected[key] else { return false }
        if Date().timeIntervalSince1970 - day < Self.retryAfter { return true }
        rejected.removeValue(forKey: key); saveRejected()
        return false
    }
    private func loadRejectedOnce() {
        guard !rejectedLoaded else { return }; rejectedLoaded = true
        guard let data = try? Data(contentsOf: rejectedFile),
              let map = try? JSONDecoder().decode([String: Double].self, from: data) else { return }
        rejected = map
    }
    private func saveRejected() {
        guard let data = try? JSONEncoder().encode(rejected) else { return }
        try? FileManager.default.createDirectory(at: rejectedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: rejectedFile, options: .atomic)
    }
    private func acquire() async {
        if running < Self.maxConcurrent { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    private func release() {
        if let next = waiting.first { waiting.removeFirst(); next.resume() } else { running -= 1 }
    }
    private func file(for key: String) -> URL {
        let safe = key.replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression)
        return directory.appendingPathComponent(safe + ".jpg")
    }
    private func resolve(name: String, key: String, songs: [Song]) async -> UIImage? {
        defer { inflight[key] = nil }
        let disk = file(for: key)
        if let cached = ArtworkImage.load(url: disk, maxPixel: 640) { remember(key, cached); return cached }
        await acquire(); defer { release() }
        // La identidad se verifica SOLO contra los temas del propio artista; si el array venía sin
        // filtrar (secciones que pasan la biblioteca entera), se recorta aquí por crédito. Sin temas
        // locales del artista no hay prueba posible: NO se verifica nada (un artista del catálogo que
        // no está en tu biblioteca nunca "hereda" coincidencias de otros).
        let own = songs.filter { ArtistCredit.names($0.displayArtist).contains { ArtistCredit.key($0) == key } }
        guard !own.isEmpty else { return nil }
        let source = own
        let titles = Set(source.map { ArtistDirectory.titleKey($0.displayTitle) })
        let albums = Set(source.compactMap(\.album).map { ArtistCredit.key($0) })
        // Créditos compuestos («A y B»): se prueba el crédito entero y luego cada nombre por separado.
        var names = [name]
        names.append(contentsOf: ArtistCredit.names(name).filter { ArtistCredit.key($0) != key })
        var sawCandidate = false
        var inconclusive = false
        for candidate in names {
            let result = await ArtistDirectory.shared.verifiedPhoto(candidate, titles: titles, albums: albums)
            if result.sawCandidates { sawCandidate = true }
            if !result.allEvaluated { inconclusive = true }
            guard let url = result.photo else { continue }
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil; config.httpShouldSetCookies = false
            config.timeoutIntervalForRequest = 15
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? false,
                  let image = ArtworkImage.shrink(ArtworkImage.load(data: data, maxPixel: 640), to: 640),
                  let jpeg = image.jpegData(compressionQuality: 0.85) else {
                // Identidad probada pero la DESCARGA de la imagen falló: fallo transitorio de red,
                // no un «sin retrato» — no debe escribir el negativo de 7 días.
                inconclusive = true
                continue
            }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? jpeg.write(to: disk, options: .atomic)
            remember(key, image)
            return image
        }
        // Negativo de 7 días SOLO si la evaluación fue concluyente: si algún /top falló (red, 429),
        // no se cachea nada y el artista se reintenta la próxima vez que aparezca en pantalla.
        if sawCandidate, !inconclusive { rejected[key] = Date().timeIntervalSince1970; saveRejected() }
        return nil
    }
}

struct OnlineView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var playback: OnlinePlayback
    let accent: Color
    @State private var query = ""
    private let source: OnlineSource = .youtube
    @State private var results: [OnlineTrack] = []
    @State private var searching = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var filter: OnlineFilter = .all
    @State private var avatars: [String: URL] = [:]
    @State private var popularByArtist: [String: OnlineTrack] = [:]
    @State private var homeLoading = false
    @State private var recommendationTracks: [OnlineTrack] = []
    @State private var discoveryTracks: [OnlineTrack] = []
    @State private var playlistShelf: [PublicPlaylist] = []
    @State private var officialShelf: [PublicPlaylist] = []
    @State private var artistHits: [CatalogArtist] = []
    @ObservedObject private var integrated = IntegratedStreamingCatalog.shared
    private final class SeedCache { var revision = -1; var seeds: [String] = [] }
    @State private var seedCache = SeedCache()
    /// Top library artists. Cached per library revision: it used to re-scan every song on each redraw of this screen.
    private var librarySeeds: [String] {
        if seedCache.revision == library.songsRevision { return seedCache.seeds }
        let result = computeSeeds()
        seedCache.revision = library.songsRevision; seedCache.seeds = result
        return result
    }
    private func computeSeeds() -> [String] {
        var counts: [String: Int] = [:]
        for song in library.songs {
            for name in ArtistCredit.names(song.displayArtist) where name != "Archivo local" && !name.isEmpty {
                counts[name, default: 0] += song.favorite == true ? 3 : 1
            }
        }
        return counts.keys.sorted { counts[$0, default: 0] == counts[$1, default: 0] ? $0 < $1 : counts[$0, default: 0] > counts[$1, default: 0] }.prefix(4).map { $0 }
    }
    private var homeArtists: [String] {
        var seen = Set<String>()
        return (librarySeeds + featuredArtists).filter { seen.insert(ArtistCredit.key($0)).inserted }.prefix(12).map { $0 }
    }
    @AppStorage("online.recent") private var recentRaw = ""
    private let quickGenres = ["Reggaeton", "Pop", "Rock", "Hip hop", "Latino", "Electrónica", "Indie", "Lofi", "Clásica"]
    private var recents: [String] { recentRaw.split(separator: "\n").map(String.init) }
    private func remember(_ text: String) {
        var list = recents.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        list.insert(text, at: 0)
        recentRaw = list.prefix(8).joined(separator: "\n")
    }
    private func chip(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button { Haptics.select(); action() } label: {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.caption) }
                Text(title).font(.subheadline.weight(.semibold))
            }.padding(.horizontal, 14).padding(.vertical, 9).foregroundStyle(.primary).modifier(MusixGlass(accent: accent, capsule: true))
        }.buttonStyle(MusixPressStyle())
    }
    /// 3.2 beta: genre tile (Spotify-style "Explorar"): brown-leaning gradient. 3.2.3: abre la
    /// pantalla del género (música del género), no una búsqueda literal de su nombre.
    private func genreTile(_ genre: String, hue: Double) -> some View {
        NavigationLink { StreamingGenreScreen(library: library, genre: genre, accent: accent, openPlayer: {}).miniPlayerInset() } label: {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.58), Color(white: 0.13)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(genre).font(.headline.weight(.bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7).padding(12)
            }.frame(height: 72)
        }.buttonStyle(MusixPressStyle())
    }
    /// 3.2 beta: compact Spotify-style tile (cover + title); tap plays from the "Para ti" list.
    private func quickTile(_ track: OnlineTrack) -> some View {
        Button { Haptics.tap(); library.startOnline(track, list: recommendationTracks) } label: {
            HStack(spacing: 10) {
                OnlineCover(url: track.artworkURL, image: nil, size: 52, accent: accent)
                Text(track.title).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(MusixPressStyle())
    }
    /// Album covers open the album screen (track list, play from there). Albums come from the public iTunes catalogue.
    private func albumsShelf(_ albums: [ArtistAlbum]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums) { album in
                    NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            OnlineCover(url: album.artworkURL, image: nil, size: 150, accent: accent)
                            Text(album.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).frame(height: 42, alignment: .top)
                            Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: 150, alignment: .leading)
                    }.buttonStyle(MusixPressStyle())
                }
            }.padding(.vertical, 6)
        }
    }
    private let catalog = OnlineCatalog.shared
    // Static artist list: the app has no account or chart API, so "popular" means the top search hit of each artist.
    private let featuredArtists = ["Bad Bunny", "Myke Towers", "Feid", "Karol G", "Quevedo", "Rosalía", "Shakira", "Duki", "Anuel AA", "Rauw Alejandro", "Kirby", "Jukiar"]
    private var popular: [OnlineTrack] { featuredArtists.compactMap { popularByArtist[$0] } }
    private var shown: [OnlineTrack] {
        switch filter {
        case .all, .artists: return results
        case .songs: return results.filter { !$0.looksLikeVideo }
        case .videos: return results.filter { $0.looksLikeVideo }
        }
    }
    private var artistNames: [String] {
        var seen = Set<String>()
        return results.flatMap { ArtistCredit.names(OnlineArtistScreen.cleanCredit($0.artist)) }.filter { !$0.isEmpty && seen.insert(ArtistCredit.key($0)).inserted }
    }
    /// A catalog artist is used for the top card only when its name and the typed text contain each other ("reggaeton" does not give a random artist).
    private var topArtistHit: CatalogArtist? {
        let typed = ArtistCredit.key(query)
        // 3.2 beta 5: el de más fans entre los que coinciden, no el primero (mismo motivo que arriba).
        return artistHits.filter { hit in
            let name = ArtistCredit.key(hit.name)
            return !name.isEmpty && !typed.isEmpty && (typed.contains(name) || name.contains(typed))
        }.max(by: { $0.fans < $1.fans })
    }
    private var topArtistName: String? { topArtistHit?.name ?? artistNames.first }
    private var showHome: Bool { results.isEmpty && !searching && searchError == nil }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var lastSearched = ""
    private var motion: Animation? { reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.84) }
    private var searchActive: Bool { !results.isEmpty || searching || searchError != nil }
    @FocusState private var searchFieldFocused: Bool
    private var searchHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Canciones, artistas o enlace de YouTube", text: $query)
                    .submitLabel(.search).onSubmit(search).autocorrectionDisabled().focused($searchFieldFocused)
                // 3.4.8: la X ya no desaparece mientras se busca (antes el indicador la sustituía y no se podía borrar durante la carga).
                if searching { ProgressView() }
                if !query.isEmpty {
                    Button { searchTask?.cancel(); searching = false; query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle()) }
                        .buttonStyle(MusixPressStyle()).accessibilityLabel("Borrar búsqueda")
                }
            }.padding(.horizontal, 14).frame(height: 48)
            // Toda la capsula enfoca el campo (zona tactil ampliada, peticion del usuario). Capa detrás: no compite con la X.
            .background(Color.clear.contentShape(Rectangle()).onTapGesture { searchFieldFocused = true })
            .modifier(MusixGlass(accent: accent, capsule: true))
            if searchActive {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(OnlineFilter.allCases, id: \.self) { item in
                            Button { Haptics.select(); withAnimation(motion) { filter = item } } label: {
                                Text(L(item.rawValue)).font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .foregroundStyle(filter == item ? Color.black : Color.primary)
                                    .background(filter == item ? accent : Color.white.opacity(0.1), in: Capsule())
                                    .overlay { Capsule().stroke(.white.opacity(filter == item ? 0 : 0.14), lineWidth: 1) }
                            }.buttonStyle(MusixPressStyle())
                        }
                    }
                }.transition(.move(edge: .top).combined(with: .opacity))
            }
        }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
        .animation(motion, value: searchActive)
    }
    @ViewBuilder private var content: some View {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            NavigationLink {
                PublicPlaylistExplorer(library: library, playback: playback, accent: accent, initialQuery: query)
            } label: { Label("Buscar playlists de «" + query + "»", systemImage: "square.stack") }.rowCanvas()
        }
        if searching && results.isEmpty { ForEach(0..<6, id: \.self) { _ in SkeletonRow().rowCanvas() } }
        if let searchError { Text(searchError).font(.callout).foregroundStyle(.secondary).rowCanvas() }
        if showHome {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tu próximo descubrimiento").font(.musixSerif(.largeTitle, .bold))
                Text("Explora música sin salir de Online.").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    chip("Para ti", symbol: "sparkles") { if let first = recommendationTracks.first { library.startOnline(first, list: recommendationTracks) } }
                    chip("Renovar", symbol: "arrow.clockwise") { Task { await loadHome(force: true); await integrated.load(seeds: Array(homeArtists.prefix(6))) } }.disabled(homeLoading)
                }
            }.padding(.vertical, 14).rowCanvas()
            if !recommendationTracks.isEmpty {
                LazyVGrid(columns: IOSOnMac.columns(8), spacing: 8) {
                    ForEach(Array(recommendationTracks.prefix(6))) { track in quickTile(track) }
                }.padding(.vertical, 2).rowCanvas()
            }
            if !integrated.albums.isEmpty {
                Text("Álbumes").font(.musixSerif(.title3, .bold)).rowCanvas()
                albumsShelf(integrated.albums).rowCanvas()
            } else if integrated.loading {
                Text("Cargando álbumes…").font(.caption).foregroundStyle(.secondary).rowCanvas()
            } else if integrated.failure != nil {
                chip(L("Reintentar álbumes"), symbol: "arrow.clockwise") { Task { await integrated.load(seeds: Array(homeArtists.prefix(6))) } }.rowCanvas()
            }
            if !recommendationTracks.isEmpty {
                Text(librarySeeds.isEmpty ? "Para empezar" : "Basado en tu biblioteca").font(.musixSerif(.title3, .bold)).rowCanvas()
                Text(librarySeeds.isEmpty ? "Selección de búsquedas públicas, no una lista oficial de éxitos." : "Se buscan en YouTube artistas que tienes en esta biblioteca. No se suben archivos ni estadísticas.")
                    .font(.caption).foregroundStyle(.secondary).rowCanvas()
                recommendationShelf(recommendationTracks).rowCanvas()
            }
            if !officialShelf.isEmpty {
                Text("Listas oficiales").font(.musixSerif(.title3, .bold)).rowCanvas()
                Text("Listas publicadas por el canal de YouTube Music o de YouTube, tal como las devuelve YouTube sin cuenta. Las de Spotify no se pueden abrir sin iniciar sesión.").font(.caption).foregroundStyle(.secondary).rowCanvas()
                shelfView(officialShelf).rowCanvas()
            }
            if !playlistShelf.isEmpty {
                Text("Playlists para ti").font(.musixSerif(.title3, .bold)).rowCanvas()
                Text("Listas públicas de YouTube según tus artistas y géneros populares. No son listas oficiales de YouTube Music ni de Spotify.").font(.caption).foregroundStyle(.secondary).rowCanvas()
                playlistShelfView.rowCanvas()
            }
            if homeLoading && recommendationTracks.isEmpty { ForEach(0..<3, id: \.self) { _ in SkeletonRow().rowCanvas() } }
            if !recents.isEmpty {
                HStack {
                    Text("Recientes").font(.musixSerif(.title3, .bold))
                    Spacer()
                    Button("Borrar") { Haptics.tap(); recentRaw = "" }.font(.caption.weight(.semibold)).foregroundStyle(accent)
                }.rowCanvas()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(recents, id: \.self) { item in chip(item, symbol: "clock.arrow.circlepath") { query = item; filter = .songs; search() } }
                    }.padding(.vertical, 2)
                }.rowCanvas()
            }
            NavigationLink {
                PublicPlaylistExplorer(library: library, playback: playback, accent: accent)
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "square.stack.fill").font(.title).foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Playlists públicas").font(.musixSerif(.title3, .bold)).foregroundStyle(.primary)
                        Text("Explora listas de otros por artista o género").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(); Image(systemName: "chevron.right").foregroundStyle(accent)
                }.padding(.vertical, 12)
            }.rowCanvas()
            Text("Géneros").font(.musixSerif(.title3, .bold)).rowCanvas()
            LazyVGrid(columns: IOSOnMac.columns(10), spacing: 10) {
                ForEach(Array(quickGenres.enumerated()), id: \.element) { pair in genreTile(pair.element, hue: Double(pair.offset) * 0.055 + 0.04) }
            }.padding(.vertical, 2).rowCanvas()
            Text("Artistas").font(.musixSerif(.title3, .bold)).rowCanvas()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(homeArtists, id: \.self) { name in
                        NavigationLink {
                            OnlineArtistScreen(library: library, playback: playback, name: name, accent: accent)
                        } label: {
                            VStack(spacing: 8) {
                                ArtistAvatar(name: name, url: avatars[name], size: 88, accent: accent)
                                Text(name).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).frame(width: 92)
                            }.task { _ = ArtistPhotoStore.shared.image(forArtist: name, songs: library.songs) }
                        }.buttonStyle(MusixPressStyle())
                    }
                }.padding(.vertical, 4)
            }.rowCanvas()
            Text("Selección de artistas").font(.musixSerif(.title3, .bold)).rowCanvas()
            if popular.isEmpty {
                if homeLoading { ForEach(0..<5, id: \.self) { _ in SkeletonRow().rowCanvas() } }
                else {
                    Text("No se pudieron cargar los temas populares ahora. Busca arriba o toca un artista.").font(.callout).foregroundStyle(.secondary).rowCanvas()
                    chip(L("Reintentar"), symbol: "arrow.clockwise") { Task { await loadHome(force: true) } }.rowCanvas()
                }
            }
            ForEach(Array(popular.enumerated()), id: \.element.id) { pair in trackRow(pair.element, list: popular, index: pair.offset) }
            if !discoveryTracks.isEmpty {
                Text("Más por descubrir").font(.musixSerif(.title3, .bold)).rowCanvas()
                Text("Más resultados de los artistas de esta selección. El orden no es un ranking oficial.").font(.caption).foregroundStyle(.secondary).rowCanvas()
                ForEach(Array(discoveryTracks.enumerated()), id: \.element.id) { pair in trackRow(pair.element, list: discoveryTracks, index: pair.offset) }
            }
        } else if filter == .artists {
            ForEach(artistHits) { hit in
                NavigationLink {
                    OnlineArtistScreen(library: library, playback: playback, name: hit.name, accent: accent)
                } label: {
                    HStack(spacing: 12) {
                        ArtistAvatar(name: hit.name, url: hit.pictureURL, size: 56, accent: accent)
                        Text(hit.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                        .task { _ = ArtistPhotoStore.shared.image(forArtist: hit.name, songs: library.songs) }
                }.buttonStyle(MusixPressStyle()).rowCanvas()
            }
            ForEach(artistNames.filter { name in !artistHits.contains { ArtistCredit.key($0.name) == ArtistCredit.key(name) } }, id: \.self) { name in
                NavigationLink {
                    OnlineArtistScreen(library: library, playback: playback, name: name, accent: accent)
                } label: {
                    HStack(spacing: 12) {
                        ArtistAvatar(name: name, url: results.first(where: { $0.artist == name })?.artworkURL, size: 56, accent: accent)
                        Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                        .task { _ = ArtistPhotoStore.shared.image(forArtist: name, songs: library.songs) }
                }.buttonStyle(MusixPressStyle()).rowCanvas()
            }
        } else {
            if !shown.isEmpty {
                if let name = topArtistName {
                    NavigationLink {
                        OnlineArtistScreen(library: library, playback: playback, name: name, accent: accent)
                    } label: {
                        HStack(spacing: 14) {
                            ArtistAvatar(name: name, url: topArtistHit?.pictureURL ?? shown.first?.artworkURL, size: 68, accent: accent)
                                .task { _ = ArtistPhotoStore.shared.image(forArtist: name, songs: library.songs) }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(name).font(.musixSerif(.title3, .bold)).foregroundStyle(.primary)
                                Text("Ver canciones y álbumes").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(); Image(systemName: "chevron.right").foregroundStyle(accent)
                        }.padding(.vertical, 6)
                    }.rowCanvas()
                }
                HStack(spacing: 10) {
                    Text(LF("%lld resultados", shown.count)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    chip(L("Reproducir"), symbol: "play.fill") { if let first = shown.first { library.startOnline(first, list: shown) } }
                    chip(L("Aleatorio"), symbol: "shuffle") { let mixed = shown.shuffled(); if let first = mixed.first { library.startOnline(first, list: mixed) } }
                }.rowCanvas()
            }
            if shown.isEmpty && !results.isEmpty { Text("Sin resultados en este filtro. Prueba con Todo.").font(.callout).foregroundStyle(.secondary).rowCanvas() }
            ForEach(Array(shown.enumerated()), id: \.element.id) { pair in trackRow(pair.element, list: shown, index: pair.offset) }
        }
        Text("Experimental. YouTube puede bloquear el audio o cambiar su API. Sin cuenta de Google ni extractor remoto. Descargar guarda el audio en este iPhone para uso personal.")
            .font(.caption2).foregroundStyle(.secondary).rowCanvas()
    }
    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            List { content }.canvas()
                .animation(motion, value: showHome)
                .animation(motion, value: filter)
                .animation(motion, value: shown.map { $0.id })
        }
        .background(Color.black)
        // 3.0.0 Alpha 7: en iPad (iOS 26) la barra de pestañas flota ARRIBA y tapaba el título inline;
        // el título grande queda por debajo de la barra, como en el resto de pestañas. En iPhone, inline como siempre.
        .navigationTitle("Streaming").navigationBarTitleDisplayMode(sizeClass == .regular ? .large : .inline).tint(accent)
        .onChange(of: query) { _, value in
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { searchTask?.cancel(); results = []; searchError = nil; searching = false; filter = .all; lastSearched = ""; return }
            guard text != lastSearched, text.count >= 3 else { return }
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 550_000_000)
                guard !Task.isCancelled else { return }
                search()
            }
        }
        .task {
            Task { await integrated.load(seeds: Array(homeArtists.prefix(6))) }
            await loadHome()
        }
        .onDisappear { searchTask?.cancel(); searching = false }
    }
    @ViewBuilder private func trackRow(_ track: OnlineTrack, list: [OnlineTrack], index: Int = 0) -> some View {
        OnlineRow(library: library, playback: playback, track: track, results: list, accent: accent)
            .appearRise(index)
            .rowCanvas()
            .contextMenu {
                Button("Descargar", systemImage: "arrow.down.circle") { library.downloadOnline(track) }
                Button("Añadir a Canciones", systemImage: "plus") { library.saveOnline(track) }
                Button("Reproducir a continuación", systemImage: "text.line.first.and.arrowtriangle.forward") { library.queueOnline(track, next: true) }
                Button("Añadir a la cola", systemImage: "text.badge.plus") { library.queueOnline(track, next: false) }
                AddToPlaylistMenu(library: library, track: track)
            }
            .swipeActions(edge: .trailing) {
                Button { library.saveOnline(track) } label: { Label("Guardar", systemImage: "plus") }.tint(accent)
                Button { library.downloadOnline(track) } label: { Label("Descargar", systemImage: "arrow.down.circle") }.tint(.blue)
            }
    }
    private var playlistShelfView: some View { shelfView(playlistShelf) }
    private func shelfView(_ lists: [PublicPlaylist]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(lists) { list in
                    NavigationLink {
                        PublicPlaylistScreen(library: library, playback: playback, playlist: list, accent: accent)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            OnlineCover(url: list.artworkURL, image: nil, size: 150, accent: accent)
                            Text(list.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).frame(height: 42, alignment: .top)
                            Text(list.owner.isEmpty ? list.countLabel : list.owner).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: 150, alignment: .leading)
                    }.buttonStyle(MusixPressStyle())
                }
            }.padding(.vertical, 6)
        }
    }
    private func recommendationShelf(_ tracks: [OnlineTrack]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(tracks) { track in
                    Button { Haptics.tap(); library.startOnline(track, list: tracks) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            OnlineCover(url: track.artworkURL, image: nil, size: 150, accent: accent)
                            Text(track.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).frame(height: 42, alignment: .top)
                            Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: 150, alignment: .leading)
                    }.buttonStyle(MusixPressStyle())
                }
            }.padding(.vertical, 6)
        }
    }
    /// "Official" here means: the playlist owner is YouTube Music / YouTube itself. Nothing is invented; if YouTube returns none, the shelf stays hidden.
    private func loadOfficial() async {
        let queries = ["Top canciones España YouTube Music", "Éxitos del momento YouTube Music", "Novedades música latina YouTube Music", "Top 50 España"]
        var found: [PublicPlaylist] = []
        var seen = Set<String>()
        for query in queries {
            guard let lists = try? await catalog.publicPlaylists(query) else { continue }
            for list in lists {
                let owner = list.owner.lowercased()
                let isOfficial = owner == "youtube music" || owner == "youtube" || owner.hasPrefix("youtube music") || owner.hasSuffix(" - topic")
                if isOfficial, seen.insert(list.id).inserted { found.append(list) }
            }
        }
        officialShelf = Array(found.prefix(10))
    }
    private func loadHome(force: Bool = false) async {
        guard !homeLoading, force || popularByArtist.isEmpty else { return }
        homeLoading = true
        if force { popularByArtist = [:]; avatars = [:]; playlistShelf = []; officialShelf = [] }
        Task { await loadOfficial() }
        defer { homeLoading = false }
        var selected: [OnlineTrack] = []
        var more: [OnlineTrack] = []
        var seen = Set<String>()
        // 3.2 beta: up to 3 searches at once (were one after another); results are applied in artist order.
        let names = Array(homeArtists.prefix(8))
        var fetched: [Int: [OnlineTrack]] = [:]
        await withTaskGroup(of: (Int, [OnlineTrack]).self) { group in
            var next = 0
            while next < min(3, names.count) {
                let index = next; let name = names[next]; next += 1
                group.addTask { (index, (try? await OnlineCatalog.shared.search(name + " canciones", source: .youtube)) ?? []) }
            }
            while let done = await group.next() {
                fetched[done.0] = done.1
                if next < names.count {
                    let index = next; let name = names[next]; next += 1
                    group.addTask { (index, (try? await OnlineCatalog.shared.search(name + " canciones", source: .youtube)) ?? []) }
                }
            }
        }
        if Task.isCancelled { return }
        for (index, name) in names.enumerated() {
            guard let found = fetched[index], !found.isEmpty else { continue }
            if avatars[name] == nil, let url = found.first?.artworkURL { avatars[name] = url }
            let audioResults = found.filter { !$0.looksLikeVideo }
            if let hit = audioResults.first { popularByArtist[name] = hit }
            for track in audioResults.prefix(4) where seen.insert(track.id).inserted {
                if selected.count < 12 { selected.append(track) } else if more.count < 20 { more.append(track) }
            }
        }
        recommendationTracks = selected
        discoveryTracks = more
        // Artist photos from the catalog (a song thumbnail is only the fallback). 3.2 beta 5: solo
        // para artistas que NO están en tu biblioteca (los famosos fijos de Inicio); para los tuyos
        // manda ArtistPhotoStore, que verifica identidad contra tus canciones antes de mostrar una
        // cara, y nunca le pone a un homónimo local la foto del artista famoso.
        let photoNames = Array(homeArtists.prefix(12)).filter { name in
            let wanted = ArtistCredit.key(name)
            return !library.songs.contains { ArtistCredit.names($0.displayArtist).contains { ArtistCredit.key($0) == wanted } }
        }
        var photos: [String: URL] = [:]
        await withTaskGroup(of: (String, URL?).self) { group in
            var next = 0
            while next < min(4, photoNames.count) {
                let name = photoNames[next]; next += 1
                group.addTask { (name, await ArtistDirectory.shared.bestPhoto(name)) }
            }
            while let done = await group.next() {
                if let url = done.1 { photos[done.0] = url }
                if next < photoNames.count {
                    let name = photoNames[next]; next += 1
                    group.addTask { (name, await ArtistDirectory.shared.bestPhoto(name)) }
                }
            }
        }
        if Task.isCancelled { return }
        for (name, url) in photos { avatars[name] = url }
        // Playlists shelf: public playlists for the user's top artists, then two general ones.
        var queries = librarySeeds.prefix(2).map { $0 + " mix" }
        queries.append(contentsOf: ["Éxitos latinos", "Pop en español"])
        var lists: [PublicPlaylist] = []
        var seenLists = Set<String>()
        for query in queries {
            if Task.isCancelled { return }
            guard let found = try? await catalog.publicPlaylists(query) else { continue }
            for list in found.prefix(3) where seenLists.insert(list.id).inserted { lists.append(list) }
        }
        playlistShelf = Array(lists.prefix(10))
    }
    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines); guard !text.isEmpty else { return }
        searchTask?.cancel(); lastSearched = text; remember(text); searching = true; searchError = nil; let selectedSource = source
        artistHits = []
        Task { let hits = await ArtistDirectory.shared.search(text, limit: 8); if lastSearched == text { artistHits = hits } }
        searchTask = Task {
            do {
                let found = try await catalog.searchSongsAndVideos(text, source: selectedSource)
                guard !Task.isCancelled else { return }
                results = found; searching = false; if found.isEmpty { searchError = "Sin resultados públicos compatibles." }
                // Resolve the top two results now: the most likely taps start playing sooner.
                let likely = Array(found.filter { $0.looksLikeVideo == false }.prefix(2))
                if !likely.isEmpty { Task { for item in likely { await catalog.prefetch(item) } } }
            } catch { guard !Task.isCancelled else { return }; searching = false; searchError = error.localizedDescription }
        }
    }
    private func time(_ value: Double) -> String { let seconds = Int(max(0, value.isFinite ? value : 0)); return String(format: "%d:%02d", seconds / 60, seconds % 60) }
}

struct PublicPlaylistExplorer: View {
    @FocusState private var explorerFieldFocused: Bool
    @ObservedObject var library: MusicLibrary
    @ObservedObject var playback: OnlinePlayback
    let accent: Color
    var initialQuery = ""
    @State private var query = ""
    @State private var playlists: [PublicPlaylist] = []
    @State private var loading = false
    @State private var failure: String?
    private let catalog = OnlineCatalog()
    private let queries = ["Reggaeton", "Pop España", "Hip hop", "Rock clásicos", "Myke Towers", "Éxitos latinos"]
    var body: some View {
        List {
            HStack {
                TextField("Artista, género o enlace de playlist", text: $query).submitLabel(.search).onSubmit { Task { await search() } }.autocorrectionDisabled().focused($explorerFieldFocused)
                Button { Task { await search() } } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44) }.disabled(loading)
            }.padding(.horizontal, 14).frame(minHeight: 48).contentShape(Rectangle()).onTapGesture { explorerFieldFocused = true }
            .modifier(MusixGlass(accent: accent, capsule: true)).rowCanvas()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(queries, id: \.self) { value in
                        Button { Haptics.select(); query = value; Task { await search() } } label: {
                            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                .padding(.horizontal, 14).padding(.vertical, 9).modifier(MusixGlass(accent: accent, capsule: true))
                        }.buttonStyle(MusixPressStyle()).disabled(loading)
                    }
                }
            }.rowCanvas()
            Text("Listas públicas de otros usuarios y artistas en YouTube. No son una selección verificada de YouTube Music ni de Spotify. No se usa una cuenta Google.")
                .font(.caption).foregroundStyle(.secondary).rowCanvas()
            if loading { ForEach(0..<4, id: \.self) { _ in SkeletonRow().rowCanvas() } }
            if let failure { Text(failure).foregroundStyle(.secondary).rowCanvas() }
            ForEach(playlists) { list in
                NavigationLink {
                    PublicPlaylistScreen(library: library, playback: playback, playlist: list, accent: accent)
                } label: {
                    HStack(spacing: 14) {
                        OnlineCover(url: list.artworkURL, image: nil, size: 72, accent: accent)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(list.title).font(.musixSerif(.headline, .semibold)).foregroundStyle(.primary).lineLimit(2)
                            Text(list.owner.isEmpty ? "Creador no disponible" : list.owner).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(list.countLabel).font(.caption2).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 5)
                }.rowCanvas()
            }
            if !loading && playlists.isEmpty && failure == nil { Text("No hay listas reconocidas. Busca otro término o pega el enlace de una lista pública.").font(.callout).foregroundStyle(.secondary).rowCanvas() }
        }.canvas().miniPlayerInset().navigationTitle("Playlists públicas").tint(accent)
            .task { query = initialQuery.isEmpty ? "Éxitos latinos" : initialQuery; await search() }
    }
    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loading, !text.isEmpty else { return }
        loading = true; failure = nil; defer { loading = false }
        do { let found = try await catalog.publicPlaylists(text); guard !Task.isCancelled else { return }; playlists = found }
        catch { if !Task.isCancelled { failure = error.localizedDescription; playlists = [] } }
    }
}
struct PublicPlaylistScreen: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var playback: OnlinePlayback
    let playlist: PublicPlaylist
    let accent: Color
    @State private var tracks: [OnlineTrack] = []
    @State private var continuation: String?
    @State private var loading = false
    @State private var failure: String?
    @State private var didLoad = false
    private let catalog = OnlineCatalog()
    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 14) {
                StreamingHero(artworkURL: playlist.artworkURL ?? tracks.first?.artworkURL, name: playlist.title, title: playlist.title, subtitle: playlist.owner, accent: accent, round: false, canPlay: !tracks.isEmpty) {
                    if let first = tracks.first { library.startOnline(first, list: tracks) }
                }
                Button("Guardar playlist en Biblioteca", systemImage: "plus.circle") {
                    StreamingSavedItems.shared.save(SavedStreamingItem(id: "playlist:" + playlist.id, kind: .playlist, title: playlist.title, artist: playlist.owner, playlist: playlist))
                    library.playlistSaveNotice = "Playlist guardada: " + playlist.title
                }
                Text("\(tracks.count) canciones cargadas").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button { let list = tracks.shuffled(); if let first = list.first { library.startOnline(first, list: list) } } label: { Label("Aleatorio", systemImage: "shuffle") }.buttonStyle(.bordered).tint(accent)
                    Menu("Guardar en lista") {
                        ForEach(library.playlists) { list in
                            Button(list.name) { for track in tracks { library.addOnline(track, to: list.id) } }
                        }
                    }.disabled(library.playlists.isEmpty)
                }.disabled(tracks.isEmpty)
            }.padding(.vertical, 16).rowCanvas()
            Text("Se muestra lo que YouTube devuelve sin cuenta. Puede ocultar vídeos privados, borrados, bloqueados o restringidos. Reproducir usa solo las canciones ya cargadas. Cargar más amplía esta lista, no cambia una cola que ya está sonando.")
                .font(.caption).foregroundStyle(.secondary).rowCanvas()
            ForEach(Array(tracks.enumerated()), id: \.element.id) { pair in
                HStack {
                    Text(String(pair.offset + 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
                    OnlineRow(library: library, playback: playback, track: pair.element, results: tracks, accent: accent)
                }.rowCanvas().contextMenu {
                    Button("Añadir a Canciones") { library.saveOnline(pair.element) }
                    AddToPlaylistMenu(library: library, track: pair.element)
                    Button("Reproducir a continuación", systemImage: "text.line.first.and.arrowtriangle.forward") { library.queueOnline(pair.element, next: true) }
                    Button("Añadir a la cola", systemImage: "text.badge.plus") { library.queueOnline(pair.element, next: false) }
                }
            }
            if loading { ProgressView("Cargando lista…").rowCanvas() }
            if let failure { Text(failure).foregroundStyle(.secondary).rowCanvas(); Button("Reintentar") { Task { await load(more: didLoad) } }.rowCanvas() }
            if continuation != nil && !loading { Button("Cargar más canciones") { Task { await load(more: true) } }.rowCanvas() }
            if didLoad && tracks.isEmpty && !loading && failure == nil { Text("Esta lista no tiene canciones públicas reconocidas. No se puede abrir contenido privado sin permiso.").foregroundStyle(.secondary).rowCanvas() }
        }.canvas().miniPlayerInset().navigationTitle("Playlist").navigationBarTitleDisplayMode(.inline).tint(accent)
            .task { if !didLoad { await load(more: false) } }
    }
    private func load(more: Bool) async {
        guard !loading else { return }
        let token = more ? continuation : nil
        if more && token == nil { return }
        loading = true; failure = nil; defer { loading = false }
        do {
            let page = try await catalog.playlistPage(playlist.id, continuation: token)
            guard !Task.isCancelled else { return }
            var seen = Set((more ? tracks : []).map(\.id))
            tracks = (more ? tracks : []) + page.tracks.filter { seen.insert($0.id).inserted }
            continuation = page.continuation == token ? nil : page.continuation
            didLoad = true
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}
struct ArtistAlbum: Identifiable, Equatable, Codable {
    let id: Int
    let title: String
    let artist: String
    let artworkURL: URL?
    let year: String
    /// iTunes artist id of the album, when the catalog gave one (older saved items do not have it).
    var artistID: Int? = nil
    /// 3.2.3: id de Deezer cuando el álbum viene de la discografía de Deezer; sus canciones se piden
    /// a Deezer, no a iTunes. Optional con default: los álbumes guardados antes decodifican a nil.
    var deezerID: Int? = nil
    /// 3.4 (petición suya: álbumes con YouTube): playlist oficial del álbum en YouTube con su primer
    /// vídeo y parámetros; con esto la lista de canciones sale de YouTube y suena directo.
    var youtubePlaylistID: String? = nil
    var youtubeFirstVideoID: String? = nil
    var youtubeWatchParams: String? = nil
}
struct AlbumSong: Identifiable {
    let id: Int
    let title: String
    let artist: String
    let number: Int
    let disc: Int
}
enum PublicAlbumCatalog {
    private static func request(_ endpoint: String, items: [URLQueryItem]) async throws -> [[String: Any]] {
        var url = URLComponents(string: "https://itunes.apple.com/" + endpoint)!
        url.queryItems = items
        let config = URLSessionConfiguration.ephemeral; config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        let session = URLSession(configuration: config); defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.data(from: url.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let results = object["results"] as? [[String: Any]] else { throw OnlineFailure.message("No se pudo consultar el catálogo de álbumes.") }
        return results
    }
    static func albums(_ name: String) async throws -> [ArtistAlbum] {
        let results = try await request("search", items: [URLQueryItem(name: "term", value: name), URLQueryItem(name: "entity", value: "album"), URLQueryItem(name: "media", value: "music"), URLQueryItem(name: "country", value: "ES"), URLQueryItem(name: "limit", value: "50")])
        var seen = Set<Int>()
        // Homonyms: among exact-name matches keep only the iTunes artist id that owns most of them (ids, not names, decide identity).
        var perArtist: [Int: Int] = [:]
        for item in results {
            guard let artist = item["artistName"] as? String, let aid = item["artistId"] as? Int,
                  ArtistCredit.names(artist).contains(where: { ArtistCredit.key($0) == ArtistCredit.key(name) }) else { continue }
            perArtist[aid, default: 0] += 1
        }
        let mainArtist = perArtist.max(by: { $0.value < $1.value })?.key
        return results.compactMap { item in
            guard let id = item["collectionId"] as? Int, let title = item["collectionName"] as? String, let artist = item["artistName"] as? String,
                  ArtistCredit.names(artist).contains(where: { ArtistCredit.key($0) == ArtistCredit.key(name) }),
                  mainArtist == nil || (item["artistId"] as? Int) == mainArtist, seen.insert(id).inserted else { return nil }
            return ArtistAlbum(id: id, title: title, artist: artist, artworkURL: (item["artworkUrl100"] as? String).flatMap(URL.init(string:)), year: String((item["releaseDate"] as? String ?? "").prefix(4)), artistID: item["artistId"] as? Int)
        }
    }
    static func searchAlbums(_ query: String) async throws -> [ArtistAlbum] {
        let results = try await request("search", items: [URLQueryItem(name: "term", value: query), URLQueryItem(name: "entity", value: "album"), URLQueryItem(name: "media", value: "music"), URLQueryItem(name: "country", value: "ES"), URLQueryItem(name: "limit", value: "30")])
        var seen = Set<Int>()
        return results.compactMap { item in
            guard let id = item["collectionId"] as? Int, let title = item["collectionName"] as? String,
                  let artist = item["artistName"] as? String, seen.insert(id).inserted else { return nil }
            return ArtistAlbum(id: id, title: title, artist: artist, artworkURL: (item["artworkUrl100"] as? String).flatMap(URL.init(string:)), year: String((item["releaseDate"] as? String ?? "").prefix(4)), artistID: item["artistId"] as? Int)
        }
    }
    static func songs(_ id: Int) async throws -> [AlbumSong] {
        let results = try await request("lookup", items: [URLQueryItem(name: "id", value: String(id)), URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "country", value: "ES")])
        return results.compactMap { item in
            guard item["wrapperType"] as? String == "track", let id = item["trackId"] as? Int, let title = item["trackName"] as? String, let artist = item["artistName"] as? String else { return nil }
            return AlbumSong(id: id, title: title, artist: artist, number: item["trackNumber"] as? Int ?? 0, disc: item["discNumber"] as? Int ?? 1)
        }.sorted { ($0.disc, $0.number) < ($1.disc, $1.number) }
    }
    /// 3.2.3: canciones de un álbum de la discografía de Deezer (el id es de Deezer, no de iTunes).
    /// Revisión 2: paginado de verdad (hasta 300). Fallo en la PRIMERA página = error visible;
    /// fallo después = se conserva lo cargado y se declara truncated; tope con página llena también.
    enum TracksState { case complete, limited, partial }
    static func deezerSongs(_ albumID: Int) async throws -> (songs: [AlbumSong], state: TracksState) {
        let config = URLSessionConfiguration.ephemeral; config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        let session = URLSession(configuration: config); defer { session.finishTasksAndInvalidate() }
        var items: [[String: Any]] = []
        var state: TracksState = .complete
        for index in stride(from: 0, to: 300, by: 100) {
            var comps = URLComponents(string: "https://api.deezer.com/album/\(albumID)/tracks")!
            comps.queryItems = [URLQueryItem(name: "limit", value: "100"), URLQueryItem(name: "index", value: String(index))]
            guard let (bytes, response) = try? await session.data(from: comps.url!),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let page = object["data"] as? [[String: Any]] else {
                if items.isEmpty { throw OnlineFailure.message("No se pudo consultar el álbum en Deezer.") }
                state = .partial; break
            }
            if page.isEmpty { break }
            items.append(contentsOf: page)
            if page.count < 100 { break }
            if index == 200 { state = .limited }
        }
        let songs = items.compactMap { item -> AlbumSong? in
            guard let id = item["id"] as? Int, let title = item["title"] as? String else { return nil }
            let artist = (item["artist"] as? [String: Any])?["name"] as? String ?? ""
            return AlbumSong(id: id, title: title, artist: artist, number: item["track_position"] as? Int ?? 0, disc: item["disk_number"] as? Int ?? 1)
        }.sorted { ($0.disc, $0.number) < ($1.disc, $1.number) }
        return (songs, state)
    }
}
struct ArtistAlbumScreen: View {
    @ObservedObject var library: MusicLibrary
    let album: ArtistAlbum
    let accent: Color
    let channel: PublicArtist?
    /// 3.2.8: canal oficial resuelto desde la propia pantalla cuando NADIE lo pasó (álbum abierto
    /// desde Buscar, Inicio, guardados o un enlace: 7 de las 8 entradas pasaban nil). Sin él, el
    /// cliente ANDROID de búsqueda no manda la insignia de «canal oficial de artista» y NINGÚN
    /// vídeo oficial pasaba el control de identidad: todos los álbumes decían «no hay coincidencia
    /// fiable» aunque el vídeo correcto saliera primero (comprobado en vivo con la API real).
    @State private var resolvedChannel: PublicArtist?
    @State private var songs: [AlbumSong] = []
    @State private var loading = false
    @State private var resolving: Int?
    @State private var failure: String?
    @State private var deezerTracksNote: String?
    /// 3.4: pistas directas de YouTube cuando la ficha viene de la pestaña Lanzamientos.
    @State private var ytTracks: [OnlineTrack] = []
    /// A YouTube result with the same title that did not pass the stricter credit check. Only played if the user taps it.
    @State private var alternative: OnlineTrack?
    private let catalog = OnlineCatalog()
    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 14) {
                StreamingHero(artworkURL: album.artworkURL, name: album.title, title: album.title, subtitle: album.artist + (album.year.isEmpty ? "" : " · " + album.year), accent: accent, round: false, canPlay: (!songs.isEmpty || !ytTracks.isEmpty) && resolving == nil) {
                    if let first = ytTracks.first { library.startOnline(first, list: ytTracks) }
                    else if let first = songs.first { Task { await play(first) } }
                }
                Button("Guardar álbum en Biblioteca", systemImage: "plus.circle") {
                    StreamingSavedItems.shared.save(SavedStreamingItem(id: "album:" + String(album.id), kind: .album, title: album.title, artist: album.artist, album: album))
                    library.playlistSaveNotice = "Álbum guardado: " + album.title
                }
                Text(album.youtubePlaylistID != nil
                     ? "Álbum y orden de canciones: lista oficial del álbum en YouTube. El audio es el vídeo oficial de YouTube."
                     : (album.deezerID == nil
                        ? "Álbum y orden de canciones: catálogo iTunes España. El audio es una coincidencia aproximada en YouTube, no el audio de Apple Music."
                        : "Álbum y orden de canciones: Deezer. El audio es una coincidencia aproximada en YouTube, no el audio de Deezer.")).font(.caption).foregroundStyle(.secondary)
                if let deezerTracksNote { Text(deezerTracksNote).font(.caption2).foregroundStyle(.secondary) }
            }.padding(.vertical, 16).rowCanvas()
            if loading { ProgressView("Cargando álbum…").rowCanvas() }
            if let failure { Text(failure).foregroundStyle(.secondary).rowCanvas() }
            if let alt = alternative {
                Button { library.startOnline(alt, list: [alt]); alternative = nil } label: {
                    Label("Reproducir alternativa de YouTube (aproximada): " + alt.title + " · " + alt.artist, systemImage: "play.circle").font(.footnote)
                }.rowCanvas()
            }
            ForEach(Array(ytTracks.enumerated()), id: \.element.id) { index, track in
                Button { library.startOnline(track, list: ytTracks) } label: {
                    HStack(spacing: 14) {
                        Text(String(index + 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 4) { Text(track.title).foregroundStyle(.primary); Text(track.artist).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Image(systemName: "play.circle").foregroundStyle(accent)
                    }.padding(.vertical, 6)
                }.rowCanvas()
            }
            ForEach(songs) { song in
                Button { Task { await play(song) } } label: {
                    HStack(spacing: 14) {
                        Text(String(song.number)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 4) { Text(song.title).foregroundStyle(.primary); Text(song.artist).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if resolving == song.id { ProgressView() } else { Image(systemName: "play.circle").foregroundStyle(accent) }
                    }.padding(.vertical, 6)
                }.disabled(resolving != nil).rowCanvas()
            }
        }.canvas().miniPlayerInset().navigationTitle("Álbum").navigationBarTitleDisplayMode(.inline).tint(accent)
            .task {
                guard songs.isEmpty else { return }; loading = true
                defer { loading = false }
                if album.youtubePlaylistID != nil {
                    // 3.4: la ficha ya es la lista oficial de YouTube; las pistas llegan directas.
                    do { ytTracks = try await catalog.youtubeAlbumTracks(album) } catch { failure = error.localizedDescription }
                } else if let deezerID = album.deezerID {
                    do {
                        let result = try await PublicAlbumCatalog.deezerSongs(deezerID)
                        songs = result.songs
                        switch result.state {
                        case .complete: deezerTracksNote = nil
                        case .limited: deezerTracksNote = "Listado limitado a las primeras 300 canciones por paginación."
                        case .partial: deezerTracksNote = "No se pudo cargar la lista completa; se muestran " + String(result.songs.count) + " canciones."
                        }
                    } catch { failure = error.localizedDescription }
                } else {
                    do { songs = try await PublicAlbumCatalog.songs(album.id) } catch { failure = error.localizedDescription }
                }
                // 3.2.8: canal del artista resuelto en cuanto se abre el álbum (ver nota en resolvedChannel).
                if channel == nil, resolvedChannel == nil { resolvedChannel = try? await catalog.artistChannel(album.artist) }
                // 3.2 final: resuelve y calienta la primera canción en segundo plano, así el toque
                // en «Reproducir» del álbum empieza antes.
                if let first = ytTracks.first { Task { await catalog.prefetch(first) } }
                else if let first = songs.first {
                    Task {
                        if let found = try? await catalog.search(first.artist + " " + first.title + " audio", source: .youtube),
                           let track = found.first { await catalog.prefetch(track) }
                    }
                }
            }
    }
    private func play(_ song: AlbumSong) async {
        guard resolving == nil else { return }; resolving = song.id; failure = nil; alternative = nil
        defer { resolving = nil }
        do {
            // 3.2.8: si el canal aún no estaba (apertura directa y toque rápido), se resuelve aquí;
            // es la pieza que permite reconocer el vídeo del canal oficial del artista.
            if channel == nil, resolvedChannel == nil { resolvedChannel = try? await catalog.artistChannel(album.artist) }
            let verifiedChannel = channel ?? resolvedChannel
            let found = try await catalog.search(song.artist + " " + song.title + " audio", source: .youtube)
            let titleKey = ArtistCredit.key(SongLookup.clean(song.title))
            // 3.2.4: el título admite la decoración típica del vídeo oficial («Artista - Título | Álbum»);
            // la identidad la decide el crédito/canal como antes (comprobado en vivo: el audio oficial de
            // «Tití Me Preguntó» se titula «Bad Bunny - Tití Me Preguntó (360° Visualizer) | Un Verano Sin Ti»).
            let albumArtistKey = ArtistCredit.key(album.artist)
            let hit = found.first { track in
                let cleaned = ArtistCredit.key(SongLookup.clean(track.title))
                return OnlineArtistScreen.originalCandidate(track, name: album.artist, channel: verifiedChannel) && SongLookup.titleMatches(cleaned, titleKey: titleKey, artistKey: albumArtistKey) && SongLookup.versionCompatible(soughtRaw: song.title, candidateRaw: track.title)
            }
            // Second choice: same title and the credit names the album artist, not a video, cover or karaoke.
            let fallback = hit == nil ? found.first { track in
                let cleaned = ArtistCredit.key(SongLookup.clean(track.title))
                return SongLookup.titleMatches(cleaned, titleKey: titleKey, artistKey: albumArtistKey) && OnlineArtistScreen.lenientCandidate(track, name: album.artist) && SongLookup.versionCompatible(soughtRaw: song.title, candidateRaw: track.title)
            } : nil
            guard let chosen = hit else {
                failure = "No hay una coincidencia fiable en YouTube para «" + song.title + "». No se reproduce nada por tu cuenta."
                alternative = fallback
                return
            }
            guard !Task.isCancelled else { return }
            library.startOnline(chosen, list: [chosen])
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}
/// Channel badge/ID and Topic credit are signals, not an audio-rights proof.
struct OnlineArtistScreen: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var playback: OnlinePlayback
    /// 3.2 beta 5: si el artista está en tu biblioteca, su retrato verificado manda sobre la foto del
    /// catálogo (que para un homónimo podría ser la cara del artista famoso).
    @ObservedObject private var photoStore = ArtistPhotoStore.shared
    let name: String
    let accent: Color
    @State private var tracks: [OnlineTrack] = []
    @State private var channel: PublicArtist?
    @State private var albums: [ArtistAlbum] = []
    @State private var albumFailure: String?
    @State private var artistPlaylists: [PublicPlaylist] = []
    @State private var moreTracks: [OnlineTrack] = []
    @State private var catalogPhoto: URL?
    @State private var loading = false
    @State private var failure: String?
    // 3.2.3: catálogo Deezer (top real, cifras, biografía) y resolución bajo demanda de esas canciones.
    @State private var fans: Int?
    @State private var albumCount: Int?
    @State private var bio: String?
    @State private var bioExpanded = false
    @State private var albumsNote: String?
    private let catalog = OnlineCatalog()
    static func cleanCredit(_ value: String) -> String {
        value.replacingOccurrences(of: #"(?i)\s*-\s*topic$"#, with: "", options: .regularExpression)
    }
    static func originalCandidate(_ track: OnlineTrack, name: String, channel: PublicArtist?) -> Bool {
        let forbidden = #"(?i)\b(cover|karaoke|sped\s*up|slowed|nightcore|reaction|reacción|tutorial)\b"#
        guard track.title.range(of: forbidden, options: .regularExpression) == nil else { return false }
        if let channel, channel.official, track.channelID == channel.id { return true }
        let sameCredit = ArtistCredit.key(cleanCredit(track.artist)) == ArtistCredit.key(name)
        return sameCredit && (track.artist.lowercased().hasSuffix(" - topic") || track.officialArtist == true)
    }
    /// Looser match used for the "more songs" list: the credit names the artist and the title is not a cover or remix of someone else.
    static func lenientCandidate(_ track: OnlineTrack, name: String) -> Bool {
        let forbidden = #"(?i)\b(cover|karaoke|sped\s*up|slowed|nightcore|reaction|reacción|tutorial|tribute|homenaje)\b"#
        guard track.title.range(of: forbidden, options: .regularExpression) == nil else { return false }
        let credit = ArtistCredit.names(cleanCredit(track.artist)).map { ArtistCredit.key($0) }
        return credit.contains(ArtistCredit.key(name)) && !track.looksLikeVideo
    }
    @State private var showAllSongs = false
    private var allSongs: [OnlineTrack] { tracks + moreTracks }
    private func rowMenu(_ track: OnlineTrack) -> some View {
        Group {
            Button("Añadir a Canciones") { library.saveOnline(track) }
            AddToPlaylistMenu(library: library, track: track)
            Button("Reproducir a continuación", systemImage: "text.line.first.and.arrowtriangle.forward") { library.queueOnline(track, next: true) }
            Button("Añadir a la cola", systemImage: "text.badge.plus") { library.queueOnline(track, next: false) }
        }
    }
    /// 3.2 beta 3: artist page in the usual music-app order: photo and name, play buttons, popular songs, albums, playlists.
    /// The data and the matching rules are the same as before (official/"- Topic" credits first, then exact credit matches);
    /// the long explanatory captions are now one source line at the bottom.
    var body: some View {
        List {
            VStack(spacing: 14) {
                // Never replace an unavailable channel portrait with a song thumbnail.
                // Revisión 3.2.4: la foto solo viene del canal de YouTube si tiene la INSIGNIA de
                // oficial; un canal encontrado solo por nombre puede ser de fans y su foto, de otra
                // persona. Sin insignia se usa la foto del catálogo (Deezer), de procedencia clara.
                ArtistAvatar(name: name, url: (channel?.official == true ? channel?.artworkURL : nil) ?? catalogPhoto, size: 190, accent: accent)
                    .shadow(color: .black.opacity(0.4), radius: 14, y: 8)
                Text(name).font(.musixSerif(.largeTitle, .bold)).multilineTextAlignment(.center).lineLimit(3)
                if channel?.official == true { Label("Canal verificado en YouTube", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(accent) }
                HStack(spacing: 10) {
                    Button { Haptics.tap(); let list = allSongs; if let first = list.first { library.startOnline(first, list: list) } } label: {
                        Label("Reproducir", systemImage: "play.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.black)
                            .frame(maxWidth: .infinity).padding(.vertical, 12).background(accent, in: Capsule())
                    }.buttonStyle(.borderless)
                    Button { Haptics.tap(); let list = allSongs.shuffled(); if let first = list.first { library.startOnline(first, list: list) } } label: {
                        Label("Aleatorio", systemImage: "shuffle").font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 12).background(Color(white: 0.2), in: Capsule())
                    }.buttonStyle(.borderless)
                    Button { Haptics.tap()
                        StreamingSavedItems.shared.save(SavedStreamingItem(id: "artist:" + ArtistCredit.key(name), kind: .artist, title: name, artist: name))
                        library.playlistSaveNotice = "Artista guardado: " + name
                    } label: {
                        Image(systemName: "plus").font(.subheadline.weight(.semibold))
                            .frame(width: 46, height: 42).background(Color(white: 0.2), in: Capsule())
                    }.buttonStyle(.borderless).accessibilityLabel("Guardar artista en Biblioteca")
                }.disabled(allSongs.isEmpty)
            }.frame(maxWidth: .infinity).padding(.vertical, 12).rowCanvas().listRowSeparator(.hidden)
            if loading && allSongs.isEmpty { ForEach(0..<5, id: \.self) { _ in SkeletonRow().rowCanvas() } }
            if let failure { Text(failure).foregroundStyle(.secondary).rowCanvas(); Button("Reintentar") { Task { await load() } }.rowCanvas() }
            if !allSongs.isEmpty {
                Section {
                    ForEach(Array(allSongs.prefix(showAllSongs ? 25 : 5).enumerated()), id: \.element.id) { pair in
                        HStack(spacing: 10) {
                            Text(String(pair.offset + 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
                            OnlineRow(library: library, playback: playback, track: pair.element, results: allSongs, accent: accent)
                        }.rowCanvas().contextMenu { rowMenu(pair.element) }
                    }
                    if allSongs.count > 5 {
                        Button(showAllSongs ? "Ver menos" : "Ver más") { Haptics.select(); withAnimation { showAllSongs.toggle() } }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(accent).rowCanvas()
                    }
                } header: { Text("Canciones populares").font(.musixSerif(.title3, .bold)).textCase(nil) }
            } else if !loading && failure == nil {
                Text("No se reconocieron canciones de este artista. Pulsa Reintentar o busca el nombre en Buscar.").foregroundStyle(.secondary).rowCanvas()
                Button("Reintentar") { Task { await load() } }.rowCanvas()
            }
            if !albums.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(albums) { album in
                                NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: channel) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        OnlineCover(url: album.artworkURL, image: nil, size: 150, accent: accent)
                                        Text(album.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                                        Text((album.year.isEmpty ? "" : album.year + " · ") + (album.deezerID == nil ? "iTunes" : "Deezer")).font(.caption).foregroundStyle(.secondary)
                                    }.frame(width: 150, alignment: .leading)
                                }.buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
                    if let albumsNote {
                        Text(albumsNote).font(.caption2).foregroundStyle(.secondary).rowCanvas()
                    }
                } header: { Text("Álbumes").font(.musixSerif(.title3, .bold)).textCase(nil) }
            } else if !loading, let albumFailure { Text(albumFailure).font(.caption).foregroundStyle(.secondary).rowCanvas() }
            else if let albumsNote { Text(albumsNote).font(.caption2).foregroundStyle(.secondary).rowCanvas() }
            if !artistPlaylists.isEmpty {
                Section {
                    ForEach(artistPlaylists) { list in
                        NavigationLink { PublicPlaylistScreen(library: library, playback: playback, playlist: list, accent: accent) } label: { Text(list.title).foregroundStyle(.primary) }.rowCanvas()
                    }
                } header: { Text("Playlists").font(.musixSerif(.title3, .bold)).textCase(nil) }
            }
            // 3.2.3: apartado de información (cifras Deezer + biografía Wikipedia), solo cuando la
            // asociación con el artista está verificada o no es ambigua (ver catalogInfo).
            if fans != nil || albumCount != nil || bio != nil {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        if fans != nil || albumCount != nil {
                            HStack(spacing: 28) {
                                if let fans {
                                    VStack(spacing: 2) {
                                        Text(Self.compactCount(fans)).font(.headline)
                                        Text("fans en Deezer").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                if let albumCount {
                                    VStack(spacing: 2) {
                                        Text(String(albumCount)).font(.headline)
                                        Text("álbumes en Deezer").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if let bio {
                            Text(bio).font(.footnote).foregroundStyle(.secondary).lineLimit(bioExpanded ? nil : 5)
                            Button(bioExpanded ? L("Ver menos") : L("Leer más")) { Haptics.select(); withAnimation { bioExpanded.toggle() } }
                                .font(.caption.weight(.semibold)).foregroundStyle(accent)
                        }
                    }.rowCanvas()
                    Text(bio != nil ? "Cifras: Deezer · Texto: Wikipedia." : "Cifras: Deezer.").font(.caption2).foregroundStyle(.secondary).rowCanvas()
                } header: { Text("Información").font(.musixSerif(.title3, .bold)).textCase(nil) }
            }
            Text("Canciones: YouTube. Álbumes: iTunes y Deezer. Foto: " + (channel?.official == true && channel?.artworkURL != nil ? "canal oficial de YouTube." : (catalogPhoto != nil || photoStore.images[ArtistCredit.key(name)] != nil ? "Deezer." : "no disponible.")))
                .font(.caption2).foregroundStyle(.secondary).rowCanvas().listRowSeparator(.hidden)
        }.canvas().miniPlayerInset().navigationTitle(name).navigationBarTitleDisplayMode(.inline).tint(accent)
            .task { await load() }
    }
    private static func compactCount(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.1f", Double(value) / 1_000_000).replacingOccurrences(of: ".0", with: "").replacingOccurrences(of: ".", with: ",") + " M" }
        if value >= 1_000 { return String(value / 1_000) + " mil" }
        return String(value)
    }
    private func load() async {
        guard !loading else { return }; loading = true; failure = nil; albumFailure = nil
        defer { loading = false }
        // 3.2 beta 5: la foto del catálogo (el homónimo exacto con más fans) solo se pide cuando el
        // artista NO está en tu biblioteca; si está, la identidad la prueba ArtistPhotoStore contra
        // tus canciones y su retrato verificado manda en la cabecera vía ArtistAvatar.
        let wanted = ArtistCredit.key(name)
        let inLibrary = library.songs.contains { ArtistCredit.names($0.displayArtist).contains { ArtistCredit.key($0) == wanted } }
        if inLibrary { _ = ArtistPhotoStore.shared.image(forArtist: name, songs: library.songs) }
        let photoTask: Task<URL?, Never>? = inLibrary ? nil : Task { await ArtistDirectory.shared.bestPhoto(name) }
        channel = try? await catalog.artistChannel(name)
        // Up to three searches until there are enough originals; one failing search does not hide the others.
        var all: [OnlineTrack] = []
        var lastError: Error?
        var seen = Set<String>()
        var strict: [OnlineTrack] = []
        for query in [name + " official audio", name + " topic", name + " canciones"] {
            if Task.isCancelled { return }
            do {
                let found = try await catalog.search(query, source: .youtube)
                all.append(contentsOf: found.filter { seen.insert($0.id).inserted })
                strict = all.filter { Self.originalCandidate($0, name: name, channel: channel) }
                if strict.count >= 8 { break }
            } catch { try? Task.checkCancellation(); lastError = error }
        }
        if Task.isCancelled { return }
        tracks = strict
        let strictIDs = Set(strict.map { $0.id })
        moreTracks = all.filter { !strictIDs.contains($0.id) && Self.lenientCandidate($0, name: name) }
        // 3.2 final: calienta el audio de las tres primeras populares para que el primer toque
        // suene antes. Va en una tarea aparte: no bloquea la carga de la página.
        let warm = Array(strict.prefix(3))
        Task { for track in warm { await catalog.prefetch(track) } }
        if all.isEmpty, let lastError { failure = lastError.localizedDescription }
        catalogPhoto = nil
        if let photoTask { catalogPhoto = await photoTask.value }
        // 3.4 (petición suya, ratificada): en la ficha del artista los álbumes son SOLO los
        // lanzamientos del canal oficial de YouTube. iTunes/Deezer ya no listan álbumes aquí;
        // sus datos solo alimentan el vínculo de identidad y la información (seguidores, bio).
        let itunesTitles: Set<String> = ((try? await PublicAlbumCatalog.albums(name)) ?? []).map { ArtistCredit.key($0.title) }.reduce(into: Set<String>()) { $0.insert($1) }
        // 3.2.3: catálogo Deezer solo cuando hay vínculo contrastable con ESTE artista (top del
        // candidato que coincide con tu biblioteca o con los álbumes iTunes de esta página);
        // si no hay vínculo o es ambiguo, se omite sin inventar.
        let artistSongs = library.songs.filter { song in ArtistCredit.names(song.displayArtist).contains { ArtistCredit.key($0) == wanted } }
        let libraryTitles = Set(artistSongs.map { ArtistDirectory.titleKey($0.displayTitle) })
        let libraryAlbums = Set(artistSongs.compactMap { $0.album }.map { ArtistCredit.key($0) })
        // 3.4: iTunes solo aporta TÍTULOS al vínculo de identidad del bloque de información
        // (seguidores y bio); sus fichas ya no se muestran como álbumes.
        let catalogAlbumTitles = itunesTitles
        if let info = await ArtistDirectory.shared.catalogInfo(name, libraryTitles: inLibrary ? libraryTitles : [], libraryAlbums: inLibrary ? libraryAlbums : [], catalogAlbumTitles: catalogAlbumTitles) {
            fans = info.fans
            albumCount = info.albumCount
            bio = await ArtistInfoSource.wikipediaSummary(name, deezerID: info.deezerID, evidence: info.evidenceTitles.union(info.evidenceAlbums))
        }
        // 3.4 (petición suya, ratificada): los álbumes de la ficha son SOLO los lanzamientos del
        // canal oficial de YouTube — cada ficha es la playlist oficial del álbum y suena sin
        // comparar títulos. Si el canal no tiene pestaña «Lanzamientos», se dice sin inventar
        // álbumes de otro catálogo.
        albumFailure = nil
        if let channel, channel.official, let releases = try? await catalog.artistReleases(channel), !releases.isEmpty {
            albums = releases
            albumsNote = "Álbumes: YouTube (pestaña Lanzamientos del canal oficial). Cada álbum suena desde su lista oficial de YouTube."
        } else {
            albums = []
            albumsNote = "Este artista no tiene lanzamientos en su canal de YouTube. Puedes buscar sus álbumes y canciones en Buscar."
        }
        if let channel, channel.official {
            let lists = (try? await catalog.publicPlaylists(name + " álbum")) ?? []
            artistPlaylists = lists.filter { $0.ownerChannelID == channel.id }
        }
    }
}

struct OnlineCover: View {
    let url: URL?
    let image: UIImage?
    let size: CGFloat
    let accent: Color
    var loading = false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                if let image = phase.image { image.resizable().scaledToFill().transition(.opacity) }
                else { Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity).background(accent.opacity(0.12)) }
            } }
        }.frame(width: size, height: size)
        .overlay {
            if loading { ZStack { Color.black.opacity(0.5); ProgressView().tint(.white) } }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
    }
}

func onlineTime(_ value: Double) -> String {
    let seconds = Int(max(0, value.isFinite ? value : 0)); return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

struct OnlineRow: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var playback: OnlinePlayback
    let track: OnlineTrack
    let results: [OnlineTrack]
    let accent: Color
    private var isCurrent: Bool { playback.track?.id == track.id && playback.track?.source == track.source }
    var body: some View {
        HStack(spacing: 8) {
            Button { Haptics.tap(); library.startOnline(track, list: results) } label: {
                HStack(spacing: 12) {
                    OnlineCover(url: track.artworkURL, image: isCurrent ? playback.cover : nil, size: 52, accent: accent, loading: isCurrent && playback.loading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                        Text(track.artist + (track.seconds.map { " · " + onlineTime($0) } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if isCurrent && playback.loading {
                            Text(playback.status.isEmpty ? L("Cargando…") : playback.status).font(.caption2).foregroundStyle(accent)
                        }
                    }
                    Spacer(minLength: 0)
                    if isCurrent && !playback.loading { Image(systemName: playback.isPlaying ? "waveform" : "pause.fill").foregroundStyle(accent) }
                }.contentShape(Rectangle())
            }.buttonStyle(MusixPressStyle())
            Menu { StreamingTrackActions(library: library, track: track) } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.secondary).frame(width: 36, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(L("Más opciones de la canción"))
        }.padding(.vertical, 4)
            .contextMenu { StreamingTrackActions(library: library, track: track) }
    }
}

struct AddToPlaylistMenu: View {
    @ObservedObject var library: MusicLibrary
    let track: OnlineTrack
    var body: some View {
        Menu {
            if library.playlists.isEmpty { Text("Crea una playlist en Listas primero") }
            ForEach(library.playlists) { list in
                Button(list.name) { Haptics.tap(); library.addOnline(track, to: list.id) }
            }
        } label: { Label("Añadir a playlist", systemImage: "text.badge.plus") }
    }
}

struct DownloadButton: View {
    @ObservedObject var library: MusicLibrary
    let track: OnlineTrack
    let accent: Color
    var size: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let key = MusicLibrary.downloadKey(track)
        Group {
        if library.isDownloaded(track) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(accent).frame(width: size, height: size).accessibilityLabel("Descargada").transition(.scale.combined(with: .opacity))
        } else if let value = library.downloadProgress[key] {
            Button { library.cancelDownload(track) } label: {
                ZStack {
                    if value < 0.01 { ProgressView().tint(accent) } else { ProgressView(value: value).progressViewStyle(.circular).tint(accent) }
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                }.frame(width: size, height: size)
            }.buttonStyle(MusixPressStyle()).accessibilityLabel("Cancelar descarga")
        } else {
            Button { library.downloadOnline(track) } label: {
                Image(systemName: "arrow.down.circle").font(.title2).foregroundStyle(accent).frame(width: size, height: size)
            }.buttonStyle(MusixPressStyle()).accessibilityLabel("Descargar")
        }
        }.animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.6), value: library.isDownloaded(track))
    }
}

struct OnlineProgressRow: View {
    let playback: OnlinePlayback
    @ObservedObject var clock: PlaybackClock
    @State private var scrub = 0.0
    @State private var editing = false
    @State private var shown = 0.0
    // Fix 4: mismo diseno, movimiento continuo (misma tecnica que la barra del reproductor: 2 reevaluaciones por
    // segundo y el sistema interpola el dibujo entre medias). La busqueda sigue ocurriendo una sola vez, al soltar.
    private let step = 0.5
    var body: some View {
        TimelineView(.animation(minimumInterval: step, paused: !playback.isPlaying && !editing)) { context in
            let now = clock.live(at: context.date, playing: playback.isPlaying)
            VStack(spacing: 4) {
                Slider(value: Binding(get: { editing ? scrub : shown }, set: { scrub = $0; editing = true }), in: 0...max(0.01, clock.duration), onEditingChanged: { active in
                    PanelDrag.blocked = active
                    if active {
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { scrub = clock.live(at: Date(), playing: playback.isPlaying) }
                        editing = true
                    } else {
                        editing = false
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { shown = scrub }
                        playback.seek(scrub)
                    }
                }).disabled(clock.duration <= 0)
                HStack(spacing: 12) {
                    Text(onlineTime(now)); Spacer(); Text(onlineTime(clock.duration))
                }.font(.caption).foregroundStyle(.secondary)
            }
            .onAppear { snap(to: now) }
            .onChange(of: context.date) { _, _ in retarget(from: now) }
            .onChange(of: playback.isPlaying) { _, isPlaying in if !isPlaying { snap(to: clock.live(at: Date(), playing: false)) } }
        }
    }
    private func retarget(from now: Double) {
        guard !editing else { return }
        guard playback.isPlaying else { snap(to: now); return }
        let limit = clock.duration > 0 ? clock.duration : now + step
        withAnimation(.linear(duration: step)) { shown = min(limit, now + step) }
    }
    private func snap(to value: Double) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { shown = value }
    }
}
struct OnlineNowCard: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var playback: OnlinePlayback
    let track: OnlineTrack
    let accent: Color
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                OnlineCover(url: track.artworkURL, image: playback.cover, size: 48, accent: accent, loading: playback.loading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.subheadline.bold()).lineLimit(1)
                    if playback.loading {
                        Text(playback.status.isEmpty ? L("Cargando…") : playback.status).font(.caption).foregroundStyle(accent).lineLimit(1)
                    } else {
                        Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Button { playback.previous() } label: { Image(systemName: "backward.end.fill").frame(width: 40, height: 44) }
                Button { playback.toggle() } label: {
                    Group {
                        if playback.loading { ProgressView() } else { Image(systemName: playback.wantsPlaying ? "pause.fill" : "play.fill") }
                    }.frame(width: 40, height: 44)
                }.disabled(playback.loading)
                Button { playback.next() } label: { Image(systemName: "forward.end.fill").frame(width: 40, height: 44) }
            }.buttonStyle(MusixPressStyle())
            if playback.loading {
                ProgressView().progressViewStyle(.linear).tint(accent)
            } else {
                OnlineProgressRow(playback: playback, clock: playback.clock)
            }
            HStack(spacing: 10) {
                DownloadButton(library: library, track: track, accent: accent, size: 34)
                Button("Guardar") { library.saveOnline(track) }
                Spacer()
                Button("Volver a música local") { library.leaveOnline() }
            }.font(.caption)
            if let error = playback.error { Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
        }
        .padding(14).modifier(MusixGlass(accent: accent)).padding(.horizontal, 12).padding(.bottom, 8)
        .animation(.easeInOut(duration: 0.2), value: playback.loading)
    }
}

// Saves the audio of an online track as a normal file. Anonymous plain HTTPS ranges, no login, no server.
final class OnlineDownloader: @unchecked Sendable {
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = 900
        session = URLSession(configuration: config)
    }
    deinit { session.invalidateAndCancel() }
    private static let agent = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private func fail(_ text: String) -> Error { OnlineFailure.message(text) }
    /// Returns the file extension ("m4a" or "mp3") of the file written to `destination`.
    func download(_ track: OnlineTrack, from url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        if track.source == .youtube {
            var offset: Int64 = 0
            var total: Int64 = 0
            repeat {
                try Task.checkCancellation()
                let end = offset + 1_048_575
                var request = URLRequest(url: url)
                request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                request.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
                let (bytes, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let range = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") ?? ""
                let fields = range.replacingOccurrences(of: "bytes ", with: "").split(separator: "/")
                let bounds = fields.first?.split(separator: "-") ?? []
                guard code == 206, fields.count == 2, bounds.count == 2,
                      let receivedStart = Int64(bounds[0]), receivedStart == offset,
                      let receivedEnd = Int64(bounds[1]),
                      let size = Int64(fields[1]), size > 0, !bytes.isEmpty,
                      Int64(bytes.count) == receivedEnd - receivedStart + 1 else {
                    throw fail("DESCARGA/YT: HTTP " + String(code) + " en el byte " + String(offset) + (offset > 0 ? " (acceso parcial: YouTube cortó el audio)" : " (YouTube rechazó la descarga)"))
                }
                total = size
                try handle.write(contentsOf: bytes)
                offset += Int64(bytes.count)
                progress(min(1, Double(offset) / Double(total)))
            } while offset < total
            return "m4a"
        }
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw fail("DESCARGA/AUDIUS: HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.hasPrefix("audio/") || type.hasPrefix("application/octet-stream") else {
            throw fail("DESCARGA/AUDIUS: tipo inesperado " + type)
        }
        let expected = response.expectedContentLength
        var buffer = Data(); var written: Int64 = 0
        for try await byte in stream {
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer); written += Int64(buffer.count); buffer.removeAll(keepingCapacity: true)
                if expected > 0 { progress(min(1, Double(written) / Double(expected))) }
            }
        }
        if !buffer.isEmpty { try handle.write(contentsOf: buffer); written += Int64(buffer.count) }
        guard written > 0 else { throw fail("DESCARGA/AUDIUS: respuesta vacía") }
        progress(1)
        return type.contains("mp4") || type.contains("aac") || type.contains("m4a") ? "m4a" : "mp3"
    }
}

/// Opt-in shared discovery. Local saved music remains authoritative and is never replaced.
@MainActor final class IntegratedStreamingCatalog: ObservableObject {
    static let shared = IntegratedStreamingCatalog()
    struct Snapshot: Codable {
        var tracks: [OnlineTrack] = []
        var artists: [CatalogArtist] = []
        var albums: [ArtistAlbum] = []
        var playlists: [PublicPlaylist] = []
    }
    @Published private(set) var snapshot = Snapshot()
    var tracks: [OnlineTrack] { snapshot.tracks }
    var artists: [CatalogArtist] { snapshot.artists }
    var albums: [ArtistAlbum] { snapshot.albums }
    var playlists: [PublicPlaylist] { snapshot.playlists }
    @Published private(set) var loading = false
    @Published private(set) var failure: String?
    /// 3.2 beta: the last finished discovery is kept on disk (Caches, rebuildable) and shown at once on the next launch
    /// while the fresh one loads, instead of starting from empty sections every time.
    private static var cacheURL: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("streaming-home.json") }
    /// 3.2 beta 2: the file is read and decoded off the main thread (it used to block it while Inicio was opening).
    private func restoreCachedSnapshot() async {
        guard snapshot.tracks.isEmpty, snapshot.albums.isEmpty else { return }
        let url = Self.cacheURL
        let cached: Snapshot? = await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Snapshot.self, from: data)
        }.value
        guard let cached, snapshot.tracks.isEmpty, snapshot.albums.isEmpty else { return }
        snapshot = cached
    }
    private func saveCachedSnapshot() {
        let current = snapshot
        guard !current.tracks.isEmpty || !current.albums.isEmpty else { return }
        let url = Self.cacheURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(current) { try? data.write(to: url, options: .atomic) }
        }
    }
    private var loadedKey = ""
    private var activeGeneration: UUID?
    private var discoveryTask: Task<Void, Never>?
    private var discoveryKey = ""
    private var prefetchTask: Task<Void, Never>?
    private var prefetchKey = ""
    func cancelDiscovery() {
        activeGeneration = nil
        discoveryTask?.cancel(); discoveryTask = nil; discoveryKey = ""
        prefetchTask?.cancel(); prefetchTask = nil; prefetchKey = ""
        loading = false
    }
    private func prefetch(_ tracks: [OnlineTrack], key: String) {
        guard prefetchKey != key else { return }
        prefetchTask?.cancel(); prefetchKey = key
        // 3.2 beta 2: the first four songs of Inicio are resolved ahead (two at a time), so tapping one skips the lookup step.
        let likely = Array(tracks.prefix(4))
        prefetchTask = Task {
            var next = 0
            while next < likely.count {
                guard !Task.isCancelled else { return }
                let pair = Array(likely[next..<min(next + 2, likely.count)]); next += 2
                await withTaskGroup(of: Void.self) { group in
                    for track in pair { group.addTask { await OnlineCatalog.shared.prefetch(track) } }
                }
            }
        }
    }
    func load(seeds: [String]) async {
        let key = seeds.joined(separator: "|")
        guard !Task.isCancelled else { return }
        if let running = discoveryTask, discoveryKey == key { await running.value; return }
        if loadedKey == key { prefetch(tracks, key: key); return }
        cancelDiscovery()
        await restoreCachedSnapshot()
        guard !Task.isCancelled else { return }
        // A partial replacement must never be mistaken for the previous completed feed.
        loadedKey = ""
        let generation = UUID(); activeGeneration = generation; discoveryKey = key
        loading = true; failure = nil
        let task = Task { await self.performLoad(seeds: seeds, key: key, generation: generation) }
        discoveryTask = task
        await task.value
        // 3.2 beta 3: an Inicio feed that came back empty (a failed lookup) is tried once more after a short wait,
        // instead of staying empty until the next launch.
        if !Task.isCancelled, loadedKey != key, snapshot.tracks.isEmpty, !autoRetriedKeys.contains(key) {
            autoRetriedKeys.insert(key)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { await load(seeds: seeds) }
        }
    }
    private var autoRetriedKeys = Set<String>()
    private nonisolated static func fetchSeed(_ name: String) async -> (tracks: [OnlineTrack], artists: [CatalogArtist], albums: [ArtistAlbum], error: String?) {
        async let people = ArtistDirectory.shared.search(name, limit: 2)
        async let records = PublicAlbumCatalog.albums(name)
        var tracks: [OnlineTrack] = []
        var message: String?
        do { tracks = try await OnlineCatalog.shared.search(name + " canciones", source: .youtube) } catch { message = error.localizedDescription }
        let artistList = await people
        let albumList = (try? await records) ?? []
        return (tracks, artistList, albumList, message)
    }
    private func performLoad(seeds: [String], key: String, generation: UUID) async {
        defer {
            if activeGeneration == generation {
                loading = false; activeGeneration = nil; discoveryTask = nil; discoveryKey = ""
            }
        }
        // 3.2 beta: before, every seed ran three network calls one after another (up to 18 in a row) and the sections filled in
        // slowly. Now the seeds run at the same time (each seed's three calls too); results are merged in SEED ORDER, so the
        // feed is the same as before, only it arrives sooner. The screen updates each time a seed finishes.
        typealias SeedResult = (tracks: [OnlineTrack], artists: [CatalogArtist], albums: [ArtistAlbum], error: String?)
        let names = Array(seeds.prefix(6))
        var results: [Int: SeedResult] = [:]
        func merged() -> Snapshot {
            var tracks: [OnlineTrack] = []; var artists: [CatalogArtist] = []; var albums: [ArtistAlbum] = []
            var trackIDs = Set<String>(); var artistIDs = Set<String>(); var albumIDs = Set<Int>()
            for index in names.indices {
                guard let result = results[index] else { continue }
                for track in result.tracks.prefix(10) where trackIDs.insert(track.id).inserted { tracks.append(track) }
                for artist in result.artists where artistIDs.insert(artist.id).inserted { artists.append(artist) }
                for album in result.albums.prefix(4) where albumIDs.insert(album.id).inserted { albums.append(album) }
            }
            return Snapshot(tracks: tracks, artists: artists, albums: albums, playlists: playlists)
        }
        await withTaskGroup(of: (Int, SeedResult).self) { group in
            // At most 2 seeds in flight (6 upstream calls at a time, never 18): when one finishes the next starts.
            var next = 0
            while next < min(2, names.count) {
                let name = names[next]; let index = next; next += 1
                group.addTask { (index, await Self.fetchSeed(name)) }
            }
            while let finished = await group.next() {
                guard !Task.isCancelled, activeGeneration == generation else { group.cancelAll(); return }
                results[finished.0] = finished.1
                if let message = finished.1.error { failure = message }
                if next < names.count {
                    let name = names[next]; let index = next; next += 1
                    group.addTask { (index, await Self.fetchSeed(name)) }
                }
            }
        }
        guard !Task.isCancelled, activeGeneration == generation else { return }
        // 3.2 beta 2: one publish for tracks/artists/albums (it was one per seed, and each one redraws Inicio).
        let seedSnapshot = merged()
        let nextTracks = seedSnapshot.tracks; let nextArtists = seedSnapshot.artists; let nextAlbums = seedSnapshot.albums
        snapshot = Snapshot(tracks: nextTracks, artists: nextArtists, albums: nextAlbums, playlists: snapshot.playlists)
        guard !Task.isCancelled, activeGeneration == generation else { return }
        var lists: [PublicPlaylist] = []; var listIDs = Set<String>()
        for name in seeds.prefix(2) {
            guard !Task.isCancelled, activeGeneration == generation else { return }
            if let found = try? await OnlineCatalog.shared.publicPlaylists(name + " mix") {
                for list in found.prefix(4) where listIDs.insert(list.id).inserted { lists.append(list) }
            }
        }
        guard !Task.isCancelled, activeGeneration == generation else { return }
        if !lists.isEmpty && lists != snapshot.playlists { snapshot = Snapshot(tracks: nextTracks, artists: nextArtists, albums: nextAlbums, playlists: lists) }
        if !nextTracks.isEmpty || !nextAlbums.isEmpty { loadedKey = key; saveCachedSnapshot() }
        prefetch(nextTracks, key: key)
    }
}

struct IntegratedHomeObserver<Content: View>: View {
    @ObservedObject private var catalog = IntegratedStreamingCatalog.shared
    @ViewBuilder let content: (IntegratedStreamingCatalog) -> Content
    var body: some View { content(catalog) }
}

struct StreamingIntegrationSettings: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    var body: some View {
        List {
            Text("El catálogo de streaming está en Inicio y Buscar. Biblioteca contiene solo lo que guardes tú.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Usa el motor experimental existente, sin cuenta. El servicio puede rechazar búsquedas o audio. Álbumes: metadatos iTunes y coincidencias de reproducción en YouTube, no audio de Apple Music.")
                .font(.caption).foregroundStyle(.secondary)
        }.navigationTitle("Streaming").tint(accent)
    }
}

struct IntegratedStreamingShelf: View {
    enum Kind { case all, songs, artists, albums, genres }
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var catalog = IntegratedStreamingCatalog.shared
    /// 3.2 beta 2: the streaming catalog is always part of the app (an old saved "off" value no longer hides it).
    private let enabled = true
    let accent: Color
    var query = ""
    var kind: Kind = .all
    var title = "Streaming"
    /// Sets the search text of the screen that hosts the shelf (used by the recent-searches chips).
    var pick: ((String) -> Void)? = nil
    /// 3.2 beta 2: the filters and the recent searches of the old Streaming screen live in the integrated search.
    @State private var filter: OnlineFilter = .all
    @AppStorage("online.recent") private var recentRaw = ""
    private var recents: [String] { recentRaw.split(separator: "\n").map(String.init) }
    private func remember(_ text: String) {
        var list = recents.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        list.insert(text, at: 0)
        recentRaw = list.prefix(8).joined(separator: "\n")
    }
    private var shownTracks: [OnlineTrack] {
        switch filter {
        case .all: return currentTracks
        case .songs: return currentTracks.filter { !$0.looksLikeVideo }
        case .videos: return currentTracks.filter { $0.looksLikeVideo }
        case .artists: return []
        }
    }
    @State private var searchTracks: [OnlineTrack] = []
    @State private var searchArtists: [CatalogArtist] = []
    @State private var searchAlbums: [ArtistAlbum] = []
    @State private var searching = false
    @State private var failure: String?
    private final class SeedCache { var revision = -1; var values: [String] = [] }
    @State private var seedCache = SeedCache()
    private var seeds: [String] {
        if seedCache.revision == library.songsRevision { return seedCache.values }
        var seen = Set<String>()
        let saved = library.songs.reversed().flatMap { ArtistCredit.names($0.displayArtist) }
            .filter { !$0.isEmpty && $0 != "Archivo local" && seen.insert(ArtistCredit.key($0)).inserted }
        let result = Array((saved.isEmpty ? ["Bad Bunny", "Karol G", "Rosalía", "Quevedo"] : saved).prefix(6))
        seedCache.revision = library.songsRevision; seedCache.values = result
        return result
    }
    private var currentTracks: [OnlineTrack] { query.isEmpty ? catalog.tracks : searchTracks }
    private var currentArtists: [CatalogArtist] { query.isEmpty ? catalog.artists : searchArtists }
    private var currentAlbums: [ArtistAlbum] { query.isEmpty ? catalog.albums : searchAlbums }
    var body: some View {
        if enabled {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.title2.weight(.bold))
                    .onChange(of: query) { _, newValue in if newValue.isEmpty { filter = .all } }
                if kind == .all {
                    NavigationLink { PublicPlaylistExplorer(library: library, playback: library.online, accent: accent, initialQuery: query) } label: {
                        Label("Explorar playlists de streaming", systemImage: "music.note.list")
                    }
                }
                if kind == .all && query.isEmpty && !recents.isEmpty, let pick {
                    HStack {
                        Text("Búsquedas recientes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Borrar") { Haptics.tap(); recentRaw = "" }.font(.caption.weight(.semibold)).foregroundStyle(accent)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recents, id: \.self) { item in
                                Button { Haptics.select(); pick(item) } label: {
                                    Label(item, systemImage: "clock.arrow.circlepath").font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 12).padding(.vertical, 8).background(Color(white: 0.16), in: Capsule())
                                }.buttonStyle(MusixPressStyle())
                            }
                        }
                    }
                }
                if kind == .all && !query.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(OnlineFilter.allCases, id: \.self) { option in
                                Button { Haptics.select(); filter = option } label: {
                                    // 3.4.8: el filtro activo se ve claro (relleno de acento, texto oscuro y marca), no solo un tinte suave.
                                    HStack(spacing: 4) {
                                        if filter == option { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                                        Text(option.rawValue).font(.subheadline.weight(.semibold))
                                    }
                                    .foregroundStyle(filter == option ? Color.black : Color.primary)
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(filter == option ? accent : Color(white: 0.16), in: Capsule())
                                }.buttonStyle(MusixPressStyle()).accessibilityAddTraits(filter == option ? .isSelected : [])
                            }
                        }
                    }
                }
                if searching || catalog.loading { ProgressView("Cargando streaming…") }
                if let message = failure ?? catalog.failure {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                    if query.isEmpty { Button("Reintentar streaming") { Task { await catalog.load(seeds: seeds) } } }
                }
                if (kind == .all && (filter == .all || filter == .artists)) || kind == .artists {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: MusixTile.gap) {
                            ForEach(currentArtists) { artist in
                                NavigationLink {
                                    OnlineArtistScreen(library: library, playback: library.online, name: artist.name, accent: accent)
                                } label: {
                                    VStack {
                                        OnlineCover(url: artist.pictureURL, image: nil, size: MusixTile.circle, accent: accent)
                                        Text(artist.name).font(.caption).lineLimit(1)
                                    }.frame(width: 110)
                                }
                            }
                        }
                    }
                }
                if (kind == .all && filter == .all) || kind == .albums {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: MusixTile.gap) {
                            ForEach(currentAlbums) { album in
                                NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: {
                                    VStack(alignment: .leading) {
                                        OnlineCover(url: album.artworkURL, image: nil, size: MusixTile.square, accent: accent)
                                        Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }.frame(width: MusixTile.square, alignment: .leading)
                                }
                            }
                        }
                    }
                }
                if kind == .all && query.isEmpty {
                    ForEach(catalog.playlists) { playlist in
                        NavigationLink { PublicPlaylistScreen(library: library, playback: library.online, playlist: playlist, accent: accent) } label: {
                            Label(playlist.title, systemImage: "music.note.list").lineLimit(2)
                        }
                    }
                }
                if kind == .genres {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(["Pop", "Rock", "Reggaeton", "Hip hop", "Latino", "Electrónica"], id: \.self) { genre in
                                NavigationLink { IntegratedStreamingResults(library: library, accent: accent, query: genre) } label: { Text(genre).padding(12) }
                            }
                        }
                    }
                    Text("Explorar por género en streaming; no son géneros añadidos a tu biblioteca.").font(.caption).foregroundStyle(.secondary)
                }
                if kind == .all || kind == .songs || (kind == .genres && !query.isEmpty) {
                    ForEach(Array(shownTracks.prefix(kind == .all && filter == .all ? 6 : 20))) { track in
                        OnlineRow(library: library, playback: library.online, track: track, results: shownTracks, accent: accent)
                            .contextMenu { StreamingTrackActions(library: library, track: track) }
                    }
                }
                if !query.isEmpty && !searching && currentTracks.isEmpty && currentArtists.isEmpty && currentAlbums.isEmpty && failure == nil {
                    Text("Sin resultados online para esta búsqueda.").font(.caption).foregroundStyle(.secondary)
                }
                Text("Streaming experimental · resultados online separados de lo guardado").font(.caption2).foregroundStyle(.secondary)
            }
            .task(id: seeds.joined(separator: "|")) { if enabled { await catalog.load(seeds: seeds) } }
            .task(id: query) {
                searchTracks = []; searchArtists = []; searchAlbums = []; failure = nil
                guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { searching = false; return }
                searching = true
                do { try await Task.sleep(nanoseconds: 450_000_000) } catch { return }
                defer { if !Task.isCancelled { searching = false } }
                do {
                    let tracks = try await OnlineCatalog.shared.searchSongsAndVideos(query, source: .youtube)
                    guard !Task.isCancelled else { return }; searchTracks = tracks
                    if kind == .all { remember(query.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    let artists = await ArtistDirectory.shared.search(query)
                    guard !Task.isCancelled else { return }; searchArtists = artists
                    if kind == .albums || kind == .all {
                        let albums = try await PublicAlbumCatalog.searchAlbums(query)
                        guard !Task.isCancelled else { return }; searchAlbums = albums
                    }
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
        }
    }
}
struct IntegratedStreamingResults: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let query: String
    var body: some View {
        ScrollView { IntegratedStreamingShelf(library: library, accent: accent, query: query, kind: .songs, title: query).padding(16) }
            .navigationTitle(query).miniPlayerInset()
    }
}

struct SavedStreamingItem: Identifiable, Codable {
    enum Kind: String, Codable { case artist, album, playlist }
    let id: String
    let kind: Kind
    let title: String
    var artist: String
    var album: ArtistAlbum?
    var playlist: PublicPlaylist?
}
@MainActor final class StreamingSavedItems: ObservableObject {
    static let shared = StreamingSavedItems()
    @Published private(set) var items: [SavedStreamingItem]
    private init() {
        items = UserDefaults.standard.data(forKey: "streaming.savedItems").flatMap { try? JSONDecoder().decode([SavedStreamingItem].self, from: $0) } ?? []
    }
    func save(_ item: SavedStreamingItem) {
        var next = items.filter { $0.id != item.id }; next.insert(item, at: 0)
        do {
            let data = try JSONEncoder().encode(next)
            UserDefaults.standard.set(data, forKey: "streaming.savedItems"); items = next
        } catch { return }
    }
    func remove(_ id: String) {
        let next = items.filter { $0.id != id }
        guard let data = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(data, forKey: "streaming.savedItems"); items = next
    }
}
struct SavedStreamingShelf: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var saved = StreamingSavedItems.shared
    let accent: Color
    var kind: SavedStreamingItem.Kind? = nil
    var query = ""
    private var visible: [SavedStreamingItem] {
        saved.items.filter { item in
            (kind == nil || item.kind == kind) && (query.isEmpty || item.title.musixContains(query) || item.artist.musixContains(query))
        }
    }
    var body: some View {
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Streaming guardado").font(.title2.weight(.bold))
                ForEach(visible) { item in
                    NavigationLink {
                        switch item.kind {
                        case .artist: OnlineArtistScreen(library: library, playback: library.online, name: item.artist, accent: accent)
                        case .album:
                            if let album = item.album { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) }
                        case .playlist:
                            if let playlist = item.playlist { PublicPlaylistScreen(library: library, playback: library.online, playlist: playlist, accent: accent) }
                        }
                    } label: { Label(item.title, systemImage: item.kind == .artist ? "music.mic" : "square.stack").padding(.vertical, 5) }
                    .contextMenu { Button("Quitar de guardados", role: .destructive) { saved.remove(item.id) } }
                }
            }
        }
    }
}
struct StreamingTrackActions: View {
    @ObservedObject var library: MusicLibrary
    let track: OnlineTrack
    private var saved: Song? { library.songs.first { $0.onlineTrack?.id == track.id && $0.onlineTrack?.source == track.source } }
    var body: some View {
        Button("Añadir a Biblioteca", systemImage: "plus") { library.saveOnline(track) }
        Button(saved?.favorite == true ? "Quitar de favoritos" : "Favorito", systemImage: saved?.favorite == true ? "star.fill" : "star") {
            library.saveOnline(track, checkDuplicates: false)
            if let song = library.songs.first(where: { $0.onlineTrack?.id == track.id && $0.onlineTrack?.source == track.source }) { library.toggleFavorite(song) }
        }
        AddToPlaylistMenu(library: library, track: track)
    }
}

/// The approved Home proportions, shared by real online cards (no placeholder catalog).
struct StreamingRecommendationTile: View {
    let title: String
    let subtitle: String
    let artwork: URL?
    let accent: Color
    var body: some View {
        ZStack(alignment: .topTrailing) {
            RadialGradient(colors: [Color(red: 0.22, green: 0.29, blue: 0.35), Color(white: 0.10)], center: .center, startRadius: 24, endRadius: 300)
            Image(systemName: "sparkles").font(.title3).foregroundStyle(.white.opacity(0.9)).padding(16)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 32, weight: .bold)).foregroundStyle(.white).lineLimit(3).minimumScaleFactor(0.65)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                Spacer(minLength: 0)
                OnlineCover(url: artwork, image: nil, size: 88, accent: accent)
                Text(subtitle).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
            }.padding(18)
        }.frame(width: 258, height: 336).clipShape(RoundedRectangle(cornerRadius: 26))
    }
}
/// 3.2 beta 4: una sola geometría de tarjetas para toda la app (Inicio, Buscar, Biblioteca; local y streaming).
/// Antes cada estante improvisaba medidas (96/100/136/138, huecos de 10/14/16) y por eso el streaming parecía otra app.
enum MusixTile {
    static let square: CGFloat = 150
    static let circle: CGFloat = 110
    static let gap: CGFloat = 14
}
struct HomeStreamingLowerSections: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var catalog = IntegratedStreamingCatalog.shared
    let accent: Color
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    private final class ArtistCache { var revision = -1; var names: [String] = []; var counts: [String: Int] = [:] }
    @State private var artistCache = ArtistCache()
    @State private var resolvingPlaylist: String?
    @State private var playlistPlayError: String?
    @State private var playlistPlayTask: Task<Void, Never>?
    private let onlineCatalog = OnlineCatalog()
    private var localArtists: [String] {
        if artistCache.revision == library.songsRevision { return artistCache.names }
        var seen = Set<String>()
        let names = Array(library.songs.reversed().flatMap { ArtistCredit.names($0.displayArtist) }
            .filter { seen.insert(ArtistCredit.key($0)).inserted }.prefix(6))
        var counts: [String: Int] = [:]
        for name in names { counts[name] = library.songs.filter { ArtistCredit.names($0.displayArtist).contains(name) }.count }
        artistCache.revision = library.songsRevision; artistCache.names = names; artistCache.counts = counts
        return names
    }
    /// 3.2.3: cifra compacta de fans para las tarjetas de catálogo («8,2 M fans»).
    private static func fansLabel(_ fans: Int) -> String {
        if fans >= 1_000_000 { return String(format: "%.1f", Double(fans) / 1_000_000).replacingOccurrences(of: ".0", with: "").replacingOccurrences(of: ".", with: ",") + " M fans" }
        if fans >= 1_000 { return String(fans / 1_000) + " mil fans" }
        return fans > 0 ? String(fans) + " fans" : "Artista"
    }
    var body: some View {
        let localArtists = self.localArtists
        let localArtistKeys = Set(localArtists.map { ArtistCredit.key($0) })
        return VStack(alignment: .leading, spacing: 30) {
            if !catalog.artists.isEmpty || !localArtists.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Artistas para seguir").font(.title2.weight(.bold)).padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: MusixTile.gap) {
                            ForEach(localArtists, id: \.self) { name in
                                NavigationLink {
                                    DetailSongScreen(library: library, title: name, groupKey: name, isAlbum: false, accent: accent, openPlayer: openPlayer, delete: delete).miniPlayerInset()
                                } label: {
                                    // 3.2.3: tarjetas con retrato real y contexto (diseño aprobado por el usuario
                                    // sobre la propuesta; antes círculos desnudos sin tarjeta).
                                    VStack(spacing: 6) {
                                        ArtistAvatar(name: name, url: nil, size: 92, accent: accent)
                                        Text(name).font(.caption.weight(.semibold)).lineLimit(1)
                                        Text(LF("%lld canciones tuyas", artistCache.counts[name] ?? 0)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 14).frame(width: 118)
                                    .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 18))
                                    // 3.2.3: sin este disparador los artistas locales de Inicio nunca pedían su retrato.
                                    .task { _ = ArtistPhotoStore.shared.image(forArtist: name, songs: library.songs) }
                                }.buttonStyle(MusixPressStyle())
                            }
                            ForEach(catalog.artists.filter { artist in !localArtistKeys.contains(ArtistCredit.key(artist.name)) }) { artist in
                                NavigationLink {
                                    OnlineArtistScreen(library: library, playback: library.online, name: artist.name, accent: accent)
                                } label: {
                                    VStack(spacing: 6) {
                                        ArtistAvatar(name: artist.name, url: artist.pictureURL, size: 92, accent: accent)
                                        Text(artist.name).font(.caption.weight(.semibold)).lineLimit(1)
                                        Text(Self.fansLabel(artist.fans)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 14).frame(width: 118)
                                    .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 18))
                                }.buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                }
            }
            if !library.playlists.isEmpty || !catalog.playlists.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Playlists para ti").font(.title2.weight(.bold)).padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(Array(library.playlists.suffix(6))) { list in
                                let pinSongs = list.songIDs.compactMap { library.song(withID: $0) }
                                // 3.2.3: tarjeta con botón de reproducción real (diseño aprobado). Como en
                                // topHitCard, el botón va FUERA del enlace: dentro podría absorber el
                                // toque o navegar a la vez. Enlace y botón llevan al mismo destino lógico.
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .bottomTrailing) {
                                        NavigationLink {
                                            DetailSongScreen(library: library, title: list.name, playlistID: list.id, accent: accent,
                                                             openPlayer: openPlayer, delete: delete).miniPlayerInset()
                                        } label: {
                                            CoverView(image: library.playlistThumbnail(for: list.id), size: 150, accent: accent).contentShape(Rectangle())
                                        }.buttonStyle(MusixPressStyle())
                                        Button {
                                            Haptics.select(); library.shuffle = false
                                            if let first = pinSongs.first { library.play(first, in: pinSongs); openPlayer() }
                                        } label: {
                                            Image(systemName: "play.fill").font(.subheadline.weight(.bold)).foregroundStyle(.black)
                                                .frame(width: 34, height: 34).background(accent, in: Circle())
                                        }.padding(8).disabled(pinSongs.isEmpty).accessibilityLabel("Reproducir " + list.name)
                                    }
                                    NavigationLink {
                                        DetailSongScreen(library: library, title: list.name, playlistID: list.id, accent: accent,
                                                         openPlayer: openPlayer, delete: delete).miniPlayerInset()
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(list.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                            Text("Guardada").font(.caption).foregroundStyle(.secondary)
                                        }.frame(width: 150, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(MusixPressStyle())
                                }
                            }
                            ForEach(catalog.playlists) { list in
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .bottomTrailing) {
                                        NavigationLink { PublicPlaylistScreen(library: library, playback: library.online, playlist: list, accent: accent) } label: {
                                            OnlineCover(url: list.artworkURL, image: nil, size: 150, accent: accent).contentShape(Rectangle())
                                        }.buttonStyle(MusixPressStyle())
                                        Button {
                                            Haptics.select()
                                            guard resolvingPlaylist == nil else { return }
                                            resolvingPlaylist = list.id
                                            playlistPlayError = nil
                                            let intent = PlaybackIntent.epoch
                                            // 3.2.3 (revisión): tarea cancelable al salir de Inicio y error
                                            // VISIBLE si falla (antes fallo silencioso y tarea huérfana).
                                            playlistPlayTask = Task {
                                                defer { resolvingPlaylist = nil }
                                                do {
                                                    let page = try await onlineCatalog.playlistPage(list.id, continuation: nil)
                                                    try Task.checkCancellation()
                                                    // 3.2.3 (revisión 2): si empezó OTRA reproducción mientras
                                                    // cargaba (local, online o radio), esta intención caducó.
                                                    guard intent == PlaybackIntent.epoch else { return }
                                                    guard let first = page.tracks.first else {
                                                        playlistPlayError = "Esta lista no tiene canciones públicas reconocidas ahora."
                                                        return
                                                    }
                                                    library.startOnline(first, list: page.tracks)
                                                } catch is CancellationError {
                                                } catch {
                                                    playlistPlayError = error.localizedDescription
                                                }
                                            }
                                        } label: {
                                            Group {
                                                if resolvingPlaylist == list.id { ProgressView().tint(.black) }
                                                else { Image(systemName: "play.fill").font(.subheadline.weight(.bold)).foregroundStyle(.black) }
                                            }
                                            .frame(width: 34, height: 34).background(accent, in: Circle())
                                        }.padding(8).accessibilityLabel("Reproducir " + list.title)
                                    }
                                    NavigationLink { PublicPlaylistScreen(library: library, playback: library.online, playlist: list, accent: accent) } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(list.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                            Text(list.owner.isEmpty ? "Playlist" : list.owner).font(.caption).foregroundStyle(.secondary)
                                        }.frame(width: 150, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(MusixPressStyle())
                                }
                            }
                        }.padding(.horizontal, 16)
                        if let playlistPlayError {
                            Text(playlistPlayError).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                        }
                    }
                }
            }
        }
        .onDisappear { playlistPlayTask?.cancel() }
    }
}

struct HomeSongPages: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let title: String
    let local: [Song]
    let online: [OnlineTrack]
    let openPlayer: () -> Void
    private enum Item: Identifiable {
        case local(Song), online(OnlineTrack)
        var id: String {
            switch self { case .local(let song): return "local:" + song.id.uuidString
            case .online(let track): return "online:" + track.source.rawValue + ":" + track.id }
        }
    }
    private var pages: [[Item]] {
        var items: [Item] = []
        for index in 0..<max(local.count, online.count) {
            if index < local.count { items.append(.local(local[index])) }
            if index < online.count { items.append(.online(online[index])) }
        }
        return stride(from: 0, to: items.count, by: 3).map { Array(items[$0..<min($0 + 3, items.count)]) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.bold)).padding(.horizontal, 16)
            GeometryReader { geometry in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(Array(pages.enumerated()), id: \.offset) { pair in
                            VStack(spacing: 6) {
                                ForEach(pair.element) { item in
                                    switch item {
                                    case .local(let song):
                                        Button { library.play(song, in: local); openPlayer() } label: {
                                            HStack(spacing: 12) {
                                                CoverView(image: library.artwork[song.id], size: 52, accent: accent)
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(song.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                                    Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                                }
                                                Spacer(minLength: 0)
                                            }.frame(height: 62).contentShape(Rectangle())
                                        }.buttonStyle(MusixPressStyle())
                                        .contextMenu {
                                            Button(song.favorite == true ? "Quitar de favoritos" : "Favorito") { library.toggleFavorite(song) }
                                            Menu("Añadir a playlist") { ForEach(library.playlists) { list in Button(list.name) { library.add(song, to: list.id) } } }
                                        }
                                    case .online(let track):
                                        OnlineRow(library: library, playback: library.online, track: track, results: online, accent: accent).frame(height: 62)
                                    }
                                }
                            }.frame(width: max(240, geometry.size.width - 46), alignment: .topLeading)
                        }
                    }.padding(.horizontal, 16).scrollTargetLayout()
                }.scrollTargetBehavior(.viewAligned)
            }.frame(height: 204)
        }
    }
}

// MARK: - Radios (3.2 beta)

/// One live station. The stream addresses below are the public ones each broadcaster publishes (Motiva: its own site,
/// motivafm.com; the others: the broadcaster's public StreamTheWorld / Flumotion stream, as listed in the free
/// radio-browser.info directory). They were checked to answer with audio from a server, not on an iPhone.
struct RadioStation: Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String
    let url: URL
    let hue: Double
    /// Official site icon / app logo (checked to answer with an image). Nil shows the initials instead.
    let logoURL: URL?
}

enum RadioCatalog {
    static let stations: [RadioStation] = [
        RadioStation(id: "los40", name: "LOS40", detail: "Pop y los éxitos del momento",
                     url: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40.mp3")!, hue: 0.02, logoURL: URL(string: "https://los40es00.epimg.net/iconos/v1.x/v1.0/touch-apple.png")!),
        RadioStation(id: "dial", name: "Cadena Dial", detail: "Música en español",
                     url: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/CADENADIAL.mp3")!, hue: 0.12, logoURL: URL(string: "https://www.cadenadial.com/wp-content/uploads/2024/03/cropped-512x512_favicon_dial-180x180.png")!),
        RadioStation(id: "cadena100", name: "Cadena 100", detail: "Pop y buen rollo",
                     url: URL(string: "https://cadena100-cope.flumotion.com/chunks.m3u8")!, hue: 0.60, logoURL: URL(string: "https://www.cadena100.es/estaticos/apple-touch-icon-192x192.png")!),
        RadioStation(id: "motiva", name: "motiva", detail: "Perreo y música urbana",
                     url: URL(string: "https://stream.guadigo.es/listen/motiva/motiva.mp3")!, hue: 0.82, logoURL: URL(string: "https://motivafm.com/wp-content/uploads/2020/04/cropped-motiva-192x192.png")!),
        RadioStation(id: "los40dance", name: "LOS40 Dance", detail: "Electrónica y dance",
                     url: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_DANCE.mp3")!, hue: 0.74, logoURL: URL(string: "https://los40es00.epimg.net/estaticos/recursosgraficos/v1/img/app/los40_192.png")!),
        RadioStation(id: "los40classic", name: "LOS40 Classic", detail: "Los clásicos del pop",
                     url: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_CLASSIC.mp3")!, hue: 0.08, logoURL: URL(string: "https://los40es00.epimg.net/estaticos/recursosgraficos/v1/img/app/los40_192.png")!),
        RadioStation(id: "ser", name: "Cadena SER", detail: "Noticias, deporte y tertulias",
                     url: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/CADENASER.mp3")!, hue: 0.0,
                     logoURL: URL(string: "https://cadenaser00.epimg.net/favicon.png")!),
        RadioStation(id: "rockfm", name: "Rock FM", detail: "Rock de ayer y de hoy",
                     url: URL(string: "https://rockfm-cope.flumotion.com/chunks.m3u8")!, hue: 0.0,
                     logoURL: URL(string: "https://www.rockfm.fm/estaticos/apple-touch-icon-192x192.png")!),
        RadioStation(id: "ondacero", name: "Onda Cero", detail: "Actualidad y compañía",
                     url: URL(string: "https://atres-live.ondacero.es/live/ondacero/bitrate_1.m3u8")!, hue: 0.55,
                     logoURL: URL(string: "https://static.ondacero.es/img/favicon.ico")!),
        RadioStation(id: "kiss", name: "Kiss FM", detail: "Hits de los 80, 90 y actuales",
                     url: URL(string: "https://adhandler.kissfmradio.cires21.com/get_link?url=https://bbkissfm.kissfmradio.cires21.com/bbkissfm/mp3/icecast.audio")!, hue: 0.92,
                     logoURL: URL(string: "https://www.kissfm.es/wp-content/uploads/2020/09/favicon_KISS.jpg")!),
        RadioStation(id: "rac1", name: "RAC1", detail: "Informació i esport en català",
                     url: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/RAC_1.mp3")!, hue: 0.03,
                     logoURL: URL(string: "https://www.rac1.cat/apple-touch-icon-120x120.png")!),
        RadioStation(id: "flaix", name: "Flaix FM", detail: "Dance y pop en catalán",
                     url: URL(string: "https://stream.flaixfm.cat/icecast")!, hue: 0.70,
                     logoURL: URL(string: "https://flaixfm.cat/favicon.ico")!),
        // 3.2 final (pedido del usuario, «añade más radios»): siete emisoras más. Cada URL se
        // comprobó a mano antes de añadirla (respuesta 200/206 con audio real y por HTTPS, que
        // es lo que exige iOS). Las que no pasaron la prueba (Europa FM, Hit FM, Ibiza Global
        // principal) se quedan fuera hasta tener un enlace fiable.
        RadioStation(id: "los40urban", name: "LOS40 Urban", detail: "Urbano, reguetón y trap",
                     url: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_URBAN.mp3")!, hue: 0.78,
                     logoURL: URL(string: "https://los40es00.epimg.net/estaticos/recursosgraficos/v1/img/app/los40_192.png")!),
        RadioStation(id: "megastar", name: "MegaStar FM", detail: "Dance y éxitos sin parar",
                     url: URL(string: "https://flucast23-h-cloud.flumotion.com/cope/megastar.mp3")!, hue: 0.93,
                     logoURL: URL(string: "https://www.megastar.fm/estaticos/apple-touch-icon-192x192.png")!),
        RadioStation(id: "esradio", name: "esRadio", detail: "Noticias y tertulias",
                     url: URL(string: "https://libertaddigital-radio-live1.flumotion.com/libertaddigital/ld-live1-low.mp3")!, hue: 0.62, logoURL: nil),
        RadioStation(id: "radiole", name: "Radiolé", detail: "Rumbas y música española",
                     url: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOLE.mp3")!, hue: 0.04,
                     logoURL: URL(string: "https://static.mytuner.mobi/media/tvos_radios/hp9JgkDT82.png")!),
        RadioStation(id: "cope", name: "Cadena COPE", detail: "Actualidad, deporte y tertulia",
                     url: URL(string: "https://net1-cope-rrcast.flumotion.com/cope/net1-low.mp3")!, hue: 0.58,
                     logoURL: URL(string: "https://www.cope.es/favicon/cope/apple-touch-icon-192x192.png")!),
        RadioStation(id: "rne1", name: "RNE Radio 1", detail: "La radio pública: noticias y magazine",
                     url: URL(string: "https://rtvelivestream.rtve.es/rtvesec/rne/rne_r1_main.m3u8")!, hue: 0.99,
                     logoURL: URL(string: "https://img.rtve.es/i/?w=400&crop=no&i=https://img2.rtve.es/css/rtve.commons/rtve.header.footer/i/logoRTVEes.png")!),
        RadioStation(id: "rne3", name: "RNE Radio 3", detail: "Música alternativa y cultura",
                     url: URL(string: "https://rtvelivestream.rtve.es/rtvesec/rne/rne_r3_main.m3u8")!, hue: 0.45,
                     logoURL: URL(string: "https://img.rtve.es/i/?w=400&crop=no&i=https://img2.rtve.es/css/rtve.commons/rtve.header.footer/i/logoRTVEes.png")!),
    ]
}

/// Live radio player. Separate from the library player: a live stream has no duration and cannot seek. Starting a radio
/// pauses the library; starting any library or streaming song stops the radio (MusicLibrary calls `stop()`).
@MainActor
final class RadioPlayer: ObservableObject {
    static let shared = RadioPlayer()
    enum Phase: Equatable { case idle, loading, playing, paused, failed }
    @Published private(set) var station: RadioStation?
    @Published private(set) var phase: Phase = .idle { didSet { if phase != oldValue { publishInfo() } } }
    @Published private(set) var message = ""
    /// True while a station is selected and not stopped/failed: the lock screen and headphone buttons then control the radio.
    var isActive: Bool { station != nil && phase != .idle && phase != .failed }
    private let player = AVPlayer()
    private var wantsPlaying = false
    private var retries = 0
    private var bag = Set<AnyCancellable>()
    private var itemBag = Set<AnyCancellable>()
    /// 3.2 beta 5: la radio respeta el MISMO volumen del usuario que las canciones (MusicLibrary.volume);
    /// las rampas de pausa suave lo usan de base en vez de un 1 fijo. Así la fila de volumen del reproductor
    /// compartido manda también en modo radio. (El slider confirma al soltar — commitVolume —, igual que con
    /// las canciones la publicación del valor llega al confirmar.)
    private var baseVolume: Float { Float(MusicLibrary.shared?.volume ?? 1) }
    private var ramping = false
    private var volumeBag = Set<AnyCancellable>()
    private func observeUserVolume() {
        guard volumeBag.isEmpty, let library = MusicLibrary.shared else { return }
        library.$volume.receive(on: DispatchQueue.main).sink { [weak self] value in
            guard let self, self.phase == .playing, !self.ramping else { return }
            self.player.volume = Float(value)
        }.store(in: &volumeBag)
    }

    private init() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] status in
            self?.timeControlChanged(status)
        }.store(in: &bag)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] note in
            guard let self, self.station != nil, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began { self.player.pause(); if self.wantsPlaying { self.phase = .paused } }
            else if let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                    AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume), self.wantsPlaying { self.resume() }
        }.store(in: &bag)
    }

    func play(_ station: RadioStation) {
        PlaybackIntent.bump()
        // 3.2.4 (widget de radio): última emisora usada, para que el widget la retome.
        UserDefaults.standard.set(station.id, forKey: RadioPlayer.lastStationDefaultsKey)
        if let library = MusicLibrary.shared, library.isPlaying || library.online.wantsPlaying { library.pause() }
        observeUserVolume()
        rampTask?.cancel(); player.volume = baseVolume
        self.station = station
        wantsPlaying = true; retries = 0; message = ""; phase = .loading
        load(station)
    }
    func toggle(_ station: RadioStation) {
        if self.station == station, isActive { toggle() } else { play(station) }
    }
    func toggle() {
        PlaybackIntent.bump()
        guard station != nil else { return }
        if wantsPlaying { softPause() } else { resume() }
    }
    /// 3.2.4 (widget de radio, petición suya): con una emisora en curso, pausa/reanuda; sin emisora,
    /// pone la última usada y, si nunca hubo, la primera del catálogo. Función real, mismo RadioPlayer.
    private static let lastStationDefaultsKey = "radio.lastStationID"
    func toggleLastOrFirst() {
        if let current = station { toggle(current); return }
        let lastID = UserDefaults.standard.string(forKey: RadioPlayer.lastStationDefaultsKey)
        play(RadioCatalog.stations.first(where: { $0.id == lastID }) ?? RadioCatalog.stations[0])
    }
    private var rampTask: Task<Void, Never>?
    /// 3.2 beta 5: identidad de la rampa viva: el defer de una rampa cancelada ya NO puede apagar
    /// `ramping` de una rampa más nueva (antes podía, y el observador del slider luchaba con la rampa nueva).
    private var rampGeneration = 0
    /// 3.2 beta 4: resume asks for a short fade-in once the reconnected stream actually plays,
    /// mirroring the fade-out of the soft pause (a fresh tune-in keeps starting at full volume).
    private var pendingFadeIn = false
    /// Pause from the button: the state flips now, the sound goes down over about 0.35 s and then the stream pauses.
    private func softPause() {
        wantsPlaying = false; phase = .paused
        ramp(to: 0, seconds: 0.35, fadeIn: false) { [weak self] in
            guard let self, !self.wantsPlaying else { return }
            self.player.pause(); self.player.volume = self.baseVolume
        }
    }
    private func ramp(to target: Float, seconds: Double, fadeIn: Bool, done: (() -> Void)?) {
        rampTask?.cancel()
        rampGeneration += 1
        let generation = rampGeneration
        let from = player.volume
        let steps = max(1, Int(seconds / 0.02))
        ramping = true
        rampTask = Task { @MainActor [weak self] in
            defer { if let self, self.rampGeneration == generation { self.ramping = false } }
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: 20_000_000)
                if Task.isCancelled { return }
                self?.player.volume = from + (target - from) * Float(i) / Float(steps)
            }
            // 3.2 beta 5: un FUNDIDO DE ENTRADA termina en el volumen ACTUAL del usuario, no en el
            // capturado al empezar (si lo movió durante la rampa manda el último valor, y una entrada
            // con volumen base 0 que el usuario sube durante la rampa ya no se queda muda).
            // El fundido de salida termina siempre en 0.
            if fadeIn { self?.player.volume = self?.baseVolume ?? target }
            done?()
        }
    }
    func pause() {
        guard station != nil else { return }
        rampTask?.cancel(); pendingFadeIn = false; player.volume = baseVolume
        wantsPlaying = false; player.pause(); phase = .paused; publishInfo()
    }
    func resume() {
        guard let station else { return }
        if let library = MusicLibrary.shared, library.isPlaying || library.online.wantsPlaying { library.pause() }
        rampTask?.cancel(); player.volume = 0; pendingFadeIn = true
        wantsPlaying = true; message = ""
        // A live stream that was paused for a while would resume from old audio: reconnect to the live edge.
        phase = .loading
        load(station)
    }
    func stop() {
        guard station != nil else { return }
        wantsPlaying = false; player.pause(); player.replaceCurrentItem(with: nil); itemBag.removeAll()
        station = nil; phase = .idle; message = ""
        logoTask?.cancel()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        updateRemoteCommands()
        // 3.4: al parar la radio, la actividad en vivo vuelve a la canción de la biblioteca
        // (resync republica) o se cierra si no hay ninguna.
        Task { @MainActor in MusicLibrary.shared?.resyncPlaybackState() }
    }

    private func load(_ station: RadioStation) {
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback { try session.setCategory(.playback, mode: .default) }
            try session.setActive(true)
        } catch { fail(L("No se pudo activar el audio.")); return }
        let item = AVPlayerItem(url: station.url)
        item.preferredForwardBufferDuration = 0
        itemBag.removeAll()
        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self] status in
            guard let self, status == .failed else { return }
            self.streamFailed()
        }.store(in: &itemBag)
        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.streamFailed()
        }.store(in: &itemBag)
        NotificationCenter.default.publisher(for: .AVPlayerItemPlaybackStalled, object: item).receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.wantsPlaying else { return }
            self.phase = .loading
        }.store(in: &itemBag)
        player.replaceCurrentItem(with: item)
        player.play()
        publishInfo()
    }
    private func streamFailed() {
        guard wantsPlaying, let station else { return }
        // One quiet reconnection (a live stream can drop when the network changes); then say it honestly.
        if retries < 1 { retries += 1; phase = .loading; load(station); return }
        fail(L("No se pudo conectar con la emisora. Comprueba la conexión y vuelve a intentarlo."))
    }
    private func fail(_ text: String) {
        wantsPlaying = false; player.pause(); phase = .failed; message = text
        publishInfo()
    }
    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        guard station != nil, wantsPlaying else { return }
        switch status {
        case .playing:
            phase = .playing; retries = 0; publishInfo()
            if pendingFadeIn { pendingFadeIn = false; ramp(to: baseVolume, seconds: 0.25, fadeIn: true, done: nil) }
            // 3.2 beta 5: si el usuario movió el volumen durante «Conectando…», al empezar a sonar
            // manda el valor actual (antes se quedaba el que había al darle a la emisora).
            else if !ramping, player.volume != baseVolume { player.volume = baseVolume }
        case .waitingToPlayAtSpecifiedRate: if phase != .playing { phase = .loading }
        case .paused: break
        @unknown default: break
        }
    }
    private var logoCache: [String: UIImage] = [:]
    private var logoTask: Task<Void, Never>?
    /// Next or previous station of the catalog (lock screen / headphone buttons while the radio is the active source).
    func step(_ offset: Int) {
        guard let station, let index = RadioCatalog.stations.firstIndex(of: station) else { return }
        let count = RadioCatalog.stations.count
        play(RadioCatalog.stations[((index + offset) % count + count) % count])
    }
    /// Tells the system player what is playing. Called on every phase change, not only at start.
    func publishInfo() {
        guard let station else { return }
        let center = MPNowPlayingInfoCenter.default()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: station.name,
            MPMediaItemPropertyArtist: L("Radio en directo"),
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: wantsPlaying ? 1.0 : 0.0,
        ]
        if let image = logoCache[station.id] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        } else { fetchLogo(station) }
        center.nowPlayingInfo = info
        center.playbackState = wantsPlaying ? .playing : .paused
        // 3.4 (petición suya, «la actividad en vivo no te pone la radios»): la radio también publica
        // la actividad en vivo (pantalla de bloqueo y Dynamic Island) con emisora y logo. Mientras la
        // radio está activa, la biblioteca no la sobrescribe (publishActivity ya se lo salta).
        let logo = logoCache[station.id]
        Task { @MainActor in
            NowPlayingActivity.publish(title: station.name, artist: L("Radio en directo"),
                                       isPlaying: wantsPlaying, artwork: logo.flatMap(NowPlayingActivity.smallJPEG))
        }
        updateRemoteCommands()
    }
    /// A live stream cannot seek: the scrubber command is off while the radio is the active source and back on afterwards.
    private func updateRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.changePlaybackPositionCommand.isEnabled = !isActive
        c.nextTrackCommand.isEnabled = true
        c.previousTrackCommand.isEnabled = true
    }
    private func fetchLogo(_ station: RadioStation) {
        guard let url = station.logoURL, logoCache[station.id] == nil else { return }
        logoTask?.cancel()
        logoTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled,
                  let image = UIImage(data: data) else { return }
            guard let self else { return }
            self.logoCache[station.id] = image
            if self.station?.id == station.id { self.publishInfo() }
        }
    }
}

/// Radios screen (replaces the old Importar tab). Cards are built lazily; only this screen observes the radio player.
struct RadioStationsView: View {
    let accent: Color
    /// Opens the radio player (called when a station is started from a card).
    var open: () -> Void = {}
    @ObservedObject private var radio = RadioPlayer.shared
    @ObservedObject private var yax = YaxDJ.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var columns: [GridItem] { IOSOnMac.columns(12) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("Radios de España")).font(.title2.weight(.bold))
                Text(L("Emisoras en directo por internet. Se escuchan con datos o wifi y no se guardan en tu biblioteca."))
                    .font(.caption).foregroundStyle(.secondary)
                yaxCard
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(RadioCatalog.stations) { station in card(station) }
                }
                if radio.phase == .failed, !radio.message.isEmpty {
                    Text(radio.message).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(16)
        }
        // 3.2 beta: playback controls live in the global mini player (it shows the radio); no second bar here.
    }
    private func isCurrent(_ station: RadioStation) -> Bool { radio.station == station && radio.phase != .idle }
    /// Yax, una tarjeta cuadrada tipo álbum. Al tocarla abre el reproductor,
    /// presenta la sesión con su voz grabada y comenta cada 2
    /// canciones con su voz grabada (3.5: sin IA). Tocarla de nuevo cierra la sesión.
    private var yaxCard: some View {
        Button {
            Haptics.select()
            let wasActive = yax.active
            if let library = MusicLibrary.shared { withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { yax.toggle(library: library) } }
            if !wasActive { open() }
        } label: {
            // 3.4.7: tarjeta ancha (doble ancho) con arte de píxeles; misma acción, mismo estado activo.
            YaxPixelCardArt(hue: YaxPixelData.currentHue)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: yax.active ? "stop.fill" : "play.fill")
                        .font(.caption.weight(.bold)).foregroundStyle(.white)
                        .frame(width: 30, height: 30).background(.black.opacity(0.45), in: Rectangle())
                        .padding(6).accessibilityHidden(true)
                }
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(yax.active ? yax.tint : Color.clear, lineWidth: 3))
        }
        .buttonStyle(MusixPressStyle())
        .accessibilityLabel("Yax IA, tus mejores temas presentados con su voz")
    }
    private func card(_ station: RadioStation) -> some View {
        let current = isCurrent(station)
        return Button {
            Haptics.select()
            let wasCurrent = radio.station == station && radio.isActive
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { radio.toggle(station) }
            if !wasCurrent { open() }
        } label: {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 16)
                    .fill(LinearGradient(colors: [Color(hue: station.hue, saturation: 0.42, brightness: 0.62), Color(white: 0.14)], startPoint: .topLeading, endPoint: .bottomTrailing))
                VStack(alignment: .leading, spacing: 4) {
                    Spacer(minLength: 0)
                    Text(station.name).font(.title3.weight(.bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
                    Text(station.detail).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                VStack {
                    HStack {
                        RadioLogo(station: station, size: 46)
                        Spacer()
                        Image(systemName: current && radio.phase == .playing ? "waveform" : (current && radio.phase == .loading ? "ellipsis" : "play.fill"))
                            .font(.title3.weight(.bold)).foregroundStyle(.white)
                            .symbolEffect(.variableColor.iterative, isActive: current && radio.phase == .playing && !reduceMotion)
                            .frame(width: 38, height: 38).background(.black.opacity(0.28), in: Circle())
                    }
                    Spacer()
                }.padding(10)
            }
            .frame(height: 124)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(current ? accent : Color.clear, lineWidth: 2))
        }
        .buttonStyle(MusixPressStyle())
        .accessibilityLabel(station.name + ", " + station.detail)
    }
    private var bar: some View {
        HStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right").font(.title3).foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(radio.station?.name ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(statusText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { Haptics.tap(); radio.toggle() } label: {
                Image(systemName: radio.phase == .playing || radio.phase == .loading ? "pause.fill" : "play.fill").font(.title3)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(radio.phase == .playing ? L("Pausar") : L("Reproducir"))
            Button { Haptics.tap(); radio.stop() } label: {
                Image(systemName: "xmark").font(.callout.weight(.bold))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(L("Cerrar radio"))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12).padding(.bottom, 6)
    }
    private var statusText: String {
        switch radio.phase {
        case .loading: return L("Conectando…")
        case .playing: return L("En directo")
        case .paused: return L("En pausa")
        case .failed: return radio.message
        case .idle: return ""
        }
    }
}


/// 3.2 beta: one header for artist, album and playlist screens (Spotify-style): soft brown glow, large cover or round photo,
/// title, subtitle and a big round play button. Same buttons and data as before; only the header look is shared.
struct StreamingHero: View {
    let artworkURL: URL?
    let name: String
    let title: String
    let subtitle: String
    let accent: Color
    let round: Bool
    let canPlay: Bool
    let onPlay: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            if round {
                ArtistAvatar(name: name, url: artworkURL, size: 170, accent: accent)
            } else {
                OnlineCover(url: artworkURL, image: nil, size: 220, accent: accent).shadow(color: .black.opacity(0.5), radius: 14, y: 8)
            }
            Text(title).font(.musixSerif(.largeTitle, .bold)).multilineTextAlignment(.center).lineLimit(3)
            if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            Button { Haptics.tap(); onPlay() } label: {
                Image(systemName: "play.fill").font(.title2.weight(.bold)).foregroundStyle(.black)
                    .frame(width: 60, height: 60).background(accent, in: Circle())
            }
            .buttonStyle(MusixPressStyle()).disabled(!canPlay).opacity(canPlay ? 1 : 0.4)
            .accessibilityLabel("Reproducir")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(alignment: .top) {
            LinearGradient(colors: [accent.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom).frame(height: 260).blur(radius: 20)
        }
    }
}


/// Station logo (official site icon) on a light tile, or the initials when the logo cannot be loaded.
struct RadioLogo: View {
    let station: RadioStation
    let size: CGFloat
    private var initials: some View {
        Text(String(station.name.split(separator: " ").compactMap { $0.first }.prefix(2)).uppercased())
            .font(.system(size: size * 0.34, weight: .bold, design: .rounded)).foregroundStyle(Color(hue: station.hue, saturation: 0.5, brightness: 0.35))
    }
    var body: some View {
        ZStack {
            Color(white: 0.95)
            if let url = station.logoURL {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image { image.resizable().scaledToFit().padding(size * 0.1).transition(.opacity) }
                    else { initials }
                }
            } else { initials }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2))
        .shadow(color: .black.opacity(0.3), radius: size > 100 ? 14 : 3, y: size > 100 ? 8 : 1)
    }
}

/// AirPlay / output picker of the system.
#if os(iOS)
struct RoutePickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white; view.activeTintColor = .white
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#else
struct RoutePickerButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView(); view.isRoutePickerButtonBordered = false; return view
    }
    func updateNSView(_ view: AVRoutePickerView, context: Context) {}
}
#endif


/// 3.2 beta 2: what the old Streaming section had besides the catalog shelves now lives in Inicio: public playlists by link /
/// search, and genre tiles that open streaming results (the genre tiles of Buscar only list your own library).
struct HomeStreamingExplore: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let openPlayer: () -> Void
    private let genres: [(String, Double)] = [("Reggaeton", 0.05), ("Pop", 0.92), ("Rock", 0.0), ("Hip hop", 0.10), ("Latino", 0.14),
                                              ("Electrónica", 0.72), ("Indie", 0.35), ("Lofi", 0.08), ("Clásica", 0.58)]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Explorar").font(.title2.weight(.bold)).padding(.horizontal, 16)
            NavigationLink { PublicPlaylistExplorer(library: library, playback: library.online, accent: accent).miniPlayerInset() } label: {
                Label("Explorar playlists de streaming", systemImage: "music.note.list")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(MusixPressStyle()).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(genres, id: \.0) { genre in
                        NavigationLink { StreamingGenreScreen(library: library, genre: genre.0, accent: accent, openPlayer: openPlayer).miniPlayerInset() } label: {
                            ZStack(alignment: .bottomLeading) {
                                RoundedRectangle(cornerRadius: 12).fill(Color(hue: genre.1, saturation: 0.5, brightness: 0.58))
                                Text(genre.0).font(.title3.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6).padding(14)
                            }.frame(width: 170, height: 96)
                        }.buttonStyle(MusixPressStyle())
                    }
                }.padding(.horizontal, 16)
            }
        }
    }
}

/// 3.2.3: los botones de género muestran música DEL género. Antes buscaban el nombre del género
/// como texto y salían canciones tituladas «Reggaeton», «Rock»… El endpoint de géneros de la API
/// pública de Deezer devuelve la misma lista global para todos los géneros (comprobado en vivo),
/// así que se usa una selección editorial de artistas representativos resuelta en YouTube, igual
/// que Inicio. Si la red falla se muestra error con Reintentar; NO se vuelve a la búsqueda literal
/// del nombre, que es exactamente el fallo denunciado.
struct StreamingGenreScreen: View {
    @ObservedObject var library: MusicLibrary
    let genre: String
    let accent: Color
    let openPlayer: () -> Void
    @State private var tracks: [OnlineTrack] = []
    @State private var loading = true
    @State private var failure: String?
    private static let seeds: [String: [String]] = [
        "Reggaeton": ["Bad Bunny", "KAROL G", "Feid", "Daddy Yankee", "J Balvin", "Rauw Alejandro"],
        "Pop": ["Taylor Swift", "Dua Lipa", "Ed Sheeran", "Bruno Mars", "Ariana Grande", "The Weeknd"],
        "Rock": ["Queen", "AC/DC", "Metallica", "The Beatles", "Nirvana", "Coldplay"],
        "Hip hop": ["Eminem", "Kendrick Lamar", "Drake", "J. Cole", "C. Tangana", "Travis Scott"],
        "Latino": ["Shakira", "Enrique Iglesias", "Romeo Santos", "Marc Anthony", "Luis Fonsi", "Maná"],
        "Electrónica": ["David Guetta", "Avicii", "Calvin Harris", "Martin Garrix", "Tiësto", "Marshmello"],
        "Indie": ["Arctic Monkeys", "Tame Impala", "Gorillaz", "The Strokes", "Lana Del Rey", "Vance Joy"],
        "Lofi": ["Lofi Girl", "Chillhop Music", "Kupla", "idealism", "Nujabes", "Jinsang"],
        "Clásica": ["Mozart", "Beethoven", "Bach", "Vivaldi", "Tchaikovsky", "Chopin"],
    ]
    var body: some View {
        List {
            if loading { HStack { Spacer(); ProgressView(); Spacer() }.rowCanvas() }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.secondary).rowCanvas()
                Button("Reintentar") { Task { await load() } }.rowCanvas()
            }
            ForEach(tracks) { track in
                Button { Haptics.select(); library.startOnline(track, list: tracks); openPlayer() } label: {
                    HStack(spacing: 12) {
                        OnlineCover(url: track.artworkURL, image: nil, size: 52, accent: accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(MusixPressStyle()).contextMenu { StreamingTrackActions(library: library, track: track) }.rowCanvas()
            }
            if !tracks.isEmpty {
                Text("Selección de artistas representativos del género; no es un catálogo completo del género. Audio: YouTube.")
                    .font(.caption2).foregroundStyle(.secondary).rowCanvas()
            }
        }
        .listStyle(.plain).canvas().navigationTitle(genre).tint(accent)
        .task { await load() }
    }
    private func load() async {
        loading = true; failure = nil
        guard let artists = Self.seeds[genre] else {
            failure = "Este género no tiene selección todavía."
            loading = false
            return
        }
        var ordered: [(Int, OnlineTrack)] = []
        await withTaskGroup(of: (Int, OnlineTrack?).self) { group in
            for (index, artist) in artists.enumerated() {
                group.addTask {
                    let hits = try? await OnlineCatalog.shared.search(artist + " canciones", source: .youtube)
                    // Solo se acepta una pista cuyo CANAL corresponde al artista semilla
                    // (normalización a letras/números: «BadBunnyVEVO» == «Bad Bunny»).
                    let wanted = String(ArtistCredit.key(artist).filter { $0.isLetter || $0.isNumber })
                    return (index, hits?.first { track in
                        !track.looksLikeVideo && String(StreamingSearchModel.channelKey(track.artist).filter { $0.isLetter || $0.isNumber }) == wanted
                    })
                }
            }
            for await pair in group { if let track = pair.1 { ordered.append((pair.0, track)) } }
        }
        // Deduplicada por id: dos artistas semilla pueden devolver la misma colaboración.
        var seenIDs = Set<String>()
        tracks = ordered.sorted { $0.0 < $1.0 }.map { $0.1 }.filter { seenIDs.insert($0.id).inserted }
        if tracks.isEmpty { failure = "No se pudo cargar música de este género ahora. Prueba a reintentar." }
        let likely = Array(tracks.prefix(2))
        Task { for item in likely { await OnlineCatalog.shared.prefetch(item) } }
        loading = false
    }
}

// MARK: - 3.2 beta 2: streaming inside Buscar (same sections as the library results)

/// One search for the streaming results of Buscar. The text comes from the Buscar field; the results appear in the same
/// screen as sections (best result, artists, albums, songs, playlists), not as a separate block with its own title.
/// 3.2.3 (revisión 2): contador global de intención de reproducción. Cada inicio (canción local,
/// stream online, radio) lo incrementa; una carga asíncrona pendiente —p. ej. el play de una lista
/// del catálogo— solo reproduce si el contador no cambió desde el toque: nunca pisa una elección
/// más reciente. Sin actor: se llama desde MusicLibrary y RadioPlayer, que no son @MainActor.
enum PlaybackIntent {
    private static let lock = NSLock()
    private static var counter = 0
    static var epoch: Int { lock.lock(); defer { lock.unlock() }; return counter }
    static func bump() { lock.lock(); counter &+= 1; lock.unlock() }
}
/// 3.2.3: el filtro vive en un almacén pequeño propio: observar StreamingSearchModel entero desde
/// la raíz re-renderizaba todo ContentView con el progreso de cada búsqueda (lag de historial).
@MainActor final class StreamingFilterStore: ObservableObject {
    static let shared = StreamingFilterStore()
    @Published var filter: OnlineFilter = .all
}
@MainActor final class StreamingSearchModel: ObservableObject {
    static let shared = StreamingSearchModel()
    @Published private(set) var query = ""
    @Published private(set) var tracks: [OnlineTrack] = []
    @Published private(set) var artists: [CatalogArtist] = []
    @Published private(set) var albums: [ArtistAlbum] = []
    @Published private(set) var playlists: [PublicPlaylist] = []
    @Published private(set) var searching = false
    @Published private(set) var failure: String?
    /// 3.2.3: proxy al almacén pequeño; quien solo necesita el filtro observa SOLO StreamingFilterStore.
    var filter: OnlineFilter {
        get { StreamingFilterStore.shared.filter }
        set { StreamingFilterStore.shared.filter = newValue }
    }
    /// Songs first: videos (clips, lives, long uploads) are not shown as songs unless the "Vídeos" filter is chosen.
    /// If nothing looks like a song, everything is shown so the list is never empty because of the heuristic.
    var songTracks: [OnlineTrack] {
        let songs = tracks.filter { !$0.looksLikeVideo }
        return songs.isEmpty ? tracks : songs
    }
    /// YouTube channel names often carry "- Topic" or "VEVO"; the artist comparison ignores them.
    nonisolated static func channelKey(_ name: String) -> String {
        var text = name
        for suffix in [" - Topic", "VEVO", "Vevo", " Official", " Oficial"] { text = text.replacingOccurrences(of: suffix, with: "") }
        return ArtistCredit.key(text)
    }
    /// 3.2.4 (petición suya, con captura): el catálogo de artistas devuelve también COLABORACIONES
    /// puntuales como si fueran perfiles («Ozuna, Kevin Roldan, Mambo Kingz & DJ Luian», con la
    /// portada del single por foto; comprobado contra la API en vivo). No son el artista y tapaban
    /// al real en el carrusel. Regla: un nombre con varias partes solo se muestra si la búsqueda
    /// nombra la colaboración COMPLETA (todas las partes); buscando a uno sale el suyo. Los grupos
    /// que son UN solo acto («Simon & Garfunkel») no se dividen nunca (ArtistCredit.names).
    nonisolated static func coversFullCredit(_ query: String, artistName: String) -> Bool {
        let parts = ArtistCredit.names(artistName)
        guard parts.count > 1 else { return true }
        let queryKey = ArtistCredit.key(query)
        if queryKey == ArtistCredit.key(artistName) { return true }
        let queryWords = Set(queryKey.split(separator: " ").map(String.init))
        return parts.allSatisfy { part in
            let words = ArtistCredit.key(part).split(separator: " ").map(String.init)
            return !words.isEmpty && words.allSatisfy(queryWords.contains)
        }
    }
    private func clear() { tracks = []; artists = []; albums = []; playlists = []; failure = nil }
    /// 3.2 beta 5: relevancia estable por grupos (0 = pertinente y del propio artista, 1 = pertinente,
    /// 2 = del propio artista pero no pertinente, 3 = resto), sin alterar el orden de YouTube dentro
    /// de cada grupo. La insignia no prueba identidad: solo desempata entre resultados pertinentes.
    static func ranked(_ tracks: [OnlineTrack], query: String) -> [OnlineTrack] {
        let key = ArtistCredit.key(query)
        func group(_ track: OnlineTrack) -> Int {
            // La PERTINENCIA manda: la insignia (canal oficial / "- Topic") solo ordena ENTRE resultados
            // que tienen que ver con la búsqueda; una insignia sin relación no se cuela delante.
            let own = track.officialArtist == true || track.isSong == true || track.artist.hasSuffix("- Topic")
            let relevant = !key.isEmpty && (channelKey(track.artist) == key || ArtistCredit.key(track.title).contains(key))
            switch (relevant, own) {
            case (true, true): return 0
            case (true, false): return 1
            case (false, true): return 2
            case (false, false): return 3
            }
        }
        return tracks.enumerated().sorted { first, second in
            let a = group(first.element), b = group(second.element)
            return a == b ? first.offset < second.offset : a < b
        }.map(\.element)
    }
    private func remember(_ text: String) {
        let raw = UserDefaults.standard.string(forKey: "online.recent") ?? ""
        var list = raw.split(separator: "\n").map(String.init).filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        list.insert(text, at: 0)
        UserDefaults.standard.set(list.prefix(8).joined(separator: "\n"), forKey: "online.recent")
    }
    func run(_ raw: String) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { query = ""; clear(); searching = false; filter = .all; return }
        if text == query, !searching, !(tracks.isEmpty && artists.isEmpty && albums.isEmpty) { return }
        if text != query { clear() }
        query = text; searching = true; failure = nil
        // The Buscar field already waits for a pause in typing; this small wait only absorbs quick edits.
        do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
        defer { if !Task.isCancelled, query == text { searching = false } }
        async let artistsTask = ArtistDirectory.shared.search(text)
        async let albumsTask = PublicAlbumCatalog.searchAlbums(text)
        async let listsTask = OnlineCatalog.shared.publicPlaylists(text)
        do {
            let found = try await OnlineCatalog.shared.searchSongsAndVideos(text, source: .youtube)
            guard !Task.isCancelled, query == text else { return }
            // 3.2 beta 5: orden por relevancia — primero el audio del propio artista (canal con insignia
            // oficial o "- Topic") y las coincidencias de título/canal con lo escrito; se conserva el orden
            // de YouTube dentro de cada grupo. Cambia el ORDEN, no qué se muestra: no se afirma identidad
            // más allá de las insignias que devuelve el canal.
            tracks = Self.ranked(found, query: text)
            remember(text)
        } catch { if !Task.isCancelled, query == text { failure = error.localizedDescription } }
        let people = await artistsTask
        guard !Task.isCancelled, query == text else { return }
        artists = people
        let records = try? await albumsTask
        let lists = try? await listsTask
        guard !Task.isCancelled, query == text else { return }
        albums = records ?? []; playlists = Array((lists ?? []).prefix(8))
        // The first songs of the best result are resolved ahead so tapping one starts sooner.
        let ahead = Array(tracks.prefix(3))
        Task { for track in ahead { await OnlineCatalog.shared.prefetch(track) } }
    }
}

@MainActor private func streamingSearchChips(model: StreamingSearchModel, accent: Color) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
            ForEach(OnlineFilter.allCases, id: \.self) { option in
                Button { Haptics.select(); model.filter = option } label: {
                    HStack(spacing: 4) {
                        if model.filter == option { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                        Text(option.rawValue).font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(model.filter == option ? Color.black : Color.primary)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(model.filter == option ? accent : Color(white: 0.16), in: Capsule())
                }.buttonStyle(MusixPressStyle()).accessibilityAddTraits(model.filter == option ? .isSelected : [])
            }
        }.padding(.horizontal, 16)
    }
}

/// Top of the Buscar results: filters, the best result as an artist card with its popular songs, and play buttons.
struct StreamingSearchTop: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var model = StreamingSearchModel.shared
    @ObservedObject private var filterStore = StreamingFilterStore.shared
    let accent: Color
    let query: String
    /// 3.2 beta 4: el «Resultado principal» compara TAMBIEN tu biblioteca. No hay prioridad fija por
    /// origen: gana la coincidencia exacta de nombre/titulo; si biblioteca y catalogo empatan en
    /// exacta, se muestran AMBAS tarjetas con sus atributos (cada una abre su destino real; no se
    /// fusionan identidades ni discografias).
    let localArtistHits: [String]
    let localArtistGroups: [String: [Song]]
    let localAlbumHits: [String]
    let localAlbumGroups: [String: [Song]]
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    private var queryKey: String { ArtistCredit.key(query) }
    // 3.2 beta 5: entre homónimos exactos se elige el de MÁS fans; el primero de la lista puede ser
    // un homónimo sin oyentes (comprobado contra la API: «rosalia» da 3 antes que ROSALÍA).
    // 3.2.4 (captura suya): la ficha principal tampoco puede ser una colaboración ajena a la búsqueda.
    private var catalogPool: [CatalogArtist] { model.artists.filter { StreamingSearchModel.coversFullCredit(query, artistName: $0.name) } }
    private var bestExact: CatalogArtist? { catalogPool.filter { ArtistCredit.key($0.name) == queryKey }.max(by: { $0.fans < $1.fans }) }
    private var bestPartial: CatalogArtist? { catalogPool.filter { ArtistCredit.key($0.name).contains(queryKey) || queryKey.contains(ArtistCredit.key($0.name)) }.max(by: { $0.fans < $1.fans }) }
    /// Si tu biblioteca ya empata en exacta, una coincidencia parcial del catalogo no ocupa la ficha.
    /// 3.2.4 (petición suya): un nombre INCOMPLETO puede ser a la vez el nombre exacto de otro artista
    /// pequeño («rosali» es el nombre real de RosaLi y el principio de ROSALÍA; comprobado contra la
    /// API). Si la coincidencia parcial tiene muchos más seguidores (x50 y al menos 100 mil), es casi
    /// seguro la que buscabas y encabeza la ficha; la exacta pequeña sigue en la sección Artistas.
    private var best: CatalogArtist? {
        if let exact = bestExact {
            if let partial = bestPartial, partial.id != exact.id, partial.fans >= 100_000, partial.fans >= exact.fans * 50 { return partial }
            return exact
        }
        return localArtistExact == nil ? bestPartial : nil
    }
    private var bestAlbumExact: ArtistAlbum? {
        guard queryKey.count >= 3 else { return nil }
        return model.albums.first(where: { ArtistCredit.key($0.title) == queryKey })
    }
    private var bestAlbumPartial: ArtistAlbum? {
        guard queryKey.count >= 3 else { return nil }
        return model.albums.first(where: { ArtistCredit.key($0.title).hasPrefix(queryKey) || (queryKey.count >= 6 && ArtistCredit.key($0.title).contains(queryKey)) })
    }
    private var bestAlbum: ArtistAlbum? { bestAlbumExact ?? (localAlbumExact == nil ? bestAlbumPartial : nil) }
    private var localArtistExact: String? { localArtistHits.first(where: { ArtistCredit.key($0) == queryKey }) }
    private var localAlbumExact: String? {
        guard queryKey.count >= 3 else { return nil }
        return localAlbumHits.first(where: { ArtistCredit.key(localAlbumGroups[$0]?.first?.album ?? "") == queryKey })
    }
    private func songs(of artist: CatalogArtist) -> [OnlineTrack] {
        let key = ArtistCredit.key(artist.name)
        let pool = model.songTracks
        let own = pool.filter { track in
            StreamingSearchModel.channelKey(track.artist) == key
                || ArtistCredit.names(track.artist).contains { ArtistCredit.key($0) == key }
                || StreamingSearchModel.channelKey(track.artist).contains(key)
        }
        // Official "Topic" channels first: they are the artist's own audio.
        let ordered = own.sorted { ($0.officialArtist == true || $0.artist.hasSuffix("- Topic")) && !($1.officialArtist == true || $1.artist.hasSuffix("- Topic")) }
        return ordered.isEmpty ? Array(pool.prefix(8)) : ordered
    }
    /// 3.2 beta 5: hay ficha principal cuando cualquiera de las cuatro tarjetas de abajo va a aparecer.
    private var hasTopHit: Bool {
        let albumHit = model.filter == .all && (localAlbumExact != nil || bestAlbum != nil)
        let artistHit = (model.filter == .all || model.filter == .artists) && (localArtistExact != nil || best != nil)
        return albumHit || artistHit
    }
    private let topHitRowInsets = EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16)
    /// 3.2 beta 5 (diseño A): ficha «Resultado principal» — tarjeta oscura redondeada con arte grande,
    /// título y atributos; las pastillas Reproducir/Aleatorio van debajo cuando la ficha tiene canciones
    /// propias aquí (artista o álbum de tu biblioteca, artista del catálogo). El álbum del catálogo no
    /// tiene canciones cargadas en esta pantalla: sus botones siguen dentro de su página, como antes.
    @ViewBuilder
    private func topHitCard<Dest: View, Art: View, Buttons: View>(@ViewBuilder destination: () -> Dest, @ViewBuilder art: () -> Art, title: String, subtitle: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // 3.2 beta 5: el destino envuelve SOLO la zona arte+texto; los botones van FUERA del enlace
            // (un botón dentro de un NavigationLink puede absorber el toque o navegar a la vez).
            NavigationLink { destination() } label: {
                HStack(spacing: 16) {
                    art()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.title3.weight(.bold)).lineLimit(2)
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            buttons()
        }
        .padding(16)
        .background(Color(white: 0.106), in: RoundedRectangle(cornerRadius: 16))
    }
    @ViewBuilder
    private func playShuffleButtons(play: @escaping () -> Void, shuffle: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button(action: play) {
                Label("Reproducir", systemImage: "play.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 11).background(accent, in: Capsule())
            }.buttonStyle(.borderless)
            Button(action: shuffle) {
                Label("Aleatorio", systemImage: "shuffle").font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 11).background(Color(white: 0.2), in: Capsule())
            }.buttonStyle(.borderless)
        }
    }
    var body: some View {
        Group {
            streamingSearchChips(model: model, accent: accent)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
            if hasTopHit {
                Text("Resultado principal").font(.title2.weight(.bold))
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                    .listRowSeparator(.hidden).listRowBackground(Color.black)
            }
            if let albumKey = localAlbumExact, model.filter == .all, let songs = localAlbumGroups[albumKey], let first = songs.first {
                topHitCard(destination: {
                    DetailSongScreen(library: library, title: first.album ?? L("Sin álbum"), groupKey: albumKey, isAlbum: true, accent: accent,
                                     openPlayer: openPlayer, delete: delete).miniPlayerInset()
                }, art: { CoverView(image: library.artwork[first.id], size: 112, accent: accent) },
                           title: first.album ?? L("Sin álbum"),
                           subtitle: "Álbum · " + first.displayArtist + " · " + LF("%lld canciones", songs.count) + " · " + L("Tu biblioteca")) {
                    // 3.2 beta 5: las canciones del álbum ya están en la biblioteca, así que la ficha
                    // gana Reproducir/Aleatorio directos (antes solo dentro de la pantalla del álbum).
                    playShuffleButtons(play: {
                        Haptics.select(); library.shuffle = false; library.play(first, in: songs); openPlayer()
                    }, shuffle: {
                        Haptics.select(); let mixed = songs.shuffled(); if let firstMixed = mixed.first { library.play(firstMixed, in: mixed) }; openPlayer()
                    })
                }.listRowInsets(topHitRowInsets).listRowSeparator(.hidden).listRowBackground(Color.black)
            }
            if let album = bestAlbum, model.filter == .all {
                topHitCard(destination: {
                    ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil).miniPlayerInset()
                }, art: { OnlineCover(url: album.artworkURL, image: nil, size: 112, accent: accent) },
                           title: album.title,
                           subtitle: "Álbum · " + album.artist + (album.year.isEmpty ? "" : " · " + album.year)) {
                    EmptyView()
                }.listRowInsets(topHitRowInsets).listRowSeparator(.hidden).listRowBackground(Color.black)
            }
            if let artistKey = localArtistExact, model.filter == .all || model.filter == .artists {
                let songs = localArtistGroups[artistKey] ?? []
                topHitCard(destination: {
                    DetailSongScreen(library: library, title: artistKey, groupKey: artistKey, isAlbum: false, accent: accent,
                                     openPlayer: openPlayer, delete: delete).miniPlayerInset()
                }, art: { ArtistPhotoView(name: artistKey, songs: songs, fallback: songs.first.flatMap { library.artwork[$0.id] }, size: 112, accent: accent) },
                           title: artistKey,
                           subtitle: "Artista · " + LF("%lld canciones", songs.count) + " · " + L("Tu biblioteca") + " · " + L("Offline")) {
                    // 3.2 beta 5: artista local con Reproducir/Aleatorio directos (sus canciones ya están aquí).
                    playShuffleButtons(play: {
                        Haptics.select(); library.shuffle = false; if let firstSong = songs.first { library.play(firstSong, in: songs) }; openPlayer()
                    }, shuffle: {
                        Haptics.select(); let mixed = songs.shuffled(); if let firstMixed = mixed.first { library.play(firstMixed, in: mixed) }; openPlayer()
                    })
                }.listRowInsets(topHitRowInsets).listRowSeparator(.hidden).listRowBackground(Color.black)
            }
            if let artist = best {
                let top = songs(of: artist)
                // 3.2.3 (revisión): la ficha de artista responde a Todo/Artistas, pero sus canciones
                // populares también deben verse con el filtro Canciones: fuera del gate de la ficha.
                if model.filter == .all || model.filter == .artists {
                topHitCard(destination: {
                    OnlineArtistScreen(library: library, playback: library.online, name: artist.name, accent: accent).miniPlayerInset()
                }, art: { ArtistAvatar(name: artist.name, url: artist.pictureURL, size: 112, accent: accent) },
                           title: artist.name,
                           subtitle: "Artista") {
                    // 3.2 beta 5: mismas acciones Reproducir/Aleatorio de antes, ahora dentro de la ficha;
                    // como antes, solo aparecen cuando hay canciones populares que reproducir.
                    if top.isEmpty {
                        EmptyView()
                    } else {
                        playShuffleButtons(play: {
                            Haptics.select(); library.shuffle = false; if let first = top.first { library.startOnline(first, list: top) }
                        }, shuffle: {
                            Haptics.select(); if let first = top.randomElement() { library.startOnline(first, list: top.shuffled()) }
                        })
                    }
                }.listRowInsets(topHitRowInsets).listRowSeparator(.hidden).listRowBackground(Color.black)
                }
                if !top.isEmpty, model.filter == .all || model.filter == .songs {
                    Section {
                        ForEach(Array(top.prefix(4))) { track in
                            OnlineRow(library: library, playback: library.online, track: track, results: top, accent: accent)
                                .contextMenu { StreamingTrackActions(library: library, track: track) }
                                .rowCanvas()
                        }
                    } header: { Text("Canciones populares") }.headerProminence(.increased)
                }
            }
        }
        .task(id: query) { await model.run(query) }
    }
}

/// The streaming part of the results below the library sections: the other artists, albums, songs and playlists.
struct StreamingSearchRest: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var model = StreamingSearchModel.shared
    @ObservedObject private var filterStore = StreamingFilterStore.shared
    let accent: Color
    let query: String
    /// True when nothing in the library matched, so an empty streaming result means there is nothing at all.
    let localEmpty: Bool
    private var restArtists: [CatalogArtist] {
        let key = ArtistCredit.key(query)
        // 3.2.4 (captura suya): fuera las colaboraciones que no nombra la búsqueda completa.
        let pool = model.artists.filter { StreamingSearchModel.coversFullCredit(query, artistName: $0.name) }
        let exact = pool.filter { ArtistCredit.key($0.name) == key }.max(by: { $0.fans < $1.fans })
        let partial = pool.filter { ArtistCredit.key($0.name).contains(key) || key.contains(ArtistCredit.key($0.name)) }.max(by: { $0.fans < $1.fans })
        // 3.2.4: la misma regla que la tarjeta principal (un parcial con muchos más fans gana a un
        // exacto pequeño) para que el artista destacado no salga repetido en la sección.
        var chosen = exact ?? partial
        if let exact, let partial, partial.id != exact.id, partial.fans >= 100_000, partial.fans >= exact.fans * 50 { chosen = partial }
        return pool.filter { $0.id != chosen?.id }
    }
    private var shownTracks: [OnlineTrack] {
        switch model.filter {
        case .all, .songs: return model.songTracks
        case .videos: return model.tracks.filter { $0.looksLikeVideo }
        case .artists: return []
        }
    }
    var body: some View {
        Group {
            if (model.filter == .all || model.filter == .artists) && !restArtists.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: MusixTile.gap) {
                            ForEach(restArtists) { artist in
                                NavigationLink { OnlineArtistScreen(library: library, playback: library.online, name: artist.name, accent: accent).miniPlayerInset() } label: {
                                    VStack(spacing: 8) {
                                        ArtistAvatar(name: artist.name, url: artist.pictureURL, size: MusixTile.circle, accent: accent)
                                        Text(artist.name).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                                    }.frame(width: MusixTile.circle)
                                }.buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
                } header: { Text("Artistas") }.headerProminence(.increased)
            }
            if model.filter == .all && !model.albums.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(model.albums.prefix(12)) { album in
                                NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil).miniPlayerInset() } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        OnlineCover(url: album.artworkURL, image: nil, size: MusixTile.square, accent: accent)
                                        Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }.frame(width: MusixTile.square, alignment: .leading)
                                }.buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
                } header: { Text("Álbumes") }.headerProminence(.increased)
            }
            if !shownTracks.isEmpty {
                Section {
                    ForEach(Array(shownTracks.prefix(model.filter == .all ? 12 : 50))) { track in
                        OnlineRow(library: library, playback: library.online, track: track, results: shownTracks, accent: accent)
                            .contextMenu { StreamingTrackActions(library: library, track: track) }
                            .rowCanvas()
                    }
                } header: { Text(model.filter == .videos ? "Vídeos" : "Canciones") }.headerProminence(.increased)
            }
            if model.filter == .all && !model.playlists.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(model.playlists) { list in
                                NavigationLink { PublicPlaylistScreen(library: library, playback: library.online, playlist: list, accent: accent) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        OnlineCover(url: list.artworkURL, image: nil, size: MusixTile.square, accent: accent)
                                        Text(list.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        Text(list.owner).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }.frame(width: MusixTile.square, alignment: .leading)
                                }.buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
                } header: { Text("Listas") }.headerProminence(.increased)
            }
            if model.searching && model.tracks.isEmpty && model.artists.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }.rowCanvas()
            } else if let message = model.failure, model.tracks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                    Button("Reintentar") { Task { await model.run(query) } }.font(.caption.weight(.semibold)).foregroundStyle(accent)
                }.rowCanvas()
            } else if !model.searching && localEmpty && model.tracks.isEmpty && model.artists.isEmpty && model.albums.isEmpty && model.playlists.isEmpty {
                Text("Sin resultados.").foregroundStyle(.secondary).rowCanvas()
            }
        }
    }
}

/// Buscar with an empty field: recent searches and streaming genres to browse (the library genres follow below).
struct StreamingSearchHome: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    var pick: (String) -> Void
    var openPlayer: () -> Void
    @AppStorage("online.recent") private var recentRaw = ""
    private var recents: [String] { recentRaw.split(separator: "\n").map(String.init) }
    private let genres: [(String, Double)] = [("Reggaeton", 0.05), ("Pop", 0.92), ("Rock", 0.0), ("Hip hop", 0.10), ("Latino", 0.14),
                                              ("Electrónica", 0.72), ("Indie", 0.35), ("Lofi", 0.08), ("Clásica", 0.58)]
    var body: some View {
        Group {
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Búsquedas recientes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Borrar") { Haptics.tap(); recentRaw = "" }.font(.caption.weight(.semibold)).foregroundStyle(accent).buttonStyle(.borderless)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recents, id: \.self) { item in
                                Button { Haptics.select(); pick(item) } label: {
                                    Label(item, systemImage: "clock.arrow.circlepath").font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 12).padding(.vertical, 8).background(Color(white: 0.16), in: Capsule())
                                }.buttonStyle(MusixPressStyle())
                            }
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)).listRowSeparator(.hidden).listRowBackground(Color.black)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Explorar").font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(genres, id: \.0) { genre in
                            NavigationLink { StreamingGenreScreen(library: library, genre: genre.0, accent: accent, openPlayer: openPlayer).miniPlayerInset() } label: {
                                ZStack(alignment: .bottomLeading) {
                                    RoundedRectangle(cornerRadius: 12).fill(Color(hue: genre.1, saturation: 0.5, brightness: 0.58))
                                    Text(genre.0).font(.title3.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6).padding(14)
                                }.frame(width: 170, height: 96)
                            }.buttonStyle(MusixPressStyle())
                        }
                    }
                }
                NavigationLink { PublicPlaylistExplorer(library: library, playback: library.online, accent: accent).miniPlayerInset() } label: {
                    Label("Explorar playlists", systemImage: "music.note.list")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(MusixPressStyle())
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)).listRowSeparator(.hidden).listRowBackground(Color.black)
        }
    }
}

// MARK: - 3.2.4 (petición suya, función recuperada de 3.0.0 Alpha 7-9): reducción de voz en streaming (MTAudioProcessingTap, API pública)

/// Clave + firma de contenido vinculadas a UN item concreto; viajan por clientInfo del tap.
private final class VocalTapKeyBox {
    let key: String
    let signature: String
    init(_ key: String, signature: String) { self.key = key; self.signature = signature }
}

/// Estado por tap: el corazón DSP compartido con el motor local, la clave de SU item (4º pase:
/// un callback viejo nunca puede restar voz de la pista nueva, porque no lee ninguna global) y
/// las caches PROPIAS de este hilo de audio.
private final class VocalTapStorage {
    let key: String
    let signature: String
    let boxRef: UnsafeMutableRawPointer?
    let core = VocalKaraokeCore()
    var cachedLevel: Float = 0
    init(key: String, signature: String, boxRef: UnsafeMutableRawPointer?) {
        self.key = key; self.signature = signature; self.boxRef = boxRef
    }
}

enum VocalStreamTap {
    /// Pista de streaming en curso (identidad del RECURSO: fuente + id, nunca el título) y su URL
    /// resuelta, publicadas desde el hilo principal. La URL firmada solo vive en memoria y sirve
    /// para la descarga del precompute; NO se persiste como identidad.
    private static var keyLock = os_unfair_lock()
    private static var idStored = ""
    private static var urlStored: URL?
    static func setCurrent(streamID: String, url: URL?) {
        os_unfair_lock_lock(&keyLock)
        idStored = streamID
        urlStored = url
        os_unfair_lock_unlock(&keyLock)
    }
    /// 3.4.6: true cuando la pista en streaming ya resolvió su URL y se puede preparar la voz.
    static var hasCurrent: Bool {
        os_unfair_lock_lock(&keyLock); defer { os_unfair_lock_unlock(&keyLock) }
        return !idStored.isEmpty && urlStored != nil
    }
    static func clearCurrent() {
        os_unfair_lock_lock(&keyLock)
        idStored = ""; urlStored = nil
        os_unfair_lock_unlock(&keyLock)
    }
    /// Al subir el nivel con streaming sonando: prepara el artefacto de ESTA pista (descarga del
    /// MISMO recurso resuelto a temporal privado + render local), una sola vez por pista.
    static func ensureForCurrentLevel() {
        os_unfair_lock_lock(&keyLock)
        let id = idStored; let url = urlStored
        os_unfair_lock_unlock(&keyLock)
        guard !id.isEmpty, let url, VocalKaraokeLevel.shared.currentLevel() > 0.001 else { return }
        VocalVoiceStore.shared.ensureStream(trackID: id, url: url)
    }
    /// 3.4 (petición suya, «va muy lento»): prepara la voz de la pista en curso SIN exigir nivel > 0.
    /// Se llama al abrir el control de voz: para cuando el usuario arrastra, la descarga y el render
    /// suelen haber terminado. La store deduplica por firma, así que no repite trabajo.
    static func prepareCurrent() {
        os_unfair_lock_lock(&keyLock)
        let id = idStored; let url = urlStored
        os_unfair_lock_unlock(&keyLock)
        guard !id.isEmpty, let url else { return }
        VocalVoiceStore.shared.ensureStream(trackID: id, url: url)
    }
    /// AudioMix con el tap para la pista de audio del item; nil si no se puede (se reproduce sin efecto).
    /// La clave del artefacto de ESTE item viaja en clientInfo y queda fijada en su storage.
    static func makeMix(for asset: AVAsset, voiceKey: String, voiceSignature: String) async -> AVAudioMix? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let box = VocalTapKeyBox(voiceKey, signature: voiceSignature)
        var callbacks = MTAudioProcessingTapCallbacks(version: kMTAudioProcessingTapCallbacksVersion_0,
                                                      clientInfo: Unmanaged.passRetained(box).toOpaque(), // se equilibra en tapFinalize
                                                      init: tapInit,
                                                      finalize: tapFinalize,
                                                      prepare: tapPrepare,
                                                      unprepare: tapUnprepare,
                                                      process: tapProcess)
        // SDK actual: tapOut ya viene como MTAudioProcessingTap? gestionado (sin Unmanaged; la regla
        // "Create" la equilibra Swift al soltar la variable; el mix además lo retiene).
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) == noErr, let tap else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    private static let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
        // clientInfo llega OPCIONAL desde el API de C: sin caja propia el tap queda sin clave y
        // hace paso directo (fallo abierto, nunca resta voz de otra pista).
        guard let clientInfo else {
            storageOut.pointee = Unmanaged.passRetained(VocalTapStorage(key: "", signature: "", boxRef: nil)).toOpaque()
            return
        }
        let box = Unmanaged<VocalTapKeyBox>.fromOpaque(clientInfo).takeUnretainedValue()
        storageOut.pointee = Unmanaged.passRetained(VocalTapStorage(key: box.key, signature: box.signature, boxRef: clientInfo)).toOpaque()
    }
    private static let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
        let storage = Unmanaged<VocalTapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeRetainedValue()
        if let boxRef = storage.boxRef {
            Unmanaged<VocalTapKeyBox>.fromOpaque(boxRef).release() // equilibra passRetained de makeMix
        }
    }
    private static let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, maxFrames, format in
        let storage = Unmanaged<VocalTapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        storage.core.prepare(format: format.pointee, maxFrames: AVAudioFrameCount(maxFrames))
    }
    private static let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
        let storage = Unmanaged<VocalTapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        storage.core.teardown()
    }
    private static let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
        let storage = Unmanaged<VocalTapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        var timeRange = CMTimeRange()
        // Revisión 3.2.4: se declaran los frames REALMENTE obtenidos y se reenvían los indicadores
        // del origen (inicio/fin de flujo), como pide el contrato del tap. Antes se declaraban
        // siempre los frames pedidos aunque GetSourceAudio diera menos o fallara: basura audible.
        var got: CMItemCount = 0
        var sourceFlags = MTAudioProcessingTapFlags()
        if MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, &sourceFlags, &timeRange, &got) == noErr, got > 0 {
            // Revisión 3.2.4 (4ª arquitectura): la posición es timeRange.start del buffer ACTUAL
            // convertido a frames del artefacto (mismo recurso descargado completo: misma tasa y
            // mismo origen temporal que lo que AVPlayer decodifica). Nivel 0 no depende del
            // artefacto. Sin artefacto listo: suena intacto y la UI muestra "Preparando voz...".
            let level = VocalKaraokeLevel.shared.levelForRender(cache: &storage.cachedLevel)
            if level > 0.001, timeRange.start.isNumeric, !storage.key.isEmpty,
               let track = VocalVoiceStore.shared.voiceForRender(storage.key, expected: storage.signature) {
                let startFrame = Int((timeRange.start.seconds * track.rate).rounded())
                storage.core.mix(bufferList, frameCount: AVAudioFrameCount(got),
                                 startFrame: startFrame, level: level, track: track)
            }
        }
        flagsOut.pointee = sourceFlags
        framesOut.pointee = got
    }
}
