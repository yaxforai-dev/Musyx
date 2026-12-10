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
import JavaScriptCore
import CryptoKit
import WebKit

enum OnlineSource: String, Codable, CaseIterable, Sendable { case youtube = "YouTube"; case audius = "Audius"; case podcast = "Podcast" }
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
    /// b233 (punto 10): la carátula que no falla nunca para pistas de YouTube (la del propio vídeo
    /// en i.ytimg.com). Se usa solo como último recurso si la miniatura de YouTube Music no carga.
    var ytThumbFallback: URL? { source == .youtube ? URL(string: "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg") : nil }
    /// 3.4.9: true SOLO si YouTube Music lo devolvió como «canción» (musicVideoType ATV, pista de audio). Nunca se deduce del título.
    var isSong: Bool? = nil
    /// 4.0.0 build 3: true SOLO si YouTube Music marcó la pista con su insignia «E» (MUSIC_EXPLICIT_BADGE). Nunca se deduce del título.
    var explicit: Bool? = nil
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

// MARK: - b227: poToken (comprobante «no-bot» de YouTube) generado EN EL DISPOSITIVO, sin cuenta.
// Puerto de BotGuardClient de SmartTubeIOS (https://github.com/milika/SmartTubeIOS, MIT), que a su vez
// refleja BgUtils (https://github.com/LuanRT/BgUtils, MIT): 1) reto BotGuard de la API WAA de Google,
// 2) intérprete JS en un JSContext (JavaScriptCore), 3) respuesta → token de integridad (GenerateIT),
// 4) token «websafe» listo o acuñado con el videoId. Se quita el logging del original; lo demás igual.

// MARK: - BotGuardError

enum BotGuardError: Error, CustomStringConvertible {
    case challengeFailed(String)
    case challengeParseError(String)
    case jsFailed(String)
    case integrityTokenFailed(String)
    case mintFailed(String)

    var description: String {
        switch self {
        case .challengeFailed(let m):       "BotGuard challenge fetch failed: \(m)"
        case .challengeParseError(let m):   "BotGuard challenge parse error: \(m)"
        case .jsFailed(let m):              "BotGuard JS error: \(m)"
        case .integrityTokenFailed(let m):  "BotGuard integrity token failed: \(m)"
        case .mintFailed(let m):            "BotGuard mint failed: \(m)"
        }
    }
}

// MARK: - BotGuardClient

/// Generates YouTube Proof-of-Origin (PO) tokens on-device using JavaScriptCore.
///
/// The BotGuard attestation pipeline mirrors https://github.com/LuanRT/BgUtils (MIT):
/// 1. Fetch the BotGuard challenge (interpreter JS + program + globalName) from Google's WAA API.
/// 2. Execute the interpreter JS in a `JSContext`; call `vm.a(program, callback, …)` to load the program.
/// 3. Call `asyncSnapshotFn(callback, params)` → `botguardResponse` string.
/// 4. POST `botguardResponse` to WAA GenerateIT → `integrityTokenB64`.
/// 5. Call `webPoSignalOutput[0](integrityTokenBytes)` → minter → call minter with videoId bytes → base64 token.
///
/// All JSContext work and blocking network calls run on a dedicated serial `jsQueue` (a real OS thread).
/// Network calls use `URLSession.dataTask` + `DispatchSemaphore` — safe because `jsQueue` is not part of
/// Swift's cooperative concurrency thread pool.
final class PoTokenMinter: @unchecked Sendable {

    // MARK: - WAA API constants
    // Public API key used by YouTube's web client; from BgUtils / YouTube JS source.
    private static let waaAPIKey  = "AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw"
    // YouTube BotGuard request key (stable; from BgUtils examples).
    private static let requestKey = "O43z0dpjhgX20SCx4KAo"
    private static let waaCreateURL     = URL(string: "https://jnn-pa.googleapis.com/$rpc/google.internal.waa.v1.Waa/Create")!
    private static let waaGenerateITURL = URL(string: "https://jnn-pa.googleapis.com/$rpc/google.internal.waa.v1.Waa/GenerateIT")!

    // MARK: - Properties
    private let session: URLSession
    /// All JSContext access serialised on this queue. It is a real OS thread, so
    /// `DispatchSemaphore.wait()` inside blocks here does NOT block the Swift cooperative pool.
    private let jsQueue = DispatchQueue(label: "st.botguard.js", qos: .userInitiated)

    // MARK: - PO token cache
    // The websafeFallbackToken from GenerateIT is a generic attestation — not video-specific
    // — so it can be reused across sequential video loads within its TTL window.
    // PoTokenMinter es @unchecked Sendable; token() se espera
    // sequentially per video so concurrent mutation is benign in practice.
    private var cachedPoToken: String?
    private var cachedPoTokenExpiry: Date?

    /// Set at the end of mintSync so callers can inspect which path was taken after await token(for:).
    private(set) var lastRunHasMinter: Bool = false
    private(set) var lastRunIntegrityTokenLen: Int = 0

    // MARK: - Init

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Token

    func token(for videoId: String) async throws -> String {
        // Return cached token if still valid — websafeFallbackToken from GenerateIT is
        // not video-specific so it can be reused across sequential video loads.
        if let cached = cachedPoToken, let expiry = cachedPoTokenExpiry, Date() < expiry {
            let ttlRemaining = Int(expiry.timeIntervalSinceNow)
            return cached
        }


        // Phase 1 – fetch challenge (async Swift network call, off jsQueue).
        let challenge = try await fetchChallenge()

        // Phase 2–5 – run entirely on jsQueue to keep all JSValue references on one thread.
        let (token, ttl) = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(String, Int), Error>) in
            jsQueue.async {
                do {
                    let result = try self.runPipelineSync(challenge: challenge, videoId: videoId)
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }

        // Cache for reuse within the TTL window.
        cachedPoToken = token
        cachedPoTokenExpiry = Date().addingTimeInterval(TimeInterval(ttl > 0 ? ttl : 3600))

        return token
    }

    // MARK: - Challenge model

    private struct BotGuardChallenge {
        let interpreterJS: String
        let program: String
        let globalName: String
    }

    // MARK: - Phase 1: fetch challenge from WAA Create endpoint

    private func fetchChallenge() async throws -> BotGuardChallenge {
        var req = URLRequest(url: Self.waaCreateURL, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json+protobuf", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.waaAPIKey,              forHTTPHeaderField: "x-goog-api-key")
        req.setValue("grpc-web-javascript/0.1",   forHTTPHeaderField: "x-user-agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: [Self.requestKey])

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BotGuardError.challengeFailed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }

        // Log raw response for parse debugging (truncated to 300 chars)
        let rawPreview = String(data: data, encoding: .utf8).map { String($0.prefix(300)) } ?? "<binary>"

        guard let outer = try? JSONSerialization.jsonObject(with: data) as? [Any],
              outer.count >= 2 else {
            throw BotGuardError.challengeParseError("outer array missing")
        }

        // Current WAA Create format (BgUtils v3.2+): outer[1] is a scrambled base64 string.
        // Scrambling: each byte of the UTF-8 inner JSON had 97 subtracted (mod 256).
        // Descrambling: base64-decode → add 97 to every byte (mod 256) → UTF-8 → JSON-parse.
        if let scrambled = outer[1] as? String, !scrambled.isEmpty {
            do {
                return try await descrambleAndParse(scrambled)
            } catch {
            }
        }

        // Legacy format: outer[0] is the inner challenge array directly.
        if let candidate = outer[0] as? [Any], candidate.count >= 5 {
            do {
                return try await parseInnerArray(candidate)
            } catch {
            }
        }

        // Last resort: fetch interpreter from YouTube homepage player JS.
        let js = try await fetchInterpreterFromYouTube()
        return BotGuardChallenge(interpreterJS: js, program: "", globalName: "")
    }

    /// Descrambles a WAA Create scrambled challenge string and parses the resulting inner JSON array.
    ///
    /// The WAA API (BgUtils v3.2+) encodes the challenge data as follows:
    /// 1. Inner challenge array → UTF-8 JSON
    /// 2. Each byte `b` → `(b - 97) mod 256`  (subtract 97, wrapping)
    /// 3. Result → base64-encoded string stored as `outer[1]`
    ///
    /// To descramble: base64-decode → `map { $0 &+ 97 }` → UTF-8-decode → JSON-parse.
    private func descrambleAndParse(_ scrambled: String) async throws -> BotGuardChallenge {
        // Restore standard base64 padding (WAA response omits trailing '=')
        let rem = scrambled.count % 4
        let padded = rem == 0 ? scrambled : scrambled + String(repeating: "=", count: 4 - rem)
        guard let encoded = Data(base64Encoded: padded, options: .ignoreUnknownCharacters) else {
            throw BotGuardError.challengeParseError("descramble: base64 decode failed (len=\(scrambled.count))")
        }
        // Add 97 to each byte with wrapping arithmetic — mirrors JS: Uint8Array b + 97
        let descrambled = Data(encoded.map { $0 &+ 97 })
        guard let json = String(data: descrambled, encoding: .utf8) else {
            throw BotGuardError.challengeParseError("descramble: UTF-8 decode failed after unshift")
        }
        guard let inner = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else {
            throw BotGuardError.challengeParseError("descramble: inner JSON parse failed")
        }
        return try await parseInnerArray(inner)
    }

    /// Parses the inner BotGuard challenge array (after descrambling).
    ///
    /// Expected layout from BgUtils `DescrambledChallenge`:
    /// ```
    /// [ messageId, wrappedScript, wrappedUrl, interpreterHash, program, globalName, ?, clientExperimentsStateBlob ]
    /// ```
    /// - `wrappedScript` (`inner[1]`): `[Any]` — first non-empty `String` is inline VM JS
    /// - `wrappedUrl`    (`inner[2]`): `[Any]` — first non-empty `String` is URL to fetch VM JS from
    /// - `program`       (`inner[4]`): `String`
    /// - `globalName`    (`inner[5]`): `String`
    private func parseInnerArray(_ inner: [Any]) async throws -> BotGuardChallenge {
        guard inner.count >= 6 else {
            throw BotGuardError.challengeParseError("inner array too short (\(inner.count), need ≥6)")
        }
        let wrappedScript = inner[1] as? [Any] ?? []
        let wrappedUrl    = inner[2] as? [Any] ?? []
        let program       = inner[4] as? String ?? ""
        let globalName    = inner[5] as? String ?? ""
        guard !program.isEmpty else {
            throw BotGuardError.challengeParseError("program empty at inner[4]")
        }

        // Prefer inline JS from wrappedScript (avoids extra network round-trip)
        if let inlineJS = wrappedScript.compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) {
            return BotGuardChallenge(interpreterJS: inlineJS, program: program, globalName: globalName)
        }

        // Fall back to fetching interpreter JS from URL in wrappedUrl
        if let urlRaw = wrappedUrl.compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) {
            let js = try await fetchInterpreterJS(from: urlRaw)
            return BotGuardChallenge(interpreterJS: js, program: program, globalName: globalName)
        }

