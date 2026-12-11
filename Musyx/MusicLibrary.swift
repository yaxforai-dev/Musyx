import Foundation
import Combine
import AVFoundation
import os
import AudioToolbox
import Network
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import MediaPlayer
#if canImport(Photos)
import Photos
#endif
import ImageIO

// Decode only the thumbnail, not a full-size cover followed by a resize.
enum ArtworkImage {
    static func load(url: URL, maxPixel: Int = 1200) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }
    /// List covers are drawn at 44-64 pt, so keep a small bitmap in memory instead of a 640 px one per song.
    static func shrink(_ image: UIImage?, to side: CGFloat = 420) -> UIImage? {
        guard let image else { return nil }
        let longest = max(image.size.width, image.size.height)
        guard longest > side * 1.2 else { return image }
        let scale = side / longest
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
    /// 3.0.0 Beta 1 (build 61): miniatura con cache persistente en disco. Antes CADA arranque
    /// decodificaba todas las caratulas desde su ilustracion original (pueden ser de 3000 px):
    /// rafaga de CPU en el primer minuto (calor) y publicaciones en main mientras el usuario
    /// entraba en la lista. La miniatura de 420 px se escribe UNA vez por caratula y se reusa
    /// mientras el archivo original no cambie (se compara fecha de modificacion). Si el sistema
    /// purga Caches, se regenera sola. La decodificacion sigue fuera del hilo principal.
    static func cachedLoad(url: URL, thumbs: URL, maxPixel: Int) -> UIImage? {
        let fm = FileManager.default
        let thumb = thumbs.appendingPathComponent(url.lastPathComponent)
        if let sourceDate = try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
           let thumbDate = try? fm.attributesOfItem(atPath: thumb.path)[.modificationDate] as? Date,
           thumbDate >= sourceDate, let image = load(url: thumb, maxPixel: maxPixel) {
            return image
        }
        guard let image = load(url: url, maxPixel: maxPixel) else { return nil }
        try? fm.createDirectory(at: thumbs, withIntermediateDirectories: true)
        if let data = image.jpegData(compressionQuality: 0.85) { try? data.write(to: thumb, options: .atomic) }
        return image
    }
    static func load(data: Data, maxPixel: Int = 1200) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }
    private static func thumbnail(_ source: CGImageSource, maxPixel: Int) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                      kCGImageSourceCreateThumbnailWithTransform: true,
                                      kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct Song: Identifiable, Codable, Equatable {
    let id: UUID
    var filename: String
    var title: String
    var artist: String
    var album: String?
    var seconds: Double?
    var artworkFilename: String?
    var favorite: Bool?
    var onlineTrack: OnlineTrack? = nil
    var downloadedKey: String? = nil
    /// 3.0.0 Alpha 11.8: género y compositor leídos de los metadatos del archivo (pueden faltar).
    var genre: String? = nil
    var composer: String? = nil
    /// 3.0.0 Alpha 11.8: true si el origen era un vídeo (el audio se guarda igual; las canciones
    /// importadas antes de esta versión no llevan marca y no se pueden distinguir a posteriori).
    var isVideo: Bool? = nil
    /// 4.0.0 build 3: marca «E» editable a mano. nil = sigue a la fuente (las online la traen de YouTube Music).
    var explicit: Bool? = nil
    var isExplicit: Bool { explicit ?? onlineTrack?.explicit ?? false }
}
enum ArtistCredit {
    static func key(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_ES"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Credits that look like several artists but are ONE act. Kept whole.
    private static let singleActs = ["AC/DC", "Tyler, The Creator", "Simon & Garfunkel", "Florence + The Machine", "Earth, Wind & Fire", "Salt-N-Pepa", "Mumford & Sons"]
    /// Splits a credit into individual artists: "anuel/jc reyes", "A and B", "A y B", "A & B", "A, B", "A x B", "A feat. B", "A (B)", "A (feat. B)".
    static func names(_ credit: String) -> [String] {
        var text = credit
        var restore: [String: String] = [:]
        for (index, act) in singleActs.enumerated() where text.range(of: act, options: .caseInsensitive) != nil {
            let token = "\u{1}\(index)\u{1}"
            restore[token] = act
            text = text.replacingOccurrences(of: act, with: token, options: .caseInsensitive)
        }
        // Parentheses and brackets only wrap another artist ("A (B)", "A (feat. B)"): they become separators, never part of a name.
        text = text.replacingOccurrences(of: #"[()\[\]{}]"#, with: "|", options: .regularExpression)
        // Separators must be explicit (symbols, or whole words with spaces around them). "Alex" and "Anuel AA" are never split.
        // 3.2.4 (petición suya, «Ozuna y Anuel salen juntos en Buscar»): se añaden el punto medio y
        // los guiones largos CON ESPACIOS, separadores reales en etiquetas de artista; un guion sin
        // espacios o una «y» pegada nunca separan para no romper nombres propios.
        let pattern = #"(?i)(?:\s+(?:feat|ft)\.\s*|\s*[/\\,;&+|·]\s*|\s+[–—]\s+|\s+(?:featuring|feat|ft|with|con|and|y|x|vs\.?|versus)\s+)"#
        text = text.replacingOccurrences(of: pattern, with: "|", options: .regularExpression)
        var seen = Set<String>()
        var values: [String] = []
        for part in text.components(separatedBy: "|") {
            var value = part.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"(?i)^(?:featuring|feat|ft|with|con)\.?\s+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            for (token, act) in restore { value = value.replacingOccurrences(of: token, with: act) }
            guard !value.isEmpty, seen.insert(key(value)).inserted else { continue }
            values.append(value)
        }
        return values.isEmpty ? [credit] : values
    }
    /// 2.6.8: the first artist of a credit ("A, B & C" -> "A"). Albums are filed under it, so an album stays whole even
    /// when its tracks credit different combinations of artists.
    static func primary(_ credit: String) -> String { names(credit).first ?? credit }
}
struct DuplicatePrompt: Identifiable {
    let id = UUID()
    let message: String
    let replace: () -> Void
    let skip: () -> Void
}
extension Song {
    var displayArtist: String {
        let value = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("song, ") { return String(value.dropFirst(6)) }
        return value
    }
    /// 2.6.8: album grouping key (title + first credited artist). Used everywhere an album is grouped or matched,
    /// so a track with many artists never splits its album.
    var albumGroupKey: String { (album ?? "Sin álbum") + " · " + ArtistCredit.primary(displayArtist) }
    var displayTitle: String {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = " (song, " + displayArtist + ")"
        if value.lowercased().hasSuffix(suffix.lowercased()) {
            return String(value.dropLast(suffix.count))
        }
        return value
    }
}
struct EQPreset: Equatable { let name: String; let gains: [Double] }
struct Playlist: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var songIDs: [UUID]
    var artworkFilename: String?
}
struct LibraryIndex: Codable { var songs: [Song]; var playlists: [Playlist] }
enum RepeatMode: String { case off, all, one }

/// 3.2.4 (petición suya, función recuperada de 3.0.0 Alpha 7-9): nivel de reducción de voz
/// compartido con el motor local y el tap de streaming; lo lee el hilo de audio.
final class VocalKaraokeLevel {
    static let shared = VocalKaraokeLevel()
    private init() {}
    // Publicación hilo principal -> hilo de audio SIN BLOQUEAR el render: el hilo de audio prueba
    // el candado con os_unfair_lock_trylock (API pública) y, si está cogido un instante, usa el
    // último valor leído; NUNCA espera. El hilo principal sí toma el candado normal para escribir.
    // La stdlib de Swift no trae atómicos sin paquete externo.
    private var lock = os_unfair_lock()
    private var stored: Float = 0
    /// Escribe el nivel (hilo principal; candado normal, es un instante).
    func setLevel(_ v: Float) {
        os_unfair_lock_lock(&lock)
        stored = 0 // 0.5.13: voice reduction removed in Lab
        os_unfair_lock_unlock(&lock)
    }
    /// Lee el nivel desde un hilo de audio SIN bloquear. Revisión 3.2.4: `cache` pertenece AL
    /// CONSUMIDOR (cada lane y cada tap guarda el suyo y solo lo toca su propio hilo de render);
    /// antes era una variable compartida que escribían varios hilos de audio a la vez (carrera).
    /// Con el candado cogido un instante devuelve el último valor visto por ese consumidor.
    func levelForRender(cache: inout Float) -> Float {
        if os_unfair_lock_trylock(&lock) {
            cache = stored
            os_unfair_lock_unlock(&lock)
        }
        return cache
    }
    /// Lee el nivel desde el hilo principal (UI), con candado normal.
    func currentLevel() -> Float {
        os_unfair_lock_lock(&lock)
        let v = stored
        os_unfair_lock_unlock(&lock)
        return v
    }
    /// true si el dispositivo trae la unidad de aislamiento de sonido de Apple (API pública, iOS 16+).
    static let unitAvailable: Bool = {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                             componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        return AudioComponentFindNext(nil, &desc) != nil
    }()
}

// MARK: - 3.2.4 (3er pase, karaoke): voz PRECOMPUTADA por pista. La separación se hace OFFLINE,
/// fuera del hilo de audio, con la latencia de la unidad cebada y drenada: la voz queda alineada
/// muestra a muestra con la fuente de la PRIMERA a la ÚLTIMA muestra, y la mezcla en tiempo real es
/// una resta por posición SIN ring, sin calentamiento y sin desplazar nunca la línea de tiempo.

/// Artefacto inmutable: la voz aislada de la pista entera (Int16 por canal: memoria acotada).
final class VocalVoiceTrack {
    let rate: Double
    let channels: Int
    let frames: Int
    let data: UnsafeMutablePointer<Int16>
    let byteSize: Int
    /// Firma del contenido que originó el artefacto; la fija la store al publicarlo y los
    /// consumidores la validan contra la versión que ELLOS esperan (5º pase).
    var signature = ""
    init(rate: Double, channels: Int, frames: Int, data: UnsafeMutablePointer<Int16>) {
        self.rate = rate; self.channels = channels; self.frames = frames; self.data = data
        self.byteSize = frames * channels * MemoryLayout<Int16>.size
    }
    /// La store RETIENE cada artefacto (publicado o retirado en gracia) hasta su drenado en colas
    /// de NO-audio, así que la última referencia nunca cae en el hilo de audio y este deinit solo
    /// corre en utility/main. Sin CAS ni locks aquí (6º pase: retención+gracia en vez de pila
    /// "lock-free" sobre variables Swift ordinarias, que era data race formal).
    deinit { data.deallocate() }
    /// Voz [-1,1] en ese frame/canal; fuera de rango, silencio.
    func voice(_ frame: Int, channel: Int) -> Float {
        guard frame >= 0, frame < frames else { return 0 }
        return Float(data[frame * channels + min(channel, channels - 1)]) / 32767
    }
}

enum VocalVoicePhase: Int { case none = 0, preparing, ready, failed, unsupported }

/// Almacén de artefactos por pista: COLA SERIAL (una descarga/render a la vez), presupuesto real
/// (activos + construcción + aparcados), evicción por antigüedad sin tocar claves protegidas y
/// publicación hilo principal -> hilo de audio con trylock + caché por consumidor.
final class VocalVoiceStore: ObservableObject {
    static let shared = VocalVoiceStore()
    private init() {}
    private var lock = os_unfair_lock()
    private var phases: [String: VocalVoicePhase] = [:]
    private var tracks: [String: VocalVoiceTrack] = [:]
    /// Firma del CONTENIDO de cada artefacto: en local "f:tamaño-mtime" del archivo; en streaming
    /// la URL resuelta completa (misma URL = mismo recurso). Si cambia, el artefacto viejo no sirve.
    private var signatures: [String: String] = [:]
    private var order: [String] = []
    private var totalBytes = 0
    private var protectedBy: [String: Set<String>] = [:]
    private struct Job {
        let key: String
        let signature: String
        let work: @Sendable () async -> VocalVoiceTrack?
    }
    private var pending: [Job] = []
    private var runningKey: String?
    private var runningSignature: String?
    private var runningTask: Task<Void, Never>?
    /// 3.4.6: el trabajo en marcha ya está CANCELADO (sigue vivo hasta su siguiente punto de control).
    /// Una petición igual no puede deduplicarse contra él: moriría sin resultado y se perdería.
    private var runningCancelled = false
    /// Estados para el control (se publican en el hilo principal).
    @Published private(set) var uiPhases: [String: VocalVoicePhase] = [:]
    /// 3.4.6: etapa y MOTIVO reales de cada preparación (descarga, separación, fallo), visibles en
    /// el control: un «preparando» sin fin deja de ser mudo y un fallo dice dónde falló.
    @Published private(set) var uiDetail: [String: String] = [:]
    func note(_ key: String, _ text: String) {
        Diagnostics.log("VOZ " + text)
        Task { @MainActor [weak self] in self?.uiDetail[key] = text }
    }
    /// Límite DECLARADO por pista: 64 MB ≈ 6 min a 48 kHz estéreo Int16. Más larga: no soportada.
    static let maxVoiceBytes = 64_000_000
    /// Presupuesto TOTAL: activos + una construcción en curso + aparcados pendientes de liberar.
    static let maxTotalBytes = 128_000_000
    static func key(local songID: UUID) -> String { "l:" + songID.uuidString }
    static func key(stream trackID: String) -> String { "s:" + trackID }

    // MARK: Retiro DETERMINISTA con verificación de propiedad única (7º pase)
    /// Un artefacto desalojado se guarda en una CAJA retenida y SIGUE CONTANDO en el presupuesto.
    /// Se libera SOLO cuando se comprueba, bajo el candado de la store (que impide préstamos
    /// nuevos: voiceForRender lo necesita), que la referencia de la caja es la ÚNICA que queda
    /// (isKnownUniquelyReferenced sobre la var de la caja, sin copiar el track a variables ni
    /// tuplas, que añadirían una referencia temporal y falsearían el chequeo). Si un callback de
    /// render suspendido aún lo retiene, NO se libera ni se descuenta: se mantiene contado y se
    /// reintenta. El deinit (deallocate de decenas de MB) corre siempre fuera del hilo de audio
    /// por CONSTRUCCIÓN (propiedad única demostrada), no por esperanza de duración del callback.
    private final class VocalRetiredBox {
        var track: VocalVoiceTrack?
        init(_ track: VocalVoiceTrack) { self.track = track }
    }
    private var retired: [VocalRetiredBox] = []
    private var drainScheduled = false
    /// Cadencia de reintento del drenado mientras queden retirados retenidos por un consumidor.
    private static let drainRetry: TimeInterval = 0.5
    /// Libera los retirados cuya referencia de la caja es ya la única y descuenta sus bytes (solo
    /// AHORA dejan de contar: reconciliación exactamente una vez, +N al publicar y -N al liberar).
    /// LLAMAR con el candado cogido y SOLO desde hilos que no sean de audio.
    private func drainRetiredLocked() {
        var kept: [VocalRetiredBox] = []
        var freed = 0
        for box in retired {
            if box.track != nil, isKnownUniquelyReferenced(&box.track) {
                freed += box.track?.byteSize ?? 0
                box.track = nil // última referencia: deinit en ESTE hilo (no audio), bajo el candado
            } else {
                kept.append(box) // un consumidor aún lo retiene: sigue contado, se reintenta
            }
        }
        retired = kept
        if freed > 0 { totalBytes -= freed }
        scheduleDrainIfNeededLocked()
    }
    /// Programa el reintento de drenado y RE-BOMBEA la cola al liberar (un trabajo que no cabía
    /// por retirados aún vivos entra cuando estos se liberan de verdad).
    private func scheduleDrainIfNeededLocked() {
        guard !retired.isEmpty, !drainScheduled else { return }
        drainScheduled = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + VocalVoiceStore.drainRetry) { [weak self] in
            guard let self else { return }
            os_unfair_lock_lock(&self.lock)
            self.drainScheduled = false
            self.drainRetiredLocked()
            self.pumpLocked()
            os_unfair_lock_unlock(&self.lock)
        }
    }

    private func setPhase(_ key: String, _ phase: VocalVoicePhase) {
        phases[key] = phase
        let snapshot = phases
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.uiPhases = snapshot
            // Drena también en reposo (cada cambio de fase), sin esperar a la próxima preparación.
            os_unfair_lock_lock(&self.lock)
            self.drainRetiredLocked()
            os_unfair_lock_unlock(&self.lock)
        }
    }
    /// Estado para la UI (hilo principal; candado normal, un instante).
    func phase(_ key: String) -> VocalVoicePhase {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        return phases[key] ?? .none
    }
    /// Lectura para el hilo de audio SIN bloquear y SIN copia cacheada: si el candado está cogido
    /// ese instante, PASO DIRECTO en este buffer; nunca se usa una copia vieja de otra posición o
    /// sesión. 6º pase: el consumidor pasa la firma que ÉL espera (la URL con la que se montó el
    /// tap, o tamaño+mtime que el lane leyó al publicar el ancla): si el contenido cambió, el
    /// artefacto viejo no se usa aunque siga un momento bajo la misma clave.
    func voiceForRender(_ key: String, expected signature: String) -> VocalVoiceTrack? {
        guard os_unfair_lock_trylock(&lock) else { return nil }
        defer { os_unfair_lock_unlock(&lock) }
        guard let track = tracks[key], track.signature == signature, signatures[key] == signature else { return nil }
        return track
    }
    /// Firma del contenido de un archivo local: tamaño + fecha de modificación. APROXIMACIÓN
    /// declarada (no es un hash): renombrar conserva, sustituir el archivo la cambia.
    static func localSignature(url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "f:\(size)-\(mtime)"
    }

    private func protectedUnionLocked() -> Set<String> {
        protectedBy.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    }
    /// LLAMAR con el candado cogido. El artefacto pasa a `retired` RETENIDO (sigue contando en el
    /// presupuesto) y se libera en el drenado tras la gracia: nunca cae su última referencia en el
    /// hilo de audio.
    private func evictKeyLocked(_ key: String) {
        if let track = tracks[key] {
            retired.append(VocalRetiredBox(track)) // retenido y contado hasta propiedad única
        }
        tracks[key] = nil
        signatures[key] = nil
        order.removeAll { $0 == key }
        if phases[key] == .ready { setPhase(key, .none) }
        scheduleDrainIfNeededLocked()
    }
    private func evictIfNeededLocked() {
        drainRetiredLocked()
        let union = protectedUnionLocked()
        while totalBytes > VocalVoiceStore.maxTotalBytes, let victim = order.first(where: { !union.contains($0) }) {
            evictKeyLocked(victim)
        }
    }

    /// Pistas en uso por cada dueño ("local" para las lanes, "stream" para el tap): la evicción no
    /// las toca y las preparaciones que dejan de estar protegidas (cambio de pista) se cancelan.
    func setProtected(_ keys: Set<String>, owner: String) {
        os_unfair_lock_lock(&lock)
        protectedBy[owner] = keys
        let union = protectedUnionLocked()
        pending.removeAll { job in
            let stale = !union.contains(job.key)
            if stale { setPhase(job.key, .none) }
            return stale
        }
        if let running = runningKey, !union.contains(running) { runningTask?.cancel(); runningCancelled = true }
        evictIfNeededLocked()
        drainRetiredLocked()
        os_unfair_lock_unlock(&lock)
    }

    /// 3.4.4: variante para el arrastre del control (decenas de llamadas por segundo en el hilo
    /// principal): si la pista ya está preparándose o lista NO toca el disco; la firma (stat del
    /// archivo) solo se calcula cuando de verdad hay que encolar.
    func ensureLocalIfIdle(songID: UUID, url: URL) {
        let key = VocalVoiceStore.key(local: songID)
        os_unfair_lock_lock(&lock)
        let busy = phases[key] == .preparing || phases[key] == .ready
        os_unfair_lock_unlock(&lock)
        if busy { return }
        ensureLocal(songID: songID, url: url)
    }
    func ensureLocal(songID: UUID, url: URL) {
        // Firma del contenido (aproximación declarada tamaño+mtime). Si el archivo cambia bajo el
        // mismo songID (sustitución/reimportación), el artefacto viejo no sirve y se repite.
        let key = VocalVoiceStore.key(local: songID)
        let say: @Sendable (String) -> Void = { text in VocalVoiceStore.shared.note(key, text) }
        enqueue(key: key, signature: VocalVoiceStore.localSignature(url: url)) {
            await VocalOfflineRenderer.renderLocalFile(url: url, progress: say)
        }
    }
    /// Streaming: se descarga el MISMO recurso resuelto a un temporal privado, se comprueba estado
    /// HTTP, completitud y tamaño, y se renderiza LOCALMENTE (AVAssetReader/AVAudioFile sobre URL
    /// remota o range-loader NO tienen garantía de lectura).
    /// 3.4.3 (reporte suyo: tarda siempre): la firma ya NO es la URL firmada, que CAMBIA en cada
    /// resolución y obligaba a repetir descarga+render en cada reproducción de la misma canción.
    /// La firma es la IDENTIDAD DEL RECURSO validada con lo que declara la propia URL de
    /// googlevideo: pista + itag (formato) + clen (bytes declarados). Misma canción con otra URL
    /// firmada del MISMO recurso = acierto de caché (listo al instante si sigue en memoria);
    /// mismo título con OTRO encode (itag/clen distintos) = firma distinta y se reprepara, así
    /// nunca se aplica la voz de un recurso a otro. Si la URL no declara itag/clen (otras
    /// fuentes), se conserva la URL completa como firma (comportamiento anterior).
    static func streamSignature(trackID: String, url: URL) -> String {
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            let itag = items.first(where: { $0.name == "itag" })?.value
            let clen = items.first(where: { $0.name == "clen" })?.value
            if let itag, let clen { return trackID + "|itag=" + itag + "|clen=" + clen }
        }
        return url.absoluteString
    }
    func ensureStream(trackID: String, url: URL) {
        let key = VocalVoiceStore.key(stream: trackID)
        let say: @Sendable (String) -> Void = { text in VocalVoiceStore.shared.note(key, text) }
        enqueue(key: key, signature: VocalVoiceStore.streamSignature(trackID: trackID, url: url)) {
            var downloaded = await VocalStreamDownloader.downloadRanged(url: url, progress: say)
            if downloaded == nil, !Task.isCancelled {
                say("Descarga por tramos fallida, probando descarga completa…")
                downloaded = await VocalStreamDownloader.download(url: url)
            }
            guard let tmp = downloaded else { if !Task.isCancelled { say("No se pudo descargar la canción para separar la voz.") }; return nil }
            // 3.4.7: el temporal no tenía extensión; los lectores del sistema se apoyan en ella. Los streams
            // elegidos son siempre audio/mp4 (m4a), así que se renombra con .m4a.
            let named = tmp.appendingPathExtension("m4a")
            let readable = ((try? FileManager.default.moveItem(at: tmp, to: named)) != nil) ? named : tmp
            defer { VocalStreamDownloader.cleanup(readable) }
            if Task.isCancelled { return nil }
            return await VocalOfflineRenderer.renderLocalFile(url: readable, progress: say)
        }
    }
    /// Cancela la preparación de una pista (cambio de canción, cierre).
    func cancel(_ key: String) {
        os_unfair_lock_lock(&lock)
        pending.removeAll { $0.key == key }
        let wasRunning = runningKey == key
        let task = runningTask
        os_unfair_lock_unlock(&lock)
        if wasRunning { task?.cancel(); os_unfair_lock_lock(&lock); if runningKey == key { runningCancelled = true }; os_unfair_lock_unlock(&lock) }
    }

    /// Cola SERIAL: una sola preparación a la vez; dedupe por clave+firma; presupuesto comprobado
    /// ANTES de reservar; cancelación real por bloque dentro del render.
    private func enqueue(key: String, signature: String, work: @escaping @Sendable () async -> VocalVoiceTrack?) {
        os_unfair_lock_lock(&lock)
        if signatures[key] == signature, let phase = phases[key], phase == .preparing || phase == .ready {
            os_unfair_lock_unlock(&lock); return // mismo contenido ya listo o en marcha
        }
        if signatures[key] != nil, signatures[key] != signature { evictKeyLocked(key) } // contenido cambió
        // 5º pase: una firma DISTINTA para la misma clave sustituye lo anterior: petición pendiente
        // vieja fuera, preparación en curso cancelada (el completion re-bombea y entra la nueva).
        if let idx = pending.firstIndex(where: { $0.key == key }) {
            if pending[idx].signature == signature { os_unfair_lock_unlock(&lock); return }
            pending.remove(at: idx)
        }
        if runningKey == key {
            // 3.4.6: solo se deduplica contra un trabajo VIVO; si ya está cancelado (p. ej. el cambio de
            // pista/reintento del mismo tema llama setProtected([]) y luego la protege otra vez), la
            // petición nueva se encola y entra al terminar el cancelado. Antes se descartaba y la fase
            // acababa en .none sin trabajo: la ruedita eterna.
            if runningSignature == signature && !runningCancelled { os_unfair_lock_unlock(&lock); return }
            runningTask?.cancel(); runningCancelled = true
        }
        pending.append(Job(key: key, signature: signature, work: work))
        // 3.4.6: una petición en cola YA es «preparando» (antes quedaba en .none y la UI no podía
        // distinguir «en cola» de «nunca se pidió»).
        setPhase(key, .preparing)
        note(key, runningKey == nil ? "Preparando…" : "En cola…")
        pumpLocked()
        os_unfair_lock_unlock(&lock)
    }
    /// LLAMAR con el candado cogido.
    private func pumpLocked() {
        guard runningKey == nil, let job = pending.first else { return }
        // Presupuesto ANTES de reservar: VIVOS reales (activos + retirados en gracia aún sin
        // liberar: totalBytes solo baja al liberar de verdad) + peor construcción posible.
        drainRetiredLocked()
        let union = protectedUnionLocked()
        while totalBytes + VocalVoiceStore.maxVoiceBytes > VocalVoiceStore.maxTotalBytes,
              let victim = order.first(where: { !union.contains($0) }) {
            evictKeyLocked(victim)
        }
        guard totalBytes + VocalVoiceStore.maxVoiceBytes <= VocalVoiceStore.maxTotalBytes else {
            if !retired.isEmpty {
                // Hay retirados en gracia: el drenado programado libera y RE-BOMBEA; el trabajo
                // se queda en espera unos segundos en vez de fallar por memoria transitoria.
                scheduleDrainIfNeededLocked()
                return
            }
            pending.removeFirst()
            setPhase(job.key, .failed) // sin memoria declarada: fallo abierto y dicho
            pumpLocked()
            return
        }
        pending.removeFirst()
        runningKey = job.key
        runningSignature = job.signature
        runningCancelled = false
        setPhase(job.key, .preparing)
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            var track = await job.work()
            guard let self else { return }
            os_unfair_lock_lock(&self.lock)
            self.runningKey = nil
            self.runningSignature = nil
            self.runningTask = nil
            self.runningCancelled = false
            if Task.isCancelled {
                // 6º pase: si la cancelación llegó con la construcción ya terminada, su memoria
                // (nunca contada) se libera AQUÍ, ANTES de bombear el siguiente trabajo: el
                // presupuesto cubre también el transitorio.
                track = nil
                // Si ya hay una petición nueva en cola para esta clave, la fase sigue «preparando».
                self.setPhase(job.key, self.pending.contains(where: { $0.key == job.key }) ? .preparing : .none)
            } else if let track {
                track.signature = job.signature // versión que validan los consumidores
                self.tracks[job.key] = track
                self.signatures[job.key] = job.signature
                self.order.append(job.key)
                self.totalBytes += track.byteSize
                self.setPhase(job.key, .ready)
                self.note(job.key, "")
                self.evictIfNeededLocked()
            } else {
                self.setPhase(job.key, .failed)
            }
            self.pumpLocked()
            os_unfair_lock_unlock(&self.lock)
        }
        runningTask = task
    }
}

