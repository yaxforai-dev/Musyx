import SwiftUI
import AppIntents
import UserNotifications
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
#if os(iOS)
import ActivityKit
#endif
import WidgetKit
#if DEBUG && targetEnvironment(simulator)
import AVFoundation
#endif

@main
struct MusixApp: App {
    // 3.0.18: not observed (it was @StateObject). The scene only calls actions on it (open URL, scene phase), and ContentView
    // filters what it observes. A computed property keeps the lazy first use of the singleton that @StateObject's autoclosure had,
    // after init() has set the defaults; MusixPlaybackOwner.library is a static let, so it lives for the whole process
    // (audio intents already create it without a scene).
    private var library: MusicLibrary { MusixPlaybackOwner.library }
    @Environment(\.scenePhase) private var scenePhase
    init() {
        #if !MUSYX_VISUAL_TEST
        MusyxAccount.configure()
        #endif
        // 3.2 beta: the default URL cache is tiny (512 KB memory / 10 MB disk), so streaming covers were downloaded again and again.
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 400 * 1024 * 1024)
        let ud = UserDefaults.standard
        if !ud.bool(forKey: "ivoryDefault14") {
            ud.set("ivory", forKey: "accent")
            ud.set(true, forKey: "ivoryDefault14")
        }
        // 3.0.0 Alpha 11: títulos de barra en la sans del sistema (el diseño anterior usaba serifa).
        #if os(iOS)
        let big = UIFont.systemFont(ofSize: 34, weight: .bold)
        let small = UIFont.systemFont(ofSize: 17, weight: .semibold)
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: big]
        UINavigationBar.appearance().titleTextAttributes = [.font: small]
        #endif
    }
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator) && MUSYX_VISUAL_TEST
            HomeSimulatorPreview(library: library)
            #else
            ContentView(library: library)
            #if os(macOS)
            .frame(minWidth: 860, minHeight: 560)
            #endif
            .onAppear {
                MusicLibrary.shared = library
                // 3.2 beta 5: calienta la resolución de audio online en segundo plano (visitor de
                // YouTube), para que la primera canción online de la sesión no pague ese viaje extra.
                Task { await OnlineCatalog.shared.warmUp() }
                #if os(iOS)
                IOSOnMac.applyWindowLimits()
                // 0.5.4 («LOS WIDGET IGUALES»): el widget de bloqueo nunca se recargaba (solo se
                // recargaban Ahora suena/Play/Radio), así que iOS podía seguir sirviendo su
                // snapshot viejo tras actualizar la app. Una recarga al abrir fuerza el redibujado.
                WidgetCenter.shared.reloadTimelines(ofKind: "MusixLockWidget")
                #endif
                _ = MandoService.shared
                // 0.6.2: el Mando usa la sesion de la cuenta Musyx; al abrir la app se restaura la
                // sesion guardada y el Mando se conecta solo, sin tocar nada.
                Task { await MusyxAccount.shared.refresh(); MandoService.shared.syncSession() }
                ListeningStats.shared.attach(library)
                library.restoreSession()
#if DEBUG && targetEnvironment(simulator)
                if let screen = UserDefaults.standard.string(forKey: "demoScreen") { Task { await DemoMode.run(library: library, screen: screen) } }
#endif
                // b209 (BUILD 11): «Reanudar al abrir» (Ajustes > Reproducción): la última canción empieza a sonar sola.
                if UserDefaults.standard.bool(forKey: "resumeOnOpen"), library.currentID != nil {
                    Task { @MainActor in try? await Task.sleep(nanoseconds: 800_000_000); if !library.isPlaying { library.togglePlayback() } }
                }
                #if DEBUG && targetEnvironment(simulator)
                let demoActive = UserDefaults.standard.string(forKey: "demoScreen") != nil || UserDefaults.standard.bool(forKey: "noPrompt")
                #else
                let demoActive = false
                #endif
                if ListenNudge.enabled, !demoActive, !ProcessInfo.processInfo.isiOSAppOnMac { ListenNudge.requestPermission() }
            }
                .onOpenURL { url in
                    // Widgets: musix://play, musix://shuffle, musix://streaming
                    guard url.scheme == "musix" else { return }
                    switch url.host {
                    case "play": library.siriPlay(query: nil)
                    case "shuffle": library.shuffle = true; library.siriPlay(query: nil)
                    default: break
                    }
                }
                .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in library.persistSession() }
                .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in library.persistElapsedQuick() }
                #if os(iOS)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in library.persistSession() }
                #endif
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { library.persistSession(); ListeningStats.shared.save(); ListenNudge.schedule(); library.persistEQNow() }
                    else if phase == .inactive { library.persistSession(); library.persistEQNow() }
                    else if phase == .active { ListenNudge.cancel(); MusicLibrary.shared = library; library.reapplyEQ() }
                }
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Importar música…") { NotificationCenter.default.post(name: .musyxImportMusic, object: nil) }
                    .keyboardShortcut("o", modifiers: .command)
            }
            CommandMenu("Reproducción") {
                Button("Reproducir / Pausar") { library.togglePlayback() }.keyboardShortcut("p", modifiers: [.command, .option])
                Button("Siguiente") { library.next() }.keyboardShortcut(.rightArrow, modifiers: .command)
                Button("Anterior") { library.previous() }.keyboardShortcut(.leftArrow, modifiers: .command)
                Divider()
                Button("Aleatorio") { library.shuffle.toggle() }.keyboardShortcut("s", modifiers: [.command, .shift])
            }
        }
        #endif
        #if os(macOS)
        // Ajustes de Mac (⌘,): la misma pantalla de Ajustes de la app, en su propia ventana.
        Settings {
            NavigationStack { SettingsView(library: library, accent: Accent.white.color) }
                .frame(width: 540, height: 680)
                .preferredColorScheme(.dark)
        }
        #endif
    }
}