        throw BotGuardError.challengeParseError("no interpreter JS source in wrappedScript or wrappedUrl")
    }

    /// Fetches interpreter JS from a URL, or returns `raw` directly if it is inline JS.
    private func fetchInterpreterJS(from raw: String) async throws -> String {
        let urlStr = raw.hasPrefix("//") ? "https:\(raw)" : raw
        if let jsURL = URL(string: urlStr), jsURL.scheme != nil, jsURL.host != nil {
            let (jsData, _) = try await session.data(from: jsURL)
            let js = String(data: jsData, encoding: .utf8) ?? ""
            return js
        }
        return raw  // raw is inline JS
    }

    /// Fetches YouTube's current player JS by extracting the player URL from the homepage.
    /// Used as a fallback when the WAA Create binary proto parse cannot provide an interpreter URL.
    private func fetchInterpreterFromYouTube() async throws -> String {
        guard let homeURL = URL(string: "https://www.youtube.com/") else {
            throw BotGuardError.challengeParseError("YouTube homepage: invalid URL")
        }
        var homeReq = URLRequest(url: homeURL, timeoutInterval: 12)
        homeReq.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        let (htmlData, _) = try await session.data(for: homeReq)
        guard let html = String(data: htmlData, encoding: .utf8) else {
            throw BotGuardError.challengeParseError("YouTube homepage: invalid UTF-8")
        }
        // Match the player JS path: /s/player/<hash>/player_ias.vflset/<locale>/base.js
        let patterns = [
            #"["'](/s/player/[a-f0-9]+/player_ias\.vflset/[^"'/]+/base\.js)["']"#,
            #"src\s*=\s*["']([^"']*player[^"']*\.js)["']"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let range = Range(match.range(at: 1), in: html) {
                let path = String(html[range])
                let fullURL: String
                if path.hasPrefix("//")   { fullURL = "https:\(path)" }
                else if path.hasPrefix("http") { fullURL = path }
                else                       { fullURL = "https://www.youtube.com\(path)" }
                return try await fetchInterpreterJS(from: fullURL)
            }
        }
        throw BotGuardError.challengeParseError("YouTube homepage: player JS URL not found in HTML")
    }

    // MARK: - Binary Protobuf Helpers

    /// Reads a protobuf varint from `bytes` starting at `pos`.
    /// Returns (value, next_position) or nil on parse error / truncated input.
    private static func readVarint(from bytes: [UInt8], at pos: Int) -> (UInt64, Int)? {
        var result: UInt64 = 0
        var shift = 0
        var idx = pos
        while idx < bytes.count {
            let b = bytes[idx]; idx += 1
            result |= UInt64(b & 0x7F) << shift
            shift += 7
            if b & 0x80 == 0 { return (result, idx) }
            if shift >= 64 { return nil }
        }
        return nil
    }

    /// Parses a binary protobuf blob and returns a dict of `fieldNumber → raw Data`
    /// for every **length-delimited** (wire type 2) field encountered.
    /// Other wire types are skipped. Duplicate field numbers keep the last value.
    private static func readProtoFields(_ data: Data) -> [Int: Data] {
        let bytes = [UInt8](data)
        var pos = 0
        var fields: [Int: Data] = [:]

        while pos < bytes.count {
            guard let (tag, p1) = readVarint(from: bytes, at: pos) else { break }
            pos = p1
            let fieldNum = Int(tag >> 3)
            let wireType = Int(tag & 7)

            switch wireType {
            case 0:  // varint — skip
                guard let (_, p2) = readVarint(from: bytes, at: pos) else { return fields }
                pos = p2
            case 1:  // 64-bit — skip
                guard pos + 8 <= bytes.count else { return fields }
                pos += 8
            case 2:  // length-delimited — capture
                guard let (len, p2) = readVarint(from: bytes, at: pos) else { return fields }
                pos = p2
                let end = pos + Int(len)
                guard end <= bytes.count else { return fields }
                let startIdx = data.index(data.startIndex, offsetBy: pos)
                let endIdx   = data.index(data.startIndex, offsetBy: end)
                fields[fieldNum] = data[startIdx..<endIdx]
                pos = end
            case 3:  // start group (proto2, deprecated) — skip until matching end group
                let groupField = fieldNum
                var depth = 1
                groupLoop: while pos < bytes.count && depth > 0 {
                    guard let (innerTag, innerP) = readVarint(from: bytes, at: pos) else { break groupLoop }
                    pos = innerP
                    let iWire = Int(innerTag & 7)
                    let iField = Int(innerTag >> 3)
                    switch iWire {
                    case 0: guard let (_, p2) = readVarint(from: bytes, at: pos) else { break groupLoop }; pos = p2
                    case 1: guard pos + 8 <= bytes.count else { break groupLoop }; pos += 8
                    case 2:
                        guard let (len, p2) = readVarint(from: bytes, at: pos) else { break groupLoop }
                        pos = p2
                        guard pos + Int(len) <= bytes.count else { break groupLoop }
                        pos += Int(len)
                    case 3: depth += 1
                    case 4: if iField == groupField { depth -= 1 }
                    case 5: guard pos + 4 <= bytes.count else { break groupLoop }; pos += 4
                    default: break groupLoop
                    }
                }
            case 4:  // end group (unexpected at top level) — stop
                return fields
            case 5:  // 32-bit — skip
                guard pos + 4 <= bytes.count else { return fields }
                pos += 4
            default:
                return fields  // unknown wire type → stop parsing
            }
        }
        return fields
    }

    // MARK: - Phase 2–5: synchronous pipeline on jsQueue

    /// Runs the entire BotGuard pipeline synchronously:
    /// JS VM execution → integrity token fetch (blocking) → mint (JS).
    /// Must be called from `jsQueue` only.
    private func runPipelineSync(challenge: BotGuardChallenge, videoId: String) throws -> (token: String, ttl: Int) {

        // --- Set up JSContext with minimal polyfills ---
        guard let ctx = JSContext() else {
            throw BotGuardError.jsFailed("JSContext() returned nil")
        }
        ctx.exceptionHandler = { [weak self] _, exc in
            let msg     = exc?.toString() ?? "nil"
            let message = exc?.objectForKeyedSubscript("message")?.toString() ?? ""
            let line    = exc?.objectForKeyedSubscript("line")?.toInt32() ?? -1
            let col     = exc?.objectForKeyedSubscript("column")?.toInt32() ?? -1
            let src     = exc?.objectForKeyedSubscript("sourceURL")?.toString() ?? "<eval>"
            // Build detail as plain String to avoid OSLogMessage Substring/Int32 overload issues
            let detail  = "\(msg) | msg=\(message) | \(src):\(line):\(col)"
        }
        installPolyfills(ctx)

        // --- Load BotGuard interpreter VM ---
        ctx.evaluateScript(challenge.interpreterJS)
        if let exc = ctx.exception {
            throw BotGuardError.jsFailed("interpreter load: \(exc)")
        }
        // Re-install crypto.subtle after VM loading (VM may have overwritten window.crypto).
        ctx.evaluateScript("try { if (typeof __bgSubtle !== 'undefined') { if (typeof crypto === 'undefined') { var crypto = {}; } crypto.subtle = __bgSubtle; } } catch(e) {}")
        // Re-attach __bgLog to console.log — BotGuard's VM JS may have overwritten the console object.
        // __bgLog itself (a native JSC global) is unaffected since it's set via ctx.setObject.
        ctx.evaluateScript("try { if (typeof __bgLog !== 'undefined') { if (typeof console === 'undefined') { var console = {}; } console.log = __bgLog; console.warn = __bgLog; console.error = __bgLog; } } catch(e) {}")

        // --- Locate the VM object in global scope ---
        // When globalName is non-empty, look it up directly.
        // When empty (fallback path), discover the VM by scanning globals for an object
        // with a method 'a' — this is the BotGuard VM's known entry-point signature.
        var vm: JSValue?
        if !challenge.globalName.isEmpty {
            vm = ctx.globalObject?.objectForKeyedSubscript(challenge.globalName)
        }
        if vm == nil || vm!.isNull || vm!.isUndefined {
            let discovered = ctx.evaluateScript("""
                (function() {
                    var ks = Object.keys(globalThis);
                    for (var i = 0; i < ks.length; i++) {
                        var v = globalThis[ks[i]];
                        if (v && typeof v === 'object' && typeof v.a === 'function') return ks[i];
                    }
                    return null;
                })()
            """)
            if let name = discovered?.toString(), name != "null", !name.isEmpty {
                vm = ctx.globalObject?.objectForKeyedSubscript(name)
            }
        }
        guard let vm, !vm.isNull, !vm.isUndefined else {
            throw BotGuardError.jsFailed("VM '\(challenge.globalName)' not in JSContext global (dynamic discovery also failed)")
        }

        // --- Phase 2: call vm.a(program, vmFunctionsCallback, true, undefined, noop, [[], []]) ---
        var asyncSnapshotFn: JSValue?
        let vmFnCallback: @convention(block) (JSValue, JSValue, JSValue, JSValue) -> Void = { fn0, _, _, _ in
            // arg0 = integrityTokenBasedRequestKey — calls callback with snapshot response.
            // (webPoSignalOutput[0] is the getMinter factory; fallback to websafeFallbackToken when not set)
            asyncSnapshotFn = fn0
        }
        let undef    = JSValue(undefinedIn: ctx)!
        let noopFn   = JSValue(object: { } as @convention(block) () -> Void, in: ctx)!
        let initPair = ctx.evaluateScript("[[],[]]")!

        // invokeMethod sets this=vm, required by the real BotGuard VM's internal methods.
        let vmCallResult = vm.invokeMethod("a", withArguments: [
            challenge.program,
            JSValue(object: vmFnCallback, in: ctx)!,
            NSNumber(value: true),
            undef,
            noopFn,
            initPair
        ])

        if let exc = ctx.exception { throw BotGuardError.jsFailed("vm.a(): \(exc)") }

        // vm.a() may return [syncFn, ...] or [Promise, ...]; pump microtasks either way.
        if let initPromise = vmCallResult?.objectAtIndexedSubscript(0),
           initPromise.objectForKeyedSubscript("then")?.isObject == true {
            _ = try resolvePromise(initPromise, in: ctx, label: "vm.a() init")
        } else {
            pumpMicrotasks(ctx, count: 3)
        }

        guard let snapFn = asyncSnapshotFn, !snapFn.isNull, !snapFn.isUndefined else {
            throw BotGuardError.jsFailed("asyncSnapshotFn not set after vm.a() — VM may have changed API")
        }

        // --- Phase 3: asyncSnapshotFn(callback, [undefined, undefined, webPoSignalOutput, undefined]) ---
        // webPoSignalOutput must be a named JS global so __bgSO in the snapArgs array
        // is a live reference to the same JS array object.  ctx.setObject(_:forKeyedSubscript:)
        // doesn't reliably set globals when passed a JSValue — create the array in JS instead.
        //
        // NOTE: The BotGuard VM interpreter CLONES function arguments before use, so Proxy
        // set-traps on webPoSignalOutput never fire from within the VM. getMinter (index 0)
        // is therefore never set; the websafe fallback token (json[3] from GenerateIT) is used.
        var botguardResponse: String?
        ctx.evaluateScript("var __bgSO = []")
        let webPoSignalOutput = ctx.globalObject.objectForKeyedSubscript("__bgSO")!
        let snapArgs = ctx.evaluateScript("[undefined, undefined, __bgSO, undefined]")!

        let snapCallback: @convention(block) (JSValue) -> Void = { arg0 in
            botguardResponse = arg0.isNull || arg0.isUndefined ? nil : arg0.toString()
        }
        if let exc = ctx.exception { throw BotGuardError.jsFailed("asyncSnapshotFn setup: \(exc)") }

        let snapResult = snapFn.call(withArguments: [
            JSValue(object: snapCallback, in: ctx)!,
            snapArgs
        ])
        if let exc = ctx.exception { throw BotGuardError.jsFailed("asyncSnapshotFn call: \(exc)") }
        let snapIsPromise = snapResult?.objectForKeyedSubscript("then")?.isObject == true
        pumpMicrotasks(ctx, count: 5)

        if snapIsPromise {
            pumpMicrotasks(ctx, count: 200)
        } else {
            pumpMicrotasks(ctx, count: 60)
        }

        guard let bgResponse = botguardResponse, !bgResponse.isEmpty else {
            throw BotGuardError.jsFailed("botguard response empty after asyncSnapshotFn")
        }

        // --- Phase 4: fetch integrity token (blocking URLSession, safe on jsQueue) ---
        // Returns (integrityToken: json[0], websafeFallback: json[3]).
        // json[0] is the token passed to getMinter; json[3] is used directly when getMinter is unavailable.
        let (integrityToken, websafeFallback, ttl) = try fetchIntegrityTokenSync(bgResponse: bgResponse)
        lastRunIntegrityTokenLen = integrityToken?.count ?? 0


        // --- Phase 5: mint PO token ---
        let token = try mintSync(
            ctx: ctx,
            signalOutput: webPoSignalOutput,
            integrityToken: integrityToken,
            websafeFallback: websafeFallback,
            videoId: videoId
        )
        return (token, ttl)
    }

    // MARK: - Phase 4: integrity token (blocking, on jsQueue)

    // Holds the dataTask callback result across a DispatchSemaphore hand-off.
    // @unchecked Sendable is safe here: jsQueue blocks on the semaphore while the
    // URLSession delegate queue writes, so there is no concurrent access in practice.
    private final class _ResultBox<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private func fetchIntegrityTokenSync(bgResponse: String) throws -> (integrityToken: String?, websafeFallback: String?, ttl: Int) {
        let payload = [Self.requestKey, bgResponse]
        var req = URLRequest(url: Self.waaGenerateITURL, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json+protobuf", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.waaAPIKey,              forHTTPHeaderField: "x-goog-api-key")
        req.setValue("grpc-web-javascript/0.1",   forHTTPHeaderField: "x-user-agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        let box = _ResultBox<Result<(integrityToken: String?, websafeFallback: String?, ttl: Int), Error>?>(nil)
        let sema = DispatchSemaphore(value: 0)

        session.dataTask(with: req) { data, response, error in
            defer { sema.signal() }
            if let error { box.value = .failure(error); return }
            // GenerateIT response: [integrityToken, ttlSecs, mintRefreshThreshold, websafeFallbackToken]
            // json[0]: integrityTokenBasedRequestKey — input to getMinter() for full minting flow (may be nil)
            // json[3]: websafeFallbackToken — ready-to-use PO token when getMinter is not available (may be absent)
            // Guard requires non-empty JSON array; json[3] is accessed only when present (API format may vary).
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  !json.isEmpty else {
                let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? -1
                let bodySnippet = data.flatMap { String(data: $0.prefix(200), encoding: .utf8) } ?? "<nil>"
                box.value = .failure(BotGuardError.integrityTokenFailed(
                    "HTTP \(httpStatus) body=\(bodySnippet.prefix(80))"
                ))
                return
            }
            let integrityToken  = json[0] as? String          // may be nil (WAA returns null for JSC environment)
            let ttlSeconds      = json.count > 1 ? (json[1] as? Int ?? 3600) : 3600
            let websafeFallback = json.count > 3 ? json[3] as? String : nil  // ready-to-use PO token fallback
            guard integrityToken != nil || websafeFallback != nil else {
                box.value = .failure(BotGuardError.integrityTokenFailed("both integrityToken and websafeFallback are nil"))
                return
            }
            box.value = .success((integrityToken, websafeFallback, ttlSeconds))
        }.resume()

        sema.wait()
        return try box.value!.get()
    }

    // MARK: - Phase 5: mint (JS, on jsQueue)

    private func mintSync(
        ctx: JSContext,
        signalOutput: JSValue,
        integrityToken: String?,
        websafeFallback: String?,
        videoId: String
    ) throws -> String {

        // getMinter = webPoSignalOutput[0] (set by the VM during asyncSnapshotFn, when available)
        let getMinterFn = signalOutput.objectAtIndexedSubscript(0)
        let hasMinter = getMinterFn != nil && !getMinterFn!.isNull && !getMinterFn!.isUndefined
        lastRunHasMinter = hasMinter

        if !hasMinter {
            // webPoSignalOutput[0] not available — use websafeFallbackToken directly.
            // This token from GenerateIT (json[3]) is a ready-to-use URL-safe base64 PO token.
            guard let fallback = websafeFallback, !fallback.isEmpty else {
                throw BotGuardError.mintFailed("getMinter not set and no websafeFallbackToken available")
            }
            return fallback
        }

        // Full minting flow: getMinter(integrityTokenBytes) → mintCallback(videoIdBytes) → PO token
        guard let integrityB64 = integrityToken, !integrityB64.isEmpty else {
            throw BotGuardError.mintFailed("getMinter available but integrityToken (json[0]) is nil")
        }

        // Decode integrity token bytes.
        // The token uses URL-safe base64 (- and _); convert to standard base64 before decoding.
        let standardB64 = integrityB64
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = standardB64.count % 4
        let paddedB64 = rem == 0 ? standardB64 : standardB64 + String(repeating: "=", count: 4 - rem)
        guard let integrityData = Data(base64Encoded: paddedB64) else {
            throw BotGuardError.mintFailed("integrityToken base64 decode failed")
        }

        // Build JS Uint8Array for integrity token bytes
        let integrityU8 = try buildUint8Array(from: integrityData, in: ctx, label: "integrityToken")

        // mintCallback = await getMinter(integrityTokenBytes)  – may return Promise or function directly
        let getMinterResult = getMinterFn!.call(withArguments: [integrityU8])
        if let exc = ctx.exception { throw BotGuardError.mintFailed("getMinter(): \(exc)") }
        let mintCallbackFn = try resolvePromise(getMinterResult ?? JSValue(undefinedIn: ctx)!, in: ctx, label: "getMinter")

        guard !mintCallbackFn.isNull, !mintCallbackFn.isUndefined else {
            throw BotGuardError.mintFailed("mintCallback is null after getMinter")
        }

        // tokenBytes = await mintCallback(TextEncoder().encode(videoId))
        guard let videoIdData = videoId.data(using: .utf8) else {
            throw BotGuardError.mintFailed("videoId UTF-8 encoding failed")
        }
        let videoIdU8 = try buildUint8Array(from: videoIdData, in: ctx, label: "videoId")

        let mintResult = mintCallbackFn.call(withArguments: [videoIdU8])
        if let exc = ctx.exception { throw BotGuardError.mintFailed("mintCallback(): \(exc)") }
        let tokenValue = try resolvePromise(mintResult ?? JSValue(undefinedIn: ctx)!, in: ctx, label: "mintCallback")

        // Extract bytes from the result (Uint8Array or plain Array)
        var tokenBytes = Data()
        if let lengthVal = tokenValue.objectForKeyedSubscript("length"), lengthVal.isNumber {
            let length = Int(lengthVal.toInt32())
            for i in 0..<length {
                let byte = tokenValue.objectAtIndexedSubscript(i).toUInt32()
                tokenBytes.append(UInt8(byte & 0xFF))
            }
        }

        guard !tokenBytes.isEmpty else {
            throw BotGuardError.mintFailed("mint result was empty")
        }

        return tokenBytes.base64EncodedString()
    }

    // MARK: - JSContext helpers

    /// Installs minimal polyfills for APIs the BotGuard interpreter JS may reference.
    private func installPolyfills(_ ctx: JSContext) {
        // window / globalThis aliasing (BotGuard may write to window.X)
        ctx.evaluateScript("""
        if (typeof window === 'undefined') { var window = this; }
        if (typeof globalThis === 'undefined') { var globalThis = window; }
        if (typeof self === 'undefined') { var self = window; }
        """)

        // __bgLog — native Swift bridge set directly on JSContext; survives BotGuard's console override.
        // Used by our diagnostic JS (window Proxy) and re-attached to console.log after VM loads.
        let consoleFn: @convention(block) (JSValue) -> Void = { _ in }
        ctx.setObject(consoleFn, forKeyedSubscript: "__bgLog" as NSString)
        if let con = ctx.evaluateScript("({})") {
            con.setObject(consoleFn, forKeyedSubscript: "log" as NSString)
            con.setObject(consoleFn, forKeyedSubscript: "warn" as NSString)
            con.setObject(consoleFn, forKeyedSubscript: "error" as NSString)
            ctx.setObject(con, forKeyedSubscript: "console" as NSString)
        }

        // performance — timing fingerprinting + Chrome-specific memory API
        // JSC does not expose the Web Performance API; provide a polyfill.
        // performance.memory is Chrome-only; stub with plausible heap values to prevent
        // "TypeError: undefined is not an object" when code does performance.memory.usedJSHeapSize.
        ctx.evaluateScript("""
        if (typeof performance === 'undefined') {
            var performance = (function() {
                var _origin = Date.now();
                return {
                    timeOrigin: _origin,
                    now: function() { return Date.now() - _origin; },
                    memory: { usedJSHeapSize: 8000000, totalJSHeapSize: 20000000, jsHeapSizeLimit: 2172649472 },
                    timing: { navigationStart: Date.now(), loadEventEnd: Date.now() },
                    getEntriesByType: function() { return []; },
                    getEntriesByName: function() { return []; },
                    mark: function(){}, measure: function(){}, clearMarks: function(){}, clearMeasures: function(){}
                };
            })();
            window.performance = performance;
        }
        """)

        // TextEncoder / TextDecoder — required by BotGuard minting JS (encodes videoId bytes).
        // Provide a UTF-8 subset sufficient for ASCII videoIds.
        ctx.evaluateScript("""
        if (typeof TextEncoder === 'undefined') {
            var TextEncoder = function() {};
            TextEncoder.prototype.encode = function(str) {
                var bytes = [];
                for (var i = 0; i < str.length; i++) {
                    var c = str.charCodeAt(i);
                    if (c < 0x80) { bytes.push(c); }
                    else if (c < 0x800) { bytes.push(0xC0 | (c >> 6), 0x80 | (c & 0x3F)); }
                    else { bytes.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F)); }
                }
                var arr = new Uint8Array(bytes.length);
                for (var j = 0; j < bytes.length; j++) arr[j] = bytes[j];
                return arr;
            };
        }
        if (typeof TextDecoder === 'undefined') {
            var TextDecoder = function() {};
            TextDecoder.prototype.decode = function(arr) {
                var str = '';
                for (var i = 0; i < arr.length; i++) { str += String.fromCharCode(arr[i]); }
                return str;
            };
        }
        """)

        // btoa / atob — base64 helpers used in some BotGuard variants.
        ctx.evaluateScript("""
        if (typeof btoa === 'undefined') {
            var _b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
            var btoa = function(s) {
                var o = '', i = 0, b;
                while (i < s.length) {
                    b = (s.charCodeAt(i++) & 0xFF) << 16 | (s.charCodeAt(i++) & 0xFF) << 8 | (s.charCodeAt(i++) & 0xFF);
                    o += _b64chars[b >> 18 & 0x3F] + _b64chars[b >> 12 & 0x3F] + _b64chars[b >> 6 & 0x3F] + _b64chars[b & 0x3F];
                }
                return (s.length % 3 === 2 ? o.slice(0,-1)+'=' : s.length % 3 === 1 ? o.slice(0,-2)+'==' : o);
            };
            var atob = function(s) {
                s = s.replace(/[^A-Za-z0-9+/]/g,'');
                var o = '', i = 0, b;
                while (i < s.length) {
                    b = (_b64chars.indexOf(s[i++])<<18)|(_b64chars.indexOf(s[i++])<<12)|(_b64chars.indexOf(s[i++])<<6)|_b64chars.indexOf(s[i++]);
                    o += String.fromCharCode((b>>16)&0xFF,(b>>8)&0xFF,b&0xFF);
                }
                return o;
            };
        }
        """)

        // location stub — prevents "undefined is not an object" when BotGuard reads location.href
        ctx.evaluateScript("""
        if (typeof location === 'undefined') {
            var location = { href: 'https://www.youtube.com/', hostname: 'www.youtube.com',
                             origin: 'https://www.youtube.com', protocol: 'https:',
                             pathname: '/', search: '', hash: '' };
        }
        """)

        // screen — used for display fingerprinting (e.g. screen.width, screen.colorDepth)
        ctx.evaluateScript("""
        if (typeof screen === 'undefined') {
            var screen = { width: 393, height: 852, availWidth: 393, availHeight: 852,
                           colorDepth: 24, pixelDepth: 24 };
            window.screen = screen;
        }
        """)

        // devicePixelRatio / innerWidth / innerHeight — read by some BotGuard fingerprinting paths
        ctx.evaluateScript("""
        if (typeof devicePixelRatio === 'undefined') { var devicePixelRatio = 3; window.devicePixelRatio = 3; }
        if (typeof innerWidth === 'undefined')        { var innerWidth = 393;  window.innerWidth = 393; }
        if (typeof innerHeight === 'undefined')       { var innerHeight = 852; window.innerHeight = 852; }
        """)

        // history — prevents crash on history.length or history.pushState
        ctx.evaluateScript("""
        if (typeof history === 'undefined') {
            var history = { length: 1,
                            back: function(){}, forward: function(){}, go: function(){},
                            pushState: function(){}, replaceState: function(){} };
            window.history = history;
        }
        """)

        // localStorage / sessionStorage — no-op stubs
        ctx.evaluateScript("""
        if (typeof localStorage === 'undefined') {
            var _store = {};
            var localStorage = { getItem: function(k){ return _store[k]||null; },
                                 setItem: function(k,v){ _store[k]=String(v); },
                                 removeItem: function(k){ delete _store[k]; },
                                 clear: function(){ _store={}; }, length: 0 };
            window.localStorage = localStorage;
        }
        if (typeof sessionStorage === 'undefined') {
            var _ss = {};
            var sessionStorage = { getItem: function(k){ return _ss[k]||null; },
                                   setItem: function(k,v){ _ss[k]=String(v); },
                                   removeItem: function(k){ delete _ss[k]; },
                                   clear: function(){ _ss={}; }, length: 0 };
            window.sessionStorage = sessionStorage;
        }
        """)

        // Native CryptoKit bridges for crypto.subtle — HMAC-SHA256 and SHA-256.
        // Set as JSC globals; survives any JS-level override of window.crypto.
        let hmacFn: @convention(block) (JSValue, JSValue) -> JSValue = { keyArr, dataArr in
            let nCtx = JSContext.current()!
            var key = Data(), msg = Data()
            let kl = Int(keyArr.objectForKeyedSubscript("length")?.toInt32() ?? 0)
            for i in 0..<kl { key.append(UInt8(keyArr.objectAtIndexedSubscript(i).toUInt32() & 0xFF)) }
            let dl = Int(dataArr.objectForKeyedSubscript("length")?.toInt32() ?? 0)
            for i in 0..<dl { msg.append(UInt8(dataArr.objectAtIndexedSubscript(i).toUInt32() & 0xFF)) }
            let symmetricKey = SymmetricKey(data: key.isEmpty ? Data(repeating: 0, count: 32) : key)
            let mac = Array(HMAC<SHA256>.authenticationCode(for: msg, using: symmetricKey))
            let arr = nCtx.evaluateScript("new Uint8Array(\(mac.count))")!
            for (i, b) in mac.enumerated() { arr.setObject(NSNumber(value: b), atIndexedSubscript: i) }
            return arr
        }
        ctx.setObject(hmacFn, forKeyedSubscript: "__bgCrypto_hmac" as NSString)

        let sha256Fn: @convention(block) (JSValue) -> JSValue = { dataArr in
            let nCtx = JSContext.current()!
            var msg = Data()
            let dl = Int(dataArr.objectForKeyedSubscript("length")?.toInt32() ?? 0)
            for i in 0..<dl { msg.append(UInt8(dataArr.objectAtIndexedSubscript(i).toUInt32() & 0xFF)) }
            let digest = Array(SHA256.hash(data: msg))
            let arr = nCtx.evaluateScript("new Uint8Array(\(digest.count))")!
            for (i, b) in digest.enumerated() { arr.setObject(NSNumber(value: b), atIndexedSubscript: i) }
            return arr
        }
        ctx.setObject(sha256Fn, forKeyedSubscript: "__bgCrypto_sha256" as NSString)

        // crypto.getRandomValues — BotGuard may use it for nonce generation.
        let getRandomValuesFn: @convention(block) (JSValue) -> JSValue = { arr in
            let len = Int(arr.objectForKeyedSubscript("length")?.toInt32() ?? 0)
            for i in 0..<len {
                arr.setObject(NSNumber(value: Int.random(in: 0...255)), atIndexedSubscript: i)
            }
            return arr
        }
        ctx.evaluateScript("if (typeof crypto === 'undefined') { var crypto = {}; }")
        let cryptoObj = ctx.globalObject.objectForKeyedSubscript("crypto")
        cryptoObj?.setObject(getRandomValuesFn, forKeyedSubscript: "getRandomValues" as NSString)

        // crypto.subtle polyfill — backed by __bgCrypto_hmac (HMAC-SHA256) and __bgCrypto_sha256.
        // BotGuard uses crypto.subtle.importKey + crypto.subtle.sign to create the getMinter factory
        // (webPoSignalOutput[0]). Without this, importKey throws TypeError in a microtask.
        ctx.evaluateScript("""
        (function() {
            function _toU8(v) {
                if (v instanceof Uint8Array) return v;
                if (v && v.buffer instanceof ArrayBuffer) return new Uint8Array(v.buffer);
                if (v instanceof ArrayBuffer) return new Uint8Array(v);
                return new Uint8Array(v || 0);
            }
            var subtle = {
                importKey: function(format, keyData, algorithm, extractable, usages) {
                    __bgLog('[crypto] importKey fmt=' + format + ' algo=' + (algorithm && algorithm.name));
                    try {
                        var raw = _toU8(keyData);
                        return Promise.resolve({ type:'secret', algorithm:algorithm,
                            extractable:!!extractable, usages:usages||[], _raw:raw });
                    } catch(e) { __bgLog('[crypto] importKey ERR ' + e); return Promise.reject(e); }
                },
                sign: function(algorithm, key, data) {
                    __bgLog('[crypto] sign algo=' + (algorithm && algorithm.name) + ' keyLen=' + (key && key._raw && key._raw.length));
                    try {
                        var u8 = _toU8(data);
                        var r = __bgCrypto_hmac(key._raw, u8);
                        return r ? Promise.resolve(r.buffer) : Promise.reject(new Error('HMAC failed'));
                    } catch(e) { __bgLog('[crypto] sign ERR ' + e); return Promise.reject(e); }
                },
                verify: function(algorithm, key, signature, data) {
                    try {
                        var u8 = _toU8(data), sig = _toU8(signature);
                        var r = __bgCrypto_hmac(key._raw, u8);
                        if (!r || r.length !== sig.length) return Promise.resolve(false);
                        for (var i = 0; i < r.length; i++) { if (r[i] !== sig[i]) return Promise.resolve(false); }
                        return Promise.resolve(true);
                    } catch(e) { return Promise.reject(e); }
                },
                digest: function(algorithm, data) {
                    try {
                        var u8 = _toU8(data);
                        var r = __bgCrypto_sha256(u8);
                        return r ? Promise.resolve(r.buffer) : Promise.reject(new Error('SHA256 failed'));
                    } catch(e) { return Promise.reject(e); }
                },
                generateKey: function(algorithm, extractable, usages) {
                    var len = ((algorithm && algorithm.length) || 256) / 8;
                    var bytes = new Uint8Array(len);
                    crypto.getRandomValues(bytes);
                    return Promise.resolve({ type:'secret', algorithm:algorithm,
                        extractable:!!extractable, usages:usages||[], _raw:bytes });
                },
                exportKey: function(format, key) {
                    return format === 'raw' ? Promise.resolve(key._raw.buffer)
                                           : Promise.reject(new Error('exportKey: ' + format));
                },
                deriveKey:  function() { return Promise.reject(new Error('deriveKey not supported')); },
                deriveBits: function() { return Promise.reject(new Error('deriveBits not supported')); },
                encrypt:    function() { return Promise.reject(new Error('encrypt not supported')); },
                decrypt:    function() { return Promise.reject(new Error('decrypt not supported')); },
                wrapKey:    function() { return Promise.reject(new Error('wrapKey not supported')); },
                unwrapKey:  function() { return Promise.reject(new Error('unwrapKey not supported')); }
            };
            window.crypto.subtle = subtle;
            // Save as global so we can re-install after VM loading overwrites window.crypto.
            __bgSubtle = subtle;
        })();
        """)

        // document stub — createElement('canvas') returns a canvas with a 2D context stub
        // so BotGuard canvas-fingerprinting code does not throw "undefined is not an object".
        ctx.evaluateScript("""
        if (typeof document === 'undefined') {
            var _canvas2dCtx = {
                canvas: null,
                fillRect: function(){}, clearRect: function(){}, strokeRect: function(){},
                getImageData: function(){ return { data: new Uint8ClampedArray(4), width:1, height:1 }; },
                putImageData: function(){}, drawImage: function(){},
                fillText: function(){}, strokeText: function(){},
                measureText: function(){ return { width:8, actualBoundingBoxAscent:10, actualBoundingBoxDescent:2 }; },
                beginPath: function(){}, closePath: function(){},
                moveTo: function(){}, lineTo: function(){}, arc: function(){}, rect: function(){},
                stroke: function(){}, fill: function(){},
                save: function(){}, restore: function(){},
                translate: function(){}, scale: function(){}, rotate: function(){},
                transform: function(){}, setTransform: function(){},
                createLinearGradient: function(){ return { addColorStop: function(){} }; },
                createRadialGradient: function(){ return { addColorStop: function(){} }; },
                createPattern: function(){ return null; },
                isPointInPath: function(){ return false; },
                fillStyle: '#000', strokeStyle: '#000', font: '10px sans-serif',
                textAlign: 'start', textBaseline: 'alphabetic',
                lineWidth: 1, lineCap: 'butt', lineJoin: 'miter', miterLimit: 10,
                shadowBlur: 0, shadowColor: 'rgba(0,0,0,0)', shadowOffsetX: 0, shadowOffsetY: 0,
                globalAlpha: 1, globalCompositeOperation: 'source-over'
            };
            function _makeCanvas() {
                var c = {
                    tagName: 'CANVAS', width: 300, height: 150, style: {},
                    setAttribute: function(k,v){ this[k]=v; }, appendChild: function(){},
                    addEventListener: function(){}, removeEventListener: function(){},
                    getContext: function(type) {
                        if (type === '2d') { _canvas2dCtx.canvas = this; return _canvas2dCtx; }
                        return null;  // WebGL not supported in JSC; null avoids crash
                    },
                    toDataURL: function(){ return 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='; },
                    toBlob: function(cb){ cb && cb(null); }
                };
                return c;
            }
            var document = {
                createElement: function(tag) {
                    if (tag === 'canvas' || tag === 'CANVAS') return _makeCanvas();
                    return { tagName: tag, style: {}, setAttribute: function(){}, appendChild: function(){},
                             addEventListener: function(){}, removeEventListener: function(){} };
                },
                createTextNode: function(t) { return { textContent: t }; },
                getElementsByTagName: function() { return []; },
                getElementById: function() { return null; },
                querySelector: function() { return null; },
                querySelectorAll: function() { return []; },
                head: { appendChild: function(){}, querySelector: function(){ return null; } },
                body: { appendChild: function(){}, querySelector: function(){ return null; } },
                documentElement: { style: {}, getAttribute: function(){ return null; } },
                cookie: '',
                hidden: false,
                visibilityState: 'visible',
                addEventListener: function(){},
                removeEventListener: function(){}
            };
            window.document = document;
        }
        """)

        // navigator — extended with hardware/platform fingerprinting properties BotGuard reads
        ctx.evaluateScript("""
        if (typeof navigator === 'undefined') {
            var navigator = {
                userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
                appName: 'Netscape', appVersion: '5.0',
                platform: 'iPhone', vendor: 'Apple Computer, Inc.',
                language: 'en-US', languages: ['en-US', 'en'],
                cookieEnabled: true, onLine: true,
                hardwareConcurrency: 6,
                maxTouchPoints: 5,
                doNotTrack: null,
                plugins: { length: 0, item: function(){ return null; }, namedItem: function(){ return null; } },
                mimeTypes: { length: 0, item: function(){ return null; }, namedItem: function(){ return null; } },
                sendBeacon: function(){ return false; },
                vibrate: function(){ return false; },
                getBattery: function(){ return Promise.resolve({ charging: true, chargingTime: 0, dischargingTime: Infinity, level: 1 }); },
                connection: { effectiveType: '4g', downlink: 10, rtt: 50, saveData: false },
                mediaDevices: { enumerateDevices: function(){ return Promise.resolve([]); } },
                permissions: { query: function(){ return Promise.resolve({ state: 'denied' }); } }
            };
            window.navigator = navigator;
        }
        navigator.webdriver = false;
        navigator.deviceMemory = navigator.deviceMemory || 4;
        if (!navigator.storage) {
            navigator.storage = {
                estimate: function() { return Promise.resolve({ usage: 123456, quota: 438190080 }); },
                persisted: function() { return Promise.resolve(false); }
            };
        }
        """)

        // requestAnimationFrame / cancelAnimationFrame — timing fingerprinting
        ctx.evaluateScript("""
        if (typeof requestAnimationFrame === 'undefined') {
            var requestAnimationFrame = function(cb) { if (typeof cb === 'function') cb(performance.now()); return 0; };
            var cancelAnimationFrame = function() {};
            window.requestAnimationFrame = requestAnimationFrame;
            window.cancelAnimationFrame = cancelAnimationFrame;
        }
        """)

        // AudioContext / webkitAudioContext — audio-fingerprinting stub.
        // BotGuard may probe these; provide no-op constructors so "new AudioContext()" doesn't throw.
        ctx.evaluateScript("""
        if (typeof AudioContext === 'undefined') {
            var _AudioCtxProto = {
                createOscillator: function(){ return { type:'', frequency:{ value:0, setValueAtTime:function(){} }, connect:function(){}, start:function(){}, stop:function(){} }; },
                createDynamicsCompressor: function(){ return { threshold:{value:0}, knee:{value:0}, ratio:{value:0}, attack:{value:0}, release:{value:0}, connect:function(){} }; },
                createBuffer: function(){ return {}; },
                createBufferSource: function(){ return { buffer:null, connect:function(){}, start:function(){}, stop:function(){} }; },
                createAnalyser: function(){ return { fftSize:2048, getFloatFrequencyData:function(){}, getByteFrequencyData:function(){} }; },
                createGain: function(){ return { gain:{value:1}, connect:function(){} }; },
                destination: {}, sampleRate: 44100, state: 'running',
                close: function(){ return Promise.resolve(); },
                resume: function(){ return Promise.resolve(); },
                suspend: function(){ return Promise.resolve(); }
            };
            var AudioContext = function() { return Object.create(_AudioCtxProto); };
            var webkitAudioContext = AudioContext;
            var OfflineAudioContext = function(channels, length, sampleRate) {
                var ctx = Object.create(_AudioCtxProto);
                ctx.startRendering = function(){ return Promise.resolve({}); };
                return ctx;
            };
            window.AudioContext = AudioContext;
            window.webkitAudioContext = webkitAudioContext;
            window.OfflineAudioContext = OfflineAudioContext;
            window.webkitOfflineAudioContext = OfflineAudioContext;
        }
        """)

        // setTimeout / setInterval stubs (synchronous — fires callback immediately for best-effort compat)
        // BotGuard typically does not rely on real timer semantics in its VM.
        let setTimeoutFn: @convention(block) (JSValue, JSValue) -> NSNumber = { cb, _ in
            if cb.isObject { cb.call(withArguments: []) }
            return 0
        }
        ctx.setObject(setTimeoutFn, forKeyedSubscript: "setTimeout" as NSString)
        ctx.setObject({ (_: JSValue, _: JSValue) -> NSNumber in 0 } as @convention(block) (JSValue, JSValue) -> NSNumber,
                      forKeyedSubscript: "setInterval" as NSString)
        ctx.setObject({ (_: NSNumber) in } as @convention(block) (NSNumber) -> Void,
                      forKeyedSubscript: "clearTimeout" as NSString)
        ctx.setObject({ (_: NSNumber) in } as @convention(block) (NSNumber) -> Void,
                      forKeyedSubscript: "clearInterval" as NSString)

        // queueMicrotask — async scheduling; some BotGuard variants use it
        ctx.evaluateScript("""
        if (typeof queueMicrotask === 'undefined') {
            var queueMicrotask = function(fn) { Promise.resolve().then(fn); };
            window.queueMicrotask = queueMicrotask;
        }
        """)

        // WebAssembly stub — BotGuard checks typeof WebAssembly for capability fingerprinting
        ctx.evaluateScript("""
        if (typeof WebAssembly === 'undefined') {
            var WebAssembly = {
                compile: function() { return Promise.reject(new Error('WASM not available')); },
                instantiate: function() { return Promise.reject(new Error('WASM not available')); },
                validate: function() { return false; },
                compileStreaming: function() { return Promise.reject(new Error('WASM not available')); },
                instantiateStreaming: function() { return Promise.reject(new Error('WASM not available')); }
            };
            window.WebAssembly = WebAssembly;
        }
        """)

        // Window self-reference properties — iframe / popup / security context detection
        ctx.evaluateScript("""
        window.parent = window;
        window.top = window;
        window.opener = null;
        window.closed = false;
        window.name = window.name || '';
        window.frameElement = null;
        window.isSecureContext = true;
        window.crossOriginIsolated = false;
        window.origin = window.origin || 'https://www.youtube.com';
        """)

        // matchMedia — media query API (color scheme, display fingerprinting)
        ctx.evaluateScript("""
        if (typeof matchMedia === 'undefined') {
            var matchMedia = function(q) {
                return { matches: false, media: q || '', onchange: null,
                         addListener: function(){}, removeListener: function(){},
                         addEventListener: function(){}, removeEventListener: function(){},
                         dispatchEvent: function(){ return false; } };
            };
            window.matchMedia = matchMedia;
        }
        if (typeof getComputedStyle === 'undefined') {
            var getComputedStyle = function() {
                return { getPropertyValue: function(){ return ''; }, setProperty: function(){}, length: 0 };
            };
            window.getComputedStyle = getComputedStyle;
        }
        """)

        // Diagnostic: Proxy on window to identify which property is accessed as undefined.
        // Each access to window.X where X is undefined gets logged via console.log.
        // This lets us pinpoint the missing polyfill without needing a JS stack trace.
        ctx.evaluateScript("""
        (function() {
            try {
                if (typeof Proxy === 'undefined' || typeof Reflect === 'undefined') return;
                var _skip = { undefined:1, NaN:1, Infinity:1, arguments:1, eval:1 };
                var _realWin = window;
                var _proxyWin = new Proxy(_realWin, {
                    get: function(target, prop) {
                        var v = Reflect.get(target, prop);
                        if (v === undefined && typeof prop === 'string' && !_skip[prop] && prop.indexOf('@@') === -1) {
                            __bgLog('[win-miss] window.' + prop);
                        }
                        return v;
                    }
                });
                // Shadow the var 'window' in this scope — code using window.X will hit the proxy
                window = _proxyWin;
                globalThis = _proxyWin;
                self = _proxyWin;
            } catch(e) { __bgLog('[win-proxy-err] ' + e); }
        })();
        """)
    }

    /// Builds a JS `Uint8Array` from `Data`. Used for passing byte arrays across the Swift/JS bridge.
    private func buildUint8Array(from data: Data, in ctx: JSContext, label: String) throws -> JSValue {
        guard let arr = ctx.evaluateScript("new Uint8Array(\(data.count))"),
              !arr.isNull, !arr.isUndefined else {
            throw BotGuardError.mintFailed("Uint8Array(\(label)) creation failed")
        }
        for (i, byte) in data.enumerated() {
            arr.setObject(NSNumber(value: byte), atIndexedSubscript: i)
        }
        return arr
    }

    /// Pumps pending JSC microtasks by re-entering the JS engine.
    /// Each call to `evaluateScript` creates a drain-point where JSC flushes its microtask queue.
    private func pumpMicrotasks(_ ctx: JSContext, count: Int) {
        for _ in 0..<count { ctx.evaluateScript("undefined") }
    }

    /// Resolves a JS Promise synchronously using a pure-JS then-handler that writes
    /// the settled value to a context global (`__bgR`), then reads it back in Swift.
    ///
    /// Avoids crossing the JS→Swift callback boundary during microtask draining
    /// (Swift `@convention(block)` callbacks from within JSC microtasks can be unreliable
    /// when microtask draining occurs re-entrantly inside `JSObjectCallAsFunction`).
    ///
    /// The `__bgR` global is single-use and deleted after reading; safe because jsQueue is serial.
    /// Returns `promise` directly if it is not thenable (mirrors `await nonPromise` in JS).
    private func resolvePromise(_ promise: JSValue, in ctx: JSContext, label: String, maxPumps: Int = 50) throws -> JSValue {
        guard promise.objectForKeyedSubscript("then")?.isObject == true else {
            return promise
        }

        // Store the promise in a JS global so the IIFE can access it by name.
        ctx.setObject(promise, forKeyedSubscript: "__bgP" as NSString)

        // The IIFE calls p.then(handler) as a method (this=p, correct binding).
        // JSEvaluateScript calls vm.drainMicrotasks() after the IIFE returns, which
        // executes the queued then-callback and sets __bgR before returning to Swift.
        ctx.evaluateScript("""
        (function() {
            var p = globalThis.__bgP;
            delete globalThis.__bgP;
            p.then(
                function(v) { globalThis.__bgR = { ok: 1, v: v }; },
                function(e) { globalThis.__bgR = { ok: 0, e: String(e) }; }
            );
        })();
        """)
        if let exc = ctx.exception {
            throw BotGuardError.jsFailed("resolvePromise '\(label)' setup: \(exc)")
        }

        // Read result — usually set during the evaluateScript above; pump more if needed
        // (e.g. multi-hop Promise chains that require additional microtask turns).
        for _ in 0..<maxPumps {
            if let r = ctx.evaluateScript("globalThis.__bgR"),
               !r.isNull, !r.isUndefined {
                ctx.evaluateScript("delete globalThis.__bgR")
                if r.objectForKeyedSubscript("ok")?.toInt32() == 1 {
                    return r.objectForKeyedSubscript("v") ?? JSValue(undefinedIn: ctx)!
                } else {
                    let err = r.objectForKeyedSubscript("e")?.toString() ?? "rejected"
                    throw BotGuardError.jsFailed("Promise '\(label)' rejected: \(err)")
                }
            }
            ctx.evaluateScript("undefined")   // additional microtask drain
        }

        throw BotGuardError.jsFailed("Promise '\(label)' did not settle after \(maxPumps) pumps")
    }
}

private enum OnlineFailure: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let value) = self { return value }; return nil }
}