/// Descarga COMPLETA del recurso resuelto a un temporal privado para el precompute de streaming.
/// 5º pase: el tope se aplica DURANTE la transferencia (delegate didWriteData cancela al superarlo,
/// no tras descargar entero) y antes de empezar se exige espacio libre para el peor caso.
enum VocalStreamDownloader {
    /// Tope de disco de la descarga: la duración real no se conoce hasta tener el archivo.
    static let maxDownloadBytes: Int64 = 150_000_000
    private final class Delegate: NSObject, URLSessionDownloadDelegate {
        /// 6º pase: registro/resultado/cancelación bajo UN candado. Si finish llega ANTES de que
        /// la operación registre su continuación (cancel-before-register), el resultado se
        /// almacena y se entrega al registrar: la continuación se reanuda EXACTAMENTE una vez.
        private var stateLock = os_unfair_lock()
        private var continuation: CheckedContinuation<URL?, Never>?
        private var result: URL??
        private var writtenTotal: Int64 = 0
        /// Bytes confirmados hasta ahora (lo lee el vigilante de inactividad; un instante bajo candado).
        func progressSnapshot() -> Int64 {
            os_unfair_lock_lock(&stateLock); defer { os_unfair_lock_unlock(&stateLock) }
            return writtenTotal
        }
        var freeAtStart: Int64 = Int64.max
        /// Margen que nunca se toca: la descarga se cancela antes de dejar el disco con menos.
        static let minFreeMargin: Int64 = 200_000_000
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("musix-voice-" + UUID().uuidString)
        func register(_ cont: CheckedContinuation<URL?, Never>) {
            os_unfair_lock_lock(&stateLock)
            if let r = result {
                os_unfair_lock_unlock(&stateLock)
                cont.resume(returning: r)
                return
            }
            continuation = cont
            os_unfair_lock_unlock(&stateLock)
        }
        func finish(_ url: URL?) {
            os_unfair_lock_lock(&stateLock)
            if let cont = continuation {
                continuation = nil
                os_unfair_lock_unlock(&stateLock)
                cont.resume(returning: url)
                return
            }
            if result == nil { result = url } // una sola finalización
            os_unfair_lock_unlock(&stateLock)
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            os_unfair_lock_lock(&stateLock); writtenTotal = totalBytesWritten; os_unfair_lock_unlock(&stateLock)
            // Límite EN VIVO: tamaño acumulado o el declarado por el servidor; cancela al instante
            // (el parcial lo limpia la propia URLSession; no llega a didFinishDownloadingTo).
            if totalBytesWritten > VocalStreamDownloader.maxDownloadBytes ||
               (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > VocalStreamDownloader.maxDownloadBytes) ||
               totalBytesWritten > freeAtStart - Delegate.minFreeMargin { // no comerse el margen del disco
                downloadTask.cancel()
            }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            // Limpieza también si la cancelación llega justo tras completar: el temporal movido lo
            // retira el defer del llamador al ver Task.isCancelled; aquí solo rutas de fallo.
            func discard() { try? FileManager.default.removeItem(at: location); finish(nil) }
            guard let http = downloadTask.response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return discard() }
            let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard size >= 0, size <= VocalStreamDownloader.maxDownloadBytes else { return discard() }
            let expected = downloadTask.response?.expectedContentLength ?? -1
            if expected > 0, size != expected { return discard() } // completitud
            do { try FileManager.default.moveItem(at: location, to: tmp) } catch { return discard() }
            finish(tmp)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if error != nil { finish(nil) } // cancelación por tope o por la tarea: fallo abierto
        }
    }
    /// 3.4.4 (reporte suyo: «se tira cargando demasiado» y luego no deja subir la voz). CAUSA probable
    /// (sin poder probarlo en dispositivo): la descarga de la preparación pedía el recurso de
    /// googlevideo ENTERO de un golpe y con el agente por defecto, mientras que el reproductor lo
    /// pide por TRAMOS con rango y el agente de la app de YouTube (OnlineRangeLoader). Pedido así,
    /// el servidor lo limita o lo rechaza y la preparación acababa en fallo o en espera larga. Ahora
    /// se descarga por tramos de 1 MB con las mismas cabeceras y validación 206/Content-Range que el
    /// reproductor. Si el servidor no acepta rangos, se usa el camino anterior.
    static func downloadRanged(url: URL, progress: (@Sendable (String) -> Void)? = nil) async -> URL? {
        var free: Int64 = Int64.max
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSTemporaryDirectory()),
           let f = attrs[.systemFreeSize] as? Int64 {
            free = f
            if free < maxDownloadBytes + Delegate.minFreeMargin { progress?("Poco espacio libre para preparar la voz."); return nil }
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 60
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("musix-voice-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: tmp) else { return nil }
        func fail() -> URL? {
            try? handle.close()
            try? FileManager.default.removeItem(at: tmp)
            return nil
        }
        var offset: Int64 = 0
        var total: Int64 = -1
        let step: Int64 = 1_048_576
        let deadline = Date().addingTimeInterval(240)
        while total < 0 || offset < total {
            if Task.isCancelled || Date() > deadline { return fail() }
            var request = URLRequest(url: url)
            request.setValue("bytes=\(offset)-\(offset + step - 1)", forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            request.setValue("com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)", forHTTPHeaderField: "User-Agent")
            var got: (Data, HTTPURLResponse)?
            var lastStatus = 0
            for _ in 0..<3 {
                if Task.isCancelled { return fail() }
                if let result = try? await session.data(for: request), let http = result.1 as? HTTPURLResponse {
                    lastStatus = http.statusCode
                    if http.statusCode == 206 { got = (result.0, http); break }
                }
            }
            guard let piece = got else { progress?("El servidor no dio la descarga por tramos (HTTP \(lastStatus))."); return fail() }
            let range = piece.1.value(forHTTPHeaderField: "Content-Range") ?? ""
            let fields = range.replacingOccurrences(of: "bytes ", with: "").split(separator: "/")
            let bounds = fields.first?.split(separator: "-") ?? []
            guard fields.count == 2, bounds.count == 2,
                  let receivedStart = Int64(bounds[0]), receivedStart == offset,
                  let receivedEnd = Int64(bounds[1]), let size = Int64(fields[1]), size > 0,
                  !piece.0.isEmpty, Int64(piece.0.count) == receivedEnd - receivedStart + 1 else { return fail() }
            if total < 0 {
                total = size
                if size > maxDownloadBytes || size > free - Delegate.minFreeMargin { return fail() }
            }
            do { try handle.write(contentsOf: piece.0) } catch { return fail() }
            offset = receivedEnd + 1
            progress?("Descargando \(offset / 1_048_576) de \(max(1, total / 1_048_576)) MB…")
        }
        try? handle.close()
        return tmp
    }
    static func download(url: URL) async -> URL? {
        // Espacio libre ANTES de empezar, validando el PEOR CASO declarado (tope + margen): si no
        // cabe, no se empieza (fallo abierto y dicho). Límite operativo honesto: otra actividad
        // del sistema puede consumir espacio en paralelo; por eso también se cancela en vivo.
        var free: Int64 = Int64.max
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSTemporaryDirectory()),
           let f = attrs[.systemFreeSize] as? Int64 {
            free = f
            if free < maxDownloadBytes + Delegate.minFreeMargin { return nil }
        }
        let delegate = Delegate()
        delegate.freeAtStart = free
        // 3.4.3 (reporte suyo: «se tira cargando todo el rato»). CAUSA: la sesión efímera por defecto
        // admite una transferencia COLGADA durante días (timeoutIntervalForResource de fábrica =
        // 7 días) y la preparación es una COLA SERIAL: una descarga atascada dejaba el trabajo en
        // curso para siempre, bloqueaba las siguientes y el control se quedaba «preparando» sin
        // fin. Ahora la transferencia tiene tope total acotado y un vigilante la cancela si pasa
        // 30 s sin llegar ni un byte: el atasco acaba en FALLO DECLARADO (el control avisa y la
        // canción sigue intacta) en vez de colgarlo todo.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 240
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        let watchdog = Task { [weak task] in
            var last: Int64 = -1
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if Task.isCancelled { return }
                let now = delegate.progressSnapshot()
                if now == last { task?.cancel(); return } // medio minuto sin bytes: atasco real
                last = now
            }
        }
        defer { watchdog.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                delegate.register(cont)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
    static func cleanup(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}

/// Alimentación del callback de entrada de la unidad offline: un chunk en curso y su cursor; cuando
/// la fuente se acaba, entrega CEROS (drenado de la latencia).
private final class VocalFeed {
    var list: UnsafeMutablePointer<AudioBufferList>?
    var frames = 0
    var offset = 0
}

private func musixVocalFeedInputProc(_ refCon: UnsafeMutableRawPointer,
                                     _ actionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                                     _ timestamp: UnsafePointer<AudioTimeStamp>,
                                     _ busNumber: UInt32,
                                     _ frames: UInt32,
                                     _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    // AURenderCallback declara refCon NO opcional en este SDK (captura de Xcode del usuario):
    // distinto del clientInfo del MTAudioProcessingTap, que sí llega opcional.
    let feed = Unmanaged<VocalFeed>.fromOpaque(refCon).takeUnretainedValue()
    guard let data else { return kAudioUnitErr_NoConnection }
    let dst = UnsafeMutableAudioBufferListPointer(data)
    // 3.2.4 (4º pase): busNumber es el BUS de la unidad (0), NO el canal. Cada buffer de la lista
    // es UN canal y se alimenta del canal CORRESPONDIENTE de la fuente (antes todos recibían el
    // canal 0: la voz estéreo era el izquierdo duplicado). Se rellenan con ceros EXACTAMENTE los
    // frames pedidos (drenado incluido) y si la unidad no da buffer se devuelve error claro.
    let wanted = Int(frames) * MemoryLayout<Float>.size
    for index in 0..<dst.count {
        guard let p = dst[index].mData else { return kAudioUnitErr_InvalidParameter }
        let n = min(wanted, Int(dst[index].mDataByteSize))
        memset(p, 0, n)
        guard let list = feed.list, feed.offset < feed.frames else { continue }
        let src = UnsafeMutableAudioBufferListPointer(list)
        guard index < src.count, let s = src[index].mData else { continue }
        let available = (feed.frames - feed.offset) * MemoryLayout<Float>.size
        memcpy(p, s.advanced(by: feed.offset * MemoryLayout<Float>.size), min(n, available))
    }
    feed.offset += Int(frames)
    return noErr
}

/// Render OFFLINE de la voz de una pista completa con la unidad AUSoundIsolation de Apple (API
/// pública): se ceba y drena la latencia declarada y la salida queda alineada con la fuente.
enum VocalOfflineRenderer {
    /// Configuración ESTRICTA de la unidad (misma validación que el antiguo núcleo, 3.2.4 2º pase):
    /// voz estándar (1) en iOS 16-17, alta calidad (0) solo desde iOS 18, con retorno comprobado y
    /// relectura; si la unidad no acepta exactamente eso, no hay efecto (fallo abierto).
    private static func makeUnit(format: AVAudioFormat, maxFrames: AVAudioFrameCount, feed: VocalFeed, why: inout String) -> AudioUnit? {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                             componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else { why = "Este dispositivo no tiene la unidad de aislamiento de voz."; return nil }
        var unit: AudioUnit?
        guard AudioComponentInstanceNew(component, &unit) == noErr, let unit else { why = "No se pudo crear la unidad de aislamiento de voz."; return nil }
        var streamFormat = format.streamDescription.pointee
        var frames = maxFrames
        var callback = AURenderCallbackStruct(inputProc: musixVocalFeedInputProc,
                                              inputProcRefCon: Unmanaged.passUnretained(feed).toOpaque())
        let configured = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &streamFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr
            && AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &streamFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr
            && AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames, UInt32(MemoryLayout<UInt32>.size)) == noErr
            && AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr
        var isolateValue = AudioUnitParameterValue(1) // iOS 16-17: voz estándar
        if #available(iOS 18.0, *) { isolateValue = 0 } // iOS 18+: alta calidad
        let setOK = AudioUnitSetParameter(unit, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, isolateValue, 0) == noErr
            && AudioUnitSetParameter(unit, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0, 100, 0) == noErr
        var isolateRead = AudioUnitParameterValue(-1)
        var wetRead = AudioUnitParameterValue(-1)
        let paramsOK = setOK
            && AudioUnitGetParameter(unit, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, &isolateRead) == noErr && isolateRead == isolateValue
            && AudioUnitGetParameter(unit, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0, &wetRead) == noErr && wetRead == 100
        let initStatus: OSStatus = (configured && paramsOK) ? AudioUnitInitialize(unit) : -1
        guard configured, paramsOK, initStatus == noErr else {
            why = !configured ? "La unidad rechazó el formato de audio." : (!paramsOK ? "La unidad rechazó los parámetros de voz." : "La unidad no arrancó (código \(initStatus)).")
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            return nil
        }
        return unit
    }

    /// Formato estricto de trabajo: PCM Float32 PLANAR (processingFormat de lectura ya lo es).
    private static func valid(_ format: AVAudioFormat) -> Bool {
        let f = format.streamDescription.pointee
        return f.mFormatID == kAudioFormatLinearPCM
            && (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && (f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
            && f.mBitsPerChannel == 32
            && f.mChannelsPerFrame > 0
            && f.mSampleRate > 0
    }

    /// Núcleo común: lee chunks Float32 planar, renderiza la unidad offline y vuelca la voz
    /// alineada a Int16. `totalFrames` es la longitud real de la pista en ESTE formato.
    private static func render(format: AVAudioFormat, totalFrames: Int, progress: (@Sendable (String) -> Void)? = nil,
                               readChunk: (AVAudioPCMBuffer) throws -> Void) -> VocalVoiceTrack? {
        let channels = Int(format.channelCount)
        guard valid(format), totalFrames > 0 else { progress?("Formato de audio no compatible."); return nil }
        guard totalFrames * channels * MemoryLayout<Int16>.size <= VocalVoiceStore.maxVoiceBytes else { progress?("Canción demasiado larga para separar la voz (máx. unos 6 min)."); return nil }
        let maxFrames: AVAudioFrameCount = 8192
        guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maxFrames) else { return nil }
        let feed = VocalFeed()
        var why = "No se pudo preparar la unidad de voz."
        guard let unit = makeUnit(format: format, maxFrames: maxFrames, feed: feed, why: &why) else { progress?(why); return nil }
        defer { AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit) }
        // Latencia DECLARADA por la unidad en este dispositivo: se ceba y se drena offline.
        var latency = Float64(0)
        var latencySize = UInt32(MemoryLayout<Float64>.size)
        AudioUnitGetProperty(unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &latency, &latencySize)
        let latencyFrames = max(0, Int((latency * format.sampleRate).rounded()))
        let bytes = Int(maxFrames) * MemoryLayout<Float>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<AudioBufferList>.size + max(0, channels - 1) * MemoryLayout<AudioBuffer>.size, alignment: MemoryLayout<AudioBufferList>.alignment)
        let outList = raw.assumingMemoryBound(to: AudioBufferList.self)
        outList.pointee.mNumberBuffers = UInt32(channels)
        let outBuffers = UnsafeMutableAudioBufferListPointer(outList)
        for index in 0..<channels {
            outBuffers[index].mNumberChannels = 1
            outBuffers[index].mDataByteSize = UInt32(bytes)
            outBuffers[index].mData = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
        }
        defer {
            for buffer in outBuffers { buffer.mData?.deallocate() }
            raw.deallocate()
        }
        let voice = UnsafeMutablePointer<Int16>.allocate(capacity: totalFrames * channels)
        var aligned = 0      // frames de voz ya escritos (alineados con la fuente)
        var skipped = 0      // salidas descartadas del cebo de latencia
        var sourceDone = false
        var produced: Float64 = 0
        var lastPercent = -1
        progress?("Separando la voz… 0 %")
        while aligned < totalFrames {
            if Task.isCancelled { voice.deallocate(); return nil } // cancelación a nivel de bloque
            if sourceDone {
                feed.list = nil // ceros: drenado de la cola de la unidad
            } else {
                chunk.frameLength = 0
                do { try readChunk(chunk) } catch { progress?("No se pudo leer el audio."); voice.deallocate(); return nil }
                if chunk.frameLength == 0 {
                    sourceDone = true
                    feed.list = nil
                } else {
                    feed.list = chunk.mutableAudioBufferList
                    feed.frames = Int(chunk.frameLength)
                    feed.offset = 0
                }
            }
            for index in 0..<outBuffers.count { outBuffers[index].mDataByteSize = UInt32(bytes) } // mutación POR ÍNDICE (AudioBuffer es struct)
            var flags = AudioUnitRenderActionFlags(rawValue: 0)
            var stamp = AudioTimeStamp()
            stamp.mSampleTime = produced
            stamp.mFlags = .sampleTimeValid
            let renderStatus = AudioUnitRender(unit, &flags, &stamp, 0, maxFrames, outList)
            guard renderStatus == noErr else {
                progress?("La unidad de voz falló al procesar (código \(renderStatus)).")
                voice.deallocate(); return nil
            }
            produced += Float64(maxFrames)
            let outFrames = Int(outBuffers[0].mDataByteSize) / MemoryLayout<Float>.size
            guard outFrames > 0 else { progress?("La unidad de voz no devolvió audio."); voice.deallocate(); return nil }
            let drop = min(max(0, latencyFrames - skipped), outFrames)
            skipped += drop
            let usable = min(outFrames - drop, totalFrames - aligned)
            for bus in 0..<channels {
                guard let data = outBuffers[bus].mData else { continue }
                let src = data.assumingMemoryBound(to: Float.self)
                for f in 0..<usable {
                    let v = max(-1, min(1, src[drop + f]))
                    voice[(aligned + f) * channels + bus] = Int16((v * 32767).rounded())
                }
            }
            aligned += usable
            let percent = min(99, aligned * 100 / totalFrames)
            if percent != lastPercent { lastPercent = percent; progress?("Separando la voz… \(percent) %") }
        }
        return VocalVoiceTrack(rate: format.sampleRate, channels: channels, frames: totalFrames, data: voice)
    }

    /// Pista LOCAL: el archivo está completo en disco; processingFormat de lectura ya es Float32
    /// planar. Render en hilo de fondo, sin tocar la reproducción.
    static func renderLocalFile(url: URL, progress: (@Sendable (String) -> Void)? = nil) async -> VocalVoiceTrack? {
        // 3.4.7 (su reporte: «no ha podido leer el audio»): la lectura ya no depende de un solo lector.
        // 1) AVAudioFile, pero leyendo solo los fotogramas que quedan (antes se pedía un bloque entero aunque
        //    la fuente estuviera acabando, y el render pide leer más tras el final mientras drena la latencia).
        // 2) Si AVAudioFile no abre el archivo o falla leyendo (p. ej. MP4 fragmentado de YouTube), se
        //    usa AVAssetReader, el mismo lector del sistema que usa AVPlayer.
        if let audio = try? AVAudioFile(forReading: url), audio.length > 0, audio.length <= Int64(Int32.max) {
            var readFailed = false
            let track = render(format: audio.processingFormat, totalFrames: Int(audio.length), progress: progress) { chunk in
                let remaining = audio.length - audio.framePosition
                if remaining <= 0 { chunk.frameLength = 0; return }
                do { try audio.read(into: chunk, frameCount: AVAudioFrameCount(min(Int64(chunk.frameCapacity), remaining))) }
                catch { readFailed = true; throw error }
            }
            if let track { return track }
            if Task.isCancelled || !readFailed { return nil }
            progress?("Lectura directa fallida, probando el lector del sistema…")
        }
        return await renderWithAssetReader(url: url, progress: progress)
    }

    /// Lector alternativo: AVAssetReader decodifica a Float32 con la frecuencia y canales NATIVOS de la pista
    /// (la mezcla exige que la voz tenga la misma frecuencia que la reproducción).
    private static func countDecodedFrames(asset: AVURLAsset, track: AVAssetTrack, rate: Double, channels: Int) async -> Int {
        guard let reader = try? AVAssetReader(asset: asset) else { return 0 }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        guard reader.canAdd(output) else { return 0 }
        reader.add(output)
        guard reader.startReading() else { return 0 }
        defer { reader.cancelReading() }
        var total = 0
        while !Task.isCancelled, let buffer = output.copyNextSampleBuffer() { total += CMSampleBufferGetNumSamples(buffer) }
        return reader.status == .failed ? 0 : total
    }

    private static func renderWithAssetReader(url: URL, progress: (@Sendable (String) -> Void)?) async -> VocalVoiceTrack? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let descriptions = try? await track.load(.formatDescriptions),
              let description = descriptions.first,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              basic.mSampleRate > 0, basic.mChannelsPerFrame > 0 else {
            progress?("No se pudo abrir el audio."); return nil
        }
        let rate = basic.mSampleRate
        let channels = Int(min(2, basic.mChannelsPerFrame))
        // Fotogramas REALES: pasada de solo-decodificación que cuenta lo que el lector entrega de verdad.
        // No se estima por duración declarada (no recorta ni rellena con ceros respecto a lo decodificado).
        let totalFrames = await countDecodedFrames(asset: asset, track: track, rate: rate, channels: channels)
        guard totalFrames > 0, totalFrames <= Int(Int32.max),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false),
              let reader = try? AVAssetReader(asset: asset) else { progress?("No se pudo abrir el audio."); return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { progress?("No se pudo abrir el audio."); return nil }
        reader.add(output)
        guard reader.startReading() else { progress?("No se pudo leer el audio."); return nil }
        defer { reader.cancelReading() } // cancelación del trabajo, fin o fallo: el lector se detiene y libera
        var interleaved: [Float] = []
        var available = 0   // fotogramas en `interleaved`
        var position = 0    // fotogramas ya entregados de `interleaved`
        return render(format: format, totalFrames: totalFrames, progress: progress) { chunk in
            let capacity = Int(chunk.frameCapacity)
            var filled = 0
            while filled < capacity {
                if position >= available {
                    guard let buffer = output.copyNextSampleBuffer() else { break }
                    guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                    let frames = CMBlockBufferGetDataLength(block) / (MemoryLayout<Float>.size * channels)
                    guard frames > 0 else { continue }
                    interleaved = [Float](repeating: 0, count: frames * channels)
                    let copied = interleaved.withUnsafeMutableBytes { raw -> OSStatus in
                        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * channels * MemoryLayout<Float>.size, destination: raw.baseAddress!)
                    }
                    guard copied == kCMBlockBufferNoErr else { throw NSError(domain: "Musix", code: 21, userInfo: nil) }
                    available = frames; position = 0
                    continue
                }
                let take = min(capacity - filled, available - position)
                guard let planes = chunk.floatChannelData else { throw NSError(domain: "Musix", code: 22, userInfo: nil) }
                for channel in 0..<channels {
                    let destination = planes[channel]
                    for index in 0..<take { destination[filled + index] = interleaved[(position + index) * channels + channel] }
                }
                position += take; filled += take
            }
            chunk.frameLength = AVAudioFrameCount(filled)
            if filled == 0, reader.status == .failed { throw reader.error ?? NSError(domain: "Musix", code: 23, userInfo: nil) }
        }
    }
}

/// 3.0.0 Alpha 8/9 (karaoke), REESCRITO en 3.2.4 (4ª arquitectura, orientación del revisor):
/// el DSP es una RESTA de la voz PRECOMPUTADA (VocalVoiceTrack, renderizada offline con
/// AUSoundIsolation cebada y drenada) en la posición exacta de la pista. Sin ring, sin
/// calentamiento, sin crossfades y sin desplazar NUNCA la línea de tiempo. La alineación la da
/// el ancla (par autoconsistente tiempo de motor <-> frame de archivo) que la lane publica
/// DESDE EL HILO PRINCIPAL; el hilo de audio solo lo lee con trylock y usa el timestamp
/// ACTUAL del AU (nunca lastRenderTime/playerTime aquí: sin promesa de real-time safety).
final class VocalKaraokeCore {
    /// Ancla inmutable publicada por la lane. Que lastRenderTime vaya un buffer "atras" no
    /// desalinea: playerTime se pide para ESE MISMO nodeTime, asi que el par es del mismo
    /// instante y el mapping lineal es exacto para cualquier timestamp posterior.
    struct VocalAnchor {
        var valid = false
        var key = ""
        var signature = ""           // firma de contenido que el lane espera (6º pase)
        var fileFrame0: Double = 0   // frame de ARCHIVO en el instante engineFrame0
        var engineFrame0: Double = 0 // mSampleTime del motor en ese mismo instante
        var ratio: Double = 1        // frames de archivo por frame del timestamp del AU
    }
    private var anchorLock = os_unfair_lock()
    private var anchorStored = VocalAnchor()
    private var cachedLevel: Float = 0
    private var cachedSampleRate: Double = 0
    private var prepared = false

    /// Hilo principal: publica el ancla (candado normal, un instante).
    func setAnchor(_ anchor: VocalAnchor) {
        os_unfair_lock_lock(&anchorLock)
        anchorStored = anchor
        os_unfair_lock_unlock(&anchorLock)
    }
    /// Seek/cambio/parada: el ancla anterior ya no describe la línea de tiempo. Sin ancla el
    /// render hace paso directo (nunca resta voz en una posición dudosa).
    func noteDiscontinuity() {
        os_unfair_lock_lock(&anchorLock)
        anchorStored.valid = false
        os_unfair_lock_unlock(&anchorLock)
    }

    func prepare(format: AudioStreamBasicDescription, maxFrames: AVAudioFrameCount) {
        // Solo PCM Float32 planar (un canal por buffer); otra cosa: paso directo permanente.
        guard format.mFormatID == kAudioFormatLinearPCM,
              (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
              (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0,
              format.mBitsPerChannel == 32, format.mSampleRate > 0 else { prepared = false; return }
        cachedSampleRate = format.mSampleRate
        prepared = true
    }
    func teardown() { prepared = false }

    /// Mezcla `track` desde `startFrame` sobre la entrada ya copiada en outputData. Lo usan la
    /// ruta local (process) y el tap de streaming (startFrame desde timeRange.start). Sin
    /// asignaciones: bucle de Float puro; la voz fuera de rango devuelve 0 (original intacta).
    func mix(_ outputData: UnsafeMutablePointer<AudioBufferList>, frameCount: AVAudioFrameCount,
             startFrame: Int, level: Float, track: VocalVoiceTrack) {
        guard prepared, abs(track.rate - cachedSampleRate) < 0.5 else { return }
        let out = UnsafeMutableAudioBufferListPointer(outputData)
        for bus in 0..<min(out.count, track.channels) {
            let buffer = out[bus]
            guard buffer.mNumberChannels == 1, let d = buffer.mData,
                  Int(buffer.mDataByteSize) % MemoryLayout<Float>.size == 0 else { continue }
            let samples = d.assumingMemoryBound(to: Float.self)
            let n = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size, Int(frameCount))
            var frame = startFrame
            for i in 0..<n {
                let v = track.voice(frame, channel: bus)
                if v != 0 {
                    let mixed = samples[i] - level * v
                    samples[i] = max(-1, min(1, mixed))
                }
                frame += 1
            }
        }
    }

    /// Ruta LOCAL del motor. Nivel 0 = paso directo total (la entrada ya está en outputData y no
    /// se toca: bit exacta, cero coste). Sin ancla válida o sin artefacto listo: paso directo y
    /// la UI muestra "Preparando voz..." hasta que la fase sea ready.
    func process(_ outputData: UnsafeMutablePointer<AudioBufferList>, frameCount: AVAudioFrameCount, timestamp: UnsafePointer<AudioTimeStamp>) {
        let level = VocalKaraokeLevel.shared.levelForRender(cache: &cachedLevel)
        guard level > 0.001, prepared else { return }
        // 5º pase: SIN copia cacheada del ancla. Si hay contención con la publicación o con una
        // discontinuidad, este buffer hace PASO DIRECTO: jamás se resta con una foto de una
        // posición/sesión anterior (bypass si inválida o dudosa).
        guard os_unfair_lock_trylock(&anchorLock) else { return }
        let anchor = anchorStored
        os_unfair_lock_unlock(&anchorLock)
        guard anchor.valid, timestamp.pointee.mFlags.contains(.sampleTimeValid) else { return }
        guard let track = VocalVoiceStore.shared.voiceForRender(anchor.key, expected: anchor.signature) else { return }
        let startFrame = Int((anchor.fileFrame0 + (timestamp.pointee.mSampleTime - anchor.engineFrame0) * anchor.ratio).rounded())
        mix(outputData, frameCount: frameCount, startFrame: startFrame, level: level, track: track)
    }
}

/// 3.0.0 Alpha 8/9 (karaoke): la unidad de efecto del motor local; el DSP vive en VocalKaraokeCore.
final class VocalKaraokeUnit: AUAudioUnit {
    static let componentDescription = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                                                componentSubType: 0x766B6172, // 'vkar'
                                                                componentManufacturer: 0x4D757358, // 'MusX'
                                                                componentFlags: 0, componentFlagsMask: 0)
    let core = VocalKaraokeCore()
    /// 0...1 cuánta voz se quita. Vive en el control compartido con publicación segura para el hilo de audio.
    var reduction: Float {
        get { VocalKaraokeLevel.shared.currentLevel() }
        set { VocalKaraokeLevel.shared.setLevel(newValue) }
    }
    private var inBusses: AUAudioUnitBusArray!
    private var outBusses: AUAudioUnitBusArray!

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else {
            throw NSError(domain: "Musix", code: 12, userInfo: nil)
        }
        inBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [try AUAudioUnitBus(format: format)])
        outBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [try AUAudioUnitBus(format: format)])
    }
    override var inputBusses: AUAudioUnitBusArray { inBusses }
    override var outputBusses: AUAudioUnitBusArray { outBusses }
    /// 3.2.4: la unidad va ANTES del mezclador que pasa mono a estéreo, así que admite 1 o 2
    /// canales (el artefacto se renderiza con los mismos canales que el archivo).
    override var channelCapabilities: [NSNumber]? { [-2, -2] }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        core.prepare(format: outputBusses[0].format.streamDescription.pointee, maxFrames: maximumFramesToRender)
    }
    override func deallocateRenderResources() {
        // La unidad interna NO se desmonta aquí: sobrevive entre canciones y el modelo sigue caliente
        // (reiniciarla en cada canción era una causa probable del "a veces no hace efecto").
        super.deallocateRenderResources()
    }
    deinit { core.teardown() }

    override var internalRenderBlock: AUInternalRenderBlock {
        return { [weak self] _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let self, let pullInputBlock else { return kAudioUnitErr_NoConnection }
            var flags = AudioUnitRenderActionFlags(rawValue: 0)
            let status = pullInputBlock(&flags, timestamp, frameCount, 0, outputData)
            guard status == noErr else { return status }
            self.core.process(outputData, frameCount: frameCount, timestamp: timestamp)
            return noErr
        }
    }
}

// Each lane has its own decoder and EQ. Two engines let differently formatted
// MP3s overlap without reconnecting or interrupting the currently playing graph.
@MainActor
private final class AudioLane {
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let eq = AVAudioUnitEQ(numberOfBands: 10)
    /// 2.6.0: effects used only by Mix transitions. All three are bypassed (zero CPU) the rest of the time.
    let pre = AVAudioMixerNode()
    let speed = AVAudioUnitVarispeed()
    /// 2.6.5: playback speed that keeps the pitch. Bypassed (zero CPU) at 1.0x.
    let tempo = AVAudioUnitTimePitch()
    let delay = AVAudioUnitDelay()
    let reverb = AVAudioUnitReverb()
    /// 3.2.4 (función recuperada): la unidad de aislamiento de Apple AISLA la voz y VocalKaraokeUnit
    /// la RESTA de la señal original: solo API pública. nil si el dispositivo no la trae.
    let vocal: AVAudioUnitEffect? = nil // 0.5.13: removed voice reduction, no audio unit instantiated
    private static func makeVocalUnit() -> AVAudioUnitEffect? {
        var isoDesc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                                componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                                componentManufacturer: kAudioUnitManufacturer_Apple,
                                                componentFlags: 0, componentFlagsMask: 0)
        guard AudioComponentFindNext(nil, &isoDesc) != nil else { return nil }
        AUAudioUnit.registerSubclass(VocalKaraokeUnit.self, as: VocalKaraokeUnit.componentDescription,
                                     name: "MusiX Vocal Karaoke", version: 1)
        return AVAudioUnitEffect(audioComponentDescription: VocalKaraokeUnit.componentDescription)
    }
    /// Seek o cambio de canción: el ancla motor<->archivo deja de describir la línea de tiempo;
    /// sin ancla válida el render hace paso directo hasta que refreshVocalAnchor publique la nueva.
    func noteVocalDiscontinuity() { (vocal?.auAudioUnit as? VocalKaraokeUnit)?.core.noteDiscontinuity() }
    /// Clave del artefacto de voz de la canción cargada (nil sin canción).
    var voiceKey: String? { songID.map { VocalVoiceStore.key(local: $0) } }
    /// Porcentaje 0-100 de voz a quitar. 0 = bypass total (cero coste), como los demás efectos.
    /// Al subirlo se pide el artefacto BAJO DEMANDA (nunca toda la biblioteca) y se publica el
    /// ancla; mientras la fase no sea ready el render hace paso directo y la UI muestra
    /// "Preparando voz...".
    func setVocalReduction(_ percent: Float) {
        guard let vocal else { return }
        let p = min(100, max(0, percent))
        let wasBypassed = vocal.bypass
        (vocal.auAudioUnit as? VocalKaraokeUnit)?.reduction = p / 100
        vocal.bypass = p <= 0
        if p > 0, node.isPlaying, let file, let songID {
            VocalVoiceStore.shared.ensureLocalIfIdle(songID: songID, url: file.url)
            // 3.4.4: el ancla solo se republica al activar el efecto (play/resume/seek ya la publican);
            // antes se recalculaba en CADA tick del arrastre, con la UI ya cargada.
            if wasBypassed { refreshVocalAnchor() }
        }
    }
    /// 3.4.4: prepara la voz de la pista local cargada (al abrir el control, sin esperar al arrastre).
    func prepareVocal() {
        guard vocal != nil, let file, let songID else { return }
        VocalVoiceStore.shared.ensureLocal(songID: songID, url: file.url)
    }
    /// 3.2.4 (orientación revisor punto 4): el mapping archivo<->motor se publica DESDE EL HILO
    /// PRINCIPAL como par autoconsistente (playerTime del node para ESE nodeTime; que
    /// lastRenderTime vaya un buffer "atras" no desalinea: ambos valores son del mismo instante).
    /// El hilo de audio NUNCA llama a playerTime/lastRenderTime: solo lee el ancla con trylock.
    /// Si el motor aún no ha renderizado (lastRenderTime nil), se reintenta unas veces; sin
    /// ancla no hay resta (paso directo), nunca una posición inventada.
    /// Sesión de anclaje: cambia en load/seek/stop. Un reintento viejo NO puede publicar un ancla
    /// de un schedule anterior (4º pase): se comprueba el token antes de leer y antes de publicar.
    private var anchorSession = UUID()
    /// Último mSampleTime del motor ANTES del schedule actual: un ancla solo se publica con un
    /// render ESTRICTAMENTE posterior al schedule (5º pase: nunca el render viejo del segmento
    /// anterior). nil = cualquier render vale (tras stop total).
    private var anchorNotBefore: AVAudioFramePosition?
    func refreshVocalAnchor(retries: Int = 6, session: UUID? = nil) {
        let token = session ?? anchorSession
        guard token == anchorSession,
              let core = (vocal?.auAudioUnit as? VocalKaraokeUnit)?.core,
              let audio = file, let key = voiceKey else { return }
        guard let render = node.lastRenderTime,
              let player = node.playerTime(forNodeTime: render), render.sampleRate > 0,
              anchorNotBefore.map({ render.sampleTime > $0 }) ?? true else {
            if retries > 0, file != nil, token == anchorSession {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    self?.refreshVocalAnchor(retries: retries - 1, session: token)
                }
            }
            return
        }
        guard token == anchorSession else { return } // el schedule pudo cambiar durante la lectura
        let offsetFrames = Double(AVAudioFramePosition(offset * audio.processingFormat.sampleRate))
        core.setAnchor(VocalKaraokeCore.VocalAnchor(
            valid: true, key: key,
            signature: VocalVoiceStore.localSignature(url: audio.url), // el lane espera ESTA versión
            fileFrame0: offsetFrames + Double(player.sampleTime),
            engineFrame0: Double(render.sampleTime),
            ratio: audio.processingFormat.sampleRate / render.sampleRate))
    }
    /// node.play() + republicación del ancla del karaoke (el hilo de audio nunca la pide).
    func playNode() { node.play(); refreshVocalAnchor() }
    private var fxState: (rate: Float, delay: Float, reverb: Float) = (1, 0, 0)
    private var shapeState: (low: Double, high: Double, mid: Double, enabled: Bool)?
    /// Pre-gain in dB (can be negative), set by the library before every applyEQ.
    var preamp: Double = 0
    var file: AVAudioFile?
    var songID: UUID?
    var offset: Double = 0
    var length: Double = 0
    private var completed = false
    private var heldPosition: Double?
    private var lastKnownPosition = 0.0
    private var generation = UUID()
    var position: Double {
        if let heldPosition { return heldPosition }
        if completed { return length }
        guard let file, let render = node.lastRenderTime,
              let time = node.playerTime(forNodeTime: render) else { return max(offset, lastKnownPosition) }
        let result = min(length, offset + Double(time.sampleTime) / file.processingFormat.sampleRate)
        lastKnownPosition = max(lastKnownPosition, result)
        return lastKnownPosition
    }
    init() {
        engine.attach(node); engine.attach(pre); engine.attach(speed); engine.attach(tempo); engine.attach(eq); engine.attach(delay); engine.attach(reverb)
        if let vocal { engine.attach(vocal) }
        reverb.loadFactoryPreset(.largeHall)
        delay.delayTime = 0.36; delay.feedback = 55; delay.lowPassCutoff = 5500
        speed.bypass = true; tempo.bypass = true; delay.bypass = true; reverb.bypass = true
        vocal?.bypass = true
    }
    /// 2.6.5: speed of the song (0.5x to 2x) without changing the pitch.
    private(set) var lastTempo: Float = 1
    /// 2.6.7: tempo changes during a transition, rounded so the audio unit is only touched when the value really moves.
    func setTempoRounded(_ rate: Float) {
        let r = (min(2, max(0.5, rate)) * 200).rounded() / 200
        if r != lastTempo { setTempo(r) }
    }
    /// 2.6.7: the equalizer the user chose (without transition shaping), re-applied every time the engine starts.
    var baseGains: [Double] = []
    var baseEnabled = false
    func setTempo(_ rate: Float) {
        let r = min(2, max(0.5, rate))
        lastTempo = r
        tempo.rate = r
        tempo.bypass = abs(r - 1) < 0.001
    }
    /// Turntable brake (rate < 1), echo throw and reverb wash. Values are rounded so the audio units are only touched when something really changed.
    func setFX(rate: Float, delayMix: Float, reverbMix: Float) {
        let r = (min(2, max(0.25, rate)) * 50).rounded() / 50
        if r != fxState.rate { speed.bypass = abs(r - 1) < 0.001; speed.rate = r; fxState.rate = r }
        let d = (min(100, max(0, delayMix)) / 2).rounded() * 2
        if d != fxState.delay { delay.bypass = d <= 0; if d > 0 { delay.wetDryMix = d }; fxState.delay = d }
        let v = (min(100, max(0, reverbMix)) / 2).rounded() * 2
        if v != fxState.reverb { reverb.bypass = v <= 0; if v > 0 { reverb.wetDryMix = v }; fxState.reverb = v }
    }
    func resetFX() { setFX(rate: 1, delayMix: 0, reverbMix: 0); shapeState = nil }
    func load(_ url: URL, id: UUID, start: Double = 0) throws {
        stop()
        let tFile = ProcessInfo.processInfo.systemUptime
        let audio = try AVAudioFile(forReading: url)
        Diagnostics.span("PLAY abrirArchivo", from: tFile)
        file = audio; songID = id
        length = Double(audio.length) / audio.processingFormat.sampleRate
        offset = min(max(0, start), max(0, length - 0.001))
        lastKnownPosition = offset
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: audio.processingFormat.sampleRate, channels: 2) else {
            throw NSError(domain: "Musix", code: 10, userInfo: [NSLocalizedDescriptionKey: L("Formato de audio no compatible.")])
        }
        for unit in [node, pre, speed, tempo, eq, delay, reverb] as [AVAudioNode] { engine.disconnectNodeOutput(unit) }
        if let vocal { engine.disconnectNodeOutput(vocal) }
        // The mixer after the player turns mono files into stereo, so the effect units always get a stereo signal.
        // 3.2.4 (orientación revisor punto 3): el vocal va PRIMERO, antes de pre/speed/tempo/EQ,
        // con el formato PROPIO del archivo: su entrada es la línea de tiempo del archivo a
        // velocidad 1, que es exactamente la línea del artefacto precomputado. Mono entra como
        // mono (la unidad y el artefacto soportan 1 o 2 canales) y `pre` lo pasa a estéreo
        // después, igual que antes. Ninguna ganancia de lane se aplica antes de la resta (los
        // fundidos viven en mainMixerNode.outputVolume, al final de la cadena).
        if let vocal {
            engine.connect(node, to: vocal, format: audio.processingFormat)
            engine.connect(vocal, to: pre, format: audio.processingFormat)
        } else {
            engine.connect(node, to: pre, format: audio.processingFormat)
        }
        engine.connect(pre, to: speed, format: stereo)
        engine.connect(speed, to: tempo, format: stereo)
        engine.connect(tempo, to: eq, format: stereo)
        engine.connect(eq, to: delay, format: stereo)
        engine.connect(delay, to: reverb, format: stereo)
        engine.connect(reverb, to: engine.mainMixerNode, format: stereo)
        let frame = AVAudioFramePosition(offset * audio.processingFormat.sampleRate)
        let count = audio.length - frame
        guard count > 0, count <= Int64(UInt32.max) else {
            throw NSError(domain: "Musix", code: 5, userInfo: [NSLocalizedDescriptionKey: L("Archivo vacío o demasiado largo.")])
        }
        let token = generation
        node.scheduleSegment(audio, startingFrame: frame, frameCount: AVAudioFrameCount(count), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.completed = true
            }
        }
        noteVocalDiscontinuity()
        let tEngine = ProcessInfo.processInfo.systemUptime
        engine.prepare()
        try engine.start()
        refreshVocalAnchor()
        if VocalKaraokeLevel.shared.currentLevel() > 0.001, let songID {
            VocalVoiceStore.shared.ensureLocal(songID: songID, url: audio.url)
        }
        Diagnostics.span("PLAY engineStart", from: tEngine)
        if baseGains.count == 10 { applyEQ(gains: baseGains, enabled: baseEnabled) }
    }
    /// 2.8.0: true while the engine is paused by us (engine.pause() keeps isRunning true, it just stops rendering).
    private(set) var enginePaused = false
    /// 2.8.0: pause the ENGINE too, not only the node. Before, the engine kept rendering silence after a pause,
    /// iOS never saw the output stop and the lock screen / Control Center button did not follow the pause.
    func pause() {
        heldPosition = position
        anchorSession = UUID() // 5º pase: la pausa también invalida la sesión de anclaje
        (vocal?.auAudioUnit as? VocalKaraokeUnit)?.core.noteDiscontinuity()
        node.pause()
        engine.pause()
        enginePaused = true
    }
    /// 2.8.0: restarts the engine when it is paused (or the system stopped it). Before, node.play() alone rendered silence.
    func resume() throws {
        if enginePaused || !engine.isRunning { try engine.start() }
        enginePaused = false
        node.play(); heldPosition = nil
        refreshVocalAnchor()
    }
    func stop() {
        resetFX(); heldPosition = nil; lastKnownPosition = 0; generation = UUID(); anchorSession = UUID(); anchorNotBefore = nil
        completed = false; enginePaused = false; node.stop(); engine.stop()
        (vocal?.auAudioUnit as? VocalKaraokeUnit)?.core.noteDiscontinuity()
        songID = nil; file = nil; offset = 0; length = 0
    }
    /// 2.8.0: seek inside the file that is already loaded. Before, every seek called load() and rebuilt the whole
    /// engine (stop, reconnect, prepare, start): that is why the progress bar felt slow. Here only the node stops
    /// for an instant and the same file is scheduled from the new point; the engine keeps running.
    func seek(to seconds: Double, keepPlaying: Bool) {
        guard let audio = file else { return }
        let target = min(max(0, seconds), max(0, length - 0.05))
        let wasPlaying = node.isPlaying
        generation = UUID()
        anchorSession = UUID()
        completed = false
        heldPosition = nil
        anchorNotBefore = node.lastRenderTime?.sampleTime // el ancla exige render POSTERIOR al nuevo schedule
        node.stop()
        noteVocalDiscontinuity()
        let frame = AVAudioFramePosition(target * audio.processingFormat.sampleRate)
        let count = audio.length - frame
        guard count > 0, count <= Int64(UInt32.max) else { return }
        offset = target
        lastKnownPosition = target
        let token = generation
        node.scheduleSegment(audio, startingFrame: frame, frameCount: AVAudioFrameCount(count), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.completed = true
            }
        }
        if wasPlaying || keepPlaying {
            // engine.pause() keeps isRunning true, so a self-paused engine needs an explicit start as well.
            if enginePaused || !engine.isRunning {
                enginePaused = false
                if !engine.isRunning { engine.prepare() }
                try? engine.start()
            }
            node.play()
            refreshVocalAnchor() // DESPUÉS de play: el par nodeTime/playerTime es del schedule nuevo
        }
    }
    /// 2.7.0: mid (dB, bands 4-5) joins low/high, so a per-transition EQ from the Mixes screen can move the mids too.
    func applyShape(gains: [Double], enabled: Bool, low: Double, high: Double, mid: Double = 0) {
        let key = (low: (low * 2).rounded() / 2, high: (high * 2).rounded() / 2, mid: (mid * 2).rounded() / 2, enabled: enabled)
        if let last = shapeState, last == key { return }
        defer { shapeState = key }
        // 2.7.4: with the EQ OFF, transition shaping used to switch the user's saved (maybe boosted)
        // gains back on in the middle of a song - that was the "music suddenly sounds much louder"
        // during mixes. With the EQ off the shape starts from flat, like it should.
        var shaped = enabled ? gains : Array(repeating: 0, count: gains.count)
        shaped[0] += low
        shaped[9] += high
        if shaped.count > 5 { shaped[4] += mid; shaped[5] += mid * 0.6 }
        // Wide shelves (cut below ~220 Hz / above ~1.5 kHz) so the effect is clearly audible; the old 80 Hz / 12 kHz shelves barely were.
        applyEQ(gains: shaped, enabled: enabled || low != 0 || high != 0 || mid != 0, lowFreq: low != 0 ? 220 : 80, highFreq: high != 0 ? 1500 : 12000)
    }
    /// 2.6.5: true when the audio unit does not match what the equalizer should be (bypassed while it is on, or the reverse).
    func eqLooksWrong(enabled: Bool, gains: [Double]) -> Bool {
        if eq.bypass == enabled { return true }
        guard enabled, gains.count == 10 else { return false }
        return abs(Double(eq.bands[1].gain) - gains[1]) > 0.05 || abs(Double(eq.bands[8].gain) - gains[8]) > 0.05
    }
    func applyEQ(gains: [Double], enabled: Bool, lowFreq: Float = 80, highFreq: Float = 12000) {
        let frequencies: [Float] = [lowFreq, 125, 250, 500, 1000, 2000, 4000, 8000, 12000, highFreq]
        for i in eq.bands.indices {
            eq.bands[i].filterType = i == 0 ? .lowShelf : i == 9 ? .highShelf : .parametric
            eq.bands[i].frequency = min(frequencies[i], Float((file?.processingFormat.sampleRate ?? 44100) * 0.45))
            eq.bands[i].bandwidth = 1.0
            eq.bands[i].gain = Float(i < gains.count ? gains[i] : 0)
            eq.bands[i].bypass = false
        }
        // Headroom: lower the global gain by the highest boost, then add the user's pre-gain.
        let headroom = -Float(max(0, gains.max() ?? 0))
        eq.globalGain = enabled ? min(24, max(-96, headroom + Float(preamp))) : 0
        eq.bypass = !enabled
        shapeState = nil
    }
}