/// Automatic local reminders. The app chooses the times itself (nobody picks an hour):
/// it learns at which hours of the day you usually listen (only while listening stats are on, only on this iPhone)
/// and schedules up to two reminders per day at those hours for the next 7 days. Without enough data it uses 13:00 and 19:00.
/// Scheduled when the app goes to the background, cleared when it opens, never between 23:00 and 09:00.
enum ListenNudge {
    static let messages = [
        "Tu música te está esperando. Dale al play y que suene.",
        "Hace rato que no suena nada. ¿Te pongo tu canción favorita?",
        "Un ratito de música te cambia el día. Vuelve a Musyx.",
        "Ponte los auriculares, respira y deja que suene lo que te gusta.",
        "Tu playlist te echa de menos. Pásate a escucharla.",
        "Hoy también merece banda sonora. Abre Musyx.",
        "Una canción y ya está: vuelve a escuchar música.",
        "Pausa el mundo un momento y pon tu canción del día.",
        "Tus canciones favoritas siguen aquí. Vuelve a escucharlas.",
        "Cuando quieras, Musyx pone la música.",
        "Un poco de música para el siguiente rato. ¿Play?",
        "Tu mejor plan ahora mismo: subir el volumen."
    ]
    static let artistMessages = [
        "Hoy toca %@. Dale al play.",
        "¿Te apetece un rato de %@?",
        "%@ te espera en Musyx."
    ]
    static var enabled: Bool { UserDefaults.standard.object(forKey: "nudgeEnabled") as? Bool ?? true }
    private static let histogramKey = "listenHours"
    /// Called by the listening stats every few seconds of playback.
    static func recordListening() {
        var counts = (UserDefaults.standard.array(forKey: histogramKey) as? [Int]) ?? []
        if counts.count != 24 { counts = Array(repeating: 0, count: 24) }
        counts[Calendar.current.component(.hour, from: Date())] += 1
        UserDefaults.standard.set(counts, forKey: histogramKey)
    }
    /// Hours (09 to 22) chosen automatically, in ascending order. Two hours at least 3 h apart.
    static func plannedHours() -> [Int] {
        let counts = (UserDefaults.standard.array(forKey: histogramKey) as? [Int]) ?? []
        _ = counts
        // Build 5: simple reminder, no learned hours. One fixed reminder per day.
        return [19]
    }
    static func requestPermission() {
        // b222: en las capturas del CI (-noPrompt) nunca se pide el permiso, para no tapar la app.
        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "noPrompt") { return }
        #endif
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    static func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: (0..<24).map { "musix.nudge.\($0)" })
    }
    static func schedule() {
        cancel()
        guard enabled else { return }
        let center = UNUserNotificationCenter.current()
        let calendar = Calendar.current
        let hours = plannedHours()
        let artists = (UserDefaults.standard.stringArray(forKey: "listen.topArtists") ?? []).filter { !$0.isEmpty }
        var pool = messages.shuffled()
        var created = 0
        for day in 0..<7 {
            for hour in hours {
                guard created < 20 else { return }
                guard let base = calendar.date(byAdding: .day, value: day, to: Date()),
                      let when = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: base),
                      when > Date().addingTimeInterval(30 * 60) else { continue }
                let content = UNMutableNotificationContent()
                content.title = "Musyx"
                // El aviso cambia: rota por los mensajes y de vez en cuando nombra un artista escuchado.
                if pool.isEmpty { pool = messages.shuffled() }
                var body = pool.removeFirst()
                if let artist = artists.randomElement(), created % 2 == 0, let at = body.range(of: "%@") {
                    body = body.replacingCharacters(in: at, with: artist)
                }
                content.body = body
                content.sound = .default
                let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: when)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                center.add(UNNotificationRequest(identifier: "musix.nudge.\(created)", content: content, trigger: trigger))
                created += 1
            }
        }
    }
}