actor OnlineCatalog {
    /// 2.6.3: one shared catalog, so a link resolved ahead of time (prefetch) is reused by the player.
    static let shared = OnlineCatalog()
    /// b227: minter de poToken (BotGuard/JavaScriptCore en el propio dispositivo, sin cuenta).
    private let poMinter = PoTokenMinter()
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
            return [OnlineTrack(id: id, source: .youtube, title: "YouTube Music · " + id, artist: "Enlace directo")]
        }
        // 0.4.0 (petición suya: «las dos, YouTube y YouTube Music»): esta búsqueda de catálogo
        // (coincidencias internas como importaciones o «canciones» de un artista) sigue siendo la
        // de YouTube Music, que devuelve pistas de estudio limpias. La búsqueda general que mezcla
        // también vídeos de YouTube es searchSongsAndVideos.
        return try await musicSongs(query)
    }

    // MARK: Canciones reales (3.4.9)
    /// Búsqueda de «Canciones» de YouTube Music (sin cuenta, sin clave). Es un endpoint web NO documentado: puede cambiar
    /// o bloquear sin aviso. 0.3.0: ya no es un añadido — ES la búsqueda (petición suya: solo YouTube Music).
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
    /// 4.0.0 build 3: ¿la fila de YouTube Music lleva la insignia «E»? (solo mira la propia fila, nunca el título).
    static func rowIsExplicit(_ row: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: row), let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains("MUSIC_EXPLICIT_BADGE")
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
        let image = highResArtwork((thumbnail?.last?["url"] as? String).flatMap(URL.init(string:)))
        return OnlineTrack(id: id, source: .youtube, title: title, artist: artist, seconds: seconds, artworkURL: image, isSong: true, explicit: rowIsExplicit(row) ? true : nil)
    }
    /// 0.4.0 (petición suya: «quiero que añadas las dos, YouTube y YouTube Music»): la búsqueda
    /// principal muestra PRIMERO las canciones del catálogo de YouTube Music y DESPUÉS los vídeos de
    /// YouTube sin repetir id; la marca isSong distingue cada fila. Si una fuente falla, la otra
    /// sostiene los resultados y el error conserva cuál cayó.
    func searchSongsAndVideos(_ query: String, source: OnlineSource) async throws -> [OnlineTrack] {
        if source != .youtube || Self.videoID(query) != nil { return try await search(query, source: source) }
        async let songsTask = musicSongsOrEmpty(query)
        let videos: [OnlineTrack]
        let failure: Error?
        do { videos = try await youtubeVideos(query); failure = nil } catch { videos = []; failure = error }
        let songs = await songsTask
        if let failure, songs.isEmpty { throw failure }
        let ids = Set(songs.map(\.id))
        return songs + videos.filter { !ids.contains($0.id) }
    }
    private func musicSongsOrEmpty(_ query: String) async -> [OnlineTrack] { (try? await musicSongs(query)) ?? [] }
    // MARK: Vídeos de YouTube (0.4.0: restaurados como segunda fuente, junto a YouTube Music)
    /// ANDROID y WEB se consultan A LA VEZ y gana el primero que responde con resultados (el perdedor
    /// se cancela); la página HTML de resultados queda como última vía. Sin cuenta de Google.
    private func youtubeVideos(_ query: String) async throws -> [OnlineTrack] {
        var failures: [String] = []
        let outcomes: [(String, Result<[OnlineTrack], Error>)] = await withTaskGroup(of: (String, Result<[OnlineTrack], Error>).self) { group in
            for client in ["ANDROID", "WEB"] {
                group.addTask { (client, await self.searchAttempt(query, client: client)) }
            }
            var collected: [(String, Result<[OnlineTrack], Error>)] = []
            for await outcome in group {
                if case .success(let results) = outcome.1, !results.isEmpty {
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
        do { try Task.checkCancellation(); return .success(try await youtubeSearch(query, client: client)) }
        catch { return .failure(error) }
    }
    private static func destination(_ response: URLResponse) -> String {
        // No query strings, tracking tokens, signed media URLs or personal cookies in errors.
        return (response.url?.host ?? "sin host") + (response.url?.path ?? "")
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
    private static func videoResults(_ object: Any) -> [OnlineTrack] {
        var tracks: [OnlineTrack] = []; collectVideos(object, into: &tracks)
        var seen: Set<String> = []
        return Array(tracks.filter { seen.insert($0.id).inserted }.prefix(25))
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
    /// 0.3.0: TODAS las consultas de catálogo van a YouTube Music (WEB_REMIX en music.youtube.com),
    /// verificado en vivo el 1 nov 2026: búsqueda de artistas/listas, página de artista, álbum y lista.
    private func publicJSON(_ endpoint: String, fields: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/" + endpoint + "?prettyPrint=false")!)
        request.httpMethod = "POST"; request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("67", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("1.20260101.01.00", forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        var body = fields
        body["context"] = ["client": ["clientName": "WEB_REMIX", "clientVersion": "1.20260101.01.00", "hl": "es", "gl": "ES"]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], object["error"] == nil else {
            throw OnlineFailure.message("YouTube Music no dejó consultar estos datos públicos. Prueba más tarde.")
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
        // 0.3.0: listas públicas de YouTube Music (antes: buscador de listas de YouTube).
        let response = try await publicJSON("search", fields: ["query": query, "params": "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU%3D"])
        var lists: [PublicPlaylist] = []
        Self.collectMusicPlaylists(response["contents"] ?? [:], into: &lists)
        var seen = Set<String>()
        return lists.filter { seen.insert($0.id).inserted }
    }
    // 0.3.0 (petición suya: todo con YouTube Music): discografía REAL de la página del artista en
    // YouTube Music — estantes «Álbumes» y «Singles y EPs», cada uno con su página de álbum MPRE.
    // Verificado en vivo (1 nov 2026): Anuel AA (UCbBaYg2UToDaoOwo-R6xi4g) → LLNM2 y 5 álbumes más,
    // y cada single con su año. Si el artista no tiene esos estantes devuelve [] y el llamador usa
    // el catálogo de antes (iTunes/Deezer), como siempre.
    func artistReleases(_ channel: PublicArtist) async throws -> [ArtistAlbum] {
        let data = try await artistPage(channel)
        return data.releases
    }
    /// 0.5.0: UNA sola lectura de la página del artista que devuelve sus canciones (estante
    /// «Canciones» y su lista completa), TODA su discografía (cada estante con botón «Más» tiene
    /// su propia página) y los artistas parecidos (estante «A los fans también les gusta»).
    struct ArtistPageData {
        var songs: [OnlineTrack] = []
        var releases: [ArtistAlbum] = []
        var related: [PublicArtist] = []
        var videos: [OnlineTrack] = []
        var live: [OnlineTrack] = []
        var featured: [PublicPlaylist] = []
    }
    func artistPage(_ channel: PublicArtist) async throws -> ArtistPageData {
        let page = try await publicJSON("browse", fields: ["browseId": channel.id])
        var data = ArtistPageData()
        var releaseMore: [(browseId: String, params: String, kind: String)] = []
        var songMore: (browseId: String, params: String)? = nil
        Self.collectMusicReleases(page, into: &data.releases, artist: channel.name, channelID: channel.id, more: &releaseMore)
        Self.collectArtistSongShelf(page, into: &data.songs, fallbackArtist: channel.name, channelID: channel.id, more: &songMore)
        Self.collectRelatedArtists(page, into: &data.related)
        Self.collectArtistExtras(page, data: &data, artist: channel.name)
        if let songMore, let sub = try? await publicJSON("browse", fields: ["browseId": songMore.browseId, "params": songMore.params]) {
            Self.collectMusicListTracks(sub, into: &data.songs, fallbackArtist: channel.name)
        }
        for extra in releaseMore.prefix(2) {
            guard var sub = try? await publicJSON("browse", fields: ["browseId": extra.browseId, "params": extra.params]) else { continue }
            Self.collectAlbumCards(sub, into: &data.releases, artist: channel.name, kind: extra.kind)
            // 0.5.4 (petición suya: «en los álbumes no salen todos»): la página completa de
            // discografía puede venir paginada; se siguen las continuaciones HASTA AGOTARLAS.
            // Freno de seguridad doble, sin bucle ilimitado: 20 páginas por estante y token
            // repetido (si el servidor devuelve la misma continuación, se para en vez de ciclar).
            // Si se alcanza el tope de 20 páginas quedando continuación, la lista queda
            // TRUNCADA: no se afirma completitud más allá de lo extraído.
            var pages = 0
            var seenTokens = Set<String>()
            while pages < 20, let token = Self.continuationToken(sub), seenTokens.insert(token).inserted {
                pages += 1
                guard let next = try? await publicJSON("browse", fields: ["continuation": token]) else { break }
                Self.collectAlbumCards(next, into: &data.releases, artist: channel.name, kind: extra.kind)
                sub = next
            }
        }
        var seenSongs = Set<String>()
        data.songs = data.songs.filter { seenSongs.insert($0.id).inserted }
        var seenAlbums = Set<String>()
        data.releases = data.releases.filter { seenAlbums.insert($0.youtubePlaylistID ?? "").inserted }
        var seenArtists = Set<String>()
        data.related = data.related.filter { seenArtists.insert($0.id).inserted }
        return data
    }
    /// Extras publicados en los estantes del propio artista. No se buscan vídeos por título.
    private static func collectArtistExtras(_ object: Any, data: inout ArtistPageData, artist: String) {
        if let dict = object as? [String: Any] {
            if let shelf = dict["musicCarouselShelfRenderer"] as? [String: Any] {
                let title = text(((shelf["header"] as? [String: Any])?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any])?["title"]).lowercased()
                let isVideo = title.contains("vídeos") || title == "videos" || title.contains("music videos")
                let isLive = title.contains("directo") || title.contains("live performances")
                let isFeatured = title.contains("destacado en") || title.contains("featured on")
                guard isVideo || isLive || isFeatured else { return }
                for item in shelf["contents"] as? [[String: Any]] ?? [] {
                    guard let card = item["musicTwoRowItemRenderer"] as? [String: Any] else { continue }
                    let name = text(card["title"])
                    guard !name.isEmpty else { continue }
                    let thumb = (((card["thumbnailRenderer"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                    let art = highResArtwork((thumb?.last?["url"] as? String).flatMap(URL.init(string:)))
                    let endpoint = card["navigationEndpoint"] as? [String: Any] ?? [:]
                    if isFeatured, let browse = endpoint["browseEndpoint"] as? [String: Any], let id = browse["browseId"] as? String, id.hasPrefix("VL") {
                        let owner = text(card["subtitle"])
                        data.featured.append(PublicPlaylist(id: String(id.dropFirst(2)), title: name, owner: owner, artworkURL: art, countLabel: "", ownerChannelID: nil))
                    } else if let watch = endpoint["watchEndpoint"] as? [String: Any], let id = watch["videoId"] as? String,
                              id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil {
                        let credit = text(card["subtitle"]).components(separatedBy: " • ").first ?? artist
                        let track = OnlineTrack(id: id, source: .youtube, title: name, artist: credit, artworkURL: art, isSong: false)
                        if isLive { data.live.append(track) } else { data.videos.append(track) }
                    }
                }
                return
            }
            for key in dict.keys.sorted() { if let value = dict[key] { collectArtistExtras(value, data: &data, artist: artist) } }
        } else if let array = object as? [Any] { for value in array { collectArtistExtras(value, data: &data, artist: artist) } }
    }
    /// 0.3.0: pistas del álbum EN ORDEN DE PISTA desde su propia página de YouTube Music
    /// (browse del MPRE; para fichas guardadas en la 3.4.x, la lista oficial VL). Verificado en
    /// vivo: LLNM2 de Anuel AA → 33 pistas con su videoId y duración.
    func youtubeAlbumTracks(_ album: ArtistAlbum) async throws -> [OnlineTrack] {
        guard let raw = album.youtubePlaylistID else { return [] }
        let browseId = raw.hasPrefix("MPRE") ? raw : "VL" + raw
        let object = try await publicJSON("browse", fields: ["browseId": browseId])
        var tracks: [OnlineTrack] = []
        Self.collectMusicListTracks(object, into: &tracks, fallbackArtist: album.artist)
        var seen = Set<String>()
        // 0.5.4 («las carátulas de las canciones en álbumes no van»): las filas de álbum MPRE de
        // YouTube Music no traen miniatura por pista (su propia ficha lista canciones sin carátula
        // individual); se usa la carátula del PROPIO álbum, que sí viene en la tarjeta del estante.
        return tracks.filter { seen.insert($0.id).inserted }.map { var t = $0; if t.artworkURL == nil { t.artworkURL = album.artworkURL }; return t }
    }
    /// Estantes «Álbumes» / «Singles y EPs» de la página del artista. 0.5.0: además recoge el
    /// botón «Más» de cada estante (browseEndpoint del PROPIO canal con params) para traer la
    /// discografía COMPLETA desde la página completa del estante, no solo la primera fila.
    private static func collectMusicReleases(_ object: Any, into albums: inout [ArtistAlbum], artist: String, channelID: String, more: inout [(browseId: String, params: String, kind: String)]) {
        if let dict = object as? [String: Any] {
            if let shelf = dict["musicCarouselShelfRenderer"] as? [String: Any] {
                let header = text(((shelf["header"] as? [String: Any])?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any])?["title"]).lowercased()
                if header.contains("lbum") || header.contains("single") || header.contains("sencillo") {
                    for item in shelf["contents"] as? [[String: Any]] ?? [] {
                        if var album = albumCard(item, artist: artist) {
                            album.releaseKind = header.contains("single") || header.contains("sencillo") ? "single" : "album"
                            albums.append(album)
                        }
                    }
                    if let endpoint = shelfMoreEndpoint(shelf, channelID: channelID) { more.append((endpoint.browseId, endpoint.params, header.contains("single") || header.contains("sencillo") ? "single" : "album")) }
                }
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectMusicReleases(v, into: &albums, artist: artist, channelID: channelID, more: &more) } }
        } else if let array = object as? [Any] { for v in array { collectMusicReleases(v, into: &albums, artist: artist, channelID: channelID, more: &more) } }
    }
    /// Tarjeta musicTwoRowItemRenderer con página de álbum MPRE (estante del artista o página
    /// completa «Más»): título, año del subtítulo y carátula grande. id ESTABLE (DJB2) como antes:
    /// hashValue cambia en cada ejecución y ArtistAlbum se guarda Codable.
    private static func albumCard(_ item: [String: Any], artist: String) -> ArtistAlbum? {
        guard let card = item["musicTwoRowItemRenderer"] as? [String: Any],
              let browse = (card["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String, browseId.hasPrefix("MPRE") else { return nil }
        let title = text(card["title"])
        guard !title.isEmpty else { return nil }
        let subtitleRuns = (card["subtitle"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
        let year = subtitleRuns.compactMap { $0["text"] as? String }.last(where: { $0.range(of: "^\\d{4}$", options: .regularExpression) != nil }) ?? ""
        let thumbnail = (((card["thumbnailRenderer"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
        var stableID = 5381
        for u in browseId.utf8 { stableID = ((stableID << 5) &+ stableID) &+ Int(u) }
        var album = ArtistAlbum(id: stableID, title: title, artist: artist,
                                artworkURL: highResArtwork((thumbnail?.last?["url"] as? String).flatMap(URL.init(string:))), year: year)
        album.youtubePlaylistID = browseId
        return album
    }
    /// Página completa de un estante («Más» de Álbumes o de Singles): todas las tarjetas MPRE,
    /// estén en la disposición que estén.
    private static func collectAlbumCards(_ object: Any, into albums: inout [ArtistAlbum], artist: String, kind: String? = nil) {
        if let dict = object as? [String: Any] {
            if dict["musicTwoRowItemRenderer"] != nil {
                if var album = albumCard(dict, artist: artist) { album.releaseKind = kind; albums.append(album) }
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectAlbumCards(v, into: &albums, artist: artist, kind: kind) } }
        } else if let array = object as? [Any] { for v in array { collectAlbumCards(v, into: &albums, artist: artist, kind: kind) } }
    }
    /// 0.5.0: estante «Canciones» de la página del artista (filas con videoId, duración y carátula)
    /// y su botón a la lista completa si viene (siempre del PROPIO canal, ver shelfMoreEndpoint).
    private static func collectArtistSongShelf(_ object: Any, into tracks: inout [OnlineTrack], fallbackArtist: String, channelID: String, more: inout (browseId: String, params: String)?) {
        if let dict = object as? [String: Any] {
            if let shelf = dict["musicShelfRenderer"] as? [String: Any] {
                let header = text(shelf["title"]).lowercased()
                if header.contains("cancion") || header.contains("songs") || header.contains("éxitos") {
                    collectMusicListTracks(shelf["contents"] ?? [], into: &tracks, fallbackArtist: fallbackArtist)
                    if more == nil, let endpoint = shelfMoreEndpoint(shelf, channelID: channelID) { more = endpoint }
                }
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectArtistSongShelf(v, into: &tracks, fallbackArtist: fallbackArtist, channelID: channelID, more: &more) } }
        } else if let array = object as? [Any] { for v in array { collectArtistSongShelf(v, into: &tracks, fallbackArtist: fallbackArtist, channelID: channelID, more: &more) } }
    }
    /// Botón «Más» de un estante. Se busca SOLO en el MARCO del estante (cabecera, título y
    /// bottomEndpoint), nunca dentro de las filas/tarjetas, para no colar destinos ajenos.
    /// Destinos aceptados (verificado en vivo, 2 nov 2026, página de Anuel AA): el propio canal con
    /// params (página completa del estante), «MPAD»+canal (discografía completa: «Más» de Singles
    /// devolvió 100 lanzamientos) y una lista VL del artista (pageType MUSIC_PAGE_TYPE_PLAYLIST:
    /// «Canciones más escuchadas» completa devolvió 100 pistas).
    private static func shelfMoreEndpoint(_ shelf: [String: Any], channelID: String) -> (browseId: String, params: String)? {
        let chrome: [Any] = [shelf["header"] as Any, shelf["title"] as Any, shelf["bottomEndpoint"] as Any]
        for piece in chrome {
            if let found = moreEndpointIn(piece, channelID: channelID) { return found }
        }
        return nil
    }
    private static func moreEndpointIn(_ object: Any, channelID: String) -> (browseId: String, params: String)? {
        if let dict = object as? [String: Any] {
            if let browse = dict["browseEndpoint"] as? [String: Any],
               let id = browse["browseId"] as? String, let params = browse["params"] as? String {
                let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
                if id == channelID || id == "MPAD" + channelID || pageType == "MUSIC_PAGE_TYPE_PLAYLIST" { return (id, params) }
            }
            for key in dict.keys.sorted() { if let v = dict[key], let found = moreEndpointIn(v, channelID: channelID) { return found } }
        } else if let array = object as? [Any] { for v in array { if let found = moreEndpointIn(v, channelID: channelID) { return found } } }
        return nil
    }
    /// 0.5.0: artistas parecidos del estante «A los fans también les gusta» (tarjetas con página UC).
    /// official queda en false: aquí no se comprueba la insignia del canal.
    private static func collectRelatedArtists(_ object: Any, into artists: inout [PublicArtist]) {
        if let dict = object as? [String: Any] {
            if let shelf = dict["musicCarouselShelfRenderer"] as? [String: Any] {
                let header = text(((shelf["header"] as? [String: Any])?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any])?["title"]).lowercased()
                if header.contains("fans") || header.contains("parecid") || header.contains("similar") || header.contains("related") || header.contains("también te guste") || header.contains("also like") {
                    for item in shelf["contents"] as? [[String: Any]] ?? [] {
                        guard let card = item["musicTwoRowItemRenderer"] as? [String: Any],
                              let browse = (card["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any],
                              let id = browse["browseId"] as? String, id.hasPrefix("UC") else { continue }
                        let artistName = text(card["title"])
                        guard !artistName.isEmpty else { continue }
                        let thumbnail = (((card["thumbnailRenderer"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                        artists.append(PublicArtist(id: id, name: artistName, artworkURL: highResArtwork((thumbnail?.last?["url"] as? String).flatMap(URL.init(string:))), official: false))
                    }
                }
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectRelatedArtists(v, into: &artists) } }
        } else if let array = object as? [Any] { for v in array { collectRelatedArtists(v, into: &artists) } }
    }
    /// 0.5.0 (petición suya: las imágenes «se ven muy mal»): YouTube Music entrega las carátulas
    /// pequeñas (hasta 226 px) y en tarjetas grandes se ven borrosas. El CDN de Google sirve el
    /// mismo arte en cualquier tamaño bajo demanda: se pide 544×544, el tamaño grande estándar de
    /// YouTube Music. Se reescriben imágenes de *.googleusercontent.com (lh3/ytN: verificado en vivo
    /// que las filas de búsqueda llegan a 120 px y la variante 544 responde 200); las de i.ytimg.com
    /// (vídeos) se dejan como están para no arriesgar carátulas inexistentes.
    static func highResArtwork(_ url: URL?) -> URL? {
        guard let url, url.host?.hasSuffix(".googleusercontent.com") == true else { return url }
        var value = url.absoluteString
        if let range = value.range(of: #"=w\d+-h\d+[^/]*$"#, options: .regularExpression) { value.replaceSubrange(range, with: "=w544-h544-l90-rj") }
        else { value += "=w544-h544-l90-rj" }
        return URL(string: value) ?? url
    }
    func playlistPage(_ id: String, continuation: String? = nil) async throws -> PublicPlaylistPage {
        let fields: [String: Any] = continuation.map { ["continuation": $0] } ?? ["browseId": "VL" + id]
        let object = try await publicJSON("browse", fields: fields)
        // 0.3.0: filas de YouTube Music (musicResponsiveListItemRenderer) en vez de vídeos de YouTube.
        let tree = object["contents"] ?? object["onResponseReceivedActions"] ?? object["onResponseReceivedEndpoints"] ?? object["continuationContents"] ?? [:]
        var tracks: [OnlineTrack] = []; Self.collectMusicListTracks(tree, into: &tracks, fallbackArtist: "YouTube Music")
        var seen = Set<String>()
        return PublicPlaylistPage(tracks: tracks.filter { seen.insert($0.id).inserted }, continuation: Self.continuationToken(tree))
    }
    func artistChannel(_ name: String) async throws -> PublicArtist? {
        // 0.3.0: buscador de artistas de YouTube Music (verificado en vivo: «Anuel AA» → su página
        // oficial UCbBaYg2UToDaoOwo-R6xi4g con tipo MUSIC_PAGE_TYPE_ARTIST).
        var object: [String: Any]
        do { object = try await publicJSON("search", fields: ["query": name, "params": "EgWKAQIgAWoMEA4QChADEAQQCRAF"]) }
        catch {
            // One retry: this endpoint fails now and then.
            try await Task.sleep(nanoseconds: 700_000_000)
            object = try await publicJSON("search", fields: ["query": name, "params": "EgWKAQIgAWoMEA4QChADEAQQCRAF"])
        }
        var artists: [PublicArtist] = []; Self.collectMusicArtists(object["contents"] ?? [:], into: &artists)
        func normal(_ value: String) -> String {
            ArtistCredit.key(value).lowercased()
                .replacingOccurrences(of: #"(?i)\b(vevo|official|oficial|topic|music|channel)\b"#, with: "", options: .regularExpression)
                .filter { $0.isLetter || $0.isNumber }
        }
        let wanted = normal(name)
        guard !wanted.isEmpty else { return nil }
        let exact = artists.filter { normal($0.name) == wanted }
        if let hit = exact.first { return hit }
        // No exact name: accept an artist page whose name contains the search (or the other way round), never an unrelated first result.
        let near = artists.filter { let other = normal($0.name); return !other.isEmpty && (other.contains(wanted) || wanted.contains(other)) }
        return near.first
    }
    // MARK: - 0.3.0: analizadores de filas de YouTube Music (WEB_REMIX)
    /// videoId del primer watchEndpoint dentro de UNA fila de lista (en YouTube Music vive en la
    /// primera columna o en el botón de reproducción superpuesto; las copias de la fila son el mismo vídeo).
    private static func musicRowVideoID(_ object: Any) -> String? {
        if let dict = object as? [String: Any] {
            if let watch = dict["watchEndpoint"] as? [String: Any], let id = watch["videoId"] as? String,
               id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil { return id }
            for key in dict.keys.sorted() { if let v = dict[key], let found = musicRowVideoID(v) { return found } }
        } else if let array = object as? [Any] { for v in array { if let found = musicRowVideoID(v) { return found } } }
        return nil
    }
    /// Pistas de listas de YouTube Music (álbum MPRE, lista VL): filas musicResponsiveListItemRenderer
    /// con su videoId. Duración de la columna fija («2:39») cuando viene; artista de la 2ª columna.
    /// Verificado en vivo: álbum LLNM2 (33 pistas) y lista RDCLAK5uy_ (44 pistas), 1 nov 2026.
    private static func collectMusicListTracks(_ object: Any, into tracks: inout [OnlineTrack], fallbackArtist: String) {
        if let dict = object as? [String: Any] {
            if let row = dict["musicResponsiveListItemRenderer"] as? [String: Any], let id = musicRowVideoID(row) {
                let columns = (row["flexColumns"] as? [[String: Any]] ?? []).compactMap { ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any] }
                let title = text(columns.first)
                guard !title.isEmpty else { return }
                var seconds: Double? = nil
                if let fixed = ((row["fixedColumns"] as? [[String: Any]])?.first?["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any])?["text"] as? [String: Any] {
                    let parts = text(fixed).split(separator: ":").compactMap { Double(String($0)) }
                    if !parts.isEmpty { seconds = parts.reduce(0) { $0 * 60 + $1 } }
                }
                let secondRuns = (columns.count > 1 ? columns[1]["runs"] as? [[String: Any]] : nil) ?? []
                var groups: [String] = [""]
                for part in secondRuns.compactMap({ $0["text"] as? String }) { if part == " • " { groups.append("") } else { groups[groups.count - 1] += part } }
                let artist = (groups.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let thumbnail = (((row["thumbnail"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                tracks.append(OnlineTrack(id: id, source: .youtube, title: title,
                                          artist: artist.isEmpty ? fallbackArtist : artist, seconds: seconds,
                                          artworkURL: highResArtwork((thumbnail?.last?["url"] as? String).flatMap(URL.init(string:))),
                                          explicit: rowIsExplicit(row) ? true : nil))
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectMusicListTracks(v, into: &tracks, fallbackArtist: fallbackArtist) } }
        } else if let array = object as? [Any] { for v in array { collectMusicListTracks(v, into: &tracks, fallbackArtist: fallbackArtist) } }
    }
    /// Artistas de la búsqueda de YouTube Music: filas con página de artista (MUSIC_PAGE_TYPE_ARTIST).
    /// En YouTube Music esa página ES la oficial del artista, así que official = true.
    private static func collectMusicArtists(_ object: Any, into artists: inout [PublicArtist]) {
        if let dict = object as? [String: Any] {
            if let row = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let browse = (row["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any],
               let id = browse["browseId"] as? String, id.hasPrefix("UC"),
               ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String == "MUSIC_PAGE_TYPE_ARTIST" {
                let columns = (row["flexColumns"] as? [[String: Any]] ?? []).compactMap { ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any] }
                let name = text(columns.first)
                let thumbnail = (((row["thumbnail"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                if !name.isEmpty {
                    artists.append(PublicArtist(id: id, name: name, artworkURL: highResArtwork((thumbnail?.last?["url"] as? String).flatMap(URL.init(string:))), official: true))
                }
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectMusicArtists(v, into: &artists) } }
        } else if let array = object as? [Any] { for v in array { collectMusicArtists(v, into: &artists) } }
    }
    /// Listas públicas de la búsqueda de YouTube Music: filas con página de lista (browseId «VL…»).
    /// El id se guarda SIN el prefijo «VL», como siempre, para que playlistPage lo recomponga igual.
    private static func collectMusicPlaylists(_ object: Any, into lists: inout [PublicPlaylist]) {
        if let dict = object as? [String: Any] {
            if let row = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let browse = (row["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any],
               let browseId = browse["browseId"] as? String, browseId.hasPrefix("VL"),
               ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String == "MUSIC_PAGE_TYPE_PLAYLIST" {
                let columns = (row["flexColumns"] as? [[String: Any]] ?? []).compactMap { ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any] }
                let title = text(columns.first)
                let subtitleRuns = (columns.count > 1 ? columns[1]["runs"] as? [[String: Any]] : nil) ?? []
                var groups: [String] = [""]
                for part in subtitleRuns.compactMap({ $0["text"] as? String }) { if part == " • " { groups.append("") } else { groups[groups.count - 1] += part } }
                let owner = (groups.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = groups.dropFirst().joined(separator: " • ").trimmingCharacters(in: .whitespacesAndNewlines)
                let ownerChannel = ((subtitleRuns.first?["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
                let thumbnail = (((row["thumbnail"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                if !title.isEmpty {
                    lists.append(PublicPlaylist(id: String(browseId.dropFirst(2)), title: title, owner: owner,
                                                artworkURL: highResArtwork((thumbnail?.last?["url"] as? String).flatMap(URL.init(string:))),
                                                countLabel: detail.isEmpty ? "Lista pública" : detail, ownerChannelID: ownerChannel))
                }
                return
            }
            for key in dict.keys.sorted() { if let v = dict[key] { collectMusicPlaylists(v, into: &lists) } }
        } else if let array = object as? [Any] { for v in array { collectMusicPlaylists(v, into: &lists) } }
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
    private static func text(_ object: Any?) -> String {
        guard let dictionary = object as? [String: Any] else { return "" }
        if let simple = dictionary["simpleText"] as? String { return simple }
        return (dictionary["runs"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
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
    /// 0.4.0: primera vía de audio como la app de YouTube Music para iPhone (IOS_MUSIC), contra
    /// music.youtube.com; si esta red la rechaza, el escalón VISIONOS (YouTube) va detrás.
    /// Misma disciplina de siempre: una petición player, validación del enlace (inicio y final en
    /// paralelo) y visitor anónimo solo si la primera petición lo exige.
    private func musicAudio(_ id: String) async throws -> URL {
        let userAgent = "com.google.ios.youtubemusic/8.10 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)"
        let hadVisitor = visitorCache != nil
        // Petición de visitor COMPARTIDA y EN PARALELO: solo se espera si el primer intento falla.
        let pending: Task<String?, Never>? = hadVisitor ? nil : Task { await self.sharedVisitor() }
        do {
            return try await musicPlayer(id: id, userAgent: userAgent, visitor: visitorCache)
        } catch {
            try Task.checkCancellation()
            if let pending { _ = await pending.value }
            // Reintento único y solo si el primer intento NO tenía visitor: ciertas redes/IP lo exigen
            // para soltar el audio; con el mismo visitor ya fallado, repetir no aporta nada.
            guard !hadVisitor, let visitor = visitorCache else { throw error }
            return try await musicPlayer(id: id, userAgent: userAgent, visitor: visitor)
        }
    }
    private func musicPlayer(id: String, userAgent: String, visitor: String?) async throws -> URL {
        try Task.checkCancellation()
        // La clave pública del cliente IOS_MUSIC, igual que la envía la app oficial y YouTubeKit.
        var request = URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/player?prettyPrint=false&key=AIzaSyBAETezhkwP0ZWA02RsqT1zu78Fpt0bC_s")!)
        request.timeoutInterval = 10 // b231: techo duro por petición (antes heredaba 25 s y cada vía podía comerse medio minuto colgada)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("26", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("8.10", forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let body: [String: Any] = ["context": ["client": ["clientName": "IOS_MUSIC", "clientVersion": "8.10", "deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iOS", "osVersion": "18.3.2.22D82"]],
                                  "videoId": id, "contentCheckOk": true, "racyCheckOk": true,
                                  "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw OnlineFailure.message("YT/MUSIC/PLAYER: HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw OnlineFailure.message("YT/MUSIC/JSON: respuesta inválida")
        }
        let playability = object["playabilityStatus"] as? [String: Any]
        guard playability?["status"] as? String == "OK" else {
            throw OnlineFailure.message("YT/MUSIC/PLAYER: " + (playability?["status"] as? String ?? "sin estado") + " - " + (playability?["reason"] as? String ?? "sin motivo"))
        }
        if let details = object["videoDetails"] as? [String: Any], let text = details["lengthSeconds"] as? String, let length = Double(text), length > 0 { lengthCache[id] = length }
        let streaming = object["streamingData"] as? [String: Any]
        let allAudio = (streaming?["adaptiveFormats"] as? [[String: Any]] ?? []).filter {
            ($0["mimeType"] as? String ?? "").hasPrefix("audio/mp4") && $0["drmFamilies"] == nil
        }
        let formats = allAudio.filter {
            let audio = $0["audioTrack"] as? [String: Any]
            return $0["url"] is String && audio?["audioIsDefault"] as? Bool != false
        }.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
        return try await firstPlayableAudio(formats, hadCipheredOnly: formats.isEmpty && !allAudio.isEmpty, tag: "YT/MUSIC")
    }
    /// 0.4.0: validación COMPARTIDA del enlace de audio (inicio y final en paralelo), igual para la
    /// vía de Music que para la de VISIONOS. Devuelve la primera URL de googlevideo que responde 206
    /// con audio de verdad; el mensaje conserva qué itag falló y por qué.
    private func firstPlayableAudio(_ formats: [[String: Any]], hadCipheredOnly: Bool, tag: String) async throws -> URL {
        // alpha 2: distinguir «sin formatos» de «solo formatos CIFRADOS» (signatureCipher): son causas
        // distintas y el mensaje tiene que decir cuál pasó (el respaldo de la librería sí descifra).
        if hadCipheredOnly {
            throw OnlineFailure.message(tag + "/AUDIO: solo formatos cifrados (signatureCipher), sin URL M4A directa")
        }
        var failures: [String] = []
        for format in formats.prefix(2) {
            try Task.checkCancellation()
            guard let value = format["url"] as? String, let url = URL(string: value), url.scheme == "https",
                  let host = url.host?.lowercased(), host == "googlevideo.com" || host.hasSuffix(".googlevideo.com") else { continue }
            var probe = URLRequest(url: url); probe.timeoutInterval = 12
            probe.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
            // Inicio y final se comprueban a la vez cuando el formato declara su tamaño (un viaje menos).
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
        throw OnlineFailure.message(tag + "/AUDIO: " + (failures.isEmpty ? "sin URL M4A directa" : failures.joined(separator: "; ")))
    }
    /// 0.4.0: el MISMO vídeo pedido como lo haría la app de YouTube para Vision Pro (VISIONOS).
    /// Sin cuenta ni token de verificación: cliente anónimo, como la vía de Music. Misma disciplina:
    /// una petición player, la validación compartida del enlace y visitor anónimo solo si hace falta.
    private func visionAudio(_ id: String) async throws -> URL {
        let userAgent = "com.google.ios.youtube/1.02 (RealityDevice14,1; U; CPU visionOS 25_6_0 like Mac OS X)"
        let hadVisitor = visitorCache != nil
        // Petición de visitor COMPARTIDA y EN PARALELO: solo se espera si el primer intento falla.
        let pending: Task<String?, Never>? = hadVisitor ? nil : Task { await self.sharedVisitor() }
        do {
            return try await visionPlayer(id: id, userAgent: userAgent, visitor: visitorCache)
        } catch {
            try Task.checkCancellation()
            if let pending { _ = await pending.value }
            // Reintento único y solo si el primer intento NO tenía visitor, igual que en la vía Music.
            guard !hadVisitor, let visitor = visitorCache else { throw error }
            return try await visionPlayer(id: id, userAgent: userAgent, visitor: visitor)
        }
    }
    private func visionPlayer(id: String, userAgent: String, visitor: String?) async throws -> URL {
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.timeoutInterval = 10 // b231: techo duro por petición (antes heredaba 25 s y cada vía podía comerse medio minuto colgada)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("101", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("1.02", forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        var client: [String: Any] = ["clientName": "VISIONOS", "clientVersion": "1.02", "clientScreen": "WATCH", "platform": "MOBILE",
                                     "deviceMake": "Apple", "deviceModel": "RealityDevice14,1",
                                     "osName": "visionOS", "osVersion": "25.6.0.23O471", "hl": "es", "gl": "ES"]
        if let visitor { client["visitorData"] = visitor }
        let body: [String: Any] = ["context": ["client": client],
                                  "videoId": id, "contentCheckOk": true, "racyCheckOk": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw OnlineFailure.message("YT/VISIONOS/PLAYER: HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw OnlineFailure.message("YT/VISIONOS/JSON: respuesta inválida")
        }
        let playability = object["playabilityStatus"] as? [String: Any]
        guard playability?["status"] as? String == "OK" else {
            throw OnlineFailure.message("YT/VISIONOS/PLAYER: " + (playability?["status"] as? String ?? "sin estado") + " - " + (playability?["reason"] as? String ?? "sin motivo"))
        }
        if let details = object["videoDetails"] as? [String: Any], let text = details["lengthSeconds"] as? String, let length = Double(text), length > 0 { lengthCache[id] = length }
        let streaming = object["streamingData"] as? [String: Any]
        // Solo audio M4A (itag 140 y similares): AVPlayer no reproduce el WebM/Opus adaptativo.
        let allAudio = (streaming?["adaptiveFormats"] as? [[String: Any]] ?? []).filter {
            ($0["mimeType"] as? String ?? "").hasPrefix("audio/mp4") && $0["drmFamilies"] == nil
        }
        let formats = allAudio.filter {
            let audio = $0["audioTrack"] as? [String: Any]
            return $0["url"] is String && audio?["audioIsDefault"] as? Bool != false
        }.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
        return try await firstPlayableAudio(formats, hadCipheredOnly: formats.isEmpty && !allAudio.isEmpty, tag: "YT/VISIONOS")
    }
    /// b226: petición player anónima genérica (SIN cuenta): la misma disciplina que la vía VISIONOS —
    /// una petición, validación del enlace y visitor anónimo compartido solo si hace falta.
    private func guestAudio(_ id: String, userAgent: String, clientName: String, clientVersion: String, client: [String: Any], embed: Bool, tag: String) async throws -> URL {
        let hadVisitor = visitorCache != nil
        let pending: Task<String?, Never>? = hadVisitor ? nil : Task { await self.sharedVisitor() }
        do {
            return try await guestPlayer(id: id, userAgent: userAgent, clientName: clientName, clientVersion: clientVersion, client: client, embed: embed, visitor: visitorCache, tag: tag)
        } catch {
            try Task.checkCancellation()
            if let pending { _ = await pending.value }
            guard !hadVisitor, let visitor = visitorCache else { throw error }
            return try await guestPlayer(id: id, userAgent: userAgent, clientName: clientName, clientVersion: clientVersion, client: client, embed: embed, visitor: visitor, tag: tag)
        }
    }
    private func guestPlayer(id: String, userAgent: String, clientName: String, clientVersion: String, client base: [String: Any], embed: Bool, visitor: String?, tag: String) async throws -> URL {
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.timeoutInterval = 10 // b231: techo duro por petición (antes heredaba 25 s y cada vía podía comerse medio minuto colgada)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(clientName, forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        var client = base
        if let visitor { client["visitorData"] = visitor }
        var context: [String: Any] = ["client": client]
        if embed { context["thirdParty"] = ["embedUrl": "https://www.youtube.com/"] }
        let body: [String: Any] = ["context": context,
                                  "videoId": id, "contentCheckOk": true, "racyCheckOk": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw OnlineFailure.message(tag + "/PLAYER: HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw OnlineFailure.message(tag + "/JSON: respuesta inválida")
        }
        let playability = object["playabilityStatus"] as? [String: Any]
        guard playability?["status"] as? String == "OK" else {
            throw OnlineFailure.message(tag + "/PLAYER: " + (playability?["status"] as? String ?? "sin estado") + " - " + (playability?["reason"] as? String ?? "sin motivo"))
        }
        if let details = object["videoDetails"] as? [String: Any], let text = details["lengthSeconds"] as? String, let length = Double(text), length > 0 { lengthCache[id] = length }
        let streaming = object["streamingData"] as? [String: Any]
        let allAudio = (streaming?["adaptiveFormats"] as? [[String: Any]] ?? []).filter {
            ($0["mimeType"] as? String ?? "").hasPrefix("audio/mp4") && $0["drmFamilies"] == nil
        }
        let formats = allAudio.filter {
            let audio = $0["audioTrack"] as? [String: Any]
            return $0["url"] is String && audio?["audioIsDefault"] as? Bool != false
        }.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
        return try await firstPlayableAudio(formats, hadCipheredOnly: formats.isEmpty && !allAudio.isEmpty, tag: tag)
    }
    /// b226: vía TV — el cliente de las teles (TVHTML5_SIMPLY_EMBEDDED_PLAYER), anónimo.
    private func tvAudio(_ id: String) async throws -> URL {
        let userAgent = "Mozilla/5.0 (SMART-TV; LINUX; Tizen 7.0) AppleWebKit/537.36 (KHTML, like Gecko) 120.0.0.0 TV Safari/537.36"
        let client: [String: Any] = ["clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER", "clientVersion": "1.0", "clientScreen": "EMBED", "hl": "es", "gl": "ES"]
        return try await guestAudio(id, userAgent: userAgent, clientName: "85", clientVersion: "1.0", client: client, embed: true, tag: "YT/TV")
    }
    /// b226: vía Quest — el cliente Android VR de YouTube, anónimo.
    private func androidVrAudio(_ id: String) async throws -> URL {
        let userAgent = "com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
        let client: [String: Any] = ["clientName": "ANDROID_VR", "clientVersion": "1.61.48", "deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": 32, "hl": "es", "gl": "ES"]
        return try await guestAudio(id, userAgent: userAgent, clientName: "28", clientVersion: "1.61.48", client: client, embed: false, tag: "YT/ANDROID_VR")
    }
    // MARK: - b228: sesión de YouTube iniciada por ÉL dentro de la app (petición suya del 9 dic)
    /// b228: la sesión la inicia él en Ajustes > YouTube, en una vista web del sistema. La contraseña
    /// la escribe él en la página de Google: la app NUNCA la ve, la pide ni la guarda. Lo que queda en
    /// el iPhone son las cookies de youtube.com en el almacén web de la app (ni se suben ni se copian).
    /// Con sesión iniciada, YouTube no pide el comprobante de no-bot: es la vía que él pidió.
    static let webUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
    static let webClientVersion = "2.20251204.01.00"
    /// Cabeceras de la sesión: SAPISIDHASH (firma SHA-1 del SAPISID con la hora, el esquema estándar
    /// que usan las herramientas abiertas) + la cadena de cookies de youtube.com. nil si no hay sesión.
    static func youTubeSessionAuth() async -> (authorization: String, cookie: String)? {
        let store = await MainActor.run { WKWebsiteDataStore.default() }
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.httpCookieStore.getAllCookies { found in cont.resume(returning: found) }
        }
        let youtube = cookies.filter { $0.domain.contains("youtube.com") }
        guard let sapisid = (youtube.first { $0.name == "__Secure-3PAPISID" }
                             ?? youtube.first { $0.name == "__Secure-1PAPISID" }
                             ?? youtube.first { $0.name == "SAPISID" })?.value, !sapisid.isEmpty else { return nil }
        let stamp = String(Int(Date().timeIntervalSince1970))
        let digest = Insecure.SHA1.hash(data: Data((stamp + " " + sapisid + " https://www.youtube.com").utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let cookie = youtube.map { $0.name + "=" + $0.value }.joined(separator: "; ")
        return ("SAPISIDHASH " + stamp + "_" + hex, cookie)
    }
    static func youTubeSessionActive() async -> Bool { await youTubeSessionAuth() != nil }
    /// Cierra la sesión: borra las cookies de YouTube/Google del almacén web de la app. No toca nada más.
    static func signOutYouTube() async {
        let store = await MainActor.run { WKWebsiteDataStore.default() }
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.httpCookieStore.getAllCookies { found in cont.resume(returning: found) }
        }
        for cookie in cookies where cookie.domain.contains("youtube.com") || cookie.domain.contains("google.com") {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                store.httpCookieStore.delete(cookie) { cont.resume() }
            }
        }
    }
    /// b228: cliente WEB de YouTube CON su sesión (la que él inicia en Ajustes). Es la primera vía:
    /// sin sesión falla al momento (sin red) y la cadena sigue con las vías anónimas de siempre.
    private func webSessionAudio(_ id: String) async throws -> URL {
        let tag = "YT/WEB+SESION"
        guard let auth = await Self.youTubeSessionAuth() else {
            throw OnlineFailure.message(tag + ": sin sesión — se inicia en Ajustes > YouTube (voluntaria)")
        }
        try Task.checkCancellation()
        let visitor = visitorCache
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.timeoutInterval = 10 // b231: techo duro por petición (antes heredaba 25 s y cada vía podía comerse medio minuto colgada)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue(Self.webClientVersion, forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(auth.authorization, forHTTPHeaderField: "Authorization")
        request.setValue(auth.cookie, forHTTPHeaderField: "Cookie")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        var client: [String: Any] = ["clientName": "WEB", "clientVersion": Self.webClientVersion, "hl": "es", "gl": "ES"]
        if let visitor { client["visitorData"] = visitor }
        let body: [String: Any] = ["context": ["client": client],
                                  "videoId": id, "contentCheckOk": true, "racyCheckOk": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw OnlineFailure.message(tag + "/PLAYER: HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw OnlineFailure.message(tag + "/JSON: respuesta inválida")
        }
        let playability = object["playabilityStatus"] as? [String: Any]
        guard playability?["status"] as? String == "OK" else {
            throw OnlineFailure.message(tag + "/PLAYER: " + (playability?["status"] as? String ?? "sin estado") + " - " + (playability?["reason"] as? String ?? "sin motivo"))
        }
        if let details = object["videoDetails"] as? [String: Any], let text = details["lengthSeconds"] as? String, let length = Double(text), length > 0 { lengthCache[id] = length }
        let streaming = object["streamingData"] as? [String: Any]
        let allAudio = (streaming?["adaptiveFormats"] as? [[String: Any]] ?? []).filter {
            ($0["mimeType"] as? String ?? "").hasPrefix("audio/mp4") && $0["drmFamilies"] == nil
        }
        let formats = allAudio.filter {
            let audio = $0["audioTrack"] as? [String: Any]
            return $0["url"] is String && audio?["audioIsDefault"] as? Bool != false
        }.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
        return try await firstPlayableAudio(formats, hadCipheredOnly: formats.isEmpty && !allAudio.isEmpty, tag: tag)
    }
    /// b226: último respaldo — instancias abiertas de Piped. La instancia resuelve desde sus
    /// servidores y devuelve el enlace de audio; sin cuenta por ningún lado.
    private func pipedAudio(_ id: String) async throws -> URL {
        let instances = ["https://pipedapi.kavin.rocks", "https://api.piped.private.coffee", "https://pipedapi.reallyaweso.me"]
        var last = "sin instancia disponible"
        for base in instances {
            do {
                var request = URLRequest(url: URL(string: base + "/streams/" + id)!)
                request.timeoutInterval = 8
                let (bytes, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      let audios = object["audioStreams"] as? [[String: Any]] else { last = base + ": respuesta inválida"; continue }
                let m4a = audios.filter { ($0["mimeType"] as? String ?? "").hasPrefix("audio/mp4") }.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
                guard let text = m4a.first?["url"] as? String, let url = URL(string: text) else { last = base + ": sin audio m4a"; continue }
                return url
            } catch { last = base + ": " + error.localizedDescription }
        }
        throw OnlineFailure.message("PIPED: " + last)
    }
    /// b227: vía con poToken — el «comprobante de no-bot» que YouTube pide, generado en el propio
    /// iPhone con JavaScriptCore (PoTokenMinter, puerto de SmartTubeIOS/BgUtils). SIN cuenta, SIN
    /// cookies de cuenta. Cliente IOS de YouTube + visitor anónimo + poToken en
    /// serviceIntegrityDimensions; el enlace de audio lleva además &pot= para que valide el CDN.
    private func iosPoAudio(_ id: String) async throws -> URL {
        let visitor = await sharedVisitor()
        let pot = try await poMinter.token(for: id)
        let userAgent = "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.timeoutInterval = 10 // b231: techo duro por petición (antes heredaba 25 s y cada vía podía comerse medio minuto colgada)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("5", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("21.26.4", forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        var client: [String: Any] = ["clientName": "IOS", "clientVersion": "21.26.4", "deviceMake": "Apple", "deviceModel": "iPhone16,2",
                                     "osName": "iOS", "osVersion": "18.3.2.22D82", "hl": "es", "gl": "ES"]
        if let visitor { client["visitorData"] = visitor }
        let body: [String: Any] = ["context": ["client": client],
                                  "videoId": id, "contentCheckOk": true, "racyCheckOk": true,
                                  "serviceIntegrityDimensions": ["poToken": pot]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw OnlineFailure.message("YT/IOS+PO/PLAYER: HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw OnlineFailure.message("YT/IOS+PO/JSON: respuesta inválida")
        }
        let playability = object["playabilityStatus"] as? [String: Any]
        guard playability?["status"] as? String == "OK" else {
            throw OnlineFailure.message("YT/IOS+PO/PLAYER: " + (playability?["status"] as? String ?? "sin estado") + " - " + (playability?["reason"] as? String ?? "sin motivo"))
        }
        if let details = object["videoDetails"] as? [String: Any], let text = details["lengthSeconds"] as? String, let length = Double(text), length > 0 { lengthCache[id] = length }
        let streaming = object["streamingData"] as? [String: Any]
        let allAudio = (streaming?["adaptiveFormats"] as? [[String: Any]] ?? []).filter {
            ($0["mimeType"] as? String ?? "").hasPrefix("audio/mp4") && $0["drmFamilies"] == nil
        }
        let formats = allAudio.filter {
            let audio = $0["audioTrack"] as? [String: Any]
            return $0["url"] is String && audio?["audioIsDefault"] as? Bool != false
        }.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
        // &pot= en el enlace: el CDN valida el token también al pedir los bytes (política GVS de YouTube).
        let patched = formats.map { format -> [String: Any] in
            var copy = format
            if let value = copy["url"] as? String { copy["url"] = value + (value.contains("?") ? "&" : "?") + "pot=" + pot }
            return copy
        }
        return try await firstPlayableAudio(patched, hadCipheredOnly: patched.isEmpty && !allAudio.isEmpty, tag: "YT/IOS+PO")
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
    func stream(_ track: OnlineTrack, speculative: Bool = false) async throws -> URL {
        if let url = track.streamURL { return url }
        let key = track.source.rawValue + ":" + track.id
        // 3.2 beta 5: se reusa hasta la caducidad que trae el PROPIO enlace (parámetro «expire», con
        // 2 min de margen) en vez de una ventana fija; sin ese dato, la prudencia anterior (20 min).
        // Si un enlace caducó, el reintento automático con enlace fresco (ya existente) lo resuelve solo.
        if let cached = urlCache[key], Date() < cached.until { return cached.url }
        if let running = inflight[key] { return try await running.value }
        let task = Task { try await self.resolve(track, speculative: speculative) }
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
    func prefetch(_ track: OnlineTrack) async { _ = try? await stream(track, speculative: true) }
    // MARK: - Musyx Lab 0.4.0: cadena de resolutores YouTube Music + YouTube (VISIONOS), con memoria y enfriamiento
    /// Escalones para conseguir el audio, en orden natural. El último que funcionó se prueba primero;
    /// uno que falla 3 veces seguidas se aparca 5 min para no pagar su timeout en cada canción.
    /// Idea genérica de tolerancia a fallos, implementación propia.
    private enum AudioRung: String, CaseIterable {
        case webSessionDirect = "YT/WEB+SESION"
        case musicDirect = "YT/MUSIC"
        case visionDirect = "YT/VISIONOS"
        case iosPoDirect = "YT/IOS+PO"
        case tvDirect = "YT/TV"
        case androidVrDirect = "YT/ANDROID_VR"
        case piped = "PIPED"
        case ytMusicKit = "YT/MUSIC/KIT"
    }
    private var lastWorkingRung: AudioRung?
    private var rungFailures: [AudioRung: Int] = [:]
    private var rungCooldownUntil: [AudioRung: Date] = [:]
    /// 0.3.0 alpha 2: último error REAL de cada escalón, para que la pausa no tape la causa.
    private var lastRungError: [AudioRung: String] = [:]
    private func orderedRungs() -> [AudioRung] {
        let natural = AudioRung.allCases
        guard let last = lastWorkingRung else { return natural }
        return [last] + natural.filter { $0 != last }
    }
    private func rungCoolingDown(_ rung: AudioRung) -> Bool {
        guard let until = rungCooldownUntil[rung] else { return false }
        if Date() < until { return true }
        rungCooldownUntil[rung] = nil
        return false
    }
    private func rungSucceeded(_ rung: AudioRung) {
        lastWorkingRung = rung
        rungFailures[rung] = 0
        rungCooldownUntil[rung] = nil
        lastRungError[rung] = nil
    }
    /// Fallo propio de ESA canción (restricción de contenido del vídeo) vs fallo del método/red.
    /// Los primeros no aparcan el escalón: no dicen nada de las demás canciones.
    private nonisolated static func systemicFailure(_ error: Error) -> Bool {
        let message = (error as NSError).localizedDescription
        for status in ["UNPLAYABLE", "CONTENT_CHECK_REQUIRED", "AGE_CHECK_REQUIRED", "LIVE_STREAM_OFFLINE"] {
            if message.contains("PLAYER: " + status) { return false }
        }
        return true
    }
    /// 0.3.0 alpha 2: counted = false en precarga (especulativa: sus fallos no castigan al usuario)
    /// y en fallos propios de la canción. El último error real se conserva siempre, cuente o no.
    private func rungFailed(_ rung: AudioRung, error: Error, counted: Bool) {
        lastRungError[rung] = (error as NSError).localizedDescription
        guard counted, Self.systemicFailure(error) else { return }
        let count = (rungFailures[rung] ?? 0) + 1
        rungFailures[rung] = count
        if lastWorkingRung == rung { lastWorkingRung = nil }
        if count >= 3 {
            rungCooldownUntil[rung] = Date().addingTimeInterval(300)
            rungFailures[rung] = 0
        }
    }
    /// b231 (su queja: toca una canción y NO pasa nada, ni error): cada vía tiene un techo duro de
    /// tiempo. Si se queda colgada (una IP bloqueada suele dejar la conexión muerta en vez de
    /// responder), se cancela sola, la cadena pasa a la siguiente vía y el motivo queda apuntado.
    /// Antes una vía colgada podía comerse medio minuto… y había ocho: minutos de silencio total.
    private func runRung<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw OnlineFailure.message("colgada " + String(Int(seconds)) + " s sin responder (se cancela y sigue la cadena)")
            }
            do {
                guard let value = try await group.next() else { throw OnlineFailure.message("sin resultado") }
                group.cancelAll()
                return value
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }
    private func resolve(_ track: OnlineTrack, speculative: Bool = false) async throws -> URL {
        if let url = track.streamURL { return url }
        try Task.checkCancellation()
        // Explicitly local-only. Never enable .remote or OAuth as a fallback.
        var failures: [String] = []
        let chainStart = Date()
        for rung in orderedRungs() {
            try Task.checkCancellation()
            // b231: techo TOTAL de la cadena — siempre hay respuesta (audio o error) en ~75 s como mucho.
            if Date().timeIntervalSince(chainStart) > 75 {
                failures.append("TIEMPO TOTAL agotado (75 s)")
                break
            }
            if rungCoolingDown(rung) {
                // La pausa nunca tapa la causa: se muestra el último error real del escalón.
                var note = rung.rawValue + ": en pausa 5 min tras 3 fallos"
                if let last = lastRungError[rung] { note += " — último: " + last }
                failures.append(note)
                continue
            }
            do {
                let url = try await runRung(18) { try await self.resolve(rung, id: track.id) }
                rungSucceeded(rung)
                return url
            } catch {
                rungFailed(rung, error: error, counted: !speculative)
                failures.append(rung.rawValue + ": " + Self.diagnostic(error))
            }
        }
        throw OnlineFailure.message(failures.joined(separator: " | ") + " | vídeo " + track.id)
    }
    private func resolve(_ rung: AudioRung, id: String) async throws -> URL {
        switch rung {
        case .webSessionDirect:
            // b228 (petición suya del 9 dic): si inició sesión de Google en Ajustes > YouTube, el
            // cliente WEB con sus cookies no pasa por el comprobante de no-bot. Sin sesión falla al
            // momento (sin red) y la cadena sigue con las vías anónimas.
            return try await webSessionAudio(id)
        case .musicDirect:
            // 0.3.0: una petición player de YouTube Music + validación del enlace (inicio y final en
            // paralelo). Es el camino corto: sin página de vídeo ni JavaScript de por medio.
            return try await musicAudio(id)
        case .visionDirect:
            // 0.4.0 (petición suya: YouTube y YouTube Music): segunda vía de audio pidiendo el MISMO
            // vídeo como el cliente de YouTube para Vision Pro (VISIONOS). Las dos referencias
            // revisadas hoy (Liner y Skipii, 2 nov 2026) lo usan porque sirve enlaces de audio
            // completos sin el token de verificación que exigen los clientes de iOS/Android.
            return try await visionAudio(id)
        case .iosPoDirect:
            // b227: cliente IOS de YouTube + poToken generado en el iPhone (BotGuard/JSC, sin cuenta).
            // Es la vía pensada para cuando YouTube pide «no eres un bot»: el token ES ese comprobante.
            return try await iosPoAudio(id)
        case .tvDirect:
            // b226 (bot-gate, su captura LOGIN_REQUIRED): cliente de las teles (TVHTML5_SIMPLY_EMBEDDED_PLAYER),
            // el que usa yt-dlp cuando los clientes de iOS/Music piden iniciar sesión. Anónimo: SIN
            // cuenta, SIN cookies de cuenta, como toda la app.
            return try await tvAudio(id)
        case .androidVrDirect:
            // b226: cliente de las gafas Quest (ANDROID_VR), otra vía anónima clásica que suele seguir
            // dando enlaces directos cuando el bot-gate cierra a los clientes de móvil.
            return try await androidVrAudio(id)
        case .piped:
            // b226: último respaldo sin cuenta — instancias abiertas de Piped resuelven el audio desde
            // SUS servidores, así la IP de él no pasa por el bot-gate. Frágil (van y vienen), por eso
            // va después de las vías directas.
            return try await pipedAudio(id)
        case .ytMusicKit:
            // Respaldo: YouTubeKit con clientes de YouTube Music (IOS_MUSIC / ANDROID_MUSIC) y
            // descifrado local de firmas. Cuesta más viajes (página de vídeo + JS del reproductor),
            // por eso va el último; si YouTube lo rechaza, el enfriamiento lo aparca 5 min.
            return try await kitAudio(id)
        }
    }
    private func kitAudio(_ id: String) async throws -> URL {
        let streams = try await YouTube(videoID: id, useOAuth: false, allowOAuthCache: false, methods: [.local], clientSet: .music).streams
        guard let stream = streams.filterAudioOnly().filter({ $0.fileExtension == .m4a && $0.isNativelyPlayable }).highestAudioBitrateStream() else {
            throw OnlineFailure.message("sin flujo M4A compatible")
        }
        return stream.url
    }
}

/// 4.0.0 beta 4 rehecho (punto 4): resuelve el stream progresivo (audio+vídeo juntos) de un vídeo
/// de YouTube con YouTubeKit, el de mayor bitrate medio que el sistema pueda reproducir. Así el
/// videoclip se ve DE VERDAD en el reproductor (en beta 4 solo se guardaba el id y sonaba el audio).
enum VideoStreamResolver {
    /// b157: tres vías, de la más simple a la más completa. 1) progresivo (audio+vídeo juntos); 2) HLS (lo reproduce AVPlayer tal cual);
    /// 3) vídeo MP4 (H.264, hasta 720p) + audio M4A por separado, unidos en una composición. YouTube casi nunca da ya el progresivo.
    enum Plan { case direct(URL), merged(video: URL, audio: URL) }
    static func plan(videoID: String) async -> Plan? { await plan(videoID: videoID, allowHLS: true) }
    /// b219: allowHLS=false para DESCARGAR. El HLS no se puede bajar por trozos y la exportación
    /// directa desde la red fallaba (resultado real de la CI de b216: «emisión HLS: sin descarga
    /// por trozos | Operación detenida»). La descarga usa el progresivo o vídeo+audio unidos en
    /// local; la REPRODUCCIÓN sigue igual (HLS permitido, lo reproduce AVPlayer tal cual).
    static func plan(videoID: String, allowHLS: Bool) async -> Plan? {
        let yt = YouTube(videoID: videoID, useOAuth: false, allowOAuthCache: false, methods: [.local], clientSet: .standard)
        var found: [YouTubeKit.Stream] = []
        do { found = try await yt.streams } catch { found = [] }
        // Se recorre una sola vez, con tipos explícitos (evita el «unable to type-check»).
        var bestProgressive: YouTubeKit.Stream?
        var videoOnly: [YouTubeKit.Stream] = []
        var audioOnly: [YouTubeKit.Stream] = []
        for item in found {
            guard item.isNativelyPlayable else { continue }
            let hasVideo: Bool = item.includesVideoTrack
            let hasAudio: Bool = item.includesAudioTrack
            if hasVideo && hasAudio {
                let rate: Int = item.averageBitrate ?? 0
                let current: Int = bestProgressive?.averageBitrate ?? -1
                if rate > current { bestProgressive = item }
            } else if hasVideo {
                if item.fileExtension == YouTubeKit.FileExtension.mp4 { videoOnly.append(item) }
            } else if hasAudio {
                if item.fileExtension == YouTubeKit.FileExtension.m4a { audioOnly.append(item) }
            }
        }
        if let best = bestProgressive { return .direct(best.url) }
        if allowHLS, let live = try? await yt.livestreams, let hls = live.first { return .direct(hls.url) }
        // Vídeo: la mayor resolución hasta 720p (o la menor disponible si todas pasan de 720p); audio: el de mayor bitrate.
        var chosenVideo: YouTubeKit.Stream?
        var chosenScore: Int = -1
        for item in videoOnly {
            let height: Int = item.videoResolution ?? 0
            let rate: Int = item.averageBitrate ?? 0
            let score: Int = (height <= 720 ? 1_000_000_000 : 0) + (height <= 720 ? height : 100_000 - height) * 1000 + min(rate / 1000, 999)
            if score > chosenScore { chosenScore = score; chosenVideo = item }
        }
        var chosenAudio: YouTubeKit.Stream?
        var audioRate: Int = -1
        for item in audioOnly {
            let rate: Int = item.averageBitrate ?? 0
            if rate > audioRate { audioRate = rate; chosenAudio = item }
        }
        guard let video = chosenVideo, let audio = chosenAudio else { return nil }
        return .merged(video: video.url, audio: audio.url)
    }
    /// Une el vídeo y el audio remotos en un solo recurso reproducible. nil si algo falla (se cae al audio con carátula).
    static func mergedAsset(video: URL, audio: URL) async -> AVAsset? {
        do {
            let videoAsset = AVURLAsset(url: video), audioAsset = AVURLAsset(url: audio)
            let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
            let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
            let videoLength = try await videoAsset.load(.duration)
            let audioLength = try await audioAsset.load(.duration)
            guard let sourceVideo = videoTracks.first, let sourceAudio = audioTracks.first else { return nil }
            let length = CMTimeMinimum(videoLength, audioLength)
            guard length.isValid, length.seconds > 0 else { return nil }
            let composition = AVMutableComposition()
            guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceVideo, at: .zero)
            try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceAudio, at: .zero)
            return composition
        } catch { return nil }
    }
}

/// 4.0.0 beta 4 rehecho (punto 4): superficie de vídeo sobre el MISMO AVPlayer del streaming
/// (misma sesión de audio y Now Playing). Se monta en el hueco de la carátula del reproductor.
#if canImport(UIKit)
struct VideoClipSurface: UIViewRepresentable {
    let player: AVPlayer
    final class PlayerLayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }
    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}
#else
struct VideoClipSurface: NSViewRepresentable {
    let player: AVPlayer
    final class PlayerLayerView: NSView {
        override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.wantsLayer = true
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }
    func updateNSView(_ nsView: PlayerLayerView, context: Context) {
        if nsView.playerLayer.player !== player { nsView.playerLayer.player = player }
    }
}
#endif
/// Observa OnlinePlayback y cubre el hueco de la carátula con el vídeo cuando suena un videoclip.
/// b161: botón para ampliar el videoclip a pantalla completa (con botón de girar y cerrar).
struct OnlineVideoOverlay: View {
    @ObservedObject var online: OnlinePlayback
    let side: CGFloat
    /// b209 (BUILD 11): con la biblioteca, el vídeo ampliado lleva mini mando (-10 s, pausa, +10 s, barra).
    var library: MusicLibrary? = nil
    /// b223 (punto 4): en la mini carátula (letras/cola abiertas) solo se ve el vídeo, sin botones.
    var mini: Bool = false
    @State private var showFull: Bool = false
    var body: some View {
        if online.isVideoPlayback, let player = online.presentationPlayer {
            VideoClipSurface(player: player)
                .frame(width: side, height: side * 9.0 / 16.0)
                .clipShape(RoundedRectangle(cornerRadius: mini ? 8 : 10))
                .shadow(color: .black.opacity(0.5), radius: mini ? 4 : 16, y: mini ? 2 : 8)
                .overlay(alignment: .bottomTrailing) {
                    if !mini {
                        Button { showFull = true } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                .padding(8).background(.black.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                        .accessibilityLabel("Ampliar videoclip")
                    }
                }
                // b224 (corrección suya del punto 5): SIN botones sobre el videoclip — los dobles
                // triángulos de su captura eran el diseño nuevo de los botones del reproductor
                // normal (anterior / play / siguiente), no un mini mando de ±10 s aquí.
                .fullScreenCover(isPresented: $showFull) {
                    OnlineVideoFullScreen(player: player, isPresented: $showFull, library: library)
                }
        }
    }
}

/// b161: videoclip a pantalla completa. «Girar» lo pone en horizontal sin depender de la orientación del sistema.
struct OnlineVideoFullScreen: View {
    let player: AVPlayer
    @Binding var isPresented: Bool
    var library: MusicLibrary? = nil
    @State private var landscape: Bool = false
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                let w: CGFloat = landscape ? geo.size.height : geo.size.width
                let h: CGFloat = landscape ? geo.size.width : geo.size.height
                VideoClipSurface(player: player)
                    .frame(width: w, height: h)
                    .rotationEffect(.degrees(landscape ? 90 : 0))
                    .frame(width: geo.size.width, height: geo.size.height)
                VStack {
                    HStack {
                        fullButton("xmark", "Cerrar") { isPresented = false }
                        Spacer()
                        fullButton("rotate.right", "Girar") { withAnimation(.easeInOut(duration: 0.3)) { landscape.toggle() } }
                    }
                    Spacer()
                    if let library { VideoMiniControls(library: library, clock: library.clock) }
                }
                .padding(16)
            }
        }
        .background(Color.black.ignoresSafeArea())
    }
    private func fullButton(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                .padding(11).background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// b156 (BUILD 4, punto 4): color medio de una carátula, oscurecido, para teñir el fondo de las páginas de álbum.
enum ArtworkTint {
    #if os(iOS)
    private static let cache = NSCache<UIImage, UIColor>()
    static func color(for image: UIImage?) -> Color? {
        guard let image, let cg = image.cgImage else { return nil }
        if let hit = cache.object(forKey: image) { return Color(hit) }
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        let tinted = UIColor(hue: hue, saturation: min(1, sat * 1.2), brightness: min(0.55, max(0.3, bri * 0.8)), alpha: 1)
        cache.setObject(tinted, forKey: image)
        return Color(tinted)
    }
    #else
    static func color(for image: UIImage?) -> Color? { nil }
    #endif
    /// Degradado de la fila de cabecera: del color teñido al negro de la app.
    static func headerFill(_ tint: Color?) -> LinearGradient {
        LinearGradient(colors: [(tint ?? .black).opacity(0.95), (tint ?? .black).opacity(0.45), .black], startPoint: .top, endPoint: .bottom)
    }
}

/// b156 (BUILD 4, punto 1): botón sobre la carátula para elegir Automático / Vídeo / Imagen en pistas de YouTube (canciones y videoclips).
/// Los podcasts son audio por RSS: no tienen vídeo y solo muestran imagen.
struct OnlineVisualMenu: View {
    @ObservedObject var online: OnlinePlayback
    var body: some View {
        if online.isActive, online.track?.source == .youtube {
            Menu {
                Button { online.setVisualMode(0) } label: { Label(L("Automático"), systemImage: online.visualMode == 0 ? "checkmark" : "wand.and.stars") }
                Button { online.setVisualMode(1) } label: { Label(L("Vídeo"), systemImage: online.visualMode == 1 ? "checkmark" : "play.rectangle") }
                Button { online.setVisualMode(2) } label: { Label(L("Imagen"), systemImage: online.visualMode == 2 ? "checkmark" : "photo") }
            } label: {
                Image(systemName: online.isVideoPlayback ? "play.rectangle.fill" : "photo.fill")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Color.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel(L("Vídeo o imagen"))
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

/// b234 (remodelación de Inicio, mezcla online+local pedida por el usuario): historial REAL de lo
/// online que ha sonado. Una pista se apunta SOLO cuando el reproductor confirma que está sonando
/// (isPlaying == true), nunca al resolver ni al precargar; la misma pista en menos de 15 minutos no
/// duplica. Persistencia local en UserDefaults (máx. 40). No toca resolvers, sesiones ni rutas de red.
/// b235: @MainActor explícito (mismo patrón que OnlineMixStore); en b234 la anotación de OnlinePlayback
/// quedó pegada a esta clase por la inserción y OnlinePlayback perdió la suya (error de compilación).
@MainActor
final class OnlinePlayHistory: ObservableObject {
    static let shared = OnlinePlayHistory()
    struct Entry: Codable, Equatable { var track: OnlineTrack; var date: Date }
    @Published private(set) var entries: [Entry] = []
    private static let cacheKey = "home.onlineHistory.v1"
    private var cancellables = Set<AnyCancellable>()
    private var attached = false
    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) { entries = saved }
    }
    func attach(to playback: OnlinePlayback) {
        guard !attached else { return }
        attached = true
        Publishers.CombineLatest(playback.$track, playback.$isPlaying)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] track, isPlaying in
                guard let self, isPlaying, let track else { return }
                // b235: salto explícito al MainActor — el closure de sink es noaislado y record es
                // MainActor; sin el salto, llamada cruzada síncrona.
                Task { @MainActor in self.record(track) }
            }
            .store(in: &cancellables)
    }
    private func record(_ track: OnlineTrack) {
        if let first = entries.first, first.track.id == track.id, first.track.source == track.source,
           Date().timeIntervalSince(first.date) < 15 * 60 { return }
        entries.insert(Entry(track: track, date: Date()), at: 0)
        if entries.count > 40 { entries = Array(entries.prefix(40)) }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: Self.cacheKey) }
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
    /// b217: var (no let): con el Mix activado, la canción que entra suena en un reproductor
    /// auxiliar durante el fundido y, al terminar, ese auxiliar pasa a ser el principal (completeOnlineMix).
    private var player = AVPlayer()
    /// 4.0.0 beta 4 rehecho (punto 4): true mientras suena un VIDEOCLIP (stream progresivo con
    /// imagen). La UI muestra la superficie de vídeo en el hueco de la carátula. Un videoclip
    /// nunca entra en el Mix: el fundido es solo para audio (b217).
    @Published private(set) var isVideoPlayback = false
    /// b156 (BUILD 4, punto 1): qué ver en el hueco de la carátula de una pista de YouTube. 0 = automático (vídeo solo en videoclips,
    /// como hasta ahora), 1 = siempre vídeo (también canciones), 2 = siempre imagen. Se recuerda entre sesiones.
    @Published private(set) var visualMode: Int = UserDefaults.standard.integer(forKey: "player.visual")
    func setVisualMode(_ mode: Int) {
        guard mode != visualMode, (0...2).contains(mode) else { return }
        visualMode = mode
        UserDefaults.standard.set(mode, forKey: "player.visual")
        // Cambiar entre vídeo e imagen exige otro stream (el de vídeo lleva imagen y el de audio no): se reinicia la pista actual
        // en el mismo segundo y con el mismo estado de pausa.
        guard let current = track, current.source == .youtube, isActive else { return }
        let resume = elapsed
        let keepPlaying = isPlaying || wantsPlaying
        let list = playlist
        start(current, list: list)
        Task { @MainActor [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let self, self.track?.id == current.id else { return }
                if !self.loading, self.duration > 0 {
                    if resume > 1 { self.seek(resume) }
                    if !keepPlaying { self.pause() }
                    return
                }
            }
        }
    }
    /// El AVPlayer real mientras suena un videoclip (para la superficie de vídeo de la UI).
    var presentationPlayer: AVPlayer? { isVideoPlayback ? player : nil }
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
    // 0.5.7 (repaso del bloqueo/cierre al pasar a la siguiente online): la precarga de la
    // siguiente pista se limita a lo que SÍ transfiere al reproductor principal: resolver y
    // VALIDAR su enlace por adelantado (queda en la caché compartida con sus sondas de inicio
    // y final). Ya no hay ítem preparado en un reproductor auxiliar: ese búfer era privado del
    // ítem auxiliar, no pasaba al definitivo, doblaba descarga, y el ítem reutilizado era la
    // pieza nueva y sospechosa de esta ruta (la base que iba bien instalaba siempre ítem fresco).
    // No se recorta ni el principio ni el final de ninguna canción.
    private var prepareTask: Task<Void, Never>?
    private var preparedKey = ""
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
        var lower = max(0, index - limit)
        if historyFloorKey == historyKey { lower = max(lower, historyFloor) }
        guard lower < index else { return [] }
        return Array(playlist[lower..<index])
    }
    /// b156 (BUILD 4, punto 2): «Borrar» del Historial de la cola. Oculta lo ya sonado de esta lista sin tocar la reproducción.
    private var historyFloor = 0
    private var historyFloorKey = ""
    private var historyKey: String { "\(playlist.first?.id ?? "")|\(playlist.count)" }
    func clearPreviousTracks() { historyFloor = index; historyFloorKey = historyKey }
    /// What the user last asked for (play/pause), independent of the AVPlayer's own state. Used to resume after interruptions.
    @Published private(set) var wantsPlaying = false
    init() {
        attachPlayerObservers()
        // b234: el historial de lo online que suena se engancha aquí, una sola vez por reproductor.
        OnlinePlayHistory.shared.attach(to: self)
    }
    /// b217: los observadores del reproductor principal viven en funciones porque el Mix de
    /// streaming CAMBIA de reproductor al cruzar dos canciones: al terminar el fundido, el
    /// auxiliar que trae la pista nueva se queda como principal y hay que pasarle los observadores.
    private func attachPlayerObservers() {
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
                self.considerOnlineMix()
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
    private func detachPlayerObservers() {
        if let current = observer { player.removeTimeObserver(current); observer = nil }
        rateObservation = nil
    }
    /// 3.2 beta 3: a song that fails to resolve or to open is retried ONCE with a fresh link before an error is shown
    /// (a cached link can have expired). Cleared when a different song starts.
    private var retriedKey = ""
    private var retriedOnce = false
    private var internalRetry = false
    func start(_ track: OnlineTrack, list: [OnlineTrack]) {
        if NetworkPolicy.blocksData { status = L("Solo con Wi-Fi activado: conéctate a Wi-Fi para el streaming"); return }
        let attemptKey = track.source.rawValue + ":" + track.id
        if attemptKey != retriedKey || !internalRetry { retriedKey = attemptKey; retriedOnce = false }
        internalRetry = false
        stop(preservingTrack: true)
        // 0.5.7: una precarga de OTRA pista se cancela; la de ESTA sigue en vuelo y
        // catalog.stream la reusa por `inflight`, sin pagar la resolución dos veces.
        if preparedKey != attemptKey { discardPrepared() }
        // 5º pase: al CAMBIAR de pista el stream viejo se retira aquí (identidad global y
        // protección), no solo en el stop definitivo: su preparación en curso se cancela ya y
        // no gasta red/CPU durante la carga de la nueva.
        VocalStreamTap.clearCurrent()
        VocalVoiceStore.shared.setProtected([], owner: "stream")
        wantsPlaying = true; endFired = false; self.track = track; playlist = list; index = list.firstIndex(of: track) ?? 0
        refillIfNeeded()
        // 4.0.0 beta 4 rehecho (punto 4): se reinicia la marca de vídeo; si la pista nueva es un
        // videoclip, loadTask la activa al resolver el stream progresivo.
        isVideoPlayback = false
        loading = true; status = L("Buscando el audio…"); knownDuration = max(0, track.seconds ?? 0); duration = knownDuration
        // 2.6.3: the system player knows this song (title, artist, intent to play) right away, before the network answers.
        // b222: la activación de la sesión de audio puede clavar el hilo principal justo al tocar una
        // canción online; se hace en segundo plano y loadTask la verifica después al montar el ítem.
        let audioSession = AVAudioSession.sharedInstance()
        DispatchQueue.global(qos: .userInitiated).async { try? audioSession.setCategory(.playback, mode: .default); try? audioSession.setActive(true) }
        nowPlaying()
        if let url = track.artworkURL {
            artworkTask = Task { [weak self] in
                let config = URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil; config.httpShouldSetCookies = false
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }
                guard let (data, _) = try? await session.data(from: url), !Task.isCancelled else { return }
                // b222: la decodificación de la carátula fuera del hilo principal.
                let decoded = await Task.detached(priority: .utility) { ArtworkImage.load(data: data) }.value
                guard let self, self.track?.id == track.id, self.track?.source == track.source else { return }
                self.cover = decoded; self.nowPlaying()
            }
        }
        let visual = visualMode
        let token = generation
        loadTask = Task { [weak self, catalog] in
            do {
                var url: URL
                // 4.0.0 beta 4 rehecho (punto 4): un VÍDEO de YouTube se resuelve primero a un
                // stream progresivo con imagen (YouTubeKit, cliente estándar); si no lo hay, cae
                // al audio de siempre y el reproductor muestra la carátula.
                var video = false
                var mergedAsset: AVAsset?
                var videoURL: URL?
                if track.source == .youtube, visual == 1 || (visual == 0 && track.isSong == false),
                   let plan = await VideoStreamResolver.plan(videoID: track.id) {
                    switch plan {
                    case .direct(let direct): videoURL = direct
                    case .merged(let videoPart, let audioPart):
                        mergedAsset = await VideoStreamResolver.mergedAsset(video: videoPart, audio: audioPart)
                        if mergedAsset != nil { videoURL = videoPart }
                    }
                }
                if let videoURL {
                    url = videoURL; video = true
                } else {
                    do { url = try await catalog.stream(track) }
                    catch {
                        // One quiet retry with a fresh lookup before giving up.
                        try Task.checkCancellation()
                        await catalog.forget(track)
                        try await Task.sleep(nanoseconds: 700_000_000)
                        url = try await catalog.stream(track)
                    }
                }
                try Task.checkCancellation()
                guard let self, self.generation == token else { return }
                self.status = L("Cargando audio…")
                self.isVideoPlayback = video
                if self.knownDuration <= 0, let length = await catalog.knownSeconds(track.id) { self.knownDuration = length; self.duration = length }
                // The session was already activated when the tap happened (start); only repeat it if that failed.
                let session = AVAudioSession.sharedInstance()
                if session.category != .playback { try session.setCategory(.playback, mode: .default); try session.setActive(true) }
                // 0.5.7 (repaso del bloqueo/cierre al avanzar en online): el ítem se crea
                // SIEMPRE fresco con la URL recién resuelta, precargada o no — la misma ruta de
                // la base que iba bien. La precarga conserva su trabajo útil (enlace validado en
                // caché + sondas de inicio/final compartidas); lo eliminado es reutilizar el ítem
                // ya montado en el reproductor auxiliar, la pieza nueva y sospechosa de esta ruta.
                let item: AVPlayerItem
                // 4.0.0 beta 4 rehecho (punto 4): con vídeo el ítem es el stream progresivo directo
                // (el cargador por rangos es solo para audio) y no lleva tap de voz.
                if let mergedAsset { item = AVPlayerItem(asset: mergedAsset) }
                else if track.source == .youtube && !video {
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
                if !video, VocalKaraokeLevel.unitAvailable {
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
                // 0.5.7 (repaso del bloqueo online): la suscripción va con [.initial, .new]. Con solo
                // [.new] quedaba UNA ventana de bloqueo: si el ítem pasaba a .failed ENTRE la
                // creación del ítem y esta suscripción (la mezcla de voz puede tardar),
                // ese cambio ya no era «nuevo» y nadie avisaba — «Cargando audio…» para siempre.
                // Con .initial el cierre recibe el estado ACTUAL al suscribirse: un fallo previo
                // dispara el mismo reintento con enlace fresco. Un ítem ya .readyToPlay no necesita
                // aviso (play() es incondicional) y no cambia nada.
                self.statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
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
                // 0.5.0: la siguiente se PREPARA entera (ítem + búfer inicial en el reproductor
                // auxiliar silenciado); la segunda siguiente solo se resuelve (enlace), como antes.
                self.prepareNext()
                if let afterNext = self.playlist.dropFirst(self.index + 2).first { Task { await self.catalog.prefetch(afterNext) } }
            } catch {
                guard let self, self.generation == token else { return }
                self.wantsPlaying = false; self.loading = false; self.status = ""; self.isPlaying = false; self.nowPlaying()
                self.loadTask = nil
                self.error = L("No se pudo cargar el audio. ") + OnlineCatalog.diagnostic(error) + (track.source == .youtube ? L(" YouTube Music puede bloquear solicitudes sin cuenta; no se intentará iniciar sesión.") : L(" Prueba otra pista pública de Audius."))
            }
        }
    }
    private func finishPlayback() {
        guard !endFired else { return }
        endFired = true
        if let callback = onEnded { callback() } else { next() }
    }
    private func discardPrepared() {
        prepareTask?.cancel(); prepareTask = nil
        preparedKey = ""
    }
    /// 0.5.7: la precarga de la siguiente pista se limita a lo que SÍ aprovecha la instalación:
    /// resolver y VALIDAR su enlace por adelantado (queda en la caché compartida, con las sondas
    /// de inicio/final que aceleran el primer trozo). Ya no se crea un ítem en un reproductor
    /// auxiliar: ese búfer era privado del ítem auxiliar y no pasaba al definitivo, doblaba
    /// descarga, y reutilizar ese ítem era la pieza nueva y sospechosa del cierre al avanzar.
    /// Al instalar, la pista precargada entra por la misma ruta de ítem fresco que cualquier
    /// otra. (El preroll prohibido desde 0.5.3 sigue prohibido: no hace falta, el ítem fresco
    /// arranca sobre el enlace ya validado.)
    private func prepareNext() {
        discardPrepared()
        guard index + 1 < playlist.count else { return }
        let candidate = playlist[index + 1]
        let key = candidate.source.rawValue + ":" + candidate.id
        preparedKey = key
        prepareTask = Task { [weak self, catalog] in
            await catalog.prefetch(candidate)
            guard let self, !Task.isCancelled else { return }
            if self.preparedKey == key { self.prepareTask = nil }
        }
    }
    func setVolume(_ volume: Double) { player.volume = Float(min(1, max(0, volume))) }
    /// Soft pause: the intent flips now (button, lock screen), the library lowers the volume and then calls `pause()`.
    func beginSoftPause() { wantsPlaying = false; loading = false; status = ""; MPNowPlayingInfoCenter.default().playbackState = .paused }
    func pause() { cancelOnlineMix(restoreVolume: true); wantsPlaying = false; player.pause(); isPlaying = false; loading = false; status = ""; nowPlaying() }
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
        cancelOnlineMix(restoreVolume: true)
        let target = min(max(0, seconds), duration)
        elapsed = target; nowPlaying()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor [weak self] in self?.nowPlaying() }
        }
    }
    /// b216: la cola del streaming no se acaba: cuando quedan pocas canciones se rellena sola con artistas de lo que más escuchas
    /// (estadísticas locales) y del artista que suena, sin repetir lo ya puesto. Sin red o sin resultados no hace nada.
    private var refillTask: Task<Void, Never>?
    private var refillFailures = 0
    private func refillIfNeeded() {
        guard refillTask == nil, refillFailures < 3, playlist.count - index <= 4, let current = track else { return }
        let have = Set(playlist.map(\.id))
        var names: [String] = ListeningStats.shared.topArtists(8).map(\.name)
        names.shuffle()
        names = Array(ArtistCredit.names(current.artist).prefix(1)) + names.prefix(3)
        refillTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var added: [OnlineTrack] = []
            var seen = have
            for name in names where !name.isEmpty {
                if let found = try? await self.catalog.searchSongsAndVideos(name, source: .youtube) {
                    for item in found.filter({ $0.looksLikeVideo == false }).shuffled().prefix(5) where seen.insert(item.id).inserted { added.append(item) }
                }
                if added.count >= 12 { break }
            }
            self.refillTask = nil
            guard !Task.isCancelled else { return }
            if added.isEmpty { self.refillFailures += 1; return }
            self.refillFailures = 0
            self.objectWillChange.send()
            self.playlist.append(contentsOf: added)
        }
    }
    // MARK: - b217: Mix en streaming
    /// Con la pastilla Mix encendida, la canción que sigue en la cola del streaming ENTRA sonando
    /// antes de que acabe la actual: suena en un reproductor auxiliar con el volumen subiendo
    /// mientras el principal baja, y al terminar el fundido el auxiliar pasa a ser el principal.
    /// Sin análisis de BPM (eso es de archivos locales): la transición es un fundido cruzado de
    /// la duración elegida en los ajustes de Mix (automática = 8 s). Solo audio: un videoclip
    /// nunca entra en el Mix, y una pista que sonaría como videoclip tampoco.
    private var mixPlayer: AVPlayer?
    private var mixRangeLoader: OnlineRangeLoader?
    private var mixTask: Task<Void, Never>?
    private var mixInKey = ""
    private var mixBaseVolume: Float = 1
    /// b217: la biblioteca decide si el Mix puede adelantar solo a la siguiente del streaming
    /// (false cuando hay una canción local «A Cola» esperando o el temporizador de sueño manda).
    var mixAdvanceGate: (() -> Bool)?
    /// Duración del fundido del Mix de streaming, de los mismos ajustes que el Mix local.
    private nonisolated static func onlineMixSeconds() -> Double {
        let defaults = UserDefaults.standard
        let auto = defaults.object(forKey: "mixSecondsAuto") == nil ? true : defaults.bool(forKey: "mixSecondsAuto")
        let chosen = auto ? 8.0 : defaults.double(forKey: "mixSeconds")
        return min(20, max(3, chosen))
    }
    /// ¿Toca empezar la transición? Se consulta en cada pulso del reloj de reproducción.
    private func considerOnlineMix() {
        guard mixTask == nil, mixPlayer == nil, isPlaying, wantsPlaying, !loading, !isVideoPlayback else { return }
        guard UserDefaults.standard.bool(forKey: "mixEnabled") else { return }
        if let gate = mixAdvanceGate, !gate() { return }
        guard duration > 45, index + 1 < playlist.count else { return }
        let upcoming = playlist[index + 1]
        // La siguiente sonaría como VÍDEO (mismo criterio que start()): sin Mix, cambio normal.
        if upcoming.source == .youtube, visualMode == 1 || (visualMode == 0 && upcoming.isSong == false) { return }
        let remaining = duration - elapsed
        let fade = Self.onlineMixSeconds()
        guard remaining > 1, remaining <= min(fade, duration / 2) else { return }
        beginOnlineMix(upcoming, fade: min(fade, max(2, remaining - 0.3)))
    }
    private func beginOnlineMix(_ next: OnlineTrack, fade: Double) {
        let token = generation
        let key = next.source.rawValue + ":" + next.id
        mixInKey = key
        mixBaseVolume = player.volume
        mixTask = Task { @MainActor [weak self, catalog] in
            guard let self else { return }
            do {
                var url: URL
                do { url = try await catalog.stream(next) }
                catch {
                    // Mismo reintento tranquilo que start(): un enlace caducado se pide fresco una vez.
                    try Task.checkCancellation()
                    await catalog.forget(next)
                    try await Task.sleep(nanoseconds: 700_000_000)
                    url = try await catalog.stream(next)
                }
                try Task.checkCancellation()
                guard self.generation == token, self.mixInKey == key else { return }
                let item: AVPlayerItem
                if next.source == .youtube {
                    // Mismo cargador por rangos que la reproducción normal (YouTube rechaza la petición sin rangos).
                    let loader = OnlineRangeLoader(url: url); self.mixRangeLoader = loader
                    item = AVPlayerItem(asset: loader.asset)
                } else { item = AVPlayerItem(url: url) }
                var length = next.seconds ?? 0
                if length <= 0, let known = await catalog.knownSeconds(next.id) { length = known }
                if length > 0 { item.forwardPlaybackEndTime = CMTime(seconds: length + 1, preferredTimescale: 600) }
                // La reducción de voz también en la pista que entra por el Mix (mismo tap que start()).
                if VocalKaraokeLevel.unitAvailable {
                    let vocal = await VocalStreamTap.makeMix(for: item.asset, voiceKey: VocalVoiceStore.key(stream: key), voiceSignature: VocalVoiceStore.streamSignature(trackID: key, url: url))
                    try Task.checkCancellation()
                    guard self.generation == token, self.mixInKey == key else { return }
                    if let vocal { item.audioMix = vocal }
                }
                item.audioTimePitchAlgorithm = .timeDomain
                item.preferredForwardBufferDuration = 3
                let incoming = AVPlayer(playerItem: item)
                incoming.volume = 0
                self.mixPlayer = incoming
                incoming.play()
                // El fundido: baja la que se va y sube la que entra, en pasos de 50 ms.
                let steps = max(1, Int(fade / 0.05))
                for step in 1...steps {
                    try await Task.sleep(nanoseconds: 50_000_000)
                    try Task.checkCancellation()
                    guard self.generation == token, self.mixInKey == key, self.mixPlayer === incoming else { return }
                    let t = Double(step) / Double(steps)
                    self.player.volume = self.mixBaseVolume * Float(1 - t)
                    incoming.volume = self.mixBaseVolume * Float(t)
                }
                self.completeOnlineMix(next: next, incoming: incoming, url: url, length: length, key: key, fade: fade)
            } catch {
                // Fallo abierto: sin transición, la canción actual termina entera y sigue la cola como siempre.
                self.cancelOnlineMix(restoreVolume: true)
            }
        }
    }
    /// Fin del fundido: el auxiliar (ya sonando) pasa a ser el reproductor principal y la pista
    /// que entra se convierte en la actual, con sus observadores, su carátula y su ficha del sistema.
    private func completeOnlineMix(next: OnlineTrack, incoming: AVPlayer, url: URL, length: Double, key: String, fade: Double) {
        guard mixPlayer === incoming, mixInKey == key else { return }
        let old = player
        old.pause(); old.replaceCurrentItem(with: nil)
        detachPlayerObservers()
        player = incoming
        mixPlayer = nil; mixRangeLoader = nil; mixTask = nil; mixInKey = ""
        attachPlayerObservers()
        index += 1
        track = next
        retriedKey = key; retriedOnce = false; internalRetry = false
        endFired = false
        isVideoPlayback = false
        knownDuration = max(0, length); duration = knownDuration
        elapsed = fade
        installMixItemObservers(for: next, key: key, token: generation)
        VocalStreamTap.setCurrent(streamID: key, url: url)
        VocalVoiceStore.shared.setProtected([VocalVoiceStore.key(stream: key)], owner: "stream")
        VocalStreamTap.ensureForCurrentLevel()
        if let art = next.artworkURL {
            artworkTask?.cancel()
            artworkTask = Task { [weak self] in
                let config = URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil; config.httpShouldSetCookies = false
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }
                guard let (data, _) = try? await session.data(from: art), !Task.isCancelled else { return }
                // b222: la decodificación de la carátula fuera del hilo principal.
                let decoded = await Task.detached(priority: .utility) { ArtworkImage.load(data: data) }.value
                guard let self, self.track?.id == next.id, self.track?.source == next.source else { return }
                self.cover = decoded; self.nowPlaying()
            }
        }
        loading = false; status = ""
        nowPlaying(); resync()
        prepareNext(); refillIfNeeded()
        if let afterNext = playlist.dropFirst(index + 2).first { Task { await catalog.prefetch(afterNext) } }
    }
    /// Observadores de fin / fallo / tirón para el ítem que entra por el Mix (los mismos que pone start()).
    private func installMixItemObservers(for track: OnlineTrack, key: String, token: UUID) {
        guard let item = player.currentItem else { return }
        if let old = endObserver { NotificationCenter.default.removeObserver(old) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in guard let self, self.generation == token else { return }; self.finishPlayback() }
        }
        if let old = failedObserver { NotificationCenter.default.removeObserver(old) }
        failedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                let interruption = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Task { await self.catalog.forget(track) }
                if !self.retriedOnce, self.wantsPlaying {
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
        if let old = stallObserver { NotificationCenter.default.removeObserver(old) }
        stallObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in guard let self, self.generation == token else { return }; self.resync() }
        }
    }
    /// Anula una transición en curso (pausa, salto, cambio de pista o parada): el auxiliar se
    /// retira en silencio y el principal recupera el volumen que tenía antes del fundido.
    private func cancelOnlineMix(restoreVolume: Bool) {
        let wasMixing = mixTask != nil || mixPlayer != nil
        mixTask?.cancel(); mixTask = nil
        mixPlayer?.pause(); mixPlayer?.replaceCurrentItem(with: nil); mixPlayer = nil
        mixRangeLoader?.cancel(); mixRangeLoader = nil
        mixInKey = ""
        if restoreVolume, wasMixing { player.volume = mixBaseVolume }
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
        cancelOnlineMix(restoreVolume: true)
        wantsPlaying = false; generation = UUID(); loadTask?.cancel(); loadTask = nil; rangeLoader?.cancel(); rangeLoader = nil; artworkTask?.cancel(); artworkTask = nil; cover = nil; isVideoPlayback = false; player.pause(); player.replaceCurrentItem(with: nil)
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver); self.failedObserver = nil }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver); self.stallObserver = nil }
        if !preservingTrack {
            discardPrepared()
            track = nil
            // 0.5.4: al parar el streaming también se cierra su actividad en vivo (publish con
            // título nil la termina); al cambiar a local/radio su publish la sustituye después.
            NowPlayingActivity.publish(title: nil, artist: "", isPlaying: false)
            activityArtImage = nil; activityArtData = nil; activityWidgetArtData = nil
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
        var info: [String: Any] = [MPMediaItemPropertyTitle: track.title + (track.explicit == true ? " \u{1F174}" : ""), MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate, MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue, MPNowPlayingInfoPropertyIsLiveStream: false]
        if let cover { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork(for: cover) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = wantsPlaying ? .playing : .paused
        lastPublishedElapsed = elapsed; lastPublishedAt = Date(); lastPublishedRate = rate; lastNowPlaying = elapsed
        publishActivityNow()
    }
    // 0.5.4 («la carátula de los widgets no funciona en ninguno», «la actividad en vivo tira cuando
    // quiere»): la reproducción ONLINE nunca publicaba la actividad en vivo — solo la local
    // (MusicLibrary.publishActivity) y la radio — así que «Ahora suena» y la Dynamic Island se
    // quedaban sin datos justo con lo que más se usa. Se publica aquí con la misma carátula
    // pequeña (tope 4 KB de ActivityKit) y el coalesceo propio de publish(). La radio sigue
    // mandando cuando está activa: el guard de nowPlaying() sale antes de llegar aquí.
    private var activityArtImage: UIImage?
    private var activityArtData: Data?
    private var activityWidgetArtData: Data?
    private func publishActivityNow() {
        guard let track else { return }
        if activityArtImage !== cover {
            activityArtData = cover.flatMap(NowPlayingActivity.smallJPEG)
            activityWidgetArtData = cover.flatMap(NowPlayingActivity.widgetJPEG)
            activityArtImage = cover
        }
        NowPlayingActivity.publish(title: track.title, artist: track.artist, isPlaying: wantsPlaying, artwork: activityArtData, widgetArtwork: activityWidgetArtData)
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
                OnlineCover(url: track.artworkURL, image: nil, size: 52, accent: accent, fallbackURL: track.ytThumbFallback)
                explicitTitle(track).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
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
                        .buttonStyle(MusixPressStyle()).accessibilityLabel(L("Borrar búsqueda"))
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
            } label: { Label(L("Buscar playlists de «") + query + L("»"), systemImage: "square.stack") }.rowCanvas()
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
                    chip(L("Aleatorio"), symbol: "shuffle") { let mixed = ListeningStats.shared.weightedOrderOnline(shown); if let first = mixed.first { library.startOnline(first, list: mixed) } }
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
                            OnlineCover(url: track.artworkURL, image: nil, size: 150, accent: accent, fallbackURL: track.ytThumbFallback)
                            explicitTitle(track).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).frame(height: 42, alignment: .top)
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
        // b225: el reintento de portada de b223 (pedir la página de cada lista sin imagen) se RETIRA:
        // era una ráfaga de peticiones extra justo al entrar y es sospechoso del corte online. Queda
        // solo el arreglo pasivo de tamaños de CoverImageStore (no hace peticiones nuevas).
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
                StreamingHero(artworkURL: playlist.artworkURL ?? tracks.first?.artworkURL, name: playlist.title, title: playlist.title, subtitle: playlist.owner, accent: accent, round: false, canPlay: !tracks.isEmpty, fallbackURL: tracks.first?.ytThumbFallback) {
                    if let first = tracks.first { library.startOnline(first, list: tracks) }
                }
                Button("Guardar playlist en Biblioteca", systemImage: "plus.circle") {
                    StreamingSavedItems.shared.save(SavedStreamingItem(id: "playlist:" + playlist.id, kind: .playlist, title: playlist.title, artist: playlist.owner, playlist: playlist))
                    library.playlistSaveNotice = "Playlist guardada: " + playlist.title
                }
                Button { BiblioPins.toggle(BiblioPins.onlinePlaylistPin(playlist)) } label: {
                    Label(BiblioPins.contains(BiblioPins.onlinePlaylistPin(playlist)) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: "pin")
                }
                Text("\(tracks.count) canciones cargadas").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button { let list = ListeningStats.shared.weightedOrderOnline(tracks); if let first = list.first { library.startOnline(first, list: list) } } label: { Label("Aleatorio", systemImage: "shuffle") }.buttonStyle(.bordered).tint(accent)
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
            // b225: la precarga de b223 se RETIRA (posible causa de «no funciona nada online»: ráfaga
            // de resoluciones al abrir una playlist). Vuelve el arranque de b222, que iba bien.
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
    /// Categoría declarada por el estante de origen, nunca inferida del número de pistas.
    var releaseKind: String? = nil
    /// 0.6.1: fecha completa de iTunes (solo la tienen las fichas que vienen de iTunes); «Lo último»
    /// solo la usa cuando título, artista y año coinciden con el lanzamiento de YouTube.
    var releaseDate: String? = nil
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
            return ArtistAlbum(id: id, title: title, artist: artist, artworkURL: (item["artworkUrl100"] as? String).flatMap(URL.init(string:)), year: String((item["releaseDate"] as? String ?? "").prefix(4)), artistID: item["artistId"] as? Int, releaseDate: item["releaseDate"] as? String)
        }
    }
    /// b144: lanzamientos REALES recientes de un artista (fecha de iTunes dentro de `days`), con el tipo verdadero:
    /// «single» si el título acaba en «- Single» o tiene 3 pistas o menos, «ep» si acaba en «- EP», si no «album».
    static func recentReleases(_ name: String, within days: Int) async -> [ArtistAlbum] {
        guard let results = try? await request("search", items: [URLQueryItem(name: "term", value: name), URLQueryItem(name: "entity", value: "album"), URLQueryItem(name: "media", value: "music"), URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "country", value: "ES")]) else { return [] }
        let formatter = ISO8601DateFormatter()
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        var seen = Set<Int>()
        return results.compactMap { item -> ArtistAlbum? in
            guard let id = item["collectionId"] as? Int, let title = item["collectionName"] as? String, let artist = item["artistName"] as? String,
                  ArtistCredit.names(artist).contains(where: { ArtistCredit.key($0) == ArtistCredit.key(name) }),
                  let dateText = item["releaseDate"] as? String, let date = formatter.date(from: dateText),
                  date >= cutoff, date <= Date().addingTimeInterval(86400), seen.insert(id).inserted else { return nil }
            let count = item["trackCount"] as? Int ?? 0
            let lower = title.lowercased()
            let kind = lower.hasSuffix(" - single") || (count > 0 && count <= 3) ? "single" : (lower.hasSuffix(" - ep") ? "ep" : "album")
            let art = (item["artworkUrl100"] as? String).map { $0.replacingOccurrences(of: "100x100", with: "600x600") }.flatMap(URL.init(string:))
            return ArtistAlbum(id: id, title: title, artist: artist, artworkURL: art, year: String(dateText.prefix(4)), releaseKind: kind, releaseDate: dateText)
        }
    }
    static func searchAlbums(_ query: String) async throws -> [ArtistAlbum] {
        let results = try await request("search", items: [URLQueryItem(name: "term", value: query), URLQueryItem(name: "entity", value: "album"), URLQueryItem(name: "media", value: "music"), URLQueryItem(name: "country", value: "ES"), URLQueryItem(name: "limit", value: "30")])
        var seen = Set<Int>()
        return results.compactMap { item in
            guard let id = item["collectionId"] as? Int, let title = item["collectionName"] as? String,
                  let artist = item["artistName"] as? String, seen.insert(id).inserted else { return nil }
            return ArtistAlbum(id: id, title: title, artist: artist, artworkURL: (item["artworkUrl100"] as? String).flatMap(URL.init(string:)), year: String((item["releaseDate"] as? String ?? "").prefix(4)), artistID: item["artistId"] as? Int, releaseDate: item["releaseDate"] as? String)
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
    @State private var albumInfoExpanded = false
    @State private var artistOpen = false
    /// b156 (BUILD 4, punto 4): color medio de la carátula para teñir la cabecera (se funde al negro de la app).
    @State private var albumTint: Color?
    private let catalog = OnlineCatalog()
    private var albumTrackCount: Int { ytTracks.isEmpty ? songs.count : ytTracks.count }
    private var albumInfoLines: [(String, String)] {
        var lines: [(String, String)] = [(L("Artista"), album.artist)]
        if !album.year.isEmpty { lines.append((L("Año"), album.year)) }
        if albumTrackCount > 0 { lines.append((L("Canciones"), String(albumTrackCount))) }
        if !ytTracks.isEmpty, ytTracks.allSatisfy({ ($0.seconds ?? 0) > 0 }) {
            let seconds = ytTracks.reduce(0.0) { $0 + ($1.seconds ?? 0) }
            lines.append((L("Duración"), String(Int((seconds / 60).rounded())) + " min"))
        }
        lines.append((L("Fuente"), album.youtubePlaylistID != nil ? "YouTube Music" : (album.deezerID == nil ? "iTunes · YouTube" : "Deezer · YouTube")))
        return lines
    }
    private var albumInfoBlock: some View {
        VStack(spacing: 0) {
            ForEach(Array(albumInfoLines.enumerated()), id: \.offset) { _, line in
                HStack {
                    Text(line.0).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Text(line.1).font(.subheadline.weight(.medium)).multilineTextAlignment(.trailing).lineLimit(2)
                }.padding(.vertical, 8)
                Divider().overlay(Color.white.opacity(0.08))
            }
        }
    }
    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 13) {
                    OnlineCover(url: album.artworkURL, image: nil, size: 264, accent: accent)
                        .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                    Text(album.title).font(.musixSerif(.title, .bold)).multilineTextAlignment(.center).lineLimit(4)
                    // 0.6.1 (pedido suyo): el artista centrado bajo el título (NavigationLink lo
                    // dejaba a un lado con su flecha); un botón sencillo y se empuja la misma pantalla.
                    Button { artistOpen = true } label: {
                        Text(album.artist).font(.title3).foregroundStyle(accent).multilineTextAlignment(.center)
                    }.buttonStyle(.plain)
                    if !album.year.isEmpty { Text(album.year).font(.caption).foregroundStyle(.secondary) }
                    if !ytTracks.isEmpty || !songs.isEmpty {
                        HStack {
                            Text(String(ytTracks.isEmpty ? songs.count : ytTracks.count) + " canciones")
                            if !ytTracks.isEmpty, ytTracks.allSatisfy({ ($0.seconds ?? 0) > 0 }) {
                                let seconds = ytTracks.reduce(0.0) { $0 + ($1.seconds ?? 0) }
                                Text("· " + String(Int(seconds / 60)) + " min")
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 14) {
                        Button {
                            if !ytTracks.isEmpty {
                                let order = ListeningStats.shared.weightedOrderOnline(ytTracks)
                                if let first = order.first { library.startOnline(first, list: order) }
                            } else if let song = songs.randomElement() { Task { await play(song) } }
                        } label: {
                            Image(systemName: "shuffle").font(.title3).frame(width: 48, height: 48).background(accent.opacity(0.14), in: Circle())
                        }.accessibilityLabel(L("Reproducir aleatorio")).disabled((songs.isEmpty && ytTracks.isEmpty) || resolving != nil)
                        Button {
                            if let first = ytTracks.first { library.startOnline(first, list: ytTracks) }
                            else if let first = songs.first { Task { await play(first) } }
                        } label: {
                            Label("Reproducir", systemImage: "play.fill").font(.headline).foregroundStyle(.black)
                                .frame(maxWidth: .infinity).frame(height: 48).background(accent, in: Capsule())
                        }.disabled((songs.isEmpty && ytTracks.isEmpty) || resolving != nil)
                        Button { saveAlbum() } label: {
                            Image(systemName: "plus").font(.title3).frame(width: 48, height: 48).background(accent.opacity(0.14), in: Circle())
                        }.accessibilityLabel(L("Guardar álbum en Biblioteca"))
                    }.buttonStyle(.borderless)
                }.frame(maxWidth: .infinity).padding(.vertical, 12)
                // b216: año, fuente, etc. solo tras «Más información».
                if albumInfoExpanded { albumInfoBlock }
                VStack(alignment: .leading, spacing: 6) {
                    Text(album.youtubePlaylistID != nil
                         ? "Canciones desde la lista oficial de este álbum en YouTube Music."
                         : (album.deezerID == nil ? "Listado de iTunes España; el audio se busca en YouTube." : "Listado de Deezer; el audio se busca en YouTube."))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(albumInfoExpanded ? nil : 2)
                    Button(albumInfoExpanded ? L("Menos") : L("Más información")) { withAnimation { albumInfoExpanded.toggle() } }
                        .font(.caption.weight(.semibold)).foregroundStyle(accent).buttonStyle(.borderless)
                    if albumInfoExpanded {
                        Text("Las canciones se reproducen online. Guardar el álbum conserva su referencia, no descarga el audio. La disponibilidad depende de la fuente.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let deezerTracksNote { Text(deezerTracksNote).font(.caption2).foregroundStyle(.secondary) }
            }.padding(.vertical, 16).padding(.horizontal, 16)
                .listRowInsets(EdgeInsets()).listRowBackground(ArtworkTint.headerFill(albumTint)).listRowSeparator(.hidden)
            if loading { ProgressView("Cargando álbum…").rowCanvas() }
            if let failure { Text(failure).foregroundStyle(.secondary).rowCanvas() }
            if let alt = alternative {
                Button { library.startOnline(alt, list: [alt]); alternative = nil } label: {
                    Label(L("Reproducir alternativa de YouTube (aproximada): ") + alt.title + " · " + alt.artist, systemImage: "play.circle").font(.footnote)
                }.rowCanvas()
            }
            ForEach(Array(ytTracks.enumerated()), id: \.element.id) { index, track in
                Button { library.startOnline(track, list: ytTracks) } label: {
                    HStack(spacing: 14) {
                        Text(String(index + 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
                        // 0.5.4: carátula por canción (la del álbum si la fila no trae propia, ver youtubeAlbumTracks).
                        OnlineCover(url: track.artworkURL, image: nil, size: 40, accent: accent, fallbackURL: track.ytThumbFallback)
                        // 0.6.3 (petición suya, punto 3): la E automática también en estas listas.
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) { Text(track.title).foregroundStyle(.primary); ExplicitBadge(title: track.title, artist: track.artist, known: track.explicit) }
                            Text(track.artist).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "play.circle").foregroundStyle(accent)
                    }.padding(.vertical, 6)
                }.rowCanvas().contextMenu {
                    Button("Añadir a Canciones", systemImage: "plus") { library.saveOnline(track) }
                    Button("Reproducir a continuación", systemImage: "text.line.first.and.arrowtriangle.forward") { library.queueOnline(track, next: true) }
                    Button("Añadir a la cola", systemImage: "text.badge.plus") { library.queueOnline(track, next: false) }
                    AddToPlaylistMenu(library: library, track: track)
                }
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
        }.canvas(tint: albumTint).miniPlayerInset().navigationTitle("Álbum").navigationBarTitleDisplayMode(.inline).tint(accent)
            .task(id: album.id) {
                guard let url = album.artworkURL else { return }
                let image = await CoverImageStore.shared.load(url)
                albumTint = ArtworkTint.color(for: image)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Guardar álbum en Biblioteca", systemImage: "plus") { saveAlbum() }
                        ShareLink(item: album.title + " · " + album.artist) { Label("Compartir álbum", systemImage: "square.and.arrow.up") }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel(L("Opciones del álbum"))
                }
            }
            .navigationDestination(isPresented: $artistOpen) {
                OnlineArtistScreen(library: library, playback: library.online, name: album.artist, accent: accent)
            }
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
    private func saveAlbum() {
        StreamingSavedItems.shared.save(SavedStreamingItem(id: "album:" + String(album.id), kind: .album, title: album.title, artist: album.artist, album: album))
        library.playlistSaveNotice = "Álbum guardado: " + album.title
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
            // b216: una canción de un álbum de iTunes NUNCA se queda en «no encontrado»: si la coincidencia estricta falla, se usa la segunda
            // opción y, si tampoco, se prueban otras búsquedas (otras palabras, otras fuentes) hasta dar con una pista con el mismo título.
            var picked: OnlineTrack? = hit ?? fallback
            if picked == nil {
                let queries = [song.title + " " + song.artist, song.artist + " " + song.title + " official audio", song.artist + " " + song.title + " topic", song.title + " " + album.title]
                search: for query in queries {
                    guard !Task.isCancelled else { return }
                    for source in [OnlineSource.youtube, OnlineSource.audius] {
                        guard let more = try? await catalog.search(query, source: source) else { continue }
                        if let match = more.first(where: { track in
                            let cleaned = ArtistCredit.key(SongLookup.clean(track.title))
                            return SongLookup.titleMatches(cleaned, titleKey: titleKey, artistKey: albumArtistKey) && !track.looksLikeVideo
                        }) ?? more.first(where: { SongLookup.titleMatches(ArtistCredit.key(SongLookup.clean($0.title)), titleKey: titleKey, artistKey: albumArtistKey) }) {
                            picked = match; break search
                        }
                    }
                }
            }
            if picked == nil { picked = found.first(where: { !$0.looksLikeVideo }) ?? found.first }
            guard let chosen = picked else {
                failure = "No he podido encontrar «" + song.title + "» en ninguna fuente ahora mismo; revisa la conexión y vuelve a tocarla."
                return
            }
            guard !Task.isCancelled else { return }
            library.startOnline(chosen, list: [chosen])
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}
/// Channel badge/ID and Topic credit are signals, not an audio-rights proof.
/// b177: próximo concierto de un artista (Bandsintown).
struct ArtistConcert: Identifiable, Equatable {
    let id: String
    let date: Date
    let city: String
    let country: String
    let venue: String
    let url: URL?
}
enum ArtistConcerts {
    private static let parser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()
    static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_ES")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = pattern
        return formatter.string(from: date).replacingOccurrences(of: ".", with: "")
    }
    /// Fuente: API pública de Bandsintown (gratuita, sin cuenta). No es una API oficial documentada para apps de terceros:
    /// puede cambiar o limitar el uso sin aviso. Si falla o el artista no tiene fechas, devuelve [] y la sección no aparece.
    static func fetch(name: String) async -> [ArtistConcert] {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?&#+%")
        guard !name.contains("/"), let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://rest.bandsintown.com/artists/" + encoded + "/events?app_id=js_musyx.app&date=upcoming") else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let result = try? await URLSession.shared.data(for: request) else { return [] }
        guard let http = result.1 as? HTTPURLResponse, http.statusCode == 200 else { return [] }
        guard let array = try? JSONSerialization.jsonObject(with: result.0) as? [[String: Any]] else { return [] }
        let wanted: String = ArtistCredit.key(name)
        var list: [ArtistConcert] = []
        for item in array {
            // Solo si el artista devuelto es el mismo (la búsqueda de Bandsintown es aproximada: evita homónimos).
            let artistInfo = item["artist"] as? [String: Any]
            let artistName: String = (artistInfo?["name"] as? String) ?? ""
            if ArtistCredit.key(artistName) != wanted { continue }
            guard let text = item["datetime"] as? String, let date = parser.date(from: String(text.prefix(19))) else { continue }
            let venue = item["venue"] as? [String: Any]
            let city: String = (venue?["city"] as? String) ?? ""
            let country: String = (venue?["country"] as? String) ?? ""
            let place: String = (venue?["name"] as? String) ?? ""
            let identifier: String = (item["id"] as? String) ?? text
            var link: URL? = nil
            if let value = item["url"] as? String { link = URL(string: value) }
            list.append(ArtistConcert(id: identifier, date: date, city: city, country: country, venue: place, url: link))
        }
        return list.sorted { $0.date < $1.date }
    }
}
struct ArtistConcertRow: View {
    let concert: ArtistConcert
    private var title: String {
        concert.country.isEmpty ? concert.city : concert.city + ", " + concert.country
    }
    private var detail: String {
        let when: String = ArtistConcerts.format(concert.date, "EEE, d MMM · HH:mm")
        return concert.venue.isEmpty ? when : concert.venue + " · " + when
    }
    private var content: some View {
        HStack(spacing: 14) {
            VStack(spacing: 0) {
                Text(ArtistConcerts.format(concert.date, "MMM")).font(.caption.weight(.semibold)).foregroundStyle(.red)
                Text(ArtistConcerts.format(concert.date, "d")).font(.title2.weight(.semibold))
            }
            .frame(width: 52, height: 56)
            .background(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.18), lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4).contentShape(Rectangle())
    }
    var body: some View {
        if let url = concert.url { Link(destination: url) { content } } else { content }
    }
}
struct ArtistConcertsScreen: View {
    let name: String
    let concerts: [ArtistConcert]
    let accent: Color
    var body: some View {
        List {
            Section {
                ForEach(concerts) { concert in ArtistConcertRow(concert: concert).rowCanvas() }
            } header: {
                Text(L("Todos los próximos conciertos")).font(.musixSerif(.title3, .bold)).textCase(nil).foregroundStyle(.primary)
            }
            Text(L("Fechas: Bandsintown. Toca un concierto para ver la entrada en su web."))
                .font(.caption2).foregroundStyle(.secondary).rowCanvas().listRowSeparator(.hidden)
        }.canvas().miniPlayerInset().navigationTitle(name).navigationBarTitleDisplayMode(.inline).tint(accent)
    }
}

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
    // 0.5.0: artistas parecidos y «Lo último» (lanzamiento más reciente con sus canciones).
    @State private var related: [PublicArtist] = []
    @State private var artistVideos: [OnlineTrack] = []
    @State private var artistLive: [OnlineTrack] = []
    @State private var featuredPlaylists: [PublicPlaylist] = []
    @State private var latestAlbum: ArtistAlbum?
    @State private var latestTracks: [OnlineTrack] = []
    @State private var latestDateISO: String?
    /// 0.6.2 (pedido suyo: «has quitado lo de cuál es la canción nueva y no quiero que quites
    /// eso»): cuando no se puede comprobar cuál es el último, la sección NO desaparece: se ven
    /// los candidatos del año más reciente como «Novedades», sin afirmar cuál salió el último.
    @State private var recentReleases: [ArtistAlbum] = []
    @State private var recentYear = ""
    /// 0.6.2: el artista está en tu biblioteca (para el enlace «Versión offline»).
    @State private var inLibrary = false
    /// Borrado desde la versión offline abierta desde aquí (mismo diálogo que en Biblioteca).
    @State private var offlineDelete: Song?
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
    /// b177: próximos conciertos (Bandsintown), ficha «i» y pantalla de todos los conciertos.
    @State private var concerts: [ArtistConcert] = []
    @State private var showInfo = false
    @State private var showConcerts = false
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
                artistHero
                if channel?.official == true { Label("Canal verificado en YouTube", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(accent) }
                artistActions
                // 0.6.2 (pedido suyo): con el artista en tu biblioteca puedes elegir la versión
                // offline (tus canciones) o esta online. La vuelta está en la página offline.
                if inLibrary {
                    NavigationLink {
                        DetailSongScreen(library: library, title: name, groupKey: name, isAlbum: false, accent: accent,
                                         openPlayer: {}, delete: { offlineDelete = $0 })
                            .miniPlayerInset()
                            .confirmationDialog("¿Eliminar la copia de Musyx?", isPresented: Binding(get: { offlineDelete != nil }, set: { if !$0 { offlineDelete = nil } }), titleVisibility: .visible) {
                                if let song = offlineDelete { Button("Eliminar", role: .destructive) { library.remove(song); offlineDelete = nil } }
                            } message: { Text("No se modifica el MP3 original. Se quitará de todas las listas.") }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.down.circle").foregroundStyle(accent).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Versión offline").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text("Tus canciones de este artista").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }.padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.horizontal, 16)
                }
            }.frame(maxWidth: .infinity).padding(.bottom, 12).listRowInsets(EdgeInsets()).listRowBackground(Color.black).listRowSeparator(.hidden)
            if let latestAlbum {
                Section {
                    NavigationLink { ArtistAlbumScreen(library: library, album: latestAlbum, accent: accent, channel: channel) } label: {
                        HStack(spacing: 14) {
                            OnlineCover(url: latestAlbum.artworkURL, image: nil, size: 82, accent: accent)
                            VStack(alignment: .leading, spacing: 4) {
                                // b177: como la tarjeta de la referencia: fecha, título y nº de canciones.
                                if let iso = latestDateISO, let date = ISO8601DateFormatter().date(from: iso) {
                                    Text(date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                                } else if !latestAlbum.year.isEmpty { Text(latestAlbum.year).font(.caption).foregroundStyle(.secondary) }
                                Text(latestAlbum.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                                Text(latestTracks.isEmpty ? L("Lanzamiento destacado") : (latestTracks.count == 1 ? L("1 canción") : "\(latestTracks.count) " + L("canciones")))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }.padding(12).background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
                    }.listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)).listRowBackground(Color.black).listRowSeparator(.hidden)
                }
            }
            if latestAlbum == nil && !recentReleases.isEmpty {
                Section {
                    ForEach(recentReleases) { release in
                        NavigationLink { ArtistAlbumScreen(library: library, album: release, accent: accent, channel: channel) } label: {
                            HStack(spacing: 14) {
                                OnlineCover(url: release.artworkURL, image: nil, size: 60, accent: accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(release.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                                    Text((release.releaseKind == "single" ? L("Single") : release.releaseKind == "album" ? L("Álbum") : L("Lanzamiento")) + (release.year.isEmpty ? "" : " · " + release.year))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            }.padding(.vertical, 6)
                        }.rowCanvas()
                    }
                    Text("No se puede comprobar cuál de estos lanzamientos salió el último, así que no se marca ninguno como tal.")
                        .font(.caption2).foregroundStyle(.secondary).rowCanvas()
                } header: { Text(recentYear.isEmpty ? L("Novedades") : L("Novedades") + " · " + recentYear).font(.musixSerif(.title3, .bold)).textCase(nil) }
            }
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
                } header: {
                    Button { Haptics.select(); withAnimation { showAllSongs.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text("Top canciones")
                            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                        }.font(.musixSerif(.title3, .bold)).foregroundStyle(.primary).textCase(nil)
                    }.buttonStyle(.plain)
                }
            } else if !loading && failure == nil {
                Text("No se reconocieron canciones de este artista. Pulsa Reintentar o busca el nombre en Buscar.").foregroundStyle(.secondary).rowCanvas()
                Button("Reintentar") { Task { await load() } }.rowCanvas()
            }
            if let latestAlbum, !latestTracks.isEmpty {
                Section {
                    ForEach(latestTracks) { track in
                        OnlineRow(library: library, playback: playback, track: track, results: latestTracks, accent: accent)
                            .rowCanvas().contextMenu { rowMenu(track) }
                    }
                    NavigationLink { ArtistAlbumScreen(library: library, album: latestAlbum, accent: accent, channel: channel) } label: {
                        Text(L("Álbum completo: ") + latestAlbum.title + (latestAlbum.year.isEmpty ? "" : " (" + latestAlbum.year + ")"))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                    }.rowCanvas()
                } header: { Text("Lo último").font(.musixSerif(.title3, .bold)).textCase(nil) }
            }
            if !albums.isEmpty {
                if albums.contains(where: { $0.releaseKind == "album" }) { releaseShelf("Álbumes", items: albums.filter { $0.releaseKind == "album" }) }
                if albums.contains(where: { $0.releaseKind == "single" }) { releaseShelf("Singles y EP", items: albums.filter { $0.releaseKind == "single" }) }
                if albums.contains(where: { $0.releaseKind == nil }) { releaseShelf("Más lanzamientos", items: albums.filter { $0.releaseKind == nil }) }
                if let albumsNote { Text(albumsNote).font(.caption2).foregroundStyle(.secondary).rowCanvas() }
            } else if !loading, let albumFailure { Text(albumFailure).font(.caption).foregroundStyle(.secondary).rowCanvas() }
            else if let albumsNote { Text(albumsNote).font(.caption2).foregroundStyle(.secondary).rowCanvas() }
            if !artistVideos.isEmpty { videoShelf("Videoclips", items: artistVideos) }
            if !artistLive.isEmpty { artistAudioShelf("Actuaciones en directo · audio", items: artistLive) }
            if !concerts.isEmpty {
                Section {
                    ForEach(concerts.prefix(5)) { concert in ArtistConcertRow(concert: concert).rowCanvas() }
                } header: {
                    Button { Haptics.select(); showConcerts = true } label: {
                        HStack(spacing: 4) {
                            Text("Todos los próximos conciertos")
                            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                        }.font(.musixSerif(.title3, .bold)).foregroundStyle(.primary).textCase(nil)
                    }.buttonStyle(.plain)
                }
            }
            if !featuredPlaylists.isEmpty { artistPlaylistShelf("Destacado en", items: featuredPlaylists) }
            if !artistPlaylists.isEmpty { artistPlaylistShelf("Playlists", items: artistPlaylists) }
            if !related.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(related) { artist in
                                NavigationLink { OnlineArtistScreen(library: library, playback: playback, name: artist.name, accent: accent) } label: {
                                    VStack(spacing: 6) {
                                        OnlineCover(url: artist.artworkURL, image: nil, size: 120, accent: accent).clipShape(Circle())
                                        Text(artist.name).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.center)
                                    }.frame(width: 120)
                                }.buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
                } header: { Text("Artistas similares").font(.musixSerif(.title3, .bold)).textCase(nil) }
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
            Text(L("Canciones y álbumes: página oficial del artista en YouTube Music. Foto: ") + (channel?.official == true && channel?.artworkURL != nil ? L("canal oficial de YouTube.") : (catalogPhoto != nil || photoStore.images[ArtistCredit.key(name)] != nil ? L("Deezer.") : L("no disponible."))))
                .font(.caption2).foregroundStyle(.secondary).rowCanvas().listRowSeparator(.hidden)
        }.canvas().miniPlayerInset().navigationTitle(name).navigationBarTitleDisplayMode(.inline).tint(accent)
            .task { ListeningStats.shared.recordArtistVisit(name); await load() }
            .task { concerts = await ArtistConcerts.fetch(name: name) }
            .sheet(isPresented: $showInfo) { infoSheet }
            .navigationDestination(isPresented: $showConcerts) { ArtistConcertsScreen(name: name, concerts: concerts, accent: accent) }
    }
    private var artistPhotoURL: URL? { (channel?.official == true ? channel?.artworkURL : nil) ?? catalogPhoto }
    /// b177: cabecera a todo el ancho como la página de artista de la referencia: foto grande que se funde al negro,
    /// «Próximos conciertos» y el nombre centrado encima.
    @ViewBuilder private var artistHeroPhoto: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                LinearGradient(colors: [accent.opacity(0.45), Color(white: 0.10)], startPoint: .top, endPoint: .bottom)
                if let photo = photoStore.images[ArtistCredit.key(name)] {
                    Image(uiImage: photo).resizable().interpolation(.high).scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top).clipped()
                } else if let url = artistPhotoURL {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                                .frame(width: geo.size.width, height: geo.size.height, alignment: .top).clipped().transition(.opacity)
                        } else { Color.clear }
                    }
                } else {
                    Text(String(name.prefix(1)).uppercased()).font(.system(size: 120, weight: .bold)).foregroundStyle(.white.opacity(0.85)).padding(.top, 120)
                }
            }.frame(width: geo.size.width, height: geo.size.height)
        }
    }
    private var artistHero: some View {
        ZStack(alignment: .bottom) {
            artistHeroPhoto
            LinearGradient(colors: [Color.clear, Color.black.opacity(0.55), Color.black], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(spacing: 10) {
                if !concerts.isEmpty {
                    Button { Haptics.select(); showConcerts = true } label: {
                        Label(L("Próximos conciertos"), systemImage: "ticket.fill").font(.caption.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 6).background(Color.white.opacity(0.22), in: Capsule())
                    }.buttonStyle(.plain)
                }
                Text(name).font(.system(size: 40, weight: .bold)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                    .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 8, y: 2)
            }.padding(.horizontal, 16).padding(.bottom, 12)
        }.frame(maxWidth: .infinity).frame(height: 440)
    }
    /// b177: «i», reproducir grande y estrella, como en la referencia. «Aleatorio» sigue disponible con pulsación larga sobre reproducir.
    private var artistActions: some View {
        HStack(spacing: 22) {
            Button { Haptics.tap(); showInfo = true } label: {
                Image(systemName: "info").font(.title3.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 48, height: 48).background(Color.white.opacity(0.18), in: Circle())
            }.buttonStyle(.borderless).accessibilityLabel(L("Información del artista"))
            Button { Haptics.tap(); let list = allSongs; if let first = list.first { library.startOnline(first, list: list) } } label: {
                Image(systemName: "play.fill").font(.title.weight(.semibold)).foregroundStyle(.black)
                    .frame(width: 66, height: 66).background(Color.white.opacity(0.92), in: Circle())
            }.buttonStyle(.borderless).disabled(allSongs.isEmpty).accessibilityLabel(L("Reproducir"))
                .contextMenu {
                    Button { Haptics.tap(); let list = ListeningStats.shared.weightedOrderOnline(allSongs); if let first = list.first { library.startOnline(first, list: list) } } label: {
                        Label(L("Aleatorio"), systemImage: "shuffle")
                    }
                }
            Button { Haptics.tap()
                StreamingSavedItems.shared.save(SavedStreamingItem(id: "artist:" + ArtistCredit.key(name), kind: .artist, title: name, artist: name))
                library.playlistSaveNotice = "Artista guardado: " + name
            } label: {
                Image(systemName: "star.fill").font(.title3.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 48, height: 48).background(Color.white.opacity(0.18), in: Circle())
            }.buttonStyle(.borderless).accessibilityLabel(L("Guardar artista en Biblioteca"))
        }.frame(maxWidth: .infinity)
    }
    @ViewBuilder private var infoSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(name).font(.largeTitle.weight(.bold))
                    if fans != nil || albumCount != nil {
                        HStack(spacing: 28) {
                            if let fans {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Self.compactCount(fans)).font(.headline)
                                    Text("fans en Deezer").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            if let albumCount {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(String(albumCount)).font(.headline)
                                    Text("álbumes en Deezer").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if let bio { Text(bio).font(.callout).foregroundStyle(.secondary) }
                    if fans == nil && albumCount == nil && bio == nil {
                        Text("No hay información disponible de este artista todavía.").font(.callout).foregroundStyle(.secondary)
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.black).navigationTitle(L("Información")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Listo")) { showInfo = false } } }
        }.presentationDetents([.medium, .large])
    }
    private func videoShelf(_ title: String, items: [OnlineTrack]) -> some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { track in
                        Button { Haptics.tap(); library.startOnline(track, list: items) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack {
                                    Color(white: 0.15)
                                    AsyncImage(url: track.artworkURL) { phase in
                                        if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
                                    }
                                }.frame(width: 290, height: 163).clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(track.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            }.frame(width: 290, alignment: .leading)
                        }.buttonStyle(MusixPressStyle()).contextMenu { rowMenu(track) }
                    }
                }.padding(.horizontal, 16)
            }.listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
        } header: { Text(L(title)).font(.musixSerif(.title3, .bold)).textCase(nil) }
    }
    private func artistPlaylistShelf(_ title: String, items: [PublicPlaylist]) -> some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { list in
                        NavigationLink { PublicPlaylistScreen(library: library, playback: playback, playlist: list, accent: accent) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                OnlineCover(url: list.artworkURL, image: nil, size: 160, accent: accent)
                                Text(list.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                                Text(list.owner).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(width: 160, alignment: .leading)
                        }.buttonStyle(MusixPressStyle())
                    }
                }.padding(.horizontal, 16)
            }.listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
        } header: { Text(L(title)).font(.musixSerif(.title3, .bold)).textCase(nil) }
    }
    private func artistAudioShelf(_ title: String, items: [OnlineTrack]) -> some View {
        Section {
            ForEach(items) { track in
                OnlineRow(library: library, playback: playback, track: track, results: items, accent: accent)
                    .rowCanvas().contextMenu { rowMenu(track) }
            }
        } header: { Text(L(title)).font(.musixSerif(.title3, .bold)).textCase(nil) }
    }
    private func releaseShelf(_ title: String, items: [ArtistAlbum]) -> some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { album in
                        NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: channel) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                OnlineCover(url: album.artworkURL, image: nil, size: 160, accent: accent)
                                Text(album.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                                if !album.year.isEmpty { Text(album.year).font(.caption).foregroundStyle(.secondary) }
                            }.frame(width: 160, alignment: .leading)
                        }.buttonStyle(MusixPressStyle())
                    }
                }.padding(.horizontal, 16)
            }.listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(Color.black)
        } header: { Text(L(title)).font(.musixSerif(.title3, .bold)).textCase(nil) }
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
        inLibrary = library.songs.contains { ArtistCredit.names($0.displayArtist).contains { ArtistCredit.key($0) == wanted } }
        if inLibrary { _ = ArtistPhotoStore.shared.image(forArtist: name, songs: library.songs) }
        let photoTask: Task<URL?, Never>? = inLibrary ? nil : Task { await ArtistDirectory.shared.bestPhoto(name) }
        channel = try? await catalog.artistChannel(name)
        // 0.5.0: con canal oficial, la página del artista manda: sus canciones (estante «Canciones»
        // y su lista completa), TODA su discografía y sus artistas parecidos salen de UNA lectura.
        // Si la página no trae esas secciones, se usa el flujo de búsqueda de siempre.
        var page: OnlineCatalog.ArtistPageData? = nil
        if let channel, channel.official { page = try? await catalog.artistPage(channel) }
        if let page, !page.songs.isEmpty {
            tracks = page.songs
            moreTracks = []
        } else {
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
        if all.isEmpty, let lastError { failure = lastError.localizedDescription }
        }
        // 3.2 final: calienta el audio de las tres primeras populares para que el primer toque
        // suene antes. Va en una tarea aparte: no bloquea la carga de la página.
        let warm = Array(tracks.prefix(3))
        Task { for track in warm { await catalog.prefetch(track) } }
        catalogPhoto = nil
        if let photoTask { catalogPhoto = await photoTask.value }
        // 3.4 (petición suya, ratificada): en la ficha del artista los álbumes son SOLO los
        // lanzamientos del canal oficial de YouTube. iTunes/Deezer ya no listan álbumes aquí;
        // sus datos solo alimentan el vínculo de identidad y la información (seguidores, bio).
        let itunesAlbums = (try? await PublicAlbumCatalog.albums(name)) ?? []
        let itunesTitles: Set<String> = itunesAlbums.map { ArtistCredit.key($0.title) }.reduce(into: Set<String>()) { $0.insert($1) }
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
        let releases = page?.releases ?? []
        if !releases.isEmpty {
            albums = releases
            albumsNote = "Álbumes y sencillos: lanzamientos disponibles en la página oficial del artista en YouTube Music. Cada álbum suena desde su lista oficial."
        } else {
            albums = []
            albumsNote = "Este artista no tiene lanzamientos en su canal de YouTube. Puedes buscar sus álbumes y canciones en Buscar."
        }
        // 0.5.0 (petición suya: «no se ven las canciones más recientes»): «Lo último» es el
        // lanzamiento más reciente de su discografía, con sus canciones reales en orden de pista,
        // listo para tocar desde la ficha.
        // 0.6.2 (pedido suyo, tras rechazar que se ocultara: «has quitado lo de cuál es la canción
        // nueva y no quiero que quites eso»): la sección NO se quita nunca. Reglas:
        // 1) «Lo último» solo marca UN lanzamiento cuando el orden está comprobado:
        //    a) varios en el año más reciente: TODOS con fecha completa de iTunes verificada
        //       (mismo título, ficha del artista identificado en la propia respuesta y año de la
        //       fecha igual al del lanzamiento) y un único ganador. Una fecha completa NO se
        //       compara contra un «solo año»: si a alguno le falta fecha verificada, no hay orden
        //       probado (así se evita el fallo original de dar el álbum por más reciente que un
        //       single del mismo año).
        //    b) un solo lanzamiento en el año más reciente y ninguno sin año: es el último.
        // 2) Sin orden comprobado: los lanzamientos del año más reciente (y los que no tienen año)
        //    se ven como «Novedades», cada uno abre su ficha, y se dice que no se puede comprobar
        //    cuál salió el último. Ninguno se presenta como el último sin evidencia.
        var releaseDates: [String: String] = [:]
        var ambiguousTitles = Set<String>()
        for album in itunesAlbums {
            guard let date = album.releaseDate else { continue }
            let key = ArtistCredit.key(album.title)
            if let existing = releaseDates[key], existing != date { ambiguousTitles.insert(key) }
            releaseDates[key] = date
        }
        for key in ambiguousTitles { releaseDates.removeValue(forKey: key) }
        func verifiedDate(_ release: ArtistAlbum) -> String? {
            guard let date = releaseDates[ArtistCredit.key(release.title)], date.hasPrefix(release.year) else { return nil }
            return date
        }
        latestAlbum = nil; latestTracks = []; latestDateISO = nil; recentReleases = []; recentYear = ""
        let datedReleases = releases.filter { !$0.year.isEmpty }
        let undatedReleases = releases.filter { $0.year.isEmpty }
        let newestYear = datedReleases.map(\.year).max()
        let sameYear = datedReleases.filter { $0.year == newestYear }
        let dated = sameYear.compactMap { release in verifiedDate(release).map { (release, $0) } }
        var newest: ArtistAlbum? = nil
        if sameYear.count > 1, dated.count == sameYear.count, let maxDate = dated.map(\.1).max() {
            // Todos los del último año tienen fecha verificada: solo gana una fecha única.
            let winners = dated.filter { $0.1 == maxDate }.map { $0.0 }
            if winners.count == 1 { newest = winners[0] }
        } else if sameYear.count == 1, undatedReleases.isEmpty {
            newest = sameYear[0]
        }
        if let newest {
            latestAlbum = newest
            latestDateISO = verifiedDate(newest)
            // 0.5.4 (petición suya: «en Lo último no salen todas»): TODAS las canciones del
            // lanzamiento más reciente, no solo las 5 primeras.
            latestTracks = (try? await catalog.youtubeAlbumTracks(newest)) ?? []
        } else if !releases.isEmpty {
            // Sin orden comprobado: sección «Novedades» con los candidatos, sin ganador.
            recentYear = newestYear ?? ""
            recentReleases = sameYear.isEmpty ? releases : sameYear + undatedReleases
        }
        related = page?.related ?? []
        artistVideos = page?.videos ?? []; artistLive = page?.live ?? []; featuredPlaylists = page?.featured ?? []
        if let channel, channel.official {
            let lists = (try? await catalog.publicPlaylists(name + " álbum")) ?? []
            artistPlaylists = lists.filter { $0.ownerChannelID == channel.id }
        }
    }
}

/// b145: carátulas en streaming. AsyncImage no guardaba nada y los raíles perezosos (LazyHStack) destruyen y recrean cada
/// carátula al hacer scroll: se volvían a pedir, muchas a la vez fallaban o iban lentas y se quedaban en el placeholder para
/// siempre (AsyncImage no reintenta). Ahora: caché en memoria + disco, una sola petición por URL, 3 intentos.
final class CoverImageStore: @unchecked Sendable {
    static let shared = CoverImageStore()
    private let cache: NSCache<NSURL, UIImage> = { let c = NSCache<NSURL, UIImage>(); c.countLimit = 400; return c }()
    private let lock = NSLock()
    private var inflight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 30_000_000, diskCapacity: 250_000_000)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 6
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()
    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }
    func load(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        lock.lock()
        if let running = inflight[url] { lock.unlock(); return await running.value }
        let task = Task<UIImage?, Never> { [session, cache] in
            for attempt in 0..<3 {
                if let (data, response) = try? await session.data(from: url) {
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 200
                    if code == 200, let image = UIImage(data: data) { cache.setObject(image, forKey: url as NSURL); return image }
                    if code == 404 || code == 403 { return nil }
                }
                try? await Task.sleep(nanoseconds: UInt64(400_000_000 * (attempt + 1)))
            }
            return nil
        }
        inflight[url] = task
        lock.unlock()
        let result = await task.value
        lock.lock(); inflight[url] = nil; lock.unlock()
        return result
    }
}
struct OnlineCover: View {
    let url: URL?
    let image: UIImage?
    let size: CGFloat
    let accent: Color
    var loading = false
    // 0.5.4 («las carátulas del online se siguen viendo igual de mal»): los vídeos de YouTube traen
    // hqdefault (480x360, con bandas). Se intenta maxresdefault (1280x720) primero; cuando el vídeo
    // no tiene HD YouTube devuelve 404 (verificado 2 nov 2026: jNQXAC9IVRw maxres 404 / hq 200;
    // kJQP7kiw5Fk maxres 200) y se cae a la URL original — nunca se queda sin carátula por el intento.
    @State private var hiResFailed = false
    private var hiResURL: URL? {
        guard let url, url.host == "i.ytimg.com" else { return nil }
        let value = url.absoluteString
        for name in ["hqdefault", "mqdefault", "sddefault"] {
            if value.contains("/" + name + ".jpg") { return URL(string: value.replacingOccurrences(of: "/" + name + ".jpg", with: "/maxresdefault.jpg")) }
        }
        return nil
    }
    private var placeholder: some View {
        Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity).background(accent.opacity(0.12))
    }
    @State private var remote: UIImage?
    /// b233 (punto 10, «portadas en playlists online sigue igual»): la miniatura firmada de YouTube
    /// Music (lh3.googleusercontent) puede fallar o caducar; para pistas de YouTube se añade al final
    /// la carátula del vídeo en i.ytimg.com, que sirve siempre (verificado: hq/maxres/mq 200 OK).
    var fallbackURL: URL? = nil
    private var candidates: [URL] {
        var list = [hiResURL, url].compactMap { $0 }
        // b223 (punto 10, «las playlists no traen su imagen»): las portadas de playlists de usuarios
        // (googleusercontent) a veces rechazan el tamaño grande que pide la app; se prueba con
        // tamaños menores antes de quedarse con el icono de nota.
        if let url, url.host?.hasSuffix(".googleusercontent.com") == true {
            let value = url.absoluteString
            for size in ["=w256-h256-l90-rj", "=w120-h120-l90-rj"] {
                var variant = value
                if let range = variant.range(of: #"=w\d+-h\d+[^/]*$"#, options: .regularExpression) { variant.replaceSubrange(range, with: size) } else { variant += size }
                if let down = URL(string: variant), down != url, !list.contains(down) { list.append(down) }
            }
        }
        if let fallbackURL, !list.contains(fallbackURL) { list.append(fallbackURL) }
        return list
    }
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else if let shown = remote ?? candidates.lazy.compactMap({ CoverImageStore.shared.cached($0) }).first {
                Image(uiImage: shown).resizable().scaledToFill()
            }
            else { placeholder }
        }.frame(width: size, height: size)
        .task(id: url) {
            guard image == nil else { return }
            if remote != nil, candidates.contains(where: { CoverImageStore.shared.cached($0) != nil }) == false { remote = nil }
            for candidate in candidates {
                if let loaded = await CoverImageStore.shared.load(candidate) { remote = loaded; return }
            }
        }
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
    /// b233 (causa de «los tres puntos se recargan»): la fila ya NO observa la biblioteca entera.
    /// Antes cada publicación (progreso de descargas, canciones, avisos) redibujaba la fila y
    /// reconstruía el menú «...»: el menú abierto parpadeaba o se cerraba. Solo se observa el
    /// reproductor online (lo que la fila enseña de verdad) y el menú va aislado y equatable.
    let library: MusicLibrary
    @ObservedObject var playback: OnlinePlayback
    let track: OnlineTrack
    let results: [OnlineTrack]
    let accent: Color
    private var isCurrent: Bool { playback.track?.id == track.id && playback.track?.source == track.source }
    var body: some View {
        HStack(spacing: 8) {
            Button { Haptics.tap(); library.startOnline(track, list: results) } label: {
                HStack(spacing: 12) {
                    OnlineCover(url: track.artworkURL, image: isCurrent ? playback.cover : nil, size: 52, accent: accent, loading: isCurrent && playback.loading, fallbackURL: track.ytThumbFallback)
                        // b233: el indicador de «sonando» va SOBRE la carátula (como las filas de
                        // Biblioteca): al aparecer o quitarse ya no empuja los «...» del final.
                        .overlay(alignment: .bottomLeading) {
                            if isCurrent && !playback.loading {
                                PlayingBars(isPlaying: playback.isPlaying, accent: accent)
                                    .padding(2).background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6)).padding(3)
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        explicitTitle(track).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                        // b225 (causa real de «los tres puntos se suben recargando»): la línea extra de
                        // «Cargando…» aparecía DEBAJO del artista solo al cargar, cambiaba el alto de la
                        // fila y movía el «...». Ahora el estado sustituye a la línea del artista (mismo
                        // hueco, misma altura): la fila y el «...» no se mueven nunca.
                        if isCurrent && playback.loading {
                            Text(playback.status.isEmpty ? L("Cargando…") : playback.status).font(.caption).foregroundStyle(accent).lineLimit(1)
                        } else {
                            Text(track.artist + (track.seconds.map { " · " + onlineTime($0) } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(MusixPressStyle())
            OnlineRowMenu(library: library, track: track).equatable()
        }.padding(.vertical, 4)
            .contextMenu { StreamingTrackActions(library: library, track: track) }
    }
}

/// b233: el «...» de la fila online, aislado. Equatable y sin observar nada: los redibujos de la
/// fila (cargando, pausa, portada) ya no reconstruyen el menú, y el menú abierto no se recarga.
struct OnlineRowMenu: View, Equatable {
    let library: MusicLibrary
    let track: OnlineTrack
    static func == (a: OnlineRowMenu, b: OnlineRowMenu) -> Bool { a.track == b.track && a.library === b.library }
    var body: some View {
        Menu { StreamingTrackActions(library: library, track: track) } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.secondary).frame(width: 36, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(L("Más opciones de la canción"))
    }
}

struct AddToPlaylistMenu: View {
    /// b233: referencia plana (sin observar), igual que StreamingTrackActions: menú estable.
    let library: MusicLibrary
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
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

/// b209 (BUILD 11): descargar el VÍDEO de una pista de YouTube (junto al botón de descarga de audio de siempre).
/// b210 (BUILD 11): deslizador imagen | vídeo para el videoclip de YouTube (antes un iconito con menú Automático / Vídeo / Imagen).
/// «Automático» sigue siendo el estado de partida (se elige solo según la pista); al tocar el deslizador se fija Vídeo o Imagen.
struct OnlineVisualSlider: View {
    @ObservedObject var online: OnlinePlayback
    var body: some View {
        if online.isActive, online.track?.source == .youtube {
            let video: Bool = online.visualMode == 1 ? true : (online.visualMode == 2 ? false : online.isVideoPlayback)
            VisualModeSlider(isVideo: video) { wantsVideo in online.setVisualMode(wantsVideo ? 1 : 2) }
        }
    }
}
struct VideoDownloadButton: View {
    @ObservedObject var library: MusicLibrary
    let track: OnlineTrack
    let accent: Color
    var size: CGFloat = 36
    var body: some View {
        if track.source == .youtube {
            let key = MusicLibrary.videoKey(track)
            if library.isVideoDownloaded(track) {
                Image(systemName: "film.fill").foregroundStyle(accent).frame(width: size, height: size).accessibilityLabel("Vídeo descargado")
            } else if let value = library.videoDownloadProgress[key] {
                Button { library.cancelVideoDownload(track) } label: {
                    ZStack {
                        if value < 0.01 { ProgressView().tint(accent) } else { ProgressView(value: value).progressViewStyle(.circular).tint(accent) }
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    }.frame(width: size, height: size)
                }.buttonStyle(MusixPressStyle()).accessibilityLabel("Cancelar descarga del vídeo")
            } else {
                Button { library.downloadVideo(track) } label: {
                    Image(systemName: "film").font(.title3).foregroundStyle(accent).frame(width: size, height: size)
                }.buttonStyle(MusixPressStyle()).accessibilityLabel("Descargar vídeo")
            }
        }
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
                OnlineCover(url: track.artworkURL, image: playback.cover, size: 48, accent: accent, loading: playback.loading, fallbackURL: track.ytThumbFallback)
                VStack(alignment: .leading, spacing: 3) {
                    // 0.6.3 (petición suya, punto 3): la E automática junto al título también aquí.
                    HStack(spacing: 6) { Text(track.title).font(.subheadline.bold()).lineLimit(1); ExplicitBadge(title: track.title, artist: track.artist, known: track.explicit) }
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
    /// b213: baja un archivo entero (vídeo o audio de YouTube) por trozos de 1 MB. Si YouTube rechaza el primer trozo con un cliente, prueba con otro.
    func fetchFile(from url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let agents: [String] = [Self.agent, "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1", "com.google.android.youtube/19.09.37 (Linux; U; Android 11) gzip"]
        var lastProblem = ""
        for agent in agents {
            FileManager.default.createFile(atPath: destination.path, contents: nil)
            let handle = try FileHandle(forWritingTo: destination)
            var offset: Int64 = 0
            var total: Int64 = 0
            var rejectedAtStart = false
            do {
                repeat {
                    try Task.checkCancellation()
                    var request = URLRequest(url: url)
                    request.setValue("bytes=\(offset)-\(offset + 1_048_575)", forHTTPHeaderField: "Range")
                    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                    request.setValue(agent, forHTTPHeaderField: "User-Agent")
                    let (bytes, response) = try await session.data(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    let range = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") ?? ""
                    let fields = range.replacingOccurrences(of: "bytes ", with: "").split(separator: "/")
                    guard code == 206, fields.count == 2, let size = Int64(fields[1]), size > 0, !bytes.isEmpty else {
                        lastProblem = "HTTP " + String(code) + " en el byte " + String(offset)
                        rejectedAtStart = offset == 0
                        throw fail("DESCARGA/YT-VIDEO: " + lastProblem)
                    }
                    total = size
                    try handle.write(contentsOf: bytes)
                    offset += Int64(bytes.count)
                    progress(min(1, Double(offset) / Double(total)))
                } while offset < total
                try? handle.close()
                return
            } catch is CancellationError {
                try? handle.close()
                throw CancellationError()
            } catch {
                try? handle.close()
                if !rejectedAtStart { throw error }
            }
        }
        throw fail("DESCARGA/YT-VIDEO: YouTube rechazó la descarga (" + lastProblem + ")")
    }
    /// Returns the file extension ("m4a" or "mp3") of the file written to `destination`.
    func download(_ track: OnlineTrack, from url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        if track.source == .youtube {
            // b220 (punto 6): el audio probaba UN solo cliente y si YouTube lo rechazaba la descarga
            // moría ("rota la normal"). Ahora, como el vídeo, prueba tres clientes: si el primero no
            // puede ni empezar, reintenta con el siguiente.
            let agents: [String] = [Self.agent, "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1", "com.google.android.youtube/19.09.37 (Linux; U; Android 11) gzip"]
            var lastProblem = ""
            for agent in agents {
                FileManager.default.createFile(atPath: destination.path, contents: nil)
                let handle = try FileHandle(forWritingTo: destination)
                var offset: Int64 = 0
                var total: Int64 = 0
                var rejectedAtStart = false
                do {
                    repeat {
                        try Task.checkCancellation()
                        let end = offset + 1_048_575
                        var request = URLRequest(url: url)
                        request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
                        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                        request.setValue(agent, forHTTPHeaderField: "User-Agent")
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
                            lastProblem = "HTTP " + String(code) + " en el byte " + String(offset)
                            rejectedAtStart = offset == 0
                            throw fail("DESCARGA/YT: " + lastProblem + (offset > 0 ? " (acceso parcial: YouTube cortó el audio)" : " (YouTube rechazó la descarga)"))
                        }
                        total = size
                        try handle.write(contentsOf: bytes)
                        offset += Int64(bytes.count)
                        progress(min(1, Double(offset) / Double(total)))
                    } while offset < total
                    try? handle.close()
                    return "m4a"
                } catch is CancellationError {
                    try? handle.close()
                    throw CancellationError()
                } catch {
                    try? handle.close()
                    if !rejectedAtStart { throw error }
                }
            }
            throw fail("DESCARGA/YT: YouTube rechazó la descarga (" + lastProblem + ")")
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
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
            var trackIDs = Set<String>(); var trackKeys = Set<String>(); var artistIDs = Set<String>(); var albumIDs = Set<Int>()
            // b201 (feedback suyo: «todas son del mismo cantante»): las canciones se INTERCALAN entre
            // semillas (una de cada artista por turno) en vez de 10 seguidas de la primera semilla, y
            // se descartan repetidas por título+artista aunque vengan con otro id de vídeo.
            let seedTracks = names.indices.map { results[$0]?.tracks ?? [] }
            var round = 0
            var added = true
            while added, round < 10 {
                added = false
                for list in seedTracks where round < list.count {
                    let track = list[round]
                    let key = ArtistCredit.key(track.title) + "|" + ArtistCredit.key(track.artist)
                    guard trackIDs.insert(track.id).inserted, trackKeys.insert(key).inserted else { continue }
                    tracks.append(track); added = true
                }
                round += 1
            }
            for index in names.indices {
                guard let result = results[index] else { continue }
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
    func restoreCloudItems(_ incoming: [SavedStreamingItem]) {
        var seen = Set<String>()
        let next = (incoming + items).filter { seen.insert($0.id).inserted }
        guard let data = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(data, forKey: "streaming.savedItems"); items = next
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
    /// b233: referencia plana (sin observar): el menú abierto ya no se redibuja con cada
    /// publicación de la biblioteca (progreso de descargas, canciones) — antes «se recargaba».
    /// Las acciones siguen actuando sobre la biblioteca viva igual que antes.
    let library: MusicLibrary
    let track: OnlineTrack
    private var saved: Song? { library.songs.first { $0.onlineTrack?.id == track.id && $0.onlineTrack?.source == track.source } }
    var body: some View {
        Button("Añadir a Biblioteca", systemImage: "plus") { library.saveOnline(track) }
        Button { BiblioPins.toggle(MainActor.assumeIsolated { BiblioPins.songPin(track: track) }) } label: {
            Label(BiblioPins.contains(MainActor.assumeIsolated { BiblioPins.songPin(track: track) }) ? L("Dejar de fijar canción") : L("Fijar canción"), systemImage: "pin")
        }
        Button(saved?.favorite == true ? "Quitar de favoritos" : "Favorito", systemImage: saved?.favorite == true ? "star.fill" : "star") {
            // b233 (punto 6): un solo camino, el del reproductor: guarda si falta (o encuentra el
            // duplicado descargado) y marca ESA copia — antes, con un duplicado sin referencia online,
            // el primer toque se perdía y hacían falta dos.
            library.toggleFavoriteAny(MusicLibrary.transientSong(track))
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
                                            // 0.6.2 (fallo suyo: «las carátulas de las playlist no se ven»): respaldo online.
                                            PlaylistCoverView(library: library, playlist: list, size: 150, accent: accent).contentShape(Rectangle())
                                        }.buttonStyle(MusixPressStyle())
                                        Button {
                                            Haptics.select(); library.shuffle = false
                                            if let first = pinSongs.first { library.play(first, in: pinSongs); openPlayer() }
                                        } label: {
                                            Image(systemName: "play.fill").font(.subheadline.weight(.bold)).foregroundStyle(.black)
                                                .frame(width: 34, height: 34).background(accent, in: Circle())
                                        }.padding(8).disabled(pinSongs.isEmpty).accessibilityLabel(L("Reproducir ") + list.name)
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
                                        }.padding(8).accessibilityLabel(L("Reproducir ") + list.title)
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
    // 0.5.7: las páginas mezcladas local+online se separan: las locales siguen en páginas de 3
    // filas y las online pasan a un raíl de tarjetas grandes (diseño pedido por el usuario).
    private var pages: [[Song]] {
        stride(from: 0, to: local.count, by: 3).map { Array(local[$0..<min($0 + 3, local.count)]) }
    }
    /// Tarjeta grande de canción online para el raíl de Inicio: carátula, play, título y artista.
    private func onlineCard(_ track: OnlineTrack) -> some View {
        Button { Haptics.tap(); library.startOnline(track, list: online); openPlayer() } label: {
            VStack(alignment: .leading, spacing: 6) {
                OnlineCover(url: track.artworkURL, image: nil, size: 150, accent: accent, fallbackURL: track.ytThumbFallback)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "play.fill").font(.callout.weight(.bold)).foregroundStyle(.black)
                            .frame(width: 40, height: 40).background(accent, in: Circle()).padding(8)
                    }
                explicitTitle(track).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(track.artist + (track.seconds.map { " · " + onlineTime($0) } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: 150, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(MusixPressStyle())
        .contextMenu { StreamingTrackActions(library: library, track: track) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.bold)).padding(.horizontal, 16)
            if !online.isEmpty {
                // 0.5.7: raíl propio de canciones online (tarjetas grandes con play), no filas
                // escondidas entre las locales.
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(online) { track in onlineCard(track) }
                    }.padding(.horizontal, 16)
                }
            }
            if !local.isEmpty {
                GeometryReader { geometry in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(Array(pages.enumerated()), id: \.offset) { pair in
                                VStack(spacing: 6) {
                                    ForEach(pair.element) { song in
                                        Button { library.play(song, in: local); openPlayer() } label: {
                                            HStack(spacing: 12) {
                                                OnlineCover(url: song.onlineTrack?.artworkURL, image: library.artwork[song.id], size: 52, accent: accent)
                                                VStack(alignment: .leading, spacing: 3) {
                                                    explicitTitle(song).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                                    Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                                }
                                                Spacer(minLength: 0)
                                            }.frame(height: 62).contentShape(Rectangle())
                                        }.buttonStyle(MusixPressStyle())
                                        .contextMenu {
                                            Button(song.favorite == true ? "Quitar de favoritos" : "Favorito") { library.toggleFavorite(song) }
                                            Menu("Añadir a playlist") { ForEach(library.playlists) { list in Button(list.name) { library.add(song, to: list.id) } } }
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
    /// 0.5.9: apartado de la lista (pedido suyo, «España e Inglés»). Las que emiten en inglés
    /// (EE. UU. y Reino Unido) llevan true; el resto, españolas, false. VAR y no let: un let con
    /// valor por defecto NO entra en el init memberwise y daba «Extra argument 'english' in call».
    var english: Bool = false
}

/// 0.6.3 (rediseño de Radio, punto 10): categoría del catálogo para agrupar las emisoras por género.
/// Se deduce del texto de la ficha (no toca los datos guardados ni rompe los inits existentes).
extension RadioStation {
    var categoryKey: String {
        let d = detail.lowercased()
        if d.contains("noticia") || d.contains("actualidad") || d.contains("informaci")
            || d.contains("deporte") || d.contains("tertulia") || d.contains("magazine") { return "Noticias" }
        if d.contains("rock") { return "Rock" }
        if d.contains("perreo") || d.contains("urbano") || d.contains("reguetón") || d.contains("trap") { return "Urbano" }
        if d.contains("dance") || d.contains("electrónica") || d.contains("ibiza") { return "Electrónica" }
        if d.contains("clásic") || d.contains("80") || d.contains("90") || d.contains("española") { return "Clásicos" }
        return "Pop"
    }
}

enum RadioCatalog {
    static let spanish: [RadioStation] = [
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

    // 0.5.9 (pedido suyo, «dos apartados en Radio España e Inglés»): emisoras que emiten en inglés
    // desde EE. UU. y Reino Unido. Cada URL comprobada una a una antes de añadirla (HTTP 200/206
    // con audio real por HTTPS, que es lo que exige iOS, y nombre ICY cuando el servidor lo expone).
    // Descartadas en la prueba: Virgin Radio UK (geobloqueada: redirige a un aviso de restricción),
    // KCRW (no respondió) y el HLS de la BBC (410 Gone).
    static let english: [RadioStation] = [
        RadioStation(id: "kexp", name: "KEXP", detail: "Indie y música nueva de Seattle (EE. UU.)",
                     url: URL(string: "https://kexp-mp3-128.streamguys1.com/kexp128.mp3")!, hue: 0.58,
                     logoURL: URL(string: "https://www.kexp.org/apple-touch-icon.png")!, english: true),
        RadioStation(id: "npr", name: "NPR", detail: "Noticias y conversación en inglés (EE. UU.)",
                     url: URL(string: "https://npr-ice.streamguys1.com/live.mp3")!, hue: 0.60,
                     logoURL: URL(string: "https://media.npr.org/chrome/favicon/favicon-180x180.png")!, english: true),
        RadioStation(id: "groovesalad", name: "SomaFM Groove Salad", detail: "Electrónica tranquila de San Francisco (EE. UU.)",
                     url: URL(string: "https://ice1.somafm.com/groovesalad-128-mp3")!, hue: 0.38,
                     logoURL: URL(string: "https://somafm.com/img/groovesalad120.png")!, english: true),
        RadioStation(id: "bbcws", name: "BBC World Service", detail: "Noticias del mundo en inglés (Reino Unido)",
                     url: URL(string: "https://stream.live.vc.bbcmedia.co.uk/bbc_world_service")!, hue: 0.0,
                     logoURL: URL(string: "https://www.bbc.co.uk/apple-touch-icon.png")!, english: true),
        RadioStation(id: "classicfm", name: "Classic FM", detail: "Música clásica en inglés (Reino Unido)",
                     url: URL(string: "https://media-ssl.musicradio.com/ClassicFMMP3")!, hue: 0.75, logoURL: nil, english: true),
        RadioStation(id: "talksport", name: "talkSPORT", detail: "Deporte en directo en inglés (Reino Unido)",
                     url: URL(string: "https://radio.talksport.com/stream")!, hue: 0.05,
                     logoURL: URL(string: "https://talksport.com/apple-touch-icon.png")!, english: true),
        // 0.5.11 (petición suya, «más radios de inglés pero de canciones»): 8 emisoras MUSICALES
        // más, streams y logos verificados uno a uno el 2026-11-02 (HTTP 200/206, content-type de
        // audio / imagen). Las de noticias/deporte anteriores se conservan.
        RadioStation(id: "radioparadise", name: "Radio Paradise", detail: "Pop, rock y música sin anuncios de California (EE. UU.)",
                     url: URL(string: "https://stream.radioparadise.com/aac-320")!, hue: 0.07,
                     logoURL: URL(string: "https://radioparadise.com/apple-touch-icon.png")!, english: true),
        RadioStation(id: "poptron", name: "SomaFM PopTron", detail: "Electro-pop e indie dance de San Francisco (EE. UU.)",
                     url: URL(string: "https://ice1.somafm.com/poptron-128-mp3")!, hue: 0.85,
                     logoURL: URL(string: "https://somafm.com/img/poptron120.png")!, english: true),
        RadioStation(id: "indiepop", name: "SomaFM Indie Pop", detail: "Indie pop y rock de San Francisco (EE. UU.)",
                     url: URL(string: "https://ice1.somafm.com/indiepop-128-mp3")!, hue: 0.55,
                     logoURL: URL(string: "https://api.somafm.com/logos/256/indiepop256.png")!, english: true),
        RadioStation(id: "thecurrent", name: "The Current", detail: "Música nueva e indie de Minnesota (EE. UU.)",
                     url: URL(string: "https://current.stream.publicradio.org/current.aac")!, hue: 0.6,
                     logoURL: URL(string: "https://www.thecurrent.org/apple-touch-icon.png")!, english: true),
        RadioStation(id: "capital", name: "Capital FM", detail: "Los éxitos del momento de Londres (Reino Unido)",
                     url: URL(string: "https://media-ice.musicradio.com/CapitalMP3")!, hue: 0.95,
                     logoURL: URL(string: "https://www.capitalfm.com/assets_v4r/capital/img/favicon-196x196.png")!, english: true),
        RadioStation(id: "heart", name: "Heart", detail: "Pop y éxitos de Londres (Reino Unido)",
                     url: URL(string: "https://media-ice.musicradio.com/HeartLondonMP3")!, hue: 0.0,
                     logoURL: URL(string: "https://www.heart.co.uk/assets_v4r/heart/img/favicon-196x196.png")!, english: true),
        RadioStation(id: "heart80s", name: "Heart 80s", detail: "Éxitos de los 80 en inglés (Reino Unido)",
                     url: URL(string: "https://media-ice.musicradio.com/Heart80sMP3")!, hue: 0.8, logoURL: nil, english: true),
        RadioStation(id: "nts", name: "NTS Radio", detail: "Música independiente de Londres (Reino Unido)",
                     url: URL(string: "https://stream-relay-geo.ntslive.net/stream")!, hue: 0.15,
                     logoURL: URL(string: "https://www.nts.live/apple-touch-icon.png")!, english: true),
    ]

    /// Lista plana (España primero): la usan «Emisora siguiente/anterior» y la recuperación de la
    /// última emisora; el orden y la navegación no cambian con los apartados.
    static let stations: [RadioStation] = spanish + english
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
    private var logoWidgetArtStation: String?
    private var logoWidgetArt: Data?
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
        // 0.5.12 («hay carátulas de radio que no se conectan al reproductor de iOS»): las emisoras
        // sin logo (o cuyo logo aún no bajó) llevaban el sistema SIN imagen. Ahora el reproductor
        // de iOS siempre recibe una imagen: el logo si está, y si no, la tarjeta de iniciales con
        // el color de la emisora (el mismo aspecto que la ficha de la lista).
        if let image = logoCache[station.id] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        } else {
            let tile = RadioPlayer.initialsTile(station)
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: tile.size) { _ in tile }
            fetchLogo(station)
        }
        center.nowPlayingInfo = info
        center.playbackState = wantsPlaying ? .playing : .paused
        // 3.4 (petición suya, «la actividad en vivo no te pone la radios»): la radio también publica
        // la actividad en vivo (pantalla de bloqueo y Dynamic Island) con emisora y logo. Mientras la
        // radio está activa, la biblioteca no la sobrescribe (publishActivity ya se lo salta).
        let logo = logoCache[station.id]
        if logoWidgetArtStation != station.id {
            logoWidgetArtStation = station.id
            logoWidgetArt = logo.flatMap(NowPlayingActivity.widgetJPEG)
        }
        Task { @MainActor in
            NowPlayingActivity.publish(title: station.name, artist: L("Radio en directo"),
                                       isPlaying: wantsPlaying, artwork: logo.flatMap(NowPlayingActivity.smallJPEG),
                                       widgetArtwork: logoWidgetArt)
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
    /// 0.5.12: tarjeta de iniciales (misma idea que RadioLogo) para el reproductor de iOS cuando la
    /// emisora no tiene logo. UIImage generada localmente: no depende de red ni de caché.
    static func initialsTile(_ station: RadioStation) -> UIImage {
        let side: CGFloat = 600
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        return renderer.image { ctx in
            UIColor(white: 0.95, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: side * 0.2).fill()
            let initials = String(station.name.split(separator: " ").compactMap { $0.first }.prefix(2)).uppercased()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: side * 0.34, weight: .bold),
                .foregroundColor: UIColor(hue: station.hue, saturation: 0.5, brightness: 0.35, alpha: 1)
            ]
            let text = initials as NSString
            let size = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attrs)
            _ = ctx
        }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    private var columns: [GridItem] { IOSOnMac.columns(12) }
    // 0.5.12: apartado elegido con las píldoras (España por defecto, como estaba arriba del todo).
    @AppStorage("radio.favorites.v1") private var favoritesRaw = ""
    @AppStorage("radio.recents.v1") private var recentsRaw = ""
    @State private var picked: RadioPicked = .spanish
    private var allStations: [RadioStation] { RadioCatalog.spanish + RadioCatalog.english }
    private var favorites: [RadioStation] { allStations.filter { favoritesRaw.split(separator: "|").contains(Substring($0.id)) } }
    private var recents: [RadioStation] { recentsRaw.split(separator: "|").compactMap { id in allStations.first { $0.id == String(id) } } }
    private func remember(_ station: RadioStation) {
        var ids = recentsRaw.split(separator: "|").map(String.init).filter { $0 != station.id }
        ids.insert(station.id, at: 0); recentsRaw = ids.prefix(8).joined(separator: "|")
    }
    private func favorite(_ station: RadioStation) {
        var ids = Set(favoritesRaw.split(separator: "|").map(String.init))
        if ids.contains(station.id) { ids.remove(station.id) } else { ids.insert(station.id) }
        favoritesRaw = ids.sorted().joined(separator: "|")
    }
    private func stationShelf(_ title: String, stations: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.musixSerif(.title2, .bold))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { ForEach(stations) { station in largeCard(station) } }.padding(.vertical, 4)
            }
        }
    }
    private enum RadioPicked { case spanish, english }
    private func pill(_ title: String, pick: RadioPicked) -> some View {
        let on = picked == pick
        return Button {
            Haptics.select()
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { picked = pick }
        } label: {
            Text(title).font(.subheadline.weight(.semibold))
                .foregroundStyle(on ? Color.white : Color.primary)
                .padding(.horizontal, 18).padding(.vertical, 9)
                .background(on ? accent : Color.secondary.opacity(0.14), in: Capsule())
        }
        .buttonStyle(MusixPressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
    // 4.0.0 build 4: Radio con la estructura de la pestaña Radio de Apple Music (vídeo del usuario): tarjetas con el arte de cada emisora,
    // «En directo ahora» grande, listas con miniatura, secciones con flecha que abren la lista completa y «Más para descubrir» por género.
    private func start(_ station: RadioStation) {
        Haptics.select()
        let wasCurrent = radio.station == station && radio.isActive
        if !wasCurrent { remember(station) }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { radio.toggle(station) }
        // b156: la radio ya NO abre el reproductor al tocarla (pedido suyo); suena y se controla desde el minirreproductor.
    }
    private func sectionHeader(_ title: String, stations: [RadioStation]? = nil) -> some View {
        Group {
            if let stations {
                NavigationLink { allStationsScreen(title, stations) } label: {
                    HStack(spacing: 4) {
                        Text(title).font(.title2.weight(.bold))
                        Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            } else {
                Text(title).font(.title2.weight(.bold)).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func allStationsScreen(_ title: String, _ list: [RadioStation]) -> some View {
        ScrollView { LazyVGrid(columns: columns, spacing: 14) { ForEach(list) { station in card(station) } }.padding(16) }
            .navigationTitle(title).navigationBarTitleDisplayMode(.large)
    }
    private func stationRow(_ station: RadioStation) -> some View {
        Button { start(station) } label: {
            HStack(spacing: 12) {
                RadioLogo(station: station, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(station.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(L(station.detail)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: isCurrent(station) && radio.phase == .playing ? "waveform" : "ellipsis").foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(MusixPressStyle())
        .contextMenu {
            Button(favorites.contains(station) ? L("Quitar de favoritas") : L("Guardar emisora favorita"), systemImage: "star") { favorite(station) }
            Button { BiblioPins.toggle(BiblioPins.radioPin(station)) } label: { Label(BiblioPins.contains(BiblioPins.radioPin(station)) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: "pin") }
        }
    }
    private func tile(_ station: RadioStation) -> some View {
        Button { start(station) } label: {
            RadioLogo(station: station, size: 108)
                .overlay(RoundedRectangle(cornerRadius: 21.6).stroke(isCurrent(station) ? accent : Color.clear, lineWidth: 3))
        }.buttonStyle(MusixPressStyle()).accessibilityLabel(station.name)
        .contextMenu {
            Button(favorites.contains(station) ? L("Quitar de favoritas") : L("Guardar emisora favorita"), systemImage: "star") { favorite(station) }
            Button { BiblioPins.toggle(BiblioPins.radioPin(station)) } label: { Label(BiblioPins.contains(BiblioPins.radioPin(station)) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: "pin") }
        }
    }
    /// b162: estaciones de la fila ancha «Escuchar ahora» y de la cuadrícula (la cuadrícula no repite las anchas).
    private var wideStations: [RadioStation] {
        let spanishPart: [RadioStation] = Array(RadioCatalog.spanish.prefix(2))
        let englishPart: [RadioStation] = Array(RadioCatalog.english.prefix(1))
        return spanishPart + englishPart
    }
    private var tileStations: [RadioStation] {
        let spanishPart: [RadioStation] = Array(RadioCatalog.spanish.dropFirst(2).prefix(8))
        let englishPart: [RadioStation] = Array(RadioCatalog.english.dropFirst(1).prefix(4))
        return spanishPart + englishPart
    }
    private func wideTile(_ station: RadioStation) -> some View {
        let tint: Color = Color(hue: station.hue, saturation: 0.25, brightness: 0.30)
        return Button { start(station) } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(tint)
                    RadioLogo(station: station, size: 68)
                    RoundedRectangle(cornerRadius: 8).stroke(isCurrent(station) ? accent : Color.clear, lineWidth: 3)
                }.frame(width: 158, height: 88)
                Text(L("Escuchar ahora")).font(.caption).foregroundStyle(.secondary)
            }
        }.buttonStyle(MusixPressStyle()).accessibilityLabel(station.name)
    }
    /// b162: «Emisoras por género», fichas cuadradas de color con el nombre abajo a la izquierda y una línea debajo.
    private var genreTilesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(L("Emisoras por género"))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Self.categories, id: \.self) { category in
                        let group: [RadioStation] = allStations.filter { $0.categoryKey == category }
                        if let first = group.first {
                            NavigationLink { allStationsScreen(L(category), group) } label: {
                                genreTile(category, count: group.count, hue: first.hue)
                            }.buttonStyle(MusixPressStyle())
                        }
                    }
                }
            }
        }
    }
    private func genreTile(_ category: String, count: Int, hue: Double) -> some View {
        let top: Color = Color(hue: hue, saturation: 0.50, brightness: 0.80)
        let bottom: Color = Color(hue: hue, saturation: 0.65, brightness: 0.45)
        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 8).fill(LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(L(category)).font(.title3.weight(.bold)).foregroundStyle(.white).padding(10)
            }.frame(width: 150, height: 150)
            let caption: String = L("Emisoras") + " · " + L(category)
            let amount: String = String(count) + " " + L("emisoras")
            Text(caption).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Text(amount).font(.caption).foregroundStyle(.secondary)
        }.frame(width: 150, alignment: .leading)
    }
    private func shelf(_ title: String, _ list: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title, stations: list)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { ForEach(list) { station in card(station).frame(width: 150) } }
            }
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if radio.phase != .idle, let onAir = radio.station { liveBanner(onAir) }
                // Escucha música sin parar: dos filas de cuadrados con el arte de cada emisora.
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L("Escucha música sin parar"))
                    // b162 (vídeo de Radio de Apple Music): fila de tarjetas anchas «Escuchar ahora» y debajo la cuadrícula de 3 columnas.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(wideStations) { station in wideTile(station) }
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHGrid(rows: [GridItem(.fixed(108), spacing: 12), GridItem(.fixed(108), spacing: 12)], spacing: 12) {
                            ForEach(tileStations) { station in tile(station) }
                        }
                    }
                }
                // En directo ahora: tarjetas grandes.
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L("En directo ahora"))
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) { ForEach(Array((RadioCatalog.spanish.prefix(3) + RadioCatalog.english.prefix(3)))) { station in largeCard(station) } }
                    }
                }
                if !favorites.isEmpty { shelf(L("Tus favoritas"), favorites) }
                // 4.0.0 beta 4 rehecho (punto 3): podcasts ES/EN por streaming (Jordi Wild y cía.),
                // tarjetas de dos en dos como las secciones dobles del vídeo de referencia.
                if let library = MusicLibrary.shared { PodcastShelf(library: library, accent: accent, openPlayer: open) }
                if !recents.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(L("Escuchadas hace poco"))
                        ForEach(recents) { station in stationRow(station) }
                    }
                }
                // Artistas al mando: aquí es Yax IA, la radio que presenta tus canciones.
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L("Yax IA al mando"))
                    yaxCard
                    if let library = MusicLibrary.shared {
                        NavigationLink { StatsView(stats: ListeningStats.shared, library: library, accent: accent).miniPlayerInset() } label: {
                            Label(L("Lo que Yax aprende de ti"), systemImage: "sparkles").font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                        }.buttonStyle(.plain)
                    }
                }
                shelf(L("Emisoras locales"), RadioCatalog.spanish)
                shelf(L("Emisoras internacionales"), RadioCatalog.english)
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeader(L("Top emisoras"), stations: Array(RadioCatalog.spanish.prefix(6) + RadioCatalog.english.prefix(4)))
                    ForEach(Array((RadioCatalog.spanish.prefix(6) + RadioCatalog.english.prefix(4)).enumerated()), id: \.element.id) { pair in
                        HStack(spacing: 10) {
                            Text("\(pair.offset + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
                            stationRow(pair.element)
                        }
                    }
                }
                genreTilesSection
                // Más para descubrir: géneros con flecha, filas redondeadas como en Apple Music.
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader(L("Más para descubrir")).padding(.bottom, 2)
                    ForEach(Self.categories, id: \.self) { category in
                        let group = allStations.filter { $0.categoryKey == category }
                        if !group.isEmpty {
                            NavigationLink { allStationsScreen(L(category), group) } label: {
                                HStack { Text(L(category)).font(.body); Spacer(); Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary) }
                                    .padding(.horizontal, 14).padding(.vertical, 13)
                                    .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 10))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Text(L("Emisoras en directo por internet. Se escuchan con datos o wifi y no se guardan en tu biblioteca.")).font(.caption).foregroundStyle(.secondary)
                if radio.phase == .failed, !radio.message.isEmpty { Text(radio.message).font(.caption).foregroundStyle(.secondary) }
            }.padding(16)
        }
    }
    // 0.6.3 (rediseño): orden de las categorías del catálogo.
    private static let categories = ["Pop", "Urbano", "Electrónica", "Rock", "Clásicos", "Noticias"]
    // 4.0.0 build 3: «Emisoras por género», fichas de color que abren la lista de ese género.
    private var genreSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Emisoras por género")).font(.musixSerif(.title2, .bold))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(Self.categories, id: \.self) { category in
                        let group = allStations.filter { $0.categoryKey == category }
                        if !group.isEmpty {
                            NavigationLink { genreScreen(category, group) } label: {
                                ZStack(alignment: .bottomLeading) {
                                    RoundedRectangle(cornerRadius: 16)
                                        .fill(LinearGradient(colors: [Color(hue: group[0].hue, saturation: 0.55, brightness: 0.75), Color(hue: group[0].hue, saturation: 0.7, brightness: 0.35)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    Text(L(category)).font(.headline.weight(.bold)).foregroundStyle(.white).padding(12)
                                }.frame(width: 150, height: 96)
                            }.buttonStyle(MusixPressStyle())
                        }
                    }
                }
            }
        }
    }
    private func genreScreen(_ category: String, _ group: [RadioStation]) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) { ForEach(group) { station in card(station) } }.padding(16)
        }.navigationTitle(L(category)).navigationBarTitleDisplayMode(.large)
    }
    // 4.0.0 build 3: «Top emisoras», lista numerada con el logo, el nombre y el botón de reproducir.
    private var topStations: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Top emisoras")).font(.musixSerif(.title2, .bold))
            ForEach(Array((RadioCatalog.spanish.prefix(6) + RadioCatalog.english.prefix(4)).enumerated()), id: \.element.id) { pair in
                let station = pair.element
                Button {
                    Haptics.select()
                    let wasCurrent = radio.station == station && radio.isActive
                    if !wasCurrent { remember(station) }
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { radio.toggle(station) }
                    // b156: la radio ya NO abre el reproductor al tocarla (pedido suyo); suena y se controla desde el minirreproductor.
                } label: {
                    HStack(spacing: 12) {
                        Text("\(pair.offset + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
                        RadioLogo(station: station, size: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(station.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                            Text(L(station.detail)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: isCurrent(station) && radio.phase == .playing ? "waveform" : "play.fill").foregroundStyle(accent)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(MusixPressStyle())
                .contextMenu {
            Button(favorites.contains(station) ? L("Quitar de favoritas") : L("Guardar emisora favorita"), systemImage: "star") { favorite(station) }
            Button { BiblioPins.toggle(BiblioPins.radioPin(station)) } label: { Label(BiblioPins.contains(BiblioPins.radioPin(station)) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: "pin") }
        }
            }
        }
    }
    /// 0.6.3 (rediseño de Radio): banner EN DIRECTO de la emisora que suena, con botón para
    /// pararla (o reintentar si está conectando). El resto de la pantalla no cambia.
    private func liveBanner(_ station: RadioStation) -> some View {
        HStack(spacing: 14) {
            RadioLogo(station: station, size: 64).clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(L("EN DIRECTO")).font(.caption2.weight(.bold)).foregroundStyle(accent)
                Text(station.name).font(.title3.weight(.bold)).foregroundStyle(.primary).lineLimit(1)
                Text(radio.phase == .loading ? L("Conectando…") : L(station.detail)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                Haptics.select()
                radio.toggle(station)
            } label: {
                Image(systemName: radio.phase == .playing ? "stop.fill" : "arrow.clockwise")
                    .font(.title3).foregroundStyle(.white)
                    .frame(width: 46, height: 46).background(accent, in: Circle())
            }.buttonStyle(MusixPressStyle()).accessibilityLabel(L("Parar"))
        }
        .padding(14).background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(accent.opacity(0.5), lineWidth: 1))
    }
    /// b162: «En directo ahora» como en Apple Music: tarjeta cuadrada grande con el logo y un panel translúcido abajo con la emisora y su descripción.
    private func largeCard(_ station: RadioStation) -> some View {
        let current: Bool = isCurrent(station)
        let tint: Color = Color(hue: station.hue, saturation: 0.18, brightness: 0.30)
        let badge: String = (current && radio.phase == .playing) ? "waveform" : "play.fill"
        let live: String = (current && radio.phase == .loading) ? L("Conectando…") : L("EN DIRECTO")
        return Button {
            Haptics.select()
            let wasCurrent = radio.station == station && radio.isActive
            if !wasCurrent { remember(station) }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { radio.toggle(station) }
            // b156: la radio ya NO abre el reproductor al tocarla (pedido suyo); suena y se controla desde el minirreproductor.
        } label: {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 14).fill(tint)
                RadioLogo(station: station, size: 170).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 70)
                VStack(alignment: .leading, spacing: 3) {
                    Text(live).font(.caption2.weight(.bold)).foregroundStyle(accent)
                    Text(station.name).font(.headline.weight(.bold)).foregroundStyle(.primary).lineLimit(1)
                    Text(L(station.detail)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(.ultraThinMaterial)
            }
            .frame(width: 310, height: 310)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .topTrailing) {
                Image(systemName: badge)
                    .font(.headline).foregroundStyle(.white).padding(11).background(.black.opacity(0.45), in: Circle()).padding(10)
            }
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(current ? accent : Color.white.opacity(0.08), lineWidth: current ? 2 : 1))
        }.buttonStyle(MusixPressStyle()).accessibilityLabel(station.name + ", " + L(station.detail))
        .contextMenu {
            Button(favorites.contains(station) ? L("Quitar de favoritas") : L("Guardar emisora favorita"), systemImage: "star") { favorite(station) }
            Button { BiblioPins.toggle(BiblioPins.radioPin(station)) } label: { Label(BiblioPins.contains(BiblioPins.radioPin(station)) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: "pin") }
        }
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
        .accessibilityLabel(L("Yax IA, tus mejores temas presentados con su voz"))
    }
    /// 0.6.1 (pedido suyo: «diseño guarro, dos cosas a la vez»): tarjeta limpia como en la
    /// referencia de Radio — el logotipo ocupa la tarjeta con el botón encima y el nombre y la
    /// descripción debajo, sin degradados ni textos montados sobre el logotipo.
    private func card(_ station: RadioStation) -> some View {
        let current = isCurrent(station)
        return Button {
            Haptics.select()
            let wasCurrent = radio.station == station && radio.isActive
            if !wasCurrent { remember(station) }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { radio.toggle(station) }
            // b156: la radio ya NO abre el reproductor al tocarla (pedido suyo); suena y se controla desde el minirreproductor.
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    RadioLogo(station: station, size: geo.size.width)
                        .overlay(RoundedRectangle(cornerRadius: geo.size.width * 0.2).stroke(current ? accent : Color.clear, lineWidth: 3))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: current && radio.phase == .playing ? "waveform" : (current && radio.phase == .loading ? "ellipsis" : "play.fill"))
                                .font(.headline).foregroundStyle(.white)
                                .symbolEffect(.variableColor.iterative, isActive: current && radio.phase == .playing && !reduceMotion)
                                .frame(width: 34, height: 34).background(.black.opacity(0.45), in: Circle()).padding(8)
                        }
                }
                .aspectRatio(1, contentMode: .fit)
                Text(station.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(L(station.detail)).font(.caption).foregroundStyle(.secondary).lineLimit(2).frame(height: 30, alignment: .top)
            }
        }
        .buttonStyle(MusixPressStyle())
        .accessibilityLabel(station.name + ", " + L(station.detail))
        .contextMenu {
            Button(favorites.contains(station) ? L("Quitar de favoritas") : L("Guardar emisora favorita"), systemImage: "star") { favorite(station) }
            Button { BiblioPins.toggle(BiblioPins.radioPin(station)) } label: { Label(BiblioPins.contains(BiblioPins.radioPin(station)) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: "pin") }
        }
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
    /// b233 (punto 10): último recurso de carátula (p. ej. la del primer vídeo de la playlist).
    var fallbackURL: URL? = nil
    let onPlay: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            if round {
                ArtistAvatar(name: name, url: artworkURL, size: 170, accent: accent)
            } else {
                OnlineCover(url: artworkURL, image: nil, size: 220, accent: accent, fallbackURL: fallbackURL).shadow(color: .black.opacity(0.5), radius: 14, y: 8)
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
            NavigationLink { PublicPlaylistExplorer(library: library, playback: library.online, accent: accent) } label: {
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
    static let seeds: [String: [String]] = [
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
                        OnlineCover(url: track.artworkURL, image: nil, size: 52, accent: accent, fallbackURL: track.ytThumbFallback)
                        VStack(alignment: .leading, spacing: 3) {
                            explicitTitle(track).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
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
        do { try await Task.sleep(nanoseconds: 90_000_000) } catch { return }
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

/// 3.4.11: los chips son una vista propia que observa DIRECTAMENTE el almacén del filtro (antes eran una función que leía
/// model.filter dentro de una fila de List: la fila no se redibujaba al cambiar el filtro y «Todo» seguía marcado).
struct StreamingSearchChips: View {
    @ObservedObject private var store = StreamingFilterStore.shared
    let accent: Color
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(OnlineFilter.allCases, id: \.self) { option in
                    Button { Haptics.select(); store.filter = option } label: {
                        HStack(spacing: 4) {
                            if store.filter == option { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                            Text(option.rawValue).font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(store.filter == option ? Color.black : Color.primary)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(store.filter == option ? accent : Color(white: 0.16), in: Capsule())
                    }.buttonStyle(MusixPressStyle()).accessibilityAddTraits(store.filter == option ? .isSelected : [])
                }
            }.padding(.horizontal, 16)
        }
    }
}
@MainActor private func streamingSearchChips(model: StreamingSearchModel, accent: Color) -> some View {
    StreamingSearchChips(accent: accent)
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
                    ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil)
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
                    OnlineArtistScreen(library: library, playback: library.online, name: artist.name, accent: accent)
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
                                NavigationLink { OnlineArtistScreen(library: library, playback: library.online, name: artist.name, accent: accent) } label: {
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
                                NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: {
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
    enum Mode { case categories, recents }
    @ObservedObject var library: MusicLibrary
    let accent: Color
    var pick: (String) -> Void
    var openPlayer: () -> Void
    /// b144 (Buscar rehecho según el vídeo): sin enfocar = SOLO categorías; enfocado y vacío = SOLO «Búsquedas recientes».
    var mode: Mode = .categories
    var localGenres: [String] = []
    var pickGenre: (String) -> Void = { _ in }
    /// b145: las categorías abren su pantalla por una ruta única del padre (varios NavigationLink en una fila de List se disparan TODOS a la vez).
    var openCategory: (String) -> Void = { _ in }
    var openExplorer: () -> Void = {}
    @State private var appeared = false
    @AppStorage("online.recent") private var recentRaw = ""
    private var recents: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in recentRaw.split(separator: "\n").map({ String($0).trimmingCharacters(in: .whitespaces) }) where !item.isEmpty {
            if seen.insert(item.lowercased()).inserted { out.append(item) }
        }
        return out
    }
    /// Categorías en el orden del vídeo (nombre, símbolo, tono). Cada una abre su página de categoría.
    static let categories: [(name: String, icon: String, hue: Double)] = [
        ("Navidad", "snowflake", 0.99), ("Pop español", "music.mic", 0.90), ("Flamenco", "guitars", 0.45), ("Rock español", "guitars.fill", 0.07),
        ("Música catalana", "music.quarternote.3", 0.07), ("Pop latino", "sparkles", 0.91), ("Urbano latino", "flame.fill", 0.80), ("Conciertos", "person.3.fill", 0.02),
        ("Canta", "music.mic", 0.95), ("Hits", "star.fill", 0.15), ("Reggaeton", "flame", 0.03), ("Pop", "heart.fill", 0.92),
        ("Hip hop", "mic.fill", 0.10), ("Dance", "bolt.fill", 0.38), ("Mezclas de DJ", "dial.max.fill", 0.35), ("Indie", "leaf.fill", 0.30),
        ("Lofi", "moon.stars.fill", 0.60), ("Clásica", "pianokeys", 0.55)]
    private func tile(_ name: String, icon: String, hue: Double) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.72), Color(hue: hue, saturation: 0.6, brightness: 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: icon).font(.system(size: 52)).foregroundStyle(.white.opacity(0.30)).rotationEffect(.degrees(12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 10).padding(.trailing, 12)
            Text(name).font(.system(size: 19, weight: .bold)).foregroundStyle(.white.opacity(0.95)).lineLimit(1).minimumScaleFactor(0.7).padding(14)
        }.frame(maxWidth: .infinity).frame(height: 100).clipShape(RoundedRectangle(cornerRadius: 12))
    }
    /// b146: celda de categoría con aparición escalonada (separada de la vista grande para que el compilador la compruebe rápido).
    private func categoryCell(index: Int, name: String, icon: String, hue: Double) -> some View {
        let delay: Double = Double(min(index, 12)) * 0.03
        let spring: Animation = Animation.spring(response: 0.45, dampingFraction: 0.82).delay(delay)
        let opacity: Double = appeared ? 1 : 0
        let scale: CGFloat = appeared ? 1 : 0.9
        return Button { Haptics.select(); openCategory(name) } label: {
            tile(name, icon: icon, hue: hue)
        }
        .buttonStyle(MusixPressStyle())
        .opacity(opacity)
        .scaleEffect(scale)
        .animation(spring, value: appeared)
    }
    private func artwork(for item: String) -> UIImage? {
        guard let song = library.songs.first(where: { $0.displayTitle.caseInsensitiveCompare(item) == .orderedSame }) else { return nil }
        return library.artwork[song.id]
    }
    var body: some View {
        Group {
            if mode == .recents {
                if !recents.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("Búsquedas recientes").font(.title2.weight(.bold))
                            Spacer()
                            Button("Borrar") { Haptics.tap(); recentRaw = "" }.font(.body).foregroundStyle(accent).buttonStyle(.borderless)
                        }.padding(.bottom, 8)
                        ForEach(Array(recents.prefix(12)), id: \.self) { item in
                            Button { Haptics.select(); pick(item) } label: {
                                HStack(spacing: 12) {
                                    Group {
                                        if let image = artwork(for: item) { Image(uiImage: image).resizable().scaledToFill() }
                                        else { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
                                    }.frame(width: 60, height: 60).background(Color(white: 0.14)).clipShape(RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item).font(.body).foregroundStyle(.primary).lineLimit(1)
                                        Text("Búsqueda reciente").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "ellipsis").foregroundStyle(.secondary)
                                }.padding(.vertical, 10).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .overlay(alignment: .bottom) { Divider().padding(.leading, 72) }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)).listRowSeparator(.hidden).listRowBackground(Color.black)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(Array(Self.categories.enumerated()), id: \.element.name) { index, cat in
                            categoryCell(index: index, name: cat.name, icon: cat.icon, hue: cat.hue)
                        }
                    }
                    if !localGenres.isEmpty {
                        Text("Tus géneros").font(.title3.weight(.bold)).padding(.top, 6)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(localGenres, id: \.self) { genre in
                                let sum = genre.unicodeScalars.reduce(0) { $0 + Int($1.value) }
                                Button { Haptics.select(); pickGenre(genre) } label: {
                                    tile(genre, icon: "music.note", hue: Double(abs(sum) % 100) / 100)
                                }.buttonStyle(MusixPressStyle())
                            }
                        }
                    }
                    Button { Haptics.select(); openExplorer() } label: {
                        Label("Explorar playlists", systemImage: "music.note.list")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(MusixPressStyle())
                }
                .onAppear { appeared = true }
                .onDisappear { appeared = false }
                .transition(.opacity)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 16, trailing: 16)).listRowSeparator(.hidden).listRowBackground(Color.black)
            }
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