/// 0 below a, 1 above b, smooth in between. Used so mix transitions never jump.
func mixSmooth(_ x: Double, _ a: Double, _ b: Double) -> Double {
    let t = min(1, max(0, (x - a) / max(0.0001, b - a)))
    return t * t * (3 - 2 * t)
}

/// 2.6.0: what the screens need to show a Mix as it happens (cover, background and mini player change progressively).
/// Separate from MusicLibrary on purpose: only the few views that draw the blend redraw, and at most about 10 times a second.
@MainActor
final class MixVisual: ObservableObject {
    static let shared = MixVisual()
    @Published private(set) var progress = 0.0
    @Published private(set) var fromID: UUID?
    @Published private(set) var toID: UUID?
    var active: Bool { toID != nil }
    /// 2.6.7: the animations read a smooth clock instead of the 10-per-second published value, so covers and the RGB ring do not step.
    private(set) var length = 8.0
    private var anchorProgress = 0.0
    private var anchorDate = Date()
    func begin(from: UUID?, to: UUID, length: Double = 8) {
        self.length = max(1, length); anchorProgress = 0; anchorDate = Date()
        fromID = from; toID = to; progress = 0
    }
    /// Progress 0...1 at this instant: the last real value from the audio, extended by the clock for at most 0.4 s (so a pause stops it).
    func live(at date: Date) -> Double {
        guard toID != nil else { return 0 }
        let elapsedSinceAnchor = min(0.4, max(0, date.timeIntervalSince(anchorDate)))
        return min(1, anchorProgress + elapsedSinceAnchor / length)
    }
    /// The cover swap is a short move (about 1.2 s) centered a little before the middle of the transition, not a slow drift over all of it.
    func coverBlend(at date: Date) -> Double {
        let p = live(at: date)
        let half = 0.6 / length
        return mixSmooth(p, max(0, 0.45 - half), min(1, 0.45 + half))
    }
    func update(_ value: Double) {
        guard toID != nil else { return }
        let clamped = min(1, max(0, value))
        anchorProgress = clamped; anchorDate = Date()
        // b204: el progreso PUBLICADO solo salta cuando cambia lo que se ve (el título/caratula
        // cambian al 45 % del fundido). Antes publicaba ~3 veces por segundo durante cada mezcla
        // y el reproductor entero (título, estrella, menú «...») se redibujaba sin parar
        // («la barra de los tres puntos se recarga constantemente»). Las animaciones suaves y la
        // barra de Ajustes > Mix leen live(at:) con su propio reloj, sin publicar.
        let wasShown = progress >= 0.45
        let isShown = clamped >= 0.45
        if isShown != wasShown || (clamped >= 1 && progress < 1) { progress = clamped }
    }
    func end() { if toID != nil || progress != 0 { toID = nil; fromID = nil; progress = 0 } }
    /// Title and artist switch to the next song halfway through the mix.
    func shownID(current: UUID?) -> UUID? { (toID != nil && progress >= 0.45) ? toID : current }
}

/// 2.6.0: progress of a file import, shown as an animated card above the song list.
@MainActor
final class ImportState: ObservableObject {
    static let shared = ImportState()
    @Published private(set) var active = false
    @Published private(set) var finished = false
    @Published private(set) var total = 0
    @Published private(set) var done = 0
    @Published var added = 0
    @Published var skipped = 0
    @Published var failed = 0
    @Published private(set) var currentName = ""
    @Published private(set) var lastCover: UIImage?
    private var generation = 0
    func begin(total: Int) { generation += 1; self.total = total; done = 0; added = 0; skipped = 0; failed = 0; currentName = ""; lastCover = nil; finished = false; active = true }
    func starting(_ name: String) { currentName = name }
    func completed(cover: UIImage?) { done += 1; if let cover { lastCover = ArtworkImage.shrink(cover, to: 160) } }
    func end() {
        finished = true
        generation += 1
        let mine = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard let self, self.generation == mine else { return }
            self.active = false; self.finished = false
        }
    }
}

/// 2.6.0: a saved equalizer setting.
struct EQVersion: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var gains: [Double]
    var preamp: Double
    var bass: Double
    var treble: Double
    var enabled: Bool = true
    var date = Date()
}

/// True while the saved songs' covers are loading after launch. Offline screens show a loading view meanwhile.
@MainActor
final class OfflineLoadState: ObservableObject {
    static let shared = OfflineLoadState()
    @Published var loading = false
}

@MainActor
final class PlaybackClock: ObservableObject {
    @Published var elapsed = 0.0 { didSet { anchor = (max(0, elapsed), Date()) } }
    @Published var duration = 0.0
    /// 2.6.8: the last real position and when it arrived, so the seek bar can draw smoothly between the 4-per-second published values.
    private(set) var anchor: (seconds: Double, date: Date) = (0, Date())
    /// Position at this instant: the last real value extended by the clock (frozen while paused, never past the end).
    func live(at date: Date, playing: Bool) -> Double {
        guard playing, duration > 0 else { return duration > 0 ? min(anchor.seconds, duration) : anchor.seconds }
        return min(duration, anchor.seconds + max(0, date.timeIntervalSince(anchor.date)))
    }
}

/// 4.0.0 b209 (BUILD 11, Ajustes): «Solo con Wi-Fi» para streaming y descargas. Cuenta como «sin Wi-Fi» la red móvil
/// y cualquier red de uso limitado (punto de acceso personal, modo de datos reducido).
enum NetworkPolicy {
    private static let monitor: NWPathMonitor = {
        let m = NWPathMonitor(); m.start(queue: DispatchQueue(label: "musyx.networkpolicy")); return m
    }()
    static var wifiOnly: Bool { UserDefaults.standard.bool(forKey: "wifiOnly") }
    static var onMeteredNetwork: Bool {
        let path = monitor.currentPath
        return path.usesInterfaceType(.cellular) || path.isExpensive
    }
    static var blocksData: Bool { wifiOnly && onMeteredNetwork }
}