// MARK: - Siri and Shortcuts (App Intents)
enum MusixIntentBridge {
    @MainActor static func library() async -> MusicLibrary {
        // Ruta en frío garantizada: tocar el dueño único CREA la biblioteca aunque Siri lance la
        // app sin abrir escena (MusixPlaybackOwner, ver NowPlayingActivity.swift); su init carga
        // el índice guardado de canciones de forma síncrona, así que la entidad puede resolver
        // «Pon <canción>» sin que el usuario abra la app antes.
        MusixPlaybackOwner.library
    }
}
struct PlayMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "Reproducir música"
    static let description = IntentDescription("Reproduce o reanuda tu música en Musyx.")
    static let openAppWhenRun: Bool = true
    @MainActor func perform() async throws -> some IntentResult {
        let library = await MusixIntentBridge.library(); library.siriPlay(query: nil)
        return .result()
    }
}
/// Canción concreta de la biblioteca para Siri/Atajos: «Pon <canción> en Musyx».
/// AppEntity + EntityStringQuery es el mecanismo oficial para parámetros en frases de
/// App Shortcuts (un String libre NO pasa la validación de metadata).
struct SongEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Canción")
    static let defaultQuery = SongEntityQuery()
    let id: UUID
    let title: String
    let artist: String
    init(song: Song) { id = song.id; title = song.displayTitle; artist = song.displayArtist }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist)")
    }
}
struct SongEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [SongEntity] {
        let library = await MusixIntentBridge.library()
        return library.songs.filter { identifiers.contains($0.id) }.map { SongEntity(song: $0) }
    }
    /// Búsqueda por texto hablado: devuelve TODAS las coincidencias; si hay varias, el sistema
    /// muestra la lista de desambiguación; si no hay ninguna, Siri responde que no la encuentra.
    @MainActor func entities(matching string: String) async throws -> [SongEntity] {
        let library = await MusixIntentBridge.library()
        return library.songs.filter { $0.displayTitle.musixContains(string) || $0.displayArtist.musixContains(string) }.map { SongEntity(song: $0) }
    }
    @MainActor func suggestedEntities() async throws -> [SongEntity] {
        let library = await MusixIntentBridge.library()
        return library.songs.prefix(30).map { SongEntity(song: $0) }
    }
}
struct PlaySongIntent: AppIntent {
    static let title: LocalizedStringResource = "Reproducir una canción"
    static let description = IntentDescription("Busca una canción o artista de tu biblioteca y la reproduce.")
    static let openAppWhenRun: Bool = true
    @Parameter(title: "Canción o artista", requestValueDialog: "¿Qué canción o artista quieres?") var song: SongEntity
    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        // Reutiliza la reproducción existente (library.play), con error honesto si la canción ya no está.
        let library = await MusixIntentBridge.library()
        if let found = library.songs.first(where: { $0.id == song.id }) { library.play(found) }
        else { library.errorMessage = LF("No encontré «%@» en tu biblioteca.", song.title) }
        return .result()
    }
}
struct PauseMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "Pausar música"
    static let description = IntentDescription("Pausa la música de Musyx.")
    static let openAppWhenRun: Bool = true
    @MainActor func perform() async throws -> some IntentResult {
        let library = await MusixIntentBridge.library(); library.siriPause()
        return .result()
    }
}
struct PreviousSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Canción anterior"
    static let description = IntentDescription("Vuelve a la canción anterior en Musyx.")
    static let openAppWhenRun: Bool = true
    @MainActor func perform() async throws -> some IntentResult {
        let library = await MusixIntentBridge.library(); library.siriPrevious()
        return .result()
    }
}
struct NextSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Siguiente canción"
    static let description = IntentDescription("Pasa a la siguiente canción de Musyx.")
    static let openAppWhenRun: Bool = true
    @MainActor func perform() async throws -> some IntentResult {
        let library = await MusixIntentBridge.library(); library.siriNext()
        return .result()
    }
}
struct MusixShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayMusicIntent(), phrases: [
            "Pon música en \(.applicationName)", "Pon música con \(.applicationName)", "Pon mi música en \(.applicationName)",
            "Reproduce música en \(.applicationName)", "Reproduce música con \(.applicationName)", "Pon canciones en \(.applicationName)",
            "Dale al play en \(.applicationName)", "Pon \(.applicationName)", "Play music in \(.applicationName)"
        ], shortTitle: "Reproducir", systemImageName: "play.fill")
        AppShortcut(intent: PlaySongIntent(), phrases: [
            "Reproduce una canción en \(.applicationName)", "Play a song in \(.applicationName)",
            "Quiero escuchar una canción en \(.applicationName)", "Pon una canción en \(.applicationName)",
            "Pon \(\.$song) en \(.applicationName)", "Pon la canción \(\.$song) en \(.applicationName)",
            "Reproduce \(\.$song) en \(.applicationName)", "Escuchar \(\.$song) en \(.applicationName)"
        ], shortTitle: "Canción", systemImageName: "music.note")
        AppShortcut(intent: PauseMusicIntent(), phrases: [
            "Pausa \(.applicationName)", "Pause \(.applicationName)"
        ], shortTitle: "Pausar", systemImageName: "pause.fill")
        AppShortcut(intent: NextSongIntent(), phrases: [
            "Siguiente canción en \(.applicationName)", "Next song in \(.applicationName)",
            "Pasa a la siguiente canción en \(.applicationName)", "Pasa la canción en \(.applicationName)",
            "Pasa de canción en \(.applicationName)", "Salta la canción en \(.applicationName)"
        ], shortTitle: "Siguiente", systemImageName: "forward.fill")
        AppShortcut(intent: PreviousSongIntent(), phrases: [
            "Canción anterior en \(.applicationName)", "Vuelve a la canción anterior en \(.applicationName)",
            "Previous song in \(.applicationName)"
        ], shortTitle: "Anterior", systemImageName: "backward.fill")
        AppShortcut(intent: StartOnlyIntent(), phrases: [
            "Empieza ONLY en \(.applicationName)", "Modo estudio en \(.applicationName)", "Empieza a estudiar con \(.applicationName)"
        ], shortTitle: "Empezar ONLY", systemImageName: "moon.fill")
        AppShortcut(intent: StopOnlyIntent(), phrases: [
            "Para ONLY en \(.applicationName)", "Termina el modo estudio en \(.applicationName)"
        ], shortTitle: "Parar ONLY", systemImageName: "stop.fill")
    }
}