/// 4.0.0 build 3: insignia «E» de contenido explícito, junto al título (filas, reproductor, listas online).
/// `known` llega de la fuente (YouTube Music) o de la marca manual de la canción; sin él no se muestra nada.
struct ExplicitBadge: View {
    var title: String = ""
    var artist: String = ""
    var known: Bool? = nil
    var body: some View {
        if known == true {
            Text("E")
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.black.opacity(0.85))
                .frame(width: 15, height: 15)
                .background(Color.white.opacity(0.62), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                .accessibilityLabel(L("Contenido explícito"))
        }
    }
}

/// 4.0.0 build 4: título con la «E» pegada al final, en una sola pieza de texto (vale dentro de cualquier fila o tarjeta).
func explicitTitle(_ title: String, _ explicit: Bool) -> Text {
    explicit ? Text(title) + Text(" ") + Text(Image(systemName: "e.square.fill")).font(.footnote).foregroundColor(.secondary) : Text(title)
}
func explicitTitle(_ song: Song) -> Text { explicitTitle(song.displayTitle, song.isExplicit) }
func explicitTitle(_ track: OnlineTrack) -> Text { explicitTitle(track.title, track.explicit == true) }

// MARK: - b144: componentes estilo Apple Music (Novedades y páginas de categoría de Buscar)