@MainActor
final class MusicLibrary: ObservableObject {
    /// Set by the app on launch so Siri / Shortcuts intents can reach the running library.
    static weak var shared: MusicLibrary?
    let online = OnlinePlayback()
    private var savedOnlineID: UUID?
    private var onlineBindings: Set<AnyCancellable> = []
    @Published private(set) var downloadProgress: [String: Double] = [:]
    @Published private(set) var onlineStatus = ""
    @Published private(set) var onlineSong: Song?
    /// 4.0.0 build 5: sesión guardada al salir (canción, segundo exacto y colas). Lo online se reanuda al pulsar play.
    var pendingResume: (track: OnlineTrack?, list: [OnlineTrack], elapsed: Double)?
    var sessionRestoring = false
    /// b209: aviso cuando «Solo con Wi-Fi» impide una descarga.
    @Published var networkNotice: String?
    /// b209 (BUILD 11): descarga del VÍDEO de una pista de YouTube (además de la descarga de audio de siempre).
    @Published private(set) var videoDownloadProgress: [String: Double] = [:]
    @Published private(set) var videoDownloaded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "videoDownloaded") ?? [])
    private var videoDownloadTasks: [String: Task<Void, Never>] = [:]
    private var pendingVideoNote: String?
    static func videoKey(_ track: OnlineTrack) -> String { downloadKey(track) + "#video" }
    func isVideoDownloaded(_ track: OnlineTrack) -> Bool { videoDownloaded.contains(Self.videoKey(track)) }
    func cancelVideoDownload(_ track: OnlineTrack) { videoDownloadTasks[Self.videoKey(track)]?.cancel() }
    /// b209: baja el vídeo (con su audio) por la misma vía con la que ya se ve en el reproductor, lo guarda en la app como un vídeo propio
    /// (audio + vídeo original, con botón Vídeo/Imagen) y pasa por el mismo importador que un MP4 de Archivos. Solo YouTube: Audius y los podcasts no tienen vídeo.
    func downloadVideo(_ track: OnlineTrack) {
        guard track.source == .youtube else { return }
        let key = Self.videoKey(track)
        guard videoDownloadTasks[key] == nil, !videoDownloaded.contains(key) else { return }
        if NetworkPolicy.blocksData { networkNotice = L("Tienes activado «Solo con Wi-Fi» en Ajustes. Conéctate a una red Wi-Fi para descargar, o desactiva ese ajuste."); return }
        videoDownloadProgress[key] = 0
        videoDownloadTasks[key] = Task { [weak self] in await self?.runVideoDownload(track, key: key) }
    }
    /// b211 (BUILD 11): dónde se guarda el vídeo descargado (Ajustes > Biblioteca y descargas > Vídeos): «app» (solo dentro de Musyx),
    /// «files» (además una copia en Archivos, en la misma carpeta que las descargas de audio) o «photos» (además en Fotos, permiso solo de añadir).
    private static func saveVideoToPhotos(_ url: URL) async -> Bool {
        #if os(iOS)
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges { _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
            return true
        } catch { return false }
        #else
        return false
        #endif
    }
    /// b213: el vídeo se BAJA como archivo (trozos de 1 MB, igual que el audio) y se une en local; antes se exportaba desde la red y no bajaba nada.
    /// b222: mismo filtro para el progreso del vídeo (ibaa par al del audio).
    private var videoProgressLast: [String: Double] = [:]
    private func setVideoProgress(_ key: String, _ value: Double) {
        guard videoDownloadProgress[key] != nil else { return }
        let last = videoProgressLast[key] ?? -1
        guard value <= 0 || value >= 1 || abs(value - last) >= 0.02 else { return }
        videoProgressLast[key] = value
        videoDownloadProgress[key] = value
    }
    private static func exportPassthrough(_ asset: AVAsset, to destination: URL, preset: String = AVAssetExportPresetPassthrough, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: destination)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw NSError(domain: "Musix", code: 43, userInfo: [NSLocalizedDescriptionKey: L("Este vídeo no se puede guardar.")])
        }
        exporter.outputURL = destination
        exporter.outputFileType = .mp4
        let watcher = Task {
            while !Task.isCancelled {
                onProgress(Double(exporter.progress))
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                exporter.exportAsynchronously { continuation.resume() }
            }
        } onCancel: { exporter.cancelExport() }
        watcher.cancel()
        try Task.checkCancellation()
        guard exporter.status == .completed else {
            throw exporter.error ?? NSError(domain: "Musix", code: 44, userInfo: [NSLocalizedDescriptionKey: L("La descarga del vídeo no se completó.")])
        }
    }
    private static func muxLocal(video: URL, audio: URL, to destination: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        guard let sourceVideo = videoTracks.first, let sourceAudio = audioTracks.first else {
            throw NSError(domain: "Musix", code: 46, userInfo: [NSLocalizedDescriptionKey: L("El vídeo bajado no tiene imagen o sonido.")])
        }
        let videoLength = try await videoAsset.load(.duration)
        let audioLength = try await audioAsset.load(.duration)
        let length = CMTimeMinimum(videoLength, audioLength)
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "Musix", code: 47, userInfo: [NSLocalizedDescriptionKey: L("No se pudo unir imagen y sonido.")])
        }
        try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceVideo, at: .zero)
        try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceAudio, at: .zero)
        try await exportPassthrough(composition, to: destination, onProgress: onProgress)
    }
    /// b221 (punto 6): cuando YouTube solo da emisión HLS, se baja ENTERA con AVAssetDownloadURLSession
    /// (la única vía del sistema para descargar HLS) a un paquete local y se exporta a mp4 (recomprimiendo,
    /// porque los trozos HLS no caben tal cual en un mp4). Resultado CI de b220: sin HLS no había formato.
    private func downloadHLSVideo(_ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let box = HLSDownloadBox()
        let package = try await box.download(url: url) { value in progress(value * 0.9) }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("musyx-hls-" + UUID().uuidString + ".movpkg")
        try FileManager.default.moveItem(at: package, to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        try await Self.exportPassthrough(AVURLAsset(url: local), to: destination, preset: AVAssetExportPresetHighestQuality) { value in progress(0.9 + value * 0.1) }
    }
    /// b213: deja el vídeo (con audio) en `temp`. Vía 1: descarga por trozos + unión local. Vía 2 (si la 1 falla): la exportación directa de antes.
    private func produceVideoFile(_ track: OnlineTrack, key: String, temp: URL) async throws {
        var foundPlan = await VideoStreamResolver.plan(videoID: track.id, allowHLS: false)
        if foundPlan == nil {
            // b221 (punto 6): sin progresivo ni vídeo+audio separados solo queda la emisión HLS;
            // también sirve para descargar: se baja entera con AVAssetDownloadURLSession (abajo).
            foundPlan = await VideoStreamResolver.plan(videoID: track.id, allowHLS: true)
        }
        guard let plan = foundPlan else {
            throw NSError(domain: "Musix", code: 41, userInfo: [NSLocalizedDescriptionKey: L("No se encontró un vídeo descargable para esta pista.")])
        }
        let partVideo = FileManager.default.temporaryDirectory.appendingPathComponent("musyx-v-" + UUID().uuidString + ".mp4")
        let partAudio = FileManager.default.temporaryDirectory.appendingPathComponent("musyx-a-" + UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: partVideo); try? FileManager.default.removeItem(at: partAudio) }
        let report: @Sendable (Double) -> Void = { [weak self] value in Task { @MainActor in self?.setVideoProgress(key, value) } }
        var fastError = ""
        do {
            let downloader = OnlineDownloader()
            switch plan {
            case .direct(let direct):
                if direct.absoluteString.lowercased().contains("m3u8") {
                    // b221: el HLS no se puede bajar por trozos ni exportar desde la red; se baja entero.
                    try await downloadHLSVideo(direct, to: temp, progress: report)
                } else {
                    try await downloader.fetchFile(from: direct, to: temp, progress: report)
                }
            case .merged(let videoPart, let audioPart):
                try await downloader.fetchFile(from: videoPart, to: partVideo) { value in report(value * 0.7) }
                try await downloader.fetchFile(from: audioPart, to: partAudio) { value in report(0.7 + value * 0.15) }
                try await Self.muxLocal(video: partVideo, audio: partAudio, to: temp) { value in report(0.85 + value * 0.15) }
            }
            return
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // b221: para HLS no hay más vías (la exportación desde la red no funciona con HLS); se informa directo.
            if case .direct(let direct) = plan, direct.absoluteString.lowercased().contains("m3u8") { throw error }
            fastError = error.localizedDescription
        }
        let asset: AVAsset
        switch plan {
        case .direct(let direct): asset = AVURLAsset(url: direct)
        case .merged(let videoPart, let audioPart):
            guard let merged = await VideoStreamResolver.mergedAsset(video: videoPart, audio: audioPart) else {
                throw NSError(domain: "Musix", code: 42, userInfo: [NSLocalizedDescriptionKey: L("No se pudo preparar el vídeo para descargarlo.") + " [" + fastError + "]"])
            }
            asset = merged
        }
        do {
            try await Self.exportPassthrough(asset, to: temp, onProgress: report)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NSError(domain: "Musix", code: 48, userInfo: [NSLocalizedDescriptionKey: fastError + " | " + error.localizedDescription])
        }
    }
    private func runVideoDownload(_ track: OnlineTrack, key: String) async {
        let safe = track.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(safe + ".mp4")
        try? FileManager.default.removeItem(at: temp)
        var failure: String?
        do {
            try await produceVideoFile(track, key: key, temp: temp)
            try Task.checkCancellation()
            let size = ((try? FileManager.default.attributesOfItem(atPath: temp.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                throw NSError(domain: "Musix", code: 49, userInfo: [NSLocalizedDescriptionKey: L("El archivo de vídeo salió vacío.")])
            }
            let videoDest = UserDefaults.standard.string(forKey: "videoDest") ?? "app"
            var destNote: String?
            // b223 (punto 2): si la copia a Archivos falla ahora se AVISA (antes fallaba en silencio).
            // b233 (punto 2, «el vídeo no llega a la carpeta de Ajustes»): la carpeta que él elige en
            // Ajustes > Descargas («En la app y en Archivos») vale también para los vídeos aunque el
            // selector de Vídeos siga en «Solo en Musyx» — espera UNA carpeta para todas las descargas.
            let audioCopies = UserDefaults.standard.string(forKey: "downloadDest") == "both"
            if videoDest == "files" || (videoDest == "app" && audioCopies) { destNote = Self.copyToFiles(temp, title: track.title, artist: track.artist) }
            else if videoDest == "photos", !(await Self.saveVideoToPhotos(temp)) { destNote = L("El vídeo se guardó en Musyx, pero Fotos no lo aceptó (¿permiso denegado?). Actívalo en Ajustes de iOS > Musyx > Fotos.") }
            await importFiles([temp])
            if let index = songs.lastIndex(where: { $0.isVideo == true && $0.title == track.title && $0.artist == "Archivo local" }) {
                var updated = songs
                updated[index].artist = track.artist
                try? save(updated); songs = updated
            }
            pendingVideoNote = destNote
            videoDownloaded.insert(key)
            UserDefaults.standard.set(Array(videoDownloaded), forKey: "videoDownloaded")
            Haptics.success()
        } catch is CancellationError {
        } catch { failure = error.localizedDescription }
        try? FileManager.default.removeItem(at: temp)
        videoDownloadTasks[key] = nil
        videoDownloadProgress[key] = nil
        if let failure { networkNotice = L("No se pudo descargar el vídeo: ") + failure }
        else if let note = pendingVideoNote { networkNotice = note; pendingVideoNote = nil }
    }
    var persistDebounce: Task<Void, Never>?
    /// b198: estaban en la extension de persistencia y Swift no permite propiedades almacenadas en extensions.
    var lastQuickID: UUID?
    var lastQuickValue: Double = -1
    private var resumeAfterInterruption = false
    private var onlineMirrored: Bool { savedOnlineID != nil || onlineSong != nil }
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    private let downloader = OnlineDownloader()
    @Published private(set) var songs: [Song] = [] {
        didSet {
            songsRevision &+= 1
            // 3.0.17: the big-cover cache used to be emptied on EVERY change (a favourite toggle, a play-count edit...), so the
            // player cover and backdrop were decoded from disk again on the main thread. Cover edits already clear it
            // (setArtwork), so now it is only emptied when a song was added/removed or a cover file name changed.
            if oldValue.count != songs.count || zip(oldValue, songs).contains(where: { $0.id != $1.id || $0.artworkFilename != $1.artworkFilename }) {
                fullArtCache.removeAllObjects()
            }
        }
    }
    /// Bumped on every change to `songs`. Screens use it to cache sorted/filtered lists.
    private(set) var songsRevision = 0
    private var indexRevision = -1
    private var indexByID: [UUID: Song] = [:]
    private let fullArtCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>(); cache.countLimit = 12
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    func song(withID id: UUID) -> Song? {
        if indexRevision != songsRevision {
            indexByID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            indexRevision = songsRevision
        }
        return indexByID[id]
    }
    func setArtwork(_ id: UUID, _ image: UIImage?) {
        fullArtCache.removeAllObjects()
        artwork[id] = ArtworkImage.shrink(image)
        syncActivityIfCurrent(id)
    }
    /// Large cover for the player and lock screen, read from disk once and cached (lists use the small one).
    func fullArtwork(for id: UUID?) -> UIImage? {
        guard let id else { return nil }
        let key = id.uuidString as NSString
        if let hit = fullArtCache.object(forKey: key) { return hit }
        if let name = song(withID: id)?.artworkFilename, let image = ArtworkImage.load(url: directory.appendingPathComponent(name)) {
            fullArtCache.setObject(image, forKey: key)
            return image
        }
        return artwork[id]
    }
    func playerArtwork(for id: UUID?) async -> UIImage? {
        guard let id else { return nil }
        let key = id.uuidString as NSString
        if let hit = fullArtCache.object(forKey: key) { return hit }
        guard let name = song(withID: id)?.artworkFilename else { return artwork[id] }
        let url = directory.appendingPathComponent(name)
        let image = await Task.detached(priority: .userInitiated) { ArtworkImage.load(url: url) }.value
        if let image { fullArtCache.setObject(image, forKey: key); syncActivityIfCurrent(id) }
        return image ?? artwork[id]
    }
    @Published private(set) var duplicatePrompt: DuplicatePrompt?
    private var duplicateQueue: [DuplicatePrompt] = []
    private func askDuplicate(_ message: String, replace: @escaping () -> Void, skip: @escaping () -> Void = {}) {
        let prompt = DuplicatePrompt(message: message, replace: replace, skip: skip)
        if duplicatePrompt == nil { duplicatePrompt = prompt } else { duplicateQueue.append(prompt) }
    }
    func resolveDuplicate(replace: Bool) {
        guard let prompt = duplicatePrompt else { return }
        duplicatePrompt = nil
        if replace { prompt.replace() } else { prompt.skip() }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.duplicatePrompt == nil, !self.duplicateQueue.isEmpty else { return }
            self.duplicatePrompt = self.duplicateQueue.removeFirst()
        }
    }
    private func duplicate(of incoming: Song, in candidates: [Song]) -> Song? {
        let titleKey = ArtistCredit.key(incoming.displayTitle)
        let artistKeys = Set(ArtistCredit.names(incoming.displayArtist).map(ArtistCredit.key))
        let sourceKey = incoming.downloadedKey ?? incoming.onlineTrack.map(Self.downloadKey)
        return candidates.first { existing in
            if existing.id == incoming.id { return true }
            let a = existing.downloadedKey ?? existing.onlineTrack.map(Self.downloadKey)
            let b = sourceKey
            if let a, let b, a == b { return true }
            guard ArtistCredit.key(existing.displayTitle) == titleKey,
                  Set(ArtistCredit.names(existing.displayArtist).map(ArtistCredit.key)) == artistKeys else { return false }
            if let a = existing.seconds, let b = incoming.seconds { return abs(a - b) < 3 }
            return true
        }
    }
    private func acceptDuplicate(_ message: String) async -> Bool {
        await withCheckedContinuation { continuation in
            askDuplicate(message, replace: { continuation.resume(returning: true) }, skip: { continuation.resume(returning: false) })
        }
    }
    /// Auto cover rule (2.6.3): a custom picture wins. Otherwise 4 DIFFERENT song covers make a 2x2 mosaic;
    /// with fewer than 4 different covers it shows 1 (the first). The cache key includes the song list, so adding songs updates it.
    private func playlistCoverSongs(_ list: Playlist) -> [Song] {
        var seen = Set<String>(); var picked: [Song] = []
        for songID in list.songIDs {
            guard let found = song(withID: songID), let name = found.artworkFilename, seen.insert(name).inserted else { continue }
            picked.append(found)
            if picked.count == 4 { break }
        }
        return picked
    }
    private func playlistSignature(_ list: Playlist, _ picked: [Song]) -> String {
        list.id.uuidString + ":" + (list.artworkFilename ?? "-") + ":" + picked.map { $0.id.uuidString.prefix(6) }.joined()
    }
    private func drawMosaic(_ images: [UIImage], side: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        let half = side / 2
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            for (index, image) in images.prefix(4).enumerated() {
                #if os(macOS)
                // Contexto de AppKit: el origen está abajo; la fila 0 (arriba) va en y = half.
                let rect = CGRect(x: CGFloat(index % 2) * half, y: CGFloat(1 - index / 2) * half, width: half, height: half)
                #else
                let rect = CGRect(x: CGFloat(index % 2) * half, y: CGFloat(index / 2) * half, width: half, height: half)
                #endif
                context.cgContext.saveGState(); context.cgContext.clip(to: rect)
                let ratio = max(half / image.size.width, half / image.size.height)
                let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
                image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
                context.cgContext.restoreGState()
            }
        }
    }
    func fullPlaylistArtwork(for id: UUID) -> UIImage? {
        guard let list = playlists.first(where: { $0.id == id }) else { return nil }
        if let name = list.artworkFilename {
            let key = ("playlist:" + id.uuidString + ":" + name) as NSString
            if let hit = fullArtCache.object(forKey: key) { return hit }
            if let image = ArtworkImage.load(url: directory.appendingPathComponent(name), maxPixel: 1600) { fullArtCache.setObject(image, forKey: key); return image }
        }
        let picked = playlistCoverSongs(list)
        guard let first = picked.first else { return nil }
        let key = ("playlist:" + playlistSignature(list, picked)) as NSString
        if let hit = fullArtCache.object(forKey: key) { return hit }
        guard picked.count >= 4 else { let image = fullArtwork(for: first.id); if let image { fullArtCache.setObject(image, forKey: key) }; return image }
        let images = picked.compactMap { fullArtwork(for: $0.id) }
        guard images.count >= 4 else { return images.first }
        let cover = drawMosaic(images, side: 1200)
        fullArtCache.setObject(cover, forKey: key); return cover
    }
    /// Small version for rows and grids: built from the small in-memory covers, so scrolling never reads big files from disk.
    func playlistThumbnail(for id: UUID) -> UIImage? {
        guard let list = playlists.first(where: { $0.id == id }) else { return nil }
        if list.artworkFilename != nil, let custom = playlistArtwork[id] { return custom }
        let picked = playlistCoverSongs(list)
        guard let first = picked.first else { return nil }
        guard picked.count >= 4 else { return artwork[first.id] }
        let key = ("thumb:" + playlistSignature(list, picked)) as NSString
        if let hit = fullArtCache.object(forKey: key) { return hit }
        let images = picked.compactMap { artwork[$0.id] }
        guard images.count >= 4 else { return images.first }
        let cover = drawMosaic(images, side: 360)
        fullArtCache.setObject(cover, forKey: key); return cover
    }
    /// 0.6.1 (pedido suyo: «las carátulas de las listas no se ven»): las listas que solo tienen
    /// canciones online no tienen archivo local de carátula; se usa la carátula online de la
    /// primera canción de la lista que la tenga (las locales siguen con la carátula de siempre).
    func playlistOnlineArtworkURL(for id: UUID) -> URL? {
        guard let list = playlists.first(where: { $0.id == id }) else { return nil }
        for songID in list.songIDs {
            if let url = song(withID: songID)?.onlineTrack?.artworkURL { return url }
        }
        return nil
    }
    @Published private(set) var playlists: [Playlist] = []
    @Published var playlistSaveNotice: String?
    @Published private(set) var artwork: [UUID: UIImage] = [:]
    @Published private(set) var playlistArtwork: [UUID: UIImage] = [:]
    @Published private(set) var outputRoute = "iPhone"
    @Published private(set) var currentID: UUID? { didSet { if currentID != oldValue { publishActivity(); if !sessionRestoring { persistSession() } } } }
    let clock = PlaybackClock()
    var elapsed: Double { get { clock.elapsed } set { clock.elapsed = newValue } }
    var duration: Double { get { clock.duration } set { clock.duration = newValue } }
    private var fastPolling = false
    /// 3.0.17: in the last 0.7 s of a song the clock ticks faster, so the next song starts within ~70 ms of the end instead of up to ~350 ms.
    private var nearEndPolling = false
    private var lastProgressPublish = Date.distantPast
    @Published private(set) var isPlaying = false { didSet { if isPlaying != oldValue { publishActivity(); if !sessionRestoring { persistSession() } } } }
    /// Transport icons show pause while a requested stream buffers; meters still use actual isPlaying.
    var playbackRequested: Bool { online.isActive ? online.wantsPlaying : isPlaying }
    @Published private(set) var isImporting = false
    @Published private(set) var isFading = false
    @Published var errorMessage: String?
    @Published var shuffle = false {
        didSet {
            UserDefaults.standard.set(shuffle, forKey: "shuffleOn")
            guard shuffle != oldValue else { return }
            cancelFade()
            if shuffle {
                shuffledUpcoming = smartShuffled(queueIDs.filter { $0 != currentID })
                prepareShuffleCycleIfNeeded()
            } else { shuffledUpcoming = [] }
        }
    }
    @Published var repeatMode: RepeatMode = .off { didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode"); prepareShuffleCycleIfNeeded() } }
    @Published var volume = 0.8 { didSet { UserDefaults.standard.set(volume, forKey: "playerVolume"); applyVolumes() } }
    @Published var crossfadeEnabled = true { didSet { saveSettings() } }
    @Published var crossfadeSeconds = 5.0 { didSet { saveSettings() } }
    /// Mix: automatic or preset transitions between local songs (Fade, Rise, bass swap, filter).
    @Published var mixEnabled = false { didSet { UserDefaults.standard.set(mixEnabled, forKey: "mixEnabled"); if mixEnabled { prepareMix() } } }
    @Published var mixStyle: MixStyle = .auto { didSet { UserDefaults.standard.set(mixStyle.rawValue, forKey: "mixStyle") } }
    /// Transition length: true = automatic (each style picks its own length), false = always `mixSeconds` (3 to 20 s).
    @Published var mixSecondsAuto = true { didSet { UserDefaults.standard.set(mixSecondsAuto, forKey: "mixSecondsAuto") } }
    @Published var mixSeconds = 8.0 { didSet { UserDefaults.standard.set(mixSeconds, forKey: "mixSeconds") } }
    @Published private(set) var mixOverrides: [String: MixOverride] = [:]
    /// 2.7.0 Mixes: per-transition EQ and volume edited in the Mixes screen of a playlist, same "from>to" key as mixOverrides.
    @Published private(set) var mixShapes: [String: MixShape] = [:]
    /// 2.8.0 fix 4: "Reproducir mas / menos" por cancion (pulsacion larga en la lista). +1 sale mucho mas y -1
    /// mucho menos en el aleatorio y en la mezcla para ti; tambien queda marcada en Estadisticas. Guardado en el iPhone.
    @Published private(set) var playBias: [UUID: Int] = [:]
    func biasSong(_ song: Song, _ value: Int) {
        if playBias[song.id] == value { playBias.removeValue(forKey: song.id) } else { playBias[song.id] = value }
        PlayBiasStore.save(playBias)
        // Si el aleatorio esta encendido, la cola se reordena ya con la nueva marca.
        if shuffle {
            shuffledUpcoming = smartShuffled(queueIDs.filter { $0 != currentID })
            prepareShuffleCycleIfNeeded()
        }
    }
    /// 2.6.5: how strong the Mix effects are (0.5 soft, 1 normal, 1.6 strong).
    @Published var mixIntensity = 1.0 { didSet { UserDefaults.standard.set(mixIntensity, forKey: "mixIntensity") } }
    /// 3.0.0 alpha 1: limitador del Mix. Los efectos de una transicion ya no pueden subir el volumen:
    /// los graves/agudos/medios que se refuerzan se topan en `mixBoostCap` dB y lo que sube se compensa bajando el volumen.
    @Published var mixLimiter = true { didSet { UserDefaults.standard.set(mixLimiter, forKey: "mixLimiter") } }
    @Published var mixBoostCap = 4.0 { didSet { UserDefaults.standard.set(mixBoostCap, forKey: "mixBoostCap") } }
    /// 2.6.5: jumps to the last seconds of the current song so you hear the next transition right away.
    /// 2.7.2 Mixes: hear the transition you are editing right away. Plays the pair in order (Mix on)
    /// and jumps to just before the mix point, with the style, length, point, EQ and volume last saved.
    func previewMixPair(_ from: Song, _ to: Song, seconds: Double, startFromEnd: Double) {
        guard !online.isActive, from.onlineTrack == nil, to.onlineTrack == nil else { return }
        if !mixEnabled { mixEnabled = true }
        if repeatMode == .one { repeatMode = .off }
        play(from, in: [from, to])
        guard duration > 12 else { return }
        let overlap = seconds > 0 ? seconds : 8
        let start = startFromEnd > 0 ? startFromEnd : overlap
        let lead = min(max(8, start + 5), duration - 2)
        seek(to: duration - lead)
        if !isPlaying { resume() }
        Haptics.medium()
    }
    func previewMixTransition() {
        guard mixEnabled, !online.isActive, duration > 30 else { return }
        seek(to: max(0, duration - 24))
        if !isPlaying { resume() }
        Haptics.medium()
    }
    private var fadeStyle: MixStyle = .fade
    var currentFadeTitle: String { fadeStyle.title }
    var currentFadeProgress: Double { fadeProgress }
    var currentFadeSeconds: Double { fadeLength }
    /// A next song whose transition failed to load: skip the mix for it so tick() does not retry every 0.25 s.
    private var mixSkipID: UUID?
    /// 3.4: true solo cuando el usuario ha puesto algo ESTA sesión. Un playCommand que iOS entrega
    /// al abrir la app (Bluetooth, coche, cascos) ya no arranca una canción que nadie pidió.
    private var didPlayThisSession = false
    private var lastMixPrepare = Date.distantPast
    /// With Auto, give the BPM/key analysis a few more seconds if it is still running, instead of guessing blind.
    private func autoWaitsForAnalysis(next: Song, remaining: Double) -> Bool {
        guard mixStyle == .auto, remaining > 6, MixAnalysis.shared.running > 0, let current = currentSong else { return false }
        if let pair = mixOverride(from: current.id, to: next.id), pair.style != .auto { return false }
        return MixAnalysis.shared.info[current.id] == nil || MixAnalysis.shared.info[next.id] == nil
    }
    @Published var eqEnabled = false { didSet { applyEQ(); saveSettings() } }
    @Published var gains: [Double] = Array(repeating: 0, count: 10) { didSet { applyEQ(); saveSettings() } }
    /// Extra EQ controls (build 4): pre-gain, bass boost and treble boost, in dB.
    @Published var eqPreamp = 0.0 { didSet { applyEQ(); saveSettings() } }
    @Published var eqBass = 0.0 { didSet { applyEQ(); saveSettings() } }
    @Published var eqTreble = 0.0 { didSet { applyEQ(); saveSettings() } }
    /// The 10 band gains plus the bass boost (two lowest bands) and treble boost (two highest bands), limited to +-12 dB.
    /// 3.0.18: band gains while an equalizer slider is being dragged: sent to the audio but not published (see previewVolume).
    private var tunePreview: (preamp: Double, bass: Double, treble: Double)?
    private var tunePreamp: Double { tunePreview?.preamp ?? eqPreamp }
    private var tuneBass: Double { tunePreview?.bass ?? eqBass }
    private var tuneTreble: Double { tunePreview?.treble ?? eqTreble }
    /// kind: 0 preamp, 1 bass, 2 treble. Same idea as previewGains.
    func previewTune(_ kind: Int, _ value: Double) {
        guard value.isFinite else { return }
        var t: (preamp: Double, bass: Double, treble: Double) = tunePreview ?? (preamp: eqPreamp, bass: eqBass, treble: eqTreble)
        switch kind { case 0: t.preamp = min(12, max(-12, value)); case 1: t.bass = min(9, max(0, value)); default: t.treble = min(9, max(0, value)) }
        tunePreview = t; applyEQ()
    }
    func commitTune(_ kind: Int, _ value: Double) {
        tunePreview = nil
        guard value.isFinite else { applyEQ(); return }
        switch kind {
        case 0: let v = min(12, max(-12, value)); if v != eqPreamp { eqPreamp = v } else { applyEQ() }
        case 1: let v = min(9, max(0, value)); if v != eqBass { eqBass = v } else { applyEQ() }
        default: let v = min(9, max(0, value)); if v != eqTreble { eqTreble = v } else { applyEQ() }
        }
    }
    private var gainsPreview: [Double]?
    func previewGains(_ values: [Double]) { guard values.count == 10 else { return }; gainsPreview = values; applyEQ() }
    func commitGains(_ values: [Double]) { gainsPreview = nil; if values.count == 10, values != gains { gains = values } else { applyEQ() } }
    var effectiveGains: [Double] {
        let base = gainsPreview ?? gains
        var out = base.count == 10 ? base : Array(repeating: 0, count: 10)
        out[0] += tuneBass; out[1] += tuneBass * 0.6
        out[8] += tuneTreble * 0.6; out[9] += tuneTreble
        return out.map { min(12, max(-12, $0)) }
    }
    @Published private(set) var queueIDs: [UUID] = [] { didSet { if !sessionRestoring { schedulePersistSession() } } }
    /// 3.4.8: cambia cada vez que alguien reproduce eligiendo una LISTA (play(_:in:)). Yax IA lo usa para saber
    /// si la reproducción sigue siendo la suya o si el usuario eligió otra cosa.
    @Published private(set) var playContext = UUID()
    @Published private(set) var shuffledUpcoming: [UUID] = [] { didSet { if !sessionRestoring { schedulePersistSession() } } }
    private let directory: URL
    private let indexURL: URL
    /// 4.0.0 build 1: favorito por id de canción. Es la fuente de verdad de las estrellas; el índice
    /// grande solo las copia. Se carga antes de aplicarse sobre `songs`.
    private var favoriteStore: [String: Bool] = [:]
    private var favoriteStoreURL: URL { directory.appendingPathComponent("favorites.json") }
    private func persistFavoriteStore() {
        // 0.6.3: se escribe desde una copia (otro hilo puede estar leyendo el almacén en ese momento)
        // y si la escritura falla se reintenta una vez; antes un `try?` se tragaba el fallo y la
        // estrella desaparecía al reabrir sin ningún aviso.
        let snapshot = favoriteStore
        guard let raw = try? JSONEncoder().encode(snapshot) else { return }
        if (try? raw.write(to: favoriteStoreURL, options: .atomic)) == nil {
            try? raw.write(to: favoriteStoreURL, options: .atomic)
        }
    }
    private let lanes = [AudioLane(), AudioLane()]
    // 0.5.13: vocal-reduction control removed; word-synced lyrics remain.
    private var active = 0
    private var incoming: Int?
    private var fadeLength = 0.0
    private var fadeProgress = 0.0
    private var played: Set<UUID> = []
    /// 2.6.5: the songs YOU put next ("Cola"). They play before the normal list ("Tu lista de reproducción") and never change its order.
    @Published private(set) var userQueue: [UUID] = [] { didSet { if !sessionRestoring { schedulePersistSession() } } }
    /// The last song that came from the normal list. After a song from "Cola" the list continues from here.
    private var listAnchor: UUID?
    private var history: [UUID] = [] { didSet { historyChanges &+= 1 } }
    /// 3.0.18: `history` feeds homeHistory (Inicio's recent row) but is not @Published. This counter publishes every change to it
    /// so ContentView's change filter (LibraryChangeGate) still refreshes that row exactly when it used to.
    @Published private(set) var historyChanges = 0
    private var suppressHistoryPush = false
    /// 3.4.8: canciones que quedaron DELANTE al ir hacia atrás (la última es la siguiente). Antes «anterior» solo sacaba de `history`
    /// y la canción que se dejaba no se guardaba en ningún sitio: al volver adelante `candidate()` cogía otra (el siguiente del
    /// aleatorio o de la lista) y la que estaba delante desaparecía. Cualquier reproducción elegida a mano vacía esta pila.
    @Published private(set) var forwardStack: [UUID] = [] { didSet { if !sessionRestoring { schedulePersistSession() } } }
    /// Lo que «siguiente» volverá a reproducir tras ir hacia atrás, en el orden en que sonará (la próxima primero).
    var forwardSongs: [Song] {
        if online.isActive && savedOnlineID == nil { return [] }
        return forwardStack.reversed().compactMap { id in id == currentID ? nil : song(withID: id) }
    }
    private var navigatingBack = false
    /// 2.6.3: records the song that was playing before a jump, so the queue can show the last 3.
    private func pushHistory(_ id: UUID?) {
        guard let id, history.last != id else { return }
        history.append(id)
        if history.count > 60 { history.removeFirst(history.count - 60) }
    }
    /// Up to 3 songs played before the current one, oldest first. Works for library songs and for streaming lists.
    var recentHistory: [Song] {
        if online.isActive && savedOnlineID == nil {
            return online.previousTracks(limit: 3).map { Self.transientSong($0) }
        }
        var result: [Song] = []
        for id in history.reversed() {
            guard id != currentID, !result.contains(where: { $0.id == id }), let found = song(withID: id) else { continue }
            result.append(found)
            if result.count == 3 { break }
        }
        return result.reversed()
    }
    /// b156 (BUILD 4, punto 2): «Historial» de la cola (hasta 40 canciones ya sonadas, la más antigua primero).
    var queueHistory: [Song] {
        if online.isActive && savedOnlineID == nil {
            return online.previousTracks(limit: 40).map { Self.transientSong($0) }
        }
        var result: [Song] = []
        for id in history.reversed() {
            guard id != currentID, !result.contains(where: { $0.id == id }), let found = song(withID: id) else { continue }
            result.append(found)
            if result.count == 40 { break }
        }
        return result.reversed()
    }
    /// b216: quitar UNA canción del historial (deslizando); solo canciones de la biblioteca (el historial del streaming no se edita una a una).
    func removeFromHistory(_ id: UUID) {
        history.removeAll { $0 == id }
        historyChanges &+= 1
    }
    func clearQueueHistory() {
        history = []
        online.clearPreviousTracks()
        historyChanges &+= 1
    }
    /// 3.0.0 Alpha 11: historial reciente para la pantalla de Inicio (la cola solo enseña 3).
    /// Sin canciones efímeras del streaming: las descargadas sí salen.
    var homeHistory: [Song] {
        var result: [Song] = []
        if let current = currentSong, current.onlineTrack == nil { result.append(current) }
        for id in history.reversed() {
            guard !result.contains(where: { $0.id == id }), let found = song(withID: id), found.onlineTrack == nil else { continue }
            result.append(found)
            if result.count == 12 { break }
        }
        return result
    }
    private var timer: Timer?
    private var lastNowPlayingUpdate = 0.0
    private var observers: [NSObjectProtocol] = []
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var prepared = false
    private var preparationTask: Task<Void, Never>?
    var currentSong: Song? { currentID.flatMap { song(withID: $0) } ?? (onlineSong?.id == currentID ? onlineSong : nil) }
    var queuedSongs: [Song] {
        return queueIDs.compactMap { song(withID: $0) }
    }

    // This is the same stored sequence candidate() consumes, never a UI-only shuffle.
    var playbackQueue: [Song] {
        if online.isActive && savedOnlineID == nil {
            return online.remaining.enumerated().map { position, track in position == 0 ? (onlineSong ?? Self.transientSong(track)) : Self.transientSong(track) }
        }
        guard shuffle else { return queuedSongs }
        let ids = currentID.map { [$0] } ?? []
        return (ids + (repeatMode == .one ? [] : shuffledUpcoming)).compactMap { song(withID: $0) }
    }
    /// 3.0.0 Beta 1 (build 61): cache de miniaturas en Caches (NO toca la carpeta de datos Musix;
    /// si el sistema la purga se reconstruye sola).
    private var thumbDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MusixThumbs", isDirectory: true)
    }
    /// Finish all saved thumbnails before the startup gate opens. Decode off main,
    /// then publish once, rather than repainting the mounted screens for each batch.
    private func loadArtworkForStartup() async {
        var items: [(id: UUID, url: URL, isPlaylist: Bool)] = []
        for song in songs {
            if let name = song.artworkFilename {
                items.append((song.id, directory.appendingPathComponent(name), false))
            }
        }
        for list in playlists {
            if let name = list.artworkFilename {
                items.append((list.id, directory.appendingPathComponent(name), true))
            }
        }
        let thumbs = thumbDirectory
        let inputs = items
        let loaded: [(UUID, UIImage?, Bool)] = await Task.detached(priority: .userInitiated) {
            inputs.map { ($0.id, ArtworkImage.cachedLoad(url: $0.url, thumbs: thumbs, maxPixel: 420), $0.isPlaylist) }
        }.value
        var newArt = artwork
        var newLists = playlistArtwork
        for (id, image, isPlaylist) in loaded {
            guard let image else { continue } // A missing cover uses the existing placeholder.
            if isPlaylist { newLists[id] = image } else { newArt[id] = image }
        }
        artwork = newArt
        playlistArtwork = newLists
        Diagnostics.log("ARRANQUE caratulas terminadas \(loaded.count)")
    }
    private func smartShuffled(_ ids: [UUID]) -> [UUID] {
        let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var known: [Song] = []
        var unknown: [UUID] = []
        for id in ids {
            if let song = byID[id] { known.append(song) } else { unknown.append(id) }
        }
        return ListeningStats.shared.weightedOrder(known).map { $0.id } + unknown.shuffled()
    }
    /// b209 (BUILD 11): al importar un vídeo desde Archivos se guarda también el vídeo original (<id>.video.<ext>) junto al audio,
    /// para poder elegir en el reproductor entre ver el vídeo o la carátula parada. Los vídeos importados ANTES de b209 solo tienen audio.
    func videoFileURL(for song: Song) -> URL? {
        guard song.isVideo == true, song.onlineTrack == nil else { return nil }
        for ext in Self.videoExtensions.sorted() {
            let url = directory.appendingPathComponent(song.id.uuidString + ".video." + ext)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }
    /// b213: para vídeos importados antes de b209 (sin copia del vídeo): el usuario elige otra vez el archivo y se guarda junto al audio.
    func attachVideo(_ url: URL, to song: Song) async -> Bool {
        let ext = url.pathExtension.lowercased()
        guard Self.videoExtensions.contains(ext) else { return false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        removeVideoCopies(song.id)
        let target = directory.appendingPathComponent(song.id.uuidString + ".video." + ext)
        let copied: Bool = await Task.detached(priority: .utility) { (try? FileManager.default.copyItem(at: url, to: target)) != nil }.value
        return copied
    }
    func removeVideoCopies(_ id: UUID) {
        for ext in Self.videoExtensions { try? FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString + ".video." + ext)) }
    }
    func fileURL(for song: Song) -> URL? {
        song.onlineTrack == nil ? directory.appendingPathComponent(song.filename) : nil
    }
    func mixOverride(from: UUID, to: UUID) -> MixOverride? {
        mixOverrides[from.uuidString + ">" + to.uuidString]
    }
    func setMixOverride(from: UUID, to: UUID, style: MixStyle?, seconds: Double?) {
        let key = from.uuidString + ">" + to.uuidString
        var value = mixOverrides[key] ?? MixOverride()
        if let style { value.style = style }
        if let seconds { value.seconds = seconds }
        if value.style == .auto && value.seconds == 0 && value.startFromEnd == nil { mixOverrides.removeValue(forKey: key) } else { mixOverrides[key] = value }
        if let raw = try? JSONEncoder().encode(mixOverrides) { UserDefaults.standard.set(raw, forKey: "mixOverrides") }
    }
    /// 2.7.2 Mixes: the mix point marked with the editor handle (seconds before the end of the leaving
    /// song). nil goes back to automatic (phrase-snapped). Saved with the pair, like style and length.
    func setMixStartPoint(from: UUID, to: UUID, startFromEnd: Double?) {
        let key = from.uuidString + ">" + to.uuidString
        var value = mixOverrides[key] ?? MixOverride()
        value.startFromEnd = (startFromEnd ?? 0) > 0 ? startFromEnd : nil
        if value.style == .auto && value.seconds == 0 && value.startFromEnd == nil { mixOverrides.removeValue(forKey: key) } else { mixOverrides[key] = value }
        if let raw = try? JSONEncoder().encode(mixOverrides) { UserDefaults.standard.set(raw, forKey: "mixOverrides") }
    }
    func clearMixOverrides() {
        mixOverrides = [:]
        UserDefaults.standard.removeObject(forKey: "mixOverrides")
    }
    /// 2.7.0: the custom EQ/volume of one transition, or nil when it was never edited.
    func mixShape(from: UUID, to: UUID) -> MixShape? {
        mixShapes[from.uuidString + ">" + to.uuidString]
    }
    /// 2.7.0: save (or clear, with nil or an all-default shape) the custom EQ/volume of one transition.
    func setMixShape(from: UUID, to: UUID, shape: MixShape?) {
        let key = from.uuidString + ">" + to.uuidString
        if let shape, shape != MixShape() { mixShapes[key] = shape } else { mixShapes.removeValue(forKey: key) }
        if let raw = try? JSONEncoder().encode(mixShapes) { UserDefaults.standard.set(raw, forKey: "mixShapes") }
    }
    func clearMixShapes() {
        mixShapes = [:]
        UserDefaults.standard.removeObject(forKey: "mixShapes")
    }
    func analyzeAllForMix() {
        for song in songs where song.onlineTrack == nil {
            MixAnalysis.shared.ensure(song, url: fileURL(for: song))
        }
    }
    /// Analyse the current and next local songs ahead of the transition.
    private func prepareMix() {
        guard mixEnabled else { return }
        if let song = currentSong { MixAnalysis.shared.ensure(song, url: fileURL(for: song)) }
        if let song = candidate() { MixAnalysis.shared.ensure(song, url: fileURL(for: song)) }
        // 2.7.0 beta 4: the beat grid also drives the 8-bar phrase start of the NORMAL styles, so analyze with Mix on, not only Mix+.
        if let song = currentSong { MixBeatStore.shared.ensure(song, url: fileURL(for: song)) }
        if let song = candidate() { MixBeatStore.shared.ensure(song, url: fileURL(for: song)) }
    }
    private func mixPlan(to next: Song) -> MixPlan {
        guard mixEnabled else { return MixPlan(style: .fade, seconds: crossfadeSeconds) }
        var style = mixStyle
        var seconds = mixSeconds
        var fixedSeconds = 0.0
        if let current = currentSong, let pair = mixOverride(from: current.id, to: next.id) {
            if pair.style != .auto { style = pair.style }
            fixedSeconds = pair.seconds
        }
        if fixedSeconds > 0 { seconds = fixedSeconds }
        // A length chosen by the user (3 to 20 s) wins over the style's own length; a per-transition length wins over both.
        let chosen = fixedSeconds > 0 ? fixedSeconds : (mixSecondsAuto ? 0 : mixSeconds)
        if style == .auto, let current = currentSong {
            let plan = MixAnalysis.shared.autoPlan(from: current.id, to: next.id, fallbackSeconds: seconds)
            return MixPlan(style: plan.style, seconds: chosen > 0 ? chosen : plan.seconds)
        }
        if style != .auto, mixSecondsAuto, fixedSeconds == 0 { return MixPlan(style: style, seconds: MixAnalysis.seconds(for: style, fallback: seconds)) }
        return MixPlan(style: style == .auto ? .fade : style, seconds: seconds)
    }
    private func prepareShuffleCycleIfNeeded() {
        guard shuffle, shuffledUpcoming.isEmpty, repeatMode == .all else { return }
        shuffledUpcoming = smartShuffled(queueIDs.filter { $0 != currentID })
        if let currentID, queueIDs.contains(currentID) { shuffledUpcoming.append(currentID) }
    }
    private func didSelectShuffleSong(_ id: UUID) {
        guard shuffle else { return }
        shuffledUpcoming.removeAll { $0 == id }
        prepareShuffleCycleIfNeeded()
    }

    init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Musix", isDirectory: true)
        indexURL = directory.appendingPathComponent("library.json")
        Self.migrateDownloadsCopyFolder()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: indexURL.path) {
                let saved = try JSONDecoder().decode(LibraryIndex.self, from: Data(contentsOf: indexURL))
                songs = saved.songs; playlists = saved.playlists
            }
            // 4.0.0 build 1: cargar las estrellas; la primera vez se siembran desde el índice para no
            // perder ninguna, y a partir de ahí este archivo manda.
            if let raw = try? Data(contentsOf: favoriteStoreURL), let storedFavs = try? JSONDecoder().decode([String: Bool].self, from: raw) {
                favoriteStore = storedFavs
            } else {
                var seed: [String: Bool] = [:]
                for song in songs where song.favorite == true { seed[song.id.uuidString] = true }
                favoriteStore = seed
                persistFavoriteStore()
            }
            // 0.6.3: antes esta línea asignaba `songs` a sí mismo (no hacía nada) y un índice
            // escrito por una versión antigua dejaba las estrellas invisibles hasta el primer toque.
            // Ahora se reaplican de verdad y las que existan en el índice pero falten en el almacén
            // se dan de alta (las que el almacén tiene a false se respetan y no se resucitan).
            if !favoriteStore.isEmpty {
                var restored = songs
                for i in restored.indices {
                    if let fav = favoriteStore[restored[i].id.uuidString] { restored[i].favorite = fav }
                }
                if restored != songs { songs = restored }
            }
            var backfill = favoriteStore
            for song in songs where song.favorite == true && backfill[song.id.uuidString] == nil {
                backfill[song.id.uuidString] = true
            }
            if backfill != favoriteStore { favoriteStore = backfill; persistFavoriteStore() }
        } catch { errorMessage = LF("No se pudo abrir la biblioteca. %@", error.localizedDescription) }
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "crossfadeEnabled") != nil { crossfadeEnabled = defaults.bool(forKey: "crossfadeEnabled") }
        if defaults.object(forKey: "crossfadeSeconds") != nil { crossfadeSeconds = min(15, max(1, defaults.double(forKey: "crossfadeSeconds"))) }
        // Beta 4: these settings now survive closing the app or restarting the phone. (Property observers do not run inside init, so each value is also stored when it changes.)
        shuffle = defaults.bool(forKey: "shuffleOn")
        if let raw = defaults.string(forKey: "repeatMode"), let mode = RepeatMode(rawValue: raw) { repeatMode = mode }
        if defaults.object(forKey: "playerVolume") != nil { volume = min(1, max(0, defaults.double(forKey: "playerVolume"))) }
        mixEnabled = defaults.bool(forKey: "mixEnabled")
        if let raw = defaults.string(forKey: "mixStyle"), let style = MixStyle(rawValue: raw) { mixStyle = style }
        if defaults.object(forKey: "mixIntensity") != nil { mixIntensity = min(1.6, max(0.25, defaults.double(forKey: "mixIntensity"))) }
        if defaults.object(forKey: "mixLimiter") != nil { mixLimiter = defaults.bool(forKey: "mixLimiter") }
        if defaults.object(forKey: "mixBoostCap") != nil { mixBoostCap = min(12, max(0, defaults.double(forKey: "mixBoostCap"))) }
        if defaults.object(forKey: "mixSeconds") != nil { mixSeconds = min(20, max(3, defaults.double(forKey: "mixSeconds"))) }
        if defaults.object(forKey: "mixSecondsAuto") != nil { mixSecondsAuto = defaults.bool(forKey: "mixSecondsAuto") }
        if let raw = defaults.data(forKey: "mixOverrides"), let saved = try? JSONDecoder().decode([String: MixOverride].self, from: raw) { mixOverrides = saved }
        if let raw = defaults.data(forKey: "mixShapes"), let saved = try? JSONDecoder().decode([String: MixShape].self, from: raw) { mixShapes = saved }
        playBias = PlayBiasStore.load()
        eqEnabled = defaults.bool(forKey: "eqEnabled")
        if let saved = defaults.array(forKey: "gains") as? [Double] {
            if saved.count == 10 { gains = saved.map { min(12, max(-12, $0)) } }
            else if saved.count == 5 {
                // Old 5-band curve: spread it over the 10 new bands (60 Hz ... 16 kHz).
                let at: [Double] = [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 4]
                gains = at.map { position in
                    let lower = Int(position), upper = min(4, lower + 1)
                    let t = position - Double(lower)
                    return min(12, max(-12, saved[lower] * (1 - t) + saved[upper] * t))
                }
            }
        }
        if defaults.object(forKey: "eqPreamp") != nil { eqPreamp = min(12, max(-12, defaults.double(forKey: "eqPreamp"))) }
        if defaults.object(forKey: "eqBass") != nil { eqBass = min(9, max(0, defaults.double(forKey: "eqBass"))) }
        if defaults.object(forKey: "eqTreble") != nil { eqTreble = min(9, max(0, defaults.double(forKey: "eqTreble"))) }
        restoreEQPersisted()
        loadEQVersions()
        loadSleepSettings()
        applyEQ()
        refreshRoute()
        setupRemoteControls()
        online.onEnded = { [weak self] in
            guard let self else { return }
            if self.sleepAfterSong { self.finishSleep(); return }
            if self.savedOnlineID != nil {
                if let song = self.candidate() {
                    if YaxDJ.shared.interceptStart(song, library: self) { return } // 3.4.4: Yax habla ANTES
                    self.internalAdvance = true; self.play(song); self.internalAdvance = false
                } else { self.online.pause() }
            } else if let id = self.userQueue.first, let queued = self.song(withID: id) { self.internalAdvance = true; self.play(queued); self.internalAdvance = false
            } else { self.online.next() }
        }
        // b217: el Mix de streaming no adelanta solo cuando hay una canción local «A Cola»
        // esperando o el temporizador de sueño («al acabar esta canción») está armado: esos
        // casos los manda onEnded, como hasta ahora.
        online.mixAdvanceGate = { [weak self] in
            guard let self else { return true }
            return self.userQueue.isEmpty && !self.sleepAfterSong
        }
        online.$wantsPlaying.sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            Task { @MainActor [weak self] in self?.publishActivity() }
        }.store(in: &onlineBindings)
        online.$isPlaying.sink { [weak self] value in
            guard let self, self.onlineMirrored else { return }; self.isPlaying = value
        }.store(in: &onlineBindings)
        online.clock.$elapsed.sink { [weak self] value in
            guard let self, self.onlineMirrored else { return }; self.elapsed = value
        }.store(in: &onlineBindings)
        online.clock.$duration.sink { [weak self] value in
            guard let self, self.onlineMirrored else { return }; self.duration = value
        }.store(in: &onlineBindings)
        online.$error.sink { [weak self] message in
            guard let self, self.onlineMirrored, let message else { return }; self.errorMessage = message
        }.store(in: &onlineBindings)
        online.$track.sink { [weak self] track in
            guard let self, self.savedOnlineID == nil else { return }
            if let track {
                if let existing = self.onlineSong, let current = existing.onlineTrack, current.id == track.id, current.source == track.source {
                    // Same stream as the mirrored one: make sure the selection points at it (it may have been left on a saved song).
                    if self.currentID != existing.id { self.currentID = existing.id; self.elapsed = 0; self.duration = track.seconds ?? 0 }
                    return
                }
                if let old = self.onlineSong { self.artwork.removeValue(forKey: old.id) }
                let song = Self.transientSong(track)
                self.onlineSong = song; self.currentID = song.id
                self.elapsed = 0; self.duration = track.seconds ?? 0
            } else if let old = self.onlineSong {
                self.artwork.removeValue(forKey: old.id)
                self.onlineSong = nil
                if self.currentID == old.id { self.currentID = nil }
                self.isPlaying = false; self.elapsed = 0; self.duration = 0
                // Track changes pass through nil for a moment; only clear the system info if nothing new starts.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    guard let self, !self.online.isActive, !RadioPlayer.shared.isActive, self.currentID == nil else { return }
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                    MPNowPlayingInfoCenter.default().playbackState = .stopped
                }
            }
        }.store(in: &onlineBindings)
        online.$status.sink { [weak self] value in
            guard let self else { return }; self.onlineStatus = self.onlineMirrored ? value : ""
        }.store(in: &onlineBindings)
        online.$cover.sink { [weak self] image in
            guard let self, let id = self.savedOnlineID ?? self.onlineSong?.id, let image else { return }
            self.artwork[id] = image
            self.syncActivityIfCurrent(id)
        }.store(in: &onlineBindings)
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // The online AVPlayer may already have paused itself, so use the user's last intent for it.
                    // 3.2 beta: while a live radio is the active source, the library neither pauses nor schedules a resume (no double engines).
                    if RadioPlayer.shared.isActive { self.resumeAfterInterruption = false; return }
                    self.resumeAfterInterruption = self.online.isActive ? self.online.wantsPlaying : self.isPlaying
                    self.pause()
                }
            } else if type == AVAudioSession.InterruptionType.ended.rawValue {
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                if options & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0 {
                    Task { @MainActor [weak self] in
                        guard let self, self.resumeAfterInterruption else { return }
                        self.resumeAfterInterruption = false; self.resume()
                    }
                } else { Task { @MainActor [weak self] in self?.resumeAfterInterruption = false; self?.resyncPlaybackState(); self?.settleAfterRemote() } }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.resyncPlaybackState() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor [weak self] in self?.refreshRoute(); self?.applyEQ() }
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                Task { @MainActor [weak self] in self?.pause() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyEQ()
                guard let self, !self.online.isActive, self.isPlaying else { return }
                if !self.lanes[self.active].engine.isRunning { self.pause() } else { self.updateNowPlaying() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pause()
                self?.errorMessage = L("El sistema de audio se reinició. Cierra y vuelve a abrir Musyx.")
            }
        })
    }
    private func save(_ list: [Song]? = nil) throws {
        // 4.0.0 build 1: el índice nunca escribe una estrella distinta de la del almacén de favoritos.
        // 0.6.3: se lee el almacén UNA vez en una copia; algunos guardados llegan de segundo plano
        // (descargas, carátulas) y antes leían el diccionario mientras el hilo principal lo mutaba.
        var output = list ?? songs
        let store = favoriteStore
        if !store.isEmpty {
            for i in output.indices {
                if let fav = store[output[i].id.uuidString] { output[i].favorite = fav }
            }
        }
        try JSONEncoder().encode(LibraryIndex(songs: output, playlists: playlists)).write(to: indexURL, options: .atomic)
    }
    /// Corrección 2: al arrastrar un deslizador del ecualizador esto se llamaba decenas de veces por segundo y cada
    /// llamada escribía un archivo y 8 ajustes en disco. Ahora el audio se aplica al instante (applyEQ, como siempre)
    /// pero la escritura espera a que pases un tercio de segundo sin tocar: se escribe una sola vez al final.
    private var settingsSaveTask: Task<Void, Never>?
    private func saveSettings() {
        settingsSaveTask?.cancel()
        settingsSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self else { return }
            self.writeSettings()
        }
    }
    private func writeSettings() {
        let d = UserDefaults.standard
        let snap = EQSnapshot(enabled: eqEnabled, gains: gains, preamp: eqPreamp, bass: eqBass, treble: eqTreble, date: Date())
        if let raw = try? JSONEncoder().encode(snap) { try? raw.write(to: eqSnapshotURL, options: .atomic) }
        d.set(crossfadeEnabled, forKey: "crossfadeEnabled"); d.set(crossfadeSeconds, forKey: "crossfadeSeconds")
        d.set(Date(), forKey: "eqSavedAt")
        d.set(eqEnabled, forKey: "eqEnabled"); d.set(gains, forKey: "gains")
        d.set(eqPreamp, forKey: "eqPreamp"); d.set(eqBass, forKey: "eqBass"); d.set(eqTreble, forKey: "eqTreble")
    }
    private func applyEQ() {
        let gainsNow = effectiveGains
        for lane in lanes { lane.preamp = tunePreamp; lane.baseGains = gainsNow; lane.baseEnabled = eqEnabled; lane.applyEQ(gains: gainsNow, enabled: eqEnabled) }
    }
    /// 2.6.7: the equalizer is also written to its own file, and re-applied when the app leaves and returns, so it does not depend on one store.
    /// 2.8.0: both stores are dated and the NEWEST wins (an update could leave the EQ off: the two stores disagreed
    /// and the older one won). Snapshots saved by older versions have no date and count as the oldest.
    private struct EQSnapshot: Codable { var enabled: Bool; var gains: [Double]; var preamp: Double; var bass: Double; var treble: Double; var date: Date? }
    private var eqSnapshotURL: URL { directory.appendingPathComponent("eq-state.json") }
    func persistEQNow() {
        settingsSaveTask?.cancel()
        writeSettings()
        let snap = EQSnapshot(enabled: eqEnabled, gains: gains, preamp: eqPreamp, bass: eqBass, treble: eqTreble, date: Date())
        if let raw = try? JSONEncoder().encode(snap) { try? raw.write(to: eqSnapshotURL, options: .atomic) }
    }
    func reapplyEQ() { applyEQ() }
    private func restoreEQPersisted() {
        let defaults = UserDefaults.standard
        let hasDefaults = defaults.object(forKey: "eqEnabled") != nil
        // 2.8.0: on a fresh install the equalizer starts ON (it stays where you leave it from then on).
        if !hasDefaults { eqEnabled = true }
        guard let raw = try? Data(contentsOf: eqSnapshotURL), let snap = try? JSONDecoder().decode(EQSnapshot.self, from: raw) else { return }
        let defaultsAt = (defaults.object(forKey: "eqSavedAt") as? Date) ?? .distantPast
        let fileAt = snap.date ?? .distantPast
        guard fileAt > defaultsAt || !hasDefaults else { return }
        eqEnabled = snap.enabled
        if snap.gains.count == 10 { gains = snap.gains.map { min(12, max(-12, $0)) } }
        eqPreamp = min(12, max(-12, snap.preamp)); eqBass = min(9, max(0, snap.bass)); eqTreble = min(9, max(0, snap.treble))
    }
    static let eqPresets: [EQPreset] = [
        EQPreset(name: "Plano", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Graves", gains: [6, 4.5, 2, 1, 0, -0.5, -1, -0.5, 0, 0]),
        EQPreset(name: "Voz", gains: [-2, -1.5, -1, 1.5, 4, 3, 2, 0.5, 0, 0]),
        EQPreset(name: "Brillo", gains: [0, -0.5, -1, -0.5, 0, 1, 2, 4, 5, 5]),
        EQPreset(name: "Cálido", gains: [3, 2.5, 2, 1, 0, -0.5, -1, -2.5, -3, -3]),
        EQPreset(name: "Rock", gains: [4, 3, 2, 0, -2, 0, 2, 3.5, 4, 4]),
        EQPreset(name: "Pop", gains: [-1, 0, 1, 2, 3, 2, 1, -0.5, -1, -1]),
        EQPreset(name: "Hip-hop", gains: [6, 5, 3, 1.5, 0, 0.5, 1, 1.5, 2, 2]),
        EQPreset(name: "Electrónica", gains: [5, 4, 2, 0.5, -1, 0.5, 2, 3.5, 4, 4]),
        EQPreset(name: "Clásica", gains: [3, 2, 1, 0, -1, 0.5, 2, 2.5, 3, 3]),
        EQPreset(name: "Acústico", gains: [2, 1.5, 1, 1, 1, 1.5, 2, 2, 2, 2]),
        EQPreset(name: "Menos graves", gains: [-6, -5, -3, -1.5, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Nocturno", gains: [3, 2, 0, -0.5, -1, -1.5, -2, -3.5, -4, -4])
    ]
    func preset(_ name: String) {
        let target = Self.eqPresets.first(where: { $0.name == name })?.gains ?? Array(repeating: 0, count: 10)
        if target != gains || eqBass != 0 || eqTreble != 0 || eqPreamp != 0 { eqBackup = currentEQ(name: L("La que tenías")); persistEQVersions() }
        gains = Self.eqPresets.first(where: { $0.name == name })?.gains ?? Array(repeating: 0, count: 10)
        activeVersionID = nil
        eqEnabled = true
    }
    func addOnline(_ track: OnlineTrack, to playlistID: UUID) {
        saveOnline(track, checkDuplicates: false)
        guard let song = duplicate(of: Self.transientSong(track), in: songs) else { return }
        add(song, to: playlistID)
    }

    func importFiles(_ urls: [URL]) async {
        guard !isImporting else { return }
        isImporting = true
        let progress = ImportState.shared
        progress.begin(total: urls.count)
        defer { isImporting = false; progress.end() }
        var failures: [String] = []
        var pending: [(Song, UIImage?)] = []
        var commitFailed = false
        var lastCommit = Date()
        // Commit small batches. Merge against the CURRENT songs so edits made during import are kept.
        func flush() throws {
            guard !pending.isEmpty else { return }
            let updated = songs + pending.map { $0.0 }
            do { try save(updated) } catch { commitFailed = true; throw error }
            songs = updated
            var thumbs = artwork
            for (song, thumb) in pending { if let thumb { thumbs[song.id] = thumb } }
            artwork = thumbs
            progress.added += pending.count
            pending.removeAll(keepingCapacity: true)
            lastCommit = Date()
        }
        defer {
            // A failed commit never leaves unindexed copies behind.
            for (song, _) in pending {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(song.filename))
                removeVideoCopies(song.id)
                if let cover = song.artworkFilename { try? FileManager.default.removeItem(at: directory.appendingPathComponent(cover)) }
            }
        }
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            progress.starting(url.deletingPathExtension().lastPathComponent)
            var importedCover: UIImage?
            defer { progress.completed(cover: importedCover) }
            let id = UUID()
            let ext = url.pathExtension.lowercased()
            let isVideo = Self.videoExtensions.contains(ext)
            let filename = id.uuidString + (isVideo ? ".m4a" : "." + ext)
            let destination = directory.appendingPathComponent(filename)
            do {
                guard Self.audioExtensions.contains(ext) || isVideo else {
                    throw NSError(domain: "Musix", code: 1, userInfo: [NSLocalizedDescriptionKey: L("Formato no compatible. Usa MP3, M4A, AAC, WAV, AIFF, FLAC, o vídeo MP4, MOV o M4V con audio.")])
                }
                if isVideo {
                    let source = AVURLAsset(url: url)
                    guard let exporter = AVAssetExportSession(asset: source, presetName: AVAssetExportPresetAppleM4A) else {
                        throw NSError(domain: "Musix", code: 6, userInfo: [NSLocalizedDescriptionKey: L("No se pudo extraer el audio de este MP4.")])
                    }
                    exporter.outputURL = destination
                    exporter.outputFileType = .m4a
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        exporter.exportAsynchronously { continuation.resume() }
                    }
                    guard exporter.status == .completed else {
                        throw exporter.error ?? NSError(domain: "Musix", code: 7, userInfo: [NSLocalizedDescriptionKey: L("Este MP4 no contiene audio compatible.")])
                    }
                } else {
                    try await Task.detached(priority: .utility) {
                        try FileManager.default.copyItem(at: url, to: destination)
                    }.value
                }
                let seconds = try await Task.detached(priority: .utility) {
                    let audio = try AVAudioFile(forReading: destination)
                    return Double(audio.length) / audio.processingFormat.sampleRate
                }.value
                guard seconds > 0 else { throw NSError(domain: "Musix", code: 2, userInfo: [NSLocalizedDescriptionKey: L("Archivo vacío.")]) }
                // b209 (BUILD 11): se conserva el vídeo original para poder verlo en el reproductor.
                if isVideo {
                    let videoCopy = directory.appendingPathComponent(id.uuidString + ".video." + ext)
                    try? await Task.detached(priority: .utility) { try FileManager.default.copyItem(at: url, to: videoCopy) }.value
                }
                var info = await Self.readMetadata(url, id: id, directory: directory)
                // A video file has no cover art of its own: use a frame from the video, so the song still gets a cover.
                if isVideo && info.cover == nil, let frame = await Self.videoFrameCover(url, id: id, directory: directory) { info.cover = frame.name; info.image = frame.image }
                let fullImage = info.image
                let thumbnail = await Task.detached(priority: .utility) { ArtworkImage.shrink(fullImage) }.value
                importedCover = thumbnail
                let song = Song(id: id, filename: filename, title: info.title ?? url.deletingPathExtension().lastPathComponent,
                                artist: info.artist ?? "Archivo local", album: info.album, seconds: seconds,
                                artworkFilename: info.cover, favorite: false, genre: info.genre, composer: info.composer,
                                isVideo: isVideo ? true : nil)
                let old = duplicate(of: song, in: songs + pending.map { $0.0 })
                if old != nil { try flush() }
                if let old {
                    let accepted = await acceptDuplicate("\(song.displayTitle) ya está en Canciones. Puede ser la misma canción según título, artistas y duración. ¿Reemplazar la copia de Musyx?")
                    if !accepted {
                        progress.skipped += 1
                        try? FileManager.default.removeItem(at: destination)
                        removeVideoCopies(id)
                        if let cover = info.cover { try? FileManager.default.removeItem(at: directory.appendingPathComponent(cover)) }
                        continue
                    }
                    guard let existingIndex = songs.firstIndex(where: { $0.id == old.id }) else {
                        pending.append((song, thumbnail)); try flush(); continue
                    }
                    let currentOld = songs[existingIndex]
                    var replacement = currentOld
                    replacement.filename = song.filename; replacement.title = song.title; replacement.artist = song.artist
                    replacement.album = song.album; replacement.seconds = song.seconds
                    replacement.artworkFilename = song.artworkFilename ?? currentOld.artworkFilename
                    replacement.onlineTrack = nil; replacement.downloadedKey = nil
                    // b215: al reemplazar una canción ya existente por un vídeo, la copia del vídeo se guardaba con el id NUEVO y la canción (id viejo) no la encontraba: no había opción de verlo.
                    if isVideo {
                        replacement.isVideo = true
                        removeVideoCopies(old.id)
                        try? FileManager.default.moveItem(at: directory.appendingPathComponent(id.uuidString + ".video." + ext), to: directory.appendingPathComponent(old.id.uuidString + ".video." + ext))
                    }
                    var updated = songs
                    if let index = updated.firstIndex(where: { $0.id == old.id }) { updated[index] = replacement }
                    try save(updated); songs = updated
                    if let image = thumbnail { setArtwork(old.id, image) }
                    progress.added += 1
                    if !currentOld.filename.isEmpty { try? FileManager.default.removeItem(at: directory.appendingPathComponent(currentOld.filename)) }
                    fullArtCache.removeAllObjects()
                } else {
                    pending.append((song, thumbnail))
                    if pending.count >= 12 || Date().timeIntervalSince(lastCommit) >= 1 { try flush() }
                    await Task.yield()
                }
            } catch {
                try? FileManager.default.removeItem(at: destination)
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString + "-cover.jpg"))
                if !commitFailed || !pending.contains(where: { $0.0.id == id }) { progress.failed += 1 }
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                if commitFailed { break }
            }
        }
        do { if !commitFailed { try flush() } } catch {
            failures.append(L("No se pudo guardar el último lote: ") + error.localizedDescription)
        }
        if commitFailed { progress.failed += pending.count }
        if !failures.isEmpty {
            let extra = max(0, failures.count - 8)
            errorMessage = failures.prefix(8).joined(separator: "\n\n") + (extra > 0 ? "\n\n+\(extra) errores más" : "")
        }
        // 4.0.0 beta 4 rehecho (punto 10): las recién importadas sin género lo piden a iTunes en
        // segundo plano (así la IA aprende el gusto por género).
        fillMissingGenres()
    }

    /// 4.0.0 beta 4 rehecho (punto 10): rellena el género de las canciones offline que no lo traen
    /// en sus metadatos, pidiéndolo a iTunes (búsqueda pública entity=song) de una en una en segundo
    /// plano. Las que fallan se marcan para no reintentar en este arranque. Guarda cada 10 aciertos.
    private var genreTagTask: Task<Void, Never>?
    /// 4.0.0 b143: true mientras iTunes rellena generos (Inicio muestra «Buscando generos» en vez de nada).
    @Published private(set) var genreFilling = false
    /// 4.0.0 b143: las que iTunes no encontro se recuerdan entre arranques (antes se reintentaban TODAS en cada arranque).
    private var genreMisses: Set<UUID> = {
        Set((UserDefaults.standard.stringArray(forKey: "genre.misses.v3") ?? []).compactMap(UUID.init(uuidString:)))
    }()
    /// b148: ANTES cada canción hacía un recorrido completo de la biblioteca con separación de artistas (regex) y una publicación de
    /// `songs` por canción: O(n²) en el hilo principal (la app se congelaba/era cerrada por el sistema). AHORA: el artista de cada
    /// canción se calcula UNA vez, el género se copia a todas las del mismo artista en UNA sola publicación, y la red solo se
    /// pregunta una vez por artista.
    nonisolated private static func genreArtist(_ song: Song) -> String {
        let shown = song.displayArtist
        let lowered = shown.lowercased()
        // b153: sin artista en las etiquetas ("Archivo local"), se intenta sacar del nombre de archivo ("Artista - Título").
        if shown.isEmpty || ["archivo local", "unknown artist", "artista desconocido", "desconocido"].contains(lowered) {
            return GenreText.fromFilename(song.title)?.artist ?? shown
        }
        return ArtistCredit.names(shown).first ?? shown
    }
    nonisolated private static func genreTitle(_ song: Song) -> String {
        let lowered = song.displayArtist.lowercased()
        if song.displayArtist.isEmpty || ["archivo local", "unknown artist", "artista desconocido", "desconocido"].contains(lowered) {
            return GenreText.fromFilename(song.title)?.title ?? song.displayTitle
        }
        return song.displayTitle
    }
    private struct GenrePlan {
        var artistOf: [UUID: String] = [:]
        var known: [String: String] = [:]
        var queue: [(id: UUID, title: String, artist: String, key: String)] = []
    }
    /// b155: el cálculo pesado (separar artistas con regex de TODA la biblioteca) se hace FUERA del hilo principal sobre una copia.
    nonisolated private static func planGenres(_ snapshot: [Song], misses: Set<UUID>) -> GenrePlan {
        var plan = GenrePlan()
        let local = ArtistCredit.key("Archivo local")
        var seen = Set<String>()
        for song in snapshot where song.onlineTrack == nil {
            let artist = genreArtist(song)
            let key = ArtistCredit.key(artist)
            plan.artistOf[song.id] = key
            if !key.isEmpty, key != local, let genre = song.genre, !genre.isEmpty, plan.known[key] == nil { plan.known[key] = genre }
        }
        for song in snapshot where song.onlineTrack == nil && (song.genre ?? "").isEmpty && !misses.contains(song.id) {
            let key = plan.artistOf[song.id] ?? ""
            if key.isEmpty || key == local { continue }   // sin artista fiable: nunca se pregunta a la red
            guard seen.insert(key).inserted else { continue }
            plan.queue.append((song.id, genreTitle(song), genreArtist(song), key))
        }
        return plan
    }
    /// b155: UNA sola publicación de `songs` por lote (antes una por artista) y guardado limitado, todo con try/catch.
    private func applyGenres(_ pending: [UUID: String]) {
        guard !pending.isEmpty else { return }
        var all = songs
        var changed = false
        for index in all.indices where all[index].onlineTrack == nil && (all[index].genre ?? "").isEmpty {
            if let genre = pending[all[index].id] { all[index].genre = genre; changed = true }
        }
        if changed { songs = all; try? save() }
    }
    func fillMissingGenres() {
        #if MUSYX_VISUAL_TEST
        return
        #else
        guard genreTagTask == nil else { return }
        genreTagTask = Task { [weak self] in
            // El arranque NO espera a esto: se deja pasar un rato antes de empezar y todo corre por lotes, cediendo el hilo.
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            var failedNetwork = false
            if let me = self, !Task.isCancelled {
                // b154: migración única. El género de las ETIQUETAS está mal en muchos archivos: se borran los de canciones locales.
                if !UserDefaults.standard.bool(forKey: "genre.reset.v154") {
                    var cleared = me.songs
                    for index in cleared.indices where cleared[index].onlineTrack == nil { cleared[index].genre = nil }
                    me.songs = cleared
                    try? me.save()
                    me.genreMisses = []
                    UserDefaults.standard.set([String](), forKey: "genre.misses.v3")
                    UserDefaults.standard.set(true, forKey: "genre.reset.v154")
                    await Task.yield()
                }
                guard me.songs.contains(where: { $0.onlineTrack == nil && ($0.genre ?? "").isEmpty && !me.genreMisses.contains($0.id) }) else {
                    me.genreTagTask = nil
                    return
                }
                me.genreFilling = true
                let snapshot = me.songs
                let misses = me.genreMisses
                let plan = await Task.detached(priority: .utility) { Self.planGenres(snapshot, misses: misses) }.value
                // 1) Copia masiva a las canciones cuyo artista ya tiene género (una publicación).
                var copies: [UUID: String] = [:]
                for song in me.songs where song.onlineTrack == nil && (song.genre ?? "").isEmpty {
                    if let key = plan.artistOf[song.id], let genre = plan.known[key] { copies[song.id] = genre }
                }
                me.applyGenres(copies)
                // 2) Red: una consulta por artista, ritmo suave, lotes pequeños.
                var pending: [UUID: String] = [:]
                var lastFlush = Date()
                var missesPerArtist: [String: Int] = [:]
                var done = 0
                for item in plan.queue {
                    if Task.isCancelled || failedNetwork { break }
                    guard let live = self else { return }
                    if let current = live.songs.first(where: { $0.id == item.id }), !(current.genre ?? "").isEmpty { continue }
                    let outcome = await GenreLookup.shared.lookup(title: item.title, artist: item.artist)
                    if Task.isCancelled { break }
                    switch outcome {
                    case .found(let genre):
                        for (id, key) in plan.artistOf where key == item.key { pending[id] = genre }
                    case .notFound:
                        live.genreMisses.insert(item.id)
                        let count = (missesPerArtist[item.key] ?? 0) + 1
                        missesPerArtist[item.key] = count
                        if count >= 2 { for (id, key) in plan.artistOf where key == item.key { live.genreMisses.insert(id) } }
                        UserDefaults.standard.set(live.genreMisses.map(\.uuidString), forKey: "genre.misses.v3")
                    case .networkError:
                        failedNetwork = true
                    }
                    done += 1
                    if pending.count >= 40 || (!pending.isEmpty && Date().timeIntervalSince(lastFlush) > 45) {
                        live.applyGenres(pending); pending = [:]; lastFlush = Date()
                    }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    if done % 10 == 0 { await Task.yield() }
                }
                me.applyGenres(pending)
            }
            self?.genreFilling = false
            self?.genreTagTask = nil
            if failedNetwork {
                try? await Task.sleep(nanoseconds: 90_000_000_000)
                self?.fillMissingGenres()
            }
        }
        #endif
    }
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "aifc", "caf", "flac"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    /// Square-ish frame near the start of a video, saved like any other cover.
    nonisolated private static func videoFrameCover(_ url: URL, id: UUID, directory: URL) async -> (name: String, image: UIImage)? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        let length = (try? await asset.load(.duration).seconds) ?? 0
        let seconds = length.isFinite && length > 2 ? min(length * 0.1, 8) : 0
        guard let result = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else { return nil }
        let full = UIImage(cgImage: result.image)
        let side = min(full.size.width, full.size.height)
        guard side > 0, let cropped = result.image.cropping(to: CGRect(x: (full.size.width - side) / 2, y: (full.size.height - side) / 2, width: side, height: side)),
              let jpeg = UIImage(cgImage: cropped).jpegData(compressionQuality: 0.85) else { return nil }
        let name = id.uuidString + "-cover.jpg"
        do { try jpeg.write(to: directory.appendingPathComponent(name), options: .atomic) } catch { return nil }
        return (name, UIImage(cgImage: cropped))
    }
    private struct Metadata { var title: String?; var artist: String?; var album: String?; var cover: String?; var image: UIImage?; var genre: String?; var composer: String? }
    nonisolated private static func readMetadata(_ url: URL, id: UUID, directory: URL) async -> Metadata {
        let asset = AVURLAsset(url: url); var info = Metadata()
        var items = (try? await asset.load(.commonMetadata)) ?? []
        for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
            if let more = try? await asset.loadMetadata(for: format) { items += more }
        }
        for item in items {
            if item.commonKey == .commonKeyArtwork || item.identifier == .id3MetadataAttachedPicture || item.identifier == .iTunesMetadataCoverArt {
                if info.cover == nil, let data = try? await item.load(.dataValue), let image = ArtworkImage.load(data: data),
                   let jpeg = image.jpegData(compressionQuality: 0.85) {
                    let name = id.uuidString + "-cover.jpg"
                    do { try jpeg.write(to: directory.appendingPathComponent(name), options: .atomic); info.cover = name; info.image = image }
                    catch { /* The song remains usable without artwork. */ }
                }
                continue
            }
            guard let text = try? await item.load(.stringValue), !text.isEmpty else { continue }
            if item.commonKey == .commonKeyTitle { info.title = text }
            if item.commonKey == .commonKeyArtist { info.artist = text }
            if item.commonKey == .commonKeyAlbumName { info.album = text }
            // 3.0.0 Alpha 11.9: género y compositor con identificadores REALES de AVFoundation
            // (la 11.8 usó commonKeyGenre/commonKeyComposer, que NO existen: el espacio «common» no
            // los define — error de compilación reportado por el usuario). Género = ID3 TCON
            // (ContentType) / iTunes ©gen (UserGenre) / QuickTime genre; compositor = ID3 TCOM /
            // iTunes ©wrt / QuickTime composer. Se conserva el primer valor encontrado.
            if info.genre == nil, item.identifier == .id3MetadataContentType || item.identifier == .iTunesMetadataUserGenre || item.identifier == .quickTimeMetadataGenre { info.genre = nil /* b154: el género de las etiquetas se IGNORA (muchas están mal) */ }
            if info.composer == nil, item.identifier == .id3MetadataComposer || item.identifier == .iTunesMetadataComposer || item.identifier == .quickTimeMetadataComposer { info.composer = text }
        }
        return info
    }
    /// Every caller awaits the same complete operation, including re-entry after cancellation.
    func prepareLibrary() async {
        if let preparationTask { await preparationTask.value; return }
        let task = Task { @MainActor in
            await self.prepareMetadata()
            await self.loadArtworkForStartup()
            // Warm the lookup used by the player before the UI becomes interactive.
            if let first = self.songs.first { _ = self.song(withID: first.id) }
            // 4.0.0 beta 4 rehecho (punto 10): géneros que faltan, en segundo plano tras el arranque.
            self.fillMissingGenres()
            Diagnostics.log("ARRANQUE biblioteca lista \(self.songs.count)")
        }
        preparationTask = task
        await task.value
    }
    private func prepareMetadata() async {
        guard !prepared else { return }; prepared = true
        // Beta 4: a song without an embedded cover is checked once, not at every launch (less work, less heat).
        var tried = Set(UserDefaults.standard.stringArray(forKey: "coverTried") ?? [])
        defer { UserDefaults.standard.set(Array(tried), forKey: "coverTried") }
        for original in songs where original.artworkFilename == nil && original.onlineTrack == nil && !tried.contains(original.id.uuidString) {
            tried.insert(original.id.uuidString)
            let info = await Self.readMetadata(directory.appendingPathComponent(original.filename), id: original.id, directory: directory)
            guard let name = info.cover, let index = songs.firstIndex(where: { $0.id == original.id }) else { continue }
            var updated = songs; updated[index].artworkFilename = name
            do { try save(updated); songs = updated; setArtwork(original.id, info.image) }
            catch { errorMessage = error.localizedDescription }
        }
        // 3.0.0 Alpha 11.10: relleno de género/compositor LIGERO y POR LOTES. La 11.8/11.9 hacía un
        // trabajo desmedido aquí: cargaba también la ilustración embebida de cada canción (JPEG incluido)
        // aunque este pase no la usa, y guardaba la biblioteca ENTERA en disco por cada canción con
        // datos. Ahora: lectura de solo texto (sin tocar ilustraciones), una única escritura por lote
        // de 25, y el marcador de progreso se guarda JUNTO con cada lote — una interrupción a lo sumo
        // repite el último lote y jamás marca como leída una canción cuyos metadatos no se guardaron.
        // Las canciones sin esos metadatos quedan marcadas igualmente (ya se intentaron).
        var metaTried = Set(UserDefaults.standard.stringArray(forKey: "metaTried118") ?? [])
        var updated = songs
        var batch: [String] = []
        func flushMeta() {
            guard !batch.isEmpty else { return }
            do { try save(updated); songs = updated } catch { errorMessage = error.localizedDescription }
            metaTried.formUnion(batch)
            UserDefaults.standard.set(Array(metaTried), forKey: "metaTried118")
            batch.removeAll()
            Diagnostics.log("META guardadas \(metaTried.count)")
        }
        for original in songs where original.onlineTrack == nil && original.genre == nil && original.composer == nil && !metaTried.contains(original.id.uuidString) {
            let info = await Self.readMetadataText(directory.appendingPathComponent(original.filename))
            if let index = updated.firstIndex(where: { $0.id == original.id }) {
                if let genre = info.genre, updated[index].genre == nil { updated[index].genre = genre }
                if let composer = info.composer, updated[index].composer == nil { updated[index].composer = composer }
            }
            batch.append(original.id.uuidString)
            if batch.count >= 25 { flushMeta(); await Task.yield() }
        }
        flushMeta()
    }
    /// 3.0.0 Alpha 11.10: lectura de metadatos de SOLO texto (sin cargar ilustraciones) para el
    /// relleno de género/compositor; la lectura ocurre fuera del hilo principal (nonisolated).
    nonisolated private static func readMetadataText(_ url: URL) async -> (genre: String?, composer: String?) {
        let asset = AVURLAsset(url: url)
        var items = (try? await asset.load(.commonMetadata)) ?? []
        for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
            if let more = try? await asset.loadMetadata(for: format) { items += more }
        }
        var genre: String? = nil
        var composer: String? = nil
        for item in items {
            guard let text = try? await item.load(.stringValue), !text.isEmpty else { continue }
            if genre == nil, item.identifier == .id3MetadataContentType || item.identifier == .iTunesMetadataUserGenre || item.identifier == .quickTimeMetadataGenre { genre = nil /* b154: etiquetas ignoradas */ }
            if composer == nil, item.identifier == .id3MetadataComposer || item.identifier == .iTunesMetadataComposer || item.identifier == .quickTimeMetadataComposer { composer = text }
        }
        return (genre, composer)
    }
    /// 4.0.0 build 4: la canción GUARDADA que corresponde a lo que se muestra (por id o, si es online sin guardar, por su referencia).
    func savedMatch(_ song: Song) -> Song? {
        if let live = self.song(withID: song.id) { return live }
        guard let ref = song.onlineTrack else { return nil }
        return songs.first { $0.onlineTrack?.id == ref.id && $0.onlineTrack?.source == ref.source }
    }
    /// Estado de la estrella leído de la canción viva (nunca de la copia que lleva la vista).
    /// b215: la canción guardada que corresponde a `song`: la misma por id, la misma referencia online, o la que ya existe como duplicada (mismo título, artista y duración).
    /// Antes solo se miraba id y referencia online: con un duplicado de otra forma (p. ej. el archivo descargado) la estrella no hacía NADA en silencio.
    private func resolveSaved(_ song: Song) -> Song? {
        if let live = savedMatch(song) { return live }
        guard let ref = song.onlineTrack else { return nil }
        return duplicate(of: Self.transientSong(ref), in: songs)
    }
    func isFav(_ song: Song) -> Bool {
        if let live = resolveSaved(song) { return live.favorite == true }
        return false
    }
    /// Estrella del reproductor: si la canción online aún no está en la biblioteca, se guarda primero y luego se marca (UNA sola pulsación).
    func toggleFavoriteAny(_ song: Song) {
        if let live = resolveSaved(song) { toggleFavorite(live); return }
        guard let ref = song.onlineTrack else { return }
        saveOnline(ref, checkDuplicates: false)
        if let live = resolveSaved(song) { toggleFavorite(live) }
    }
    func toggleFavorite(_ song: Song) {
        // b215: si la copia que llega no está en la biblioteca, se busca la guardada (o se guarda la online) y se marca ESA.
        if !songs.contains(where: { $0.id == song.id }), song.onlineTrack != nil { toggleFavoriteAny(song); return }
        // 0.6.3 (petición suya, punto 1): la estrella se grava PRIMERO en su almacén y SIEMPRE, aunque
        // la canción no esté en `songs` en este instante (una sugerencia de Yax sin añadir, una online
        // aún sin reflejar). Antes el guard se comía el toque en silencio y la estrella no quedaba.
        // 4.0.0 build 4: el valor actual se lee de la canción VIVA de la biblioteca (la copia que llega por parámetro puede estar
        // desfasada en el reproductor o en una fila ya montada y daba la estrella al revés). El almacén solo es la copia de seguridad.
        let liveIndex = songs.firstIndex(where: { $0.id == song.id })
        let current = liveIndex.map { songs[$0].favorite ?? false } ?? (favoriteStore[song.id.uuidString] ?? song.favorite ?? false)
        let newValue = !current
        favoriteStore[song.id.uuidString] = newValue
        persistFavoriteStore()
        guard let index = liveIndex else { return }
        var updated = songs; updated[index].favorite = newValue
        // 4.0.0 build 3: la estrella se ve SIEMPRE (el almacén de favoritos ya la guardó); si falla el índice grande solo se avisa.
        do { try save(updated) } catch { errorMessage = error.localizedDescription }
        songs = updated
        if currentID == song.id { MPRemoteCommandCenter.shared().likeCommand.isActive = newValue }
        // 4.0.0 build 1: la estrella también enseña al recomendador (señal fuerte de gusto).
        ListeningStats.shared.teachFavorite(updated[index], favorite: newValue)
    }
    func createPlaylist(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines); guard !trimmed.isEmpty else { return }
        let old = playlists; playlists.append(Playlist(id: UUID(), name: trimmed, songIDs: []))
        do { try save() } catch { playlists = old; errorMessage = error.localizedDescription }
    }
    /// Musyx Lab 0.1.0: playlist creada desde una lista importada por enlace; solo canciones ya en la biblioteca.
    @discardableResult
    func createImportedPlaylist(name: String, songIDs ids: [UUID]) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<UUID>()
        let unique = ids.filter { seen.insert($0).inserted }
        guard !trimmed.isEmpty, !unique.isEmpty else { return false }
        let old = playlists
        playlists.append(Playlist(id: UUID(), name: trimmed, songIDs: unique))
        do { try save(); return true } catch { playlists = old; errorMessage = error.localizedDescription; return false }
    }
    /// 4.0.0 build 2 (nuevo): guarda la Cola actual como una lista de reproducción, con su orden.
    /// Nombre con fecha y hora («Cola 12 nov · 20:15»); si ya existe, va añadiendo « (2)», « (3)»…
    /// Devuelve el nombre creado, o nil si la cola está vacía (aviso en errorMessage).
    @discardableResult
    func saveQueueAsPlaylist() -> String? {
        var seen = Set<UUID>()
        let ids = userQueue.filter { song(withID: $0) != nil && seen.insert($0).inserted }
        guard !ids.isEmpty else {
            errorMessage = L("La Cola está vacía: añade canciones con «Reproducir a continuación».")
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_ES")
        formatter.dateFormat = "d MMM · HH:mm"
        let base = "Cola " + formatter.string(from: Date())
        var name = base
        var n = 2
        while playlists.contains(where: { $0.name == name }) { name = base + " (\(n))"; n += 1 }
        guard createImportedPlaylist(name: name, songIDs: ids) else { return nil }
        playlistSaveNotice = "Cola guardada: " + name
        return name
    }
    /// Snapshot a group as a real saved playlist, preserving order and avoiding repeated IDs.
    @discardableResult
    func savePersonalizedPlaylist(_ input: [Song]) -> String? {
        let validIDs = Set(songs.map(\.id))
        var seen = Set<UUID>()
        let ids = input.map(\.id).filter { validIDs.contains($0) && seen.insert($0).inserted }
        guard !ids.isEmpty else {
            errorMessage = L("No hay canciones guardadas para añadir a la playlist.")
            return nil
        }
        let defaults = UserDefaults.standard
        let prefix = "playlist personalizada "
        let used = playlists.compactMap { list -> Int? in
            guard list.name.lowercased().hasPrefix(prefix) else { return nil }
            return Int(list.name.dropFirst(prefix.count))
        }
        var number = max(defaults.integer(forKey: "personalizedPlaylistNumber"), used.max() ?? 0) + 1
        let names = Set(playlists.map { $0.name.lowercased() })
        while names.contains(prefix + String(number)) { number += 1 }
        let name = prefix + String(number)
        let old = playlists
        playlists.append(Playlist(id: UUID(), name: name, songIDs: ids))
        do {
            try save()
            defaults.set(number, forKey: "personalizedPlaylistNumber")
            fullArtCache.removeAllObjects()
            playlistSaveNotice = "Playlist guardada: " + name
            return name
        } catch {
            playlists = old
            errorMessage = error.localizedDescription
            return nil
        }
    }
    func add(_ song: Song, to id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        let candidates = playlists[index].songIDs.compactMap { self.song(withID: $0) }
        if let existing = duplicate(of: song, in: candidates) {
            askDuplicate("\(song.displayTitle) ya está en \(playlists[index].name). Reemplazar cambia solo la entrada de esta playlist; no borra la biblioteca.", replace: { [weak self] in
                guard let self, let current = self.playlists.firstIndex(where: { $0.id == id }) else { return }
                let old = self.playlists
                self.playlists[current].songIDs = self.playlists[current].songIDs.map { $0 == existing.id ? song.id : $0 }
                var seen = Set<UUID>()
                self.playlists[current].songIDs = self.playlists[current].songIDs.filter { seen.insert($0).inserted }
                do { try self.save(); self.fullArtCache.removeAllObjects() } catch { self.playlists = old; self.errorMessage = error.localizedDescription }
            })
            return
        }
        let old = playlists; playlists[index].songIDs.append(song.id)
        do { try save(); fullArtCache.removeAllObjects() } catch { playlists = old; errorMessage = error.localizedDescription }
    }
    func remove(_ song: Song, from id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        let old = playlists; playlists[index].songIDs.removeAll { $0 == song.id }
        do { try save(); fullArtCache.removeAllObjects() } catch { playlists = old; errorMessage = error.localizedDescription }
    }
    /// 2.7.8: reordenar canciones de una playlist desde la pantalla Mixes (como en el editor de mezclas de Spotify).
    func moveSong(in playlistID: UUID, from: IndexSet, to: Int) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let old = playlists
        playlists[index].songIDs = Self.moved(playlists[index].songIDs, from: from, to: to)
        do { try save(); fullArtCache.removeAllObjects() } catch { playlists = old; errorMessage = error.localizedDescription }
    }
    /// 2.8.0 Mixes: writes a whole new song order into the playlist (used by "Ordenar por BPM y tono").
    func reorderPlaylist(_ playlistID: UUID, orderedIDs: [UUID]) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let old = playlists
        playlists[index].songIDs = orderedIDs
        do { try save(); fullArtCache.removeAllObjects() } catch { playlists = old; errorMessage = error.localizedDescription }
    }
    /// Persist a candidate before publishing its removal to the list/navigation tree.
    func deletePlaylist(_ id: UUID) {
        guard playlists.contains(where: { $0.id == id }) else { return }
        let remaining = playlists.filter { $0.id != id }
        do {
            try JSONEncoder().encode(LibraryIndex(songs: songs, playlists: remaining))
                .write(to: indexURL, options: .atomic)
            playlists = remaining
            playlistArtwork.removeValue(forKey: id)
            fullArtCache.removeAllObjects()
        } catch { errorMessage = error.localizedDescription }
    }
    func remove(_ song: Song) {
        let updated = songs.filter { $0.id != song.id }; let old = playlists
        for index in playlists.indices { playlists[index].songIDs.removeAll { $0 == song.id } }
        do { try save(updated) } catch { playlists = old; errorMessage = error.localizedDescription; return }
        if currentID == song.id || incoming.flatMap({ lanes[$0].songID }) == song.id { online.stop(); savedOnlineID = nil; stopAll() }
        songs = updated; artwork.removeValue(forKey: song.id); queueIDs.removeAll { $0 == song.id }; userQueue.removeAll { $0 == song.id }
        shuffledUpcoming.removeAll { $0 == song.id }; prepareShuffleCycleIfNeeded()
        if song.onlineTrack == nil { try? FileManager.default.removeItem(at: directory.appendingPathComponent(song.filename)); removeVideoCopies(song.id) }
        if let name = song.artworkFilename { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
    }

    // MARK: Queue (2.6.5)
    /// "Reproducir a continuación": goes to the top of "Cola" (your own list). The normal list is not touched.
    func playNext(_ song: Song) {
        guard song.id != currentID else { return }
        cancelFade()
        if queueIDs.isEmpty { queueIDs = songs.map(\.id) }
        userQueue.removeAll { $0 == song.id }
        userQueue.insert(song.id, at: 0)
        played.remove(song.id)
        Haptics.success()
    }
    /// "Añadir a la cola": goes to the end of "Cola".
    func enqueue(_ song: Song) {
        if queueIDs.isEmpty { queueIDs = songs.map(\.id) }
        if !userQueue.contains(song.id) && song.id != currentID { userQueue.append(song.id) }
        played.remove(song.id)
        Haptics.success()
    }
    /// 4.0.0 beta 4 rehecho (punto 11): aviso antes de que una canción nueva borre la cola manual
    /// («A continuación»). La UI muestra el aviso con tres opciones: Reproducir (sustituye la cola),
    /// Añadir a la cola (la conserva) o Cancelar. Sin cola manual, reproduce directo como siempre.
    struct QueueWipeRequest { let song: Song; let list: [Song]?; var onlineTrack: OnlineTrack? = nil; var onlineList: [OnlineTrack] = [] }
    @Published var pendingQueueWipe: QueueWipeRequest?
    func requestPlay(_ song: Song, in list: [Song]? = nil) {
        guard !userQueue.isEmpty, currentID != song.id else { play(song, in: list); return }
        pendingQueueWipe = QueueWipeRequest(song: song, list: list)
    }
    /// A song from Streaming: it is saved to Canciones as a reference (same as "Añadir a Canciones") and then queued.
    func queueOnline(_ track: OnlineTrack, next: Bool) {
        saveOnline(track, checkDuplicates: false)
        guard let song = duplicate(of: Self.transientSong(track), in: songs) else { return }
        if next { playNext(song) } else { enqueue(song) }
    }
    func removeFromQueue(_ id: UUID) {
        guard id != currentID else { return }
        if incoming.flatMap({ lanes[$0].songID }) == id { cancelFade() }
        if userQueue.contains(id) { userQueue.removeAll { $0 == id }; Haptics.tap(); return }
        queueIDs.removeAll { $0 == id }
        shuffledUpcoming.removeAll { $0 == id }; prepareShuffleCycleIfNeeded()
        Haptics.tap()
    }
    /// 2.6.5: what the list ("Tu lista de reproducción") still has to play: after the current song, or after the last list song while a "Cola" song plays.
    private var listCursor: UUID? {
        if let anchor = listAnchor, queueIDs.contains(anchor) { return anchor }
        return currentID
    }
    var listUpcomingIDs: [UUID] {
        if online.isActive && savedOnlineID == nil { return [] }
        if shuffle { return repeatMode == .one ? [] : shuffledUpcoming.filter { song(withID: $0) != nil } }
        guard let cursor = listCursor, let index = queueIDs.firstIndex(of: cursor) else { return queueIDs.filter { song(withID: $0) != nil } }
        return queueIDs[(index + 1)...].filter { song(withID: $0) != nil }
    }
    var listUpcomingSongs: [Song] {
        if online.isActive && savedOnlineID == nil { return Array(playbackQueue.dropFirst()) }
        return listUpcomingIDs.compactMap { song(withID: $0) }
    }
    var userQueueSongs: [Song] { userQueue.compactMap { song(withID: $0) } }
    private static func moved(_ ids: [UUID], from: IndexSet, to: Int) -> [UUID] {
        let moving = from.sorted().filter { $0 < ids.count }.map { ids[$0] }
        var rest = ids.enumerated().filter { !from.contains($0.offset) }.map { $0.element }
        let destination = max(0, min(rest.count, to - from.filter { $0 < to }.count))
        rest.insert(contentsOf: moving, at: destination)
        return rest
    }
    func moveUserQueue(from: IndexSet, to: Int) {
        let shown = userQueue.filter { song(withID: $0) != nil }
        guard !shown.isEmpty else { return }
        userQueue = Self.moved(shown, from: from, to: to)
        Haptics.select()
    }
    func moveListUpcoming(from: IndexSet, to: Int) {
        guard !(online.isActive && savedOnlineID == nil) else { return }
        let shown = listUpcomingIDs
        guard !shown.isEmpty else { return }
        cancelFade()
        let reordered = Self.moved(shown, from: from, to: to)
        if shuffle { shuffledUpcoming = reordered }
        else {
            let start = listCursor.flatMap { queueIDs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            queueIDs = Array(queueIDs[..<min(start, queueIDs.count)]) + reordered
        }
        Haptics.select()
    }
    /// One step up (-1) or down (+1) inside "Cola" or inside the list. Used by the row menus.
    func nudge(_ id: UUID, inUserQueue: Bool, by delta: Int) {
        let shown = inUserQueue ? userQueue.filter { song(withID: $0) != nil } : listUpcomingIDs
        guard let index = shown.firstIndex(of: id) else { return }
        let target = index + delta
        guard target >= 0, target < shown.count else { return }
        let destination = delta > 0 ? target + 1 : target
        if inUserQueue { moveUserQueue(from: IndexSet(integer: index), to: destination) }
        else { moveListUpcoming(from: IndexSet(integer: index), to: destination) }
    }
    func clearUserQueue() { userQueue = []; Haptics.tap() }
    /// 2.6.0: empties what comes after the current song. The current song keeps playing. (2.6.5: also empties "Cola".)
    func clearUpcoming() {
        guard !(online.isActive && savedOnlineID == nil) else { userQueue = []; return }
        cancelFade()
        queueIDs = currentID.map { [$0] } ?? []
        userQueue = []; shuffledUpcoming = []; listAnchor = currentID; forwardStack = []
        prepareShuffleCycleIfNeeded()
    }
    /// 2.6.0: a file to share for a saved song, named "Artist - Title" instead of its internal id.
    func shareFileURL(for song: Song) -> URL? {
        guard let source = fileURL(for: song), FileManager.default.fileExists(atPath: source.path) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MusixShare", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return nil }
        let clean = { (text: String) in text.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: "-") }
        let name = clean(song.displayArtist + " - " + song.displayTitle) + "." + source.pathExtension
        let target = folder.appendingPathComponent(name)
        do { try FileManager.default.copyItem(at: source, to: target) } catch { return nil }
        return target
    }

    // MARK: Equalizer versions (2.6.0)
    @Published private(set) var eqVersions: [EQVersion] = []
    /// What the equalizer was set to just before the last change of version or preset, so "volver a la que tenías" works.
    @Published private(set) var eqBackup: EQVersion?
    /// 2.6.5: the saved preset the sliders started from, so the screen can offer "Guardar cambios" when they move.
    @Published private(set) var activeVersionID: UUID?
    var activeVersionModified: Bool {
        guard let id = activeVersionID, let version = eqVersions.first(where: { $0.id == id }) else { return false }
        return !eqMatches(version)
    }
    private func currentEQ(name: String) -> EQVersion {
        EQVersion(name: name, gains: gains, preamp: eqPreamp, bass: eqBass, treble: eqTreble, enabled: eqEnabled)
    }
    func eqMatches(_ version: EQVersion) -> Bool {
        version.gains == gains && version.preamp == eqPreamp && version.bass == eqBass && version.treble == eqTreble
    }
    private func persistEQVersions() {
        let d = UserDefaults.standard
        if let raw = try? JSONEncoder().encode(eqVersions) { d.set(raw, forKey: "eqVersions") }
        if let backup = eqBackup, let raw = try? JSONEncoder().encode(backup) { d.set(raw, forKey: "eqBackup") } else { d.removeObject(forKey: "eqBackup") }
    }
    private func loadEQVersions() {
        let d = UserDefaults.standard
        if let raw = d.data(forKey: "eqVersions"), let saved = try? JSONDecoder().decode([EQVersion].self, from: raw) { eqVersions = saved }
        if let raw = d.data(forKey: "eqBackup"), let saved = try? JSONDecoder().decode(EQVersion.self, from: raw) { eqBackup = saved }
    }
    func saveEQVersion(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? LF("Versión %lld", eqVersions.count + 1) : trimmed
        let item = currentEQ(name: label)
        eqVersions.append(item); activeVersionID = item.id; persistEQVersions()
    }
    /// A user preset made from scratch in the editor (or a copy of another one).
    func addEQVersion(_ version: EQVersion) {
        var item = version
        item.gains = item.gains.count == 10 ? item.gains.map { min(12, max(-12, $0)) } : Array(repeating: 0, count: 10)
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if item.name.isEmpty { item.name = LF("Versión %lld", eqVersions.count + 1) }
        eqVersions.append(item); persistEQVersions(); Haptics.success()
    }
    /// Saves the editor's changes over an existing preset. If it is the one in use, the sound follows.
    func replaceEQVersion(_ version: EQVersion) {
        guard let index = eqVersions.firstIndex(where: { $0.id == version.id }) else { return }
        var item = version
        item.gains = item.gains.count == 10 ? item.gains.map { min(12, max(-12, $0)) } : Array(repeating: 0, count: 10)
        item.preamp = min(12, max(-12, item.preamp)); item.bass = min(9, max(0, item.bass)); item.treble = min(9, max(0, item.treble))
        let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        item.name = trimmed.isEmpty ? eqVersions[index].name : trimmed
        let wasActive = activeVersionID == item.id && eqMatches(eqVersions[index])
        eqVersions[index] = item; persistEQVersions()
        if wasActive { applyEQVersion(item) }
        Haptics.success()
    }
    func duplicateEQVersion(_ id: UUID) {
        guard let version = eqVersions.first(where: { $0.id == id }) else { return }
        var copy = version; copy.id = UUID(); copy.name = version.name + L(" (copia)"); copy.date = Date()
        addEQVersion(copy)
    }
    func saveBuiltinPresetCopy(_ name: String) {
        guard let preset = Self.eqPresets.first(where: { $0.name == name }) else { return }
        addEQVersion(EQVersion(name: L(name) + L(" (copia)"), gains: preset.gains, preamp: 0, bass: 0, treble: 0))
    }
    func loadEQVersion(_ version: EQVersion) {
        if !eqMatches(version) { eqBackup = currentEQ(name: L("La que tenías")) }
        applyEQVersion(version)
        activeVersionID = version.id
        persistEQVersions()
    }
    func restoreEQBackup() {
        guard let backup = eqBackup else { return }
        let before = currentEQ(name: L("La que tenías"))
        applyEQVersion(backup)
        eqBackup = eqMatches(before) ? nil : before   // pressing it again goes back and forth
        persistEQVersions()
    }
    private func applyEQVersion(_ version: EQVersion) {
        gains = version.gains.count == 10 ? version.gains.map { min(12, max(-12, $0)) } : Array(repeating: 0, count: 10)
        eqPreamp = min(12, max(-12, version.preamp)); eqBass = min(9, max(0, version.bass)); eqTreble = min(9, max(0, version.treble))
        eqEnabled = true
    }
    func deleteEQVersion(_ id: UUID) { eqVersions.removeAll { $0.id == id }; if activeVersionID == id { activeVersionID = nil }; persistEQVersions(); Haptics.tap() }
    func renameEQVersion(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = eqVersions.firstIndex(where: { $0.id == id }) else { return }
        eqVersions[index].name = trimmed; persistEQVersions()
    }
    func updateEQVersion(_ id: UUID) {
        guard let index = eqVersions.firstIndex(where: { $0.id == id }) else { return }
        var item = currentEQ(name: eqVersions[index].name); item.id = id
        eqVersions[index] = item; persistEQVersions()
    }

    func refreshRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        #if os(macOS)
        let route = outputs.isEmpty ? "Mac" : outputs.map(\.portName).joined(separator: ", ")
        #else
        let route = outputs.isEmpty ? "iPhone" : outputs.map(\.portName).joined(separator: ", ")
        #endif
        if outputRoute != route { outputRoute = route }
    }
    func editSong(_ id: UUID, title: String, artist: String, album: String, imageData: Data?, explicit: Bool? = nil) -> Bool {
        guard let index = songs.firstIndex(where: { $0.id == id }) else { return false }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { errorMessage = L("Pon un título para la canción."); return false }
        var updated = songs
        updated[index].title = title
        updated[index].artist = artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Archivo local" : artist
        updated[index].album = album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : album
        // 4.0.0 build 3: «E» manual. Si coincide con lo que dice la fuente se quita la marca propia.
        if let explicit { updated[index].explicit = (explicit == (updated[index].onlineTrack?.explicit ?? false)) ? nil : explicit }
        var savedImage: UIImage?
        do {
            if let imageData {
                guard let image = ArtworkImage.load(data: imageData), let jpeg = image.jpegData(compressionQuality: 0.85) else {
                    throw NSError(domain: "Musix", code: 8, userInfo: [NSLocalizedDescriptionKey: L("No se pudo abrir la imagen.")])
                }
                let name = UUID().uuidString + "-custom.jpg"
                try jpeg.write(to: directory.appendingPathComponent(name), options: .atomic)
                updated[index].artworkFilename = name; savedImage = image
            }
            try save(updated); songs = updated
            if let savedImage { setArtwork(id, savedImage) }
            syncActivityIfCurrent(id)
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }
    func savePlaylist(id: UUID?, name: String, imageData: Data?) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { errorMessage = L("Pon un nombre para la playlist."); return false }
        let old = playlists
        let existing = id.flatMap { value in playlists.firstIndex { $0.id == value } }
        let listID = id ?? UUID()
        var list = existing.map { playlists[$0] } ?? Playlist(id: listID, name: name, songIDs: [])
        list.name = name
        var savedImage: UIImage?
        do {
            if let imageData {
                guard let image = ArtworkImage.load(data: imageData, maxPixel: 1600), let jpeg = image.jpegData(compressionQuality: 0.95) else {
                    throw NSError(domain: "Musix", code: 9, userInfo: [NSLocalizedDescriptionKey: L("No se pudo abrir la imagen.")])
                }
                let filename = UUID().uuidString + "-playlist.jpg"
                try jpeg.write(to: directory.appendingPathComponent(filename), options: .atomic)
                list.artworkFilename = filename; savedImage = image
            }
            if let existing { playlists[existing] = list } else { playlists.append(list) }
            try save()
            fullArtCache.removeAllObjects()
            if let savedImage { playlistArtwork[listID] = ArtworkImage.shrink(savedImage, to: 600) }
            return true
        } catch { playlists = old; errorMessage = error.localizedDescription; return false }
    }

    private func activateAudio() throws {
        let session = AVAudioSession.sharedInstance()
        // 3.0.18: setCategory ran on every play/pause/skip. It is only needed when the category is not already ours.
        if session.category != .playback || session.mode != .default || !session.categoryOptions.isEmpty { try session.setCategory(.playback, mode: .default) }
        try session.setActive(true)
        refreshRoute()
    }
    func saveOnline(_ original: OnlineTrack, checkDuplicates: Bool = true) {
        let incoming = Self.transientSong(original)
        if let existing = duplicate(of: incoming, in: songs) {
            if checkDuplicates {
                askDuplicate("\(original.title) ya está en Canciones. Reemplazar actualiza los datos de la referencia Online sin borrar un archivo descargado.", replace: { [weak self] in
                    guard let self, let index = self.songs.firstIndex(where: { $0.id == existing.id }) else { return }
                    let old = self.songs; var updated = old
                    updated[index].title = original.title; updated[index].artist = original.artist
                    if updated[index].filename.isEmpty { var ref = original; ref.streamURL = nil; updated[index].onlineTrack = ref }
                    do { try self.save(updated); self.songs = updated } catch { self.errorMessage = error.localizedDescription }
                })
            }
            return
        }
        var reference = original
        // Persist stable identifiers only. Signed media URLs are resolved on every play.
        reference.streamURL = nil
        let song = Song(id: UUID(), filename: "", title: reference.title, artist: reference.artist,
                        album: "Online · " + reference.source.rawValue, seconds: reference.seconds, onlineTrack: reference)
        let updated = songs + [song]
        do { try save(updated); songs = updated } catch { errorMessage = error.localizedDescription; return }
        guard let url = reference.artworkURL else { return }
        Task { [weak self] in
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil; config.httpShouldSetCookies = false
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, _) = try? await session.data(from: url), let image = ArtworkImage.load(data: data),
                  let self, let index = self.songs.firstIndex(where: { $0.id == song.id }), let jpeg = image.jpegData(compressionQuality: 0.85) else { return }
            let filename = song.id.uuidString + "-cover.jpg"
            do {
                try jpeg.write(to: self.directory.appendingPathComponent(filename), options: .atomic)
                var updated = self.songs; updated[index].artworkFilename = filename
                try self.save(updated); self.songs = updated; self.setArtwork(song.id, image)
            } catch { self.errorMessage = error.localizedDescription }
        }
    }
    func cloudOnlineSongs() -> [OnlineCloudSong] {
        songs.filter { $0.filename.isEmpty && $0.onlineTrack != nil }.compactMap { song in
            guard var ref = song.onlineTrack else { return nil }
            ref.streamURL = nil
            return OnlineCloudSong(reference: ref, favorite: song.favorite == true)
        }
    }
    /// Recuperación aditiva de referencias: no borra ni toca archivos descargados del dispositivo.
    func restoreCloudOnlineSongs(_ items: [OnlineCloudSong]) throws {
        var updated = songs
        for item in items {
            var ref = item.reference; ref.streamURL = nil
            guard !ref.id.isEmpty, !ref.title.isEmpty else { continue }
            if let index = updated.firstIndex(where: { $0.filename.isEmpty && $0.onlineTrack?.id == ref.id && $0.onlineTrack?.source == ref.source }) {
                updated[index].favorite = item.favorite
                favoriteStore[updated[index].id.uuidString] = item.favorite
            } else {
                updated.append(Song(id: UUID(), filename: "", title: ref.title, artist: ref.artist,
                                    album: "Online · " + ref.source.rawValue, seconds: ref.seconds, favorite: item.favorite, onlineTrack: ref))
            }
        }
        try save(updated); songs = updated
        // Recupera las carátulas de referencias online, nunca audio ni archivos del otro teléfono.
        let missing = updated.filter { $0.filename.isEmpty && $0.artworkFilename == nil && $0.onlineTrack?.artworkURL != nil }
        Task { [weak self] in
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil; config.httpShouldSetCookies = false
            config.timeoutIntervalForRequest = 12
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            for song in missing {
                guard !Task.isCancelled else { break }
                guard let url = song.onlineTrack?.artworkURL, url.scheme == "https",
                      let (data, response) = try? await session.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 8_000_000,
                      let image = ArtworkImage.load(data: data, maxPixel: 600),
                      let jpeg = image.jpegData(compressionQuality: 0.85),
                      let self, let index = self.songs.firstIndex(where: { $0.id == song.id && $0.filename.isEmpty }) else { continue }
                let filename = song.id.uuidString + "-cover.jpg"
                do {
                    try jpeg.write(to: self.directory.appendingPathComponent(filename), options: .atomic)
                    var current = self.songs; current[index].artworkFilename = filename
                    try self.save(current); self.songs = current; self.setArtwork(song.id, image)
                } catch { continue }
            }
        }
    }
    /// 4.0.0 build 1 (petición suya): la lista de canciones offline (archivo en el teléfono)
    /// como referencias ligeras para la copia. El audio NO sale del dispositivo.
    func cloudOfflineSongs() -> [OfflineCloudSong] {
        songs.filter { !$0.filename.isEmpty }.map {
            OfflineCloudSong(title: $0.title, artist: $0.artist, album: $0.album, favorite: $0.favorite == true)
        }
    }
    /// Restauración aditiva: cada referencia offline que no exista ya (ni como archivo ni como
    /// online) se busca en el catálogo online y se añade como referencia online. No borra nada.
    /// Devuelve (encontradas, total).
    @MainActor func restoreCloudOfflineRefs(_ refs: [OfflineCloudSong]) async -> (Int, Int) {
        func key(_ title: String, _ artist: String) -> String {
            ArtistCredit.key(title) + "|" + ArtistCredit.key(artist)
        }
        var found = 0
        var considered = 0
        for ref in refs {
            let wanted = key(ref.title, ref.artist)
            let exists = songs.contains {
                key($0.title, $0.artist) == wanted || $0.onlineTrack.map({ key($0.title, $0.artist) }) == wanted
            }
            if exists { found += 1; continue }
            considered += 1
            // sin conexión la búsqueda no devuelve nada y la referencia se salta.
            guard let tracks = try? await OnlineCatalog.shared.search(ref.title + " " + ref.artist, source: .youtube),
                  let match = tracks.first(where: { ArtistCredit.key($0.title) == ArtistCredit.key(ref.title) }) ?? tracks.first
            else { continue }
            var online = match; online.streamURL = nil
            let song = Song(id: UUID(), filename: "", title: match.title, artist: match.artist,
                            album: "Online · " + match.source.rawValue, seconds: match.seconds,
                            favorite: ref.favorite, onlineTrack: online)
            var updated = songs; updated.append(song)
            do { try save(updated); songs = updated; found += 1 } catch { continue }
        }
        return (found, refs.count)
    }
    func cloudEQSnapshot() -> EQCloudSnapshot {
        EQCloudSnapshot(enabled: eqEnabled, gains: gains, preamp: eqPreamp, bass: eqBass, treble: eqTreble, versions: eqVersions)
    }
    func restoreCloudEQ(_ snapshot: EQCloudSnapshot) {
        guard snapshot.gains.count == 10, snapshot.gains.allSatisfy({ $0.isFinite }), snapshot.preamp.isFinite, snapshot.bass.isFinite, snapshot.treble.isFinite else { return }
        gains = snapshot.gains.map { min(12, max(-12, $0)) }
        eqPreamp = min(12, max(-12, snapshot.preamp)); eqBass = min(9, max(0, snapshot.bass)); eqTreble = min(9, max(0, snapshot.treble))
        eqEnabled = snapshot.enabled
        eqVersions = Array(snapshot.versions.filter { $0.gains.count == 10 && $0.gains.allSatisfy({ $0.isFinite }) && $0.preamp.isFinite && $0.bass.isFinite && $0.treble.isFinite }.prefix(100)).map { value in
            var clean = value
            clean.gains = value.gains.map { min(12, max(-12, $0)) }
            clean.preamp = min(12, max(-12, value.preamp)); clean.bass = min(9, max(0, value.bass)); clean.treble = min(9, max(0, value.treble))
            return clean
        }
        persistEQVersions(); persistEQNow()
    }
    /// Same track always maps to the same id, so its cover and queue row stay stable.
    static func transientID(_ track: OnlineTrack) -> UUID {
        // 4.0.0 build 4: hash real (FNV-1a de 128 bits en dos mitades); el anterior colisionaba y la estrella cambiaba otra canción.
        var h1: UInt64 = 0xcbf29ce484222325, h2: UInt64 = 0x84222325cbf29ce4
        for value in (track.source.rawValue + ":" + track.id).utf8 {
            h1 = (h1 ^ UInt64(value)) &* 0x100000001b3
            h2 = (h2 ^ UInt64(value &+ 7)) &* 0x100000001b3 &+ h1
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: h1 >> UInt64(i * 8)); bytes[8 + i] = UInt8(truncatingIfNeeded: h2 >> UInt64(i * 8)) }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
    static func transientSong(_ track: OnlineTrack) -> Song {
        var reference = track; reference.streamURL = nil
        return Song(id: transientID(track), filename: "", title: track.title, artist: track.artist,
                    album: "Online · " + track.source.rawValue, seconds: track.seconds, onlineTrack: reference)
    }
    static func downloadKey(_ track: OnlineTrack) -> String { track.source.rawValue + ":" + track.id }
    func isDownloaded(_ track: OnlineTrack) -> Bool {
        let key = Self.downloadKey(track)
        return songs.contains { $0.downloadedKey == key }
    }
    func downloadOnline(_ original: OnlineTrack) {
        let key = Self.downloadKey(original)
        guard downloadTasks[key] == nil else { return }
        if isDownloaded(original) {
            askDuplicate("\(original.title) ya está descargada. ¿Reemplazarla por una descarga nueva? La copia anterior se conserva si falla.", replace: { [weak self] in self?.beginDownload(original) })
            return
        }
        beginDownload(original)
    }
    private func beginDownload(_ original: OnlineTrack) {
        let key = Self.downloadKey(original)
        guard downloadTasks[key] == nil else { return }
        if NetworkPolicy.blocksData { networkNotice = L("Tienes activado «Solo con Wi-Fi» en Ajustes. Conéctate a una red Wi-Fi para descargar, o desactiva ese ajuste."); return }
        var track = original
        if track.source == .audius && track.streamURL == nil { track.streamURL = URL(string: "https://api.audius.co/v1/tracks/" + track.id + "/stream?app_name=Musix") }
        downloadProgress[key] = 0
        let job = track
        downloadTasks[key] = Task { [weak self] in _ = await self?.runDownload(job, key: key) }
    }
    func cancelDownload(_ track: OnlineTrack) { downloadTasks[Self.downloadKey(track)]?.cancel() }
    private static func audioSeconds(_ url: URL) -> Double {
        guard let audio = try? AVAudioFile(forReading: url), audio.processingFormat.sampleRate > 0 else { return 0 }
        return Double(audio.length) / audio.processingFormat.sampleRate
    }
    private static func exportM4A(from source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw NSError(domain: "Musix", code: 21, userInfo: [NSLocalizedDescriptionKey: L("No se pudo convertir el audio descargado.")])
        }
        exporter.outputURL = destination
        exporter.outputFileType = .m4a
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { continuation.resume() }
        }
        guard exporter.status == .completed else {
            throw exporter.error ?? NSError(domain: "Musix", code: 22, userInfo: [NSLocalizedDescriptionKey: L("No se pudo convertir el audio descargado.")])
        }
    }
    /// Musyx rename: the old "Descargas MusiX" copy folder keeps its files under the new name.
    private static func migrateDownloadsCopyFolder() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let oldFolder = docs.appendingPathComponent("Descargas MusiX", isDirectory: true)
        let newFolder = docs.appendingPathComponent("Descargas Musyx", isDirectory: true)
        if !fm.fileExists(atPath: newFolder.path), fm.fileExists(atPath: oldFolder.path) {
            try? fm.moveItem(at: oldFolder, to: newFolder)
        }
    }
    /// Extra copy in the app's Documents folder, which iOS shows in Files > En mi iPhone > Musyx.
    /// b223 (punto 2): devuelve nil si la copia salió bien o el aviso a mostrar si falló (antes un
    /// `try?` se tragaba el error y el vídeo «descargado» no aparecía en Archivos sin explicación).
    private static func copyToFiles(_ file: URL, title: String, artist: String) -> String? {
        migrateDownloadsCopyFolder()
        var docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Descargas Musyx", isDirectory: true)
        var scoped: URL?
        var bookmarkFailed = false
        if let bookmark = UserDefaults.standard.data(forKey: "downloadFolderBookmark") {
            var stale = false
            if let chosen = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale), chosen.startAccessingSecurityScopedResource() {
                scoped = chosen; docs = chosen
            } else { bookmarkFailed = true }
        }
        defer { scoped?.stopAccessingSecurityScopedResource() }
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let base = artist.components(separatedBy: bad).joined(separator: "-") + " - " + title.components(separatedBy: bad).joined(separator: "-")
        var target = docs.appendingPathComponent(base + "." + file.pathExtension)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = docs.appendingPathComponent(base + " (" + String(n) + ")." + file.pathExtension)
            n += 1
        }
        do {
            try FileManager.default.copyItem(at: file, to: target)
        } catch {
            return L("El archivo se guardó en Musyx, pero no se pudo copiar a Archivos: ") + error.localizedDescription
        }
        // La copia salió, pero en la carpeta por defecto: la elegida en Ajustes ya no se pudo abrir.
        if bookmarkFailed { return L("Se copió a Archivos > En mi iPhone > Musyx > Descargas Musyx: tu carpeta elegida ya no se pudo abrir. Vuelve a elegirla en Ajustes.") }
        return nil
    }
    private func runDownload(_ track: OnlineTrack, key: String) async {
        let fileID = UUID()
        let temp = directory.appendingPathComponent(fileID.uuidString + ".download")
        var created: [URL] = [temp]
        do {
            let metadataMatch = duplicate(of: Self.transientSong(track), in: songs)
            if let metadataMatch, metadataMatch.downloadedKey != key && metadataMatch.onlineTrack?.id != track.id {
                let accepted = await acceptDuplicate("\(track.title) parece estar ya en Canciones por título, artistas y duración. ¿Reemplazar la copia de Musyx por esta descarga?")
                if !accepted { downloadTasks[key] = nil; downloadProgress[key] = nil; return }
            }
            // b222: el progreso se publica como mucho cada 2 % (además del inicio y el final); antes
            // cada trozo de 1 MB publicaba y TODA la interfaz (el reproductor entero, con el menú «...»)
            // se redibujaba varias veces por segundo durante una descarga.
            let gate = DownloadProgressGate()
            let progress: @Sendable (Double) -> Void = { [weak self] value in
                guard value <= 0 || value >= 1 || abs(value - gate.last) >= 0.02 else { return }
                gate.last = value
                Task { @MainActor [weak self] in
                    guard let self, self.downloadTasks[key] != nil else { return }
                    self.downloadProgress[key] = value
                }
            }
            // b217: descarga real de YouTube con reintento. Si el enlace firmado caduca a mitad
            // (YouTube corta la transferencia con un 403) o la resolución falla una vez, se olvida
            // el enlace, se pide uno fresco y se reintenta UNA vez desde el principio antes de
            // mostrar el error.
            var ext = ""
            var downloadError: Error?
            for attempt in 1...2 {
                do {
                    let url = try await online.catalog.stream(track)
                    try Task.checkCancellation()
                    ext = try await downloader.download(track, from: url, to: temp, progress: progress)
                    downloadError = nil
                    break
                } catch {
                    if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                    downloadError = error
                    if attempt < 2 {
                        await online.catalog.forget(track)
                        try? await Task.sleep(nanoseconds: 700_000_000)
                    }
                }
            }
            if let downloadError { throw downloadError }
            try Task.checkCancellation()
            var filename = fileID.uuidString + "." + ext
            var file = directory.appendingPathComponent(filename)
            try FileManager.default.moveItem(at: temp, to: file)
            created = [file]
            var seconds = Self.audioSeconds(file)
            let known = track.seconds ?? 0
            if seconds <= 0 || (known > 0 && abs(seconds - known) > max(10, known * 0.15)) {
                // Unreadable or suspicious length (DASH/fragmented m4a): rebuild a clean M4A container.
                let fixedName = fileID.uuidString + "-fix.m4a"
                let fixed = directory.appendingPathComponent(fixedName)
                created.append(fixed)
                do {
                    try await Self.exportM4A(from: file, to: fixed)
                    try? FileManager.default.removeItem(at: file)
                    file = fixed; filename = fixedName; created = [fixed]
                    seconds = Self.audioSeconds(file)
                } catch {
                    try? FileManager.default.removeItem(at: fixed)
                    created = [file]
                    if seconds <= 0 { throw error }
                }
            }
            guard seconds > 0 else {
                throw NSError(domain: "Musix", code: 23, userInfo: [NSLocalizedDescriptionKey: L("El archivo descargado está vacío o no se puede reproducir.")])
            }
            if UserDefaults.standard.string(forKey: "downloadDest") == "both" { _ = Self.copyToFiles(file, title: track.title, artist: track.artist) }
            try Task.checkCancellation()
            let existing = songs.first { $0.downloadedKey == key || ($0.onlineTrack?.id == track.id && $0.onlineTrack?.source == track.source) } ?? metadataMatch
            let songID = existing?.id ?? fileID
            var coverName = existing?.artworkFilename
            var coverImage: UIImage?
            if coverName == nil, let coverURL = track.artworkURL {
                let config = URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil; config.httpShouldSetCookies = false
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }
                // b222: la decodificación de la carátula fuera del hilo principal.
                if let (data, _) = try? await session.data(from: coverURL),
                   let packed = await Task.detached(priority: .utility) { () -> (UIImage, Data)? in
                       guard let image = ArtworkImage.load(data: data), let jpeg = image.jpegData(compressionQuality: 0.85) else { return nil }
                       return (image, jpeg)
                   }.value {
                    let image = packed.0; let jpeg = packed.1
                    let name = songID.uuidString + "-cover.jpg"
                    if (try? jpeg.write(to: directory.appendingPathComponent(name), options: .atomic)) != nil { coverName = name; coverImage = image }
                }
            }
            let song = Song(id: songID, filename: filename, title: existing?.title ?? track.title, artist: existing?.artist ?? track.artist,
                            album: existing?.album ?? "Descargadas · " + track.source.rawValue, seconds: seconds,
                            artworkFilename: coverName, favorite: existing?.favorite ?? false, onlineTrack: nil, downloadedKey: key)
            var updated = songs
            if let index = updated.firstIndex(where: { $0.id == songID }) { updated[index] = song } else { updated.append(song) }
            try save(updated); songs = updated
            if let existing, !existing.filename.isEmpty, existing.filename != filename { try? FileManager.default.removeItem(at: directory.appendingPathComponent(existing.filename)) }
            if let coverImage { setArtwork(songID, coverImage) }
            created = []
        } catch {
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            if !cancelled {
                errorMessage = LF("No se pudo descargar «%@». ", track.title) + OnlineCatalog.diagnostic(error)
            }
        }
        for file in created { try? FileManager.default.removeItem(at: file) }
        downloadTasks[key] = nil; downloadProgress[key] = nil
    }
    /// b156 (BUILD 4, punto 3): tocar una pista de streaming con una cola manual hecha avisa antes de borrarla
    /// (Reproducir / Añadir a la cola / Cancelar), igual que con las canciones locales. Sin cola, reproduce directo.
    func startOnline(_ track: OnlineTrack, list: [OnlineTrack]) {
        if !userQueue.isEmpty, online.track?.id != track.id {
            pendingQueueWipe = QueueWipeRequest(song: Self.transientSong(track), list: nil, onlineTrack: track, onlineList: list)
            return
        }
        performStartOnline(track, list: list)
    }
    /// Arranque real (sin aviso). Lo usan los caminos internos y el botón «Reproducir» del aviso.
    func performStartOnline(_ track: OnlineTrack, list: [OnlineTrack]) {
        PlaybackIntent.bump()
        didPlayThisSession = true
        cancelPauseRamp()
        RadioPlayer.shared.stop()
        // 3.2 beta 2: no online.stop()/clearing of the selection here; online.start() below stops the previous stream and keeps the presentation.
        if savedOnlineID != nil { stopAll(clearSelection: false) }; savedOnlineID = nil
        // 3.2 beta 2: online.start() stops the previous stream itself and keeps the track set, so there is no empty state between songs.
        pause()
        // A paused local Mix must not keep its incoming title/cover over the selected stream.
        // End only that residual transition before the new online player is started.
        if incoming != nil || isFading || MixVisual.shared.active { cancelFade() }
        online.start(track, list: list)
    }
    func leaveOnline() { online.stop(); if savedOnlineID != nil { stopAll() }; savedOnlineID = nil; updateNowPlaying() }
    func play(_ song: Song, in list: [Song]? = nil) {
        PlaybackIntent.bump()
        if !navigatingBack {
            if forwardStack.last == song.id { forwardStack.removeLast() } else if !forwardStack.isEmpty { forwardStack.removeAll() }
        }
        didPlayThisSession = true
        cancelPauseRamp()
        if !suppressHistoryPush, currentID != song.id { pushHistory(currentID) }
        if let track = song.onlineTrack, !songs.contains(where: { $0.id == song.id }) { performStartOnline(track, list: online.currentList.isEmpty ? [track] : online.currentList); return }
        // A saved streaming song below goes through online.start(), which stops the previous stream itself without an empty state; anything else stops it here.
        if online.isActive && song.onlineTrack == nil { online.stop() }; savedOnlineID = nil
        // 3.4.8: una reproducción ELEGIDA (con lista, o sin lista pero no por avance interno) cambia el contexto: Yax IA lo usa
        // para soltar su aspecto cuando eliges otra canción por tu cuenta.
        if list != nil || !internalAdvance { playContext = UUID() }
        if let list {
            queueIDs = list.map(\.id); played = []
            if shuffle { shuffledUpcoming = smartShuffled(queueIDs.filter { $0 != song.id }) }
        }
        if queueIDs.isEmpty { queueIDs = songs.map(\.id); if shuffle { shuffledUpcoming = smartShuffled(queueIDs.filter { $0 != song.id }) } }
        musicWillStart()
        if list == nil, let queued = userQueue.firstIndex(of: song.id) { userQueue.remove(at: queued) }
        else { userQueue.removeAll { $0 == song.id }; listAnchor = song.id }
        if var reference = song.onlineTrack {
            stopAll(clearSelection: false); currentID = song.id; savedOnlineID = song.id
            // The catalog mirror (if any) belongs to the previous stream; drop it so it cannot be mistaken for the saved song later.
            if let old = onlineSong { artwork.removeValue(forKey: old.id); onlineSong = nil }
            reference.title = song.title; reference.artist = song.artist; reference.seconds = song.seconds
            if reference.source == .audius { reference.streamURL = URL(string: "https://api.audius.co/v1/tracks/" + reference.id + "/stream?app_name=Musix") }
            didSelectShuffleSong(song.id); played.insert(song.id); elapsed = 0; duration = song.seconds ?? 0
            online.start(reference, list: [reference]); return
        }
        if song.id == currentID && lanes[active].file != nil && incoming == nil { if list != nil { didSelectShuffleSong(song.id) }; resume(); return }
        stopAll(clearSelection: false); mixSkipID = nil
        do {
            var t = ProcessInfo.processInfo.systemUptime
            try activateAudio()
            Diagnostics.span("PLAY activateAudio", from: t); t = ProcessInfo.processInfo.systemUptime
            try lanes[active].load(directory.appendingPathComponent(song.filename), id: song.id)
            VocalVoiceStore.shared.setProtected(Set(lanes.compactMap { $0.voiceKey }), owner: "local")
            Diagnostics.span("PLAY lanes.load", from: t); t = ProcessInfo.processInfo.systemUptime
            applyEQ(); currentID = song.id; didSelectShuffleSong(song.id); duration = lanes[active].length; elapsed = 0
            played.insert(song.id); isPlaying = true; applyVolumes(); lanes[active].playNode()
            ensureNormGain(song)
            if let next = candidate() { ensureNormGain(next) }
            Diagnostics.span("PLAY arranqueNodo", from: t); t = ProcessInfo.processInfo.systemUptime
            startTimer(); updateNowPlaying(); prepareMix()
            Diagnostics.span("PLAY nowPlaying+mix", from: t)
        } catch { stopAll(); errorMessage = LF("No se pudo reproducir. %@", error.localizedDescription) }
    }
    /// 2.7.0 Mixes ("MIX Playlist"): play this list from the top, in order, with Mix on.
    /// Spotify-style: transitions always on for the list, playback in the list's own order.
    func playListWithMix(_ list: [Song]) {
        let local = list.filter { $0.onlineTrack == nil }
        guard let first = local.first else { return }
        shuffle = false
        if !mixEnabled { mixEnabled = true }
        play(first, in: local)
        Haptics.success()
    }

    // MARK: Sleep timer and night sounds (2.6.5)
    @Published var sleepEndsAt: Date?
    /// True while "Al acabar esta canción" is armed.
    @Published private(set) var sleepAfterSong = false
    /// Sound that starts when the music stops (nil = none). Remembered.
    @Published var sleepAmbient: SleepAmbient? = nil { didSet { UserDefaults.standard.set(sleepAmbient?.rawValue ?? "", forKey: "sleepAmbient") } }
    /// How long that sound plays before it fades out, in minutes.
    @Published var sleepAmbientMinutes = 30 { didSet { UserDefaults.standard.set(sleepAmbientMinutes, forKey: "sleepAmbientMinutes") } }
    /// b199 (BUILD 9, punto 5): duración de la bajada de volumen al final del temporizador, en segundos.
    /// Antes bajaba solo en los últimos 8 s fijos; ahora lo elige él (15/30/60) y la hoja lo enseña.
    @Published var sleepFadeSeconds = 30 { didSet { UserDefaults.standard.set(sleepFadeSeconds, forKey: "sleepFadeSeconds") } }
    /// b199: verdadero mientras el volumen está bajando (la hoja del temporizador lo muestra).
    @Published private(set) var sleepFading = false
    @Published private(set) var ambientEndsAt: Date?
    private var sleepTask: Task<Void, Never>?
    private var ambientTask: Task<Void, Never>?
    private var lastEQCheck = Date.distantPast
    /// 4.0.0 b202 (BUILD 10, petición suya): igualación de volumen entre canciones (Ajustes >
    /// Reproductor). Cada archivo local se analiza UNA vez en segundo plano (RMS muestreado) y el
    /// factor se guarda; la salida se multiplica por él. Lo de streaming no se puede analizar por
    /// adelantado: no se toca (dicho en el LEEME).
    @Published var volumeNormalize = UserDefaults.standard.bool(forKey: "volumeNormalize") {
        didSet { UserDefaults.standard.set(volumeNormalize, forKey: "volumeNormalize"); applyVolumes() }
    }
    private var normGains: [UUID: Double] = MusicLibrary.loadNormGains()
    private var normAnalyzing = Set<UUID>()
    // b203: nonisolated — la clase es @MainActor y estas dos se llaman desde contexto NO aislado
    // (el inicializador de normGains y el Task.detached del análisis): error de compilación en b202.
    private nonisolated static func loadNormGains() -> [UUID: Double] {
        guard let raw = UserDefaults.standard.dictionary(forKey: "normGains") as? [String: Double] else { return [:] }
        var out: [UUID: Double] = [:]
        for (key, value) in raw { if let id = UUID(uuidString: key) { out[id] = value } }
        return out
    }
    private func normFactor(for id: UUID?) -> Double {
        guard volumeNormalize, let id else { return 1 }
        return normGains[id] ?? 1
    }
    /// Lanza el análisis si no lo tenemos ya; al terminar se guarda y se aplica al vuelo.
    private func ensureNormGain(_ song: Song) {
        guard volumeNormalize, normGains[song.id] == nil, !normAnalyzing.contains(song.id) else { return }
        guard let url = fileURL(for: song), FileManager.default.fileExists(atPath: url.path) else { return }
        normAnalyzing.insert(song.id)
        let id = song.id
        Task.detached(priority: .utility) { [weak self] in
            let gain = MusicLibrary.loudnessGain(url: url)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.normAnalyzing.remove(id)
                guard let gain else { return }
                self.normGains[id] = gain
                var raw = UserDefaults.standard.dictionary(forKey: "normGains") as? [String: Double] ?? [:]
                raw[id.uuidString] = gain
                UserDefaults.standard.set(raw, forKey: "normGains")
                self.applyVolumes()
            }
        }
    }
    /// RMS muestreado (1 de cada 4 muestras) de todo el archivo → ganancia para llevarlo a
    /// -16 dB RMS, limitada a ±12 dB para no distorsionar subiendo ni aplastar bajando.
    private nonisolated static func loudnessGain(url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 524_288),
              buffer.floatChannelData != nil else { return nil }
        var sumSquares = 0.0
        var samples = 0
        while file.framePosition < file.length {
            do { try file.read(into: buffer) } catch { break }
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            guard let data = buffer.floatChannelData else { return nil }
            for channel in 0..<Int(format.channelCount) {
                let ptr = data[channel]
                var i = 0
                while i < frames { let s = ptr[i]; sumSquares += Double(s) * Double(s); i += 4 }
                samples += frames / 4
            }
        }
        guard samples > 0 else { return nil }
        let rms = (sumSquares / Double(samples)).squareRoot()
        let db = 20 * log10(max(rms, 0.0000001))
        let gainDb = min(12, max(-12, -16 - db))
        return pow(10, gainDb / 20)
    }
    private func loadSleepSettings() {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: "sleepAmbient"), let kind = SleepAmbient(rawValue: raw) { sleepAmbient = kind }
        if d.object(forKey: "sleepAmbientMinutes") != nil { sleepAmbientMinutes = min(240, max(5, d.integer(forKey: "sleepAmbientMinutes"))) }
        if d.object(forKey: "sleepFadeSeconds") != nil { sleepFadeSeconds = min(120, max(5, d.integer(forKey: "sleepFadeSeconds"))) }
    }
    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        let total = Double(max(1, min(720, minutes)) * 60)
        sleepEndsAt = Date().addingTimeInterval(total)
        Haptics.success()
        // b199 (BUILD 9, punto 5): la bajada dura lo elegido (15/30/60 s) en vez de 8 s fijos.
        // Nunca más de la mitad del temporizador (un temporizador de 1 min no puede bajar 1 min).
        let fade = min(Double(sleepFadeSeconds), total / 2)
        sleepTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, total - fade) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.sleepFading = true
            let steps = max(10, Int(fade * 5))
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(fade / Double(steps) * 1_000_000_000))
                if Task.isCancelled { return }
                self.sleepGain = Double(steps - step) / Double(steps); self.applyVolumes()
            }
            guard !Task.isCancelled else { return }
            self.finishSleep()
        }
    }
    func startSleepAfterSong() {
        cancelSleepTimer()
        sleepAfterSong = true
        Haptics.success()
    }
    /// Music stops here; if a night sound is chosen it starts now.
    func finishSleep(rewind: Bool = false) {
        sleepTask?.cancel(); sleepTask = nil; sleepEndsAt = nil; sleepAfterSong = false
        sleepFading = false
        pause()
        if rewind && !online.isActive { seek(to: 0) }
        sleepGain = 1; applyVolumes()
        if let kind = sleepAmbient { startAmbient(kind) }
    }
    func cancelSleepTimer() {
        sleepTask?.cancel(); sleepTask = nil; sleepEndsAt = nil; sleepAfterSong = false
        sleepFading = false
        if sleepGain != 1 { sleepGain = 1; applyVolumes() }
        stopAmbient()
    }
    private func startAmbient(_ kind: SleepAmbient) {
        do { try activateAudio() } catch { errorMessage = LF("No se pudo reproducir. %@", error.localizedDescription); return }
        AmbientPlayer.shared.start(kind)
        let minutes = max(5, sleepAmbientMinutes)
        ambientEndsAt = Date().addingTimeInterval(Double(minutes * 60))
        ambientTask?.cancel()
        ambientTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Double(minutes * 60 - 12) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            AmbientPlayer.shared.stop(fadeOut: 12)
            try? await Task.sleep(nanoseconds: 12_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.ambientEndsAt = nil
        }
    }
    func stopAmbient() {
        ambientTask?.cancel(); ambientTask = nil; ambientEndsAt = nil
        AmbientPlayer.shared.stop(fadeOut: 1.5)
    }
    /// "Probar ahora" in the timer screen: stops the music and starts the chosen night sound for its usual time.
    func playNightSoundNow() {
        PlaybackIntent.bump()
        pause()
        startAmbient(sleepAmbient ?? .rain)
    }
    /// Pressing play (or choosing a song) while a night sound runs stops the sound.
    private func musicWillStart() {
        RadioPlayer.shared.stop()
        if AmbientPlayer.shared.isRunning { stopAmbient() }
    }
    func togglePlayback() {
        PlaybackIntent.bump()
        if let pending = pendingResume, currentID != nil {
            pendingResume = nil
            let target = pending.elapsed
            if let track = pending.track { performStartOnline(track, list: pending.list.isEmpty ? [track] : pending.list) }
            else if let song = currentSong { play(song) }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self, target > 1, self.currentID != nil else { return }
                self.seek(to: target)
            }
            return
        }
        if softPausing { resume(); return }
        if online.isActive { if online.wantsPlaying || online.isPlaying { softPause() } else { resume() }; return }
        resyncPlaybackState(); if isPlaying { softPause() } else { resume() }
    }
    func pause() {
        pauseFade?.cancel(); pauseFade = nil; softPausing = false
        if pauseGain != 1 { pauseGain = 1; applyVolumes() }
        if online.isActive { online.pause(); return }
        let position = lanes[active].position
        lanes.forEach { $0.pause() }; isPlaying = false; nearEndPolling = false
        elapsed = position; timer?.invalidate(); timer = nil; updateNowPlaying()
    }
    func resume() {
        // Soft resume: starts silent and rises over about 0.25 s (from the current level when a soft pause was still running).
        let interrupted = softPausing
        pauseFade?.cancel(); pauseFade = nil; softPausing = false
        let fadeIn = interrupted || !(online.isActive ? online.isPlaying : isPlaying)
        if fadeIn { if !interrupted { pauseGain = 0 }; applyVolumes() }
        resumeNow()
        if fadeIn { rampPauseGain(to: 1, seconds: 0.25, done: nil) }
    }
    private func resumeNow() {
        musicWillStart()
        if online.isActive {
            do { try activateAudio(); online.resume(); online.resync(); isPlaying = online.isPlaying }
            catch { online.pause(); errorMessage = error.localizedDescription }
            return
        }
        guard lanes[active].file != nil else { if let first = songs.first { play(first) }; return }
        if elapsed >= duration - 0.02 && incoming == nil { seek(to: 0) }
        do {
            try activateAudio()
            // After a call, Siri or another app the system may have stopped the engine and dropped what was scheduled:
            // reload the song at the same position, otherwise the button says "playing" but there is silence.
            if !lanes[active].engine.isRunning, let song = currentSong, song.onlineTrack == nil {
                cancelFade()
                try lanes[active].load(directory.appendingPathComponent(song.filename), id: song.id, start: min(max(0, elapsed), max(0, duration - 0.1)))
                VocalVoiceStore.shared.setProtected(Set(lanes.compactMap { $0.voiceKey }), owner: "local")
                applyEQ(); applyVolumes()
            }
            for index in [active] + (incoming.map { [$0] } ?? []) {
                let lane = lanes[index]
                guard lane.file != nil else { continue }
                try lane.resume()
            }
            isPlaying = lanes[active].engine.isRunning && lanes[active].node.isPlaying; startTimer(); updateNowPlaying()
        } catch { pause(); errorMessage = error.localizedDescription }
    }
    private func stopAll(clearSelection: Bool = true) {
        // 3.2 beta 4: una pausa suave aun en fundido no puede sobrevivir a la siguiente cancion:
        // su cierre pausaria y enmudeceria la NUEVA cancion 0,35 s despues de empezar.
        // (play() ya llama a cancelPauseRamp; stopAll tiene otros llamadores: borrar, leaveOnline.)
        cancelPauseRamp()
        lanes.forEach { $0.stop() }; incoming = nil; fadeProgress = 0; isFading = false; isPlaying = false; nearEndPolling = false; MixVisual.shared.end()
        timer?.invalidate(); timer = nil
        if clearSelection { currentID = nil; elapsed = 0; duration = 0; if !RadioPlayer.shared.isActive { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; MPNowPlayingInfoCenter.default().playbackState = .stopped } }
    }
    func seek(to seconds: Double) {
        if online.isActive { online.seek(seconds); return }
        guard let song = currentSong else { return }
        let wasPlaying = isPlaying
        nearEndPolling = false
        cancelFade()
        let target = min(max(0, seconds), max(0, duration - 0.05))
        // 2.8.0: the bar only seeks here, when the finger lifts (never on each drag tick), and now the seek jumps
        // inside the already loaded file without rebuilding the engine. The old reload stays as the fallback for
        // a song that is not loaded in the lane (for example after the system stopped the audio).
        if lanes[active].songID == song.id, lanes[active].file != nil {
            lanes[active].seek(to: target, keepPlaying: wasPlaying)
            applyVolumes(); elapsed = lanes[active].offset
            if wasPlaying { startTimer() }
            updateNowPlaying()
            return
        }
        do {
            try lanes[active].load(directory.appendingPathComponent(song.filename), id: song.id, start: target)
            VocalVoiceStore.shared.setProtected(Set(lanes.compactMap { $0.voiceKey }), owner: "local")
            applyEQ(); applyVolumes(); elapsed = lanes[active].offset
            if wasPlaying { lanes[active].playNode(); startTimer() }
            updateNowPlaying()
        } catch { stopAll(); errorMessage = error.localizedDescription }
    }
    private func candidate() -> Song? {
        let list = queuedSongs; guard !list.isEmpty else { return nil }
        if repeatMode == .one { return currentSong }
        while let id = forwardStack.last, id == currentID || song(withID: id) == nil { forwardStack.removeLast() }
        if let id = forwardStack.last, let ahead = song(withID: id) { return ahead }
        if let id = userQueue.first(where: { $0 != currentID }), let queued = songs.first(where: { $0.id == id }) { return queued }
        if shuffle {
            prepareShuffleCycleIfNeeded()
            return shuffledUpcoming.first.flatMap { id in songs.first { $0.id == id } }
        }
        let index = list.firstIndex { $0.id == listCursor } ?? list.firstIndex { $0.id == currentID } ?? -1
        if index + 1 < list.count { return list[index + 1] }
        return repeatMode == .all ? list.first : nil
    }
    func next() {
        PlaybackIntent.bump()
        if online.isActive && savedOnlineID == nil {
            if let id = userQueue.first, let queued = song(withID: id) { internalAdvance = true; play(queued); internalAdvance = false } else { online.next() }
            return
        }
        cancelFade()
        let mode = repeatMode; if repeatMode == .one { repeatMode = .all }
        var song = candidate(); repeatMode = mode
        if song == nil { played = []; if shuffle { shuffledUpcoming = smartShuffled(queueIDs.filter { $0 != currentID }); song = shuffledUpcoming.first.flatMap { id in songs.first { $0.id == id } } ?? currentSong }
            else { song = queuedSongs.first } }
        if let song {
            if YaxDJ.shared.interceptStart(song, library: self) { return } // 3.4.4: Yax habla ANTES de la siguiente
            if let currentID { history.append(currentID) }; playFromStart(song)
        }
    }
    /// 3.4.4: la canción que Yax IA tenía en espera empieza ahora (acaba de terminar su frase).
    func startAfterYax(_ song: Song) {
        if let currentID, currentID != song.id { history.append(currentID) }
        playFromStart(song)
    }
    func previous() {
        PlaybackIntent.bump()
        if online.isActive && savedOnlineID == nil { online.previous(); return }
        cancelFade()
        if elapsed > 3 { seek(to: 0); return }
        while let id = history.popLast() {
            guard id != currentID, let song = songs.first(where: { $0.id == id }) else { continue }
            if let currentID { forwardStack.append(currentID); if forwardStack.count > 60 { forwardStack.removeFirst() } }
            suppressHistoryPush = true; navigatingBack = true; playFromStart(song); navigatingBack = false; suppressHistoryPush = false; return
        }
        let list = queuedSongs; guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == currentID } ?? 0
        if let currentID { forwardStack.append(currentID); if forwardStack.count > 60 { forwardStack.removeFirst() } }
        navigatingBack = true; playFromStart(list[(index - 1 + list.count) % list.count]); navigatingBack = false
    }
    /// 3.0.17: play() already loads a DIFFERENT song at 0:00, so the extra seek(to: 0) that every next/previous/automatic
    /// advance used to run stopped and rescheduled the node a second time (a small gap and double work on each skip).
    /// It is only needed when the song is already the current one: play() then just resumes it.
    private var internalAdvance = false
    private func playFromStart(_ song: Song) {
        let wasCurrent = song.id == currentID
        internalAdvance = true; play(song); internalAdvance = false
        if wasCurrent { seek(to: 0) }
    }
    func cycleRepeat() { repeatMode = repeatMode == .off ? .all : repeatMode == .all ? .one : .off }
    private func cancelFade() {
        if let incoming { lanes[incoming].stop() }
        lanes[active].resetFX(); MixVisual.shared.end()
        incoming = nil; isFading = false; fadeProgress = 0; applyEQ(); applyVolumes()
        if isPlaying { startTimer() }
    }
    private func beginFade(_ song: Song, plan planIn: MixPlan) {
        let other = 1 - active
        do {
            try lanes[other].load(directory.appendingPathComponent(song.filename), id: song.id)
            ensureNormGain(song)
            VocalVoiceStore.shared.setProtected(Set(lanes.compactMap { $0.voiceKey }), owner: "local")
            applyEQ()
            for lane in lanes { lane.delay.feedback = 55 }
            let plan = planIn
            // For short songs, cap overlap at half either song to leave room for the next transition.
            fadeStyle = plan.style
            if mixStyle == .auto { MixAnalysis.shared.lastAutoStyle = plan.style }
            fadeLength = [plan.seconds, lanes[active].length / 2, lanes[other].length / 2,
                          max(0.05, lanes[active].length - lanes[active].position)].min() ?? 1
            incoming = other; isFading = true; fadeProgress = 0
            // Echo repeats in time with the song that is leaving (dotted eighth of its tempo) when its BPM is known.
            if let id = lanes[active].songID, let bpm = MixAnalysis.shared.info[id]?.bpm, bpm > 40 {
                var t = 60 / bpm * 0.75
                while t > 0.6 { t /= 2 }
                while t < 0.2 { t *= 2 }
                lanes[active].delay.delayTime = t
            } else { lanes[active].delay.delayTime = 0.36 }
            MixVisual.shared.begin(from: currentID, to: song.id, length: fadeLength)
            applyVolumes()
            lanes[other].playNode()
            startTimer()
        } catch { mixSkipID = song.id; lanes[other].stop(); errorMessage = LF("No se pudo preparar la siguiente canción. %@", error.localizedDescription); crossfadeEnabled = false }
    }
    /// 2.6.5: the volume the sleep timer fades without touching the saved volume.
    private var sleepGain = 1.0
    /// 2.7.7: en modo "Este dispositivo" (la música suena en el otro) la canción local suena aquí a volumen 0.
    var relayMuted = false { didSet { if oldValue != relayMuted { applyVolumes() } } }
    /// La canción que viene después según la cola (para mandarla por adelantado al otro dispositivo).
    var upcomingSong: Song? { candidate() }
    /// 3.0.18: volume while the slider is being dragged. Applied to the audio but NOT published, so a drag does not
    /// re-run every screen that observes the library on each tick; the real `volume` is committed once on release.
    private var volumePreview: Double?
    func previewVolume(_ value: Double) { volumePreview = min(1, max(0, value)); applyVolumes() }
    func commitVolume(_ value: Double) { volumePreview = nil; let v = min(1, max(0, value)); if v == volume { applyVolumes() } else { volume = v } }
    /// 3.2 beta 2: pause/resume ramp. Multiplies the output only while a soft pause or resume is running; it never changes the
    /// user's chosen volume, the EQ or the Mix gains, and it is not published (no screen redraws for it).
    private var pauseGain = 1.0
    private var pauseFade: Task<Void, Never>?
    private var softPausing = false
    private var outVolume: Double { relayMuted ? 0 : (volumePreview ?? volume) * sleepGain * pauseGain }
    /// A new song starts while a soft pause or resume ramp is running: drop the ramp so the new song is not paused or muted.
    private func cancelPauseRamp() {
        pauseFade?.cancel(); pauseFade = nil; softPausing = false
        if pauseGain != 1 { pauseGain = 1; applyVolumes() }
    }
    private func rampPauseGain(to target: Double, seconds: Double, done: (() -> Void)?) {
        pauseFade?.cancel()
        let from = pauseGain
        let steps = max(1, Int(seconds / 0.02))
        pauseFade = Task { @MainActor [weak self] in
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: 20_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                self.pauseGain = from + (target - from) * Double(i) / Double(steps)
                self.applyVolumes()
            }
            guard let self else { return }
            self.pauseFade = nil
            done?()
        }
    }
    /// Pause from the button or the system controls: the button flips at once and the sound goes down over about 0.35 s,
    /// then the real pause runs. Interruptions (calls, unplugging headphones) still use the immediate `pause()`.
    func softPause() {
        let onlineActive = online.isActive
        guard !softPausing, (onlineActive ? (online.wantsPlaying || online.isPlaying) : isPlaying) else { return }
        softPausing = true
        // 3.2 beta 4: el boton cambia ya, asi que el centro de control tambien (antes esperaba
        // al final del fundido y el bloqueo seguia diciendo "sonando" con el boton en pausa).
        if onlineActive { online.beginSoftPause() } else { isPlaying = false; updateNowPlaying() }
        rampPauseGain(to: 0, seconds: 0.35) { [weak self] in
            guard let self else { return }
            self.softPausing = false
            if onlineActive { self.online.pause() } else {
                let position = self.lanes[self.active].position
                self.lanes.forEach { $0.pause() }; self.isPlaying = false; self.nearEndPolling = false
                self.elapsed = position; self.timer?.invalidate(); self.timer = nil; self.updateNowPlaying()
            }
            self.pauseGain = 1; self.applyVolumes()
        }
    }
    private func applyVolumes() {
        online.setVolume(outVolume)
        if let incoming {
            let p = fadeProgress
            // 2.7.2: the same math the Mixes editor draws (MixTransitionFrames), so what you see is what plays.
            var f = MixTransitionFrames.at(fadeStyle, p, length: fadeLength)
            // 2.7.0 Mixes: the EQ and volume edited for THIS pair of songs in the Mixes screen.
            // The EQ shapes the song that is leaving with a bell curve (nothing at the ends, full in the middle);
            // the volume trims the song that is entering.
            if let fromID = lanes[active].songID, let toID = lanes[incoming].songID,
               let shape = mixShapes[fromID.uuidString + ">" + toID.uuidString] {
                let bell = sin(min(1, max(0, p)) * .pi)
                f.outLow += shape.bass * bell
                f.outHigh += shape.treble * bell
                f.outMid += shape.mid * bell
                // 2.7.4: the incoming song enters with the complementary filter, like Mix's bass swap
                // and filter styles: what the leaving song loses, the new one opens up from there.
                f.inLow += shape.bass * bell * (1 - p)
                f.inHigh += shape.treble * bell * (1 - p)
                f.inG = min(1.2, f.inG * shape.level)
            }
            if mixIntensity != 1 {
                let k = mixIntensity
                f.outLow *= k; f.outHigh *= k; f.inLow *= k; f.inHigh *= k
                f.outMid *= k
                f.outDelay = min(100, f.outDelay * k); f.outReverb = min(100, f.outReverb * k)
                f.outRate = max(0.25, 1 - (1 - f.outRate) * k)
            }
            // 3.0.0 alpha 1: limitador. Ningun filtro del Mix refuerza mas de `mixBoostCap` dB, y el refuerzo que
            // queda se compensa bajando el volumen de las dos canciones (la mitad del refuerzo en dB), asi el efecto
            // no se oye mas alto que la cancion sola.
            if mixLimiter {
                let cap = mixBoostCap
                f.outLow = min(cap, f.outLow); f.outMid = min(cap, f.outMid); f.outHigh = min(cap, f.outHigh)
                f.inLow = min(cap, f.inLow); f.inHigh = min(cap, f.inHigh)
                let peak = max(0, f.outLow, f.outMid, f.outHigh, f.inLow, f.inHigh)
                let headroom = pow(10, -peak * 0.5 / 20)
                f.outG *= headroom; f.inG *= headroom
                f.outReverb = min(f.outReverb, 60); f.outDelay = min(f.outDelay, 60)
            }
            // 2.7.4: the mix never sounds louder than one song at full volume. Constant-power styles
            // already add up to full power; anything above (an edited volume boost, a style where both
            // songs overlap high) comes down in the same proportion, keeping the balance.
            var outG = min(1, f.outG), inG = min(1, f.inG)
            let combined = outG * outG + inG * inG
            if combined > 1 { let scale = 1 / combined.squareRoot(); outG *= scale; inG *= scale }
            lanes[active].engine.mainMixerNode.outputVolume = Float(outVolume * outG * normFactor(for: lanes[active].songID))
            lanes[incoming].engine.mainMixerNode.outputVolume = Float(outVolume * inG * normFactor(for: lanes[incoming].songID))
            lanes[active].applyShape(gains: effectiveGains, enabled: eqEnabled, low: f.outLow, high: f.outHigh, mid: f.outMid)
            lanes[incoming].applyShape(gains: effectiveGains, enabled: eqEnabled, low: f.inLow, high: f.inHigh)
            lanes[active].setFX(rate: Float(f.outRate), delayMix: Float(f.outDelay), reverbMix: Float(f.outReverb))
        } else { lanes[active].engine.mainMixerNode.outputVolume = Float(outVolume * normFactor(for: lanes[active].songID)) }
    }
    private func startTimer() {
        timer?.invalidate()
        fastPolling = incoming != nil || nearEndPolling
        let timer = Timer(timeInterval: fastPolling ? 0.066 : 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        // Corrección 2: tolerancia para que iOS junte este reloj con otros trabajos y despierte menos el procesador.
        timer.tolerance = fastPolling ? 0.03 : 0.1
        RunLoop.main.add(timer, forMode: .common); self.timer = timer
    }
    private func tick() {
        guard isPlaying else { return }
        let position = lanes[active].position
        guard lanes[active].engine.isRunning else { resyncPlaybackState(); return }
        // A finished segment is allowed through so automatic next/repeat can run.
        if !lanes[active].node.isPlaying, position < duration - 0.1 { resyncPlaybackState(); return }
        // 2.6.5: once per second, check that the equalizer is really what the switch says (it used to drop out by itself).
        if incoming == nil, Date().timeIntervalSince(lastEQCheck) >= 1 {
            lastEQCheck = Date()
            if lanes[active].eqLooksWrong(enabled: eqEnabled, gains: effectiveGains) { applyEQ() }
        }
        if sleepAfterSong, incoming == nil {
            let left = duration - position
            if left <= 0.35 { finishSleep(rewind: true); return }
            // b199 (BUILD 9, punto 5): la bajada «al acabar la canción» usa la misma duración elegida.
            let fadeWindow = min(Double(sleepFadeSeconds), max(6, duration / 2))
            sleepFading = left < fadeWindow
            if left < fadeWindow { sleepGain = max(0, left / fadeWindow); applyVolumes() }
        }
        if incoming == nil || Date().timeIntervalSince(lastProgressPublish) >= 0.25 {
            elapsed = position; lastProgressPublish = Date()
        }
        if abs(elapsed - lastNowPlayingUpdate) >= 15 {
            updateNowPlaying(); lastNowPlayingUpdate = elapsed
        }
        if let incoming {
            fadeProgress = min(1, lanes[incoming].position / max(0.05, fadeLength)); applyVolumes()
            MixVisual.shared.update(fadeProgress)
            if fadeProgress >= 1 || position >= duration - 0.02 {
                if let currentID { history.append(currentID) }
                lanes[active].stop(); active = incoming; self.incoming = nil; isFading = false
                currentID = lanes[active].songID
                if let currentID { didSelectShuffleSong(currentID); if forwardStack.last == currentID { forwardStack.removeLast() } }
                if let finished = currentID { if userQueue.contains(finished) { userQueue.removeAll { $0 == finished } } else { listAnchor = finished } }
                duration = lanes[active].length; elapsed = lanes[active].position
                if let currentID {
                    if played.contains(currentID) && repeatMode == .all { played = [] }
                    played.insert(currentID)
                }
                for lane in lanes { lane.delay.feedback = 55 }
                applyEQ(); applyVolumes(); updateNowPlaying(); startTimer(); prepareMix()
                MixVisual.shared.end()
            }
            return
        }
        let remaining = duration - elapsed
        let nearEnd = remaining < 0.7 && duration > 1
        if nearEnd != nearEndPolling { nearEndPolling = nearEnd; startTimer() }
        // 2.7.0: with Mix, start checking 34 s out so an 8-bar phrase line before the natural start is never missed.
        let window = mixEnabled ? 34.0 : crossfadeSeconds
        // The next song can change (shuffle, "play next", queue edits), so re-request its analysis shortly before the window.
        if mixEnabled, remaining < 45, Date().timeIntervalSince(lastMixPrepare) >= 4 { lastMixPrepare = Date(); prepareMix() }
        if mixEnabled, !sleepAfterSong, remaining <= min(window, duration / 2), remaining > 0.05,
           repeatMode != .one, let song = candidate(), song.id != currentID, song.onlineTrack == nil, song.id != mixSkipID,
           !YaxDJ.shared.willIntroduce(song), // 3.4.4: si Yax va a hablar antes de esta, sin crossfade: termina entera y habla
           !autoWaitsForAnalysis(next: song, remaining: remaining) {
            let plan = mixPlan(to: song)
            // 2.7.2 Mixes: a mix point marked with the editor handle wins: the transition starts exactly
            // there (that many seconds before the end), with no phrase snapping.
            let marked = currentID.flatMap { mixOverride(from: $0, to: song.id)?.startFromEnd } ?? nil
            if let marked, marked > 0 {
                if remaining <= min(marked, duration / 2) { beginFade(song, plan: plan); return }
            } else {
                // 2.7.0 beta 4: with a beat grid, the transition starts on an 8-bar phrase line (like a DJ),
                // never later than its natural point. Only for songs over a minute, so short ones keep their usual start.
                var startIn = min(plan.seconds, duration / 2)
                // 3.0.0 alpha 5: con duración MANUAL (la del ajuste de Mix o la de una transición editada)
                // el inicio no se mueve: la transición empieza exactamente esos segundos antes del final.
                // Antes el ajuste por frase se aplicaba siempre y podía adelantarla hasta una frase de
                // 8 compases (~15 s): por eso 3 s elegidos se convertían en 10 o más.
                let manualLength = !mixSecondsAuto || (currentID.flatMap { mixOverride(from: $0, to: song.id)?.seconds } ?? 0) > 0
                if !manualLength, duration > 60, let id = currentID, let profile = MixBeatStore.shared.profiles[id], profile.period > 0, profile.startBeat > 0 {
                    let phrase = profile.period * 32
                    let natural = duration - startIn
                    let snapped = profile.startBeat + ((natural - profile.startBeat) / phrase).rounded(.down) * phrase
                    if snapped > 6, snapped <= natural { startIn = max(0.05, duration - snapped) }
                }
                if remaining <= startIn { beginFade(song, plan: plan); return }
            }
        }
        if remaining <= 0.02 {
            if let song = candidate() {
                if YaxDJ.shared.interceptStart(song, library: self) { return } // 3.4.4: Yax habla ANTES de la siguiente
                if let currentID { history.append(currentID) }
                if played.contains(song.id) && repeatMode == .all { played = [] }
                playFromStart(song)
            } else if UserDefaults.standard.bool(forKey: "autoplaySimilar"), let similar = similarSongForAutoplay() {
                // b209: reproducción automática (∞): al acabar la cola sigue con algo parecido.
                if let currentID { history.append(currentID) }
                playFromStart(similar)
            } else { pause(); seek(to: 0) }
        }
    }
    /// b209 (BUILD 11): canción parecida para la reproducción automática: mismo artista, si no mismo álbum, si no otra de la biblioteca; sin repetir las recientes.
    private func similarSongForAutoplay() -> Song? {
        guard let current = currentSong else { return nil }
        let recent = Set(history.suffix(25)).union([current.id])
        let pool = songs.filter { !recent.contains($0.id) && $0.onlineTrack == nil }
        let sameArtist = pool.filter { $0.displayArtist == current.displayArtist }
        if let pick = sameArtist.randomElement() { return pick }
        if let album = current.album, !album.isEmpty, let pick = pool.filter({ $0.album == album }).randomElement() { return pick }
        return pool.randomElement()
    }
    /// b209 (BUILD 11): cuarta pastilla de la cola: vuelve a poner en cola, tras la canción actual, todo lo que escuchaste hasta ahora (en el orden en que sonó).
    func replayHistoryAfterCurrent() {
        let ids: [UUID] = queueHistory.reversed().filter { song(withID: $0.id) != nil }.map(\.id)
        guard !ids.isEmpty else { return }
        if queueIDs.isEmpty { queueIDs = songs.map(\.id) }
        let rest = userQueue.filter { !ids.contains($0) }
        userQueue = ids.filter { $0 != currentID } + rest
        Haptics.success()
    }
    /// Fix 9 (la causa real de "el widget no saca la carátula"): la actividad se publica al cambiar de
    /// canción, pero la carátula llega casi siempre DESPUÉS (la del streaming baja por red, las locales
    /// cargan en segundo plano al abrir la app, y las editadas/recuperadas llegan al guardar). Sin
    /// republicar, la actividad y el widget "Ahora suena" se quedaban sin carátula hasta la canción
    /// siguiente. Cada sitio que guarda una carátula llama aquí; si es la canción que suena, se
    /// actualiza el sistema y la actividad (publish ya evita duplicados y recarga el widget).
    private func syncActivityIfCurrent(_ id: UUID) {
        guard currentID == id else { return }
        updateNowPlaying()
        publishActivity()
    }
    private var activityArtImage: UIImage?
    private var activityArtID: UUID?
    private var activityArtData: Data?
    private var activityWidgetArtData: Data?
    private func publishActivity() {
        // Only the active source publishes: mirrored local observers must not overwrite online state.
        if RadioPlayer.shared.isActive || online.isActive { return }
        var artData: Data?
        var widgetArtData: Data?
        let tArt = ProcessInfo.processInfo.systemUptime
        if let song = currentSong, let image = artwork[song.id] ?? fullArtCache.object(forKey: song.id.uuidString as NSString) {
            // 3.0.17: this ran on the main thread on EVERY play/pause/skip/resync and re-rendered the cover up to 6 times.
            // The result only depends on the image, so it is reused while the same image object is still the cover.
            if let cached = activityArtImage, cached === image, activityArtID == song.id {
                artData = activityArtData; widgetArtData = activityWidgetArtData
            } else {
                artData = NowPlayingActivity.smallJPEG(image)
                widgetArtData = NowPlayingActivity.widgetJPEG(image)
                activityArtImage = image; activityArtID = song.id; activityArtData = artData
                activityWidgetArtData = widgetArtData
            }
        }
        Diagnostics.span("PLAY caratulaJPEG", from: tArt)
        NowPlayingActivity.publish(title: currentSong.map { $0.displayTitle + ($0.isExplicit ? " \u{1F174}" : "") }, artist: currentSong?.displayArtist ?? "", isPlaying: playbackRequested, artwork: artData, widgetArtwork: widgetArtData)
    }
    private var npArtworkID: UUID?
    private var npArtwork: MPMediaItemArtwork?
    /// One place that tells the system player (lock screen, Control Center, AirPods, CarPlay) what is really playing.
    private func updateNowPlaying() {
        // 3.2 beta 2: while a live radio is the source, the radio owns the system info (it was overwritten by the paused song).
        guard !online.isActive, !RadioPlayer.shared.isActive else { return }
        guard let song = currentSong else { return }
        // Real position from the audio engine, not the last value shown on screen.
        let position = lanes[active].file != nil ? lanes[active].position : elapsed
        var info: [String: Any] = [MPMediaItemPropertyTitle: song.displayTitle + (song.isExplicit ? " \u{1F174}" : ""), MPMediaItemPropertyArtist: song.displayArtist,
            MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0, MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue, MPNowPlayingInfoPropertyIsLiveStream: false]
        if let album = song.album, !album.isEmpty { info[MPMediaItemPropertyAlbumTitle] = album }
        // Build the artwork object once per song. Only remembered when the cover really exists: covers load in the background after launch,
        // and an earlier version remembered "no cover" forever for songs that were played right at launch.
        if npArtworkID != song.id || npArtwork == nil {
            if let image = artwork[song.id] ?? fullArtCache.object(forKey: song.id.uuidString as NSString) {
                npArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }; npArtworkID = song.id
            } else { npArtwork = nil; npArtworkID = nil }
        }
        if let npArtwork { info[MPMediaItemPropertyArtwork] = npArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        lastNowPlayingUpdate = position
    }
    private func toggleFromRemote() {
        if RadioPlayer.shared.isActive { RadioPlayer.shared.toggle(); return }
        // 3.4.11: igual que remotePlay: sin nada puesto esta sesión, un play/pausa del sistema al abrir NO arranca la primera canción de la biblioteca.
        if currentSong == nil && !online.isActive && !didPlayThisSession { return }
        togglePlayback()
    }
    /// Called when the app returns to the foreground: re-read real player state so the UI and system controls agree.
    func resyncPlaybackState() {
        if RadioPlayer.shared.isActive { RadioPlayer.shared.publishInfo(); return }
        if online.isActive { online.resync(); isPlaying = online.isPlaying; publishActivity(); return }
        let actual = lanes[active].file != nil && lanes[active].engine.isRunning && lanes[active].node.isPlaying
        if isPlaying != actual { isPlaying = actual }
        if !actual { timer?.invalidate(); timer = nil }
        updateNowPlaying(); publishActivity()
    }
    /// 2.6.3: every system command (lock screen, Control Center, AirPods, widget) is answered at once and then checked again
    /// a moment later against the REAL player, because AVPlayer / the engine change state a few milliseconds after the call.
    private func settleAfterRemote() {
        Task { @MainActor [weak self] in
            for delay in [250_000_000, 900_000_000] as [UInt64] {
                try? await Task.sleep(nanoseconds: delay)
                self?.resyncPlaybackState()
            }
        }
    }
    nonisolated private func remote(_ work: @escaping @MainActor @Sendable (MusicLibrary) -> Void) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor [weak self] in
            guard let self else { return }
            work(self); self.resyncPlaybackState(); self.settleAfterRemote()
        }
        return .success
    }
    private func setupRemoteControls() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
        // Session ready from launch, so iOS already knows MusiX is a media app when the first song is chosen.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        let c = MPRemoteCommandCenter.shared()
        // Targets are removed first: no stale or duplicated handler can answer twice.
        remoteTargets.forEach { $0.0.removeTarget($0.1) }; remoteTargets.removeAll()
        // Explicit play and pause (not only the toggle) so the lock screen button always matches the real state.
        remoteTargets.append((c.playCommand, c.playCommand.addTarget { [weak self] _ in self?.remote { $0.remotePlay() } ?? .commandFailed }))
        remoteTargets.append((c.pauseCommand, c.pauseCommand.addTarget { [weak self] _ in self?.remote { $0.remotePause() } ?? .commandFailed }))
        remoteTargets.append((c.togglePlayPauseCommand, c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.remote { $0.toggleFromRemote() } ?? .commandFailed }))
        remoteTargets.append((c.nextTrackCommand, c.nextTrackCommand.addTarget { [weak self] _ in self?.remote { if RadioPlayer.shared.isActive { RadioPlayer.shared.step(1); return }; $0.next() } ?? .commandFailed }))
        remoteTargets.append((c.previousTrackCommand, c.previousTrackCommand.addTarget { [weak self] _ in self?.remote { if RadioPlayer.shared.isActive { RadioPlayer.shared.step(-1); return }; $0.previous() } ?? .commandFailed }))
        remoteTargets.append((c.changePlaybackPositionCommand, c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = event.positionTime
            return self?.remote { if RadioPlayer.shared.isActive { return }; $0.seek(to: time) } ?? .commandFailed // live stream: nothing to seek
        }))
        [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.nextTrackCommand, c.previousTrackCommand, c.changePlaybackPositionCommand].forEach { $0.isEnabled = true }
        // Next/previous song buttons on the lock screen, not 15 s jumps.
        [c.skipForwardCommand, c.skipBackwardCommand, c.seekForwardCommand, c.seekBackwardCommand,
         c.likeCommand, c.dislikeCommand, c.bookmarkCommand, c.changeRepeatModeCommand, c.changeShuffleModeCommand,
         c.changePlaybackRateCommand, c.ratingCommand].forEach { $0.isEnabled = false }
        // b225: la estrella del reproductor nativo de iOS (b223, punto 7) se RETIRA: tocaba
        // MPRemoteCommandCenter en la ruta de arranque online y es sospechosa del corte online.
        // Vuelve exactamente el mando remoto de b222, que funcionaba.
    }
    /// Idempotent: Play never pauses and Pause never plays, whatever the UI believed a moment ago.
    private func remotePlay() {
        PlaybackIntent.bump()
        if RadioPlayer.shared.station != nil, RadioPlayer.shared.isActive { if RadioPlayer.shared.phase == .paused { RadioPlayer.shared.resume() }; return }
        // 3.4: sin nada puesto esta sesión, un play automático del sistema al abrir la app
        // NO arranca música (antes sonaba una canción sola y con volumen). Si el usuario ya
        // puso algo, el mando reanuda como siempre.
        if currentSong == nil && !online.isActive { if didPlayThisSession { siriPlay(query: nil) }; return }
        if online.isActive { if !online.wantsPlaying || !online.isPlaying { resume() }; return }
        resyncPlaybackState()
        if !isPlaying { resume() }
    }
    private func remotePause() {
        PlaybackIntent.bump()
        if RadioPlayer.shared.isActive { RadioPlayer.shared.pause(); return }
        if online.isActive { if online.wantsPlaying || online.isPlaying { softPause() }; return }
        resyncPlaybackState()
        if isPlaying { softPause() }
    }
}

