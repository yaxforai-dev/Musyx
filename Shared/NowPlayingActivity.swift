import Foundation
#if os(iOS)
import ActivityKit
#endif

#if os(iOS)
/// Shared by the app (starts and updates it) and the widget extension (draws it).
struct MusixNowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var isPlaying: Bool
        /// Fix 4: caratula pequena (JPEG) para el widget "Ahora suena". Opcional: actividades creadas por versiones viejas decodifican sin ella.
        var artwork: Data? = nil
        /// 0.5.9: sello de la caratula del snapshot App Group. La actividad lee la caratula del
        /// fichero compartido (sin tope de 4 KB), pero la vista solo se redibuja cuando CAMBIA el
        /// estado: si la caratula llega tarde y el JPEG pequeno no entra en el payload, sin este
        /// sello el estado seria identico y no habria update ni repintado. Cambia con la caratula.
        var artStamp: String? = nil
        var artworkFile: String? = nil
    }
    var name: String
}
#endif

// 0.5.5 («el widget home ni va»): canal durable y DOCUMENTADO entre la app y la extensión de
// widgets. Activity.activities/activityUpdates visto desde el proceso de la extensión no tiene
// garantía Apple de mostrar actividades creadas por la app; el canal soportado para pasar datos
// app -> extensión es un contenedor compartido por App Group (WWDC 2026, sesión 277; capability
// disponible también para cuentas gratuitas según la tabla oficial de capabilities de Apple).
// La app escribe un snapshot en cada publish; la extensión lo lee al generar la timeline.
// Grupo exclusivo de Lab (no lo usa ni Musyx normal ni Lite).
enum NowPlayingSnapshot {
    struct State: Codable {
        var title: String
        var artist: String
        var isPlaying: Bool
        var hasTrack: Bool
        var updatedAt: Date
        var artworkFile: String?
    }
    static let groupID = "group.com.yax.musix.iphone"
    private static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) }
    private static var stateURL: URL? { container?.appendingPathComponent("nowplaying.json") }
    private static var artURL: URL? { container?.appendingPathComponent("nowplaying.jpg") }
    /// Escritura atómica (temporal + renombrado): el lector ve el estado anterior o el nuevo,
    /// nunca uno a medias. Se escribe primero la carátula y luego el JSON, así el JSON nunca
    /// referencia una carátula que aún no existe. Sin App Group accesible (p.ej. Mac) no hace nada.
    // 0.5.11: clase de proteccion EXPLICITA hasta el primer desbloqueo. La actividad en vivo se
    // dibuja con el iPhone bloqueado: sin la clase explicita la lectura del App Group dependia del
    // valor por defecto del sistema. Tras el primer desbloqueo el fichero se lee aunque este bloqueado.
    @discardableResult
    static func write(title: String, artist: String, isPlaying: Bool, artwork: Data?) -> String? {
        guard let stateURL else { return nil }
        var filename: String?
        if let artwork, let container {
            var hash: UInt64 = 0xcbf29ce484222325
            for byte in artwork { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            let name = "cover-" + String(hash, radix: 16) + ".jpg"
            let url = container.appendingPathComponent(name)
            do {
                if !FileManager.default.fileExists(atPath: url.path) {
                    try artwork.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
                filename = name
            } catch { filename = nil }
        }
        let state = State(title: title, artist: artist, isPlaying: isPlaying, hasTrack: true,
                          updatedAt: Date(), artworkFile: filename)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        // Keep prior images while an older activity state can still be rendered. Bound disk use.
        if let container, let files = try? FileManager.default.contentsOfDirectory(at: container, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in files where url.lastPathComponent.hasPrefix("cover-") && url.lastPathComponent != filename {
                if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                   let date = values.contentModificationDate,
                   Date().timeIntervalSince(date) > 12 * 3600 { try? FileManager.default.removeItem(at: url) }
            }
        }
        return filename
    }
    static func artwork(named filename: String) -> Data? {
        guard filename == "nowplaying.jpg" || (filename.hasPrefix("cover-") && filename.hasSuffix(".jpg") &&
              filename.dropFirst(6).dropLast(4).allSatisfy({ $0.isHexDigit })),
              let container else { return nil }
        return try? Data(contentsOf: container.appendingPathComponent(filename))
    }
    /// Parada o fin de sesión: el widget vuelve a su estado neutro en vez de enseñar una canción
    /// que ya no suena.
    static func clear() {
        guard let stateURL else { return }
        let state = State(title: "", artist: "", isPlaying: false, hasTrack: false, updatedAt: Date(), artworkFile: nil)
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        if let artURL { try? FileManager.default.removeItem(at: artURL) }
    }
    /// Lectura coherente: nil si no hay pista, si el JSON no decodifica o si el snapshot tiene
    /// más de 12 h (si la app murió sin parar, no mostrar un «sonando» congelado para siempre;
    /// es el mismo horizonte de vida que tiene una Live Activity en pantalla de bloqueo).
    static func read() -> (state: State, artwork: Data?)? {
        guard let stateURL, let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(State.self, from: data), state.hasTrack,
              Date().timeIntervalSince(state.updatedAt) <= 12 * 3600 else { return nil }
        var art: Data?
        if let filename = state.artworkFile { art = artwork(named: filename) }
        return (state, art)
    }
}

// Compiled in both targets. AudioPlaybackIntent asks iOS to execute perform in the app process.
import AppIntents
import WidgetKit

enum MusixTransportAction: String, AppEnum {
    case toggle, play, pause, next, previous, shuffle
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Control de música"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .toggle: "Play / Pausa", .play: "Reproducir", .pause: "Pausar", .next: "Siguiente",
        .previous: "Anterior", .shuffle: "Aleatorio"
    ]
}
struct MusixTransportIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Controlar Musyx"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Acción") var action: MusixTransportAction
    init() { action = .toggle }
    init(action: MusixTransportAction) { self.action = action }
    @MainActor func perform() async throws -> some IntentResult {
        #if !MUSIX_WIDGET
        let library = MusixPlaybackOwner.library
        library.resyncPlaybackState()
        switch action {
        case .toggle:
            // 3.2.4 (2º pase): con la radio sonando, el botón manda sobre la RADIO, igual que los
            // controles remotos del sistema; antes podía arrancar música encima de la emisora.
            if RadioPlayer.shared.isActive { RadioPlayer.shared.toggle() }
            else if library.currentSong == nil { library.siriPlay(query: nil) } else { library.togglePlayback() }
        case .play:
            // 3.2.4 (3er pase): play es IDEMPOTENTE con la radio: reanuda si está en pausa y no
            // hace nada si ya suena (un toggle aquí PAUSABA una radio que ya sonaba).
            if RadioPlayer.shared.isActive {
                if RadioPlayer.shared.phase == .paused { RadioPlayer.shared.resume() }
            } else { library.siriPlay(query: nil) }
        case .pause:
            // 3.2.4 (3er pase): pause también enruta la radio (antes la dejaba sonando).
            if RadioPlayer.shared.isActive { PlaybackIntent.bump(); RadioPlayer.shared.pause() }
            else { PlaybackIntent.bump(); library.pause() }
        case .next: library.next()
        case .previous: library.previous()
        case .shuffle: library.shuffle = true; library.siriPlay(query: nil)
        }
        library.resyncPlaybackState()
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: "MusixPlayWidget")
        WidgetCenter.shared.reloadTimelines(ofKind: "MusixNowPlayingWidget")
        return .result()
    }
}
/// 3.2.4 (petición suya, widget de radio): pone o pausa la última emisora (o la primera del
/// catálogo). AudioPlaybackIntent ejecuta perform EN el proceso de la app, donde vive RadioPlayer.
struct MusixRadioIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Radio de Musyx"
    static var openAppWhenRun: Bool = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        #if !MUSIX_WIDGET
        _ = MusixPlaybackOwner.library
        RadioPlayer.shared.toggleLastOrFirst()
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: "MusixRadioWidget")
        return .result()
    }
}
#if !MUSIX_WIDGET
/// One playback owner, even when an audio intent starts the app without opening a scene.
@MainActor enum MusixPlaybackOwner {
    static let library: MusicLibrary = {
        let library = MusicLibrary()
        MusicLibrary.shared = library
        ListeningStats.shared.attach(library)
        return library
    }()
}
#endif