/// Título de sección con chevron, como «Las mejores canciones nuevas >» del vídeo.
struct AMHeader: View {
    let text: String
    var body: some View {
        HStack(spacing: 4) {
            Text(text).font(.title3.weight(.bold))
            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }.padding(.horizontal, 16)
    }
}
struct AMItem: Identifiable {
    enum Target { case album(ArtistAlbum), list(PublicPlaylist) }
    let id: String
    let label: String
    let title: String
    let subtitle: String
    let url: URL?
    let target: Target
}
/// Raíl destacado paginado: etiqueta pequeña, título y artista ENCIMA, imagen grande debajo; la siguiente asoma.
struct AMFeaturedRail: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let items: [AMItem]
    @ViewBuilder private func card(_ item: AMItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.label).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Text(item.title).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            ZStack { OnlineCover(url: item.url, image: nil, size: 460, accent: accent) }
                .containerRelativeFrame(.horizontal) { width, _ in width - 48 }
                .frame(height: 200).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items) { item in
                    switch item.target {
                    case .album(let album):
                        NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: { card(item) }.buttonStyle(MusixPressStyle())
                    case .list(let list):
                        NavigationLink { PublicPlaylistScreen(library: library, playback: library.online, playlist: list, accent: accent) } label: { card(item) }.buttonStyle(MusixPressStyle())
                    }
                }
            }.padding(.horizontal, 16).scrollTargetLayout()
        }.scrollTargetBehavior(.viewAligned)
    }
}
/// Raíl de tarjetas cuadradas con título y autor debajo (Playlists, Nuevo esta semana, Lanzamientos recientes…).
struct AMSquareRail: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let items: [AMItem]
    @ViewBuilder private func card(_ item: AMItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            OnlineCover(url: item.url, image: nil, size: 146, accent: accent).clipShape(RoundedRectangle(cornerRadius: 8))
            Text(item.title).font(.caption).foregroundStyle(.primary).lineLimit(1)
            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.frame(width: 146, alignment: .leading)
    }
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items) { item in
                    switch item.target {
                    case .album(let album):
                        NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: { card(item) }.buttonStyle(MusixPressStyle())
                    case .list(let list):
                        NavigationLink { PublicPlaylistScreen(library: library, playback: library.online, playlist: list, accent: accent) } label: { card(item) }.buttonStyle(MusixPressStyle())
                    }
                }
            }.padding(.horizontal, 16)
        }
    }
}
/// Canciones en BLOQUES DE TRES filas que se deslizan hacia el lado (la siguiente columna asoma), como el vídeo.
struct AMSongColumns: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let tracks: [OnlineTrack]
    let openPlayer: () -> Void
    /// Filas por bloque. El usuario pidió tres.
    var rows = 3
    private var blocks: [[OnlineTrack]] {
        stride(from: 0, to: tracks.count, by: rows).map { Array(tracks[$0..<min($0 + rows, tracks.count)]) }
    }
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    VStack(spacing: 0) {
                        ForEach(block) { track in
                            HStack(spacing: 12) {
                                Button { Haptics.select(); library.startOnline(track, list: tracks); openPlayer() } label: {
                                    HStack(spacing: 12) {
                                        OnlineCover(url: track.artworkURL, image: nil, size: 48, accent: accent, fallbackURL: track.ytThumbFallback).clipShape(RoundedRectangle(cornerRadius: 5))
                                        VStack(alignment: .leading, spacing: 2) {
                                            explicitTitle(track).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                                            Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Menu { StreamingTrackActions(library: library, track: track) } label: {
                                    Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 32, height: 44).contentShape(Rectangle())
                                }
                            }
                            .frame(height: 62)
                            .overlay(alignment: .bottom) { Divider().padding(.leading, 60) }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in width - 56 }
                }
            }.padding(.horizontal, 16).scrollTargetLayout()
        }.scrollTargetBehavior(.viewAligned)
    }
}