extension MusicLibrary {
    /// Siri / Shortcuts: play a song or artist from the library by name, or just play/resume music.
    func siriPlay(query: String?) {
        PlaybackIntent.bump()
        let text = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            if let song = songs.first(where: { $0.displayTitle.musixContains(text) || $0.displayArtist.musixContains(text) }) { play(song) }
            else { errorMessage = LF("No encontré «%@» en tu biblioteca.", text) }
            return
        }
        if currentSong != nil { resume(); return }
        if let first = (shuffle ? songs.randomElement() : songs.first) { play(first) }
    }
    func siriPause() { PlaybackIntent.bump(); pause() }
    func siriNext() { next() }
    func siriPrevious() { previous() }
}

// MARK: - Night sounds (2.6.5)
// Everything here is generated on the iPhone with maths (filtered noise). No audio files, no copyrighted recordings, no network.

enum SleepAmbient: String, CaseIterable, Identifiable {
    case rain, storm, wind, waves, brown, pink, white
    var id: String { rawValue }
    var index: Int {
        switch self { case .rain: return 0; case .storm: return 1; case .wind: return 2; case .waves: return 3; case .brown: return 4; case .pink: return 5; case .white: return 6 }
    }
    var title: String {
        switch self {
        case .rain: return L("Lluvia"); case .storm: return L("Tormenta lejana"); case .wind: return L("Viento")
        case .waves: return L("Olas"); case .brown: return L("Ruido marrón"); case .pink: return L("Ruido rosa"); case .white: return L("Ruido blanco")
        }
    }
    var icon: String {
        switch self {
        case .rain: return "cloud.rain.fill"; case .storm: return "cloud.bolt.rain.fill"; case .wind: return "wind"
        case .waves: return "water.waves"; case .brown: return "waveform.path"; case .pink: return "waveform"; case .white: return "dot.radiowaves.left.and.right"
        }
    }
    var detail: String {
        switch self {
        case .rain: return L("Lluvia constante con gotas sueltas.")
        case .storm: return L("Lluvia con truenos graves y lejanos de vez en cuando.")
        case .wind: return L("Viento que sube y baja despacio.")
        case .waves: return L("Olas que llegan y se retiran.")
        case .brown: return L("Grave y suave, como un rumor.")
        case .pink: return L("Equilibrado, parecido a una cascada lejana.")
        case .white: return L("Sonido plano y constante.")
        }
    }
}