/// 4.0.0 b184 (peticion suya): eleccion de logo — Nota (predeterminado, el "posible musyx")
/// o la clave de sol clasica. Cambia el icono de la pantalla de inicio (iOS), el logo dentro
/// de la app y el del widget. La eleccion se guarda en estandar (app) y en el App Group (widget).
enum AppLogoChoice {
    static let groupSuite = "group.com.yax.musix.iphone"
    static var current: String { UserDefaults.standard.string(forKey: "logoChoice") ?? "nota" }
    static var inAppLogoAsset: String { current == "clave" ? "AboutLogoClave" : "AboutLogo" }
    static func apply(_ choice: String) {
        UserDefaults.standard.set(choice, forKey: "logoChoice")
        UserDefaults(suiteName: groupSuite)?.set(choice, forKey: "logoChoice")
        #if os(iOS)
        WidgetCenter.shared.reloadAllTimelines()
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let name = choice == "clave" ? "AppIconAlt" : nil
        if UIApplication.shared.alternateIconName != name {
            UIApplication.shared.setAlternateIconName(name)
        }
        #endif
    }
}

// MARK: - Now playing Live Activity (lock screen and Dynamic Island) + durable snapshot for the home widget (App Group).
@MainActor
enum NowPlayingActivity {
    #if os(iOS)
    private static var current: Activity<MusixNowPlayingAttributes>?
    private struct Publication {
        let title: String?
        let artist: String
        let isPlaying: Bool
        let artwork: Data?
        let widgetArtwork: Data?
    }
    private static var pending: Task<Void, Never>?
    private static var queued: Publication?
    private static var lastState: MusixNowPlayingAttributes.ContentState?
    /// Latest wins while an update is in flight. Updates run in order and are never cancelled.
    static func publish(title: String?, artist: String, isPlaying: Bool, artwork: Data? = nil, widgetArtwork: Data? = nil) {
        queued = Publication(title: title, artist: artist, isPlaying: isPlaying, artwork: artwork, widgetArtwork: widgetArtwork)
        guard pending == nil else { return }
        pending = Task { @MainActor in
            while queued != nil {
                // Coalesce source switches without cancelling an in-flight ActivityKit update.
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard let next = queued else { break }
                queued = nil
                await apply(next)
            }
            pending = nil
        }
    }
    private static func apply(_ next: Publication) async {
        guard let title = next.title else { await end(); return }
        let filename = NowPlayingSnapshot.write(title: title, artist: next.artist, isPlaying: next.isPlaying,
                                               artwork: next.widgetArtwork ?? next.artwork)
        var state = MusixNowPlayingAttributes.ContentState(title: title, artist: next.artist,
                                                          isPlaying: next.isPlaying, artwork: next.artwork)
        state.artStamp = (next.widgetArtwork ?? next.artwork).map(NowPlayingActivity.artStamp)
        state.artworkFile = filename
        // Measure the COMPLETE payload, including filename and artwork stamp.
        if let size = try? JSONEncoder().encode(state).count, size > 3500 { state.artwork = nil }
        if state != lastState { WidgetCenter.shared.reloadTimelines(ofKind: "MusixNowPlayingWidget") }
        // 4.0.0 b181 (BUILD 7): Ajustes > Accesibilidad deja elegir si hay actividad en vivo.
        // Apagada: el snapshot del widget home se sigue escribiendo; solo se salta ActivityKit.
        let liveOn = UserDefaults.standard.object(forKey: "access.liveActivity") == nil || UserDefaults.standard.bool(forKey: "access.liveActivity")
        guard liveOn else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let usable = Activity<MusixNowPlayingAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        let activity = current.flatMap { candidate in usable.first(where: { $0.id == candidate.id }) } ?? usable.first
        if let activity {
            current = activity
            guard state != lastState else { return }
            await activity.update(ActivityContent(state: state, staleDate: nil))
            lastState = state
        } else {
            do {
                current = try Activity.request(attributes: MusixNowPlayingAttributes(name: "Musyx"),
                                               content: ActivityContent(state: state, staleDate: nil), pushType: nil)
                lastState = state
            } catch {
                current = nil; lastState = nil
                NSLog("MusyxWidgets: Activity request failed: %@", String(describing: error))
            }
        }
    }
    /// 4.0.0 b181: apaga solo la actividad en vivo (Ajustes > Accesibilidad); el snapshot del
    /// widget home se conserva (end() lo borraría). Al reactivarla, el próximo publish() la crea de nuevo.
    static func endLiveActivitiesOnly() {
        lastState = nil
        current = nil
        for activity in Activity<MusixNowPlayingAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
    static func end() async {
        lastState = nil
        NowPlayingSnapshot.clear()
        for activity in Activity<MusixNowPlayingAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        current = nil
        WidgetCenter.shared.reloadTimelines(ofKind: "MusixNowPlayingWidget")
    }
    #else
    // OMITIDO EN MAC (pendiente de verificar en el SDK): la Live Activity de "Ahora suena" usa ActivityKit, y no hay
    // documentación verificable de que exista en macOS ni de su versión mínima. Aquí solo se refresca el widget.
    static func publish(title: String?, artist: String, isPlaying: Bool, artwork: Data? = nil, widgetArtwork: Data? = nil) {
        // El snapshot App Group es solo de iOS (el widget home es iOS); aquí no hay nada que guardar.
        WidgetCenter.shared.reloadTimelines(ofKind: "MusixNowPlayingWidget")
    }
    static func end() async { WidgetCenter.shared.reloadTimelines(ofKind: "MusixNowPlayingWidget") }
    static func endLiveActivitiesOnly() { }
    #endif
    /// 0.5.9: sello corto del contenido de una caratula (FNV-1a). No es seguridad, solo detectar
    /// "es otra imagen" para que la actividad se actualice cuando la caratula llega o cambia.
    private static func artStamp(_ data: Data) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in data { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }
    /// Fix 4: small square artwork for the activity state and the "Ahora suena" widget (state must stay under 4 KB).
    static func smallJPEG(_ image: UIImage) -> Data? {
        // Fix 5: el límite de 4 KB de ActivityKit es sobre el estado CODIFICADO y Data se codifica en
        // base64 (un 33 % más): con 2800 bytes el JSON superaba el tope de 3600 de publish() y la
        // carátula se quitaba en silencio. Tope ahora 2200 bytes (base64 ≈ 2934 + título/artista < 3600).
        for (side, quality) in [(96.0, 0.45), (96.0, 0.3), (72.0, 0.45), (72.0, 0.3), (56.0, 0.35), (44.0, 0.3), (40.0, 0.25), (32.0, 0.2)] as [(CGFloat, CGFloat)] {
            guard image.size.width > 0, image.size.height > 0 else { return nil }
            let scale = max(side / image.size.width, side / image.size.height)
            let draw = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1 // side is PIXELS, never side * device screen scale.
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            let scaled = renderer.image { _ in
                image.draw(in: CGRect(x: (side - draw.width) / 2, y: (side - draw.height) / 2, width: draw.width, height: draw.height))
            }
            if let data = scaled.jpegData(compressionQuality: quality), data.count <= 2200 { return data }
        }
        return nil
    }
    /// 0.5.5: carátula para el snapshot del widget home, SIN el tope de 4 KB de ActivityKit (va por
    /// fichero compartido): 256 px cubren con margen el hueco del widget en pantallas 3x.
    static func widgetJPEG(_ image: UIImage) -> Data? {
        for (side, quality) in [(256.0, 0.7), (256.0, 0.55), (192.0, 0.6), (160.0, 0.5)] as [(CGFloat, CGFloat)] {
            guard image.size.width > 0, image.size.height > 0 else { return nil }
            let scale = max(side / image.size.width, side / image.size.height)
            let draw = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1 // side is PIXELS, never side * device screen scale.
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            let scaled = renderer.image { _ in
                image.draw(in: CGRect(x: (side - draw.width) / 2, y: (side - draw.height) / 2, width: draw.width, height: draw.height))
            }
            if let data = scaled.jpegData(compressionQuality: quality), data.count <= 80_000 { return data }
        }
        return nil
    }
}

#if DEBUG && targetEnvironment(simulator) && !MUSYX_VISUAL_TEST
/// b214: modo demostración SOLO para el simulador del CI (argumento de arranque -demoScreen). Crea canciones y vídeos de prueba generados
/// por código, abre cada pantalla y deja que el CI haga la captura. No existe fuera de Debug + simulador.
enum DemoMode {
    static func wav(_ name: String, _ freq: Double, _ seconds: Int) -> URL? {
        let rate = 22050
        let count = rate * seconds
        var data = Data()
        func u32(_ value: UInt32) { var x = value.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func u16(_ value: UInt16) { var x = value.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        data.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + count * 2)); data.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        data.append("data".data(using: .ascii)!); u32(UInt32(count * 2))
        var samples = [Int16](repeating: 0, count: count)
        for index in 0..<count { samples[index] = Int16(sin(2 * Double.pi * freq * Double(index) / Double(rate)) * 6000) }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".wav")
        do { try data.write(to: url); return url } catch { return nil }
    }
    static func video(_ name: String, _ seconds: Int) async -> URL? {
        let tmp = FileManager.default.temporaryDirectory
        let silent = tmp.appendingPathComponent("solo-imagen-" + name + ".mp4")
        let out = tmp.appendingPathComponent(name + ".mp4")
        try? FileManager.default.removeItem(at: silent)
        try? FileManager.default.removeItem(at: out)
        guard let writer = try? AVAssetWriter(outputURL: silent, fileType: .mp4) else { return nil }
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 320]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let attributes: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA), kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 320]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let fps = 15
        let total = seconds * fps
        for frame in 0..<total {
            while !input.isReadyForMoreMediaData { try? await Task.sleep(nanoseconds: 5_000_000) }
            guard let pool = adaptor.pixelBufferPool else { return nil }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let pixels = buffer else { return nil }
            CVPixelBufferLockBaseAddress(pixels, [])
            let info: UInt32 = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            if let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: 320, height: 320, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) {
                let t = Double(frame) / Double(total)
                context.setFillColor(CGColor(red: 0.1 + 0.8 * t, green: 0.2, blue: 0.9 - 0.7 * t, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
                context.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.1, alpha: 1))
                context.fillEllipse(in: CGRect(x: 20 + 220 * t, y: 110, width: 60, height: 100))
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: Int32(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed, let sound = wav("sonido-" + name, 220, seconds) else { return nil }
        let videoAsset = AVURLAsset(url: silent)
        let audioAsset = AVURLAsset(url: sound)
        guard let videoSource = try? await videoAsset.loadTracks(withMediaType: .video).first,
              let audioSource = try? await audioAsset.loadTracks(withMediaType: .audio).first else { return nil }
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: Double(seconds) - 0.2, preferredTimescale: 600))
        do {
            try videoTrack.insertTimeRange(range, of: videoSource, at: .zero)
            try audioTrack.insertTimeRange(range, of: audioSource, at: .zero)
        } catch { return nil }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetMediumQuality) else { return nil }
        exporter.outputURL = out
        exporter.outputFileType = .mp4
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { continuation.resume() }
        }
        return exporter.status == .completed ? out : nil
    }
    static func post(_ name: String) { NotificationCenter.default.post(name: Notification.Name("musyxDemo"), object: name) }
    @MainActor static func run(library: MusicLibrary, screen: String) async {
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        if library.songs.count < 8 {
            var urls: [URL] = []
            let freqs: [Double] = [262, 294, 330, 349, 392, 440]
            for (index, freq) in freqs.enumerated() { if let url = wav("Demo " + String(index + 1), freq, 20) { urls.append(url) } }
            if let url = await video("Vídeo demo", 20) { urls.append(url) }
            if let url = await video("Vídeo viejo", 20) { urls.append(url) }
            await library.importFiles(urls)
            if let old = library.songs.first(where: { $0.title == "Vídeo viejo" }) { library.demoDropVideoCopy(old) }
        }
        if screen == "ytdl" {
            // Prueba real de la descarga de vídeo de YouTube desde la red del Mac de CI (solo DEBUG + simulador): escribe el resultado en Documents/ytdl.txt.
            let track = OnlineTrack(id: "jNQXAC9IVRw", source: .youtube, title: "Me at the zoo", artist: "jawed", seconds: 19, artworkURL: nil, streamURL: nil)
            let log = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ytdl.txt")
            try? "empieza\n".write(to: log, atomically: true, encoding: .utf8)
            library.networkNotice = nil
            library.downloadVideo(track)
            var waited = 0
            while waited < 150 {
                try? await Task.sleep(nanoseconds: 1_000_000_000); waited += 1
                if library.isVideoDownloaded(track) || library.networkNotice != nil { break }
            }
            let ok = library.isVideoDownloaded(track)
            let hasVideo = library.songs.contains { $0.title == "Me at the zoo" && $0.isVideo == true }
            let line = (ok ? "OK" : "FALLO") + " tras \(waited) s; en biblioteca como vídeo: \(hasVideo); aviso: " + (library.networkNotice ?? "ninguno") + "\n"
            try? line.write(to: log, atomically: true, encoding: .utf8)
            // b222: misma prueba real para la descarga de AUDIO (mecanismo downloadOnline), misma pista.
            library.errorMessage = nil
            library.downloadOnline(track)
            var waitedAudio = 0
            while waitedAudio < 150 {
                try? await Task.sleep(nanoseconds: 1_000_000_000); waitedAudio += 1
                if library.isDownloaded(track) || library.errorMessage != nil { break }
            }
            let okAudio = library.isDownloaded(track)
            let audioLine = "AUDIO: " + (okAudio ? "OK" : "FALLO") + " tras \(waitedAudio) s; aviso: " + (library.errorMessage ?? "ninguno") + "\n"
            let previous = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            try? (previous + audioLine).write(to: log, atomically: true, encoding: .utf8)
            return
        }
        if screen == "online" {
            // b222: flujo real de usuario (petición suya): BUSCAR un vídeo online con la misma búsqueda
            // de la app, ponerlo y pulsar descargar audio y vídeo, con el reproductor abierto. Deja el
            // resultado de extremo a extremo en Documents/online.txt.
            let log = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("online.txt")
            library.networkNotice = nil
            library.errorMessage = nil
            var line = "BUSQUEDA: "
            do {
                let results = try await OnlineCatalog.shared.searchSongsAndVideos("big buck bunny", source: .youtube)
                let track = results.first(where: { $0.isSong != true }) ?? results.first
                if let track {
                    line += "\(results.count) resultados; elegido: \(track.title) — \(track.artist) [\(track.id)], \(Int(track.seconds ?? 0)) s\n"
                    try? line.write(to: log, atomically: true, encoding: .utf8)
                    library.startOnline(track, list: [track])
                    try? await Task.sleep(nanoseconds: 9_000_000_000)
                    post("player")
                    // Las descargas se lanzan justo antes de las capturas del CI (~24/27 s) para que
                    // el indicador "Descargando ..." salga en marcha en la imagen.
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    library.downloadOnline(track)
                    library.downloadVideo(track)
                    var waited = 0
                    while waited < 60 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000); waited += 1
                        let audioDone = library.isDownloaded(track) || library.errorMessage != nil
                        let videoDone = library.isVideoDownloaded(track) || library.networkNotice != nil
                        if audioDone && videoDone { break }
                    }
                    line += "RESULTADO tras \(waited) s: audio \(library.isDownloaded(track) ? "OK" : "FALLO") (aviso: \(library.errorMessage ?? "ninguno")); video \(library.isVideoDownloaded(track) ? "OK" : "FALLO") (aviso: \(library.networkNotice ?? "ninguno"))\n"
                    // b223 (punto 6): repro de «favorito de dos toques» — se marca la online que
                    // suena y se comprueba que el modelo lo refleja al PRIMER toque.
                    if let song = library.onlineSong {
                        let wasFav = library.isFav(song)
                        library.toggleFavoriteAny(song)
                        let nowFav = library.isFav(song)
                        line += "FAVORITO 1 toque: \(nowFav != wasFav ? "sí" : "NO (falla el modelo)") (antes: \(wasFav), después: \(nowFav))\n"
                    } else {
                        line += "FAVORITO: sin canción online activa que marcar\n"
                    }
                    // b223 (punto 10): diagnóstico de portadas de playlists públicas con una búsqueda
                    // real de las suyas (la IP de este sandbox no la deja pasar YouTube; el Mac sí).
                    do {
                        let lists = try await OnlineCatalog.shared.publicPlaylists("omar courtz mix")
                        let withArt = lists.filter { $0.artworkURL != nil }.count
                        line += "PLAYLISTS: \(lists.count) listas, \(withArt) con portada\n"
                        if let art = lists.first(where: { $0.artworkURL != nil })?.artworkURL {
                            let loaded = await CoverImageStore.shared.load(art)
                            line += "PORTADA carga: \(loaded != nil ? "sí" : "NO")\n"
                        }
                    } catch {
                        line += "PLAYLISTS fallo: \(error.localizedDescription)\n"
                    }
                    line += "RESULTADO: completo\n"
                } else {
                    line += "0 resultados\nRESULTADO: sin pista que probar\n"
                }
            } catch {
                line += "fallo: \(error.localizedDescription)\nRESULTADO: búsqueda fallida\n"
            }
            try? line.write(to: log, atomically: true, encoding: .utf8)
            post("player")
            return
        }
        if screen == "seed" { return }
        var plain: [Song] = library.songs.filter { $0.isVideo != true && $0.title.hasPrefix("Demo ") }.sorted { $0.title < $1.title }
        if plain.isEmpty { plain = library.songs.filter { $0.isVideo != true } }
        if screen == "home" {
            // b223 (punto 9): captura de Inicio tal cual abre (raíl «Recomendado para ti»), sin
            // abrir el reproductor: así el CI enseña si las tarjetas salen a su tamaño o rotas.
            library.demoSetHistory(Array(plain.prefix(4)).map { $0.id })
            return
        }
        let target: Song?
        switch screen {
        case "video": target = library.songs.first(where: { $0.title == "Vídeo demo" })
        case "video-viejo": target = library.songs.first(where: { $0.title == "Vídeo viejo" })
        default: target = plain.first
        }
        if screen.hasPrefix("settings") {
            post(screen)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            post(screen)
            return
        }
        guard let song = target else { return }
        if screen == "video-viejo" { library.demoDropVideoCopy(song) }
        library.demoPlay(song)
        library.demoSetHistory(plain.filter { $0.id != song.id }.prefix(4).map { $0.id })
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        post("player")
        if screen == "queue" || screen == "queue-history" {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            post("queue")
        }
        if screen == "queue-history" {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            post("queue-history")
        }
    }
}
#endif