/// b144: lanzamientos recientes de verdad. Se rehace cada 3 horas con artistas distintos de los que escuchas.
@MainActor final class NovedadesFeed: ObservableObject {
    static let shared = NovedadesFeed()
    @Published private(set) var releases: [ArtistAlbum] = []
    @Published private(set) var lists: [PublicPlaylist] = []
    /// b234 (remodelación de Inicio): las mismas listas de arriba, pero recordando el género de cada
    /// consulta, para las estanterías por género de Inicio. Máximo 4 consultas como siempre; sin carga extra.
    @Published private(set) var genreLists: [String: [PublicPlaylist]] = [:]
    @Published private(set) var loading = false
    private var loadedBucket = -1
    private var loadedKey = ""
    static func bucket() -> Int { Int(Date().timeIntervalSince1970 / 10800) }
    static func date(_ album: ArtistAlbum) -> Date? { album.releaseDate.flatMap { ISO8601DateFormatter().date(from: $0) } }
    /// Orden estable para el cubo (el hashValue de Swift cambia en cada ejecución).
    private static func seed(_ text: String) -> UInt64 {
        var h: UInt64 = 5381
        for unit in text.utf8 { h = h &* 33 &+ UInt64(unit) }
        return h
    }
    static func rotated(_ names: [String], bucket: Int) -> [String] {
        names.sorted { seed($0 + "|\(bucket)") < seed($1 + "|\(bucket)") }
    }
    /// b234: artistas semilla del catálogo (primero los que más escuchas según tus estadísticas, luego
    /// los de tu biblioteca). Compartido por Inicio y Novedades para que ambos pidan la MISMA carga.
    static func seedArtists(library: MusicLibrary) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        if ListeningStats.enabled {
            for stat in ListeningStats.shared.topArtists(14) where !stat.name.isEmpty && seen.insert(ArtistCredit.key(stat.name)).inserted {
                names.append(stat.name)
            }
        }
        for song in library.songs.reversed() {
            for name in ArtistCredit.names(song.displayArtist) where !name.isEmpty && name != "Archivo local" && seen.insert(ArtistCredit.key(name)).inserted {
                names.append(name)
                if names.count >= 14 { return names }
            }
        }
        return names
    }
    /// b234: géneros más presentes de tu biblioteca (máx. 3), compartido por Inicio y Novedades.
    static func topGenres(library: MusicLibrary) -> [String] {
        var counts: [String: Int] = [:]
        for song in library.songs {
            if let genre = song.genre?.trimmingCharacters(in: .whitespaces), !genre.isEmpty { counts[genre, default: 0] += 1 }
        }
        // b234: desempate por nombre — la misma biblioteca da SIEMPRE la misma lista (Inicio y Novedades
        // piden las estanterías por género con estas claves; un orden al azar en los empates las rompería).
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map { $0.key }
    }
    func refresh(artists: [String], genres: [String]) async {
        let bucket = Self.bucket()
        let key = artists.joined(separator: "|") + "#" + genres.joined(separator: "|")
        if loadedBucket == bucket, loadedKey == key { return }
        loading = true
        defer { loading = false }
        let pool = artists.isEmpty ? ["Bad Bunny", "Karol G", "Rosalía", "Quevedo", "Feid", "Anuel AA", "Ozuna", "Myke Towers"] : artists
        let picked = Array(Self.rotated(pool, bucket: bucket).prefix(10))
        var found: [ArtistAlbum] = []
        await withTaskGroup(of: [ArtistAlbum].self) { group in
            var next = 0
            while next < min(3, picked.count) { let n = picked[next]; next += 1; group.addTask { await PublicAlbumCatalog.recentReleases(n, within: 120) } }
            while let batch = await group.next() {
                found.append(contentsOf: batch)
                if next < picked.count { let n = picked[next]; next += 1; group.addTask { await PublicAlbumCatalog.recentReleases(n, within: 120) } }
            }
        }
        var ids = Set<Int>()
        releases = found.filter { ids.insert($0.id).inserted }.sorted { (Self.date($0) ?? .distantPast) > (Self.date($1) ?? .distantPast) }
        // Listas públicas: consultas distintas en cada cubo (géneros y artistas que escuchas), con carátula.
        let year = Calendar.current.component(.year, from: Date())
        // b234: cada consulta recuerda su género (si tiene) para rellenar genreLists además de lists.
        // MISMAS consultas, MISMO orden de rotación y MISMO tope de 4 que siempre (semilla sobre el
        // texto, como antes): la sección «Listas hechas para ti» de Novedades no cambia ni una lista.
        var queries: [(genre: String?, text: String)] = genres.flatMap { [(genre: String?.some($0), text: "\($0) mix"), (genre: String?.some($0), text: "éxitos \($0) \(year)")] }
        queries += picked.prefix(4).map { (genre: String?.none, text: "\($0) mix") }
        queries = Array(queries.map { (seed: Self.seed($0.text + "|\(bucket)"), item: $0) }.sorted { $0.seed < $1.seed }.prefix(4).map { $0.item })
        var gathered: [PublicPlaylist] = []
        var byGenre: [String: [PublicPlaylist]] = [:]
        for query in queries {
            if let result = try? await OnlineCatalog.shared.publicPlaylists(query.text) {
                let usable = result.filter { $0.artworkURL != nil }.prefix(4).map { $0 }
                gathered.append(contentsOf: usable)
                if let genre = query.genre { byGenre[genre, default: []].append(contentsOf: usable) }
            }
        }
        var listIDs = Set<String>()
        lists = gathered.filter { listIDs.insert($0.id).inserted }
        var cleaned: [String: [PublicPlaylist]] = [:]
        for (genre, genreResults) in byGenre {
            var seen = Set<String>()
            cleaned[genre] = genreResults.filter { seen.insert($0.id).inserted }
        }
        genreLists = cleaned
        loadedBucket = bucket; loadedKey = key
    }
}