struct NoiseChannel {
    var lp1 = 0.0, lp2 = 0.0, lp3 = 0.0
    var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
    var brown = 0.0
    var drop = 0.0, dropStep = 0.1, dropPhase = 0.0
    mutating func pink(_ w: Double) -> Double {
        b0 = 0.99886 * b0 + w * 0.0555179; b1 = 0.99332 * b1 + w * 0.0750759; b2 = 0.96900 * b2 + w * 0.1538520
        b3 = 0.86650 * b3 + w * 0.3104856; b4 = 0.55000 * b4 + w * 0.5329522; b5 = -0.7616 * b5 - w * 0.0168980
        let out = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
        b6 = w * 0.115926
        return out * 0.11
    }
    mutating func brownNoise(_ w: Double) -> Double {
        brown = (brown + 0.02 * w) / 1.02
        return brown * 3.5
    }
}

/// Real-time noise generator. The render block only does arithmetic: no allocation, no locks, no Swift arrays.
final class NoiseState: @unchecked Sendable {
    var kind = 0
    private var rng: UInt64 = 0x2545F4914F6CDD1D
    private var left = NoiseChannel(), right = NoiseChannel()
    private var phaseA = 0.0, phaseB = 0.0
    private var thunder = 0.0, thunderRising = false, thunderBrown = 0.0
    @inline(__always) private func white() -> Double {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return Double(rng >> 11) / 4503599627370496.0 - 1.0
    }
    @inline(__always) private func rare(_ probability: Double) -> Bool { (white() + 1) * 0.5 < probability }
    private func sample(_ c: inout NoiseChannel, slow: Double, mid: Double) -> Double {
        let w = white()
        switch kind {
        case 0, 1:
            c.lp1 += 0.33 * (w - c.lp1)
            c.lp2 += 0.012 * (c.lp1 - c.lp2)
            var v = (c.lp1 - c.lp2) * (0.85 + 0.15 * slow) * 1.6
            if rare(0.00035) { c.drop = 0.5 + 0.5 * abs(white()); c.dropStep = 0.05 + 0.12 * abs(white()) }
            c.dropPhase += c.dropStep
            if c.dropPhase > 6.2831853 { c.dropPhase -= 6.2831853 }
            v += sin(c.dropPhase) * c.drop * 0.25
            c.drop *= 0.9985
            return v
        case 2:
            let p = c.pink(w)
            let a = 0.008 + 0.05 * (0.5 + 0.5 * mid)
            c.lp3 += a * (p - c.lp3)
            return c.lp3 * (4.0 + 2.5 * slow)
        case 3:
            let b = c.brownNoise(w)
            let swell = 0.5 + 0.5 * slow
            c.lp1 += 0.2 * (w - c.lp1)
            return b * (0.25 + 0.75 * swell * swell) * 1.4 + c.lp1 * 0.3 * swell * swell * swell
        case 4: return c.brownNoise(w) * 1.4
        case 5: return c.pink(w) * 1.8
        default: return w * 0.35
        }
    }
    func render(frames: Int, buffers: UnsafeMutableAudioBufferListPointer) {
        guard buffers.count > 0, let raw0 = buffers[0].mData else { return }
        let out0 = raw0.assumingMemoryBound(to: Float.self)
        var out1: UnsafeMutablePointer<Float>?
        if buffers.count > 1, let raw1 = buffers[1].mData { out1 = raw1.assumingMemoryBound(to: Float.self) }
        for f in 0..<frames {
            phaseA += 0.0000157; if phaseA > 6.2831853 { phaseA -= 6.2831853 }
            phaseB += 0.0000527; if phaseB > 6.2831853 { phaseB -= 6.2831853 }
            let slow = sin(phaseA), mid = sin(phaseB)
            var l = sample(&left, slow: slow, mid: mid)
            var r = sample(&right, slow: slow, mid: mid)
            if kind == 1 {
                if !thunderRising && thunder < 0.001 && rare(1.0 / (44100.0 * 40.0)) { thunderRising = true }
                if thunderRising { thunder += 0.00002; if thunder >= 1 { thunderRising = false } }
                else { thunder *= 0.999996 }
                thunderBrown = (thunderBrown + 0.02 * white()) / 1.02
                let rumble = thunderBrown * thunder * 2.2
                l += rumble; r += rumble
            }
            let gain = 0.5
            out0[f] = Float(max(-1, min(1, l * gain)))
            if let out1 { out1[f] = Float(max(-1, min(1, r * gain))) }
        }
    }
}