#if DEBUG && targetEnvironment(simulator) && MUSYX_VISUAL_TEST
@MainActor private struct HomeSimulatorPreview: View {
    let library: MusicLibrary
    @State private var ready = false
    @State private var error = false
    private static func fixtureWAV(_ name: String, _ freq: Double, _ seconds: Int) -> URL? {
        let rate = 22050
        let count = rate * seconds
        var data = Data()
        func u32(_ value: UInt32) { var x = value.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func u16(_ value: UInt16) { var x = value.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        data.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + count * 2)); data.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        data.append("data".data(using: .ascii)!); u32(UInt32(count * 2))
        var samples = [Int16](repeating: 0, count: count)
        for index in 0..<count { samples[index] = Int16(sin(2 * Double.pi * freq * Double(index) / Double(rate)) * 1000) }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".wav")
        do { try data.write(to: url); return url } catch { return nil }
    }
    var body: some View {
        Group {
            if ready { ContentView(library: library) }
            else if error { Text("No se pudo preparar la prueba visual") }
            else { ProgressView("Preparando la prueba visual") }
        }.task {
            guard !ready, !error else { return }
            if library.songs.isEmpty {
                let urls = (0..<12).compactMap { Self.fixtureWAV(String(format: "Demo %02d", $0 + 1), 220 + Double($0) * 19, 2) }
                await library.importFiles(urls)
            }
            guard library.seedInicioPreview() else { error = true; return }
            ready = true
        }
    }
}
#endif