/// Novedades (estilo del vídeo de referencia): destacados paginados, secciones con chevron, canciones en bloques de tres.
struct NovedadesScreen: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    @ObservedObject private var catalog = IntegratedStreamingCatalog.shared
    @ObservedObject private var feed = NovedadesFeed.shared
    /// b201 (feedback suyo: «añade las mezclas también en online»): el mismo store de Inicio.
    @ObservedObject private var mixes = OnlineMixStore.shared

    private func item(_ album: ArtistAlbum, label: String? = nil) -> AMItem {
        let kind = album.releaseKind
        let tag = label ?? (kind == "single" ? "NUEVO SENCILLO" : kind == "ep" ? "NUEVO EP" : "NUEVO ÁLBUM")
        return AMItem(id: "a\(album.id)", label: tag, title: album.title, subtitle: album.artist, url: album.artworkURL, target: .album(album))
    }
    private func listItem(_ list: PublicPlaylist, label: String = "PLAYLIST ACTUALIZADA") -> AMItem {
        AMItem(id: "l\(list.id)", label: label, title: list.title, subtitle: list.owner, url: list.artworkURL, target: .list(list))
    }
    private func age(_ album: ArtistAlbum) -> Double {
        guard let date = NovedadesFeed.date(album) else { return .infinity }
        return Date().timeIntervalSince(date) / 86400
    }
    private var featured: [AMItem] {
        // Primero los ÁLBUMES de verdad (no sencillos) recientes, luego listas, intercalados.
        let albums = feed.releases.filter { $0.releaseKind == "album" }.prefix(5).map { item($0) }
        let lists = feed.lists.prefix(4).map { listItem($0) }
        var out: [AMItem] = []
        var ai = 0, li = 0
        while ai < albums.count || li < lists.count {
            if ai < albums.count { out.append(albums[ai]); ai += 1 }
            if li < lists.count { out.append(lists[li]); li += 1 }
        }
        return out
    }
    // b234: la lógica vive en NovedadesFeed (estáticas) para que Inicio pida la misma carga.
    private func artistNames() -> [String] { NovedadesFeed.seedArtists(library: library) }
    private func topGenres() -> [String] { NovedadesFeed.topGenres(library: library) }
    var body: some View {
        let thisWeek = feed.releases.filter { age($0) <= 21 }
        let recent = feed.releases.filter { age($0) <= 120 }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !featured.isEmpty { AMFeaturedRail(library: library, accent: accent, items: featured) }
                // b201: las mezclas online («Tu mix online» de tus artistas + «Nuevo para ti») viven
                // también aquí, al principio de la parte online de la app.
                if !mixes.cards.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Mezclas para ti")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(mixes.cards) { mix in
                                    Button {
                                        Haptics.select()
                                        if let first = mix.tracks.first { library.startOnline(first, list: mix.tracks) }
                                        openPlayer()
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            OnlineCover(url: mix.artworkURL, image: nil, size: 150, accent: accent)
                                            Text(mix.title).font(.subheadline.weight(.semibold)).lineLimit(1).frame(width: 150, alignment: .leading)
                                            Text(mix.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 150, alignment: .leading)
                                        }
                                    }.buttonStyle(MusixPressStyle())
                                }
                            }.padding(.horizontal, 16)
                        }
                    }
                }
                if !catalog.playlists.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Playlists para ti")
                        AMSquareRail(library: library, accent: accent, items: catalog.playlists.map { listItem($0, label: "") })
                    }
                }
                if !catalog.tracks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Las mejores canciones para ti")
                        AMSongColumns(library: library, accent: accent, tracks: Array(catalog.tracks.prefix(12)), openPlayer: openPlayer)
                    }
                }
                if !thisWeek.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Nuevo esta semana")
                        AMSquareRail(library: library, accent: accent, items: thisWeek.map { item($0) })
                    }
                }
                if !feed.lists.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Listas hechas para ti")
                        AMSquareRail(library: library, accent: accent, items: feed.lists.map { listItem($0, label: "") })
                    }
                }
                if catalog.tracks.count > 12 {
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Éxitos del momento")
                        AMSongColumns(library: library, accent: accent, tracks: Array(catalog.tracks.dropFirst(12).prefix(15)), openPlayer: openPlayer)
                    }
                }
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Lanzamientos recientes")
                        AMSquareRail(library: library, accent: accent, items: recent.map { item($0) })
                    }
                }
                HomeStreamingLowerSections(library: library, accent: accent, openPlayer: openPlayer, delete: delete)
                HomeStreamingExplore(library: library, accent: accent, openPlayer: openPlayer)
                if (catalog.loading || feed.loading) && catalog.tracks.isEmpty && feed.releases.isEmpty { HomeLoadingRow() }
                if let error = catalog.failure, catalog.tracks.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16) }
            }.padding(.vertical, 12)
        }
        .background(Color.black)
        .refreshable { await reload() }
        .task(id: library.songsRevision) {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            await reload()
        }
    }
    private func reload() async {
        let names = artistNames()
        let genres = topGenres()
        let bucket = NovedadesFeed.bucket()
        let seeds = Array(NovedadesFeed.rotated(names.isEmpty ? ["Bad Bunny", "Karol G", "Rosalía", "Quevedo", "Feid", "Anuel AA"] : names, bucket: bucket).prefix(6))
        await feed.refresh(artists: names, genres: genres)
        await catalog.load(seeds: seeds)
        mixes.refresh(library: library)
    }
}