@MainActor
final class AmbientPlayer: ObservableObject {
    static let shared = AmbientPlayer()
    @Published private(set) var current: SleepAmbient?
    var isRunning: Bool { current != nil }
    private let engine = AVAudioEngine()
    private let state = NoiseState()
    private var node: AVAudioSourceNode?
    private var fadeTask: Task<Void, Never>?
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
    func start(_ kind: SleepAmbient, fadeIn: Double = 5) {
        buildIfNeeded()
        guard node != nil else { return }
        fadeTask?.cancel()
        state.kind = kind.index
        if current == nil { engine.mainMixerNode.outputVolume = 0 }
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { return }
        }
        current = kind
        fade(to: 1, seconds: fadeIn, done: nil)
    }
    func stop(fadeOut: Double = 3) {
        guard current != nil else { return }
        fade(to: 0, seconds: fadeOut) { [weak self] in
            self?.engine.stop()
            self?.current = nil
        }
    }
    /// Preview inside the timer screen: same sound, short fades.
    func togglePreview(_ kind: SleepAmbient) {
        if current == kind { stop(fadeOut: 0.6) } else { start(kind, fadeIn: 0.8) }
    }
    private func fade(to target: Float, seconds: Double, done: (() -> Void)?) {
        fadeTask?.cancel()
        let mixer = engine.mainMixerNode
        let from = mixer.outputVolume
        let steps = max(1, Int(seconds * 10))
        fadeTask = Task { @MainActor in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Task.isCancelled { return }
                mixer.outputVolume = from + (target - from) * Float(step) / Float(steps)
            }
            done?()
        }
    }
}


// MARK: - Musyx Lab 0.1.0: importar playlists públicas por enlace (Spotify / Apple Music)
struct ImportedTrack: Hashable { let title: String; let artist: String }
enum PlaylistImportError: LocalizedError {
    case badURL, unsupported, fetch, noTracks
    var errorDescription: String? {
        switch self {
        case .badURL: return "Ese enlace no es válido."
        case .unsupported: return "Ese enlace no es una playlist pública de Spotify o de Apple Music."
        case .fetch: return "No se pudo abrir la playlist. Comprueba tu conexión y que la lista sea pública."
        case .noTracks: return "No se encontraron canciones en esa playlist."
        }
    }
}
/// Lab: lee la página PÚBLICA de la lista (sin cuentas, sin claves) y saca título y artista de cada
/// canción. Spotify: JSON de la página embed. Apple Music: JSON «serialized-server-data» (y su ld+json
/// como reserva). Son páginas web: si Spotify o Apple las cambian, la importación dejará de funcionar
/// hasta arreglarla; las playlists ya creadas no se ven afectadas.
enum PlaylistImporter {
    /// 0.3.0 alpha 3 (fallo real del usuario): clasificar PRIMERO el enlace pegado. Los enlaces de
    /// «Compartir > Copiar enlace» de Spotify (con ?si=…) redirigen en móvil a spotify.app.link y el
    /// host resuelto ya no contiene «spotify.com», así que la app respondía «no soportado» con casi
    /// cualquier enlace copiado de verdad. Verificado en vivo (1 nov 2026): su enlace
    /// open.spotify.com/playlist/5ZBTR1BfnosgBeBX777a4H?si=… → spotify.app.link con UA de iPhone;
    /// sin ?si= o con UA de escritorio no redirige. El embed público sigue dando 100 pistas.
    static func fetch(_ raw: String) async throws -> (name: String, tracks: [ImportedTrack]) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.lowercased().hasPrefix("http") { text = "https://" + text }
        guard let url = URL(string: text) else { throw PlaylistImportError.badURL }
        if let route = Self.route(url) { return try await load(route) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        let resolved: URL
        do { let (_, response) = try await URLSession.shared.data(for: request); resolved = response.url ?? url }
        catch { throw PlaylistImportError.fetch }
        if let route = Self.route(resolved) { return try await load(route) }
        // spotify.app.link envuelve el enlace real en el parámetro $full_url / $fallback_url.
        if let inner = Self.unwrappedShareLink(resolved), let route = Self.route(inner) { return try await load(route) }
        throw PlaylistImportError.unsupported
    }
    private enum ProviderRoute { case spotify(URL), apple(URL) }
    private static func route(_ url: URL) -> ProviderRoute? {
        guard let host = url.host?.lowercased() else { return nil }
        if host.contains("spotify.com") && url.pathComponents.contains("playlist") { return .spotify(url) }
        if host.contains("apple.com") && url.path.contains("/playlist/") { return .apple(url) }
        return nil
    }
    private static func unwrappedShareLink(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(), host.hasSuffix("app.link") else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for name in ["$full_url", "$fallback_url", "full_url", "fallback_url"] {
            if let value = items.first(where: { $0.name == name })?.value, let inner = URL(string: value) { return inner }
        }
        return nil
    }
    private static func load(_ route: ProviderRoute) async throws -> (name: String, tracks: [ImportedTrack]) {
        switch route {
        case .spotify(let url): return try await fetchSpotify(url)
        case .apple(let url): return try await fetchApple(url)
        }
    }
    private static func html(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { throw PlaylistImportError.fetch }
        return text
    }
    private static func fetchSpotify(_ url: URL) async throws -> (name: String, tracks: [ImportedTrack]) {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(of: "playlist"), parts.indices.contains(index + 1) else { throw PlaylistImportError.unsupported }
        let id = parts[index + 1]
        guard let embed = URL(string: "https://open.spotify.com/embed/playlist/\(id)") else { throw PlaylistImportError.unsupported }
        let page = try await html(embed)
        guard let range = page.range(of: "<script id=\"__NEXT_DATA__\" type=\"application/json\">") else { throw PlaylistImportError.noTracks }
        let rest = page[range.upperBound...]
        guard let end = rest.range(of: "</script>"),
              let object = try? JSONSerialization.jsonObject(with: Data(rest[..<end.lowerBound].utf8)) else { throw PlaylistImportError.noTracks }
        var tracks: [ImportedTrack] = []
        var seen = Set<String>()
        var name = ""
        collectSpotify(object, into: &tracks, seen: &seen, name: &name)
        guard !tracks.isEmpty else { throw PlaylistImportError.noTracks }
        return (name.isEmpty ? "Playlist de Spotify" : name, tracks)
    }
    private static func collectSpotify(_ value: Any, into tracks: inout [ImportedTrack], seen: inout Set<String>, name: inout String) {
        if let dict = value as? [String: Any] {
            if let uri = dict["uri"] as? String, uri.hasPrefix("spotify:track:"),
               let title = dict["title"] as? String, !title.isEmpty {
                let artist = dict["subtitle"] as? String ?? ""
                if seen.insert(uri).inserted { tracks.append(ImportedTrack(title: title, artist: artist)) }
                return
            }
            if let list = dict["trackList"], list is [Any], name.isEmpty, let candidate = dict["name"] as? String { name = candidate }
            for child in dict.values { collectSpotify(child, into: &tracks, seen: &seen, name: &name) }
        } else if let array = value as? [Any] {
            for child in array { collectSpotify(child, into: &tracks, seen: &seen, name: &name) }
        }
    }
    private static func fetchApple(_ url: URL) async throws -> (name: String, tracks: [ImportedTrack]) {
        guard url.path.contains("/playlist/") else { throw PlaylistImportError.unsupported }
        let page = try await html(url)
        var name = ""
        var jsonName = ""
        var fallback: [ImportedTrack] = []
        let ldPattern = try! NSRegularExpression(pattern: "(?s)<script[^>]*type=\"application/ld\\+json\"[^>]*>(.*?)</script>")
        let whole = NSRange(page.startIndex..<page.endIndex, in: page)
        for match in ldPattern.matches(in: page, range: whole) {
            guard let range = Range(match.range(at: 1), in: page),
                  let object = try? JSONSerialization.jsonObject(with: Data(page[range].utf8)) as? [String: Any] else { continue }
            if jsonName.isEmpty, let candidate = object["name"] as? String { jsonName = candidate }
            if let list = object["track"] as? [[String: Any]] {
                for item in list {
                    if let title = item["name"] as? String, !title.isEmpty { fallback.append(ImportedTrack(title: title, artist: "")) }
                }
            }
        }
        name = jsonName
        var tracks: [ImportedTrack] = []
        var seen = Set<String>()
        let sdPattern = try! NSRegularExpression(pattern: "(?s)<script[^>]*id=\"serialized-server-data\"[^>]*>(.*?)</script>")
        if let match = sdPattern.firstMatch(in: page, range: whole),
           let range = Range(match.range(at: 1), in: page),
           let object = try? JSONSerialization.jsonObject(with: Data(page[range].utf8)) {
            collectApple(object, into: &tracks, seen: &seen)
        }
        if tracks.isEmpty { tracks = fallback }
        guard !tracks.isEmpty else { throw PlaylistImportError.noTracks }
        return (name.isEmpty ? "Playlist de Apple Music" : name, tracks)
    }
    private static func collectApple(_ value: Any, into tracks: inout [ImportedTrack], seen: inout Set<String>) {
        if let dict = value as? [String: Any] {
            if let title = dict["title"] as? String, let artist = dict["artistName"] as? String, !title.isEmpty {
                let key = title + "\u{1F}" + artist
                if seen.insert(key).inserted { tracks.append(ImportedTrack(title: title, artist: artist)) }
                return
            }
            for child in dict.values { collectApple(child, into: &tracks, seen: &seen) }
        } else if let array = value as? [Any] {
            for child in array { collectApple(child, into: &tracks, seen: &seen) }
        }
    }
}
/// Lab: elige el mejor resultado de YouTube para una pista importada. Exige título compatible Y
/// apoyo del artista (los vídeos de YouTube traen títulos ruidosos; sin artista claro no se arriesga).
enum OnlineTrackMatcher {
    static func pick(_ track: ImportedTrack, in results: [OnlineTrack]) -> OnlineTrack? {
        let title = TrackMatcher.normalize(track.title)
        guard !title.isEmpty else { return nil }
        let artist = TrackMatcher.normalize(track.artist)
        let importedTokens = TrackMatcher.artistTokens(track.artist)
        // 0.5.0 (medido con su lista: «Ayer 2»): la lista llega canciones primero y vídeos después;
        // con 8+ canciones los vídeos nunca se veían y temas que solo existen como vídeo quedaban
        // fuera. Ventana: 8 canciones + 4 vídeos, mismas puertas y mismo umbral para todos.
        let songs = results.filter { $0.isSong == true }.prefix(8)
        let videos = results.filter { $0.isSong != true }.prefix(4)
        var best: (score: Int, track: OnlineTrack)?
        for candidate in songs + videos {
            let candidateTitle = TrackMatcher.normalize(candidate.title)
            guard !candidateTitle.isEmpty,
                  candidateTitle == title || candidateTitle.contains(title) || title.contains(candidateTitle) else { continue }
            // 0.5.0: un número suelto de diferencia es OTRA canción («Ayer» ≠ «Ayer 2», «47» ≠ «47 2»);
            // palabras extra de crédito o formato no («Coronamos» = «Coronamos (Remix)»).
            if candidateTitle != title {
                let wantedTokens = Set(title.split(separator: " "))
                let offeredTokens = Set(candidateTitle.split(separator: " "))
                if wantedTokens.symmetricDifference(offeredTokens).contains(where: { $0.range(of: "^\\d+$", options: .regularExpression) != nil }) { continue }
            }
            var score = candidateTitle == title ? 2 : 1
            if !artist.isEmpty {
                let candidateArtist = TrackMatcher.normalize(candidate.artist)
                if candidateArtist == artist { score += 4 }
                else {
                    // 0.5.0 (fallo real medido con su lista: remixes con muchos artistas): YouTube
                    // Music pone el crédito COMPLETO en el propio título — «A Solas (Remix) (con
                    // Lyanno, Anuel AA, Brytiago y Alex Rose)» — y en los vídeos van en el título
                    // también. El apoyo de artista se mide contra título+artista del candidato.
                    // La PUERTA sigue siendo el título (arriba): esto solo suma confianza a una
                    // candidata cuyo título ya coincide; una canción distinta no entra por aquí.
                    let combined = TrackMatcher.creditTokens(candidate.artist + " " + candidate.title)
                    let common = importedTokens.intersection(combined).count
                    if !importedTokens.isEmpty, common * 2 >= importedTokens.count { score += 2 }
                }
            }
            if candidate.isSong == true { score += 1 }
            if best == nil || score > best!.score { best = (score, candidate) }
        }
        guard let best, best.score >= 3 else { return nil }
        return best.track
    }
}
/// Lab: empareja una pista importada con la biblioteca local. Título exacto ya vale; si hay artista en
/// el origen, suma confianza. Título exacto repetido en varias canciones tuyas y sin artista = ambiguo, no se añade.
enum TrackMatcher {
    static func normalize(_ raw: String) -> String {
        var text = raw.lowercased()
        for pattern in ["\\([^)]*\\)", "\\[[^\\]]*\\]"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        text = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
        text = text.replacingOccurrences(of: "[^a-z0-9ñ ]", with: " ", options: .regularExpression)
        return text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    static func artistTokens(_ raw: String) -> Set<String> {
        Set(normalize(raw).split(separator: " ").map(String.init)).subtracting(["de", "del", "la", "el", "los", "las", "y", "the", "and", "con", "con"])
    }
    /// 0.5.0: variante para el APOYO DE ARTISTA. normalize() quita todo lo entre «(…)», que es
    /// justo donde YouTube Music pone el crédito completo («(con Lyanno, Anuel AA…)»). Aquí solo
    /// se quitan los caracteres de corchete, conservando los nombres. El título se compara con la
    /// regla de siempre; esto solo alimenta la coincidencia de artistas del matcher online.
    static func creditTokens(_ raw: String) -> Set<String> {
        var text = raw.lowercased()
        for pattern in ["\\(", "\\)", "\\[", "\\]"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return artistTokens(text)
    }
    static func match(_ track: ImportedTrack, in songs: [Song]) -> Song? {
        let title = normalize(track.title)
        guard !title.isEmpty else { return nil }
        let artist = normalize(track.artist)
        let importedTokens = artistTokens(track.artist)
        var best: (score: Int, song: Song)?
        var exactTitleCount = 0
        for song in songs {
            let songTitle = normalize(song.displayTitle)
            let titleScore: Int
            if songTitle == title { titleScore = 2; exactTitleCount += 1 }
            else if !songTitle.isEmpty, songTitle.contains(title) || title.contains(songTitle) { titleScore = 1 }
            else { continue }
            var score = titleScore
            if !artist.isEmpty {
                let songArtist = normalize(song.displayArtist)
                if songArtist == artist { score += 4 }
                else {
                    let common = importedTokens.intersection(artistTokens(song.displayArtist)).count
                    if !importedTokens.isEmpty, common * 2 >= importedTokens.count { score += 2 }
                }
            }
            if best == nil || score > best!.score { best = (score, song) }
        }
        guard let best, best.score >= 2 else { return nil }
        // Título exacto sin apoyo de artista y repetido en tu biblioteca: ambiguo, no se arriesga.
        if best.score == 2, artist.isEmpty, exactTitleCount > 1 { return nil }
        return best.song
    }
}


// MARK: - 4.0.0 build 5: la sesión de escucha sobrevive al cierre de la app
struct SavedSession: Codable {
    var currentID: UUID?
    var elapsed: Double
    var queueIDs: [UUID]
    var userQueue: [UUID]
    var track: OnlineTrack?
    var list: [OnlineTrack]
    /// 4.0.0 b139 (BUILD 2, punto 2): historial de reproduccion y pila «adelante» (opcionales: las sesiones guardadas por versiones anteriores siguen leyendose).
    var history: [UUID]? = nil
    var forward: [UUID]? = nil
    /// 4.0.0 b141 (punto 2, causa real): con Aleatorio, «Tu lista de reproducción» sale de shuffledUpcoming, y sin Aleatorio parte de listAnchor;
    /// ninguno se guardaba, así que la cola reaparecia vacía o desde otro punto. Se guardan junto a lo ya reproducido.
    var shuffled: [UUID]? = nil
    var anchor: UUID? = nil
    var playedIDs: [UUID]? = nil
}

extension MusicLibrary {
    private var sessionURL: URL { directory.appendingPathComponent("session.json") }
    /// Guarda canción actual, segundo exacto y colas. Se llama al cambiar de canción, cada pocos segundos y al salir de la app.
    func persistSession() {
        guard !sessionRestoring, let id = currentID else { return }
        var saved = SavedSession(currentID: id, elapsed: 0, queueIDs: queueIDs, userQueue: userQueue, track: nil, list: [], history: Array(history.suffix(300)), forward: forwardStack, shuffled: shuffledUpcoming, anchor: listAnchor, playedIDs: Array(played.prefix(2000)))
        if online.isActive {
            saved.elapsed = online.elapsed
            if savedOnlineID == nil, let track = online.track { var ref = track; ref.streamURL = nil; saved.track = ref; saved.list = Array(online.currentList.prefix(80)).map { var r = $0; r.streamURL = nil; return r } }
        } else {
            saved.elapsed = lanes[active].songID == id ? lanes[active].position : elapsed
        }
        // b196 (BUILD 9, punto 2): el JSON de la sesion (colas + historial + hasta 2000 reproducidas) se codificaba y se
        // escribia a disco de forma atomica EN EL HILO PRINCIPAL cada 5 s: una escritura atomica bloquea el hilo hasta que el
        // sistema termina y era un pico de bloqueo periodico fijo. Ahora se codifica y escribe fuera del hilo principal
        // (mismo patron que Stats.save). Los dos UserDefaults de abajo son baratos y se quedan aqui para que la reanudacion
        // rapida siga siendo inmediata.
        let target = sessionURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: target, options: .atomic) }
        }
        UserDefaults.standard.set(saved.elapsed, forKey: "session.elapsedQuick"); UserDefaults.standard.set(id.uuidString, forKey: "session.elapsedQuickID")
    }
    /// 4.0.0 b140 (punto 2): cola, «a continuacion» y pila «adelante» se guardan 0,6 s despues de cambiar (antes esperaban al reloj de 5 s,
    /// y cerrar la app de golpe perdia el cambio). Tambien se guarda al pausar con la posicion REAL (antes pause() guardaba la posicion vieja).
    func schedulePersistSession() {
        persistDebounce?.cancel()
        persistDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            self.persistSession()
        }
    }
    /// 4.0.0 b139 (BUILD 2, punto 2): solo el segundo actual, barato (dos claves de UserDefaults), cada segundo.
    /// Asi, aunque cierres la app de golpe, se reanuda en el segundo exacto y no hasta 5 s antes.
    func persistElapsedQuick() {
        guard !sessionRestoring, let id = currentID else { return }
        let value: Double
        if online.isActive { value = online.elapsed } else { value = lanes[active].songID == id ? lanes[active].position : elapsed }
        // b196 (BUILD 9, punto 2): si nada ha cambiado (en pausa o mismo segundo), no se escribe. Antes eran dos
        // escrituras en UserDefaults cada segundo SIEMPRE, incluso con la app pausada.
        if id == lastQuickID, value == lastQuickValue { return }
        lastQuickID = id; lastQuickValue = value
        UserDefaults.standard.set(value, forKey: "session.elapsedQuick"); UserDefaults.standard.set(id.uuidString, forKey: "session.elapsedQuickID")
    }
    /// Al abrir: deja la canción cargada y PAUSADA en el segundo donde se quedó, con su cola. Pulsar play sigue desde ahí.
    func restoreSession() {
        guard currentID == nil, !online.isActive, let raw = try? Data(contentsOf: sessionURL),
              var saved = try? JSONDecoder().decode(SavedSession.self, from: raw), let id = saved.currentID else { return }
        // El segundo guardado cada segundo (si es de esta misma cancion) es mas reciente que el del archivo.
        if UserDefaults.standard.string(forKey: "session.elapsedQuickID") == id.uuidString, UserDefaults.standard.object(forKey: "session.elapsedQuick") != nil {
            saved.elapsed = UserDefaults.standard.double(forKey: "session.elapsedQuick")
        }
        sessionRestoring = true
        defer { sessionRestoring = false }
        let validIDs = Set(songs.map(\.id))
        let queue = saved.queueIDs.filter { validIDs.contains($0) }
        if !queue.isEmpty { queueIDs = queue }
        userQueue = saved.userQueue.filter { validIDs.contains($0) }
        if history.isEmpty, let savedHistory = saved.history { history = savedHistory.filter { validIDs.contains($0) } }
        if shuffledUpcoming.isEmpty, let savedShuffled = saved.shuffled { shuffledUpcoming = savedShuffled.filter { validIDs.contains($0) } }
        if listAnchor == nil, let savedAnchor = saved.anchor, validIDs.contains(savedAnchor) { listAnchor = savedAnchor }
        if played.isEmpty, let savedPlayed = saved.playedIDs { played = Set(savedPlayed.filter { validIDs.contains($0) }) }
        if forwardStack.isEmpty, let savedForward = saved.forward { forwardStack = savedForward.filter { validIDs.contains($0) } }
        if let song = song(withID: id) {
            if song.filename.isEmpty {
                currentID = id; savedOnlineID = id; elapsed = saved.elapsed; duration = song.seconds ?? 0
                pendingResume = (nil, [], saved.elapsed)
            } else {
                do {
                    try lanes[active].load(directory.appendingPathComponent(song.filename), id: id, start: saved.elapsed)
                    applyEQ(); currentID = id; duration = lanes[active].length; elapsed = lanes[active].offset; isPlaying = false
                } catch { return }
            }
        } else if let track = saved.track {
            let transient = Self.transientSong(track)
            onlineSong = transient; currentID = transient.id; elapsed = saved.elapsed; duration = track.seconds ?? 0
            pendingResume = (track, saved.list, saved.elapsed)
        } else { return }
        updateNowPlaying()
    }
}

/// b221 (punto 6): descarga una emisión HLS entera a un paquete local (.movpkg) con
/// AVAssetDownloadURLSession, la única vía del sistema para bajar HLS. Exige sesión en segundo plano.
private final class HLSDownloadBox: NSObject, AVAssetDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private var onProgress: (@Sendable (Double) -> Void)?
    private var session: AVAssetDownloadURLSession?
    private var expectedSeconds: Double = 0
    private var downloadedPackage: URL?
    func download(url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        onProgress = progress
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration), duration.isValid, duration.seconds > 0 {
            expectedSeconds = duration.seconds
        }
        let config = URLSessionConfiguration.background(withIdentifier: "musyx.hls." + UUID().uuidString)
        let session = AVAssetDownloadURLSession(configuration: config, assetDownloadDelegate: self, delegateQueue: nil)
        self.session = session
        guard let task = session.makeAssetDownloadTask(asset: asset, assetTitle: "video", assetArtworkData: nil, options: nil) else {
            session.invalidateAndCancel()
            throw NSError(domain: "Musix", code: 50, userInfo: [NSLocalizedDescriptionKey: L("No se pudo empezar la descarga del vídeo.")])
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                task.resume()
            }
        } onCancel: { task.cancel() }
    }
    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        guard expectedSeconds > 0 else { return }
        var loaded = 0.0
        for value in loadedTimeRanges { loaded += value.timeRangeValue.duration.seconds }
        onProgress?(min(1, loaded / expectedSeconds))
    }
    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        downloadedPackage = location
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.invalidateAndCancel()
        if let error {
            // b222: el localizedDescription de AVFoundation a veces es solo "Error desconocido";
            // se envuelve con dominio y codigo reales (y el error subyacente) para poder diagnosticarlo.
            let ns = error as NSError
            var parts = "\(ns.domain) \(ns.code)"
            if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError { parts += " <- \(under.domain) \(under.code)" }
            continuation?.resume(throwing: NSError(domain: "Musix", code: 52, userInfo: [NSLocalizedDescriptionKey: "HLS \(parts)"]))
        } else if let downloadedPackage {
            continuation?.resume(returning: downloadedPackage)
        } else {
            continuation?.resume(throwing: NSError(domain: "Musix", code: 51, userInfo: [NSLocalizedDescriptionKey: L("La descarga del vídeo terminó sin archivo.")]))
        }
        continuation = nil
    }
}

/// b222: último valor publicado de una descarga de audio (para publicar solo cada 2 %).
private final class DownloadProgressGate: @unchecked Sendable { var last = -1.0 }

#if DEBUG && targetEnvironment(simulator)
/// b214: solo simulador y solo en Debug. Ayudas para las capturas de demostración del CI; no existen en la app que se instala en el iPhone.
extension MusicLibrary {
    func demoPlay(_ song: Song) { playFromStart(song) }
    func demoSetHistory(_ ids: [UUID]) { history = ids }
    func demoDropVideoCopy(_ song: Song) { removeVideoCopies(song.id) }
}
#endif

#if DEBUG && targetEnvironment(simulator) && MUSYX_VISUAL_TEST
extension MusicLibrary {
    func seedInicioPreview() -> Bool {
        var list = songs.sorted { $0.title < $1.title }
        guard list.count == 12, list.allSatisfy({ $0.title.hasPrefix("Demo ") && $0.onlineTrack == nil }) else { return false }
        let artists = ["Luna de muestra", "Brisa de muestra", "Norte de muestra"]
        let albums = ["Luz azul", "A contraluz", "Costa dorada", "Cielo abierto", "Noche sin fin", "En el aire"]
        let genres = ["Dance", "Reggaetón", "Pop español", "Rap latino", "Pop latino", "Trap latino"]
        for i in list.indices {
            list[i].artist = artists[(i / 2) % artists.count]
            list[i].album = albums[i / 2]
            list[i].genre = genres[i / 2]
            ListeningStats.shared.seedInicioPreview(list[i], plays: list.count - i)
        }
        songs = list
        history = list.dropFirst().prefix(6).map { $0.id }
        let first = list[0]
        sessionRestoring = true
        defer { sessionRestoring = false }
        do {
            try lanes[active].load(directory.appendingPathComponent(first.filename), id: first.id)
            queueIDs = list.map { $0.id }; currentID = first.id; duration = lanes[active].length
            return true
        } catch { return false }
    }
}
#endif