/// b234 (remodelación de Inicio): pantalla completa con TODOS los álbumes de una estantería
/// («Novedades para ti», «Más como…», «Les gusta a los fans de…»). Filas con carátula, como las
/// listas de canciones del vídeo de referencia.
struct AlbumListScreen: View {
    @ObservedObject var library: MusicLibrary
    let title: String
    let albums: [ArtistAlbum]
    let accent: Color
    var body: some View {
        List(albums) { album in
            NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: {
                HStack(spacing: 12) {
                    OnlineCover(url: album.artworkURL, image: nil, size: 56, accent: accent).clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }.listRowBackground(Color(white: 0.11))
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.black)
        .navigationTitle(title)
    }
}
/// b236: lista completa de canciones online de una sección de Inicio (chevron «Canciones de… >»,
/// «Descubre a… >», «Canciones nuevas para ti >»). Misma fila de siempre (OnlineRow) con su menú
/// «...»; tocar una fila suena con la lista entera.
struct OnlineSongListScreen: View {
    @ObservedObject var library: MusicLibrary
    let title: String
    let tracks: [OnlineTrack]
    let accent: Color
    var body: some View {
        List(tracks) { track in
            OnlineRow(library: library, playback: library.online, track: track, results: tracks, accent: accent)
                .listRowBackground(Color(white: 0.11))
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.black)
        .navigationTitle(title)
    }
}

/// Página de categoría de Buscar (como «Urbano latino» en el vídeo): destacados, Playlists, canciones en bloques de tres.
struct StreamingCategoryScreen: View {
    @ObservedObject var library: MusicLibrary
    let category: String
    let accent: Color
    let openPlayer: () -> Void
    @State private var lists: [PublicPlaylist] = []
    @State private var tracks: [OnlineTrack] = []
    @State private var loading = true
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !lists.isEmpty {
                    AMFeaturedRail(library: library, accent: accent, items: lists.prefix(5).map {
                        AMItem(id: "f" + $0.id, label: "PLAYLIST", title: $0.title, subtitle: $0.owner, url: $0.artworkURL, target: .list($0))
                    })
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Playlists")
                        AMSquareRail(library: library, accent: accent, items: lists.map {
                            AMItem(id: $0.id, label: "", title: $0.title, subtitle: $0.owner, url: $0.artworkURL, target: .list($0))
                        })
                    }
                }
                if !tracks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        AMHeader(text: "Las mejores canciones")
                        AMSongColumns(library: library, accent: accent, tracks: Array(tracks.prefix(18)), openPlayer: openPlayer)
                    }
                }
                if StreamingGenreScreen.seeds[category] != nil {
                    NavigationLink { StreamingGenreScreen(library: library, genre: category, accent: accent, openPlayer: openPlayer).miniPlayerInset() } label: {
                        Label("Selección de artistas", systemImage: "person.2.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(MusixPressStyle()).padding(.horizontal, 16)
                }
                if loading { HStack { Spacer(); ProgressView(); Spacer() } }
                else if lists.isEmpty && tracks.isEmpty {
                    Text("No se pudo cargar esta categoría ahora.").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
            }.padding(.vertical, 12)
        }
        .background(Color.black).navigationTitle(category).tint(accent)
        .task {
            loading = true
            async let found = try? await OnlineCatalog.shared.publicPlaylists(category)
            async let hits = try? await OnlineCatalog.shared.search(category + " canciones", source: .youtube)
            lists = Array((await found ?? []).prefix(12))
            tracks = (await hits ?? []).filter { !$0.looksLikeVideo }
            loading = false
        }
    }
}

// MARK: - 4.0.0 b199 (BUILD 9): mezclas «Nuevo para ti»
/// Una mezcla de descubrimiento estilo Spotify: un artista RELACIONADO con los que más
/// escuchas que NO está en tu biblioteca, con sus canciones listas para sonar.
struct OnlineMix: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var subtitle: String
    var artworkURL: URL?
    var tracks: [OnlineTrack]
}
/// Construye las mezclas «Nuevo para ti» de Inicio. Los artistas relacionados salen de la API
/// pública de Deezer (misma barra de identidad que la página de artista: la clave del nombre
/// tiene que coincidir) y las canciones de YouTube Music, que es lo que hoy se puede reproducir
/// en streaming. El resultado se guarda 7 días y solo se recarga con wifi; sin red o sin
/// estadísticas la sección simplemente no aparece.
@MainActor
final class OnlineMixStore: ObservableObject {
    /// b201: compartido entre Inicio y Novedades — una sola carga de red y un solo caché.
    static let shared = OnlineMixStore()
    @Published private(set) var cards: [OnlineMix] = []
    private static let cacheKey = "home.onlineMixes.v1"
    private struct CacheBox: Codable { var stamp: Date; var cards: [OnlineMix] }
    private var loading = false
    func refresh(library: MusicLibrary) {
        guard !loading else { return }
        var fresh = false
        if cards.isEmpty, let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let box = try? JSONDecoder().decode(CacheBox.self, from: data), !box.cards.isEmpty {
            cards = box.cards
            fresh = Date().timeIntervalSince(box.stamp) < 7 * 86400
        }
        guard !fresh else { return }
        loading = true
        Task { await self.build(library: library); self.loading = false }
    }
    private func build(library: MusicLibrary) async {
        guard ListeningStats.enabled, LyricsStore.shared.wifi else { return }
        var libraryKeys = Set<String>()
        for song in library.songs { libraryKeys.insert(ArtistCredit.key(ArtistCredit.primary(song.displayArtist))) }
        let favorites = ListeningStats.shared.topArtists(8).map { $0.name }.filter { !ArtistCredit.key($0).isEmpty }
        guard !favorites.isEmpty else { return }
        let session = URLSession.shared
        func json(_ urlString: String) async -> [String: Any]? {
            guard let url = URL(string: urlString),
                  let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? false else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        var mixes: [OnlineMix] = []
        var used = libraryKeys
        // b201 (feedback suyo: «añádelas también en online»): además de los artistas NUEVOS, un
        // mix online de cada uno de tus artistas más escuchados (sus canciones en YouTube Music).
        for name in favorites.prefix(8) {
            if Task.isCancelled { return }
            guard let results = try? await OnlineCatalog.shared.searchSongsAndVideos(name, source: .youtube) else { continue }
            let songs = Array(results.filter { $0.isSong != false }.prefix(25))
            guard songs.count >= 6 else { continue }
            mixes.append(OnlineMix(id: "online-\(ArtistCredit.key(name))", title: name, subtitle: L("Tu mix online"), artworkURL: songs.first?.artworkURL, tracks: songs))
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        for name in favorites {
            if Task.isCancelled { return }
            guard let q = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let found = await json("https://api.deezer.com/search/artist?q=\(q)&limit=4"),
                  let rows = found["data"] as? [[String: Any]] else { continue }
            let wanted = ArtistCredit.key(name)
            guard let match = rows.first(where: { ArtistCredit.key($0["name"] as? String ?? "") == wanted }),
                  let artistID = (match["id"] as? NSNumber)?.intValue else { continue }
            guard let related = await json("https://api.deezer.com/artist/\(artistID)/related?limit=8"),
                  let rel = related["data"] as? [[String: Any]] else { continue }
            var picked = 0
            for entry in rel where picked < 2 {
                if Task.isCancelled { return }
                let relName = entry["name"] as? String ?? ""
                let key = ArtistCredit.key(relName)
                guard !key.isEmpty, used.insert(key).inserted else { continue }
                guard let results = try? await OnlineCatalog.shared.searchSongsAndVideos(relName, source: .youtube) else { continue }
                let songs = Array(results.filter { $0.isSong != false }.prefix(25))
                guard songs.count >= 6 else { continue }
                let art = (entry["picture_medium"] as? String).flatMap(URL.init(string:))
                mixes.append(OnlineMix(id: "nuevo-\(key)", title: relName, subtitle: L("Nuevo para ti"), artworkURL: art, tracks: songs))
                picked += 1
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            if mixes.count >= 40 { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        guard !mixes.isEmpty else { return }
        cards = mixes
        if let data = try? JSONEncoder().encode(CacheBox(stamp: Date(), cards: mixes)) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }
}
