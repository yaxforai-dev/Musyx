import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import PhotosUI
import AVKit
import MediaPlayer
import Combine
import WebKit

/// 3.4.8: app de iPhone/iPad ejecutándose en un Mac («Diseñado para iPad»). Según Apple,
/// ProcessInfo.isiOSAppOnMac indica que el proceso es una app de iPhone o iPad en un Mac (iOS 14+).
/// Todo lo de abajo solo actúa cuando es true: en iPhone y en iPad real no cambia nada.
enum IOSOnMac {
    static let active: Bool = ProcessInfo.processInfo.isiOSAppOnMac
    /// Dos columnas en iPhone/iPad (igual que antes); en ventana de Mac, adaptativas con tarjeta de tamaño normal.
    static func columns(_ spacing: CGFloat?, minimum: CGFloat = 170) -> [GridItem] {
        active ? [GridItem(.adaptive(minimum: minimum), spacing: spacing)]
               : [GridItem(.flexible(), spacing: spacing), GridItem(.flexible(), spacing: spacing)]
    }
    #if os(iOS)
    /// Tamaño mínimo de ventana. Apple: si sizeRestrictions es nil el sistema no permite fijarlo; sin comprobar
    /// qué devuelve en una app de iPad en Mac, por eso es opcional y no hace nada si es nil.
    @MainActor static func applyWindowLimits() {
        guard active else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.sizeRestrictions?.minimumSize = CGSize(width: 900, height: 600)
        }
    }
    #endif
}
/// Ancho de lectura en ventana de Mac; sin efecto fuera de ella.
struct IOSOnMacReadable: ViewModifier {
    let background: Color
    func body(content: Content) -> some View {
        if IOSOnMac.active {
            content.frame(maxWidth: 1180).frame(maxWidth: .infinity).background(background)
        } else { content }
    }
}
/// Anchos de la barra lateral y atajos de teclado en ventana de Mac; sin efecto fuera de ella.
struct IOSOnMacSidebar: ViewModifier {
    @ObservedObject var library: MusicLibrary
    func body(content: Content) -> some View {
        if IOSOnMac.active {
            content
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
                .background {
                    Group {
                        Button("") { library.next() }.keyboardShortcut(.rightArrow, modifiers: .command)
                        Button("") { library.previous() }.keyboardShortcut(.leftArrow, modifiers: .command)
                        Button("") { library.togglePlayback() }.keyboardShortcut(.space, modifiers: [.command, .option])
                    }.opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                }
        } else { content }
    }
}

private let night = Color.black
/// Localized text for String-typed values (SwiftUI literals localize automatically).
func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }
func LF(_ key: String, _ args: CVarArg...) -> String { String(format: NSLocalizedString(key, comment: ""), arguments: args) }
extension Font {
    /// 3.0.0 Alpha 11: el nuevo diseño usa la sans del sistema (las referencias no llevan serifa).
    static func musixSerif(_ style: Font.TextStyle, _ weight: Font.Weight = .regular) -> Font { Font.system(style, weight: weight) }
}

/// 4.0.0 b184: asset del logo segun Ajustes > Icono de la app (se rele al pintar cada vista).
private func musyxLogoImageName() -> String { AppLogoChoice.inAppLogoAsset }

enum Accent: String, CaseIterable {
    case purple, pink, blue, mint, orange, white, ivory
    var label: String {
        switch self { case .purple: return "Morado"; case .pink: return "Rosa"; case .blue: return "Azul"; case .mint: return "Menta"; case .orange: return "Naranja"; case .white: return "Blanco"; case .ivory: return "Marfil" }
    }
    var onAccent: Color { (self == .white || self == .ivory) ? .black : .white }
    var color: Color {
        switch self { case .purple: return Color(red: 0.69, green: 0.48, blue: 1)
        case .pink: return Color(red: 1, green: 0.18, blue: 0.33); case .blue: return Color(red: 0, green: 0.5333, blue: 1)
        case .mint: return .mint; case .orange: return .orange; case .white: return .white
        case .ivory: return Color(red: 0.93, green: 0.86, blue: 0.68) }
    }
}

// 4.0.0 b183 (BUILD 7): clave de entorno PROPIA para el "Reducir movimiento" de Ajustes > Accesibilidad.
/// La del sistema (\ .accessibilityReduceMotion) es de SOLO LECTURA: .environment(\ .accessibilityReduceMotion, ...)
/// no compila ("Cannot convert value of type KeyPath<EnvironmentValues, Bool>...", fallo de b181 en iOS y Mac).
/// Con clave propia si se puede propagar desde la raiz; cada vista la suma a la del sistema.
struct AppReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var appReduceMotion: Bool {
        get { self[AppReduceMotionKey.self] }
        set { self[AppReduceMotionKey.self] = newValue }
    }
}

enum LibrarySort: String, CaseIterable {
    case az, za, newest, oldest
    var label: String {
        switch self { case .az: return "A-Z"; case .za: return "Z-A"; case .newest: return L("Más nuevas"); case .oldest: return L("Más viejas") }
    }
    func precedes(_ a: String, _ b: String, indexA: Int, indexB: Int) -> Bool {
        switch self {
        case .newest: return indexA > indexB
        case .oldest: return indexA < indexB
        case .az, .za:
            let order = a.localizedStandardCompare(b)
            if order == .orderedSame { return indexA < indexB }
            return self == .az ? order == .orderedAscending : order == .orderedDescending
        }
    }
}
struct LibrarySortOptions: View {
    @Binding var value: String
    var body: some View {
        ForEach(LibrarySort.allCases, id: \.self) { sort in
            Button { value = sort.rawValue } label: {
                if value == sort.rawValue { Label(sort.label, systemImage: "checkmark") }
                else { Text(sort.label) }
            }
        }
    }
}

#if os(iOS)
final class KeyboardTapDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = KeyboardTapDelegate()
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view: UIView? = touch.view
        while let current = view {
            if current is UITextField || current is UITextView { return false }
            view = current.superview
        }
        if SearchFieldRegistry.contains(touch) { return false }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}
/// 3.0.18: every SearchBar registers an invisible anchor view over its capsule. The window-wide "tap outside closes the
/// keyboard" recogniser ignores touches that land inside one of these frames, so a tap on the capsule outside the text
/// itself (icon, border, clear button) no longer asks for focus and closes the keyboard in the same touch.
final class SearchFieldRegistry {
    static let anchors = NSHashTable<UIView>.weakObjects()
    static func contains(_ touch: UITouch) -> Bool {
        guard let window = touch.window else { return false }
        let point = touch.location(in: window)
        for view in anchors.allObjects where view.window === window {
            if view.convert(view.bounds, to: window).contains(point) { return true }
        }
        return false
    }
}
struct SearchFieldAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        SearchFieldRegistry.anchors.add(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}
enum KeyboardDismiss {
    /// One tap recogniser on every window: tapping anywhere outside a text field closes the keyboard.
    /// It never cancels the touch, so rows and buttons keep working.
    @MainActor static func install() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if (window.gestureRecognizers ?? []).contains(where: { $0.name == "musix.dismiss-keyboard" }) { continue }
                let tap = UITapGestureRecognizer(target: window, action: #selector(UIView.endEditing(_:)))
                tap.name = "musix.dismiss-keyboard"
                tap.cancelsTouchesInView = false
                tap.delegate = KeyboardTapDelegate.shared
                window.addGestureRecognizer(tap)
            }
        }
    }
}
#else
/// Mac: no hay teclado en pantalla que cerrar; el campo de búsqueda no necesita ancla.
struct SearchFieldAnchor: View { var body: some View { Color.clear.frame(width: 0, height: 0).allowsHitTesting(false) } }
enum KeyboardDismiss { @MainActor static func install() {} }
#endif
/// Build 5: the mini player is passed down through the environment, so every pushed screen can show it.
struct MiniPlayerBarKey: EnvironmentKey { static let defaultValue: AnyView? = nil }
extension EnvironmentValues {
    var miniPlayerBar: AnyView? {
        get { self[MiniPlayerBarKey.self] }
        set { self[MiniPlayerBarKey.self] = newValue }
    }
}
/// Beta 4: loading view for the screens that show offline music (Canciones, Álbumes, Artistas, Playlist, detail lists).
struct OfflineLoadingOverlay: ViewModifier {
    @ObservedObject private var state = OfflineLoadState.shared
    @State private var pulse = false
    func body(content: Content) -> some View {
        content.overlay {
            if state.loading {
                ZStack {
                    night.ignoresSafeArea()
                    VStack(spacing: 18) {
                        Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 84, height: 84)
                            .scaleEffect(pulse ? 1.06 : 0.94).opacity(pulse ? 1 : 0.7)
                        ProgressView().tint(.secondary)
                        Text("Cargando tu música…").font(.musixSerif(.subheadline, .semibold)).foregroundStyle(.secondary)
                    }
                }
                .transition(.opacity)
                .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true } }
            }
        }
        .animation(.easeOut(duration: 0.25), value: state.loading)
    }
}
#if os(iOS)
/// Measures where the system tab bar starts (distance from the bottom of the window), so the single mini player can sit right above it.
final class TabBarProbeView: UIView {
    var report: ((CGFloat) -> Void)?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        for delay in [0.0, 0.15, 0.5, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.measure() }
        }
    }
    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        DispatchQueue.main.async { [weak self] in self?.measure() }
    }
    private static func findTabBar(in view: UIView) -> UITabBar? {
        if let bar = view as? UITabBar { return bar }
        for child in view.subviews { if let found = findTabBar(in: child) { return found } }
        return nil
    }
    func measure() {
        guard let window, let bar = Self.findTabBar(in: window), !bar.isHidden, bar.bounds.height > 0 else { return }
        let frame = bar.convert(bar.bounds, to: window)
        let value = max(0, window.bounds.height - frame.minY)
        if value > 20 { report?(value) }
    }
}
struct TabBarTopReader: UIViewRepresentable {
    @Binding var inset: CGFloat
    func makeUIView(context: Context) -> TabBarProbeView {
        let view = TabBarProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: TabBarProbeView, context: Context) {
        let binding = $inset
        view.report = { value in
            if abs(binding.wrappedValue - value) > 0.5 { binding.wrappedValue = value }
        }
    }
}
#else
/// Mac: la navegación es la barra lateral, no hay barra de pestañas que medir.
struct TabBarTopReader: View {
    @Binding var inset: CGFloat
    var body: some View { Color.clear.frame(width: 0, height: 0).allowsHitTesting(false) }
}
#endif
extension View { func offlineLoading() -> some View { modifier(OfflineLoadingOverlay()) } }
struct MiniPlayerInset: ViewModifier {
    @Environment(\.miniPlayerBar) private var bar
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let bar { bar }
        }
    }
}
extension View { func miniPlayerInset() -> some View { modifier(MiniPlayerInset()) } }
/// Where "Ir al artista / Ir al álbum" from the player leads.
struct PlayerJump: Identifiable {
    let id = UUID()
    let name: String
    let isAlbum: Bool
    let online: Bool
    let albumTitle: String
}

enum AppTab: String, CaseIterable, Identifiable {
    case songs, albums, artists, playlists, online, mix, stats, only, mando, settings
    var id: String { rawValue }
    var title: String {
        switch self { case .songs: return L("Canciones"); case .albums: return L("Álbumes"); case .artists: return L("Artistas")
        case .playlists: return L("Playlist"); case .online: return L("Streaming"); case .mix: return "Mix"; case .stats: return L("Estadísticas"); case .only: return "ONLY"; case .mando: return "Mando"; case .settings: return L("Ajustes") }
    }
    var icon: String {
        switch self { case .songs: return "music.note"; case .albums: return "square.stack"; case .artists: return "person.2"
        case .playlists: return "music.note.list"; case .online: return "network"; case .mix: return "arrow.triangle.merge"; case .stats: return "chart.bar"; case .only: return "moon.fill"; case .mando: return "airplayaudio"; case .settings: return "gearshape" }
    }
    var subtitle: String {
        switch self { case .songs: return L("Toda tu música"); case .albums: return L("Por álbum"); case .artists: return L("Por artista")
        case .playlists: return L("Favoritos y listas"); case .online: return L("Buscar, escuchar y descargar"); case .mix: return L("Transiciones entre canciones"); case .stats: return L("Lo que más escuchas"); case .only: return L("Enfoque, temporizador y sonidos"); case .mando: return L("Tus dispositivos y dónde suena"); case .settings: return L("Apariencia, audio e información") }
    }
    static let defaultBar = "songs,playlists,mix"
    /// Streaming is always the first tab; the user chooses up to 3 more. The fifth slot is "Más".
    static let maxInBar = 3
    /// Tabs shown in the bottom bar (canonical order, at most 4; the 5th slot is "Más").
    static func parse(_ text: String) -> [AppTab] {
        let wanted = text.split(separator: ",").compactMap { AppTab(rawValue: String($0)) }.filter { $0 != .online }
        var chosen = Array(allCases.filter { wanted.contains($0) }.prefix(maxInBar))
        if chosen.isEmpty { chosen = [.songs, .playlists, .mix] }
        return chosen
    }
}
/// 3.0.0 Alpha 11 (nuevo diseño): la barra queda fija en cinco secciones, como en las referencias.
/// Las pantallas de siempre no se tocan: Biblioteca y Más llevan a todas ellas.
extension Notification.Name { static let musyxImportMusic = Notification.Name("musyx.importMusic") }
enum MainTab: String, CaseIterable, Identifiable {
    case inicio, novedades, biblioteca, importar, buscar
    var id: String { rawValue }
    var title: String {
        switch self {
        case .inicio: return L("Inicio")
        case .novedades: return L("Novedades")
        case .biblioteca: return L("Biblioteca")
        case .importar: return L("Radios")
        case .buscar: return L("Buscar")
        }
    }
    var icon: String {
        switch self {
        case .inicio: return "house.fill"
        case .novedades: return "square.grid.2x2.fill"
        case .biblioteca: return "square.stack"
        case .importar: return "dot.radiowaves.left.and.right"
        case .buscar: return "magnifyingglass"
        }
    }
}

/// 3.0.18: ContentView used to observe the whole MusicLibrary, so EVERY publication (volume and EQ slider ticks, queue and
/// shuffle changes, Mix settings, route changes...) re-ran the builders of every visited tab (Inicio, Biblioteca, Buscar...).
/// ContentView's own body only reads the properties listed here (checked by searching every `library.` use inside it), so
/// it now re-evaluates only when one of THEM changes. Screens that need other properties observe the library themselves.
@MainActor final class LibraryChangeGate: ObservableObject {
    private var bag = Set<AnyCancellable>()
    init(_ library: MusicLibrary) {
        let triggers: [AnyPublisher<Void, Never>] = [
            library.$songs.map { _ in () }.eraseToAnyPublisher(),
            library.$playlists.map { _ in () }.eraseToAnyPublisher(),
            library.$artwork.map { _ in () }.eraseToAnyPublisher(),
            library.$playlistArtwork.map { _ in () }.eraseToAnyPublisher(),
            library.$playlistSaveNotice.map { _ in () }.eraseToAnyPublisher(),
            library.$errorMessage.map { _ in () }.eraseToAnyPublisher(),
            library.$duplicatePrompt.map { _ in () }.eraseToAnyPublisher(),
            library.$onlineStatus.map { _ in () }.eraseToAnyPublisher(),
            library.$currentID.map { _ in () }.eraseToAnyPublisher(),
            library.$onlineSong.map { _ in () }.eraseToAnyPublisher(),
            library.$historyChanges.map { _ in () }.eraseToAnyPublisher(),
            library.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            library.$isFading.map { _ in () }.eraseToAnyPublisher(),
            library.online.$wantsPlaying.map { _ in () }.eraseToAnyPublisher(),
            library.online.$track.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(triggers).sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
    }
}
/// 3.2 beta 3: while the streaming feed of Inicio loads for the first time, soft placeholder cards (like Apple Music / Spotify)
/// instead of a text banner. Nothing here reads the library.
struct HomeLoadingRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @State private var dim = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.16)).frame(width: 160, height: 22).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(0..<4, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.16)).frame(width: 150, height: 150)
                            RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.16)).frame(width: 110, height: 12)
                            RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.16)).frame(width: 70, height: 10)
                        }
                    }
                }.padding(.horizontal, 16)
            }.disabled(true)
        }
        .opacity(dim ? 0.55 : 1)
        .onAppear { if !reduceMotion { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true } } }
        .accessibilityHidden(true)
    }
}
/// 3.2 beta 2: the mini player and the cover only redraw for what they show (song, state, cover, loading, Mix, radio),
/// not for every other published value of the library (queue order, bias, EQ values, settings...). The sources are the
/// real publishers of those fields; the 4-per-second clock was never published through the library.
@MainActor final class MiniPlayerGate: ObservableObject {
    /// 3.2 beta 4: UNA instancia compartida. Antes cada barra mini y CADA BlendCover de cada lista
    /// creaba su propio gate con 13 suscripciones al library: cada cambio de estado disparaba
    /// decenas de merge-chains. La suscripcion va al OWNER estatico (MusixPlaybackOwner.library,
    /// un static let que vive todo el proceso y es la MISMA instancia que muestran las vistas),
    /// no al weak MusicLibrary.shared que solo se asigna en onAppear/scenePhase: asi el gate no
    /// depende del orden de ciclo de vida de SwiftUI ni puede quedar mudo para siempre.
    static let shared = MiniPlayerGate()
    private var bag = Set<AnyCancellable>()
    /// 4.0.0 b137: true mientras hay alguna barra en pantalla (con 0,4 s de margen al irse),
    /// para que el cambio de pestana no repita el deslizamiento de entrada.
    private(set) var anyBarVisible = false
    private var hideTask: Task<Void, Never>?
    func barAppeared() { hideTask?.cancel(); hideTask = nil; anyBarVisible = true }
    func barGone() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            self?.anyBarVisible = false
        }
    }
    init() {
        let library = MusixPlaybackOwner.library
        let triggers: [AnyPublisher<Void, Never>] = [
            library.$songs.map { _ in () }.eraseToAnyPublisher(),
            library.$artwork.map { _ in () }.eraseToAnyPublisher(),
            library.$currentID.map { _ in () }.eraseToAnyPublisher(),
            library.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            library.$isFading.map { _ in () }.eraseToAnyPublisher(),
            library.$onlineStatus.map { _ in () }.eraseToAnyPublisher(),
            library.$onlineSong.map { _ in () }.eraseToAnyPublisher(),
            library.online.$track.map { _ in () }.eraseToAnyPublisher(),
            library.online.$wantsPlaying.map { _ in () }.eraseToAnyPublisher(),
            library.online.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            library.online.$loading.map { _ in () }.eraseToAnyPublisher(),
            library.online.$status.map { _ in () }.eraseToAnyPublisher(),
            library.online.$cover.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(triggers).sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
    }
}
struct ContentView: View {
    let library: MusicLibrary
    @StateObject private var libraryGate: LibraryChangeGate
    /// 3.2.3: la raíz observa SOLO el almacén pequeño del filtro (antes observaba el modelo de
    /// búsqueda entero y cada progreso re-renderizaba todo ContentView: lag de historial).
    @ObservedObject private var streamingFilter = StreamingFilterStore.shared
    init(library: MusicLibrary) {
        self.library = library
        _libraryGate = StateObject(wrappedValue: LibraryChangeGate(library))
    }
    @AppStorage("accent") private var accentName = Accent.white.rawValue
    /// 4.0.0 b181 (BUILD 7): Ajustes > Accesibilidad — reduce movimiento dentro de la app.
    /// Se suma al de iOS: con cualquiera de los dos activos la app evita las animaciones grandes.
    @AppStorage("access.reduceMotion") private var appReduceMotion = false
    /// b209 (BUILD 11): pestaña de inicio elegida en Ajustes > Aspecto.
    @State private var selectedTab = UserDefaults.standard.string(forKey: "startTab") ?? "inicio"
    @State private var account = false
    @State private var navigationRevision: [String: Int] = [:]
    @State private var buscarFocusTrigger = 0
    /// b144: Buscar como el vídeo: sin enfocar solo categorías; enfocado aparece el selector y las recientes.
    @State private var buscarFocused = false
    @State private var categoryRoute: String?
    @State private var showPlaylistExplorer = false
    @State private var didSelectStart = false
    /// 3.0.3 Beta 2: cartel de arranque «Cargando canciones…» hasta que la preparación real termina (bootPrepare).
    @State private var bootReady = false
    /// 3.2 beta 2: always on; Streaming has no separate section and cannot be hidden from Inicio.
    private let streamingIntegrated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @AppStorage("sort.albums") private var albumSort = LibrarySort.az.rawValue
    @AppStorage("sort.artists") private var artistSort = LibrarySort.az.rawValue
    /// 3.0.0 Alpha 11.7: modo Cuadrícula/Lista de Álbumes y Artistas (opción de la referencia).
    @AppStorage("view.albumsGrid") private var albumsGrid = false
    @AppStorage("view.artistsGrid") private var artistsGrid = false
    @AppStorage("sort.playlists") private var playlistSort = LibrarySort.oldest.rawValue
    @State private var importer = false
    /// 4.0.0 b185 (BUILD 8): entrada al Wrapped desde Inicio.
    @State private var wrappedOpen = false
    @State private var wrappedReport: WrappedReport?
    /// 4.0.0 beta 4 rehecho (punto 5): al importar se ofrecen las DOS opciones — Fototeca (vídeos)
    /// o Archivos — como pedía; en beta 4 iba directo a Archivos. En Mac solo Archivos.
    @State private var importChooser = false
    @State private var photoPickerShown = false
    @State private var photoItems: [PhotosPickerItem] = []
    /// 4.0.0 beta 4 rehecho (punto 5): en iPhone/iPad el botón de importar abre el selector de
    /// origen (Fototeca / Archivos); en Mac, directamente Archivos.
    private func startImport() {
        #if os(macOS)
        importer = true
        #else
        importChooser = true
        #endif
    }
    @State private var playerPresentation = PlayerPresentationState()
#if DEBUG && targetEnvironment(simulator)
    @State private var demoSettings = false
#endif
    /// 3.0.0 Alpha 11.4: espacio de nombres de la transición zoom mini<->reproductor (iOS 18+).
    @Namespace private var playerNS
    /// 3.0.0 Alpha 11.7: espacio para el zoom tarjeta -> Novedades (iOS 18+).
    @Namespace private var homeNS
    @State private var playlistCloseRequested = false
    @State private var songSearch = ""
    @State private var albumSearch = ""
    @State private var artistSearch = ""
    @State private var listSearch = ""
    @ObservedObject private var yax = YaxDJ.shared
    @State private var playlistJumper = ListJumpController()
    @State private var groupJumper = ListJumpController()
    @State private var newList = false
    @State private var listName = ""
    @State private var pendingDelete: Song?
    /// 3.0.0 Alpha 11.7: compartir archivo desde las filas de Inicio («Exportar»).
    @State private var homeShareItems: ShareItems?
    @State private var editingList: Playlist?
    /// b206 (petición suya): casi todo BLANCO en vez de azul. El azul queda solo en detalles
    /// puntuales (botón de descarga de streaming, efectos del Mix/Yax). Antes era Accent.blue fijo.
    private var accent: Color { Accent.white.color }
    /// El ajuste propio de accesibilidad se suma al del sistema (linea de arriba en Ajustes).
    private var effectiveReduceMotion: Bool { reduceMotion || appReduceMotion }
    private var motion: Animation? { effectiveReduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.9) }
    @ViewBuilder private func tabRoot(_ tab: AppTab) -> some View {
        switch tab {
        case .songs:
                SongScreen(library: library, title: L("Canciones"), songs: library.songs, search: $songSearch,
                           // 3.2.4 (petición suya): sin botón «Añadir» en Canciones; añadir música queda solo en Biblioteca.
                           accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 }, allowsLibraryTools: true, sharedCache: SongListCache.sharedAll)
                    .offlineLoading()
                    .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
        case .albums:
            groupScreen(isAlbum: true, search: $albumSearch)
        case .artists:
            groupScreen(isAlbum: false, search: $artistSearch)
        case .playlists:
                // 3.0.0 Alpha 11.6: «Listas de reproducción» como en la referencia — primero las listas
                // inteligentes con baldosa de icono en acento (Favoritas, Añadidas y Reproducidas
                // recientemente, todas con datos reales) y luego las listas del usuario con su carátula.
                let recent = library.homeHistory
                let added = Array(library.songs.suffix(60).reversed())
                let showFav = matches("Favoritos", listSearch) || matches(L("Canciones favoritas"), listSearch)
                let showAdded = !added.isEmpty && matches(L("Canciones añadidas recientemente"), listSearch)
                let showRecent = !recent.isEmpty && matches(L("Canciones reproducidas recientemente"), listSearch)
                let visiblePlaylists = sortedPlaylists.filter { matches($0.name, listSearch) }
                AlphaScroller(sortRaw: playlistSort, items: visiblePlaylists.map { (id: AnyHashable($0.id), name: $0.name) }, accent: accent, jumper: playlistJumper,
                              prefixRows: { 3 + (showFav ? 1 : 0) + (showAdded ? 1 : 0) + (showRecent ? 1 : 0) }) {
                List {
                    ListJumpProbe(jumper: playlistJumper).frame(height: 1).listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear).environment(\.defaultMinListRowHeight, 1)
                    SearchBar(text: $listSearch, accent: accent, debounceSearch: true).rowCanvas()
                    SavedStreamingShelf(library: library, accent: accent, kind: .playlist, query: listSearch).rowCanvas()
                    if showFav {
                        NavigationLink {
                            DetailSongScreen(library: library, title: L("Canciones favoritas"), favorites: true, headerSymbol: "star.fill", accent: accent,
                                             openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                        } label: {
                            playlistSmartRow(symbol: "star.fill", title: L("Canciones favoritas"))
                        }.rowCanvas()
                    }
                    if showAdded {
                        NavigationLink {
                            SmartListScreen(library: library, title: L("Canciones añadidas recientemente"), symbol: "clock", songs: added, accent: accent,
                                            openPlayer: openPlayer, delete: { pendingDelete = $0 })
                        } label: {
                            playlistSmartRow(symbol: "clock", title: L("Canciones añadidas recientemente"))
                        }.rowCanvas()
                    }
                    if showRecent {
                        NavigationLink {
                            SmartListScreen(library: library, title: L("Canciones reproducidas recientemente"), symbol: "arrow.counterclockwise", songs: recent, accent: accent,
                                            openPlayer: openPlayer, delete: { pendingDelete = $0 })
                        } label: {
                            playlistSmartRow(symbol: "arrow.counterclockwise", title: L("Canciones reproducidas recientemente"))
                        }.rowCanvas()
                    }
                    ForEach(visiblePlaylists) { list in
                        NavigationLink {
                            DetailSongScreen(library: library, title: list.name, playlistID: list.id, accent: accent,
                                             openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                        } label: {
                            HStack(spacing: 14) {
                                PlaylistCoverView(library: library, playlist: list, size: 52, accent: accent)
                                Text(list.name).font(.headline).lineLimit(1)
                            }.padding(.vertical, 6).padding(.trailing, indexPad(playlistSort))
                        }.rowCanvas().contextMenu {
                            Button("Editar playlist", systemImage: "pencil") { editingList = list }
                            let listPin = BiblioPin(kind: .playlist, value: list.id.uuidString)
                            Button { Haptics.tap(); BiblioPins.toggle(listPin) } label: {
                                Label(BiblioPins.contains(listPin) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: BiblioPins.contains(listPin) ? "pin.slash" : "pin")
                            }
                        } preview: {
                            previewCard(image: library.playlistThumbnail(for: list.id), round: false, title: list.name, subtitle: LF("%lld canciones", list.songIDs.count), third: nil, onlineURL: library.playlistOnlineArtworkURL(for: list.id))
                        }.swipeActions(allowsFullSwipe: false) {
                            Button("Editar") { editingList = list }.tint(accent)
                            Button {
                                let id = list.id
                                Task { @MainActor in
                                    await Task.yield()
                                    if editingList?.id == id { editingList = nil }
                                    var transaction = Transaction(); transaction.disablesAnimations = true
                                    withTransaction(transaction) { library.deletePlaylist(id) }
                                }
                            } label: { Label(L("Eliminar lista"), systemImage: "trash") }.tint(.red)
                        }
                    }
                }.canvas().offlineLoading().scrollIndicators(LibrarySort(rawValue: playlistSort) == .az || LibrarySort(rawValue: playlistSort) == .za ? .hidden : .automatic)
                }
                    .navigationTitle(L("Listas de reproducción"))
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Menu { LibrarySortOptions(value: $playlistSort) } label: { Image(systemName: "ellipsis") }
                                .accessibilityLabel("Ordenar playlists")
                            Button { listName = ""; playlistCloseRequested = false; newList = true } label: { Image(systemName: "plus") }
                                .accessibilityLabel(L("Nueva lista"))
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
        case .online:
            OnlineView(library: library, playback: library.online, accent: accent)
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
        case .mix:
            MixView(library: library, analysis: MixAnalysis.shared, accent: accent).safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
        case .stats:
            StatsView(stats: ListeningStats.shared, library: library, accent: accent).safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
        case .only:
            OnlyView(library: library, accent: accent).safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
        case .mando:
            MandoView(library: library, accent: accent).safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
        case .settings:
            SettingsView(library: library, accent: accent).safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
        }
    }
    @State private var globalSearch = ""
    @State private var genreRoute: String?
    /// 4.0.0 beta 4 rehecho (punto 3): ámbito de Buscar — 0 = Streaming, 1 = Biblioteca — con el
    /// segmentado bajo el campo de búsqueda, como en el vídeo de referencia (rótulos propios).
    @AppStorage("buscar.scope") private var buscarScope = 0
    @State private var buscarHitsCache = BuscarHitsCache()
    /// 3.0.0 Alpha 11 (nuevo diseño): las cinco secciones fijas de la barra.
    @ViewBuilder private func mainTabRoot(_ tab: MainTab) -> some View {
        switch tab {
        case .inicio: inicioScreen
        case .novedades: novedadesScreen
        case .biblioteca: bibliotecaScreen
        case .importar: radioScreen
        case .buscar: buscarScreen
        }
    }
    /// 3.0.0 Alpha 11.1: orden y visibilidad de las secciones de Inicio (editables, como en la captura).
    @AppStorage("home.order") private var homeOrderRaw = "recomendado,recientes,principales,favoritos,nunca"
    @AppStorage("home.hidden") private var homeHiddenRaw = ""
    @State private var editHome = false
    /// 3.0.0 Alpha 11.6: anclados y secciones de Biblioteca (referencia).
    @AppStorage("biblio.pins") private var biblioPinsRaw = ""
    @AppStorage("biblio.hidden") private var biblioHiddenRaw = ""
    @State private var editPins = false
    @State private var editSections = false
    private var homeOrder: [HomeSection] {
        var order = homeOrderRaw.split(separator: ",").compactMap { HomeSection(rawValue: String($0)) }
        for section in HomeSection.allCases where !order.contains(section) { order.append(section) }
        return order
    }
    private var homeHidden: Set<HomeSection> { Set(homeHiddenRaw.split(separator: ",").compactMap { HomeSection(rawValue: String($0)) }) }
    /// Cabecera de sección del nuevo diseño: título grande en negrita con cheurón, como en las referencias.
    @ViewBuilder private func homeChip<Destination: View>(_ title: String, _ symbol: String, @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination() } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Color(white: 0.16), in: Capsule())
        }.buttonStyle(MusixPressStyle())
    }
    /// Spotify-like top of Inicio. Uses only data Inicio already has; empty library shows only the chips.
    @ViewBuilder private func homeQuickAccess(recent: [Song], favorites: [Song], fallback: [Song]) -> some View {
        let source = !recent.isEmpty ? recent : (!favorites.isEmpty ? favorites : fallback)
        let list = Array(source.prefix(6))
        VStack(alignment: .leading, spacing: 16) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    homeChip(L("Radios"), "dot.radiowaves.left.and.right") { radioScreen }
                    homeChip(L("Favoritos"), "star.fill") {
                        DetailSongScreen(library: library, title: L("Canciones favoritas"), favorites: true, headerSymbol: "star.fill", accent: accent,
                                         openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                    }
                }.padding(.horizontal, 16)
            }
            if !list.isEmpty {
                // 3.2.4 (iPad): en ancho regular la parrilla es adaptativa para conservar el
                // tamaño de tarjeta del iPhone en vez de estirar dos columnas gigantes.
                LazyVGrid(columns: (sizeClass == .regular || IOSOnMac.active)
                          ? [GridItem(.adaptive(minimum: 170), spacing: 10)]
                          : [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(list) { song in
                        Button { Haptics.select(); library.requestPlay(song, in: list); openPlayer() } label: {
                            HStack(spacing: 10) {
                                OnlineCover(url: song.onlineTrack?.artworkURL, image: library.artwork[song.id], size: 52, accent: accent, fallbackURL: song.onlineTrack?.ytThumbFallback)
                                explicitTitle(song).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 8))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }.buttonStyle(MusixPressStyle())
                    }
                }.padding(.horizontal, 16)
            }
        }
    }
    /// Saludo de Inicio según la hora local (patrón de la referencia Spotify).
    private var homeGreeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 6..<14: return L("Buenos días")
        case 14..<21: return L("Buenas tardes")
        default: return L("Buenas noches")
        }
    }
    private func homeHeader(_ title: String) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.title2.weight(.bold))
            Image(systemName: "chevron.right").font(.callout.weight(.bold)).foregroundStyle(.secondary)
        }.padding(.horizontal, 16)
    }
    /// Tarjeta cuadrada grande del nuevo Inicio: icono en acento sobre gris oscuro, título y «Lista · N canciones».
    private func homeTile(_ systemImage: String, _ title: String, _ subtitle: String, badge: String? = nil) -> some View {
        // 3.0.0 Alpha 11.4: baldosa ~150pt como en el video; el simbolo puede llevar otro pequeño centrado
        // («Reproducido recientemente» = flecha circular con un play dentro, compuesto con dos simbolos del sistema).
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 24).fill(Color(white: 0.12))
                // 3.0.0 Alpha 11.7: símbolo grande como en la referencia (casi la mitad de la baldosa).
                Image(systemName: systemImage).font(.system(size: 68)).foregroundStyle(accent)
                if let badge {
                    Image(systemName: badge).font(.system(size: 20, weight: .bold)).foregroundStyle(accent)
                }
            }.frame(width: 150, height: 150)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.frame(width: 150, alignment: .leading)
    }
    /// 3.2 beta 5 (diseño A, elegido por el usuario): «Recomendado para ti» como tarjeta editorial
    /// paginada — portada REAL de la primera canción a todo sangrado, degradado inferior, eyebrow en
    /// acento, título grande y artistas; el botón de play se superpone desde la sección. Si la tarjeta
    /// no tiene portada todavía, se mantiene el degradado con sparkles de antes. Mismo destino y acciones.
    private func recHero(_ card: RecCard) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let image = card.songs.first.flatMap({ library.artwork[$0.id] }) {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            } else {
                ZStack(alignment: .topTrailing) {
                    RadialGradient(colors: [card.colors.first ?? .gray, card.colors.last ?? .black],
                                   center: .center, startRadius: 24, endRadius: 300)
                    Image(systemName: "sparkles").font(.title3).foregroundStyle(.white.opacity(0.9)).padding(16)
                }
            }
            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: UnitPoint(x: 0.5, y: 0.55), endPoint: .bottom)
            // b237 («que sea igual» al vídeo): tarjeta editorial como la referencia — título GRANDE
            // arriba a la izquierda y, abajo, «Hecho para ti» + artistas en 3 líneas. Antes el título
            // iba abajo con la kicker en mayúsculas (estilo Spotify) y no se parecía.
            // b238 (medido sobre f001: el título va a MEDIA tarjeta, ~42 % de su alto, no arriba):
            // Spacer - título - Spacer - «Hecho para ti» + artistas en 3 líneas.
            VStack(alignment: .leading, spacing: 4) {
                Spacer(minLength: 0)
                Text(card.title).font(.system(size: 26, weight: .bold)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Text(L("Hecho para ti")).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                Text(homeArtistLine(card.songs, max: 8)).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(3)
            }.padding(20).padding(.trailing, 64)
        }
        // b237: proporciones medidas del fotograma f001 del vídeo: tarjeta al 62 % del ancho visible
        // (la siguiente asoma ~30 %) y alta en vertical (alto = 1,33 × ancho). Antes: 80 % y casi
        // cuadrada (1,09), por eso «no se parecía».
        .containerRelativeFrame(.horizontal) { width, _ in width * 0.62 }
        .aspectRatio(0.75, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }
    /// 3.2 beta 5: sugerencia de streaming con la MISMA tarjeta editorial que las tarjetas locales —
    /// el requisito de integración se conserva: van intercaladas en el mismo raíl paginado, con las
    /// acciones de siempre (álbum abre su pantalla; canción suena con su menú contextual).
    @ViewBuilder private func streamHero(title: String, subtitle: String, artwork: URL?) -> some View {
        ZStack(alignment: .bottomLeading) {
            AsyncImage(url: artwork, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill().transition(.opacity)
                } else {
                    Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.13))
                }
            }
            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: UnitPoint(x: 0.5, y: 0.55), endPoint: .bottom)
            // b237: mismo molde que recHero (vídeo f001): título arriba, kicker + detalle abajo.
            // b238: mismo molde que recHero — título a media tarjeta, kicker + detalle abajo.
            VStack(alignment: .leading, spacing: 4) {
                Spacer(minLength: 0)
                Text(title).font(.system(size: 26, weight: .bold)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Text(L("Hecho para ti")).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(3)
            }.padding(20)
        }
        .containerRelativeFrame(.horizontal) { width, _ in width * 0.62 }
        .aspectRatio(0.75, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }
    /// 3.0.0 Beta 2 (build 70): tarjeta de vista previa al mantener pulsado — la misma presentación
    /// que la de las canciones (portada grande + datos), para álbumes, artistas, listas y tarjetas de
    /// Inicio. Se construye BAJO DEMANDA (solo al mantener pulsado), nunca por fila al pintar.
    /// 3.2 beta 3: Apple Music-style rail of large covers (cover, title, artist). Presentation only: same songs, same play/queue actions.
    private func homeCoverRail(_ songs: [Song], in list: [Song]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(songs) { song in
                    Button { Haptics.select(); library.requestPlay(song, in: list); openPlayer() } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CoverView(image: library.artwork[song.id], size: 150, accent: accent)
                            explicitTitle(song).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: 150, alignment: .leading)
                    }.buttonStyle(MusixPressStyle())
                    .contextMenu {
                        Button { library.playNext(song) } label: { Label(L("Reproducir siguiente"), systemImage: "text.line.first.and.arrowtriangle.forward") }
                        Button { library.enqueue(song) } label: { Label(L("Añadir a la cola"), systemImage: "text.badge.plus") }
                    }
                }
            }.padding(.horizontal, 16)
        }
    }
    /// b234 (mezcla pedida: «Reproducciones recientes» junta lo descargado y lo online): un solo raíl
    /// ordenado por la fecha real en que sonó cada cosa. Lo local usa ListeningStats (stat.last); lo
    /// online, OnlinePlayHistory (solo lo que ha llegado a sonar). Las tarjetas conservan sus acciones
    /// de siempre: lo local reproduce en la lista local; lo online, en la cola online mezclada.
    private func homeRecentMixedRail(recent: [Song]) -> some View {
        var items: [(id: String, date: Date, song: Song?, track: OnlineTrack?)] = []
        for song in recent.prefix(15) {
            let key = ListeningStats.key(title: song.displayTitle, artist: song.displayArtist)
            items.append(("l" + song.id.uuidString, ListeningStats.shared.tracks[key]?.last ?? .distantPast, song, nil))
        }
        for entry in onlinePlayHistory.entries.prefix(15) {
            items.append(("o" + entry.track.id, entry.date, nil, entry.track))
        }
        items.sort { $0.date > $1.date }
        let merged = Array(items.prefix(15))
        let onlineList = merged.compactMap { $0.track }
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(merged, id: \.id) { item in
                    if let song = item.song {
                        Button { Haptics.select(); library.requestPlay(song, in: recent); openPlayer() } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverView(image: library.artwork[song.id], size: 150, accent: accent)
                                explicitTitle(song).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(width: 150, alignment: .leading)
                        }.buttonStyle(MusixPressStyle())
                        .contextMenu {
                            Button { library.playNext(song) } label: { Label(L("Reproducir siguiente"), systemImage: "text.line.first.and.arrowtriangle.forward") }
                            Button { library.enqueue(song) } label: { Label(L("Añadir a la cola"), systemImage: "text.badge.plus") }
                        }
                    } else if let track = item.track {
                        Button { Haptics.select(); library.startOnline(track, list: onlineList); openPlayer() } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                OnlineCover(url: track.artworkURL, image: nil, size: 150, accent: accent, fallbackURL: track.ytThumbFallback)
                                explicitTitle(track).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(width: 150, alignment: .leading)
                        }.buttonStyle(MusixPressStyle())
                    }
                }
            }.padding(.horizontal, 16)
        }
    }
    @ViewBuilder private func previewCard(image: UIImage?, round: Bool, title: String, subtitle: String, third: String?, onlineURL: URL? = nil) -> some View {
        HStack(spacing: 14) {
            ZStack {
                CoverView(image: image, size: 120, accent: accent, round: round)
                if image == nil, !round, let onlineURL {
                    AsyncImage(url: onlineURL, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        if let loaded = phase.image { loaded.resizable().scaledToFill().transition(.opacity) }
                    }.frame(width: 120, height: 120).clipped().clipShape(RoundedRectangle(cornerRadius: max(8, 120 * 0.07)))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline.weight(.semibold)).lineLimit(2)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let third { Text(third).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }.padding(14).frame(width: 330)
        // b223 (punto 8): la vista previa al mantener pulsado salía TRANSPARENTE (se veía la
        // biblioteca detrás del texto). Fondo oscuro opaco y redondeado, compartido por todas las
        // vistas previas (canciones, álbumes, artistas, listas y tarjetas de Inicio).
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 20))
    }
    /// djb2 sobre UTF-8: semilla estable entre lanzamientos (el hashValue de Swift cambia en cada
    /// ejecución), para que el mix diario sea el mismo durante todo el día sin guardar nada.
    private func homeStableSeed(_ text: String) -> UInt64 {
        var h: UInt64 = 5381
        for unit in text.utf8 { h = h &* 33 &+ UInt64(unit) }
        return h
    }

    /// Fila de canción del nuevo diseño: carátula, título, artista y menú «...» (acciones reales de siempre).
    /// 3.2 beta 2: rows of three songs that slide sideways to show more (Canciones principales, Nunca reproducidos).
    private func homeSongPages(_ songs: [Song], in list: [Song]) -> some View {
        let pages = stride(from: 0, to: songs.count, by: 3).map { Array(songs[$0..<min($0 + 3, songs.count)]) }
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.offset) { page in
                    VStack(spacing: 0) {
                        ForEach(page.element) { song in homeSongRow(song, in: list) }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in width * 0.9 }
                }
            }
        }
    }
    private func homeSongRow(_ song: Song, in list: [Song]) -> some View {
        HStack(spacing: 12) {
            Button { Haptics.select(); library.requestPlay(song, in: list); openPlayer() } label: {
                HStack(spacing: 12) {
                    CoverView(image: library.artwork[song.id], size: 52, accent: accent)
                    VStack(alignment: .leading, spacing: 3) {
                        explicitTitle(song).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(MusixPressStyle())
            Menu {
                // 3.0.0 Alpha 11.7: Favorito primero, como en el menú de la referencia.
                Button(library.isFav(song) ? L("Quitar favorito") : L("Favorito"), systemImage: library.isFav(song) ? "star.fill" : "star") { library.toggleFavorite(song) }
                Menu(L("Añadir a lista")) { ForEach(library.playlists) { list in Button(list.name) { library.add(song, to: list.id) } } }
                if let url = library.shareFileURL(for: song) {
                    Button { homeShareItems = ShareItems(items: [url]) } label: { Label(L("Exportar"), systemImage: "square.and.arrow.up") }
                }
                Button { library.playNext(song) } label: { Label(L("Reproducir siguiente"), systemImage: "text.line.first.and.arrowtriangle.forward") }
                Button { library.enqueue(song) } label: { Label(L("Añadir a la cola"), systemImage: "text.badge.plus") }
                Button(L("Eliminar de Musyx"), role: .destructive) { pendingDelete = song }
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 38, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(L("Opciones de la canción"))
        }.padding(.horizontal, 16).padding(.vertical, 6)
        .sheet(item: $homeShareItems) { item in ActivityView(items: item.items).presentationDetents([.medium, .large]) }
        // 3.0.0 Beta 2 (build 70): mantener pulsado una canción de Inicio = vista previa en grande +
        // las mismas opciones del menú «...», pedido del usuario (igual que en las listas).
        .contextMenu {
            Button(library.isFav(song) ? L("Quitar favorito") : L("Favorito"), systemImage: library.isFav(song) ? "star.fill" : "star") { library.toggleFavorite(song) }
            Menu(L("Añadir a lista")) { ForEach(library.playlists) { list in Button(list.name) { library.add(song, to: list.id) } } }
            if let url = library.shareFileURL(for: song) {
                Button { homeShareItems = ShareItems(items: [url]) } label: { Label(L("Exportar"), systemImage: "square.and.arrow.up") }
            }
            Button { library.playNext(song) } label: { Label(L("Reproducir siguiente"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { library.enqueue(song) } label: { Label(L("Añadir a la cola"), systemImage: "text.badge.plus") }
            Button(L("Eliminar de Musyx"), role: .destructive) { pendingDelete = song }
        } preview: {
            previewCard(image: library.artwork[song.id], round: false, title: song.displayTitle, subtitle: song.displayArtist, third: song.album)
        }
    }
    /// 3.0.0 Alpha 11.1: Inicio rehecho con las 10 capturas del usuario:
    /// «Recomendado para ti» con tarjetas de degradado, «Reproducido recientemente», «Canciones
    /// principales», «Favoritos» y «Nunca reproducidos», con visibilidad y orden editables.
    /// 4.0.0 beta 4 rehecho (punto 6): estantería «Descubre por género» de Inicio. Cada tarjeta es
    /// la carátula de una canción de ese género con degradado y el nombre encima; abre la página del
    /// género (canciones locales de ese género, como la que abre Buscar).
    /// b144: «Tus artistas» en Inicio (solo offline): podías elegir artistas aquí y b143 lo quitó al mover todo lo online a Novedades.
    private var homeArtistsShelf: some View {
        let data = groupData(isAlbum: false)
        let top = data.groups.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }.prefix(24)
        return Group {
            if !top.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("Tus artistas")).font(.title2.weight(.bold)).padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: MusixTile.gap) {
                            ForEach(Array(top), id: \.key) { entry in
                                NavigationLink {
                                    DetailSongScreen(library: library, title: entry.key, groupKey: entry.key, isAlbum: false, accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                                } label: {
                                    VStack(spacing: 6) {
                                        ArtistPhotoView(name: entry.key, songs: entry.value, fallback: entry.value.first.flatMap { library.artwork[$0.id] }, size: 92, accent: accent)
                                        Text(entry.key).font(.caption.weight(.semibold)).lineLimit(1)
                                        Text(LF("%lld canciones tuyas", entry.value.count)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 14).frame(width: 118)
                                    .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 18))
                                }.buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                }
            }
        }
    }
    private var homeGenreSearching: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Descubre por género")).font(.title2.weight(.bold)).padding(.horizontal, 16)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(L("Buscando los géneros de tus canciones en iTunes…")).font(.subheadline).foregroundStyle(.secondary)
            }.padding(.horizontal, 16)
        }
    }
    private func homeGenreShelf(_ reps: [(String, Song)]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Descubre por género")).font(.title2.weight(.bold)).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(reps, id: \.0) { entry in
                        NavigationLink {
                            DetailSongScreen(library: library, title: entry.0, accent: accent,
                                             openPlayer: openPlayer, delete: { pendingDelete = $0 }, genre: entry.0).miniPlayerInset()
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                CoverView(image: library.artwork[entry.1.id], size: 150, accent: accent)
                                LinearGradient(colors: [.clear, Color.black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                                    .frame(width: 150, height: 150)
                                Text(entry.0).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1).padding(10)
                            }
                            .frame(width: 150, height: 150).clipShape(RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(MusixPressStyle())
                    }
                }.padding(.horizontal, 16)
            }
        }
    }
    /// 4.0.0 b199 (BUILD 9): tarjeta cuadrada de mezcla estilo Spotify — carátula (o degradado
    /// si no hay), título encima y artistas debajo; el botón redondo la pone a sonar al instante.
    private func homeMixCard(_ mix: RecCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                if let image = mix.songs.first.flatMap({ library.artwork[$0.id] }) {
                    Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
                        .frame(width: 150, height: 150).clipped()
                } else {
                    RadialGradient(colors: [mix.colors.first ?? .gray, mix.colors.last ?? .black], center: .center, startRadius: 10, endRadius: 160)
                        .frame(width: 150, height: 150)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                    .frame(width: 150, height: 150)
                Text(mix.title).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1).padding(10)
            }
            .frame(width: 150, height: 150).clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottomTrailing) {
                Button {
                    Haptics.select(); library.shuffle = false
                    if let first = mix.songs.first { library.play(first, in: mix.songs) }
                    openPlayer()
                } label: {
                    Image(systemName: "play.fill").font(.caption.weight(.bold)).foregroundStyle(.black)
                        .frame(width: 40, height: 40).background(accent, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(MusixPressStyle())
                .padding(8)
                .accessibilityLabel(L("Reproducir"))
            }
            Text(homeArtistLine(mix.songs, max: 3)).font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).frame(width: 150, alignment: .leading)
        }
    }
    /// 4.0.0 b199 (BUILD 9): estantería horizontal de mezclas. Tocar la tarjeta abre la mezcla
    /// (misma ficha que «Recomendado para ti») y el botón redondo la reproduce directamente.
    private func homeMixShelf(_ title: String, _ mixes: [RecCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.bold)).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(mixes) { mix in
                        NavigationLink {
                            HomeMixScreen(library: library, title: mix.title, songs: mix.songs, colors: mix.colors, accent: accent,
                                          openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                .modifier(ZoomDestModifier(id: mix.id, ns: homeNS))
                        } label: { homeMixCard(mix).modifier(ZoomSourceModifier(id: mix.id, ns: homeNS)) }
                        .buttonStyle(MusixPressStyle())
                    }
                }.padding(.horizontal, 16)
            }
        }
    }
    /// 4.0.0 b199 (BUILD 9): «Nuevo para ti» — artistas relacionados con los que más escuchas que
    /// NO están en tu biblioteca (OnlineMixStore: Deezer para el parentesco, YouTube Music para
    /// sonar). Tocar la tarjeta empieza a sonar la mezcla. Sin red o sin estadísticas no aparece.
    private var onlineMixShelf: some View {
        Group {
            if !onlineMixStore.cards.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("Nuevo para ti")).font(.title2.weight(.bold)).padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(onlineMixStore.cards) { mix in
                                Button {
                                    Haptics.select()
                                    if let first = mix.tracks.first { library.startOnline(first, list: mix.tracks) }
                                    openPlayer()
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ZStack(alignment: .bottomLeading) {
                                            AsyncImage(url: mix.artworkURL, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                                                if let image = phase.image {
                                                    image.resizable().scaledToFill().transition(.opacity)
                                                } else {
                                                    Image(systemName: "sparkles").font(.title2).foregroundStyle(.white.opacity(0.75))
                                                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.13))
                                                }
                                            }
                                            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                                            Text(mix.title).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1).padding(10)
                                        }
                                        .frame(width: 150, height: 150).clipShape(RoundedRectangle(cornerRadius: 12))
                                        Text(mix.subtitle).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).frame(width: 150, alignment: .leading)
                                    }
                                }
                                .buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                }
            }
        }
    }
    // MARK: - b236: remodelación de Inicio (fase 1, corregida con su feedback: sin playlists; álbumes y canciones reales)
    /// b234: cabecera de sección con chevron que abre la lista completa de álbumes («Novedades para ti >»).
    private func remodelHeader(_ title: String, albums: [ArtistAlbum]) -> some View {
        NavigationLink { AlbumListScreen(library: library, title: title, albums: albums, accent: accent) } label: {
            HStack(spacing: 5) {
                Text(title).font(.title2.weight(.bold))
                Image(systemName: "chevron.right").font(.callout.weight(.bold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).foregroundStyle(.primary).contentShape(Rectangle())
        }.buttonStyle(MusixPressStyle())
    }
    /// b234: raíl de tarjetas cuadradas de álbumes online (portada, título y artista), como el vídeo.
    private func remodelAlbumRail(_ albums: [ArtistAlbum]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums) { album in
                    NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            OnlineCover(url: album.artworkURL, image: nil, size: 150, accent: accent).clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(album.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: 150, alignment: .leading)
                    }.buttonStyle(MusixPressStyle())
                }
            }.padding(.horizontal, 16)
        }
    }
    /// b234: tarjeta cuadrada de emisora («Emisora de ti» / «Por descubrir»), mismo molde que homeTile
    /// pero a mitad de ancho: tocar empieza a sonar sin parar.
    private func remodelStationCard(title: String, subtitle: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button { Haptics.select(); action() } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24).fill(Color(white: 0.12))
                    Image(systemName: symbol).font(.system(size: 60)).foregroundStyle(accent)
                }.frame(maxWidth: .infinity).aspectRatio(1, contentMode: .fit)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }.buttonStyle(MusixPressStyle())
    }
    /// b234: «Más como <álbum>» — el artista con MÁS álbumes entre los lanzamientos recientes y el
    /// catálogo integrado; el ancla es su álbum más reciente y el raíl enseña los demás. Si ningún
    /// artista tiene 2 o más, la sección no aparece (regla de la app: sin datos reales no se muestra).
    private func remodelMoreLike(catalog streamingHome: IntegratedStreamingCatalog) -> (anchor: ArtistAlbum, items: [ArtistAlbum])? {
        var byArtist: [String: [ArtistAlbum]] = [:]
        var order: [String] = []
        for album in novedadesFeed.releases + streamingHome.albums {
            let key = ArtistCredit.key(album.artist)
            if byArtist[key] == nil { order.append(key) }
            byArtist[key, default: []].append(album)
        }
        guard let best = order.filter({ (byArtist[$0]?.count ?? 0) >= 2 }).max(by: { (byArtist[$0]?.count ?? 0) < (byArtist[$1]?.count ?? 0) }),
              var albums = byArtist[best] else { return nil }
        albums.sort { (NovedadesFeed.date($0) ?? .distantPast) > (NovedadesFeed.date($1) ?? .distantPast) }
        var seen = Set<Int>()
        albums = albums.filter { seen.insert($0.id).inserted }
        guard albums.count >= 2 else { return nil }
        return (albums[0], Array(albums.dropFirst()))
    }
    /// b236: cabecera de sección de canciones con chevron que abre la lista completa (como
    /// «Las mejores canciones nuevas >» del vídeo).
    private func remodelSongHeader(_ title: String, tracks: [OnlineTrack]) -> some View {
        NavigationLink { OnlineSongListScreen(library: library, title: title, tracks: tracks, accent: accent) } label: {
            HStack(spacing: 5) {
                Text(title).font(.title2.weight(.bold))
                Image(systemName: "chevron.right").font(.callout.weight(.bold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).foregroundStyle(.primary).contentShape(Rectangle())
        }.buttonStyle(MusixPressStyle())
    }
    /// b236: filas de canciones en columnas de 4 que se deslizan en horizontal con la siguiente
    /// columna asomando (así son «Éxitos del momento» y «Las mejores canciones nuevas» del vídeo).
    /// Cada fila es la OnlineRow de siempre (carátula, título, artista y «...»); tocarla suena con
    /// la lista entera.
    private func remodelSongColumns(_ tracks: [OnlineTrack]) -> some View {
        let columns = stride(from: 0, to: tracks.count, by: 4).map { Array(tracks[$0..<min($0 + 4, tracks.count)]) }
        return ScrollView(.horizontal, showsIndicators: false) {
            // b237 (vídeo f024): cada columna ocupa el 85 % del ancho visible y la siguiente asoma;
            // HStack (no Lazy) para que containerRelativeFrame mida bien (b223). Pocas columnas.
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    VStack(spacing: 0) {
                        ForEach(column) { track in
                            OnlineRow(library: library, playback: library.online, track: track, results: tracks, accent: accent)
                        }
                    }.containerRelativeFrame(.horizontal) { width, _ in width * 0.85 }
                }
            }.padding(.horizontal, 16)
        }
    }
    /// b236: círculos de artistas con su foto real (Directorio de artistas/Deezer), como los
    /// «Artistas destacados» del vídeo. Tocar abre la página online del artista.
    private func remodelArtistCircles(_ artists: [CatalogArtist]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(artists) { artist in
                    NavigationLink { OnlineArtistScreen(library: library, playback: library.online, name: artist.name, accent: accent) } label: {
                        VStack(spacing: 8) {
                            AsyncImage(url: artist.pictureURL, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill().transition(.opacity)
                                } else {
                                    Image(systemName: "music.mic").font(.title2).foregroundStyle(.white.opacity(0.75))
                                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.13))
                                }
                            }
                            .frame(width: 72, height: 72).clipShape(Circle())
                            Text(artist.name).font(.caption).foregroundStyle(.primary).lineLimit(1)
                        }.frame(width: 78)
                    }.buttonStyle(MusixPressStyle())
                }
            }.padding(.horizontal, 16)
        }
    }
    /// b236: canciones reales del catálogo cuyo intérprete coincide con el artista dado.
    private func remodelTracks(of artist: String, from tracks: [OnlineTrack]) -> [OnlineTrack] {
        let wanted = ArtistCredit.key(artist)
        return tracks.filter { ArtistCredit.names($0.artist).contains(where: { ArtistCredit.key($0) == wanted }) }
    }
    /// b236: álbumes reales del artista (lanzamientos recientes + catálogo integrado), sin
    /// duplicados y del más nuevo al más viejo.
    private func remodelAlbums(of artist: String, catalog streamingHome: IntegratedStreamingCatalog) -> [ArtistAlbum] {
        let wanted = ArtistCredit.key(artist)
        var seen = Set<Int>()
        let albums = (novedadesFeed.releases + streamingHome.albums).filter { album in
            ArtistCredit.names(album.artist).contains(where: { ArtistCredit.key($0) == wanted }) && seen.insert(album.id).inserted
        }
        return albums.sorted { (NovedadesFeed.date($0) ?? .distantPast) > (NovedadesFeed.date($1) ?? .distantPast) }
    }
    /// b236 (remodelación de Inicio, fase 1 CORREGIDA con su feedback del 10 dic): el vídeo es un
    /// scroll LARGO de álbumes y canciones reales. Nada de playlists ni listas genéricas tipo
    /// «Top hip hop»: se quitan las estanterías de playlists por género de b234 y en su lugar van
    /// canciones y álbumes de los artistas que MÁS escucha (sus estadísticas) y de artistas
    /// parecidos que no escucha (los «Nuevo para ti», que salen de la API pública de Deezer). Todo
    /// viene de los mismos stores que Novedades; si un dato no está, la sección no aparece. Se
    /// AÑADE debajo de las secciones de siempre; no se quita ni se toca nada de lo anterior.
    @ViewBuilder private func homeRemodelOnline(catalog streamingHome: IntegratedStreamingCatalog, dailyMix: [Song], top: [Song], neverPlayed: [Song]) -> some View {
        let tasteA = homeRecsCache.tasteA
        let tasteB = homeRecsCache.tasteB
        let topArtist = ListeningStats.enabled ? ListeningStats.shared.topArtists(1).first?.name : nil
        let fanMixes = onlineMixStore.cards.filter { $0.subtitle == L("Nuevo para ti") }
        let discovery = fanMixes.flatMap { $0.tracks }
        let moreLike = remodelMoreLike(catalog: streamingHome)
        var artistOrder: [String] = []
        var artistSeen = Set<String>()
        let heard = ListeningStats.enabled ? ListeningStats.shared.topArtists(6).map(\.name) : []
        for name in heard + NovedadesFeed.seedArtists(library: library) where artistSeen.insert(ArtistCredit.key(name)).inserted { artistOrder.append(name) }
        let featured = Array(artistOrder.filter { !remodelTracks(of: $0, from: streamingHome.tracks).isEmpty || !remodelAlbums(of: $0, catalog: streamingHome).isEmpty }.prefix(3))
        let discoveryMixes = Array(fanMixes.prefix(2))
        let moreDiscovery = fanMixes.dropFirst(2).flatMap { $0.tracks }
        Group {
            if !tasteA.isEmpty || !dailyMix.isEmpty || !top.isEmpty || !discovery.isEmpty || !tasteB.isEmpty || !neverPlayed.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("Tu emisora")).font(.title2.weight(.bold)).padding(.horizontal, 16)
                    HStack(alignment: .top, spacing: 14) {
                        if !tasteA.isEmpty || !dailyMix.isEmpty || !top.isEmpty {
                            remodelStationCard(title: MusyxAccount.shared.username.map { "Emisora de \($0)" } ?? L("Tu emisora"), subtitle: L("Sin pausas, solo tu música"), symbol: "dot.radiowaves.left.and.right") {
                                if let first = tasteA.first { library.startOnline(first, list: tasteA) }
                                else if !dailyMix.isEmpty { library.shuffle = false; if let first = dailyMix.first { library.play(first, in: dailyMix) } }
                                else { library.shuffle = false; if let first = top.first { library.play(first, in: top) } }
                                openPlayer()
                            }
                        }
                        if !discovery.isEmpty || !tasteB.isEmpty || !neverPlayed.isEmpty {
                            remodelStationCard(title: L("Por descubrir"), subtitle: L("Artistas nuevos para ti"), symbol: "sparkles") {
                                if let first = discovery.first { library.startOnline(first, list: discovery) }
                                else if let first = tasteB.first { library.startOnline(first, list: tasteB) }
                                else { library.shuffle = false; if let first = neverPlayed.first { library.play(first, in: neverPlayed) } }
                                openPlayer()
                            }
                        }
                    }.padding(.horizontal, 16)
                }
            }
            if !novedadesFeed.releases.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    remodelHeader(L("Novedades para ti"), albums: novedadesFeed.releases)
                    remodelAlbumRail(Array(novedadesFeed.releases.prefix(12)))
                }
            }
            ForEach(featured, id: \.self) { artist in
                let artistTracks = remodelTracks(of: artist, from: streamingHome.tracks)
                let artistAlbums = remodelAlbums(of: artist, catalog: streamingHome)
                if !artistTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        remodelSongHeader(L("Canciones de") + " " + artist, tracks: artistTracks)
                        remodelSongColumns(Array(artistTracks.prefix(12)))
                    }
                }
                if !artistAlbums.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        remodelHeader(L("Álbumes de") + " " + artist, albums: artistAlbums)
                        remodelAlbumRail(Array(artistAlbums.prefix(12)))
                    }
                }
            }
            if !streamingHome.artists.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("Artistas que te pueden gustar")).font(.title2.weight(.bold)).padding(.horizontal, 16)
                    remodelArtistCircles(Array(streamingHome.artists.prefix(10)))
                }
            }
            if let pair = moreLike {
                VStack(alignment: .leading, spacing: 12) {
                    NavigationLink { AlbumListScreen(library: library, title: L("Más como") + " " + pair.anchor.title, albums: [pair.anchor] + pair.items, accent: accent) } label: {
                        HStack(spacing: 10) {
                            OnlineCover(url: pair.anchor.artworkURL, image: nil, size: 44, accent: accent).clipShape(RoundedRectangle(cornerRadius: 6))
                            Text(L("Más como") + " " + pair.anchor.title).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.75)
                            Image(systemName: "chevron.right").font(.callout.weight(.bold)).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }.padding(.horizontal, 16).foregroundStyle(.primary).contentShape(Rectangle())
                    }.buttonStyle(MusixPressStyle())
                    remodelAlbumRail(pair.items)
                }
            }
            if let artist = topArtist, !fanMixes.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("Les gusta a los fans de") + " " + artist).font(.title2.weight(.bold)).padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(fanMixes) { mix in
                                Button {
                                    Haptics.select()
                                    if let first = mix.tracks.first { library.startOnline(first, list: mix.tracks) }
                                    openPlayer()
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ZStack(alignment: .bottomLeading) {
                                            AsyncImage(url: mix.artworkURL, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                                                if let image = phase.image {
                                                    image.resizable().scaledToFill().transition(.opacity)
                                                } else {
                                                    Image(systemName: "sparkles").font(.title2).foregroundStyle(.white.opacity(0.75))
                                                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.13))
                                                }
                                            }
                                            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                                            Text(mix.title).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1).padding(10)
                                        }
                                        .frame(width: 150, height: 150).clipShape(RoundedRectangle(cornerRadius: 12))
                                        Text(mix.subtitle).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).frame(width: 150, alignment: .leading)
                                    }
                                }
                                .buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 16)
                    }
                }
            }
            ForEach(discoveryMixes) { mix in
                if !mix.tracks.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        remodelSongHeader(L("Descubre a") + " " + mix.title, tracks: mix.tracks)
                        remodelSongColumns(Array(mix.tracks.prefix(12)))
                    }
                }
            }
            if !moreDiscovery.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    remodelSongHeader(L("Canciones nuevas para ti"), tracks: moreDiscovery)
                    remodelSongColumns(Array(moreDiscovery.prefix(12)))
                }
            }
            if (streamingHome.loading || novedadesFeed.loading) && streamingHome.tracks.isEmpty && novedadesFeed.releases.isEmpty { HomeLoadingRow() }
        }
    }
    /// b143 (punto 4): la música en línea vive aquí; Inicio queda solo con lo offline.
    private var novedadesScreen: some View {
        NovedadesScreen(library: library, accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 })
            .navigationTitle(L("Novedades"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { account = true } label: { MusyxAccountAvatar(accent: accent) }
                        .accessibilityLabel(L("Tu cuenta y ajustes"))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
    }
    private var inicioScreen: some View {
        IntegratedHomeObserver { catalog in inicioContent(catalog) }
            .onAppear { homeVisit += 1; onlineMixStore.refresh(library: library) }
            .fullScreenCover(isPresented: $wrappedOpen) { if let wrappedReport { WrappedView(report: wrappedReport, accent: accent) } }
            // b234 (remodelación de Inicio): el nuevo Inicio mezcla lo tuyo con el catálogo online.
            // Son las MISMAS cargas compartidas que pide Novedades (deduplicadas por clave y por cubo
            // de 3 horas): si la otra pestaña ya las pidió, aquí no se repite la red.
            .task {
                let names = NovedadesFeed.seedArtists(library: library)
                let genres = NovedadesFeed.topGenres(library: library)
                let bucket = NovedadesFeed.bucket()
                let fallback = ["Bad Bunny", "Karol G", "Rosalía", "Quevedo", "Feid", "Anuel AA"]
                let seeds = Array(NovedadesFeed.rotated(names.isEmpty ? fallback : names, bucket: bucket).prefix(6))
                await IntegratedStreamingCatalog.shared.load(seeds: seeds)
                await NovedadesFeed.shared.refresh(artists: names, genres: genres)
            }
    }
    private func inicioContent(_ streamingHome: IntegratedStreamingCatalog) -> some View {
        // b143 (punto 4): Inicio solo muestra lo offline; el catálogo en línea se muestra y carga en Novedades.
        let streamingIntegrated = false
        // b234 (mezcla pedida por el usuario: «los mismos estantes, sin separar»): el raíl editorial y
        // el estante de álbumes vuelven a INTERCALAR lo online con lo tuyo. Solo esos dos sitios: las
        // secciones extra que b143 apartó (Canciones para ti, Más por descubrir, Explorar) siguen fuera.
        let mixOnlineShelves = true
        let recent = library.homeHistory
        let stats = ListeningStats.shared
        if homeInputsCache.revision != library.songsRevision || homeInputsCache.visit != homeVisit {
            let all = library.songs
            var byStatsKey: [String: Song] = [:]
            for song in all {
                let key = ListeningStats.key(title: song.displayTitle, artist: song.displayArtist)
                if byStatsKey[key] == nil { byStatsKey[key] = song }
            }
            homeInputsCache.favorites = all.filter { $0.favorite == true }
            homeInputsCache.top = ListeningStats.enabled ? stats.topSongs(20).compactMap {
                byStatsKey[ListeningStats.key(title: $0.title, artist: $0.artist)]
            } : []
            homeInputsCache.neverPlayed = ListeningStats.enabled ? all.filter {
                (stats.tracks[ListeningStats.key(title: $0.displayTitle, artist: $0.displayArtist)]?.plays ?? 0) == 0
            } : []
            // 4.0.0 beta 4 rehecho (punto 6): géneros presentes de verdad (los que traen los
            // archivos + los que rellena el etiquetado vía iTunes), con una carátula de muestra.
            var seenGenres = Set<String>()
            var genreReps: [(String, Song)] = []
            for song in all {
                guard let genre = song.genre, !genre.isEmpty else { continue }
                let key = genre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_ES"))
                if seenGenres.insert(key).inserted { genreReps.append((genre, song)) }
            }
            homeInputsCache.genreReps = genreReps.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
            homeInputsCache.topGenres = NovedadesFeed.topGenres(library: library)
            homeInputsCache.revision = library.songsRevision
            homeInputsCache.visit = homeVisit
        }
        let favorites = homeInputsCache.favorites
        let top = homeInputsCache.top
        let neverPlayed = homeInputsCache.neverPlayed
        let novedades = Array(library.songs.suffix(25).reversed())
        // 3.0.0 Beta 2 (build 68): álbumes de los artistas que más escuchas y un mix diario personal,
        // con los datos REALES de ListeningStats y tu biblioteca. Sin IA, sin servidor y sin red; si no
        // hay escuchas todavía, no se muestra nada (igual que las tarjetas de arriba). El cálculo va
        // cacheado (HomeRecsCache): no se repite en cada render, solo cuando cambia algo de verdad.
        let dayStamp = Int(Date().timeIntervalSince1970 / 10800) // b144: cubo de 3 horas (antes 1 día): las recomendaciones se rehacen varias veces al día
        if homeRecsCache.revision != library.songsRevision || homeRecsCache.day != dayStamp
            || homeRecsCache.visit != homeVisit {
            var newRecs: [(key: String, album: String, artist: String, artworkSong: Song?)] = []
            var newMix: [Song] = []
            if ListeningStats.enabled {
                let wantedArtists = Set(ListeningStats.shared.topArtists(8).map { ArtistCredit.key($0.name) })
                if !wantedArtists.isEmpty {
                    var byAlbum: [String: (songs: [Song], seconds: Double)] = [:]
                    for song in library.songs where song.album?.isEmpty == false {
                        guard wantedArtists.contains(ArtistCredit.key(ArtistCredit.primary(song.displayArtist))) else { continue }
                        byAlbum[song.albumGroupKey, default: ([], 0)].songs.append(song)
                        byAlbum[song.albumGroupKey]?.seconds += ListeningStats.shared.tracks[ListeningStats.key(title: song.displayTitle, artist: song.displayArtist)]?.seconds ?? 0
                    }
                    for (key, value) in byAlbum.sorted(by: { $0.value.seconds > $1.value.seconds }).prefix(6) {
                        let rep = value.songs[0]
                        newRecs.append((key, rep.album ?? "", rep.displayArtist, rep))
                    }
                }
                // El mix cambia una vez al día (semilla = fecha): favoritas y más escuchadas, orden fijo
                // durante el día gracias a homeStableSeed (el hashValue de Swift varía en cada ejecución).
                // La semilla se calcula UNA vez por canción y se ordena por ella (no se re-hashea en cada
                // comparación del sort).
                var pool: [UUID: Song] = [:]
                for song in library.songs where song.favorite == true { pool[song.id] = song }
                for song in top { pool[song.id] = song }
                if pool.count >= 8 {
                    let decorated = pool.values.map { (seed: homeStableSeed("\($0.id.uuidString)|\(dayStamp)"), song: $0) }
                    newMix = Array(decorated.sorted { $0.seed < $1.seed }.prefix(25).map { $0.song })
                }
                // b144: tarjetas extra que ROTAN por cubo de 3 horas (antes eran siempre las mismas cuatro):
                // mix de artistas, mix de género y «Para volver a escuchar». Solo canciones de tu biblioteca.
                var byArtist: [String: [Song]] = [:]
                var byGenre: [String: [Song]] = [:]
                for song in library.songs {
                    byArtist[ArtistCredit.primary(song.displayArtist), default: []].append(song)
                    if let genre = song.genre, !genre.isEmpty { byGenre[genre, default: []].append(song) }
                }
                func shuffled(_ songs: [Song], _ salt: String) -> [Song] {
                    songs.map { (seed: homeStableSeed("\($0.id.uuidString)|\(dayStamp)|\(salt)"), song: $0) }.sorted { $0.seed < $1.seed }.map { $0.song }
                }
                var extra: [RecCard] = []
                let artistPool = byArtist.filter { $0.value.count >= 4 && $0.key != "Archivo local" && !$0.key.isEmpty }.keys.sorted()
                let pickedArtists = artistPool.map { (seed: homeStableSeed("\($0)|\(dayStamp)"), name: $0) }.sorted { $0.seed < $1.seed }.prefix(2).map { $0.name }
                for (offset, name) in pickedArtists.enumerated() {
                    let hue = Double(homeStableSeed("\(name)") % 100) / 100
                    extra.append(RecCard(id: "mixartista\(offset)", title: LF("Mix de %@", name), songs: Array(shuffled(byArtist[name] ?? [], "a").prefix(25)),
                                         colors: [Color(hue: hue, saturation: 0.35, brightness: 0.52), Color(white: 0.14)]))
                }
                let genrePool = byGenre.filter { $0.value.count >= 6 }.keys.sorted()
                if let genre = genrePool.map({ (seed: homeStableSeed("\($0)|\(dayStamp)|g"), name: $0) }).sorted(by: { $0.seed < $1.seed }).first?.name {
                    let hue = Double(homeStableSeed("\(genre)") % 100) / 100
                    extra.append(RecCard(id: "mixgenero", title: LF("Mix de %@", genre), songs: Array(shuffled(byGenre[genre] ?? [], "g").prefix(25)),
                                         colors: [Color(hue: hue, saturation: 0.35, brightness: 0.5), Color(white: 0.14)]))
                }
                let rest = library.songs.filter { ListeningStats.shared.tracks[ListeningStats.key(title: $0.displayTitle, artist: $0.displayArtist)] != nil && $0.favorite != true }
                if rest.count >= 8 {
                    extra.append(RecCard(id: "volver", title: L("Para volver a escuchar"), songs: Array(shuffled(rest, "r").prefix(25)),
                                         colors: [Color(hue: 0.52, saturation: 0.3, brightness: 0.5), Color(white: 0.14)]))
                }
                homeRecsCache.extra = extra
                // 4.0.0 b199 (BUILD 9, petición suya: «tipo lo de Spotify, que hace playlist para ti
                // de este artista nuevo para ti o mucho más»): MUCHAS mezclas, calculadas una vez por
                // visita dentro del mismo caché que el resto de Inicio. Una por artista con suficientes
                // canciones (los más escuchados primero), una por género, favoritas y joyas olvidadas.
                // Solo datos reales de tu biblioteca y tus escuchas; sin IA y sin servidor.
                func artistSeconds(_ name: String) -> Double {
                    (byArtist[name] ?? []).reduce(0) { $0 + (ListeningStats.shared.tracks[ListeningStats.key(title: $1.displayTitle, artist: $1.displayArtist)]?.seconds ?? 0) }
                }
                var artistMixes: [RecCard] = []
                // b201 (feedback suyo: «muy repetitivas, haz más»): tope subido de 40 a 60 y la lista
                // ROTA con el cubo de 3 horas, así no salen siempre los mismos artistas a la cabeza.
                let ranked = artistPool.sorted(by: { artistSeconds($0) > artistSeconds($1) }).prefix(60).map { $0 }
                let offset = ranked.isEmpty ? 0 : dayStamp % ranked.count
                for name in (Array(ranked.dropFirst(offset)) + Array(ranked.prefix(offset))) {
                    let hue = Double(homeStableSeed("\(name)") % 100) / 100
                    artistMixes.append(RecCard(id: "mixart-\(name)", title: LF("Mix de %@", name), songs: Array(shuffled(byArtist[name] ?? [], "am").prefix(30)),
                                               colors: [Color(hue: hue, saturation: 0.35, brightness: 0.52), Color(white: 0.14)]))
                }
                homeRecsCache.artistMixes = artistMixes
                var genreMixes: [RecCard] = []
                for genre in genrePool.prefix(15) {
                    let hue = Double(homeStableSeed("\(genre)") % 100) / 100
                    genreMixes.append(RecCard(id: "mixgen-\(genre)", title: LF("Mix de %@", genre), songs: Array(shuffled(byGenre[genre] ?? [], "gm").prefix(30)),
                                              colors: [Color(hue: hue, saturation: 0.35, brightness: 0.5), Color(white: 0.14)]))
                }
                homeRecsCache.genreMixes = genreMixes
                var specialMixes: [RecCard] = []
                if favorites.count >= 8 {
                    specialMixes.append(RecCard(id: "mixfav", title: L("Tus favoritas"), songs: Array(shuffled(favorites, "f").prefix(30)),
                                                colors: [Color(hue: 0.86, saturation: 0.32, brightness: 0.55), Color(white: 0.14)]))
                }
                let cutoff = Date().addingTimeInterval(-30 * 86400)
                let forgotten = library.songs.filter { song in
                    guard let stat = ListeningStats.shared.tracks[ListeningStats.key(title: song.displayTitle, artist: song.displayArtist)], stat.plays > 0 else { return false }
                    return stat.last < cutoff
                }
                if forgotten.count >= 8 {
                    specialMixes.append(RecCard(id: "mixjoyas", title: L("Joyas olvidadas"), songs: Array(shuffled(forgotten, "j").prefix(30)),
                                                colors: [Color(hue: 0.55, saturation: 0.3, brightness: 0.5), Color(white: 0.14)]))
                }
                // b201 (feedback suyo): dos especiales más, con datos reales.
                let repeated = library.songs.filter { (ListeningStats.shared.tracks[ListeningStats.key(title: $0.displayTitle, artist: $0.displayArtist)]?.replays ?? 0) > 0 }
                if repeated.count >= 6 {
                    specialMixes.append(RecCard(id: "mixrepetidas", title: L("Tus repetidas"), songs: Array(shuffled(repeated, "rep").prefix(30)),
                                                colors: [Color(hue: 0.08, saturation: 0.34, brightness: 0.55), Color(white: 0.14)]))
                }
                let collabs = library.songs.filter { ArtistCredit.names($0.displayArtist).count >= 2 }
                if collabs.count >= 8 {
                    specialMixes.append(RecCard(id: "mixcolabs", title: L("Mix de colaboraciones"), songs: Array(shuffled(collabs, "col").prefix(30)),
                                                colors: [Color(hue: 0.78, saturation: 0.3, brightness: 0.52), Color(white: 0.14)]))
                }
                homeRecsCache.specialMixes = specialMixes
            }
            homeRecsCache.revision = library.songsRevision
            homeRecsCache.day = dayStamp
            homeRecsCache.visit = homeVisit
            homeRecsCache.albumRecs = newRecs
            if !ListeningStats.enabled { homeRecsCache.extra = []; homeRecsCache.artistMixes = []; homeRecsCache.genreMixes = []; homeRecsCache.specialMixes = [] }
            homeRecsCache.dailyMix = newMix
        }
        // 4.0.0 b138 (punto 3): el orden por gustos del streaming recorria TODAS las estadisticas y
        // 28 dias de calendario DOS veces en cada render de Inicio. Ahora se calcula una vez por visita
        // o cuando cambia el catalogo.
        let tasteKey = "\(homeVisit)|\(streamingHome.tracks.count)|\(streamingHome.tracks.first?.id ?? "")|\(streamingHome.tracks.last?.id ?? "")"
        if homeRecsCache.tasteKey != tasteKey {
            homeRecsCache.tasteA = ListeningStats.shared.tasteOrderedOnline(Array(streamingHome.tracks.prefix(12)))
            homeRecsCache.tasteB = ListeningStats.shared.tasteOrderedOnline(Array(streamingHome.tracks.dropFirst(12).prefix(18)))
            homeRecsCache.tasteKey = tasteKey
        }
        let albumRecs = homeRecsCache.albumRecs
        let dailyMix = homeRecsCache.dailyMix
        var cards: [RecCard] = []
        // 3.0.0 Alpha 11.4: brillo opaco derivado del Marfil (sin opacity): el translucido dejaba ver Inicio
		// detras del destino y lavaba la tarjeta; el molde lleva color medio opaco y texto blanco.
		if !novedades.isEmpty { cards.append(RecCard(id: "novedades", title: L("Novedades en la biblioteca"), songs: novedades, colors: [Color(red: 0.62, green: 0.58, blue: 0.46), Color(white: 0.16)])) }
        if !top.isEmpty { cards.append(RecCard(id: "top", title: L("Tus más escuchadas"), songs: top, colors: [Color(hue: 0.62, saturation: 0.28, brightness: 0.55), Color(white: 0.14)])) }
        if !neverPlayed.isEmpty { cards.append(RecCard(id: "nunca", title: L("Nunca reproducidas"), songs: Array(neverPlayed.map { (seed: homeStableSeed("\($0.id.uuidString)|\(dayStamp)|n"), song: $0) }.sorted { $0.seed < $1.seed }.prefix(25).map { $0.song }), colors: [Color(hue: 0.36, saturation: 0.30, brightness: 0.45), Color(white: 0.14)])) }
        // El mix diario es una tarjeta más de «Recomendado para ti» (misma fila que las demás).
        if !dailyMix.isEmpty { cards.append(RecCard(id: "mixdiario", title: L("Tu mix de hoy"), songs: dailyMix, colors: [Color(hue: 0.09, saturation: 0.35, brightness: 0.55), Color(white: 0.14)])) }
        cards.append(contentsOf: homeRecsCache.extra)
        let hidden = homeHidden
        return ScrollView {
            // 3.2 beta 4: LazyVStack — las secciones fuera de pantalla no se construyen hasta hacer scroll.
            // Antes TODO Inicio (secciones locales + streaming, cientos de vistas) se construía de golpe en cada
            // publicación, justo cuando el usuario cambia de pestaña. Mismo diseño, menos trabajo por frame.
            LazyVStack(alignment: .leading, spacing: 30) {
                ForEach(homeOrder) { section in
                    if !hidden.contains(section) {
                        switch section {
                        case .recomendado:
                            if !cards.isEmpty || (streamingIntegrated && (!streamingHome.tracks.isEmpty || !streamingHome.albums.isEmpty)) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(L("Top selecciones para ti")).font(.title2.weight(.bold)).padding(.horizontal, 16)
                                    // 3.2 beta 5: raíl editorial paginado — una tarjeta casi a todo lo ancho y la siguiente
                                    // asoma. Las sugerencias de streaming van INTERCALADAS en el mismo raíl con la misma
                                    // tarjeta editorial (requisito de integración conservado: no son un bloque aparte).
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        // b223 (punto 9, «Para ti se ve encogido/roto»): con LazyHStack el
                                        // containerRelativeFrame de las tarjetas mide contra el contenedor perezoso
                                        // y salen estrechas o rotas; con HStack (pocas tarjetas, baratas) miden el
                                        // 80 % del ancho visible del raíl, como siempre debió ser.
                                        HStack(alignment: .top, spacing: 14) {
                                            ForEach(0..<max(cards.count, mixOnlineShelves ? min(3, streamingHome.albums.count) : 0), id: \.self) { index in
                                                if index < cards.count {
                                                    let card = cards[index]
                                                    NavigationLink {
                                                        HomeMixScreen(library: library, title: card.title, songs: card.songs, colors: card.colors, accent: accent,
                                                                      openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                                            // 3.0.0 Alpha 11.7: zoom desde la tarjeta, como en la referencia.
                                                            .modifier(ZoomDestModifier(id: card.id, ns: homeNS))
                                                    } label: { recHero(card).modifier(ZoomSourceModifier(id: card.id, ns: homeNS)) }
                                                    .buttonStyle(MusixPressStyle())
                                                    // 3.2 beta 5: play de la tarjeta (misma acción que el «Reproducir» de su menú) sin abrir la ficha.
                                                    .overlay(alignment: .bottomTrailing) {
                                                        Button {
                                                            Haptics.select(); library.shuffle = false
                                                            if let first = card.songs.first { library.play(first, in: card.songs) }
                                                            openPlayer()
                                                        } label: {
                                                            Image(systemName: "play.fill").font(.body.weight(.bold)).foregroundStyle(.black)
                                                                .frame(width: 50, height: 50).background(accent, in: Circle())
                                                                .contentShape(Circle())
                                                        }
                                                        .buttonStyle(MusixPressStyle())
                                                        .padding(14)
                                                        .accessibilityLabel(L("Reproducir"))
                                                    }
                                                    .contextMenu {
                                                        Button { Haptics.select(); library.shuffle = false; if let first = card.songs.first { library.play(first, in: card.songs) } } label: { Label("Reproducir", systemImage: "play.fill") }
                                                    } preview: {
                                                        previewCard(image: card.songs.first.flatMap { library.artwork[$0.id] }, round: false, title: card.title,
                                                                    subtitle: homeArtistLine(card.songs, max: 4), third: LF("%lld canciones", card.songs.count))
                                                    }
                                                }
                                                if mixOnlineShelves, index < streamingHome.albums.count {
                                                    let album = streamingHome.albums[index]
                                                    NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: {
                                                        streamHero(title: album.title, subtitle: album.artist, artwork: album.artworkURL)
                                                    }.buttonStyle(MusixPressStyle())
                                                }
                                                // 0.5.7 (petición suya: «mejora cómo se ponen las canciones online en Inicio»):
                                                // una CANCIÓN online ya no ocupa una tarjeta editorial gigante de álbum; las
                                                // canciones online van en su raíl propio dentro de «Canciones para ti» /
                                                // «Más por descubrir» (HomeSongPages). Los ÁLBUMES online sí conservan su héroe.
                                            }
                                        }
                                        .scrollTargetLayout()
                                        .padding(.horizontal, 16)
                                    }
                                    .scrollTargetBehavior(.viewAligned)
                                }
                                // 4.0.0 b199 (BUILD 9): debajo del raíl editorial van las estanterías de
                                // mezclas estilo Spotify: por artista, por género, especiales y «Nuevo para ti».
                                if !homeRecsCache.artistMixes.isEmpty { homeMixShelf(L("Mixes de tus artistas"), homeRecsCache.artistMixes) }
                                if !homeRecsCache.genreMixes.isEmpty { homeMixShelf(L("Mixes por género"), homeRecsCache.genreMixes) }
                                if !homeRecsCache.specialMixes.isEmpty { homeMixShelf(L("Hechos para ti"), homeRecsCache.specialMixes) }
                                onlineMixShelf
                            }
                        case .recientes:
                            if !recent.isEmpty || !onlinePlayHistory.entries.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    NavigationLink {
                                        SmartListScreen(library: library, title: L("Canciones reproducidas recientemente"), symbol: "arrow.counterclockwise", songs: recent, accent: accent,
                                                        openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                    } label: { homeHeader(L("Reproducciones recientes")).foregroundStyle(.primary) }
                                    NavigationLink {
                                        SmartListScreen(library: library, title: L("Canciones reproducidas recientemente"), symbol: "arrow.counterclockwise", songs: recent, accent: accent,
                                                        openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                    } label: {
                                        homeTile("arrow.counterclockwise", L("Canciones reproducidas recientemente"), L("Lista") + " · " + LF("%lld canciones", recent.count))
                                    }.buttonStyle(MusixPressStyle()).padding(.horizontal, 16)
                                    homeRecentMixedRail(recent: recent)
                                }
                            }
                        case .principales:
                            if !top.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    NavigationLink {
                                        SmartListScreen(library: library, title: L("Canciones principales"), symbol: "chart.bar.fill", songs: top, accent: accent,
                                                        openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                    } label: { homeHeader(L("Canciones principales")).foregroundStyle(.primary) }
                                    homeSongPages(Array(top.prefix(30)), in: top)
                                }
                            }
                        case .favoritos:
                            VStack(alignment: .leading, spacing: 12) {
                                NavigationLink {
                                    DetailSongScreen(library: library, title: L("Canciones favoritas"), favorites: true, headerSymbol: "star.fill", accent: accent,
                                                     openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                                } label: { homeHeader(L("Favoritos")).foregroundStyle(.primary) }
                                NavigationLink {
                                    DetailSongScreen(library: library, title: L("Canciones favoritas"), favorites: true, headerSymbol: "star.fill", accent: accent,
                                                     openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                                } label: {
                                    homeTile("star.fill", L("Canciones favoritas"), L("Lista") + " · " + LF("%lld canciones", favorites.count))
                                }.buttonStyle(MusixPressStyle()).padding(.horizontal, 16)
                                if !favorites.isEmpty { homeCoverRail(Array(favorites.prefix(15)), in: favorites) }
                            }
                        case .nunca:
                            if !neverPlayed.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    NavigationLink {
                                        SmartListScreen(library: library, title: L("Nunca reproducidos"), symbol: "play.slash", glyph: false, songs: neverPlayed, accent: accent,
                                                        openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                    } label: { homeHeader(L("Nunca reproducidos")).foregroundStyle(.primary) }
                                    homeSongPages(Array(neverPlayed.prefix(30)), in: neverPlayed)
                                }
                            }
                        }
                    }
                    // 3.2 beta 4: las secciones de streaming dejan de ser un apendice al final de Inicio:
                    // se ANCLAN entre las secciones editables. El anclaje depende de la POSICION en
                    // homeOrder, no de si la seccion esta visible: ocultar Recientes o Favoritos no
                    // borra ni duplica estas secciones, y reordenar las mueve con su ancla.
                    if section == .recientes {
                        if streamingIntegrated && !streamingHome.tracks.isEmpty {
                            HomeSongPages(library: library, accent: accent, title: "Canciones para ti", local: Array(novedades.prefix(9)), online: homeRecsCache.tasteA, openPlayer: openPlayer)
                        }
                        // 3.0.0 Beta 2 (build 68): los álbumes recomendados van MÁS ABAJO y con tarjeta normal
                        // (portada + título + artista, como en Biblioteca), pedido del usuario; datos del
                        // HomeRecsCache (no se recalcula por render).
                        if !albumRecs.isEmpty || (mixOnlineShelves && !streamingHome.albums.isEmpty) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(L("De artistas que escuchas mucho")).font(.title2.weight(.bold)).padding(.horizontal, 16)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 14) {
                                        ForEach(albumRecs, id: \.key) { rec in
                                            NavigationLink {
                                                DetailSongScreen(library: library, title: rec.album, groupKey: rec.key, isAlbum: true, accent: accent,
                                                                 openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                                            } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    CoverView(image: rec.artworkSong.flatMap { library.artwork[$0.id] }, size: 150, accent: accent)
                                                    Text(rec.album).font(.subheadline.weight(.semibold)).lineLimit(1)
                                                    Text(rec.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                                }.frame(width: 150, alignment: .leading)
                                            }.buttonStyle(MusixPressStyle())
                                            .contextMenu {
                                                let albumPin = BiblioPin(kind: .album, value: rec.key)
                                                Button { Haptics.select(); library.shuffle = false; let albumSongs = library.songs.filter { $0.albumGroupKey == rec.key }; if let first = albumSongs.first { library.play(first, in: albumSongs) } } label: { Label("Reproducir", systemImage: "play.fill") }
                                                Button { Haptics.tap(); BiblioPins.toggle(albumPin) } label: {
                                                    Label(BiblioPins.contains(albumPin) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: BiblioPins.contains(albumPin) ? "pin.slash" : "pin")
                                                }
                                            } preview: {
                                                previewCard(image: rec.artworkSong.flatMap { library.artwork[$0.id] }, round: false, title: rec.album, subtitle: rec.artist, third: nil)
                                            }
                                        }
                                        if mixOnlineShelves {
                                            ForEach(Array(streamingHome.albums.prefix(12))) { album in
                                                NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: {
                                                    VStack(alignment: .leading, spacing: 6) {
                                                        OnlineCover(url: album.artworkURL, image: nil, size: 150, accent: accent)
                                                        Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                                        Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                                    }.frame(width: 150, alignment: .leading)
                                                }.buttonStyle(MusixPressStyle())
                                            }
                                        }
                                    }.padding(.horizontal, 16)
                                }
                            }
                        }
                    }
                    if section == .favoritos {
                        if streamingIntegrated {
                            HomeStreamingLowerSections(library: library, accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 })
                        }
                    }
                }
                // b238 («que sea igual» al vídeo, orden del fotograma f001): Inicio ABRE con
                // «Top selecciones para ti» y «Reproducciones recientes»; el saludo, los accesos
                // rápidos, el Wrapped, «Descubre por género» y «Artistas» bajan aquí, DESPUÉS de
                // esas dos secciones. No se quita nada: solo cambia el orden.
                // 3.2 beta 4: saludo según la hora del día, como en la referencia (Spotify), encima de los accesos rápidos.
                Text(homeGreeting).font(.title2.weight(.bold)).padding(.horizontal, 16)
                // 3.2 beta: cabecera de Inicio estilo Spotify: accesos rápidos (pastillas) y rejilla de 2 columnas con lo último que escuchaste.
                homeQuickAccess(recent: recent, favorites: favorites, fallback: novedades)
                // 4.0.0 b185 (BUILD 8 punto 1): tarjeta del Wrapped (temporada: dic–ene), solo con datos.
                if WrappedReport.inSeason, ListeningStats.enabled, ListeningStats.shared.totalPlays > 0 {
                    Button {
                        if let r = WrappedReport.build(stats: ListeningStats.shared, library: library) { wrappedReport = r; wrappedOpen = true }
                    } label: { WrappedBannerLabel(accent: accent, year: WrappedReport.seasonYear()) }
                        .buttonStyle(MusixPressStyle())
                }
                // 4.0.0 b143 (BUILD 3, puntos 1 y 2): «Descubre por género» sale justo bajo los accesos rapidos y ya no depende de que la seccion
                // «Nunca reproducidos» este visible (antes colgaba de ella al final de Inicio y desaparecia si la ocultabas). Con los generos que traen
                // los archivos + los que rellena iTunes; mientras iTunes los busca se ve un aviso con progreso en vez de nada.
                if !homeInputsCache.genreReps.isEmpty { homeGenreShelf(homeInputsCache.genreReps) }
                else if library.genreFilling { homeGenreSearching }
                homeArtistsShelf
                // b236 (remodelación de Inicio, fase 1 corregida): el feed online largo del vídeo
                // (emisora personal, «Novedades para ti», canciones y álbumes de SUS artistas y de
                // artistas parecidos, «Más como…» y «fans de…») se AÑADE debajo de las secciones de
                // siempre; no se quita ni se toca nada de lo anterior.
                homeRemodelOnline(catalog: streamingHome, dailyMix: dailyMix, top: top, neverPlayed: neverPlayed)
                if streamingIntegrated {
                    HomeStreamingExplore(library: library, accent: accent, openPlayer: openPlayer)
                    if streamingHome.tracks.count > 12 {
                        HomeSongPages(library: library, accent: accent, title: "Más por descubrir", local: Array(neverPlayed.prefix(6)), online: homeRecsCache.tasteB, openPlayer: openPlayer)
                    }
                    if streamingHome.loading && streamingHome.tracks.isEmpty && streamingHome.albums.isEmpty { HomeLoadingRow() }
                    if let error = streamingHome.failure { Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16) }
                }
                if library.songs.isEmpty {
                    Text(L("Importa canciones con el + de arriba de Biblioteca y aparecerán aquí."))
                        .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 20)
                }
            }.padding(.vertical, 12)
        }
        .background(night).navigationTitle(L("Inicio"))
        .toolbar {
            // Marca pedida por el usuario: el logotipo (clave de sol aprobada) junto al nombre.
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 24, height: 24)
                    Text("Musyx").font(.headline.weight(.bold))
                }.accessibilityElement(children: .combine).accessibilityLabel("Musyx")
            }
            ToolbarItem(placement: .topBarTrailing) {
                // 0.6.1 (pedido suyo): Cuenta es una hoja que sube desde abajo (referencia
                // «Cuenta de Apple»), no una pantalla empujada.
                Button { account = true } label: { MusyxAccountAvatar(accent: accent) }
                    .accessibilityLabel(L("Tu cuenta y ajustes"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { editHome = true } label: { Label(L("Editar pantalla de inicio"), systemImage: "slider.horizontal.3") }
                    // 3.2 final (corrección del usuario): Importar NO va en Inicio; vive solo en el + de Biblioteca.
                } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel(L("Opciones de Inicio"))
            }
        }
        .sheet(isPresented: $editHome) {
            EditHomeSheet(order: homeOrder, hidden: homeHidden) { newOrder, newHidden in
                homeOrderRaw = newOrder.map(\.rawValue).joined(separator: ",")
                homeHiddenRaw = newHidden.map(\.rawValue).sorted().joined(separator: ",")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
    }
    /// Fila de la pantalla Biblioteca (icono, título, contador y cheurón), como en las referencias.
    private func bibliotecaRow<Destination: View>(icon: String, title: String, @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination() } label: {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.title3).foregroundStyle(accent).frame(width: 28)
                Text(title).font(.headline)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }.padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    /// 3.0.0 Alpha 11.6: fila de lista inteligente — baldosa gris oscura con símbolo en acento,
    /// título y cheurón, como en «Listas de reproducción» de la referencia.
    private func playlistSmartRow(symbol: String, title: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(accent)
                .frame(width: 52, height: 52).background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 12))
            Text(title).font(.headline).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }.padding(.vertical, 6).padding(.trailing, indexPad(playlistSort))
    }
    /// 3.0.0 Alpha 11.6: pantalla Biblioteca calcada de la referencia — anclados (círculos) editables
    /// arriba, las categorías reales de MusiX y «Añadido recientemente». Menú «...»: Editar anclados /
    /// Editar secciones. En modo edición los anclados llevan el botón menos y arriba un ✓ para salir.
    private var bibliotecaScreen: some View {
        let artistData = groupData(isAlbum: false)
        let albumData = groupData(isAlbum: true)
        let recentAll = Array(library.songs.suffix(40).reversed())
        let pins = BiblioPins.parse(biblioPinsRaw)
        let hiddenRows = Set(biblioHiddenRaw.split(separator: ",").map(String.init))
        // 3.0.3 Beta 2 (pedido del usuario): la fila «Toda la música» se ELIMINA — abria la misma
        // pantalla que «Canciones» y el usuario la quiere fuera («es lo mismo»). Solo se quita la
        // entrada; no se borra ninguna cancion ni archivo. La 3.0.0 Alpha 11.8 añadio datos reales.
        // REALES — «Vídeos musicales» (canciones importadas desde vídeo a partir de esta versión),
        // «Géneros» y «Compositores» (metadatos de los archivos; si ninguna canción los trae, la
        // pantalla lo dice en lugar de fingir contenido).
        let rows: [(id: String, icon: String, title: String)] = [
            ("listas", "music.note.list", L("Listas de reproducción")),
            ("artistas", "music.mic", L("Artistas")),
            ("albumes", "square.stack", L("Álbumes")),
            ("canciones", "music.note", L("Canciones")),
            ("videos", "music.note.tv", L("Vídeos musicales")),
            ("generos", "guitars", L("Géneros")),
            // Pedido del usuario: sin el botón «Compositores» en Biblioteca. La pantalla
            // MetaGroupScreen(.composer) y los metadatos se conservan (acceso desde otras partes).
        ]
        let visibleRows = rows.filter { !hiddenRows.contains($0.id) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if sizeClass == .regular && !editPins {
                    Button { Haptics.select(); startImport() } label: {
                        Label(L("Importar música"), systemImage: "plus").font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered).tint(accent).padding(.horizontal, 16).padding(.top, 12)
                    .accessibilityLabel(L("Importar música"))
                }
                SavedStreamingShelf(library: library, accent: accent).padding(.horizontal, 16)
                if !pins.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            // 3.0.0 Alpha 11.8: anclados de artista, álbum y playlist con su forma
                            // (artista círculo; álbum y lista cuadrados), como en la referencia.
                            ForEach(pins, id: \.self) { pin in
                                bibliotecaPin(pin, artistData: artistData, albumData: albumData)
                            }
                        }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 2)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(Array(visibleRows.enumerated()), id: \.element.id) { pair in
                        let row = pair.element
                        bibliotecaRow(icon: row.icon, title: row.title) {
                            switch row.id {
                            case "listas": tabRoot(.playlists)
                            case "artistas": groupScreen(isAlbum: false, search: $artistSearch)
                            case "albumes": groupScreen(isAlbum: true, search: $albumSearch)
                            case "videos":
                                DetailSongScreen(library: library, title: L("Vídeos musicales"), accent: accent,
                                                 openPlayer: openPlayer, delete: { pendingDelete = $0 }, videosOnly: true).miniPlayerInset()
                            case "generos":
                                MetaGroupScreen(library: library, title: L("Géneros"), kind: .genre, accent: accent,
                                                openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                            case "compositores":
                                MetaGroupScreen(library: library, title: L("Compositores"), kind: .composer, accent: accent,
                                                openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                            default: tabRoot(.songs)
                            }
                        }
                        if pair.offset < visibleRows.count - 1 { Divider().padding(.leading, 58) }
                    }
                }
                // 3.0.0 Alpha 11.7: «Añadido recientemente» como en la referencia — cabecera con
                // carrusel de baldosas (lista inteligente + listas del usuario recientes), no filas.
                if !recentAll.isEmpty || !library.playlists.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        NavigationLink {
                            RecentGridScreen(library: library, accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                        } label: { homeHeader(L("Añadido recientemente")).foregroundStyle(.primary) }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                if !recentAll.isEmpty {
                                    NavigationLink {
                                        RecentGridScreen(library: library, accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                                    } label: {
                                        homeTile("clock", L("Canciones añadidas recientemente"), LF("Lista · %lld canciones", recentAll.count))
                                    }.buttonStyle(MusixPressStyle())
                                }
                                ForEach(Array(library.playlists.suffix(4).reversed())) { list in
                                    NavigationLink {
                                        DetailSongScreen(library: library, title: list.name, playlistID: list.id, accent: accent,
                                                         openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                            .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                                    } label: {
                                        VStack(alignment: .leading, spacing: 8) {
                                            // 0.6.2 (fallo suyo: «las carátulas de las playlist no se ven»): aquí
                                            // seguía la versión local sin respaldo; misma vista con respaldo online.
                                            PlaylistCoverView(library: library, playlist: list, size: 150, accent: accent, radius: 24, placeholderIcon: 52)
                                            Text(list.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                            Text(LF("Lista · %lld canciones", list.songIDs.count)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }.frame(width: 150, alignment: .leading)
                                    }.buttonStyle(MusixPressStyle())
                                }
                            }.padding(.horizontal, 16)
                        }
                    }
                }
            }.padding(.vertical, 12)
        }
        .background(night).navigationTitle(L("Biblioteca"))
        .toolbar {
            // 3.4.4 (fallo suyo en iPad: «QUE NO SALE EL BOTÓN»): los botones van como elementos
            // sueltos de la barra (antes un HStack dentro de un solo elemento, que la barra del iPad
            // puede recortar o plegar) y, en pantalla ancha, además hay una fila visible «Importar
            // música» en la propia Biblioteca (más abajo). No se pudo comprobar en un iPad real.
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { account = true } label: { MusyxAccountAvatar(accent: accent) }
                    .accessibilityLabel(L("Tu cuenta y ajustes"))
                if editPins {
                    Button { withAnimation(motion) { editPins = false } } label: { Image(systemName: "checkmark") }
                        .accessibilityLabel(L("Listo"))
                } else {
                    // b216: el menú de añadir música nace del propio «+» (antes salía abajo en el centro).
                    #if os(iOS)
                    Menu {
                        Button { Haptics.select(); photoPickerShown = true } label: { Label(L("Fototeca"), systemImage: "photo.on.rectangle") }
                        Button { Haptics.select(); importer = true } label: { Label(L("Archivos"), systemImage: "folder") }
                    } label: { Image(systemName: "plus") }
                        .accessibilityLabel(L("Importar música"))
                    #else
                    Button { Haptics.select(); startImport() } label: { Image(systemName: "plus") }
                        .accessibilityLabel(L("Importar música"))
                    #endif
                    Menu {
                        Button { withAnimation(motion) { editPins = true } } label: { Label(L("Editar anclados"), systemImage: "pin") }
                        Button { editSections = true } label: { Label(L("Editar secciones"), systemImage: "slider.horizontal.3") }
                    } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel(L("Opciones de Biblioteca"))
                }
            }
        }
        .sheet(isPresented: $editSections) { BiblioSectionsSheet() }
        .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
    }
    /// 3.0.0 Alpha 11.8: un anclado de Biblioteca — artista (círculo), álbum o playlist (cuadrado).
    /// Las playlists borradas dejan de mostrarse (el anclado queda guardado por si reaparece el nombre).
    /// 4.0.0 build 3: fijados de radios, canciones (de la biblioteca, guardadas online o solo online) y listas online.
    @ViewBuilder private func extraPin(_ pin: BiblioPin) -> some View {
        switch pin.kind {
        case .radio:
            if let station = (RadioCatalog.spanish + RadioCatalog.english).first(where: { $0.id == pin.value }) {
                pinWrap(pin) {
                    Button { Haptics.select(); RadioPlayer.shared.toggle(station) } label: {
                        pinTileBody(station.name) { RadioLogo(station: station, size: 110) }
                    }.buttonStyle(MusixPressStyle()).disabled(editPins)
                }
            }
        case .song:
            if let id = UUID(uuidString: pin.value), let song = library.song(withID: id) {
                pinWrap(pin) {
                    Button { Haptics.select(); library.requestPlay(song, in: [song]); openPlayer() } label: {
                        pinTileBody(song.displayTitle) {
                            if let image = library.artwork[song.id] { CoverView(image: image, size: 110, accent: accent, round: false) }
                            else { OnlineCover(url: song.onlineTrack?.artworkURL, image: nil, size: 110, accent: accent, fallbackURL: song.onlineTrack?.ytThumbFallback) }
                        }
                    }.buttonStyle(MusixPressStyle()).disabled(editPins)
                }
            } else if pin.value.hasPrefix("o:"), let track: OnlineTrack = BiblioPins.decode(String(pin.value.dropFirst(2))) {
                pinWrap(pin) {
                    Button { Haptics.select(); library.startOnline(track, list: [track]); openPlayer() } label: {
                        pinTileBody(track.title) { OnlineCover(url: track.artworkURL, image: nil, size: 110, accent: accent, fallbackURL: track.ytThumbFallback) }
                    }.buttonStyle(MusixPressStyle()).disabled(editPins)
                }
            }
        case .onlinePlaylist:
            if let list: PublicPlaylist = BiblioPins.decode(pin.value) {
                pinWrap(pin) {
                    NavigationLink { PublicPlaylistScreen(library: library, playback: library.online, playlist: list, accent: accent) } label: {
                        pinTileBody(list.title) { OnlineCover(url: list.artworkURL, image: nil, size: 110, accent: accent) }
                    }.buttonStyle(MusixPressStyle()).disabled(editPins)
                }
            }
        default: EmptyView()
        }
    }
    private func pinTileBody<V: View>(_ title: String, @ViewBuilder art: () -> V) -> some View {
        VStack(spacing: 8) { art(); Text(title).font(.caption).lineLimit(1) }.frame(width: 116)
    }
    private func pinWrap<V: View>(_ pin: BiblioPin, @ViewBuilder _ label: () -> V) -> some View {
        ZStack(alignment: .topLeading) {
            label().contextMenu {
                Button { withAnimation(motion) { BiblioPins.toggle(pin) } } label: { Label(L("Dejar de fijar"), systemImage: "pin.slash") }
            }
            if editPins {
                Button { withAnimation(motion) { BiblioPins.toggle(pin) } } label: {
                    Image(systemName: "minus.circle.fill").font(.title2).foregroundStyle(.white, Color(white: 0.35))
                }.offset(x: -9, y: -10).accessibilityLabel(L("Quitar fijado"))
            }
        }.modifier(PinEditWiggle(active: editPins))
    }
    @ViewBuilder private func bibliotecaPin(_ pin: BiblioPin, artistData: (groups: [String: [Song]], keys: [String]),
                                            albumData: (groups: [String: [Song]], keys: [String])) -> some View {
        let round = pin.kind == .artist
        let songs: [Song] = {
            switch pin.kind {
            case .artist: return artistData.groups[pin.value] ?? []
            case .album: return albumData.groups[pin.value] ?? []
            case .playlist:
                guard let id = UUID(uuidString: pin.value), let list = library.playlists.first(where: { $0.id == id }) else { return [] }
                return list.songIDs.compactMap { library.song(withID: $0) }
            default: return []
            }
        }()
        let title: String = {
            switch pin.kind {
            case .artist: return pin.value
            case .album: return songs.first?.album ?? pin.value
            case .playlist:
                guard let id = UUID(uuidString: pin.value) else { return pin.value }
                return library.playlists.first(where: { $0.id == id })?.name ?? pin.value
            default: return pin.value
            }
        }()
        let destination = Group {
            switch pin.kind {
            case .artist:
                DetailSongScreen(library: library, title: pin.value, groupKey: pin.value, isAlbum: false,
                                 accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
            case .album:
                DetailSongScreen(library: library, title: title, groupKey: pin.value, isAlbum: true,
                                 accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
            case .playlist:
                if let id = UUID(uuidString: pin.value) {
                    DetailSongScreen(library: library, title: title, playlistID: id,
                                     accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                }
            default: EmptyView()
            }
        }
        if pin.kind == .radio || pin.kind == .song || pin.kind == .onlinePlaylist {
            extraPin(pin)
        } else if pin.kind != .playlist || UUID(uuidString: pin.value).flatMap({ id in library.playlists.first(where: { $0.id == id }) }) != nil {
            ZStack(alignment: .topLeading) {
                NavigationLink { destination } label: {
                    VStack(spacing: 8) {
                        // 3.2.3: los artistas anclados muestran su retrato real (antes solo la carátula).
                        if pin.kind == .artist {
                            ArtistPhotoView(name: pin.value, songs: songs, fallback: songs.first.flatMap { library.artwork[$0.id] }, size: 110, accent: accent, micPlaceholder: true)
                        } else if let image = songs.first.flatMap({ library.artwork[$0.id] }) {
                            CoverView(image: image, size: 110, accent: accent, round: round)
                        } else if pin.kind == .playlist, let id = UUID(uuidString: pin.value), let pinned = library.playlists.first(where: { $0.id == id }) {
                            // 0.6.2: anclados con el mismo respaldo online de carátula.
                            PlaylistCoverView(library: library, playlist: pinned, size: 110, accent: accent)
                        } else {
                            ZStack {
                                if round { Circle().fill(Color(white: 0.13)) }
                                else { RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.13)) }
                                Image(systemName: pin.kind == .artist ? "music.mic" : (pin.kind == .album ? "square.stack" : "music.note"))
                                    .font(.system(size: 40)).foregroundStyle(Color(white: 0.45))
                            }.frame(width: 110, height: 110)
                        }
                        Text(title).font(.caption).lineLimit(1)
                    }.frame(width: 116)
                }.buttonStyle(MusixPressStyle()).disabled(editPins)
                .contextMenu {
                    Button {
                        if let first = songs.first { Haptics.select(); library.play(first, in: songs) }
                    } label: { Label(L("Reproducir"), systemImage: "play.fill") }
                    Button { withAnimation(motion) { BiblioPins.toggle(pin) } } label: { Label(L("Dejar de fijar"), systemImage: "pin.slash") }
                } preview: {
                    previewCard(image: songs.first.flatMap { library.artwork[$0.id] }, round: round, title: title, subtitle: LF("%lld canciones", songs.count), third: nil)
                }
                if editPins {
                    Button { withAnimation(motion) { BiblioPins.toggle(pin) } } label: {
                        Image(systemName: "minus.circle.fill").font(.title2).foregroundStyle(.white, Color(white: 0.35))
                    }
                    .offset(x: -9, y: -10)
                    .accessibilityLabel(L("Quitar fijado"))
                }
            }.modifier(PinEditWiggle(active: editPins))
        }
    }
    /// 3.0.0 Alpha 11.6: pestaña Importar con la forma de la referencia (secciones Guía / Local /
    /// Internet), pero SOLO con las vías reales de MusiX: Archivos y Streaming. «Fotos», «Cable» y
    /// «Red» local no existen en MusiX y no se fingen.
    /// 3.2 beta: la pestaña que era Importar ahora es Radios. Importar sigue en el + de Biblioteca (y en Más); no se pierde.
    private var radioScreen: some View {
        RadioStationsView(accent: accent, open: { openPlayer() })
            .background(night).navigationTitle(L("Radio")).navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // 0.6.1 (pedido suyo): Cuenta como hoja desde abajo, también en Radios.
                    Button { account = true } label: { MusyxAccountAvatar(accent: accent) }
                        .accessibilityLabel(L("Tu cuenta y ajustes"))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
    }
    private var importarScreen: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("Añade tu música")).font(.headline)
                    Text(L("MP3, M4A, WAV, FLAC y vídeos como audio. Todo se queda en tu iPhone: sin nube y sin suscripción."))
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 6).listRowBackground(Color(white: 0.11))
            } header: { Text(L("Guía")) }
            Section {
                // 3.0.0 Alpha 11.7: filas-tarjeta con chip de icono y descripción, como la referencia.
                Button { Haptics.select(); startImport() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder").font(.title3).foregroundStyle(accent)
                            .frame(width: 44, height: 44).background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Archivos")).font(.subheadline.weight(.semibold))
                            Text(L("MP3, M4A, WAV, FLAC y vídeos como audio")).font(.caption).foregroundStyle(.secondary)
                        }
                    }.foregroundStyle(.primary).padding(.vertical, 4)
                }.listRowBackground(Color(white: 0.11))
            } header: { Text("Local") }
            Section {
                Text(LF("%lld canciones en tu biblioteca", library.songs.count)).font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(night)
        .navigationTitle(L("Importar"))
        .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
    }
    /// 3.0.0 Alpha 11: pestaña Buscar del nuevo diseño (canciones, artistas, álbumes y listas de la biblioteca).
    /// Doble toque en la pestaña Buscar: TabView vuelve a asignar la selección al tocar la pestaña ya
    /// activa; con un Binding propio detectamos ese re-toque SIN tocar la barra (gesto de deslizar y
    /// primer toque intactos). Un re-toque en Buscar = el segundo toque del usuario → foco + teclado.
    private var tabSelectionProxy: Binding<String> {
        Binding(get: { selectedTab }, set: { newValue in
            if newValue == selectedTab {
                if newValue == MainTab.buscar.rawValue { buscarFocusTrigger += 1 }
            } else {
                selectedTab = newValue
            }
        })
    }

    private var buscarScreen: some View {
        let artistData = groupData(isAlbum: false)
        let albumData = groupData(isAlbum: true)
        // 3.0.17: this screen's body is re-evaluated on every library publication (covers loading, play state, queue...).
        // The three searches below ran again each time. They only depend on the library contents and the text typed.
        let hitsCache = buscarHitsCache
        let hitsKey = globalSearch + "\u{1}" + artistSort + "\u{1}" + albumSort
        if hitsCache.revision != library.songsRevision || hitsCache.query != hitsKey {
            hitsCache.songs = globalSearch.isEmpty ? [] : library.songs.filter {
                matches($0.displayTitle, globalSearch) || matches($0.displayArtist, globalSearch) || matches($0.album ?? "", globalSearch)
            }
            hitsCache.artists = globalSearch.isEmpty ? [] : artistData.keys.filter { matches($0, globalSearch) }
            hitsCache.albums = globalSearch.isEmpty ? [] : albumData.keys.filter { matches(albumData.groups[$0]?.first?.album ?? "", globalSearch) }
            hitsCache.revision = library.songsRevision; hitsCache.query = hitsKey
        }
        let songHits: [Song] = hitsCache.songs
        let artistHits: [String] = hitsCache.artists
        let albumHits: [String] = hitsCache.albums
        let listHits = library.playlists.filter { matches($0.name, globalSearch) }
        // 3.0.0 Alpha 11.8: con la búsqueda vacía, tarjetas de géneros en dos columnas como en la
        // referencia (punto 3). SOLO géneros presentes de verdad en la biblioteca (metadatos de los
        // archivos); si no hay ninguno, se mantiene el texto guía de siempre. Sin catálogo fijo fingido.
        // 3.0.17: the genre list only changes with the library; it was rebuilt (one locale folding per song) on every re-evaluation.
        if hitsCache.genresRevision != library.songsRevision {
            hitsCache.genres = {
                var seen = Set<String>(); var out: [String] = []
                for song in library.songs {
                    guard let genre = song.genre, !genre.isEmpty else { continue }
                    let key = genre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_ES"))
                    if seen.insert(key).inserted { out.append(genre) }
                }
                return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            }()
            hitsCache.genresRevision = library.songsRevision
        }
        let genres: [String] = hitsCache.genres
        // 3.0.18: ONE List for every state of Buscar, with the search field as its first row. Before, an empty search returned a
        // ScrollView (genre cards) and the first typed character swapped it for a List: SwiftUI rebuilt the field and the keyboard
        // closed. The field still scrolls with the content, as before. In the genre state the rows use the insets that the old
        // ScrollView had (16 around, 16 between); in the results state the field row keeps the default List insets (nil).
        // Debounced: the screen only re-evaluates after a 150 ms pause, not on every key.
        let searching = buscarFocused || !globalSearch.isEmpty
        let genreState = !searching
        // 3.2 beta 2: concrete return type (no AnyView), so SwiftUI keeps the structural identity of this screen between evaluations.
        return List {
            Section {
                if !globalSearch.isEmpty, buscarScope == 0 {
                    StreamingSearchTop(library: library, accent: accent, query: globalSearch,
                                       // b160: en Streaming solo sale streaming; lo local (artistas, álbumes, canciones) solo en «Biblioteca».
                                       localArtistHits: [], localArtistGroups: [:],
                                       localAlbumHits: [], localAlbumGroups: [:],
                                       openPlayer: openPlayer, delete: { pendingDelete = $0 })
                }
                if genreState {
                    StreamingSearchHome(library: library, accent: accent, pick: { globalSearch = $0 }, openPlayer: openPlayer,
                                        mode: .categories, localGenres: genres, pickGenre: { genreRoute = $0 },
                                        openCategory: { categoryRoute = $0 }, openExplorer: { showPlaylistExplorer = true })
                } else {
                    if globalSearch.isEmpty {
                        StreamingSearchHome(library: library, accent: accent, pick: { globalSearch = $0 }, openPlayer: openPlayer, mode: .recents)
                    } else if buscarScope == 1 {
                // 3.2.3: las secciones locales respetan el filtro (Vídeos = solo vídeos locales,
                // Artistas = solo artistas); antes lo ignoraban y los filtros parecían no hacer nada.
                // Song.isVideo es Bool? (nil = audio): comparar explícito preserva nil como canción.
                let visibleSongHits = streamingFilter.filter == .videos ? songHits.filter { $0.isVideo == true } : (streamingFilter.filter == .songs ? songHits.filter { $0.isVideo != true } : songHits)
                if streamingFilter.filter != .artists, !visibleSongHits.isEmpty {
                    Section {
                        ForEach(Array(visibleSongHits.prefix(15))) { song in
                            Button { Haptics.select(); library.requestPlay(song, in: visibleSongHits); openPlayer() } label: {
                                HStack(spacing: 12) {
                                    CoverView(image: library.artwork[song.id], size: 48, accent: accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        explicitTitle(song).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }.padding(.vertical, 4)
                            }.rowCanvas()
                        }
                    } header: { Text(streamingFilter.filter == .videos ? L("Vídeos") : L("Canciones")) }.headerProminence(.increased)
                }
                if streamingFilter.filter == .all || streamingFilter.filter == .artists, !artistHits.isEmpty {
                    Section {
                        ForEach(Array(artistHits.prefix(6)), id: \.self) { key in
                            NavigationLink {
                                DetailSongScreen(library: library, title: key, groupKey: key, isAlbum: false, accent: accent,
                                                 openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                            } label: {
                                HStack(spacing: 12) {
                                    // 3.2.3: retrato real (ArtistPhotoView lo pide y lo protege) y etiqueta
                                    // «Offline» debajo, como pidió el usuario para distinguir lo local del catálogo.
                                    ArtistPhotoView(name: key, songs: artistData.groups[key] ?? [], fallback: artistData.groups[key]?.first.flatMap { library.artwork[$0.id] }, size: 48, accent: accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(key).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        Text(L("Offline")).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }.padding(.vertical, 4)
                            }.rowCanvas()
                        }
                    } header: { Text(L("Artistas")) }.headerProminence(.increased)
                }
                // 3.2.4 (petición suya): si el texto buscado se parece a la LETRA guardada de una
                // canción offline, sale la sección con la línea real («se parece la letra a…»).
                // Vista pequeña propia que observa LyricsStore: una letra nueva o borrada refresca
                // ESTA sección sin re-renderizar la raíz ni esperar a que cambie la biblioteca.
                if streamingFilter.filter == .all || streamingFilter.filter == .songs {
                    BuscarLyricsSection(library: library, query: globalSearch,
                                        excluding: Set(songHits.map { $0.id }), accent: accent,
                                        play: { song, list in Haptics.select(); library.requestPlay(song, in: list); openPlayer() })
                }
                if streamingFilter.filter == .all, !albumHits.isEmpty {
                    Section {
                        ForEach(Array(albumHits.prefix(6)), id: \.self) { key in
                            let songs = albumData.groups[key] ?? []
                            NavigationLink {
                                DetailSongScreen(library: library, title: songs.first?.album ?? L("Sin álbum"), groupKey: key, isAlbum: true, accent: accent,
                                                 openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                            } label: {
                                HStack(spacing: 12) {
                                    CoverView(image: songs.first.flatMap { library.artwork[$0.id] }, size: 48, accent: accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(songs.first?.album ?? L("Sin álbum")).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        Text(songs.first?.displayArtist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }.padding(.vertical, 4)
                            }.rowCanvas()
                        }
                    } header: { Text(L("Álbumes")) }.headerProminence(.increased)
                }
                if streamingFilter.filter == .all, !listHits.isEmpty {
                    Section {
                        ForEach(listHits) { list in
                            NavigationLink {
                                DetailSongScreen(library: library, title: list.name, playlistID: list.id, accent: accent,
                                                 openPlayer: openPlayer, delete: { pendingDelete = $0 }).miniPlayerInset()
                            } label: {
                                HStack(spacing: 12) {
                                    PlaylistCoverView(library: library, playlist: list, size: 48, accent: accent)
                                    Text(list.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                }.padding(.vertical, 4)
                            }.rowCanvas()
                        }
                    } header: { Text(L("Listas")) }.headerProminence(.increased)
                }
            }
                    if buscarScope == 0 {
                        // 4.0.0 beta 4 rehecho (punto 8): con géneros locales esta misma vista ya sale
                        // arriba y «Búsquedas recientes» aparecía DUPLICADA; aquí solo si no se mostró.
                        if !globalSearch.isEmpty {
                            StreamingSearchRest(library: library, accent: accent, query: globalSearch,
                                                localEmpty: true)
                        }
                    }
                }
            }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
            // b152: el campo y el selector viven FUERA de la lista (antes eran la cabecera de una sección dentro de ella: al
            // teclear la primera letra la lista cambiaba de estructura, la cabecera se recreaba y el campo perdía el foco).
            // Fuera de la lista su identidad no depende del contenido.
            // b196 (BUILD 9, punto 3): FONDO NEGRO opaco. Antes iba sin fondo (b152) y las filas de la lista se
            // veian pasar POR DETRAS del campo y el selector, subiendo hasta el titulo «Buscar» al hacer scroll.
                VStack(spacing: 10) {
                SearchBar(text: $globalSearch, accent: accent, placeholder: buscarScope == 1 && searching ? L("Tu biblioteca") : L("Artistas, canciones, letras y más"), focusTrigger: buscarFocusTrigger, debounceSearch: true,
                          cancelable: true, onActiveChange: { if $0 { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { buscarFocused = true } } }, showCancel: buscarFocused, onCancel: { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { buscarFocused = false } })
                // 4.0.0 beta 4 rehecho (punto 3): segmentado «Streaming | Biblioteca» bajo el campo
                // de búsqueda, como en el vídeo de referencia pero con rótulos propios.
                if searching {
                Picker(selection: $buscarScope) {
                    Text("Streaming").tag(0)
                    Text(L("Biblioteca")).tag(1)
                } label: { EmptyView() }
                .pickerStyle(.segmented).controlSize(.large)
                .transition(.opacity.combined(with: .move(edge: .top)))
                }
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: searching)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
                .frame(maxWidth: .infinity).textCase(nil)
                .background(Color.black)
        }
            .animation(.easeInOut(duration: 0.3), value: genreState)
            .canvas(dismiss: genreState ? .automatic : .interactively).offlineLoading()
            .navigationDestination(item: $categoryRoute) { name in
                StreamingCategoryScreen(library: library, category: name, accent: accent, openPlayer: openPlayer).miniPlayerInset()
            }
            .navigationDestination(isPresented: $showPlaylistExplorer) {
                PublicPlaylistExplorer(library: library, playback: library.online, accent: accent)
            }
            .navigationDestination(item: $genreRoute) { genre in
                DetailSongScreen(library: library, title: genre, accent: accent,
                                 openPlayer: openPlayer, delete: { pendingDelete = $0 }, genre: genre).miniPlayerInset()
            }
            .navigationTitle(L("Buscar"))
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 24, height: 24)
                        Text("Musyx").font(.headline.weight(.bold))
                    }.accessibilityElement(children: .combine).accessibilityLabel("Musyx")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // 0.6.1 (pedido suyo): acceso a Cuenta en todas las pestañas (hoja desde abajo).
                    Button { account = true } label: { MusyxAccountAvatar(accent: accent) }
                        .accessibilityLabel(L("Tu cuenta y ajustes"))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
    }
    /// 3.0.0 Alpha 11.8: color estable por género para las tarjetas de Buscar (paleta propia en tonos
    /// cálidos y fríos apagados; NO el rosa/rojo de acento de la referencia). hashValue es aleatorio
    /// en cada ejecución, así que se usa la suma de escalares para que el color no cambie entre lanzamientos.
    private func genreCardColor(_ name: String) -> Color {
        let palette: [(h: Double, s: Double, b: Double)] = [
            (0.07, 0.55, 0.62), (0.03, 0.60, 0.58), (0.58, 0.42, 0.55), (0.72, 0.35, 0.58),
            (0.42, 0.38, 0.50), (0.10, 0.45, 0.55), (0.62, 0.30, 0.62), (0.00, 0.00, 0.45),
        ]
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        let c = palette[abs(sum) % palette.count]
        return Color(hue: c.h, saturation: c.s, brightness: c.b)
    }
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// 3.0.0 Alpha 11: guarda el rawValue de MainTab (diseno nuevo) o de AppTab (barra clasica).
    @State private var sidebarSelection = "inicio"
    /// Mac and iPad (regular width): sidebar on the left, same screens on the right. iPhone keeps the tab bar.
    private var splitLayout: some View {
        NavigationSplitView {
            List {
                    ForEach(MainTab.allCases) { tab in
                        let selected = sidebarSelection == tab.rawValue
                        Button { Haptics.select(); sidebarSelection = tab.rawValue } label: {
                            Label(tab.title, systemImage: tab.icon)
                                .font(.system(.body, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? accent : Color.primary)
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(RoundedRectangle(cornerRadius: 14).fill(selected ? accent.opacity(0.18) : Color.clear).padding(.horizontal, 6))
                        .listRowSeparator(.hidden)
                    }
            }
            .listStyle(.sidebar)
            .contentMargins(.top, 0, for: .scrollContent)
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 340)
            #endif
            .navigationTitle("Musyx")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 24, height: 24)
                        Text("Musyx").font(.headline.weight(.bold))
                    }.accessibilityElement(children: .combine).accessibilityLabel("Musyx")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // 0.6.1 (pedido suyo): acceso a Cuenta en todas las pestañas (hoja desde abajo).
                    Button { account = true } label: { MusyxAccountAvatar(accent: accent) }
                        .accessibilityLabel(L("Tu cuenta y ajustes"))
                }
            }
            .scrollContentBackground(.hidden).background(night)
            .safeAreaInset(edge: .bottom, spacing: 0) { sidebarNowPlaying }
            .modifier(IOSOnMacSidebar(library: library))
        } detail: {
                NavigationStack { mainTabRoot(MainTab(rawValue: sidebarSelection) ?? .inicio) }.id(sidebarSelection)
                    .modifier(IOSOnMacReadable(background: night))
        }
    }
    /// iPad side player: cover, title and controls always visible next to the content. Tap the cover for the full player.
    @ViewBuilder private var sidebarNowPlaying: some View {
        if let song = library.currentSong {
            VStack(spacing: 10) {
                Button(action: openPlayer) {
                    CoverView(image: library.artwork[song.id], size: 190, accent: accent)
                        .overlay { if !library.onlineStatus.isEmpty { ProgressView().tint(.white) } }
                        .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
                }.buttonStyle(MusixPressStyle())
                explicitTitle(song).font(.system(.headline, weight: .bold)).lineLimit(1)
                Text(library.isFading ? LF("Mix: %@", library.currentFadeTitle) : (library.onlineStatus.isEmpty ? song.displayArtist : library.onlineStatus))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 22) {
                    Button { Haptics.tap(); library.previous() } label: { Image(systemName: "backward.end.fill").font(.title3).frame(width: 44, height: 44) }
                    Button { Haptics.tap(); library.togglePlayback() } label: { Image(systemName: library.playbackRequested ? "pause.fill" : "play.fill").playMorph(library.playbackRequested).font(.title2).frame(width: 52, height: 44) }
                    Button { Haptics.tap(); library.next() } label: { Image(systemName: "forward.end.fill").font(.title3).frame(width: 44, height: 44) }
                }.buttonStyle(MusixPressStyle()).foregroundStyle(accent)
            }
            .padding(14).frame(maxWidth: .infinity).modifier(MusixGlass(accent: accent))
            .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 6)
        }
    }
    #if os(iOS)
    /// New APIs are compiled only with the Swift 6.2+ toolchain (Xcode 26+).
    /// The runtime check separately keeps iOS 17-18 on the original fixed player.
    /// 3.0.0 Alpha 6: en iOS 26+ el iPad también usa la barra de pestañas con su accesorio, como el iPhone.
    /// 3.4.4: el iPad (ancho regular) tiene su propio diseño: barra lateral con reproductor al pie.
    /// Es solo para iPad; el iPhone no cambia y el Mac tendrá su propio target (pendiente).
    private var isPadSidebar: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular && !ProcessInfo.processInfo.isiOSAppOnMac
    }
    private var usesNativeAccessory: Bool {
        if isPadSidebar { return false }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }
    @ViewBuilder private var phoneTabs: some View {
            TabView(selection: tabSelectionProxy) {
                ForEach(MainTab.allCases) { tab in
                    NavigationStack { mainTabRoot(tab) }.id(tab.rawValue + String(navigationRevision[tab.rawValue, default: 0]))
                        .tabItem { Label(tab.title, systemImage: tab.icon) }
                        .tag(tab.rawValue)
                }
            }
    }
    #if compiler(>=6.2)
    // iOS 27: TabRole.prominent destaca la pestaña Buscar con el comportamiento nativo de busqueda
    // destacada. El simbolo SOLO existe en el SDK de iOS 27. Correspondencia oficial (notas de
    // lanzamiento de Xcode 27 de Apple): Xcode 27 incluye Swift 6.4 y el SDK de iOS 27; Xcode 26
    // lleva Swift 6.2 y no conoce .prominent. El guard compiler(>=6.4) evita romper la build con
    // Xcode 26 y deja intacto .search; #available cubre ejecutar en un dispositivo con iOS 26.
    @available(iOS 26.0, *)
    private var buscarTabRole: TabRole? {
        #if compiler(>=6.4)
        if #available(iOS 27, *) { return .prominent }
        #endif
        return .search
    }
    @available(iOS 26.0, *)
    @ViewBuilder private var nativePhoneTabs: some View {
            TabView(selection: tabSelectionProxy) {
                ForEach(MainTab.allCases) { tab in
                    // 3.0.0 Alpha 11.3: Buscar con rol .search, como en las capturas — la barra minimizada
                    // queda en tres piezas: circulo Inicio, minireproductor y circulo Buscar.
                    Tab(tab.title, systemImage: tab.icon, value: tab.rawValue, role: tab == .buscar ? buscarTabRole : nil) {
                        NavigationStack { mainTabRoot(tab) }.id(tab.rawValue + String(navigationRevision[tab.rawValue, default: 0]))
                    }
                }
            }
    }
    /// 3.0.0 Alpha 6: las mismas pestañas con Liquid Glass del iPhone, ahora también en iPad (iOS 26+).
    @available(iOS 26.0, *)
    private var nativeTabsWithAccessory: some View {
        nativePhoneTabs
            .tabBarMinimizeBehavior(effectiveReduceMotion ? .never : .onScrollDown) // restored: the bar collapses on scroll with the two side circles; the player stays present (never removed)
            .tabViewBottomAccessory {
                NativeMiniPlayerBar(library: library, accent: accent, open: openPlayer, playerNS: playerNS,
                                    chooseSong: { selectedTab = MainTab.biblioteca.rawValue })
            }
    }
    #endif
    @ViewBuilder private var tabLayout: some View {
        #if compiler(>=6.2)
        if isPadSidebar || IOSOnMac.active {
            splitLayout
        } else if #available(iOS 26.0, *) {
            // iPhone: navegación por pestañas con Liquid Glass.
            nativeTabsWithAccessory
        } else if sizeClass == .regular {
            splitLayout
        } else {
            phoneTabs.background {
                // 0.6.2: el medidor de la barra de pestañas solo se necesita antes de iOS 18;
                // en iOS 18+ la pastilla real va en el inset y este sondeo sobra.
                if #unavailable(iOS 18) { TabBarTopReader(inset: $tabBarInset) }
            }
        }
        #else
        if sizeClass == .regular || IOSOnMac.active {
            splitLayout
        } else {
            phoneTabs.background {
                // 0.6.2: el medidor de la barra de pestañas solo se necesita antes de iOS 18;
                // en iOS 18+ la pastilla real va en el inset y este sondeo sobra.
                if #unavailable(iOS 18) { TabBarTopReader(inset: $tabBarInset) }
            }
        }
        #endif
    }
    #else
    // 3.5.0 Mac: la navegación es siempre la barra lateral (splitLayout) con el reproductor propio al pie.
    private var usesNativeAccessory: Bool { false }
    @ViewBuilder private var tabLayout: some View { splitLayout }
    #endif
    @State private var jump: PlayerJump?
    @State private var tabBarInset: CGFloat = 83
    private func goTo(_ target: PlayerJump) {
        playerPresentation.closeRequested = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            jump = target
        }
    }
    private func jumpArtist(_ name: String) {
        let online = library.currentID.flatMap { library.song(withID: $0) } == nil
        goTo(PlayerJump(name: name, isAlbum: false, online: online, albumTitle: ""))
    }
    private func jumpAlbum(_ song: Song) {
        goTo(PlayerJump(name: song.albumGroupKey, isAlbum: true, online: false, albumTitle: song.album ?? L("Sin álbum")))
    }
    @ViewBuilder private func jumpScreen(_ target: PlayerJump) -> some View {
        let reopen: () -> Void = {
            jump = nil
            // La hoja debe terminar de cerrarse antes de presentar la cubierta del reproductor.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                openPlayer()
            }
        }
        NavigationStack {
            Group {
                if target.online {
                    OnlineArtistScreen(library: library, playback: library.online, name: target.name, accent: accent)
                } else {
                    DetailSongScreen(library: library, title: target.isAlbum ? target.albumTitle : target.name, groupKey: target.name, isAlbum: target.isAlbum,
                                     accent: accent, openPlayer: reopen, delete: { pendingDelete = $0 })
                        .miniPlayerInset()
                }
            }
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cerrar") { jump = nil } } }
        }
        .environment(\.miniPlayerBar, AnyView(miniPlayerView(open: reopen)))
        .tint(accent).preferredColorScheme(.dark)
    }
    var body: some View {
    // 4.0.0 b181: el cuerpo raiz era UNA sola expresion de ~30 modificadores; b179 anadio
    /// .environment y paso del limite del type-checker ("unable to type-check this expression
    /// in reasonable time" en iOS y Mac). Ahora va por etapas con tipo explicito (some View):
    /// mismo orden de modificadores, mismo arbol de vistas, sin cambios visuales.
    let base: some View =         Group {
            if bootReady { tabLayout }
            else { night.ignoresSafeArea() }
        }
        .environment(\.miniPlayerBar, AnyView(miniPlayer))
        .onChange(of: selectedTab) { _, _ in
            Haptics.select()
            Diagnostics.log("TAB \(selectedTab)")
            // 3.0.0 Beta 1: ya NO se bumpa navigationRevision al cambiar de pestaña. Ese bump
            // cambiaba el .id de la pestaña saliente: SwiftUI destruia todo su NavigationStack
            // (y su @State) y lo reconstruia, disparando de nuevo cargas como loadHome de
            // Streaming (24+ operaciones de red y decodificacion de imagenes) en CADA visita:
            // la app se bloqueaba unos segundos al entrar y al salir (su reporte). Las pestañas
            // conservan su estado, como es habitual en iOS.
            jump = nil; editingList = nil; newList = false
        }
        .onChange(of: sidebarSelection) { _, _ in
            jump = nil; editingList = nil; newList = false
        }
        .overlay(alignment: .top) { ImportBanner(accent: accent) }
        .overlay(alignment: .top) {
            if let notice = library.playlistSaveNotice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal, 20).padding(.top, 8)
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .task(id: library.playlistSaveNotice) {
            guard let notice = library.playlistSaveNotice else { return }
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            if library.playlistSaveNotice == notice { library.playlistSaveNotice = nil }
        }
        .sheet(item: $jump) { target in jumpScreen(target) }
        // 0.6.1 (pedido suyo): Cuenta sube desde abajo como hoja con su propia navegación
        // (las mini ventanas abren sus pantallas dentro de la hoja); antes era una pantalla más.
        .sheet(isPresented: $account) {
            NavigationStack {
                MusyxAccountCenter(library: library, accent: accent)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { account = false } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary) }
                                .accessibilityLabel(L("Cerrar"))
                        }
                    }
            }
        }
        .overlay(alignment: .bottom) {
            // 0.6.2: este overlay con medidor solo se usa ANTES de iOS 18. En iOS 18+ la pastilla
            // real va dentro del inset (patrón confirmado por el usuario en Lite) y no hay overlay.
            RadioPresence { radioOn in
                #if os(iOS)
                if #unavailable(iOS 18), sizeClass != .regular, !usesNativeAccessory, library.currentSong != nil || radioOn {
                    miniPlayerView(open: openPlayer)
                        .padding(.bottom, tabBarInset)
                        .ignoresSafeArea(.container, edges: .bottom)
                }
                #else
                if sizeClass != .regular, !usesNativeAccessory, library.currentSong != nil || radioOn {
                    miniPlayerView(open: openPlayer)
                        .padding(.bottom, tabBarInset)
                        .ignoresSafeArea(.container, edges: .bottom)
                }
                #endif
            }
        }

    let chrome: some View = base
            .tint(accent).accentColor(accent).preferredColorScheme(.dark)
        // 4.0.0 b181: propaga el "Reducir movimiento" propio a toda la jerarquia (hijos y hojas).
            .environment(\.appReduceMotion, appReduceMotion)
            .animation(motion, value: accentName)
            .onAppear {
            Diagnostics.log("APP visible")
            if !didSelectStart {
                didSelectStart = true
                selectedTab = "inicio"
                sidebarSelection = MainTab.inicio.rawValue
                // 3.2 beta 2: la barra clásica ya no existe; un valor guardado de versiones anteriores se descarta.
                UserDefaults.standard.removeObject(forKey: "classicBar"); UserDefaults.standard.removeObject(forKey: "tabBar"); UserDefaults.standard.removeObject(forKey: "streaming.integrated")
            }
            KeyboardDismiss.install(); Haptics.warmUp()
            Task { @MainActor in try? await Task.sleep(nanoseconds: 1_000_000_000); KeyboardDismiss.install() }
        }
            .modifier(PlayerPresentation(state: playerPresentation,
                                     library: library, accent: accent, reduceMotion: effectiveReduceMotion, playerNS: playerNS,
                                     goArtist: jumpArtist, goAlbum: jumpAlbum,
                                     delete: { playerPresentation.isOpen = false; pendingDelete = $0 }))

    let sheets: some View = chrome
            .sheet(item: $editingList) { list in PlaylistEditor(library: library, accent: accent, playlist: list) }
            .sheet(isPresented: $newList) { PlaylistEditor(library: library, accent: accent) }
            .alert("Canción duplicada", isPresented: Binding(get: { library.duplicatePrompt != nil }, set: { _ in })) {
            Button("Reemplazar") { library.resolveDuplicate(replace: true) }
            Button("No añadir", role: .cancel) { library.resolveDuplicate(replace: false) }
        } message: { Text(library.duplicatePrompt?.message ?? "") }
            .alert("Musyx", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("Vale", role: .cancel) { library.errorMessage = nil }
        } message: { Text(library.errorMessage ?? "") }
        // 4.0.0 beta 4 rehecho (punto 11): aviso antes de que una canción nueva borre la cola de
        // «A continuación». Tres opciones: Reproducir (la sustituye), Añadir a la cola (la conserva)
        // o Cancelar. La canción se captura al presentar, como en «Canción duplicada».
#if DEBUG && targetEnvironment(simulator)
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("musyxDemo"))) { note in
                switch note.object as? String ?? "" {
                case "player": openPlayer()
                case "settings", "settings-biblioteca": demoSettings = true
                default: break
                }
            }
            .fullScreenCover(isPresented: $demoSettings) { NavigationStack { SettingsView(library: library, accent: accent) } }
#endif
            .alert(L("Solo con Wi-Fi"), isPresented: Binding(get: { library.networkNotice != nil }, set: { if !$0 { library.networkNotice = nil } })) { Button("Vale") { library.networkNotice = nil } } message: { Text(library.networkNotice ?? "") }
            .alert(L("¿Sustituir la cola?"), isPresented: Binding(get: { library.pendingQueueWipe != nil }, set: { if !$0 { library.pendingQueueWipe = nil } })) {
            if let request = library.pendingQueueWipe {
                // b159: «Reproducir» SUSTITUYE la cola (en rojo, como acción destructiva) tanto en streaming como en canciones locales.
                Button(L("Reproducir"), role: .destructive) {
                    library.pendingQueueWipe = nil
                    library.clearUserQueue()
                    if let track = request.onlineTrack { library.performStartOnline(track, list: request.onlineList.isEmpty ? [track] : request.onlineList) }
                    else { library.play(request.song, in: request.list) }
                }
                Button(L("Añadir a la cola")) {
                    library.pendingQueueWipe = nil
                    if let track = request.onlineTrack { library.queueOnline(track, next: false) } else { library.enqueue(request.song) }
                }
            }
            Button(L("Cancelar"), role: .cancel) { library.pendingQueueWipe = nil }
        } message: { Text(L("Tienes canciones en «A continuación». Si reproduces esta, esa cola se sustituirá por la nueva.")) }
            .confirmationDialog("¿Eliminar la copia de Musyx?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            // 3.2.4 (fallo del usuario: «no se puede eliminar una canción»): la canción se captura
            // al PRESENTAR el diálogo. Antes el botón leía pendingDelete al ejecutarse, pero el
            // sistema pone isPresented=false (y con él pendingDelete=nil) ANTES de la acción:
            // el botón Eliminar no hacía nada. Afectaba a TODAS las entradas (lista, Inicio,
            // reproductor), porque todas pasan por este diálogo.
            if let song = pendingDelete {
                Button("Eliminar", role: .destructive) { withAnimation(motion) { library.remove(song) }; pendingDelete = nil }
            }
        } message: { Text("No se modifica el MP3 original. Se quitará de todas las listas.") }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.audio, .movie, .mp3, .mpeg4Audio, .mpeg4Movie], allowsMultipleSelection: true) { result in
            switch result { case .success(let urls): Task { await library.importFiles(urls) }
            case .failure(let error): library.errorMessage = error.localizedDescription }
        }

    #if os(iOS)
    // 4.0.0 beta 4 rehecho (punto 5): selector de origen al importar — Fototeca o Archivos.
    let platform: some View = sheets
            .confirmationDialog(L("Añadir música"), isPresented: $importChooser, titleVisibility: .visible) {
            Button(L("Fototeca")) { photoPickerShown = true }
            Button(L("Archivos")) { importer = true }
            Button(L("Cancelar"), role: .cancel) {}
        }
            .photosPicker(isPresented: $photoPickerShown, selection: $photoItems, maxSelectionCount: 10, matching: .videos)
        // 4.0.0 beta 4 rehecha (build 127): cierre de un solo parámetro — el compilador de Xcode
        // rechazaba aquí la forma de dos parámetros (error «closure argument list expects 1 argument»).
            .onChange(of: photoItems) { items in
            guard !items.isEmpty else { return }
            let current = items; photoItems = []
            Task {
                var urls: [URL] = []
                for item in current {
                    if let received = try? await item.loadTransferable(type: ImportedVideo.self) { urls.append(received.url) }
                }
                if !urls.isEmpty { await library.importFiles(urls) }
            }
        }
    #else
    let platform: some View = sheets
        // Mac: Archivo → Importar música (⌘O) abre el mismo selector, y se pueden soltar archivos sobre la ventana.
            .onReceive(NotificationCenter.default.publisher(for: .musyxImportMusic)) { _ in importer = true }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in await library.importFiles([url]) }
                }
            }
            return true
        }
    #endif

    return platform
        // 3.0.3 Beta 2: cartel de arranque pedido por el usuario — «Cargando canciones…» al abrir
        // la app, por encima de todo, hasta que la preparación REAL de toda la lista termina.
        .overlay {
            if !bootReady {
                ZStack {
                    night.ignoresSafeArea()
                    VStack(spacing: 18) {
                        Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 84, height: 84)
                        ProgressView().tint(.secondary)
                        Text(L("Cargando canciones…")).font(.musixSerif(.subheadline, .semibold)).foregroundStyle(.secondary)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: bootReady)
        .task { await bootPrepare() }
    }
    /// One ordered startup: metadata, saved thumbnails, then the list/queue/index.
    /// No timer and no background metadata pass may invalidate the freshly prepared list.
    private func bootPrepare() async {
        guard !bootReady else { return }
        await library.prepareLibrary()
        while !Task.isCancelled {
            let rev = library.songsRevision
            let all = library.songs
            let sortRaw = UserDefaults.standard.string(forKey: "sort.songs") ?? LibrarySort.az.rawValue
            let fav = UserDefaults.standard.bool(forKey: "songs.favOnly")
            let sort = LibrarySort(rawValue: sortRaw)
            let idxOn = sort == .az || sort == .za
            let data = await Task.detached(priority: .userInitiated) {
                SongScreen.prepareList(songs: all, all: all, query: "", sortRaw: sortRaw, tools: true, fav: fav, indexOn: idxOn)
            }.value
            guard !Task.isCancelled else { return }
            guard library.songsRevision == rev else { continue }
            let cache = SongListCache.sharedAll
            cache.revision = rev; cache.search = ""; cache.sort = sortRaw; cache.tools = true; cache.fav = fav
            cache.songIDs = all.map(\.id); cache.result = data.result; cache.rows = data.rows; cache.items = data.items; cache.queue = data.queue
            cache.finishedPreparing()
            // The first Biblioteca tab switch must not split artist credits and sort
            // all groups while the native tab bar is animating.
            _ = groupData(isAlbum: false)
            _ = groupData(isAlbum: true)
            Diagnostics.log("ARRANQUE lista preparada \(all.count), filas \(data.rows.count)")
            bootReady = true
            return
        }
    }
    private func openPlayer() {
        // 3.2 beta 2: with a live radio as the active source, the mini player and the cards open the radio player.
        playerPresentation.closeRequested = false
        // Keep final layout fixed before the mini-to-player transform starts.
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { playerPresentation.detent = .large }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) { playerPresentation.isOpen = true }
    }
    private func closePlayer() {
        playerPresentation.closeRequested = true
    }
    private func closeNewList() { playlistCloseRequested = true }
    /// Room for the fixed A-Z index on the right, only while a list is sorted A-Z or Z-A.
    private func indexPad(_ sortRaw: String) -> CGFloat {
        // Corrección 2: la barra tiene su propia columna al lado de la lista, ya no tapa las filas;
        // el texto vuelve a tener todo el ancho.
        return 0
    }
    private func matches(_ value: String, _ query: String) -> Bool { query.isEmpty || value.musixContains(query) }
    /// iOS 26+: the system accessory owns both the player and its safe-area space.
    /// Legacy iPhone: reserve space for the single fixed overlay. iPad: draw the existing player.
    /// 2.7.8: el selector "Este dispositivo | Otro dispositivo" va DENTRO del reproductor (PlayerView), no en el mini.
    @ViewBuilder private var miniPlayer: some View {
        // 3.0.0 Alpha 6: en iOS 26+ el accesorio nativo también cubre el iPad; sin él (iOS viejo) el iPad
        // sigue dibujando su propio minirreproductor bajo la barra lateral.
        if sizeClass == .regular, !usesNativeAccessory {
            miniPlayerView(open: openPlayer)
        } else if !usesNativeAccessory {
            // 0.6.2 (fallo suyo SOLO en iOS 18: «has vuelto a subir el puñetero mini reproductor»):
            // en iOS 18+ la pastilla REAL va dentro del safeAreaInset inferior de cada pantalla y el
            // overlay con medidor ya no se usa (tabBarInset sumaba el area segura inferior dos veces
            // y la subia unos 34pt). Mismo patron que el usuario ya confirmo («Vale ya funciona»)
            // en Lite. La pastilla mide 82pt exactos = lo que reservaba el placeholder.
            // Antes de iOS 18, iPad, Mac y el accesorio nativo de iOS 26+ quedan como en 0.6.1.
            #if os(iOS)
            if #available(iOS 18, *) {
                RadioPresence { radioOn in
                    if library.currentSong != nil || radioOn { miniPlayerView(open: openPlayer) }
                }
            } else {
                RadioPresence { radioOn in
                    if library.currentSong != nil || radioOn { Color.clear.frame(height: 82).allowsHitTesting(false) }
                }
            }
            #else
            RadioPresence { radioOn in
                if library.currentSong != nil || radioOn { Color.clear.frame(height: 82).allowsHitTesting(false) }
            }
            #endif
        }
    }
    @ViewBuilder private func miniPlayerView(open: @escaping () -> Void) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            MiniPlayerBar(library: library, accent: accent, open: open)
                .matchedTransitionSource(id: "nowPlaying", in: playerNS)
        } else {
            MiniPlayerBar(library: library, accent: accent, open: open)
        }
    }
    @State private var playlistOrderCache = PlaylistOrderCache()
    private var sortedPlaylists: [Playlist] {
        let input = library.playlists
        if playlistOrderCache.source == input, playlistOrderCache.sort == playlistSort { return playlistOrderCache.result }
        let sort = LibrarySort(rawValue: playlistSort) ?? .oldest
        let result = input.enumerated().sorted {
            sort.precedes($0.element.name, $1.element.name, indexA: $0.offset, indexB: $1.offset)
        }.map(\.element)
        playlistOrderCache.source = input; playlistOrderCache.sort = playlistSort; playlistOrderCache.result = result
        return result
    }
    private func sortedGroupKeys(_ groups: [String: [Song]], isAlbum: Bool) -> [String] {
        let sort = LibrarySort(rawValue: isAlbum ? albumSort : artistSort) ?? .az
        let indices = Dictionary(uniqueKeysWithValues: library.songs.enumerated().map { ($0.element.id, $0.offset) })
        let firstIndices = groups.mapValues { songs in songs.compactMap { indices[$0.id] }.min() ?? 0 }
        return groups.keys.sorted { a, b in
            let firstA = firstIndices[a] ?? 0
            let firstB = firstIndices[b] ?? 0
            let nameA = isAlbum ? (groups[a]?.first?.album ?? "Sin álbum") : a
            let nameB = isAlbum ? (groups[b]?.first?.album ?? "Sin álbum") : b
            return sort.precedes(nameA, nameB, indexA: firstA, indexB: firstB)
        }
    }
    @State private var groupCache = GroupListCache()
    @State private var homeVisit = 0
    @State private var homeRecsCache = HomeRecsCache()
    /// 4.0.0 b199 (BUILD 9): mezclas de descubrimiento «Nuevo para ti» de Inicio (store compartido con Novedades desde b201).
    @ObservedObject private var onlineMixStore = OnlineMixStore.shared
    /// b234 (remodelación de Inicio): lanzamientos y listas por género para las nuevas estanterías.
    @ObservedObject private var novedadesFeed = NovedadesFeed.shared
    /// b234 (mezcla online+local): lo online que ha sonado de verdad, para «Reproducciones recientes».
    @ObservedObject private var onlinePlayHistory = OnlinePlayHistory.shared
    @State private var homeInputsCache = HomeInputsCache()
    private func groupData(isAlbum: Bool) -> (groups: [String: [Song]], keys: [String]) {
        let sortRaw = isAlbum ? albumSort : artistSort
        if let hit = groupCache.entries[isAlbum], hit.revision == library.songsRevision, hit.sort == sortRaw { return (hit.groups, hit.keys) }
        var groups: [String: [Song]] = [:]
        var canonical: [String: String] = [:]
        for song in library.songs {
            if isAlbum { groups[song.albumGroupKey, default: []].append(song) }
            else {
                for artist in ArtistCredit.names(song.displayArtist) {
                    let normalized = ArtistCredit.key(artist)
                    let name = canonical[normalized] ?? artist
                    canonical[normalized] = name
                    groups[name, default: []].append(song)
                }
            }
        }
        let keys = sortedGroupKeys(groups, isAlbum: isAlbum)
        groupCache.entries[isAlbum] = (revision: library.songsRevision, sort: sortRaw, groups: groups, keys: keys)
        return (groups, keys)
    }
    private func groupScreen(isAlbum: Bool, search: Binding<String>) -> some View {
        let data = groupData(isAlbum: isAlbum)
        let groups = data.groups
        let visibleKeys = data.keys.filter { matches($0, search.wrappedValue) }
        let sortRaw = isAlbum ? albumSort : artistSort
        let letterItems = visibleKeys.map { (id: AnyHashable($0), name: isAlbum ? (groups[$0]?.first?.album ?? "Sin álbum") : $0) }
        // 3.0.0 Alpha 11.6: Álbumes lleva las pastillas Reproducir/Aleatorio de la referencia (tocan
        // todas las canciones visibles, función real); Artistas muestra mic + nombre + cheurón.
        // Build the playback list only when a playback button is pressed, not per keystroke.
        let playbackSongs: () -> [Song] = { visibleKeys.flatMap { groups[$0] ?? [] } }
        let gridOn = isAlbum ? albumsGrid : artistsGrid
        // 3.0.0 Alpha 11.7: modo Cuadrícula (opción del menú «...» de la referencia). Misma
        // navegación y datos que la lista; la búsqueda y el raíl A-Z quedan en el modo Lista.
        if gridOn {
            return AnyView(
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        SearchBar(text: search, accent: accent, debounceSearch: true)
                        SavedStreamingShelf(library: library, accent: accent, kind: isAlbum ? .album : .artist, query: search.wrappedValue)
                        if isAlbum && !visibleKeys.isEmpty {
                            HStack(spacing: 12) {
                                Button { let visibleSongs = playbackSongs(); Haptics.select(); library.shuffle = false; if let first = visibleSongs.first { library.play(first, in: visibleSongs) } } label: {
                                    Label("Reproducir", systemImage: "play.fill").font(.subheadline.bold())
                                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                                        .foregroundStyle(accent).modifier(MusixGlass(accent: accent, radius: 16))
                                }.buttonStyle(MusixPressStyle())
                                Button { let visibleSongs = playbackSongs(); Haptics.select(); library.shuffle = true; if let first = visibleSongs.randomElement() { library.play(first, in: visibleSongs) } } label: {
                                    Label("Aleatorio", systemImage: "shuffle").font(.subheadline.bold())
                                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                                        .foregroundStyle(accent).modifier(MusixGlass(accent: accent, radius: 16))
                                }.buttonStyle(MusixPressStyle())
                            }
                        }
                        // 3.2.4 (iPad): en ancho regular, columnas adaptativas con el tamaño de
                        // tarjeta de siempre (álbum ~170, artista ~110) en vez de 2-3 celdas enormes.
                        LazyVGrid(columns: (sizeClass == .regular || IOSOnMac.active)
                                  ? [GridItem(.adaptive(minimum: isAlbum ? 170 : 110), spacing: isAlbum ? 14 : 12)]
                                  : (isAlbum
                                     ? [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
                                     : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]),
                                  spacing: 22) {
                            ForEach(visibleKeys, id: \.self) { key in
                                let songs = groups[key] ?? []
                                NavigationLink {
                                    DetailSongScreen(library: library, title: isAlbum ? (songs.first?.album ?? L("Sin álbum")) : key,
                                                     groupKey: key, isAlbum: isAlbum, accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                        .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                                } label: {
                                    if isAlbum {
                                        VStack(alignment: .leading, spacing: 6) {
                                            CoverView(image: songs.first.flatMap { library.artwork[$0.id] }, size: 172, accent: accent)
                                            Text(songs.first?.album ?? L("Sin álbum")).font(.subheadline.weight(.semibold)).lineLimit(1)
                                            Text(songs.first?.displayArtist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }.frame(maxWidth: .infinity, alignment: .leading)
                                    } else {
                                        VStack(spacing: 8) {
                                            ArtistPhotoView(name: key, songs: songs, fallback: songs.first.flatMap { library.artwork[$0.id] }, size: 110, accent: accent)
                                            Text(key).font(.caption).lineLimit(1)
                                        }.frame(maxWidth: .infinity)
                                    }
                                }.buttonStyle(MusixPressStyle())
                                .contextMenu {
                                    Button { Haptics.select(); library.shuffle = false; if let first = songs.first { library.play(first, in: songs) } } label: { Label("Reproducir", systemImage: "play.fill") }
                                    let groupPin = BiblioPin(kind: isAlbum ? .album : .artist, value: key)
                                    Button { Haptics.tap(); BiblioPins.toggle(groupPin) } label: {
                                        Label(BiblioPins.contains(groupPin) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: BiblioPins.contains(groupPin) ? "pin.slash" : "pin")
                                    }
                                } preview: {
                                    previewCard(image: songs.first.flatMap { library.artwork[$0.id] }, round: !isAlbum,
                                                title: isAlbum ? (songs.first?.album ?? L("Sin álbum")) : key,
                                                subtitle: isAlbum ? (songs.first?.displayArtist ?? "") : LF("%lld canciones", songs.count),
                                                third: isAlbum ? LF("%lld canciones", songs.count) : nil)
                                }
                            }
                        }
                        if groups.isEmpty { Text(L(isAlbum ? "Importa canciones para ver álbumes." : "Importa canciones para ver artistas.")).foregroundStyle(.secondary) }
                    }.padding(16)
                }
                .background(night).navigationTitle(L(isAlbum ? "Álbumes" : "Artistas"))
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { if isAlbum { albumsGrid = false } else { artistsGrid = false } } label: {
                                HStack { Text(L("Lista")); if !gridOn { Image(systemName: "checkmark") } }
                            }
                            Button { if isAlbum { albumsGrid = true } else { artistsGrid = true } } label: {
                                HStack { Text(L("Cuadrícula")); if gridOn { Image(systemName: "checkmark") } }
                            }
                            Divider()
                            LibrarySortOptions(value: isAlbum ? $albumSort : $artistSort)
                        } label: { Image(systemName: "ellipsis") }
                            .accessibilityLabel(L(isAlbum ? "Ordenar álbumes" : "Ordenar artistas"))
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
            )
        }
        return AnyView(AlphaScroller(sortRaw: sortRaw, items: letterItems, accent: accent, jumper: groupJumper, prefixRows: { isAlbum ? 4 : 3 }) {
        List {
            ListJumpProbe(jumper: groupJumper).frame(height: 1).listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear).environment(\.defaultMinListRowHeight, 1)
            SearchBar(text: search, accent: accent, debounceSearch: true).rowCanvas()
            SavedStreamingShelf(library: library, accent: accent, kind: isAlbum ? .album : .artist, query: search.wrappedValue).rowCanvas()
            if isAlbum && !visibleKeys.isEmpty {
                HStack(spacing: 12) {
                    Button { let visibleSongs = playbackSongs(); Haptics.select(); library.shuffle = false; if let first = visibleSongs.first { library.play(first, in: visibleSongs) } } label: {
                        Label("Reproducir", systemImage: "play.fill").font(.subheadline.bold())
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .foregroundStyle(accent).modifier(MusixGlass(accent: accent, radius: 16))
                    }.buttonStyle(MusixPressStyle())
                    Button { let visibleSongs = playbackSongs(); Haptics.select(); library.shuffle = true; if let first = visibleSongs.randomElement() { library.play(first, in: visibleSongs) } } label: {
                        Label("Aleatorio", systemImage: "shuffle").font(.subheadline.bold())
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .foregroundStyle(accent).modifier(MusixGlass(accent: accent, radius: 16))
                    }.buttonStyle(MusixPressStyle())
                }.rowCanvas()
            }
            ForEach(visibleKeys, id: \.self) { key in
                let songs = groups[key] ?? []
                NavigationLink {
                    DetailSongScreen(library: library, title: isAlbum ? (songs.first?.album ?? L("Sin álbum")) : key,
                                     groupKey: key, isAlbum: isAlbum, accent: accent, openPlayer: openPlayer, delete: { pendingDelete = $0 })
                        .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                } label: {
                    HStack(spacing: 14) {
                        if isAlbum { CoverView(image: songs.first.flatMap { library.artwork[$0.id] }, size: 64, accent: accent) }
                        else { ArtistPhotoView(name: key, songs: songs, fallback: songs.first.flatMap { library.artwork[$0.id] }, size: 64, accent: accent) }
                        if isAlbum {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(songs.first?.album ?? L("Sin álbum")).font(.musixSerif(.headline, .semibold)).lineLimit(2)
                                Text(songs.first?.displayArtist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } else {
                            Text(key).font(.musixSerif(.headline, .semibold)).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }.padding(.vertical, 6).padding(.trailing, indexPad(sortRaw))
                }.rowCanvas()
                .contextMenu {
                    Button { Haptics.select(); library.shuffle = false; if let first = songs.first { library.play(first, in: songs) } } label: { Label("Reproducir", systemImage: "play.fill") }
                    let groupPin = BiblioPin(kind: isAlbum ? .album : .artist, value: key)
                    Button { Haptics.tap(); BiblioPins.toggle(groupPin) } label: {
                        Label(BiblioPins.contains(groupPin) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: BiblioPins.contains(groupPin) ? "pin.slash" : "pin")
                    }
                } preview: {
                    previewCard(image: songs.first.flatMap { library.artwork[$0.id] }, round: !isAlbum,
                                title: isAlbum ? (songs.first?.album ?? L("Sin álbum")) : key,
                                subtitle: isAlbum ? (songs.first?.displayArtist ?? "") : LF("%lld canciones", songs.count),
                                third: isAlbum ? LF("%lld canciones", songs.count) : nil)
                }
            }
            if groups.isEmpty { Text(L(isAlbum ? "Importa canciones para ver álbumes." : "Importa canciones para ver artistas.")).foregroundStyle(.secondary).rowCanvas() }
        }.canvas().offlineLoading().scrollIndicators(LibrarySort(rawValue: sortRaw) == .az || LibrarySort(rawValue: sortRaw) == .za ? .hidden : .automatic)
        }.navigationTitle(L(isAlbum ? "Álbumes" : "Artistas"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        // 3.0.0 Alpha 11.7: «Lista / Cuadrícula» de la referencia (modo real y persistente).
                        Button { if isAlbum { albumsGrid = false } else { artistsGrid = false } } label: {
                            HStack { Text(L("Lista")); if !gridOn { Image(systemName: "checkmark") } }
                        }
                        Button { if isAlbum { albumsGrid = true } else { artistsGrid = true } } label: {
                            HStack { Text(L("Cuadrícula")); if gridOn { Image(systemName: "checkmark") } }
                        }
                        Divider()
                        LibrarySortOptions(value: isAlbum ? $albumSort : $artistSort)
                    } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel(L(isAlbum ? "Ordenar álbumes" : "Ordenar artistas"))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer })
    }
}

struct DetailSongScreen: View {
    @ObservedObject var library: MusicLibrary
    /// 3.2 beta 5: retrato verificado del artista para la cabecera de su página (si ya está resuelto).
    @ObservedObject private var photoStore = ArtistPhotoStore.shared
    /// 3.0.0 Alpha 11.6: reacciona a «Fijar artista» (misma clave que Biblioteca).
    @AppStorage("biblio.pins") private var pinsRaw = ""
    let title: String
    var favorites = false
    var playlistID: UUID?
    var groupKey: String?
    var isAlbum = false
    /// 3.0.0 Alpha 11.1: símbolo grande de cabecera para las listas inteligentes de Inicio.
    var headerSymbol: String? = nil
    let accent: Color
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    /// 3.0.0 Alpha 11.8: filtros de metadatos reales para las nuevas categorías de Biblioteca.
    var genre: String? = nil
    var composer: String? = nil
    var videosOnly = false
    @State private var search = ""
    private var songs: [Song] {
        if favorites { return library.songs.filter { $0.favorite == true } }
        if videosOnly { return library.songs.filter { $0.isVideo == true } }
        if let genre { return library.songs.filter { $0.genre == genre } }
        if let composer { return library.songs.filter { $0.composer == composer } }
        if let playlist = library.playlists.first(where: { $0.id == playlistID }) {
            return playlist.songIDs.compactMap { library.song(withID: $0) }
        }
        return library.songs.filter { song in
            if isAlbum { return ArtistCredit.key(song.albumGroupKey) == ArtistCredit.key(groupKey ?? "") }
            guard let groupKey else { return false }
            return ArtistCredit.names(song.displayArtist).contains { ArtistCredit.key($0) == ArtistCredit.key(groupKey) }
        }
    }
    /// Página de artista (no álbum, no playlist/género/compositor/vídeos/favoritos): la cabecera puede
    /// usar su retrato verificado en lugar de una carátula.
    private var isArtistPage: Bool {
        groupKey != nil && !isAlbum && playlistID == nil && genre == nil && composer == nil && !videosOnly && !favorites
    }
    private var headerArt: UIImage? {
        if let playlistID, let image = library.fullPlaylistArtwork(for: playlistID) { return image }
        if isArtistPage, let groupKey, let photo = photoStore.images[ArtistCredit.key(groupKey)] { return photo }
        for song in songs { if let image = library.fullArtwork(for: song.id) ?? library.artwork[song.id] { return image } }
        return nil
    }
    /// 3.0.0 Alpha 11: la cabecera solo lleva el artista en acento; el recuento va bajo la lista.
    private var subtitle: String {
        if groupKey != nil && isAlbum, let artist = songs.first?.displayArtist { return artist }
        return ""
    }
    /// 2.6.8: on an artist page, the artist's albums as a tappable strip, so the album is always one tap away
    /// even when the songs credit several artists.
    private var artistAlbums: [(key: String, title: String, cover: UIImage?)] {
        guard groupKey != nil, !isAlbum else { return [] }
        var order: [String] = []
        var titles: [String: String] = [:]
        var firstSong: [String: Song] = [:]
        for song in songs {
            guard let album = song.album, !album.isEmpty else { continue }
            let key = song.albumGroupKey
            if titles[key] == nil { order.append(key); titles[key] = album; firstSong[key] = song }
        }
        return order.map { key in (key, titles[key] ?? "", firstSong[key].flatMap { library.artwork[$0.id] }) }
    }
    private var albumStrip: AnyView? {
        let albums = artistAlbums
        guard !albums.isEmpty else { return nil }
        return AnyView(
            VStack(alignment: .leading, spacing: 8) {
                Text("Álbumes").font(.musixSerif(.headline, .semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(albums.enumerated()), id: \.offset) { pair in
                            let item = pair.element
                            NavigationLink {
                                DetailSongScreen(library: library, title: item.title, groupKey: item.key, isAlbum: true,
                                                 accent: accent, openPlayer: openPlayer, delete: delete)
                                    .miniPlayerInset()
                            } label: {
                                VStack(spacing: 6) {
                                    CoverView(image: item.cover, size: 92, accent: accent)
                                    Text(item.title).font(.caption).foregroundStyle(.primary).lineLimit(1).frame(width: 96)
                                }
                            }.buttonStyle(MusixPressStyle()).accessibilityLabel(L("Ver álbum ") + item.title)
                        }
                    }.padding(.vertical, 2)
                }
            }.padding(.vertical, 6)
        )
    }
    /// 3.0.0 Alpha 11: «Artistas destacados» bajo las listas de reproducción y favoritos,
    /// círculos que abren la página de cada artista, como en las capturas.
    private var artistStrip: AnyView? {
        guard playlistID != nil || favorites else { return nil }
        var order: [String] = []
        var seen = Set<String>()
        for song in songs {
            for name in ArtistCredit.names(song.displayArtist) {
                let key = ArtistCredit.key(name)
                if !name.isEmpty && seen.insert(key).inserted { order.append(name) }
            }
        }
        guard !order.isEmpty else { return nil }
        return AnyView(
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Artistas destacados")).font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(order, id: \.self) { name in
                            NavigationLink {
                                DetailSongScreen(library: library, title: name, groupKey: name, isAlbum: false,
                                                 accent: accent, openPlayer: openPlayer, delete: delete).miniPlayerInset()
                            } label: {
                                VStack(spacing: 8) {
                                    ArtistPhotoView(name: name, songs: songs, fallback: songs.first(where: { ArtistCredit.names($0.displayArtist).contains(name) }).flatMap({ library.artwork[$0.id] }), size: 84, accent: accent, micPlaceholder: true)
                                    Text(name).font(.caption).foregroundStyle(.primary).lineLimit(1)
                                }.frame(width: 88)
                            }.buttonStyle(MusixPressStyle())
                        }
                    }.padding(.vertical, 2)
                }
            }.padding(.vertical, 8)
        )
    }
    var body: some View {
        SongScreen(library: library, title: title, songs: songs, search: $search, accent: accent, playlistID: playlistID, openPlayer: openPlayer, delete: delete,
                   headerImage: headerArt, headerOnlineURL: playlistID.flatMap { library.playlistOnlineArtworkURL(for: $0) }, headerRound: groupKey != nil && !isAlbum, headerSubtitle: subtitle, showHeader: true, albumStrip: albumStrip,
                   numbered: isAlbum, bottomStrip: artistStrip, headerSymbol: headerSymbol)
            .offlineLoading()
            // 3.2 beta 5: en la página de un artista se inicia la resolución de su retrato real y se
            // protege su clave de la caché en memoria mientras la cabecera lo muestra.
            .task {
                if isArtistPage, let groupKey { ListeningStats.shared.recordArtistVisit(groupKey); _ = photoStore.image(forArtist: groupKey, songs: songs) }
            }
            .onAppear { if isArtistPage, let groupKey { photoStore.setActive(ArtistCredit.key(groupKey), true) } }
            .onDisappear { if isArtistPage, let groupKey { photoStore.setActive(ArtistCredit.key(groupKey), false) } }
            // 3.0.0 Alpha 11.6: «Fijar artista» real en las páginas de artista (referencia). Sin
            // Favorito/Editar/Eliminar de artista ni «Crear Station»: MusiX no los tiene y no se fingen.
            .toolbar {
                // 3.0.0 Alpha 11.8: también se fijan álbumes y playlists (la referencia los ancla igual
                // que los artistas; la forma en Biblioteca cambia según el tipo).
                if let groupKey, !isAlbum {
                    let pin = BiblioPin(kind: .artist, value: groupKey)
                    // 0.6.2 (pedido suyo: «con un artista en el Offline puedes elegir si ver la
                    // versión Offline con tus canciones o la online»): la antena abre la versión
                    // online del mismo artista; la vuelta está en la propia página online.
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink { OnlineArtistScreen(library: library, playback: library.online, name: groupKey, accent: accent) } label: {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                        }.accessibilityLabel(L("Ver versión online"))
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { Haptics.select(); withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { BiblioPins.toggle(pin) } } label: {
                            Image(systemName: BiblioPins.parse(pinsRaw).contains(pin) ? "pin.fill" : "pin")
                        }.accessibilityLabel(BiblioPins.parse(pinsRaw).contains(pin) ? L("Quitar fijado") : L("Fijar artista"))
                    }
                } else if let groupKey, isAlbum {
                    let pin = BiblioPin(kind: .album, value: groupKey)
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { Haptics.select(); withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { BiblioPins.toggle(pin) } } label: {
                            Image(systemName: BiblioPins.parse(pinsRaw).contains(pin) ? "pin.fill" : "pin")
                        }.accessibilityLabel(BiblioPins.parse(pinsRaw).contains(pin) ? L("Quitar fijado") : L("Fijar álbum"))
                    }
                } else if let playlistID {
                    let pin = BiblioPin(kind: .playlist, value: playlistID.uuidString)
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { Haptics.select(); withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { BiblioPins.toggle(pin) } } label: {
                            Image(systemName: BiblioPins.parse(pinsRaw).contains(pin) ? "pin.fill" : "pin")
                        }.accessibilityLabel(BiblioPins.parse(pinsRaw).contains(pin) ? L("Quitar fijado") : L("Fijar lista"))
                    }
                }
            }
    }
}

/// Remembers the last sorted/filtered list so the screen does not re-sort the library on every redraw.
final class SongListCache: ObservableObject {
    @Published private(set) var generation = 0
    /// Publish only AFTER all arrays and keys belong to the same preparation.
    func finishedPreparing() { generation &+= 1 }
    /// 3.0.0 Beta 1 (build 59): instancia UNICA persistente para la pantalla «todas las
    /// canciones» (pestana Canciones y filas Canciones/Toda la musica de Biblioteca). Antes la
    /// cache vivia en el @State del SongScreen: al entrar por Biblioteca (push/pop) se destruia
    /// y cada visita reordenaba y reconstruia la lista entera — «carga cada vez que se mete».
    /// Su validez se apoya en songsRevision, que sube en CUALQUIER cambio de la biblioteca
    /// (importar, borrar, editar, favorito, metadatos): nunca muestra una lista vieja.
    static let sharedAll = SongListCache()
    var revision = -1
    var search = ""
    var sort = ""
    var tools = false
    var fav = false
    /// Identidad de la lista por SECUENCIA DE IDs: comparar Songs completos (todos los strings)
    /// en cada reevaluacion era el coste oculto de «Canciones» durante la precarga de caratulas.
    var songIDs: [UUID] = []
    var result: [Song] = []
    /// Filas y elementos del indice A-Z memoizados junto con la lista (misma clave).
    var rows: [SongScreen.DisplayRow] = []
    var items: [(id: AnyHashable, name: String)] = []
    /// Cola de reproduccion coherente con la misma clave (la leen las filas Equatable al tocarse,
    /// asi siempre ven la cola actual sin formar parte de la igualdad).
    var queue: [Song] = []
}
final class PlaylistOrderCache {
    var source: [Playlist] = []
    var sort = ""
    var result: [Playlist] = []
}
final class BuscarHitsCache {
    var revision = -1
    var query = ""
    var songs: [Song] = []
    var artists: [String] = []
    var albums: [String] = []
    var genresRevision = -1
    var genres: [String] = []
}
final class GroupListCache {
    var entries: [Bool: (revision: Int, sort: String, groups: [String: [Song]], keys: [String])] = [:]
}

/// 3.0.0 Beta 2 (build 68): caché de las tarjetas de álbumes y del mix diario de Inicio, mismo
/// patrón que GroupListCache: solo recalcula cuando cambian la biblioteca/favoritos (songsRevision),
/// las estadísticas (nº de pistas y segundos totales) o el día. En renders repetidos el coste es
/// comparar la clave (totalSeconds suma los doubles de las pistas con stats, O(nº de pistas)).
final class HomeInputsCache {
    var revision = -1
    var visit = -1
    var favorites: [Song] = []
    var top: [Song] = []
    var neverPlayed: [Song] = []
    /// 4.0.0 beta 4 rehecho (punto 6): géneros reales de la biblioteca con una canción de muestra.
    var genreReps: [(String, Song)] = []
    /// b234: los 3 géneros más presentes (misma función determinista que usa la carga del feed), para
    /// que las estanterías por género de Inicio no reescaneen la biblioteca en cada render.
    var topGenres: [String] = []
}
final class HomeRecsCache {
    var revision = -1
    var day = -1
    var visit = -1
    var tasteKey = ""
    var tasteA: [OnlineTrack] = []
    var tasteB: [OnlineTrack] = []
    var albumRecs: [(key: String, album: String, artist: String, artworkSong: Song?)] = []
    var dailyMix: [Song] = []
    /// b144: tarjetas rotativas de «Recomendado para ti».
    var extra: [RecCard] = []
    /// 4.0.0 b199 (BUILD 9): estanterías de mezclas estilo Spotify (muchas, no solo cuatro).
    var artistMixes: [RecCard] = []
    var genreMixes: [RecCard] = []
    var specialMixes: [RecCard] = []
}
enum BackdropCache {
    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 12; return c }()
    /// A 24 px copy of the cover, stretched and smoothed as the player backdrop. Replaces a live full-screen blur.
    static func tiny(id: UUID, source: UIImage) -> UIImage {
        let key = (id.uuidString + "-" + String(UInt(bitPattern: ObjectIdentifier(source).hashValue))) as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let side: CGFloat = 24
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let longest = max(1, min(source.size.width, source.size.height))
        let scale = side / longest
        let drawSize = CGSize(width: source.size.width * scale, height: source.size.height * scale)
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            source.draw(in: CGRect(x: (side - drawSize.width) / 2, y: (side - drawSize.height) / 2, width: drawSize.width, height: drawSize.height))
        }
        cache.setObject(image, forKey: key)
        return image
    }
    /// 4.0.0 beta 4 rehecho (punto 6): el fondo ambiente con la copia de 24 px se veía «HIPER
    /// borrosa» y fea (su reporte). Ahora se desenfoca de verdad UNA vez por carátula (gaussiano
    /// sobre una copia de 96 px, guardado en caché): suave como la app de referencia, sin blur en
    /// vivo ni coste por frame.
    static func blurred(id: UUID, source: UIImage) -> UIImage {
        blurred(key: "blur-" + id.uuidString, source: source)
    }
    /// 4.0.0 beta 4 rehecho (punto 12): variante sin id de canción (cabecera de álbum, que solo
    /// tiene la imagen). Clave por identidad del UIImage.
    static func blurred(source: UIImage) -> UIImage {
        blurred(key: "blur-src", source: source)
    }
    private static func blurred(key base: String, source: UIImage) -> UIImage {
        let key = (base + "-" + String(UInt(bitPattern: ObjectIdentifier(source).hashValue))) as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let side: CGFloat = 96
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let longest = max(1, min(source.size.width, source.size.height))
        let scale = side / longest
        let drawSize = CGSize(width: source.size.width * scale, height: source.size.height * scale)
        let small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            source.draw(in: CGRect(x: (side - drawSize.width) / 2, y: (side - drawSize.height) / 2, width: drawSize.width, height: drawSize.height))
        }
        #if canImport(UIKit)
        guard let cgInput = small.cgImage else { cache.setObject(small, forKey: key); return small }
        let ci = CIImage(cgImage: cgInput)
        let clamped = ci.clampedToExtent()
        let filtered = clamped.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 16]).cropped(to: ci.extent)
        guard let cg = CIContext().createCGImage(filtered, from: ci.extent) else { cache.setObject(small, forKey: key); return small }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key)
        return image
        #else
        cache.setObject(small, forKey: key)
        return small
        #endif
    }
}

/// Hojas que una fila puede pedir al SongScreen (escribe su @State; una copia antigua del
/// cierre sigue escribiendo el estado actual, por eso no forma parte de la igualdad de la fila).
enum SongRowSheet { case share(URL), edit, album, info, lyrics }

/// 3.0.0 Beta 1 (build 62): fila de cancion como vista Equatable con `.equatable()`. Las List de
/// SwiftUI procesan TODAS las filas en cada transaccion (metadatos de seguimiento de cambios; en
/// builds Debug — como las que se ejecutan desde Xcode — llegan a dibujar cada fila aunque no se
/// vea): con ~960 canciones eso son segundos al entrar en la lista. Con la fila Equatable, las
/// filas sin cambios se saltan ese trabajo. Contenido, gestos, menus y acciones: identicos.
/// 4.0.0 beta 4 rehecho (punto 13): fondo animado de la fila que suena. Usa la copia desenfocada
/// en caché (sin blur en vivo) con un vaivén lento a 15 fps máximo; solo existe en la fila activa.
private struct SongRowView: View, Equatable {
    /// 3.0.0 Beta 2 (build 71): la fila YA NO OBSERVA la biblioteca (en 2.9.5 las filas eran
    /// parte del body de la pantalla y no se suscribian solas; al separarlas en una vista propia
    /// cada fila quedo suscrita a TODAS las publicaciones: lotes de caratulas, «sonando», favorito,
    /// cola... y cada publicacion redibuja la vista observada AUNQUE sea Equatable, porque el
    /// Equatable solo filtra las reevaluaciones que vienen del padre). Ahora la fila recibe
    /// VALORES (caratula, si es la que suena, si suena) y solo se redibuja la fila cuyo valor
    /// cambia. Los menus NO se congelan: su contenido se construye al ABRIR el menu o la
    /// pulsacion larga, leyendo la biblioteca en ese momento.
    let library: MusicLibrary
    let cache: SongListCache
    let artwork: UIImage?
    let isCurrent: Bool
    let isPlaying: Bool
    let song: Song
    /// b223 (punto 6, «hay que darle dos veces a favorito»): la fila es Equatable y `song` es una
    /// COPIA vieja (la lista cachea filas), así que leer library.isFav(song) dentro del body no se
    /// reevaluaba al pulsar la estrella: la mini estrella no salía hasta que otra cosa redibujaba la
    /// fila. El favorito entra ahora como VALOR comparado (como isCurrent o isPlaying): al primer
    /// toque cambia la entrada y SwiftUI redibuja SOLO esa fila.
    let fav: Bool
    let flat: Int
    let numbered: Bool
    let selecting: Bool
    let isSelected: Bool
    let accent: Color
    let playlistID: UUID?
    let delete: (Song) -> Void
    let toggleSelection: (UUID) -> Void
    let openSheet: (SongRowSheet, Song) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    /// b157: destello sutil al tocar la canción (fondo del acento y un 1,5 % de escala).
    @State private var tapPulse = false
    private func pulse() {
        guard !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.12)) { tapPulse = true }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            withAnimation(.easeInOut(duration: 0.4)) { tapPulse = false }
        }
    }

    /// Igualdad por lo que AFECTA al dibujo de la fila. Los cierres (delete/toggleSelection/openSheet)
    /// solo escriben @State del padre: una copia antigua escribe el estado actual igualmente.
    /// La cola se lee de `cache` en el momento del toque, asi que tampoco entra en la igualdad.
    static func == (a: SongRowView, b: SongRowView) -> Bool {
        // b225 (causa real de «favorito sigue pidiendo 2 toques»): b223 metió `fav` como valor de
        // entrada pero se olvidó compararlo aquí, así que la fila seguía sin redibujarse al primer
        // toque. Con `a.fav == b.fav` la estrella mini sale al PRIMER toque.
        a.song == b.song && a.fav == b.fav && a.flat == b.flat && a.numbered == b.numbered &&
        a.selecting == b.selecting && a.isSelected == b.isSelected &&
        a.accent == b.accent && a.playlistID == b.playlistID &&
        a.library === b.library && a.cache === b.cache && a.artwork === b.artwork &&
        a.isCurrent == b.isCurrent && a.isPlaying == b.isPlaying
    }

    var body: some View {
        HStack(spacing: 12) {
            Button { if selecting { toggleSelection(song.id) } else { Haptics.tap(); pulse(); library.requestPlay(song, in: cache.queue) } } label: {
                HStack(spacing: 12) {
                    if selecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(accent).font(.title3)
                    } else if numbered {
                        Text("\(flat + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .leading)
                    }
                    // 0.5.7 («streaming guardado en biblioteca sin carátula»): una referencia online
                    // no tiene arte local; la fila cae a su carátula online (como la cola desde 0.5.4).
                    OnlineCover(url: song.onlineTrack?.artworkURL, image: artwork, size: 52, accent: accent, fallbackURL: song.onlineTrack?.ytThumbFallback)
                        // 3.0.0 Alpha 11.6: las barras de «sonando» van DENTRO de la caratula, abajo a la
                        // izquierda, como en la fila sonando de la referencia (antes al final de la fila).
                        .overlay(alignment: .bottomLeading) {
                            if isCurrent {
                                PlayingBars(isPlaying: isPlaying, accent: accent)
                                    .padding(2).background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6)).padding(3)
                            }
                        }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            explicitTitle(song).font(.headline).foregroundStyle(.primary).lineLimit(2)
                        }
                        Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }; Spacer(minLength: 0)
                    if fav { Image(systemName: "star.fill").foregroundStyle(accent).font(.caption).transition(.scale.combined(with: .opacity)) }
                }.padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(MusixPressStyle())
            if !selecting {
                Menu { SongRowView.menuContent(library: library, song: song, reduceMotion: reduceMotion, playlistID: playlistID, delete: delete, openSheet: openSheet) } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.secondary)
                        .frame(width: 40, height: 48).contentShape(Rectangle())
                }.accessibilityLabel(L("Opciones de la canción"))
            }
        }
        .background(accent.opacity(tapPulse ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 12))
        .scaleEffect(tapPulse ? 0.985 : 1)
        // 4.0.0 beta 4 rehecho (punto 13): la fila que suena lleva el fondo del reproductor — la
        // carátula desenfocada moviéndose despacito detrás. Solo la fila activa lo dibuja.
    }

    /// El menu de la fila (puntos) y del gesto de pulsacion larga: UN solo contenido, como antes.
    @ViewBuilder static func menuContent(library: MusicLibrary, song: Song, reduceMotion: Bool, playlistID: UUID?, delete: @escaping (Song) -> Void, openSheet: @escaping (SongRowSheet, Song) -> Void) -> some View {
        ControlGroup {
            Button(library.isFav(song) ? L("Quitar favorito") : L("Favorito"), systemImage: library.isFav(song) ? "star.fill" : "star") { withAnimation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.6)) { library.toggleFavorite(song) } }
            if let url = library.shareFileURL(for: song) {
                Button("Exportar", systemImage: "square.and.arrow.up") { openSheet(.share(url), song) }
            }
        }
        Button("Editar canción", systemImage: "pencil") { openSheet(.edit, song) }
        Menu("Añadir a lista") { ForEach(library.playlists) { list in Button(list.name) { library.add(song, to: list.id) } } }
        Button("Reproducir siguiente", systemImage: "text.line.first.and.arrowtriangle.forward") { library.playNext(song) }
        if let album = song.album, !album.isEmpty {
            Button { openSheet(.album, song) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Ir al álbum", systemImage: "square.stack")
                    Text(album).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if let artistName = ArtistCredit.names(song.displayArtist).first {
            let artistPin = BiblioPin(kind: .artist, value: artistName)
            Button { Haptics.tap(); BiblioPins.toggle(artistPin) } label: {
                Label(BiblioPins.contains(artistPin) ? L("Dejar de fijar artista") : L("Fijar artista"), systemImage: BiblioPins.contains(artistPin) ? "pin.slash" : "pin")
            }
        }
        if let album = song.album, !album.isEmpty {
            let albumPin = BiblioPin(kind: .album, value: song.albumGroupKey)
            Button { Haptics.tap(); BiblioPins.toggle(albumPin) } label: {
                Label(BiblioPins.contains(albumPin) ? L("Dejar de fijar álbum") : L("Fijar álbum"), systemImage: BiblioPins.contains(albumPin) ? "pin.slash" : "pin")
            }
        }
        let songPin = MainActor.assumeIsolated { BiblioPins.songPin(song) }
        Button { Haptics.tap(); BiblioPins.toggle(songPin) } label: {
            Label(BiblioPins.contains(songPin) ? L("Dejar de fijar canción") : L("Fijar canción"), systemImage: BiblioPins.contains(songPin) ? "pin.slash" : "pin")
        }
        Button("Ver canción", systemImage: "info.circle") { openSheet(.info, song) }
        Button("Letras", systemImage: "text.alignleft") { openSheet(.lyrics, song) }
        Button("Añadir a la cola", systemImage: "text.badge.plus") { library.enqueue(song) }
        Button(library.playBias[song.id] == 1 ? L("Reproducir más ✓") : L("Reproducir más"), systemImage: "plus.circle") { Haptics.tap(); library.biasSong(song, 1) }
        Button(library.playBias[song.id] == -1 ? L("Reproducir menos ✓") : L("Reproducir menos"), systemImage: "minus.circle") { Haptics.tap(); library.biasSong(song, -1) }
        if let reference = song.onlineTrack { Button("Descargar", systemImage: "arrow.down.circle") { library.downloadOnline(reference) } }
        if let playlistID { Button("Quitar de esta lista") { library.remove(song, from: playlistID) } }
        Button("Eliminar de Musyx", role: .destructive) { delete(song) }
    }
}

struct SongScreen: View {
    @ObservedObject var library: MusicLibrary
    let title: String
    let songs: [Song]
    @Binding var search: String
    let accent: Color
    var playlistID: UUID?
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    var allowsLibraryTools = false
    var headerImage: UIImage? = nil
    @State private var albumTint: Color?
    /// 0.6.2: respaldo online de la carátula de cabecera (listas con canciones solo online).
    var headerOnlineURL: URL? = nil
    var headerRound = false
    var headerSubtitle: String? = nil
    var showHeader = false
    /// 2.6.8: optional strip (the artist's albums) shown under the search bar.
    var albumStrip: AnyView? = nil
    /// 3.0.0 Alpha 11: los álbumes numeran sus pistas, como en las capturas de referencia.
    var numbered = false
    /// 3.0.0 Alpha 11: franja opcional al final de la lista («Artistas destacados» de una lista).
    var bottomStrip: AnyView? = nil
    /// 3.0.0 Alpha 11.1: símbolo grande en la cabecera (listas inteligentes), como en las capturas.
    var headerSymbol: String? = nil
    /// 3.0.0 Beta 1 (build 59): si no es nil, esta pantalla usa esa cache compartida en lugar de
    /// la local de @State. Solo la pasa tabRoot(.songs): la lista «todas las canciones».
    var sharedCache: SongListCache? = nil
    @AppStorage("sort.songs") private var songSort = LibrarySort.az.rawValue
    /// 3.0.0 Alpha 11.7: filtro «Favoritos» del menú «...» de Canciones (referencia).
    @AppStorage("songs.favOnly") private var favOnly = false
    @State private var selecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var confirmBatchDelete = false
    @State private var pendingBatchDelete: [Song] = []
    private var selectedSongs: [Song] { songs.filter { selectedIDs.contains($0.id) } }
    private func finishSelection() { selecting = false; selectedIDs = [] }
    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @State private var playPulse = false
    @State private var shufflePulse = false
    @State private var editSong: Song?
    @State private var lyricsSong: Song?
    /// 3.0.0 Alpha 11.7: hoja de compartir para «Exportar» (referencia); comparte el archivo real.
    @State private var shareItems: ShareItems?
    /// 3.0.0 Alpha 11.8: hojas de «Ver canción» (info) e «Ir al álbum» del menú contextual (puntos 5-6).
    @State private var infoSong: Song?
    @State private var albumSong: Song?
    /// 3.0.0 Alpha 11.6: en las pantallas de detalle la referencia no muestra buscador, pero la
    /// búsqueda EXISTÍA en MusiX y se conserva: se abre con la lupa de la barra superior.
    @State private var showDetailSearch = false
    @StateObject private var listCache = SongListCache()
    @ObservedObject private var sharedListCache = SongListCache.sharedAll
    @State private var showMix = false
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var jumper = ListJumpController()
    private var activeCache: SongListCache { sharedCache ?? listCache }
    private var filtered: [Song] {
        // Keep the last complete snapshot while the cancellable preparation task
        // computes the next query. Never replace the mounted search field.
        activeCache.result
    }
    /// 3.0.0 Alpha 11.7: el filtro de favoritos solo se aplica donde el menú «...» lo ofrece (Canciones).
    private func applyFavFilter(_ list: [Song]) -> [Song] { favOnly && allowsLibraryTools ? list.filter { $0.favorite == true } : list }
    private func computeFiltered() -> [Song] { applyFavFilter(sortedSongs(matching: search)) }
    /// 3.0.0 Alpha 11.4: filas de la lista con cabeceras de letra (#, A, B…) entre grupos cuando el
    /// orden es A-Z/Z-A, como en la captura de «Canciones» de la referencia.
    struct DisplayRow: Identifiable, Equatable { let id: String; let header: String?; let song: Song?; let flat: Int }
    private static func buildRows(_ list: [Song], indexOn: Bool, searching: Bool) -> [DisplayRow] {
        guard indexOn, !searching else {
            return list.enumerated().map { DisplayRow(id: $0.element.id.uuidString, header: nil, song: $0.element, flat: $0.offset) }
        }
        var rows: [DisplayRow] = []
        var seen = Set<String>()
        for (index, song) in list.enumerated() {
            let letter = AlphaKey.letter(song.displayTitle)
            if seen.insert(letter).inserted {
                rows.append(DisplayRow(id: "header-" + letter, header: letter, song: nil, flat: index))
            }
            rows.append(DisplayRow(id: song.id.uuidString, header: nil, song: song, flat: index))
        }
        return rows
    }
    private var displayRows: [DisplayRow] {
        // Las filas se construyen SOLO cuando cambia la lista (dentro de `filtered`), no en cada
        // reevaluacion del body: con las pestañas persistentes el body se reevalua en segundo plano.
        _ = filtered
        // 3.0.0 Beta 1 (build 59 fix): leer la cache ACTIVA. En la build 59 se quedo `listCache`
        // aqui: `filtered` escribia en la compartida y la lista leia la local (vacia) — la
        // pantalla «sabia» las canciones pero no pintaba ninguna fila (su reporte).
        return activeCache.rows
    }
    private var scrollerItems: [(id: AnyHashable, name: String)] {
        _ = filtered
        return activeCache.items
    }
    private func sortedSongs(matching query: String) -> [Song] {
        let matches = songs.filter { query.isEmpty || $0.title.musixContains(query) || $0.artist.musixContains(query) || ($0.album ?? "").musixContains(query) }
        guard allowsLibraryTools else { return matches }
        let indices = Dictionary(uniqueKeysWithValues: library.songs.enumerated().map { ($0.element.id, $0.offset) })
        let sort = LibrarySort(rawValue: songSort) ?? .oldest
        return matches.sorted { sort.precedes($0.displayTitle, $1.displayTitle, indexA: indices[$0.id] ?? 0, indexB: indices[$1.id] ?? 0) }
    }
    /// 2.6.3: searching only filters what you SEE. The playback queue is always the whole list (same order, no search text).
    private var queueList: [Song] { search.isEmpty ? filtered : applyFavFilter(sortedSongs(matching: "")) }
    private var indexOn: Bool {
        guard allowsLibraryTools else { return false }
        let sort = LibrarySort(rawValue: songSort)
        return sort == .az || sort == .za
    }
    /// 3.0.0 Beta 2 (build 68): puerta de preparación pedida por el usuario. Si la caché de la lista
    /// está fría (primera entrada o tras un cambio de biblioteca), se ve PRIMERO el cartel
    /// «Cargando canciones…» y la cuenta pesada (ordenar miles de canciones, filas e índice A-Z) se
    /// hace DESPUÉS en segundo plano; antes se hacía dentro del body en el primer frame y la pantalla
    /// se congelaba al entrar. Con la caché caliente no hay cartel: entra directo.
    private var cacheWarm: Bool {
        let cache = activeCache
        return cache.revision == library.songsRevision && cache.search == search && cache.sort == songSort
            && cache.tools == allowsLibraryTools && cache.fav == favOnly
            && (sharedCache != nil || cache.songIDs == songs.map(\.id))
    }
    var body: some View {
        PhaseProbe(marker: "LISTA") {
            if activeCache.revision < 0 { preparingBody } else { listBody }
        }
        .task(id: preparationKey) { await prepare() }
    }
    private var preparingBody: some View {
        ZStack {
            night.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 84, height: 84)
                ProgressView().tint(.secondary)
                Text(L("Cargando canciones…")).font(.musixSerif(.subheadline, .semibold)).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title)
    }
    private var preparationKey: String {
        "\(library.songsRevision)|\(search)|\(songSort)|\(allowsLibraryTools)|\(favOnly)|" +
            (sharedCache != nil ? "all" : songs.map { $0.id.uuidString }.joined(separator: ","))
    }
    private func prepare() async {
        guard !cacheWarm else { return }
        // 3.0.17: wait for a short pause in typing. The detached filter below is not cancelled when the search text changes,
        // so each keystroke used to start a full pass over the library that kept running behind the next ones.
        if !search.isEmpty {
            try? await Task.sleep(nanoseconds: 180_000_000)
            if Task.isCancelled { return }
        }
        let key = preparationKey
        let rev = library.songsRevision
        let input = songs; let q = search; let sortRaw = songSort; let tools = allowsLibraryTools; let fav = favOnly
        let idxOn = indexOn; let all = library.songs
        let data = await Task.detached(priority: .userInitiated) {
            Self.prepareList(songs: input, all: all, query: q, sortRaw: sortRaw, tools: tools, fav: fav, indexOn: idxOn)
        }.value
        guard !Task.isCancelled, key == preparationKey else { return }
        let cache = activeCache
        cache.revision = rev; cache.search = q; cache.sort = sortRaw; cache.tools = tools; cache.fav = fav
        cache.songIDs = input.map(\.id); cache.result = data.result; cache.rows = data.rows; cache.items = data.items; cache.queue = data.queue
        cache.finishedPreparing()
    }
    /// La MISMA cuenta que hace `filtered` al fallar la caché (ordenar, filas, índice y cola), pero
    /// como función pura para ejecutarla fuera del hilo principal. Solo tipos valor (Song/DisplayRow).
    static func prepareList(songs: [Song], all: [Song], query: String, sortRaw: String, tools: Bool, fav: Bool, indexOn: Bool) -> (result: [Song], rows: [DisplayRow], items: [(id: AnyHashable, name: String)], queue: [Song]) {
        func sortedSongs(matching q: String) -> [Song] {
            let matches = songs.filter { q.isEmpty || $0.title.musixContains(q) || $0.artist.musixContains(q) || ($0.album ?? "").musixContains(q) }
            guard tools else { return matches }
            let indices = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.element.id, $0.offset) })
            let sort = LibrarySort(rawValue: sortRaw) ?? .oldest
            return matches.sorted { sort.precedes($0.displayTitle, $1.displayTitle, indexA: indices[$0.id] ?? 0, indexB: indices[$1.id] ?? 0) }
        }
        func favFilter(_ list: [Song]) -> [Song] { fav && tools ? list.filter { $0.favorite == true } : list }
        let result = favFilter(sortedSongs(matching: query))
        let rows = buildRows(result, indexOn: indexOn, searching: !query.isEmpty)
        let items = indexOn ? result.map { (id: AnyHashable($0.id.uuidString), name: $0.displayTitle) } : []
        // Misma definición que queueList: buscar filtra lo que VES; la cola es siempre la lista entera.
        let queue = query.isEmpty ? result : favFilter(sortedSongs(matching: ""))
        return (result, rows, items, queue)
    }
    private var listBody: some View {
        // Build 72: el motor de tabla SOLO en la ruta Canciones/Toda la musica (la del atasco
        // que reporto; es la unica pantalla con allowsLibraryTools). Albumes, artistas,
        // playlists, favoritas y demas detalles conservan la List original de siempre.
        listContainer

            .navigationTitle(showHeader && !allowsLibraryTools ? "" : L(title))
            .navigationBarTitleDisplayMode(showHeader && !allowsLibraryTools ? .inline : .automatic)
            .toolbar {
                if showHeader && !allowsLibraryTools {
                    // 3.0.0 Alpha 11.6: búsqueda conservada bajo una lupa, sin desfigurar el molde
                    // (la referencia no muestra barra de búsqueda en detalle). Al cerrar se limpia.
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.9)) {
                                showDetailSearch.toggle()
                                if !showDetailSearch { search = "" }
                            }
                        } label: {
                            Image(systemName: showDetailSearch ? "xmark" : "magnifyingglass")
                        }.accessibilityLabel(showDetailSearch ? L("Cerrar búsqueda") : L("Buscar en la lista"))
                    }
                }
                if allowsLibraryTools {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if selecting { Button("Listo") { finishSelection() } }
                        else {
                            // 3.0.0 Alpha 11.6: ordenar va en su propio círculo, como en la referencia.
                            Menu { LibrarySortOptions(value: $songSort) } label: { Image(systemName: "arrow.up.arrow.down") }
                                .accessibilityLabel(L("Ordenar canciones"))
                            Menu {
                                // 3.0.0 Alpha 11.7: «Todas las canciones / Favoritos» de la referencia.
                                Button { favOnly = false } label: { HStack { Text(L("Todas las canciones")); if !favOnly { Image(systemName: "checkmark") } } }
                                Button { favOnly = true } label: { HStack { Text(L("Favoritos")); if favOnly { Image(systemName: "checkmark") } } }
                                Divider()
                                Button("Seleccionar", systemImage: "checkmark.circle") { selectedIDs = []; selecting = true }
                            } label: { Image(systemName: "ellipsis") }
                                .accessibilityLabel(L("Más opciones"))
                        }
                    }
                }
            }
            .confirmationDialog("¿Eliminar \(pendingBatchDelete.count) canciones de Musyx?", isPresented: $confirmBatchDelete, titleVisibility: .visible) {
                Button("Eliminar copias de Musyx", role: .destructive) {
                    for song in pendingBatchDelete { library.remove(song) }
                    pendingBatchDelete = []; finishSelection()
                }
                Button("Cancelar", role: .cancel) { pendingBatchDelete = [] }
            } message: { Text("Se quitarán de todas las listas. Los archivos originales no se modifican.") }
            .sheet(item: $editSong) { song in SongEditor(library: library, accent: accent, song: song) }
            .sheet(item: $lyricsSong) { LyricsEditor(song: $0) }
            // 3.0.0 Alpha 11.8: hojas de «Ver canción» e «Ir al álbum» (puntos 5-6).
            .sheet(item: $infoSong) { song in SongInfoScreen(library: library, accent: accent, song: song) }
            .sheet(item: $albumSong) { song in
                NavigationStack {
                    DetailSongScreen(library: library, title: song.album ?? L("Sin álbum"), groupKey: song.albumGroupKey, isAlbum: true,
                                     accent: accent, openPlayer: openPlayer, delete: delete).miniPlayerInset()
                }
            }
            .sheet(item: $shareItems) { item in ActivityView(items: item.items).presentationDetents([.medium, .large]) }
            .animation(reduceMotion || library.isImporting ? nil : .spring(response: 0.2, dampingFraction: 0.88), value: filtered.map(\.id))
            .navigationDestination(isPresented: $showMix) {
                if let playlistID {
                    PlaylistMixScreen(library: library, analysis: MixAnalysis.shared, playlistID: playlistID, accent: accent)
                        .miniPlayerInset()
                }
            }
    }


    @ViewBuilder private var listContainer: some View {
        if allowsLibraryTools { listView } else { legacyListView }
    }

    /// ROLLBACK (build 72): la lista SwiftUI «List» original, intacta. Se usa en TODAS las listas de detalle
    /// (albumes, artistas, playlists, favoritas...). Rollback total en Canciones = cambiar
    /// `listView` por `legacyListView` dentro de listContainer:
    /// la barra de navegacion, hojas y demas modificadores de listBody se aplican igual.
    private var legacyListView: some View {
        AlphaScroller(sortRaw: allowsLibraryTools ? songSort : "", items: scrollerItems, headersInList: indexOn && search.isEmpty, accent: accent, jumper: jumper,
                      prefixRows: { 1 + (showHeader ? 1 : 0) + ((!showHeader || showDetailSearch) ? 1 : 0) + (!showHeader && albumStrip != nil ? 1 : 0) + ((showHeader && headerRound && !filtered.isEmpty && search.isEmpty) ? 1 : 0) + (selecting ? 1 : 0) + ((!filtered.isEmpty && !selecting && !showHeader) ? 1 : 0) + ((playlistID != nil && !songs.isEmpty && !selecting) ? 1 : 0) + ((showHeader && !filtered.isEmpty && search.isEmpty) ? 1 : 0) + (bottomStrip != nil ? 1 : 0) }) {
        List {
            ListJumpProbe(jumper: jumper).frame(height: 1).listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear).environment(\.defaultMinListRowHeight, 1)
            if showHeader {
                DetailHeader(image: headerImage, onlineURL: headerOnlineURL, title: title, subtitle: headerSubtitle, round: headerRound, accent: accent, symbol: headerSymbol, meta: albumMeta,
                             play: { playAll(shuffle: false) }, shuffle: { playAll(shuffle: true) },
                             enqueue: numbered ? { if library.savePersonalizedPlaylist(filtered) != nil { Haptics.success() } } : nil)
                    .listRowInsets(EdgeInsets()).listRowBackground(albumHeaderBackground).listRowSeparator(.hidden)
            }
            // 3.0.0 Alpha 11.6: las pantallas de detalle de la referencia no llevan buscador; en MusiX
            // la búsqueda se conserva tras la lupa de la barra superior (showDetailSearch).
            if !showHeader || showDetailSearch { SearchBar(text: $search, accent: accent, debounceSearch: true).rowCanvas() }
            // 3.0.0 Alpha 11.6: la página de artista de la referencia titula su lista «Canciones
            // principales» (sin cheurón: no hay otra página y no se finge) y deja la franja
            // «Álbumes» DEBAJO de las filas, como en la captura.
            if showHeader && headerRound && !filtered.isEmpty && search.isEmpty {
                Text(L("Canciones principales")).font(.title2.weight(.bold))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if !showHeader, let albumStrip { albumStrip.rowCanvas() }
            if selecting {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("\(selectedSongs.count) seleccionadas").font(.headline)
                        Spacer()
                        Button("Todas visibles") { selectedIDs.formUnion(filtered.map(\.id)) }
                    }
                    HStack(spacing: 18) {
                        Menu("Añadir a playlist") {
                            if library.playlists.isEmpty { Text("Crea una playlist primero") }
                            ForEach(library.playlists) { list in
                                Button(list.name) { for song in selectedSongs { library.add(song, to: list.id) }; finishSelection() }
                            }
                        }.disabled(selectedSongs.isEmpty || library.playlists.isEmpty)
                        Button("Eliminar", role: .destructive) {
                            pendingBatchDelete = selectedSongs; confirmBatchDelete = true
                        }.disabled(selectedSongs.isEmpty)
                    }
                }.padding(.vertical, 8).rowCanvas()
            }
            if !filtered.isEmpty && !selecting && !showHeader {
                HStack(spacing: 12) {
                    actionButton("Reproducir", symbol: "play.fill", shuffle: false)
                    actionButton("Aleatorio", symbol: "shuffle", shuffle: true)
                }.rowCanvas()
            }
            // 2.7.0 MIX Playlist: the Spotify-style mix editor of this playlist (BPM + Camelot per song, editable transitions).
            if !songs.isEmpty, !selecting, let playlistID {
                NavigationLink {
                    PlaylistMixScreen(library: library, analysis: MixAnalysis.shared, playlistID: playlistID, accent: accent)
                        .miniPlayerInset()
                } label: {
                    Label("Mixes", systemImage: "wand.and.stars")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .foregroundStyle(accent).modifier(MusixGlass(accent: accent, capsule: true))
                }.buttonStyle(MusixPressStyle()).rowCanvas()
            }
            if filtered.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: search.isEmpty ? "music.note" : "magnifyingglass").font(.largeTitle).foregroundStyle(accent)
                    Text(L(search.isEmpty ? "Aún no hay canciones" : "Sin resultados")).font(.musixSerif(.title3, .semibold))
                    Text(L(search.isEmpty ? "Importa MP3, M4A o MP4 desde Canciones. Mantén pulsada una canción o desliza para ver acciones." : "Prueba otro título o artista."))
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 30).rowCanvas()
            }
            ForEach(displayRows) { row in
                if let header = row.header {
                    Text(header).font(.title3.weight(.bold)).foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 14).padding(.bottom, 2)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else if let song = row.song {
                let _ = Diagnostics.noteRowBuilt()
                // 3.0.0 Alpha 11: fila de las capturas: carátula, título y artista a la izquierda y «...» a la derecha (sin duración).
                // 3.0.0 Beta 1 (build 62): la fila vive en SongRowView (Equatable) — ver su comentario.
                SongRowView(library: library, cache: activeCache, artwork: library.artwork[song.id],
                            isCurrent: song.id == library.currentID, isPlaying: library.isPlaying, song: song, fav: library.isFav(song), flat: row.flat,
                            numbered: numbered, selecting: selecting, isSelected: selectedIDs.contains(song.id),
                            accent: accent, playlistID: playlistID, delete: delete,
                            toggleSelection: toggleSelection, openSheet: openRowSheet)
                    .equatable()
                .onAppear { if row.flat == 0 { Diagnostics.log("PRIMERA fila visible") } }
                .appearRise().rowCanvas()
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        if !selecting {
                        Button { library.playNext(song) } label: { Label("Después", systemImage: "text.line.first.and.arrowtriangle.forward") }.tint(accent)
                        Button { withAnimation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.6)) { library.toggleFavorite(song) } } label: { Label("Favorito", systemImage: song.favorite == true ? "star.fill" : "star") }.tint(accent)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !selecting {
                        Button(role: .destructive) { delete(song) } label: { Label("Eliminar", systemImage: "trash") }
                        }
                    }
                    // 3.0.0 Alpha 11.8: tarjeta de vista previa (portada, título, artista y álbum)
                    // sobre el menú, como en la referencia — API nativa contextMenu(menuItems:preview:).
                    .contextMenu {
                        if !selecting { SongRowView.menuContent(library: library, song: song, reduceMotion: reduceMotion, playlistID: playlistID, delete: delete, openSheet: openRowSheet) }
                    } preview: {
                        HStack(spacing: 14) {
                            CoverView(image: library.artwork[song.id], size: 120, accent: accent)
                            VStack(alignment: .leading, spacing: 4) {
                                explicitTitle(song).font(.headline.weight(.semibold)).lineLimit(2)
                                Text(song.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                if let album = song.album, !album.isEmpty { Text(album).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer(minLength: 0)
                        }.padding(14).frame(width: 330)
                        // b223 (punto 8): fondo oscuro opaco — la vista previa ya no es transparente.
                        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 20))
                    }
                }
            }
            // 3.0.0 Alpha 11: resumen bajo la lista, como en las capturas («N canciones · M minutos»).
            if showHeader && !filtered.isEmpty && search.isEmpty {
                Text(summaryText)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).rowCanvas()
                // b156 (BUILD 4, punto 4): más información en la página de álbum (artistas, género, compositores, canciones y duración).
                // b216: la información del álbum (artistas, género, compositores...) queda tras un botón «Más información».
                if numbered {
                    VStack(alignment: .leading, spacing: 0) {
                        Button(localInfoOpen ? L("Menos información") : L("Más información")) { withAnimation { localInfoOpen.toggle() } }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(accent).buttonStyle(.borderless).padding(.vertical, 6)
                        if localInfoOpen { localAlbumInfo }
                    }.rowCanvas()
                }
            }
            if showHeader, let albumStrip { albumStrip.rowCanvas() }
            if let bottomStrip { bottomStrip.rowCanvas() }
            // b178: espacio al final para que lo último (info del álbum) suba por encima del mini reproductor y la barra.
            if showHeader { Color.clear.frame(height: 110).rowCanvas().listRowSeparator(.hidden) }
        }.canvas(tint: showHeader && !headerRound ? albumTint : nil).scrollIndicators(indexOn ? .hidden : .automatic)
            .onAppear { if showHeader && !headerRound { albumTint = ArtworkTint.color(for: headerImage) } }
            .onAppear { Diagnostics.log("LISTA aparece cache=\(sharedCache != nil ? "compartida" : "local") filas=\(activeCache.rows.count) montadas=\(Diagnostics.rowBuildCount(reset: true))") }
            .onDisappear { Diagnostics.log("LISTA desaparece " + Diagnostics.evalSummary()) }
        }
    }

    #if os(macOS)
    /// Mac: la List de SwiftUI (legacyListView) con la sonda de salto A-Z para NSTableView; la tabla UIKit es solo iOS.
    private var listView: some View { legacyListView }
    #else
    private var listView: some View {
        // 3.0.0 Beta 2 (build 72): la lista pasa de SwiftUI List a una UITableView propia con
        // celdas SwiftUI alojadas (UIHostingConfiguration). Mismo contenido, gestos, menus y
        // tarjeta de vista previa; la tabla solo configura las celdas visibles y recarga las
        // que cambian. La List original queda intacta en `legacyListView` como rollback:
        // volver atras = cambiar `listView` por `legacyListView` dentro de listBody.
        let az = azTable()
        let on = azOn
        let prefix = songListItems.count - displayRows.count
        return HStack(spacing: 0) {
            SongListView(items: songListItems, library: library, cache: activeCache, accent: accent,
                         numbered: numbered, selecting: selecting, selectedIDs: selectedIDs,
                         reduceMotion: reduceMotion,
                         playlistID: playlistID, jumper: jumper, hideIndicators: indexOn,
                         horizontalMargin: hSize == .regular ? 28 : 0,
                         delete: delete, toggleSelection: toggleSelection, openSheet: openRowSheet,
                         preview: { song in AnyView(rowPreview(song)) })
                .ignoresSafeArea(.container, edges: .bottom)
                .onAppear { Diagnostics.log("LISTA aparece cache=\(sharedCache != nil ? "compartida" : "local") filas=\(activeCache.rows.count) montadas=\(Diagnostics.rowBuildCount(reset: true))") }
                .onDisappear { Diagnostics.log("LISTA desaparece " + Diagnostics.evalSummary()) }
            if on {
                GeometryReader { geometry in
                    AlphaIndex(descending: LibrarySort(rawValue: songSort) == .za, available: Set(az.keys), accent: accent,
                               height: max(160, geometry.size.height - 150)) { letter in
                        if let hit = az[letter] {
                            jumper.itemCount = songListItems.count
                            jumper.jump(row: prefix + hit.index + (indexOn && search.isEmpty ? hit.headersBefore : 0))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }
                .frame(width: 28)
                .padding(.trailing, 4)
            }
        }
        .background(night)
    }
    #endif
    private var azOn: Bool {
        guard allowsLibraryTools else { return false }
        let sort = LibrarySort(rawValue: songSort)
        return (sort == .az || sort == .za) && !scrollerItems.isEmpty
    }
    /// 4.0.0 beta 4 rehecho (punto 12): línea «género · N canciones · min» de la cabecera de
    /// detalle. El género solo sale cuando todas las canciones comparten UNO (en un álbum real es
    /// así); con varios o ninguno, la línea lleva solo recuento y duración. build 128: la build
    /// 126/127 referenciaba albumMeta en los dos DetailHeader sin definirla (de ahí los dos
    /// errores de compilación idénticos en ContentView).
    /// b156 (BUILD 4, punto 4): fondo de la fila de cabecera del álbum, teñido y fundido al negro de la app.
    @ViewBuilder private var albumHeaderBackground: some View {
        // b178: sin relleno propio en la fila: el degradado de la carátula lo pinta el fondo de la pantalla (CanvasStyle),
        // continuo desde arriba de la barra. Antes la fila repetía el degradado y dejaba un escalón visible bajo el título.
        Color.clear
    }
    @State private var localInfoOpen = false
    private var localAlbumInfo: some View {
        var lines: [(String, String)] = []
        var artists: [String] = []
        for song in songs { let name = song.displayArtist; if !name.isEmpty, !artists.contains(name) { artists.append(name) } }
        if !artists.isEmpty { lines.append((L("Artistas"), artists.prefix(3).joined(separator: ", ") + (artists.count > 3 ? "…" : ""))) }
        let genres = Set(songs.compactMap { $0.genre?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        if !genres.isEmpty { lines.append((L("Género"), genres.sorted().prefix(3).joined(separator: ", "))) }
        let composers = Set(songs.compactMap { $0.composer?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        if !composers.isEmpty { lines.append((L("Compositores"), composers.sorted().prefix(3).joined(separator: ", ") + (composers.count > 3 ? "…" : ""))) }
        lines.append((L("Canciones"), String(songs.count)))
        let total = songs.compactMap(\.seconds).reduce(0, +)
        if total > 0 { lines.append((L("Duración"), "\(Int((total / 60).rounded())) min")) }
        return VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack {
                    Text(line.0).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Text(line.1).font(.subheadline.weight(.medium)).multilineTextAlignment(.trailing).lineLimit(2)
                }.padding(.vertical, 8)
                Divider().overlay(Color.white.opacity(0.08))
            }
        }.padding(.vertical, 6)
    }
    /// b178: «1 canción · 4 minutos» (antes «1 canciones»).
    private var summaryText: String {
        let count: Int = filtered.count
        let minutes: Int = Int(filtered.compactMap(\.seconds).reduce(0, +)) / 60
        let songsPart: String = count == 1 ? L("1 canción") : LF("%lld canciones", count)
        let minutesPart: String = minutes == 1 ? L("1 minuto") : LF("%lld minutos", minutes)
        return songsPart + " · " + minutesPart
    }
    private var albumMeta: String? {
        guard !songs.isEmpty else { return nil }
        var parts: [String] = []
        let genres = Set(songs.compactMap { $0.genre?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        if genres.count == 1, let genre = genres.first { parts.append(genre) }
        parts.append(songs.count == 1 ? L("1 canción") : "\(songs.count) " + L("canciones"))
        let total = songs.compactMap(\.seconds).reduce(0, +)
        if total > 0 { parts.append("\(Int((total / 60).rounded())) min") }
        return parts.joined(separator: " · ")
    }
    /// Contenido ORDENADO de la lista para SongListView (UITableView).
    /// Mismos bloques y condiciones que la List original (conservada en legacyListView).
    private var songListItems: [SongListItem] {
        _ = filtered
        var items: [SongListItem] = []
        if showHeader {
            items.append(.custom(id: "header", separator: false, flush: true, view: AnyView(
                DetailHeader(image: headerImage, onlineURL: headerOnlineURL, title: title, subtitle: headerSubtitle, round: headerRound, accent: accent, symbol: headerSymbol, meta: albumMeta,
                             play: { playAll(shuffle: false) }, shuffle: { playAll(shuffle: true) },
                             enqueue: numbered ? { if library.savePersonalizedPlaylist(filtered) != nil { Haptics.success() } } : nil))))
        }
        if !showHeader || showDetailSearch {
            items.append(.custom(id: "search", separator: true, flush: false, view: AnyView(SearchBar(text: $search, accent: accent, debounceSearch: true))))
        }
        if showHeader && headerRound && !filtered.isEmpty && search.isEmpty {
            items.append(.custom(id: "principal", separator: false, flush: false, view: AnyView(
                Text(L("Canciones principales")).font(.title2.weight(.bold))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8))))
        }
        if !showHeader, let albumStrip { items.append(.custom(id: "albumTop", separator: true, flush: false, view: albumStrip)) }
        if selecting {
            items.append(.custom(id: "selecting", separator: true, flush: false, view: AnyView(
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("\(selectedSongs.count) seleccionadas").font(.headline)
                        Spacer()
                        Button("Todas visibles") { selectedIDs.formUnion(filtered.map(\.id)) }
                    }
                    HStack(spacing: 18) {
                        Menu("Añadir a playlist") {
                            if library.playlists.isEmpty { Text("Crea una playlist primero") }
                            ForEach(library.playlists) { list in
                                Button(list.name) { for song in selectedSongs { library.add(song, to: list.id) }; finishSelection() }
                            }
                        }.disabled(selectedSongs.isEmpty || library.playlists.isEmpty)
                        Button("Eliminar", role: .destructive) {
                            pendingBatchDelete = selectedSongs; confirmBatchDelete = true
                        }.disabled(selectedSongs.isEmpty)
                    }
                }.padding(.vertical, 8))))
        }
        if !filtered.isEmpty && !selecting && !showHeader {
            items.append(.custom(id: "actions", separator: true, flush: false, view: AnyView(
                HStack(spacing: 12) {
                    actionButton("Reproducir", symbol: "play.fill", shuffle: false)
                    actionButton("Aleatorio", symbol: "shuffle", shuffle: true)
                })))
        }
        if !songs.isEmpty, !selecting, playlistID != nil {
            // Boton + navigationDestination en listBody: un NavigationLink alojado en una celda
            // UIKit no hereda el NavigationStack de los ancestros SwiftUI del representable.
            items.append(.custom(id: "mix", separator: true, flush: false, view: AnyView(
                Button { showMix = true } label: {
                    Label("Mixes", systemImage: "wand.and.stars")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .foregroundStyle(accent).modifier(MusixGlass(accent: accent, capsule: true))
                }.buttonStyle(MusixPressStyle()))))
        }
        if filtered.isEmpty {
            items.append(.custom(id: "empty", separator: true, flush: false, view: AnyView(
                VStack(spacing: 12) {
                    Image(systemName: search.isEmpty ? "music.note" : "magnifyingglass").font(.largeTitle).foregroundStyle(accent)
                    Text(L(search.isEmpty ? "Aún no hay canciones" : "Sin resultados")).font(.musixSerif(.title3, .semibold))
                    Text(L(search.isEmpty ? "Importa MP3, M4A o MP4 desde Canciones. Mantén pulsada una canción o desliza para ver acciones." : "Prueba otro título o artista."))
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 30))))
        }
        for row in displayRows { items.append(.data(row)) }
        if showHeader && !filtered.isEmpty && search.isEmpty {
            items.append(.custom(id: "summary", separator: true, flush: false, view: AnyView(
                Text(summaryText)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6))))
        }
        if showHeader, let albumStrip { items.append(.custom(id: "albumBottom", separator: true, flush: false, view: albumStrip)) }
        if let bottomStrip { items.append(.custom(id: "bottomStrip", separator: true, flush: false, view: bottomStrip)) }
        return items
    }
    private func azTable() -> [String: (index: Int, headersBefore: Int)] {
        var table: [String: (index: Int, headersBefore: Int)] = [:]
        for (index, item) in scrollerItems.enumerated() { let letter = AlphaKey.letter(item.name); if table[letter] == nil { table[letter] = (index, table.count) } }
        return table
    }
    private func rowPreview(_ song: Song) -> some View {
        HStack(spacing: 14) {
            CoverView(image: library.artwork[song.id], size: 120, accent: accent)
            VStack(alignment: .leading, spacing: 4) {
                explicitTitle(song).font(.headline.weight(.semibold)).lineLimit(2)
                Text(song.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let album = song.album, !album.isEmpty { Text(album).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }.padding(14).frame(width: 330)
        // b223 (punto 8): fondo oscuro opaco — la vista previa ya no es transparente.
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 20))
    }
    /// 3.0.0 Alpha 11: reproducir/aleatorio, compartido por los botones de la lista y la nueva cabecera.
    private func playAll(shuffle: Bool) {
        guard let first = shuffle ? filtered.randomElement() : filtered.first else { return }
        if shuffle { shufflePulse.toggle() } else { playPulse.toggle() }
        if !shuffle, let currentID = library.currentID, filtered.contains(where: { $0.id == currentID }) {
            library.togglePlayback()
        } else { library.shuffle = shuffle; library.play(first, in: queueList) }
    }
    /// 3.0.0 Alpha 11: acciones de cada canción, compartidas por el menú «...» de la fila y mantener pulsada.
    /// Las filas piden hojas a traves de este cierre (escribe el @State de SIEMPRE de la pantalla).
    /// El contenido del menu vive en SongRowView.menuContent, compartido por el «...» y la pulsacion larga.
    private var openRowSheet: (SongRowSheet, Song) -> Void {
        { kind, song in
            switch kind {
            case .share(let url): shareItems = ShareItems(items: [url])
            case .edit: editSong = song
            case .album: albumSong = song
            case .info: infoSong = song
            case .lyrics: lyricsSong = song
            }
        }
    }
    private func actionButton(_ title: String, symbol: String, shuffle: Bool) -> some View {
        Button { playAll(shuffle: shuffle) } label: {
            Label(!shuffle && library.isPlaying && filtered.contains(where: { $0.id == library.currentID }) ? L("Pausar") : L(title),
                  systemImage: !shuffle && library.isPlaying && filtered.contains(where: { $0.id == library.currentID }) ? "pause.fill" : symbol)
                .font(.subheadline.bold())
                .symbolEffect(.bounce, value: reduceMotion ? false : (shuffle ? shufflePulse : playPulse))
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .foregroundStyle(accent).modifier(MusixGlass(accent: accent, radius: 16))
        }.buttonStyle(MusixPressStyle())
    }
}

/// Motor de la lista de canciones (build 72): tabla UIKit con celdas SwiftUI alojadas.
/// La List de SwiftUI procesa todas las filas en cada actualizacion; esta tabla solo
/// configura las celdas visibles y recarga unicamente las que cambian. Mismo contenido,
/// gestos, menus y tarjeta de vista previa que la List.
private enum SongListItem {
    case custom(id: String, separator: Bool, flush: Bool, view: AnyView)
    case data(SongScreen.DisplayRow)

    var id: String {
        switch self {
        case .custom(let id, _, _, _): return "c-" + id
        case .data(let row): return row.id
        }
    }
    var wantsSeparator: Bool {
        switch self {
        case .custom(_, let separator, _, _): return separator
        case .data(let row): return row.song != nil
        }
    }
    var isFlush: Bool {
        if case .custom(_, _, let flush, _) = self { return flush }
        return false
    }
}

#if os(iOS)
/// Puente SwiftUI -> UITableView. Toda la logica vive en SongListController; este struct solo
/// lleva el modelo (items + entradas que afectan a las filas) y avisa de actualizaciones.
private struct SongListView: UIViewControllerRepresentable {
    let items: [SongListItem]
    let library: MusicLibrary
    let cache: SongListCache
    let accent: Color
    let numbered: Bool
    let selecting: Bool
    let selectedIDs: Set<UUID>
    let reduceMotion: Bool
    let playlistID: UUID?
    let jumper: ListJumpController
    let hideIndicators: Bool
    let horizontalMargin: CGFloat
    let delete: (Song) -> Void
    let toggleSelection: (UUID) -> Void
    let openSheet: (SongRowSheet, Song) -> Void
    let preview: (Song) -> AnyView

    func makeUIViewController(context: Context) -> SongListController { SongListController(model: self) }
    func updateUIViewController(_ controller: SongListController, context: Context) { controller.update(with: self) }
}

private final class SongListController: UIViewController, UITableViewDelegate {
    private var model: SongListView
    private var items: [SongListItem]
    private var byID: [String: SongListItem] = [:]
    private let tableView = UITableView(frame: .zero, style: .plain)
    private var dataSource: UITableViewDiffableDataSource<Int, String>!
    private var lastRows: [String: SongScreen.DisplayRow] = [:]
    /// 4.0.0 build 5: estrella viva de cada fila montada; si cambia, la fila se recarga al momento (sin esperar a que se rehaga la lista).
    private var lastFavs: [UUID: Bool] = [:]
    private var lastSelectedIDs: Set<UUID>
    /// Build 72: la fila ya NO observa la biblioteca (recibe valores), asi que la tabla
    /// vigila «sonando», play/pause y caratulas y recarga solo las celdas afectadas.
    private var lastCurrentID: UUID?
    private var lastIsPlaying: Bool
    private var lastArtwork: [UUID: UIImage] = [:]

    init(model: SongListView) {
        self.model = model
        self.items = model.items
        self.lastSelectedIDs = model.selectedIDs
        self.lastCurrentID = model.library.currentID
        self.lastIsPlaying = model.library.isPlaying
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = tableView }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        // Paridad con la List: fondo night, separador fino blanco 0.08, sin seleccion gris.
        tableView.separatorStyle = .singleLine
        tableView.separatorColor = UIColor(Color.white.opacity(0.08))
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
        tableView.backgroundColor = .clear
        tableView.contentInsetAdjustmentBehavior = .automatic
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 60
        tableView.keyboardDismissMode = .interactive
        tableView.showsVerticalScrollIndicator = !model.hideIndicators
        tableView.cellLayoutMarginsFollowReadableWidth = false
        dataSource = UITableViewDiffableDataSource<Int, String>(tableView: tableView) { [weak self] tableView, indexPath, id in
            guard let self, let item = self.byID[id] else { return UITableViewCell() }
            return self.cell(for: item, in: tableView, at: indexPath)
        }
        byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        model.jumper.tableView = tableView
        var snap = NSDiffableDataSourceSnapshot<Int, String>()
        snap.appendSections([0])
        snap.appendItems(items.map(\.id))
        dataSource.apply(snap, animatingDifferences: false)
        recordRows(from: items)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // La vista del controlador sobrevive al cambio de pestaña: el salto A-Z necesita
        // reencontrar la tabla cada vez que la pantalla vuelve, no solo al crearse.
        model.jumper.tableView = tableView
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if model.jumper.tableView === tableView { model.jumper.tableView = nil }
    }

    func update(with model: SongListView) {
        // SwiftUI puede llamar update antes de que la vista del controlador exista: sin tabla no hay nada que aplicar.
        guard dataSource != nil else { self.model = model; return }
        let old = self.model
        self.model = model
        items = model.items
        byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        tableView.showsVerticalScrollIndicator = !model.hideIndicators

        var snap = NSDiffableDataSourceSnapshot<Int, String>()
        snap.appendSections([0])
        snap.appendItems(items.map(\.id))

        // Recargas: lo que CAMBIA por dentro de una celda ya montada.
        // - Estructurales (modo seleccion, acento, numeracion, lista): todas las filas de datos
        //   y los bloques propios (menos el buscador: recargarlo soltaria el teclado al escribir;
        //   su Binding lo mantiene al dia dentro del alojamiento).
        // - Contenido: filas cuyo DisplayRow cambio (cancion editada, orden...).
        // - Tick de seleccion: filas que entran/salen de selectedIDs.
        // - Contador "N seleccionadas": su texto esta capturado, hay que recargarlo.
        let structural = model.selecting != old.selecting || model.accent != old.accent ||
                         model.numbered != old.numbered || model.playlistID != old.playlistID
        let selectionChanged = model.selectedIDs != lastSelectedIDs
        var reload = Set<String>()
        for item in items {
            switch item {
            case .custom(let id, _, _, _):
                if id == "search" { continue }
                if structural || (id == "selecting" && selectionChanged) { reload.insert(item.id) }
            case .data(let row):
                if structural { reload.insert(item.id); continue }
                if lastRows[item.id] != row { reload.insert(item.id); continue }
                if let song = row.song, lastFavs[song.id] != model.library.isFav(song) { reload.insert(item.id); continue }
                if selectionChanged, let song = row.song,
                   model.selectedIDs.contains(song.id) != lastSelectedIDs.contains(song.id) { reload.insert(item.id) }
            }
        }
        // «Sonando», play/pause y caratulas nuevas (la fila recibe valores: hay que recargarla).
        let newCurrentID = model.library.currentID
        let nowPlaying = model.library.isPlaying
        if newCurrentID != lastCurrentID {
            if let old = lastCurrentID, byID[old.uuidString] != nil { reload.insert(old.uuidString) }
            if let new = newCurrentID, byID[new.uuidString] != nil { reload.insert(new.uuidString) }
        } else if nowPlaying != lastIsPlaying, let current = newCurrentID, byID[current.uuidString] != nil {
            reload.insert(current.uuidString)
        }
        var newArtwork: [UUID: UIImage] = [:]
        for item in items {
            guard case .data(let row) = item, let song = row.song else { continue }
            let image = model.library.artwork[song.id]
            if let image { newArtwork[song.id] = image }
            if lastArtwork[song.id] !== image { reload.insert(item.id) }
        }
        let existing = dataSource.snapshot().itemIdentifiers
        let existingIDs = Set(existing)
        // A new row is inserted, not reloaded. Do not apply an identical diffable
        // snapshot on unrelated library publications or animate hundreds of covers.
        let changed = reload.intersection(existingIDs).intersection(Set(snap.itemIdentifiers))
        if existing != snap.itemIdentifiers || !changed.isEmpty {
            // b156 (BUILD 4, punto 5): reconfigurar en vez de recargar. reloadItems SUSTITUYE la celda: la vista alojada se crea de nuevo y su
            // entrada (appearRise: opacidad 0, desplazamiento y escala) se repite, lo que se ve como un parpadeo en la fila tocada y en la
            // anterior. reconfigureItems mantiene la celda y su estado y solo actualiza los valores (sonando, play/pausa, carátula).
            snap.reconfigureItems(Array(changed))
            dataSource.apply(snap, animatingDifferences: false)
        }
        lastSelectedIDs = model.selectedIDs
        lastCurrentID = newCurrentID
        lastIsPlaying = nowPlaying
        lastArtwork = newArtwork
        recordRows(from: items)
    }

    private func recordRows(from items: [SongListItem]) {
        var rows: [String: SongScreen.DisplayRow] = [:]
        var art: [UUID: UIImage] = [:]
        for item in items {
            if case .data(let row) = item {
                rows[item.id] = row
                if let song = row.song, let image = model.library.artwork[song.id] { art[song.id] = image }
            }
        }
        lastRows = rows
        lastArtwork = art
        var favs: [UUID: Bool] = [:]
        for item in items { if case .data(let row) = item, let song = row.song { favs[song.id] = model.library.isFav(song) } }
        lastFavs = favs
    }

    private func cell(for item: SongListItem, in tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        cell.backgroundColor = .clear
        cell.separatorInset = item.wantsSeparator
            ? UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
            : UIEdgeInsets(top: 0, left: 0, bottom: 0, right: .greatestFiniteMagnitude)
        // 3.0.3 Beta 2: margenes POR DEFECTO de UIHostingConfiguration — los mismos que daban
        // las filas de la List original (el donante 63 los habia puesto a 0 en vertical y la
        // lista se veia mas pequena; reporte del usuario). flush=true sigue a 0 (EdgeInsets()).
        switch item {
        case .data(let row):
            if let song = row.song {
                let model = self.model
                cell.contentConfiguration = UIHostingConfiguration {
                    // Misma fila que la List (firma actual: valores, sin observar la biblioteca).
                    SongRowView(library: model.library, cache: model.cache,
                                artwork: model.library.artwork[song.id],
                                isCurrent: song.id == model.library.currentID,
                                isPlaying: model.library.isPlaying,
                                song: song, fav: model.library.isFav(song), flat: row.flat,
                                numbered: model.numbered, selecting: model.selecting,
                                isSelected: model.selectedIDs.contains(song.id),
                                accent: model.accent, playlistID: model.playlistID, delete: model.delete,
                                toggleSelection: model.toggleSelection, openSheet: model.openSheet)
                        .equatable()
                        .appearRise()
                }
            } else if let header = row.header {
                cell.contentConfiguration = UIHostingConfiguration {
                    Text(header).font(.title3.weight(.bold)).foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 14).padding(.bottom, 2)
                }
            }
        case .custom(_, _, let flush, let view):
            let hosted = UIHostingConfiguration { view }
            cell.contentConfiguration = flush ? hosted.margins(.all, 0) : hosted
        }
        return cell
    }

    // Diagnostico: cuenta celdas que pasan por willDisplay. Metrica NUEVA (celdas mostradas),
    // no comparable con el contador anterior de filas construidas en el body de la List.
    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard indexPath.row < items.count, case .data(let row) = items[indexPath.row], row.song != nil else { return }
        Diagnostics.noteRowBuilt()
        if row.flat == 0 { Diagnostics.log("PRIMERA fila visible") }
    }

    // Deslizamientos nativos: mismas acciones y colores que los swipeActions de la List.
    func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !model.selecting, indexPath.row < items.count, case .data(let row) = items[indexPath.row], let song = row.song else { return nil }
        let later = UIContextualAction(style: .normal, title: "Después") { [weak self] _, _, done in
            self?.model.library.playNext(song); done(true)
        }
        later.image = UIImage(systemName: "text.line.first.and.arrowtriangle.forward")
        later.backgroundColor = UIColor(model.accent)
        let favorite = UIContextualAction(style: .normal, title: "Favorito") { [weak self] _, _, done in
            guard let self else { done(false); return }
            withAnimation(self.model.reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.6)) {
                self.model.library.toggleFavorite(song)
            }
            done(true)
        }
        favorite.image = UIImage(systemName: model.library.isFav(song) ? "star.fill" : "star")
        favorite.backgroundColor = UIColor(model.accent)
        let config = UISwipeActionsConfiguration(actions: [later, favorite])
        config.performsFirstActionWithFullSwipe = false
        return config
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !model.selecting, indexPath.row < items.count, case .data(let row) = items[indexPath.row], let song = row.song else { return nil }
        let remove = UIContextualAction(style: .destructive, title: "Eliminar") { [weak self] _, _, done in
            self?.model.delete(song); done(true)
        }
        remove.image = UIImage(systemName: "trash")
        // b216: dentro de una lista de reproducción, deslizar también permite QUITAR la canción de la lista (sin borrarla de la biblioteca).
        var actions: [UIContextualAction] = [remove]
        if let listID = model.playlistID {
            let out = UIContextualAction(style: .normal, title: "Quitar") { [weak self] _, _, done in
                self?.model.library.remove(song, from: listID); done(true)
            }
            out.image = UIImage(systemName: "minus.circle")
            out.backgroundColor = UIColor.systemOrange
            actions = [remove, out]
        }
        let config = UISwipeActionsConfiguration(actions: actions)
        config.performsFirstActionWithFullSwipe = false
        return config
    }

    // Menu contextual nativo con tarjeta de vista previa alojada (la misma que mostraba la List).
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard !model.selecting, indexPath.row < items.count, case .data(let row) = items[indexPath.row], let song = row.song else { return nil }
        return UIContextMenuConfiguration(previewProvider: { [weak self] in
            guard let self else { return nil }
            let host = UIHostingController(rootView: self.model.preview(song))
            host.view.backgroundColor = .clear
            let fit = host.sizeThatFits(in: UIView.layoutFittingCompressedSize)
            host.preferredContentSize = CGSize(width: 330, height: fit.height)
            return host
        }, actionProvider: { [weak self] _ in self?.menu(for: song) })
    }

    /// Espejo 1:1 de SongRowView.menuContent (el menu de «...» y de la pulsacion larga en la List).
    private func menu(for song: Song) -> UIMenu {
        let library = model.library
        var children: [UIMenuElement] = []
        var top: [UIMenuElement] = [
            UIAction(title: model.library.isFav(song) ? L("Quitar favorito") : L("Favorito"),
                     image: UIImage(systemName: model.library.isFav(song) ? "star.fill" : "star")) { [weak self] _ in
                guard let self else { return }
                withAnimation(self.model.reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.6)) {
                    library.toggleFavorite(song)
                }
            }
        ]
        if let url = library.shareFileURL(for: song) {
            top.append(UIAction(title: "Exportar", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.model.openSheet(.share(url), song)
            })
        }
        children.append(UIMenu(title: "", options: .displayInline, preferredElementSize: .small, children: top))
        children.append(UIAction(title: "Editar canción", image: UIImage(systemName: "pencil")) { [weak self] _ in
            self?.model.openSheet(.edit, song)
        })
        children.append(UIMenu(title: "Añadir a lista", children: library.playlists.map { list in
            UIAction(title: list.name) { _ in library.add(song, to: list.id) }
        }))
        children.append(UIAction(title: "Reproducir siguiente", image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in
            library.playNext(song)
        })
        if let album = song.album, !album.isEmpty {
            children.append(UIAction(title: "Ir al álbum", subtitle: album, image: UIImage(systemName: "square.stack")) { [weak self] _ in
                self?.model.openSheet(.album, song)
            })
        }
        // Build 72: acciones de anclar que llegaron con la build 70 (faltaban en el espejo).
        if let artistName = ArtistCredit.names(song.displayArtist).first {
            let artistPin = BiblioPin(kind: .artist, value: artistName)
            children.append(UIAction(title: BiblioPins.contains(artistPin) ? L("Dejar de fijar artista") : L("Fijar artista"),
                                     image: UIImage(systemName: BiblioPins.contains(artistPin) ? "pin.slash" : "pin")) { _ in
                Haptics.tap(); BiblioPins.toggle(artistPin)
            })
        }
        if let album = song.album, !album.isEmpty {
            let albumPin = BiblioPin(kind: .album, value: song.albumGroupKey)
            children.append(UIAction(title: BiblioPins.contains(albumPin) ? L("Dejar de fijar álbum") : L("Fijar álbum"),
                                     image: UIImage(systemName: BiblioPins.contains(albumPin) ? "pin.slash" : "pin")) { _ in
                Haptics.tap(); BiblioPins.toggle(albumPin)
            })
        }
        children.append(UIAction(title: "Ver canción", image: UIImage(systemName: "info.circle")) { [weak self] _ in
            self?.model.openSheet(.info, song)
        })
        children.append(UIAction(title: "Letras", image: UIImage(systemName: "text.alignleft")) { [weak self] _ in
            self?.model.openSheet(.lyrics, song)
        })
        children.append(UIAction(title: "Añadir a la cola", image: UIImage(systemName: "text.badge.plus")) { _ in
            library.enqueue(song)
        })
        children.append(UIAction(title: library.playBias[song.id] == 1 ? L("Reproducir más ✓") : L("Reproducir más"),
                                 image: UIImage(systemName: "plus.circle")) { _ in
            Haptics.tap(); library.biasSong(song, 1)
        })
        children.append(UIAction(title: library.playBias[song.id] == -1 ? L("Reproducir menos ✓") : L("Reproducir menos"),
                                 image: UIImage(systemName: "minus.circle")) { _ in
            Haptics.tap(); library.biasSong(song, -1)
        })
        if let reference = song.onlineTrack {
            children.append(UIAction(title: "Descargar", image: UIImage(systemName: "arrow.down.circle")) { _ in
                library.downloadOnline(reference)
            })
        }
        if let playlistID = model.playlistID {
            children.append(UIAction(title: "Quitar de esta lista") { _ in library.remove(song, from: playlistID) })
        }
        children.append(UIAction(title: "Eliminar de Musyx", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.model.delete(song)
        })
        return UIMenu(children: children)
    }
}
#endif

/// 3.0.0 Alpha 11.4: color medio de la carátula (muestreo a 1x1 píxel) para teñir el fondo del
/// reproductor, como hace la app de referencia. Sin carátula, el fondo queda en el gris oscuro de antes.
func musixAverageColor(_ image: UIImage) -> UIColor? {
    guard let cgImage = image.cgImage else { return nil }
    guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    guard let data = context.data else { return nil }
    let pixel = data.bindMemory(to: UInt8.self, capacity: 4)
    return UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
}

/// 3.0.0 Alpha 11.8: «Info de canción» (punto 6) — pantalla de SOLO consulta como la de la
/// referencia: Reproducir, artista principal, artistas adicionales, compositor, álbum, géneros,
/// clasificación y letra. Cada dato es REAL si la canción lo trae y «Desconocido»/«Ninguno»
/// honesto si no (nunca inventado). No es el editor: no se puede escribir nada aquí.
struct SongInfoScreen: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let song: Song
    @Environment(\.dismiss) private var dismiss
    @State private var editSong: Song?
    /// La copia viva, para que la estrella refleje el estado actual al tocarla.
    private var live: Song { library.song(withID: song.id) ?? song }
    private var artistNames: [String] { ArtistCredit.names(song.displayArtist) }
    private var hasLyrics: Bool { LyricsStore.shared.cached(song) != nil }
    private func infoRow(_ icon: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.body).foregroundStyle(accent)
                .frame(width: 34, height: 34).background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            Text(value).font(.body).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 16))
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    explicitTitle(song).font(.title3.weight(.bold)).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).padding(.top, 6)
                    Button { Haptics.select(); library.requestPlay(song, in: library.songs); dismiss() } label: {
                        Label(L("Reproducir"), systemImage: "play.fill").font(.headline.weight(.semibold)).foregroundStyle(accent)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Color(white: 0.14), in: Capsule())
                    }.buttonStyle(MusixPressStyle())
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Artista principal")).font(.headline)
                        infoRow("music.mic", artistNames.first ?? song.displayArtist)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Artistas adicionales")).font(.headline)
                        infoRow("person.2", artistNames.count > 1 ? artistNames.dropFirst().joined(separator: ", ") : L("Ninguno"))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Compositor")).font(.headline)
                        infoRow("music.note.list", song.composer ?? L("Desconocido"))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Álbum")).font(.headline)
                        infoRow("square.stack", song.album ?? L("Desconocido"))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Géneros")).font(.headline)
                        infoRow("guitars", song.genre ?? L("Desconocido"))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Clasificación de contenido")).font(.headline)
                        infoRow("exclamationmark.shield", L("Desconocido"))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Letra")).font(.headline)
                        infoRow("text.alignleft", hasLyrics ? L("Disponible") : L("Sin letra"))
                    }
                }.padding(.horizontal, 20).padding(.bottom, 40)
            }
            .background(night.ignoresSafeArea())
            .navigationTitle(L("Info de canción"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.body.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: 40, height: 40).background(Color.white.opacity(0.18), in: Circle())
                    }.accessibilityLabel(L("Atrás"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button { Haptics.select(); library.toggleFavorite(song) } label: {
                            Image(systemName: live.favorite == true ? "star.fill" : "star").font(.body.weight(.semibold))
                                .foregroundStyle(live.favorite == true ? accent : .white)
                                .frame(width: 40, height: 40).background(Color.white.opacity(0.18), in: Circle())
                        }.accessibilityLabel(live.favorite == true ? L("Quitar favorito") : L("Favorito"))
                        Menu {
                            Button { editSong = song } label: { Label(L("Editar canción"), systemImage: "pencil") }
                        } label: {
                            Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.white)
                                .frame(width: 40, height: 40).background(Color.white.opacity(0.18), in: Circle())
                        }.accessibilityLabel(L("Opciones de la canción"))
                    }
                }
            }
            .sheet(item: $editSong) { SongEditor(library: library, accent: accent, song: $0) }
        }
        .tint(accent).preferredColorScheme(.dark)
    }
}
/// 3.0.0 Alpha 11.8: lista de Géneros o Compositores con datos REALES de los metadatos de la
/// biblioteca (punto 2 del usuario). Cada entrada abre sus canciones. Si ningún archivo trae el
/// dato, la pantalla lo explica en lugar de fingir grupos.
struct MetaGroupScreen: View {
    enum Kind { case genre, composer }
    @ObservedObject var library: MusicLibrary
    let title: String
    let kind: Kind
    let accent: Color
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    @State private var search = ""
    private final class GroupCache {
        var revision = -1
        var kind: Kind?
        var groups: [(name: String, songs: [Song])] = []
    }
    @State private var cache = GroupCache()
    private var groups: [(name: String, songs: [Song])] {
        if cache.revision == library.songsRevision, cache.kind == kind { return cache.groups }
        var map: [String: [Song]] = [:]
        for song in library.songs {
            let value = kind == .genre ? song.genre : song.composer
            guard let value, !value.isEmpty else { continue }
            map[value, default: []].append(song)
        }
        let result = map.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map { (name: $0, songs: map[$0] ?? []) }
        cache.revision = library.songsRevision; cache.kind = kind; cache.groups = result
        return result
    }
    var body: some View {
        VStack(spacing: 0) {
            if kind == .genre {
                SearchBar(text: $search, accent: accent, debounceSearch: true).padding(.horizontal, 16).padding(.vertical, 8)
            }
            if groups.isEmpty {
                ContentUnavailableView(title, systemImage: kind == .genre ? "guitars" : "person.crop.rectangle.stack",
                                       description: Text(kind == .genre
                                                         ? L("Ninguna canción de tu biblioteca trae género en sus metadatos.")
                                                         : L("Ninguna canción de tu biblioteca trae compositor en sus metadatos.")))
            } else {
                List {
                    ForEach(groups.filter { search.isEmpty || $0.name.musixContains(search) }, id: \.name) { group in
                        NavigationLink {
                            if kind == .genre {
                                DetailSongScreen(library: library, title: group.name, accent: accent,
                                                 openPlayer: openPlayer, delete: delete, genre: group.name).miniPlayerInset()
                            } else {
                                DetailSongScreen(library: library, title: group.name, accent: accent,
                                                 openPlayer: openPlayer, delete: delete, composer: group.name).miniPlayerInset()
                            }
                        } label: {
                            HStack(spacing: 14) {
                                CoverView(image: group.songs.first.flatMap { library.artwork[$0.id] }, size: 52, accent: accent,
                                          round: kind == .composer)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(group.name).font(.headline).lineLimit(1)
                                    Text(LF("%lld canciones", group.songs.count)).font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 6)
                        }
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }
        .background(night).navigationTitle(title)
    }
}
/// 3.0.0 Alpha 11.7: destino de «Añadido recientemente» — cuadrícula de dos columnas con los
/// álbumes añadidos más recientes (portada grande, título y artista), como en la referencia.
struct RecentGridScreen: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    // 3.2.7 (compilación): la parrilla adaptativa de iPad usa sizeClass y esta vista no lo
    // declaraba (ContentView y el resto sí); mismo entorno que las demás.
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var recentAlbums: [(key: String, title: String, songs: [Song])] {
        var order: [String] = []
        var groups: [String: [Song]] = [:]
        for song in library.songs.reversed() {
            let key = song.albumGroupKey
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(song)
        }
        return order.prefix(40).map { key in (key: key, title: groups[key]?.first?.album ?? L("Sin álbum"), songs: groups[key] ?? []) }
    }
    var body: some View {
        ScrollView {
            // 3.2.4 (iPad): adaptativa en ancho regular, mismo criterio que Inicio/Álbumes.
            LazyVGrid(columns: (sizeClass == .regular || IOSOnMac.active)
                      ? [GridItem(.adaptive(minimum: 170), spacing: 14)]
                      : [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 22) {
                ForEach(recentAlbums, id: \.key) { item in
                    NavigationLink {
                        DetailSongScreen(library: library, title: item.title, groupKey: item.key, isAlbum: true, accent: accent,
                                         openPlayer: openPlayer, delete: delete).miniPlayerInset()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CoverView(image: item.songs.first.flatMap { library.artwork[$0.id] }, size: 172, accent: accent)
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(item.songs.first?.displayArtist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(MusixPressStyle())
                }
            }.padding(16)
        }
        .background(night).navigationTitle(L("Añadido recientemente"))
    }
}

/// 3.0.0 Alpha 11.7: transición zoom tarjeta -> página de Novedades (referencia), solo iOS 18+.
private struct ZoomSourceModifier: ViewModifier {
    let id: String
    let ns: Namespace.ID
    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) { content.matchedTransitionSource(id: id, in: ns) } else { content }
    }
}
private struct ZoomDestModifier: ViewModifier {
    let id: String
    let ns: Namespace.ID
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) { content.navigationTransition(.zoom(sourceID: id, in: ns)) } else { content }
        #else
        content // .navigationTransition(.zoom) no existe en macOS segun la documentacion de Apple
        #endif
    }
}

/// 3.2 beta 4: indicador «En directo» que ocupa el hueco de la barra de progreso en el modo radio
/// del reproductor compartido, con la misma huella vertical (~50 pt del Slider + tiempos) para que
/// los controles no se muevan al cambiar entre cancion y radio.
private struct RadioLiveRow: View {
    let loading: Bool
    let message: String
    var body: some View {
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Circle().fill(Color.red).frame(width: 9, height: 9)
                Text(loading ? L("Conectando…") : "En directo").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }.frame(height: 50)
    }
}

/// 3.2 beta 4: el logo de la emisora en el hueco de la caratula del reproductor compartido, con el
/// mismo marco, sombra y "latido" al sonar que la caratula de una cancion.
private struct RadioPlayerCover: View {
    let station: RadioStation
    let side: CGFloat
    let playing: Bool
    let loading: Bool
    let reduceMotion: Bool
    var body: some View {
        RadioLogo(station: station, size: side)
            .overlay { if loading { ProgressView().controlSize(.large).tint(.white) } }
            .scaleEffect(playing || reduceMotion ? 1 : 0.9)
            .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.58), value: playing)
            .shadow(color: .white.opacity(0.04), radius: 20, y: 8)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// b205: estrella y menú «...» del reproductor aislados en una subvista Equatable.
/// PlayerView observa la librería entera y se reevalúa con cada cambio publicado del motor
/// (cambio de título a mitad del Mix, estados de carga, favoritos de otras pantallas...); cada
/// reevaluación redibujaba también estos botones y el menú parecía «recargarse» sin parar.
/// Al ser Equatable sobre lo único que muestran (canción, favorito, Yax, acento), SwiftUI se
/// salta su reconstrucción cuando nada de eso cambia: el botón queda quieto aunque el resto
/// del reproductor se actualice. El contenido del menú se construye solo al abrirlo, como antes.
private struct PlayerSongActions<MenuContent: View>: View, Equatable {
    let song: Song?
    let fav: Bool
    let yaxActive: Bool
    let accentName: String
    /// Rebote/transición del símbolo de la estrella (cabecera principal).
    let effects: Bool
    /// Iconos píxel de Yax IA (la fila de la cola usa el icono normal).
    let pixel: Bool
    /// b215: resumen del estado que cambia el contenido del menú (modo, repetir, coche, listas...). Con `.equatable()` el «...» ya no se reconstruye en cada actualización del progreso.
    let stateKey: Int
    let toggleFav: (Song) -> Void
    let menuContent: () -> MenuContent
    init(song: Song?, fav: Bool, yaxActive: Bool, accentName: String, effects: Bool, pixel: Bool, stateKey: Int = 0,
         toggleFav: @escaping (Song) -> Void, @ViewBuilder menuContent: @escaping () -> MenuContent) {
        self.song = song; self.fav = fav; self.yaxActive = yaxActive; self.accentName = accentName
        self.effects = effects; self.pixel = pixel; self.stateKey = stateKey; self.toggleFav = toggleFav; self.menuContent = menuContent
    }
    // b220 (punto 4): igualdad por ID de canción, no por el Song entero; si un dato de la canción
    // cambiaba con el reloj de reproducción, el «...» se reconstruía sin parar ("se recarga").
    static func == (a: PlayerSongActions, b: PlayerSongActions) -> Bool {
        a.song?.id == b.song?.id && a.fav == b.fav && a.yaxActive == b.yaxActive && a.accentName == b.accentName && a.effects == b.effects && a.pixel == b.pixel && a.stateKey == b.stateKey
    }
    private var accent: Color { Accent(rawValue: accentName)?.color ?? Accent.white.color }
    // b220 (punto 5, visto en su captura): la estrella salía ENCIMA del «...» porque el cuerpo era un
    // Group suelto (sin pila, SwiftUI apila en vertical). HStack explícito: estrella AL LADO, como antes.
    var body: some View {
        HStack(spacing: 2) {
            if let song {
                Button { toggleFav(song) } label: { starLabel }
                    .accessibilityLabel(fav ? L("Quitar favorito") : L("Añadir favorito"))
            }
            Menu { menuContent() } label: { menuLabel }
                .accessibilityLabel(L("Opciones de la canción"))
        }
    }
    @ViewBuilder private var starLabel: some View {
        let icon = Group { if pixel && yaxActive { YaxIcon(symbol: fav ? "star.fill" : "star", pixel: true, size: 22) } else { Image(systemName: fav ? "star.fill" : "star").font(.title3) } }
        if effects {
            icon
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: fav)
                .foregroundStyle(fav ? accent : Color.white)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        } else {
            icon
                .foregroundStyle(fav ? accent : Color.white)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
    }
    private var menuLabel: some View {
        Group { if pixel && yaxActive { YaxIcon(symbol: "ellipsis", pixel: true, size: 22) } else { Image(systemName: "ellipsis").font(.title3) } }
            .foregroundStyle(.white)
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

/// b222: línea fina de progreso de una descarga (icono, rótulo, barra y tanto por ciento).
private struct DownloadProgressLine: View {
    let icon: String
    let title: String
    let value: Double
    let accent: Color
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.caption).foregroundStyle(accent)
            Text(title).font(.footnote).foregroundStyle(.secondary)
            ProgressView(value: value).tint(accent)
            Text("\(Int((value * 100).rounded()))%").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                .frame(minWidth: 38, alignment: .trailing)
        }
    }
}

struct PlayerView: View {
    @ObservedObject var library: MusicLibrary
    /// 3.0.0 Beta 1: el panel del reproductor queda montado aunque este cerrado (aparcado fuera de
    /// pantalla). `visible` pausa el trabajo continuo (letras karaoke, linea de progreso) mientras
    /// esta cerrado: arreglamos CPU, no la movemos a segundo plano. El playback no se toca.
    var visible: Bool = true
    let accent: Color
    @Binding var detent: PresentationDetent
    var goArtist: (String) -> Void = { _ in }
    var goAlbum: (Song) -> Void = { _ in }
    /// 3.0.0 Alpha 11.4: «Eliminar» dentro del menú «...», como en la app de referencia.
    var delete: (Song) -> Void = { _ in }
    @AppStorage("accent") private var accentName = Accent.white.rawValue
    /// b199 (BUILD 9, punto 2): modo coche/entrenar (Ajustes > Modo coche). Botones gigantes y letra grande.
    @AppStorage("carMode") private var carMode = false
    /// b199 (BUILD 9, punto 3): letra sobre la carátula a pantalla completa (Ajustes > Reproductor).
    @AppStorage("coverLyrics") private var coverLyrics = true
    /// b209 (BUILD 11): Ajustes > Reproducción.
    @AppStorage("keepAwake") private var keepAwake = false
    @AppStorage("autoplaySimilar") private var autoplaySimilar = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @State private var scrub = 0.0
    @State private var prevTick = 0
    @State private var nextTick = 0
    @State private var editing = false
    // 3.4.11 (hipótesis): showQueue era @AppStorage y showLyrics es @State. Una escritura en UserDefaults dentro de withAnimation puede perder la
    // animación al volver por la vista; con @State la cola usa exactamente el mismo mecanismo que las letras. Nada más lee esa clave.
    @State private var showQueue = false
    /// 3.2 beta 2: the queue list is mounted a moment after the panel starts fading in, like the lyrics pane (which is light),
    /// so building the rows does not compete with the first frames of the animation.
    @State private var queueMounted = false
    @State private var showEQ = false
    @State private var showMando = false
    @State private var showSleep = false
    @State private var showLyrics = false
    /// 4.0.0 b139 (BUILD 2, punto 1): alto de los controles que bajan con las letras; las letras se estiran a ese hueco.
    @State private var idleControlsH: CGFloat = 0
    @State private var lyricsMounted = false
    /// 4.0.0 build 5: con las letras abiertas y sin tocarlas unos segundos, el reproductor de abajo baja; al mover las letras sube otra vez.
    @State private var lyricsIdle = false
    @State private var lyricsIdleTask: Task<Void, Never>?
    @State private var lyricsEditorSong: Song?
    /// 3.0.0 Alpha 11.8: «Vista de portada completa» del menú «...» (punto 7) — la carátula ocupa
    /// todo el ancho arriba y se funde con el fondo, manteniendo los controles debajo.
    @State private var fullCover = false
    /// 3.0.0 Alpha 11.4: «Editar canción» desde el menú «...» del reproductor.
    @State private var editSong: Song?
    @State private var queueEditing = false
    @State private var shareItems: ShareItems?
    /// b201 (BUILD 9, punto 4 rehecho): el modo coche es una pantalla apaisada propia (su captura),
    /// ya no solo botones grandes en el reproductor vertical.
    @State private var carScreen = false
    /// 3.0.0 Beta 1: la carátula VUELA de su sitio grande al hueco pequeño de la cabecera
    /// al abrir la cola (petición suya), no un fundido cruzado de dos carátulas.
    @Namespace private var coverNS
    // 3.2 beta 4: la radio ES este mismo reproductor en modo radio, no otra pantalla con el mismo
    // estilo: misma presentacion, asa, gesto de cierre, fondo, huecos y controles; solo cambia lo
    // que un directo no tiene (seek, letras, cola, EQ, temporizador, volumen del motor de canciones).
    @ObservedObject private var radio = RadioPlayer.shared
    @ObservedObject private var yax = YaxDJ.shared
    private var radioMode: Bool { radio.station != nil }
    private var radioPlaying: Bool { radio.phase == .playing || radio.phase == .loading }
    /// 3.0.0 Alpha 11.4: tinte del fondo según la carátula que suena.
    @State private var bgTint: Color?
    @ObservedObject private var mix = MixVisual.shared
    /// The song shown in titles: switches to the next one halfway through a Mix.
    private var shownSong: Song? {
        let id = mix.shownID(current: library.currentID)
        return id.flatMap { library.song(withID: $0) } ?? library.currentSong
    }
    /// 4.0.0 b140 (punto 4): en el vídeo de referencia la carátula llega a la esquina en ~0,3 s (9 fotogramas a 30 fps) con curva suave,
    /// no en 0,6 s. Todas las formas de abrir/cerrar letras y cola usan esta misma animación.
    static let coverCornerAnim: Animation = .easeInOut(duration: 0.3)
    private var expanded: Bool { detent == .large }
    private func wakeLyricsPlayer() {
        if lyricsIdle { withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.5)) { lyricsIdle = false } }
        lyricsIdleTask?.cancel()
        lyricsIdleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, showLyrics else { return }
            withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.6)) { lyricsIdle = true }
        }
    }
    @ScaledMetric(relativeTo: .subheadline) private var subtitleLine: CGFloat = 20
    /// 3.0.0 Beta 1: el panel cubre TODA la pantalla (detras del reloj y del indicador de home),
    /// asi que el reproductor se aparta solo de esas zonas con los inset reales del sistema.
    private var safeTop: CGFloat {
        platformSafeTop()
    }
    private var safeBottom: CGFloat {
        platformSafeBottom()
    }
    /// 3.0.0 Alpha 11.4: fondo del reproductor teñido por la carátula (28% del color medio sobre gris muy
    /// oscuro), en degradado vertical como en la app de referencia.
    private var playerBackground: some View {
        // 4.0.0 beta 4 rehecho (punto 10): modo ambiente como la app de referencia. La carátula
        // estirada (copia de 24 px en caché, sin blur en vivo) llena todo el fondo bajo un velo
        // oscuro suave, y encima un degradado teñido por el color medio de la carátula.
        var tint = Color(white: 0.16)
        if let bgTint, let ui = Optional(UIColor(bgTint)) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
                tint = Color(red: Double(r) * 0.5 + 0.08, green: Double(g) * 0.5 + 0.08, blue: Double(b) * 0.5 + 0.08)
            }
        }
        return ZStack {
            PlayerBackdrop(library: library, dim: 0.45)
            LinearGradient(colors: [tint.opacity(0.45), tint.opacity(0.22), Color.black.opacity(0.30)], startPoint: .top, endPoint: .bottom)
        }
        // 3.4 (petición suya): con la sesión Yax IA activa, SOLO el reproductor toma un
        // poquitín del color elegido en Ajustes. Fuera de la sesión, el fondo no cambia.
        .overlay(yax.active ? yax.tint.opacity(0.10) : Color.clear)
        .overlay { if yax.active { YaxPixelBackdrop(hue: YaxPixelData.currentHue) } }
        .animation(.smooth(duration: 0.5), value: yax.active)
    }
    private var motion: Animation? { reduceMotion ? nil : .spring(response: 0.23, dampingFraction: 0.9) }
    @Environment(\.horizontalSizeClass) private var hSize
    /// Cover size that leaves room for everything else (about 520 pt of title, bar and buttons), so nothing has to scroll.
    private func coverSide(_ geo: GeometryProxy) -> CGFloat {
        // 3.2 beta 4: en modo radio el extra de una cancion online previa no infla el logo.
        let extra: CGFloat = (!radioMode && library.currentSong?.onlineTrack != nil && library.online.isActive) ? 58 : 0
        let room = geo.size.height - 500 - extra
        // 3.0.0 Alpha 11.7: carátula al 80% del ancho, proporción del reproductor de la referencia.
        return max(120, min(geo.size.width * 0.80, room, hSize == .regular ? 540 : 10_000))
    }
    var body: some View { PhaseProbe(marker: "PLAYER") { playerBody } }
    private var playerBody: some View {
        GeometryReader { geo in
            let content = VStack(spacing: expanded ? 16 : 12) {
                    // 3.0.0 Beta 1: hueco superior de 44 pt para el asa de arrastre, DENTRO del
                    // reproductor. Asi el fondo del reproductor cubre toda la pantalla y no queda
                    // una banda de otro color detras del asa (antes el hueco lo ponia la capa de
                    // presentacion con un inset y el fondo no llegaba). El asa la dibuja la capa
                    // que presenta el panel; la propia del reproductor se quito (se veian dos).
                    Color.clear.frame(height: 44 + safeTop) // 44 del asa + lo que tape el reloj
                    // 3.0.0 Alpha 11.4: la cola se integra EN el reproductor (cabecera compacta, pastillas
                    // de modo y la lista), como en la captura de la app de referencia; ya no es una hoja
                    // aparte. AutoPlay no existe en MusiX: no se simula; las pastillas son los tres modos
                    // reales (aleatorio, repetir, Mix).
                    // 3.0.0 Alpha 11.8: fundido entre carátula/letras y cola, como en la referencia
                    // (ZStack para que el cambio sea un crossfade y no un salto de layout).
                    ZStack(alignment: .top) {
                    VStack(spacing: expanded ? 16 : 12) {
                    if expanded && fullCover && !showLyrics && !showQueue && !radioMode {
                        // The image is now behind the top half of the player. Keep the
                        // normal cover's layout slot so the title and controls do not move.
                        Color.clear.frame(height: coverSide(geo) + 4)
                            .contentShape(Rectangle())
                            // b199 (BUILD 9, punto 3): la letra sincronizada va ENCIMA de la carátula
                            // a toda pantalla (se quita en Ajustes > Reproductor).
                            .overlay { if coverLyrics { FullCoverLyrics(library: library, song: shownSong) } }
                            .onTapGesture { withAnimation(reduceMotion ? nil : Self.coverCornerAnim) { fullCover = false; showLyrics = true } }
                            .accessibilityAddTraits(.isButton).accessibilityLabel("Mostrar letras")
                    } else if expanded, let station = radio.station {
                        // 3.2 beta 4: en modo radio el hueco de la caratula lo ocupa el logo de la
                        // emisora con el mismo tamano, sombra y "latido" al sonar que la caratula.
                        RadioPlayerCover(station: station, side: coverSide(geo), playing: radio.phase == .playing,
                                         loading: radio.phase == .loading, reduceMotion: reduceMotion)
                    } else if expanded {
                        // 3.0.0 alpha 5: UNA sola carátula. Al abrir las letras, la misma carátula se hace
                        // pequeña a la izquierda y el título con el botón salen a su derecha. Antes eran dos
                        // carátulas enlazadas con matchedGeometryEffect y durante la animación se veían las dos.
                        BlendCover(library: library, full: true,
                                  size: (showLyrics || showQueue) ? 56 : coverSide(geo), accent: accent, visible: visible)
                            .matchedGeometryEffect(id: "playerCover", in: coverNS)
                            // b213: la carátula se oculta ANTES de poner los overlays (en b209-b212 se ocultaba también el vídeo, que es un overlay).
                            // b223 (punto 4): el vídeo TAMBIÉN se ve en la mini carátula con las letras o la
                            // cola abiertas (antes desaparecía y quedaba la imagen parada). En mini (56 pt) el
                            // videoclip va sin botón de ampliar ni mini mando; la carátula fija se oculta igual.
                            .modifier(HideCoverForVideo(online: library.online, active: true))
                            .overlay { if visible && !showLyrics && !showQueue { LocalVideoCover(library: library, side: coverSide(geo)) } }
                            .overlay { OnlineVideoOverlay(online: library.online, side: (showLyrics || showQueue) ? 56 : coverSide(geo), library: library, mini: showLyrics || showQueue) }
                            .overlay { if !showLyrics && !showQueue && !library.onlineStatus.isEmpty { ProgressView().controlSize(.large).tint(.white) } }
                            // b156 (BUILD 4, punto 1): elegir vídeo o imagen en pistas de YouTube (canciones y videoclips).
                            // b210: el iconito redondo se cambia por un deslizador imagen | vídeo, arriba y centrado.
                            .overlay(alignment: .top) { if !showLyrics && !showQueue { OnlineVisualSlider(online: library.online).padding(8) } }
                            .scaleEffect(showLyrics || showQueue || library.isPlaying || reduceMotion ? 1 : 0.9)
                            .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.58), value: library.isPlaying)
                            .shadow(color: .white.opacity(0.04), radius: 20, y: 8)
                            .padding(.top, 4)
                            .contentShape(Rectangle()).onTapGesture { withAnimation(reduceMotion ? nil : Self.coverCornerAnim) { if showQueue { showQueue = false } else { showLyrics.toggle() } } }
                            .accessibilityAddTraits(.isButton).accessibilityLabel(showQueue ? "Ocultar cola" : (showLyrics ? "Ocultar letras" : "Mostrar letras"))
                            .frame(maxWidth: .infinity, alignment: (showLyrics || showQueue) ? .leading : .center)
                            .overlay {
                                if showLyrics || showQueue {
                                    // 3.0.0 Alpha 11.8: cabecera compacta con estrella y «...» también en
                                    // letras, como en la referencia (antes solo había una flecha de cierre;
                                    // las letras se cierran tocando la carátula o el botón de abajo).
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(shownSong?.displayTitle ?? "Musyx").font(yax.active ? Font.system(.headline, design: .monospaced).weight(.bold) : .system(.headline, weight: .bold)).lineLimit(1)
                                                ExplicitBadge(known: shownSong?.isExplicit)
                                            }
                                            artistLink(shownSong, font: yax.active ? Font.system(.subheadline, design: .monospaced) : .subheadline, lines: 1)
                                        }
                                        Spacer(minLength: 0)
                                        PlayerSongActions(song: shownSong, fav: shownSong.map { library.isFav($0) } ?? false, yaxActive: yax.active, accentName: accentName, effects: false, pixel: true, stateKey: menuKey,
                                                          toggleFav: { s in withAnimation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.6)) { library.toggleFavoriteAny(s) } },
                                                          menuContent: { playerMenu }).equatable()
                                    }
                                    .padding(.leading, 68)
                                    .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.3).delay(0.15)),
                                                            removal: .opacity.animation(.easeInOut(duration: 0.2))))
                                }
                            }
                            // b215: con historial, la cabecera (carátula, título, ★, «...») es la fila de la canción actual DENTRO de la lista y se mueve con ella, como en el vídeo.
                            .frame(height: (showQueue && !library.queueHistory.isEmpty) ? 0 : nil)
                            .opacity((showQueue && !library.queueHistory.isEmpty) ? 0 : 1)
                            .allowsHitTesting(!(showQueue && !library.queueHistory.isEmpty))
                    }
                    if showQueue && !radioMode {
                        VStack(spacing: expanded ? 16 : 12) {
                            // b209: las pastillas ahora van DENTRO de la lista (un solo scroll, como el video de referencia).
                            // The real list fades in with the rest (same fade as Letras). Only its first rows are built at opening;
                            // the whole list is built after the animation (queueMounted), so the opening has less to lay out.
                            queueList.listStyle(.plain).frame(maxWidth: .infinity, maxHeight: .infinity)
                                .scrollContentBackground(.hidden)
                        }
                        .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.35).delay(0.15)),
                                                removal: .opacity.animation(.easeInOut(duration: 0.25))))
                    } else if expanded && showLyrics && !radioMode {
                        ZStack {
                            // 4.0.0 b141 (punto 4, causa probable): una letra YA descargada (musica local) se construia entera
                            // (TimelineView, palabras) en el primer fotograma de la animacion de la caratula; en streaming sale primero
                            // «Buscando letra…» (ligero). Ahora la letra se monta cuando la caratula ya llego a la esquina (0,3 s).
                            if lyricsMounted {
                                LyricsPane(library: library, visible: visible, onEdit: { lyricsEditorSong = library.currentSong })
                                    // b209 (BUILD 11): la letra aparece desde el desenfoque (video de referencia), tras ~0,5 s de hueco vacio.
                                    .transition(.opacity.combined(with: .modifier(active: LyricsBlurIn(radius: 16), identity: LyricsBlurIn(radius: 0))).animation(.easeOut(duration: 0.7)))
                            }
                        }
                            .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in wakeLyricsPlayer() })
                            .simultaneousGesture(TapGesture().onEnded { wakeLyricsPlayer() })
                            .fontDesign(yax.active ? .monospaced : nil)
                            .frame(minHeight: 150, maxHeight: .infinity)
                            // 4.0.0 b141 (punto 1): desvanecido suave abajo (44 pt) en vez de corte seco contra los botones de abajo.
                            .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 44) } }
                            // 4.0.0 b139/b140 (punto 4): la letra entra DESPUES de que la caratula llegue a la esquina (0,3 s), como en online.
                            // 4.0.0 b139 (BUILD 2, punto 1): al bajar los controles las letras ocupan su hueco (antes quedaba un cuadro vacio).
                            .padding(.bottom, (lyricsIdle && expanded && showLyrics) ? -idleControlsH : 0)
                            // 3.0.0 Beta 1: al CERRAR las letras el fundido ya no lleva retraso; antes
                            // esperaba 0.2 s y la letra se quedaba flotando sobre la caratula y el
                            // titulo que ya habian vuelto, y parecia que se cerraba sin animacion.
                            // b220 (punto 2): la SALIDA de la letra vuelve a ser solo un fundido rápido
                            // (0,25 s), sin el encogido de b216: rápido y mucho más sutil, como pedía.
                            .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.3).delay(0.3)),
                                                    removal: .opacity.animation(.easeInOut(duration: 0.25))))
                    }
                    if !showQueue && !(expanded && showLyrics) { HStack(spacing: 14) {
                        if radioMode, let station = radio.station {
                            if !expanded { RadioLogo(station: station, size: 62) }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(station.name).font(expanded ? .title3 : .headline).fontWeight(.bold).lineLimit(2)
                                Text(radio.phase == .loading ? L("Conectando…") : (radio.message.isEmpty ? "En directo" : radio.message))
                                    .font(.subheadline).foregroundStyle(Color.secondary).lineLimit(2)
                                if radio.phase == .loading { ProgressView().controlSize(.small).tint(accent) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                        if !expanded { BlendCover(library: library, full: false, size: 62, accent: accent, visible: visible).onTapGesture { withAnimation(reduceMotion ? nil : Self.coverCornerAnim) { showLyrics = true; detent = .large } }.accessibilityAddTraits(.isButton).accessibilityLabel("Mostrar letras") }
                        // 3.0.0 Alpha 11: título a la izquierda con corazón y «...» a la derecha, como en las capturas.
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 7) {
                                Text(yax.presenting ? "Yax IA" : (shownSong?.displayTitle ?? "Musyx"))
                                    .font(yax.active ? Font.system(expanded ? .title2 : .headline, design: .monospaced) : (expanded ? .system(size: 24, weight: .bold) : .headline)).fontWeight(.bold).lineLimit(2)
                                    .minimumScaleFactor(0.75)
                                if !yax.presenting { ExplicitBadge(known: shownSong?.isExplicit) }
                            }
                            Group {
                            if !yax.presenting && !library.isFading && library.onlineStatus.isEmpty {
                                artistLink(shownSong, font: yax.active ? Font.system(expanded ? .title3 : .subheadline, design: .monospaced) : (expanded ? .system(size: 21, weight: .regular) : .subheadline), lines: 2)
                            } else {
                            Text(yax.presenting ? L("Presentando tus canciones") : (library.isFading ? LF("Mix: %@", library.currentFadeTitle) : library.onlineStatus))
                                .font(.subheadline).foregroundStyle(library.onlineStatus.isEmpty ? Color.secondary : accent).lineLimit(2)
                            }
                            }
                            // 3.4.11 (hipótesis, sin probar en dispositivo): con una canción online el texto de estado cambia de 1 a 2 líneas y de «artista» a «estado»;
                            // se reserva siempre el alto de 2 líneas para que ese cambio no mueva el bloque.
                            .frame(minHeight: (!radioMode && library.currentSong?.onlineTrack != nil && library.online.isActive) ? subtitleLine * 2 : nil, alignment: .topLeading)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        // b207: al cambiar de canción el bloque título+artista se funde suave con el nuevo
                        // (fundido cruzado de 0,35 s), en vez de cambiar de golpe. Reduce movimiento lo quita.
                        .id(shownSong?.id)
                        .transition(.opacity)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: shownSong?.id)
                        // 3.4.8: el indicador de carga ya no suma altura al bloque del título (al aparecer/desaparecer con el estado
                        // de una canción online movía todo el reproductor); se dibuja encima, sin ocupar sitio.
                        .overlay(alignment: .bottomTrailing) { if !library.onlineStatus.isEmpty { ProgressView().controlSize(.small).tint(accent) } }
                        PlayerSongActions(song: shownSong, fav: shownSong.map { library.isFav($0) } ?? false, yaxActive: yax.active, accentName: accentName, effects: true, pixel: true, stateKey: menuKey,
                                          toggleFav: { s in withAnimation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.6)) { library.toggleFavoriteAny(s) } },
                                          menuContent: { playerMenu }).equatable()
                        }
                    } }
                    }
                    // 3.0.0 Beta 1: la zona central ocupa SIEMPRE todo el alto disponible, se abra
                    // o no letras/cola: el diseño ya no se "estira" al cambiar (queja suya) y los
                    // controles no se mueven nunca, como en la app de referencia.
                    }.frame(maxHeight: .infinity, alignment: .top)
                    // 3.2 beta 4: al cambiar cancion <-> radio la zona central hace un fundido, no un salto.
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: radioMode)
                    Group {
                    if radioMode {
                        RadioLiveRow(loading: radio.phase == .loading, message: radio.message)
                    } else {
                        PlayerProgress(clock: library.clock, accent: accent, playing: library.isPlaying, visible: visible, pixel: yax.active, seek: { library.seek(to: $0) }).id(library.currentID)
                    }
                    // 3.0.0 Alpha 11: fila de controles de las capturas: EQ, atrás, play, adelante y temporizador.
                    if radioMode {
                        HStack(spacing: 0) {
                            Button { Haptics.tap(); radio.stop() } label: {
                                Image(systemName: "power").font(.title3).foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                            }.accessibilityLabel(L("Apagar la radio"))
                            Button { Haptics.tap(); prevTick += 1; radio.step(-1) } label: {
                                Image(systemName: "backward.end.fill").font(.system(size: 27)).foregroundStyle(.white)
                                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : prevTick)
                                    .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                            }.buttonStyle(PlayPressStyle()).accessibilityLabel(L("Emisora anterior"))
                            Button { Haptics.tap(); radio.toggle() } label: {
                                Image(systemName: radioPlaying ? "pause.fill" : "play.fill").playMorph(radioPlaying)
                                    .font(.system(size: expanded ? 44 : 36, weight: .semibold))
                                    .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: expanded ? 108 : 80)
                                    .contentShape(Rectangle())
                            }.buttonStyle(PlayPressStyle()).accessibilityLabel(radioPlaying ? L("Pausar") : L("Reproducir"))
                            Button { Haptics.tap(); nextTick += 1; radio.step(1) } label: {
                                Image(systemName: "forward.end.fill").font(.system(size: 27)).foregroundStyle(.white)
                                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : nextTick)
                                    .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                            }.buttonStyle(PlayPressStyle()).accessibilityLabel(L("Emisora siguiente"))
                            // El temporizador de sueno no detiene la radio (finishSleep solo pausa el
                            // motor de canciones): hueco vacio para conservar la geometria de 5 celdas.
                            Color.clear.frame(maxWidth: .infinity, minHeight: 50)
                        }.padding(.vertical, expanded ? 4 : 0)
                    } else {
                    HStack(spacing: 0) {
                        Button { Haptics.tap(); showEQ = true } label: {
                            Group { if yax.active { YaxIcon(symbol: "slider.vertical.3", pixel: true, size: 22) } else { Image(systemName: "slider.vertical.3").font(.title3) } }
                                .foregroundStyle(library.eqEnabled ? accent : Color.white)
                                .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                        }.accessibilityLabel("Ecualizador")
                        // b224 (punto 5 corregido por él): los botones de pasar canción del reproductor
                        // normal llevan SU diseño de referencia: doble triángulo blanco sin barra
                        // (backward.fill / forward.fill), como el play de siempre. Solo cambia el icono.
                        Button { Haptics.tap(); editing = false; prevTick += 1; library.previous() } label: {
                            Group { if yax.active { YaxIcon(symbol: "backward.fill", pixel: true, size: 26) } else { Image(systemName: "backward.fill").font(.system(size: 27)) } }.foregroundStyle(.white)
                                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : prevTick)
                                .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                        }.buttonStyle(PlayPressStyle()).accessibilityLabel(L("Anterior"))
                        Button { Haptics.tap(); library.togglePlayback() } label: {
                            Group {
                                if yax.active { YaxIcon(symbol: library.playbackRequested ? "pause.fill" : "play.fill", pixel: true, size: (expanded ? 44 : 36)) }
                                else { Image(systemName: library.playbackRequested ? "pause.fill" : "play.fill").playMorph(library.playbackRequested) }
                            }
                                .font(.system(size: expanded ? 44 : 36, weight: .semibold))
                                .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: expanded ? 108 : 80)
                                .contentShape(Rectangle())
                        }.buttonStyle(PlayPressStyle()).accessibilityLabel(library.playbackRequested ? L("Pausar") : L("Reproducir"))
                        Button { Haptics.tap(); editing = false; nextTick += 1; library.next() } label: {
                            Group { if yax.active { YaxIcon(symbol: "forward.fill", pixel: true, size: 26) } else { Image(systemName: "forward.fill").font(.system(size: 27)) } }.foregroundStyle(.white)
                                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : nextTick)
                                .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                        }.buttonStyle(PlayPressStyle()).accessibilityLabel(L("Siguiente"))
                        Button { Haptics.tap(); showSleep = true } label: {
                            Group { if yax.active { YaxIcon(symbol: "moon.zzz", pixel: true, size: 22) } else { Image(systemName: sleepActive ? "moon.zzz.fill" : "moon.zzz").font(.title3) } }
                                .foregroundStyle(sleepActive ? accent : Color.white)
                                .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                        }.accessibilityLabel(L("Temporizador y sonidos de noche"))
                    }.padding(.vertical, expanded ? 4 : 0)
                    }
                    // 3.0.0 Alpha 11: volumen del reproductor y fila inferior (letras, AirPlay, cola), como en las capturas.
                    // 3.2 beta 5: la fila de volumen también en modo radio — mismo slider, mismo volumen
                    // del usuario; la radio lo respeta (baseVolume en RadioPlayer). Paridad con el modo normal.
                    HStack(spacing: 12) {
                        Group { if yax.active { YaxIcon(symbol: "speaker.fill", pixel: true, size: 16) } else { Image(systemName: "speaker.fill").font(.caption) } }.foregroundStyle(.secondary)
                        // 4.0.0 beta 4 rehecho (punto 14): en iPhone/iPad la línea mueve el volumen REAL
                        // del dispositivo (MPVolumeView). Con Yax activo se mantiene el slider de píxeles
                        // del motor; en Mac, el volumen interno de siempre.
                        Group {
                            #if os(iOS)
                            if yax.active { PlayerVolumeSlider(library: library, pixel: true) }
                            else { ThickVolumeBar().frame(height: 24) }
                            #else
                            PlayerVolumeSlider(library: library, pixel: yax.active)
                            #endif
                        }
                        Group { if yax.active { YaxIcon(symbol: "speaker.wave.3.fill", pixel: true, size: 16) } else { Image(systemName: "speaker.wave.3.fill").font(.caption) } }.foregroundStyle(.secondary)
                    }.padding(.horizontal, 6)
                    }
                    // 4.0.0 b140 (causa real del punto 1): .background sobre un Group se aplica a CADA hijo, asi que b139 solo medía una fila (~24 pt)
                    // y las letras apenas crecían. Ahora cada fila aporta su alto por PreferenceKey y se SUMAN (+ los 3 huecos del VStack).
                    .background { GeometryReader { g in Color.clear.preference(key: IdleControlsHKey.self, value: g.size.height) } }
                    .modifier(LyricsIdleDown(hidden: lyricsIdle && expanded && showLyrics))
                    HStack {
                        if radioMode {
                            VStack(spacing: 2) {
                                RoutePicker().frame(width: 28, height: 28)
                                Text(library.outputRoute).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(maxWidth: .infinity)
                                .accessibilityLabel(L("Salida de audio: ") + library.outputRoute)
                        } else {
                        // 3.0.0 Alpha 11.8: el botón activo lleva círculo gris (no solo tinte), y letras
                        // y cola se cambian entre sí con fundido, como en la referencia.
                        Button { withAnimation(reduceMotion ? nil : Self.coverCornerAnim) { if showQueue { showQueue = false }; showLyrics.toggle(); if showLyrics { detent = .large } } } label: {
                            Group { if yax.active { YaxIcon(symbol: "quote.bubble", pixel: true, size: 22) } else { Image(systemName: "quote.bubble").font(.title3) } }
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .background(showLyrics && !showQueue ? Color(white: 0.22) : Color.clear, in: Circle())
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.accessibilityLabel(showLyrics ? "Ocultar letras" : "Mostrar letras")
                        // b201 (BUILD 9, punto 4): compartir se fue al menú «...»; la fila de abajo
                        // vuelve a ser letras, AirPlay y cola, como en la referencia.
                        VStack(spacing: 2) {
                            RoutePicker().frame(width: 28, height: 28)
                            Text(library.outputRoute).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity)
                            .accessibilityLabel(L("Salida de audio: ") + library.outputRoute)
                        Button { Haptics.select(); withAnimation(reduceMotion ? nil : Self.coverCornerAnim) { if showLyrics { showLyrics = false }; showQueue.toggle(); detent = .large } } label: {
                            Group { if yax.active { YaxIcon(symbol: "list.bullet", pixel: true, size: 22) } else { Image(systemName: "list.bullet").font(.title3) } }
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .background(showQueue ? Color(white: 0.22) : Color.clear, in: Circle())
                                .overlay(alignment: .topTrailing) {
                                    if library.shuffle { Image(systemName: "shuffle").font(.system(size: 9, weight: .bold)).foregroundStyle(.black).padding(4).background(accent, in: Circle()) }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Mostrar cola")
                        }
                    }.padding(.horizontal, 25)
                    if !radioMode, let sleepEnd = library.sleepEndsAt {
                        HStack(spacing: 6) {
                            Image(systemName: "moon.zzz.fill")
                            Text("Se detiene en")
                            Text(sleepEnd, style: .timer).monospacedDigit()
                        }.font(.caption).foregroundStyle(.secondary)
                    } else if !radioMode, library.sleepAfterSong {
                        Label("Se detiene al acabar esta canción", systemImage: "moon.zzz.fill").font(.caption).foregroundStyle(.secondary)
                    }
                    if !radioMode, let ambientEnd = library.ambientEndsAt, let kind = AmbientPlayer.shared.current {
                        HStack(spacing: 6) {
                            Image(systemName: kind.icon)
                            Text(kind.title)
                            Text(ambientEnd, style: .timer).monospacedDigit()
                        }.font(.caption).foregroundStyle(.secondary)
                    }

                }
                .buttonStyle(MusixPressStyle())
                .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 12 + safeBottom) // safeBottom: la fila de abajo no queda bajo el indicador de home
                .frame(maxWidth: hSize == .regular ? 600 : 500).frame(maxWidth: .infinity)
                // b223 (punto 1): el indicador de descarga FLOTA como pastilla arriba (overlay): al
                // aparecer ya no empuja la estrella ni el menú «...» hacia arriba (petición suya: «los
                // tres puntos se suben recargando»). Sigue viéndose igual de claro, sin mover nada.
                .overlay(alignment: .top) {
                    if !radioMode, let onlineTrack = library.currentSong?.onlineTrack, library.online.isActive {
                        let audioP = library.downloadProgress[MusicLibrary.downloadKey(onlineTrack)]
                        let videoP = library.videoDownloadProgress[MusicLibrary.videoKey(onlineTrack)]
                        if audioP != nil || videoP != nil {
                            VStack(spacing: 6) {
                                if let audioP { DownloadProgressLine(icon: "arrow.down.circle", title: L("Descargando canción"), value: audioP, accent: accent) }
                                if let videoP { DownloadProgressLine(icon: "film", title: L("Descargando vídeo"), value: videoP, accent: accent) }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                            .padding(.top, 50 + safeTop)
                        }
                    }
                }
            // 2.6.3: fixed layout. It only becomes scrollable when the content really does not fit (small screen, extra rows).
            // 3.0.0 alpha 2: con las letras abiertas el reproductor NO se desplaza ni se arrastra: solo se mueven las letras.
            Group {
                // 4.0.0 b142 (punto 4, CAUSA REAL de que la carátula local animara mal): con streaming el reproductor ampliado SIEMPRE usaba esta rama
                // (alto fijo), asi que al abrir letras la vista no cambiaba de identidad y la carátula viajaba a la esquina. Con musica local, sin letras
                // se usaba la otra rama (ViewThatFits) y al abrir letras SwiftUI destruia y recreaba todo el contenido: no habia animacion de la carátula.
                // Ahora el local usa EXACTAMENTE la misma rama que el online.
                if (expanded && showLyrics) || showQueue || (expanded && !radioMode) {
                    // 0.5.13: cover-only online view also gets a finite height, not a scroll fallback.
                    content.frame(height: geo.size.height)
                } else {
                    ViewThatFits(in: .vertical) {
                        content
                        ScrollView { content }.scrollBounceBehavior(.basedOnSize)
                    }
                }
            }
            // 2.6.8: vertically centered so the player does not sit high; the scroll fallback still starts at the top on small screens.
            // 3.4.8: con una canción online (fila extra «Guardar / Cerrar online») el contenido mide casi lo mismo que la pantalla y
            // cualquier cambio de pocos puntos alternaba entre «centrado» y «scroll desde arriba»: el reproductor se movía.
            // Ahí se ancla arriba en los dos casos para que no cambie de sitio.
            .frame(maxHeight: .infinity, alignment: (!radioMode && library.currentSong?.onlineTrack != nil && library.online.isActive) ? .top : .center)
            .background(alignment: .top) {
                if expanded && fullCover && !showLyrics && !showQueue {
                    FullCoverBackdrop(library: library, id: shownSong?.id)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        // 3.0.0 Alpha 11: fondo plano gris oscuro del nuevo diseño (el borroso de carátula queda retirado).
        .background(Color.clear)
        .sheet(item: $shareItems) { item in ActivityView(items: item.items).presentationDetents([.medium, .large]) }
        .sheet(item: $lyricsEditorSong) { LyricsEditor(song: $0) }
        // b201 (BUILD 9, punto 4 rehecho): pantalla de modo coche (apaisada, su captura). Se abre
        // desde el menú «...» y sola al agrandar el reproductor con el modo activo en Ajustes.
        .fullScreenCover(isPresented: $carScreen) { CarModeView(library: library, accent: accent) }
        .onChange(of: expanded) { _, isExpanded in
            if carMode, isExpanded, !radioMode, !carScreen { carScreen = true }
        }
        // 3.0.0 alpha 3: hoja del Mando, igual que la del ecualizador (se baja tirando de ella)
        .sheet(isPresented: $showMando) {
            NavigationStack {
                MandoView(library: library, accent: accent)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Listo") { showMando = false } } }
            }
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            .tint(accent).preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showEQ) {
            // 3.0.0 Alpha 11.4: la hoja lleva su propia cabecera (Activar / título / ✓), como en la captura.
            EQSettings(library: library)
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                .tint(accent).preferredColorScheme(.dark)
        }
        .sheet(item: $editSong) { song in SongEditor(library: library, accent: accent, song: song) }
        .sheet(isPresented: $showSleep) {
            SleepTimerSheet(library: library, accent: accent)
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                .tint(accent).preferredColorScheme(.dark)
        }
.tint(accent).accentColor(accent).preferredColorScheme(.dark)
        .animation(motion, value: expanded)
                .animation(showQueue ? motion : nil, value: library.queueIDs)
                .animation(showQueue ? motion : nil, value: library.userQueue)
        .onChange(of: showQueue) { _, open in
            PanelDrag.blocked = open || (expanded && showLyrics); if !open { queueEditing = false; queueMounted = false }
            if open && !reduceMotion { Task { @MainActor in try? await Task.sleep(nanoseconds: 750_000_000); if showQueue { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { queueMounted = true } } } }
            else if open { queueMounted = true }
        }
        .onAppear { queueMounted = showQueue }
        .onPreferenceChange(IdleControlsHKey.self) { h in idleControlsH = h + 48 }
        .onChange(of: showLyrics) { _, open in
            PanelDrag.blocked = open || showQueue
            if open {
                wakeLyricsPlayer()
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: reduceMotion ? 0 : 500_000_000)
                    if showLyrics { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.7)) { lyricsMounted = true } }
                }
            } else { lyricsIdleTask?.cancel(); lyricsIdle = false; lyricsMounted = false }
        }
        .onChange(of: detent) { _, _ in PanelDrag.blocked = (expanded && showLyrics) || showQueue }
        .onDisappear { Diagnostics.log("PLAYER desaparece"); PanelDrag.blocked = false }
        .background(playerBackground.ignoresSafeArea())
        // 3.4: pastilla «Yax IA» arriba mientras la sesión está activa (petición suya: que al darle
        // a la tarjeta se vea que el reproductor es de Yax). No tapa controles.
        .overlay(alignment: .top) {
            if yax.active, expanded {
                // 3.4.2: valores calculados antes de la cadena para que el compilador no se atasque.
                let badgeTitle: String = "Yax IA"
                let badgeOpacity: Double = 0.95
                let badgeA11y: String = "Sesión Yax IA activa, con su voz grabada y orden por estadísticas"
                Label(badgeTitle, systemImage: "sparkles")
                    .font(.system(.caption, design: .monospaced).weight(.heavy)).foregroundStyle(.black)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(yax.tint.opacity(badgeOpacity), in: Rectangle())
                    .overlay(Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 2))
                    .padding(.top, 54)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .accessibilityLabel(badgeA11y)
            }
        }
        .task(id: library.currentID) {
            let image = library.currentID.flatMap { library.artwork[$0] }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) {
                bgTint = image.flatMap(musixAverageColor).map { Color(uiColor: $0) }
            }
        }
        .onAppear { Diagnostics.log("PLAYER aparece"); library.refreshRoute() }
        .modifier(KeepAwakeModifier(active: keepAwake && visible && library.isPlaying))
#if DEBUG && targetEnvironment(simulator)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("musyxDemo"))) { note in
            let name = note.object as? String ?? ""
            if name == "queue" || name == "queue-history" { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { showQueue = true } }
        }
#endif
        // 3.0.3 Beta 2: con el panel aparcado el estado ya no se reinicia solo al cerrar; al
        // reabrir se restaura el mismo estado inicial de antes (caratula, sin cola ni letras).
        .onChange(of: visible) { _, isVisible in
            if isVisible { showQueue = false; queueEditing = false; showLyrics = false; fullCover = false }
            else {
                // 4.0.0 beta 4 rehecho (punto 1): al cerrar con las letras abiertas, el panel
                // aparcado se reconfiguraba ANIMADO dentro de la transición de cierre y su captura
                // salía como un cuadrado blanco. Ahora el estado se reinicia SIN animación en
                // cuanto el panel deja de verse, no al reabrir.
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { showQueue = false; queueEditing = false; showLyrics = false; fullCover = false; lyricsIdle = false }
            }
        }
        .onChange(of: library.currentID) { _, _ in
            editing = false

        }
    }
    /// Artists first, then the album, each in its own list.
    /// 3.0.0 Alpha 11: el menú «...» del reproductor (capturas): favorito, modos, artista/álbum, letras,
    /// ecualizador, Mando, compartir y listas. Todo lo que antes tenía botón propio sigue aquí.
    // 3.0.0 Alpha 11.4: orden y rótulos del menú «...» de la app de referencia (Favorito, Exportar,
    // Editar canción, Añadir a lista, Ir a, Eliminar), con las funciones reales de MusiX. No se incluyen
    // «Vista de portada completa», «Mood» ni «Ver canción»: no existen en MusiX. Las funciones extra de
    // MusiX (modo, letras, EQ, mando) quedan debajo.
    private var menuKey: Int {
        var h = Hasher()
        h.combine(library.shuffle); h.combine(library.mixEnabled); h.combine(library.crossfadeEnabled)
        h.combine(library.repeatMode == .off ? 0 : (library.repeatMode == .all ? 1 : 2))
        h.combine(carMode); h.combine(library.playlists.count); h.combine(library.currentID); h.combine(library.online.track?.id)
        // b220 (punto 4): fuera `library.songs.count` (b216): al terminar una descarga o al guardar una
        // canción cambiaba la clave y el menú «...» abierto se cerraba de golpe ("se recarga").
        // b222: también fuera el estado de descarga de la canción (lo añadió b220 y seguía cerrando el
        // menú al completarse una descarga); el rótulo puede quedar viejo hasta reabrir, preferible.
        return h.finalize()
    }
    @ViewBuilder private var playerMenu: some View {
        if let song = shownSong {
            Button(library.isFav(song) ? L("Quitar favorito") : L("Favorito"), systemImage: library.isFav(song) ? "star.fill" : "star") {
                withAnimation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.6)) { library.toggleFavoriteAny(song) }
            }
            // b201 (BUILD 9, feedback suyo): «Exportar» sale del menú; compartir ahora genera la
            // tarjeta chula de lo que suena (la misma del Wrapped), y el modo coche también entra aquí.
            Button { Haptics.select(); shareNowPlaying() } label: { Label("Compartir lo que suena", systemImage: "square.and.arrow.up") }
                .disabled(library.currentSong == nil && library.online.track == nil)
            Button(carMode ? L("Modo coche ✓") : L("Modo coche"), systemImage: "car.fill") {
                Haptics.select(); carMode.toggle()
                if carMode && !radioMode { carScreen = true }
            }
            Button { editSong = song } label: { Label("Editar canción", systemImage: "pencil") }
            Menu {
                if library.playlists.isEmpty { Text("Crea una playlist en la pestaña Playlist") }
                ForEach(library.playlists) { list in
                    Button(list.name) { addCurrent(to: list) }
                }
            } label: { Label("Añadir a lista", systemImage: "text.badge.plus") }
        }
        jumpMenu
        Section {
            Button { lyricsEditorSong = library.currentSong } label: { Label("Letras", systemImage: "text.alignleft") }
            Button { withAnimation(reduceMotion ? nil : Self.coverCornerAnim) { showLyrics = true; detent = .large } } label: { Label("Ver letras", systemImage: "quote.bubble") }
            Button { Haptics.tap(); showEQ = true } label: { Label("Ecualizador", systemImage: "slider.vertical.3") }
            Button { Haptics.tap(); showMando = true } label: { Label("Mando", systemImage: "airplayaudio") }
        }
        Section(L("Modo")) {
            Button(library.shuffle ? L("Aleatorio ✓") : L("Aleatorio"), systemImage: "shuffle") { Haptics.select(); library.shuffle.toggle() }
            Button(library.mixEnabled ? L("Mix ✓") : L("Mix"), systemImage: "arrow.triangle.merge") { Haptics.select(); library.mixEnabled.toggle() }
            Button(library.crossfadeEnabled ? L("Fundido ✓") : L("Fundido"), systemImage: "arrow.triangle.swap") { Haptics.select(); library.crossfadeEnabled.toggle() }
            Button(repeatLabel, systemImage: library.repeatMode == .one ? "repeat.1" : "repeat") { Haptics.select(); library.cycleRepeat() }
        }
        // b216: en una canción de streaming, el «...» ofrece descargar la canción, descargar el vídeo y guardarla en la biblioteca.
        if let track = shownSong?.onlineTrack ?? library.online.track {
            Section(L("Streaming")) {
                Button { Haptics.select(); library.downloadOnline(track) } label: { Label(library.isDownloaded(track) ? L("Canción descargada") : L("Descargar canción"), systemImage: "arrow.down.circle") }
                    .disabled(library.isDownloaded(track))
                if track.source == .youtube {
                    Button { Haptics.select(); library.downloadVideo(track) } label: { Label(library.isVideoDownloaded(track) ? L("Vídeo descargado") : L("Descargar vídeo"), systemImage: "film") }
                        .disabled(library.isVideoDownloaded(track))
                }
                Button { Haptics.select(); library.saveOnline(track, checkDuplicates: true) } label: { Label(L("Guardar en biblioteca"), systemImage: "plus.square.on.square") }
                // b220 (punto 1): la fila de abajo del reproductor desaparece; «Cerrar online» vive aquí.
                if library.online.isActive {
                    Button { Haptics.select(); library.leaveOnline() } label: { Label(L("Cerrar online"), systemImage: "xmark.circle") }
                }
            }
        }
        Button { Haptics.select(); withAnimation(motion) { library.replayHistoryAfterCurrent() } } label: { Label(L("Volver a reproducir lo escuchado"), systemImage: "arrow.counterclockwise") }
        if let song = shownSong, library.song(withID: song.id) != nil {
            Button(role: .destructive) { delete(song) } label: { Label(L("Eliminar"), systemImage: "trash") }
        }
    }
    private var repeatLabel: String {
        switch library.repeatMode { case .off: return L("Repetir"); case .all: return L("Repetir todo ✓"); case .one: return L("Repetir una ✓") }
    }
    // 3.0.0 Alpha 11.4: submenú «Ir a» con «Ir al álbum» / «Ir al artista» (título + nombre debajo),
    // como en la captura de la app de referencia.
    /// 3.4.8: el nombre del artista abre su pantalla (uno: directo; varios: un menú con cada uno). El menú «...» sigue igual.
    @ViewBuilder private func artistLink(_ song: Song?, font: Font, lines: Int) -> some View {
        let text = song?.displayArtist ?? ""
        let names = ArtistCredit.names(OnlineArtistScreen.cleanCredit(text)).filter { !$0.isEmpty && $0 != "Archivo local" }
        if song != nil, !names.isEmpty {
            if names.count == 1, let name = names.first {
                Button { Haptics.tap(); goArtist(name) } label: {
                    Text(text).font(font).foregroundStyle(.secondary).lineLimit(lines).multilineTextAlignment(.leading)
                }.buttonStyle(.plain).accessibilityLabel(L("Ir al artista: ") + name)
            } else {
                Menu {
                    ForEach(names, id: \.self) { name in
                        Button { Haptics.tap(); goArtist(name) } label: { Label(L("Ir al artista: ") + name, systemImage: "person.crop.circle") }
                    }
                } label: {
                    Text(text).font(font).foregroundStyle(.secondary).lineLimit(lines).multilineTextAlignment(.leading)
                }.accessibilityLabel(L("Ir al artista"))
            }
        } else {
            Text(text).font(font).foregroundStyle(.secondary).lineLimit(lines)
        }
    }
    @ViewBuilder private var jumpMenu: some View {
        let song = shownSong
        let names = ArtistCredit.names(OnlineArtistScreen.cleanCredit(song?.displayArtist ?? "")).filter { !$0.isEmpty && $0 != "Archivo local" }
        let album = (song != nil && library.song(withID: song!.id) != nil) ? (song!.album ?? "") : ""
        if !names.isEmpty || !album.isEmpty {
            Menu {
                if !album.isEmpty, let song {
                    // 3.4 (petición suya): el nombre va EN la etiqueta; con el texto secundario debajo
                    // el menú no lo mostraba («que ponga el nombre de los artistas, porque no los pone»).
                    Button { Haptics.tap(); goAlbum(song) } label: {
                        Label(L("Ir al álbum: ") + album, systemImage: "square.stack")
                    }
                }
                ForEach(names, id: \.self) { name in
                    Button { Haptics.tap(); goArtist(name) } label: {
                        Label(L("Ir al artista: ") + name, systemImage: "person.crop.circle")
                    }
                }
            } label: { Label("Ir a", systemImage: "arrow.turn.up.right") }
        }
    }
    private var sleepActive: Bool { library.sleepEndsAt != nil || library.sleepAfterSong || library.ambientEndsAt != nil }
    /// 3.0.0 Alpha 11.4: cabecera compacta del reproductor con la cola abierta (carátula pequeña, título,
    /// estrella y «...»), como en la captura de la app de referencia.
    private func queuePill(_ symbol: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button { Haptics.select(); action() } label: {
            Image(systemName: symbol).font(.body.weight(.semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(maxWidth: .infinity).frame(height: 46)
                .background(on ? accent : Color(white: 0.22), in: Capsule())
        }.accessibilityLabel(label)
    }
    /// b213: cuarta pastilla como en el video: clara, con dos círculos que se solapan. Vuelve a poner en cola todo lo escuchado desde ese punto.
    private var replayPill: some View {
        // b216: el último botón es el de Mix (iconos de dos círculos como en el vídeo); capsulas, no rectángulos.
        let on = library.mixEnabled
        return Button { Haptics.select(); library.mixEnabled.toggle() } label: {
            ZStack {
                Circle().stroke(on ? Color.black.opacity(0.45) : Color.white.opacity(0.7), lineWidth: 2).frame(width: 15, height: 15).offset(x: -5)
                Circle().fill(on ? Color.black.opacity(0.75) : Color.white.opacity(0.9)).frame(width: 15, height: 15).offset(x: 5)
            }
            .frame(maxWidth: .infinity).frame(height: 46)
            .background(on ? Color(white: 0.82) : Color(white: 0.22), in: Capsule())
        }.accessibilityLabel(L("Mix"))
    }
    /// b209 (BUILD 11): pastillas como el video de referencia (aleatorio, repetir, ∞ reproducción automática y «volver a reproducir lo escuchado»),
    /// y se conservan Fundido y Mix de antes.
    private var queueModePills: some View {
        HStack(spacing: 8) {
            queuePill("shuffle", on: library.shuffle, label: "Aleatorio") { library.shuffle.toggle() }
            queuePill(library.repeatMode == .one ? "repeat.1" : "repeat", on: library.repeatMode != .off, label: "Repetir") { library.cycleRepeat() }
            queuePill("infinity", on: autoplaySimilar, label: "Reproducción automática") { autoplaySimilar.toggle() }
            replayPill
        }.padding(.horizontal, 0).buttonStyle(.plain)
    }
    /// b201 (BUILD 9, feedback suyo): «Exportar» salió del menú «...» (shareCurrent ya no se usa);
    /// compartir es ahora la tarjeta de lo que suena.
    /// b199 (BUILD 9, punto 4): tarjeta chula de lo que suena (local o streaming), estilo Wrapped.
    /// Render INSTANTÁNEO (la tarjeta no tiene animaciones: ImageRenderer no las esperaría, lección b186).
    @MainActor private func shareNowPlaying() {
        let title: String
        let artist: String
        var art: UIImage? = nil
        if library.online.isActive, let track = library.online.track {
            title = track.title; artist = track.artist; art = library.online.cover
        } else if let song = library.currentSong {
            title = song.displayTitle; artist = song.displayArtist; art = library.artwork[song.id]
        } else { return }
        Haptics.success()
        let renderer = ImageRenderer(content: NowPlayingShareCard(title: title, artist: artist, artwork: art, accent: accent).frame(width: 540, height: 960))
        renderer.scale = 2
        #if os(iOS)
        if let image = renderer.uiImage { shareItems = ShareItems(items: [image]) }
        #else
        if let image = renderer.nsImage { shareItems = ShareItems(items: [image]) }
        #endif
    }
    private func addCurrent(to list: Playlist) {
        guard let song = shownSong else { return }
        Haptics.success()
        if library.song(withID: song.id) != nil { library.add(song, to: list.id) }
        else if let track = song.onlineTrack { library.addOnline(track, to: list.id) }
    }
    private func queueChip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(accent)
            .padding(.horizontal, 10).padding(.vertical, 5).background(accent.opacity(0.14), in: Capsule())
    }
    private func queueRow(_ song: Song, position: Int, count: Int, inUserQueue: Bool, editable: Bool) -> some View {
        // 3.0.0 Alpha 11.8: fila de cola como en la referencia — carátula, título, artista y tirador
        // ≡ siempre visible (modo edición permanente, ver queueList). Sin número, duración ni «...»;
        // las acciones de antes se conservan manteniendo pulsada la fila.
        HStack(spacing: 10) {
            Button { Haptics.tap(); library.requestPlay(song) } label: {
                HStack(spacing: 12) {
                    // 0.5.4 («las carátulas en la cola de las online no van»): las referencias online
                    // no tienen arte local en library.artwork; se usa su carátula web si falta.
                    OnlineCover(url: song.onlineTrack?.artworkURL, image: library.artwork[song.id], size: 48, accent: accent, fallbackURL: song.onlineTrack?.ytThumbFallback)
                    VStack(alignment: .leading, spacing: 2) {
                        explicitTitle(song).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button { lyricsEditorSong = song } label: { Label("Letras", systemImage: "text.alignleft") }
            Button { Haptics.tap(); library.requestPlay(song) } label: { Label("Reproducir ahora", systemImage: "play.fill") }
            if !inUserQueue { Button { library.playNext(song) } label: { Label("Pasar a Cola (suena antes)", systemImage: "text.line.first.and.arrowtriangle.forward") } }
            Button { library.nudge(song.id, inUserQueue: inUserQueue, by: -1) } label: { Label("Subir", systemImage: "arrow.up") }.disabled(position == 0)
            Button { library.nudge(song.id, inUserQueue: inUserQueue, by: 1) } label: { Label("Bajar", systemImage: "arrow.down") }.disabled(position >= count - 1)
            Button(role: .destructive) { withAnimation(motion) { library.removeFromQueue(song.id) } } label: { Label("Quitar de la cola", systemImage: "minus.circle") }
        }
        .listRowBackground(Color.clear).listRowSeparatorTint(Color.white.opacity(0.08)).listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 12))
    }
    private func queueHeader(_ text: String, trailing: String? = nil) -> some View {
        HStack {
            Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            Spacer()
            if let trailing { Text(trailing).font(.caption).foregroundStyle(.secondary).textCase(nil) }
        }.padding(.horizontal, 4)
    }
    private var queueList: some View {
        let userSongs = library.userQueueSongs
        let allSongs = library.listUpcomingSongs
        let listSongs = queueMounted ? allSongs : Array(allSongs.prefix(40))
        let totalSeconds = allSongs.compactMap(\.seconds).reduce(0, +)
        let editable = !(library.online.isActive && library.song(withID: library.currentID ?? UUID()) == nil)
        // 3.0.0 Alpha 11.8: modo edición permanente — los tiradores ≡ se ven y funcionan SIEMPRE,
        // como en la referencia; los círculos rojos de borrar quedan desactivados (borrar va por
        // mantener pulsado o deslizar, como antes).
        let history = library.queueHistory
        let contextName: String = {
            if let album = shownSong?.album, !album.isEmpty { return album }
            return shownSong?.displayArtist ?? "Musyx"
        }()
        return ScrollViewReader { proxy in
        List {
            // b159: «Historial» va ENCIMA de «A continuación» dentro de la misma lista. Al abrir la cola la lista se coloca en «A continuación»
            // y el historial queda arriba: se ve al tirar hacia abajo. Sin cabecera flotante ni huecos calculados (en b157 se solapaban).
            if !history.isEmpty {
                Section {
                    ForEach(history) { song in
                        Button { Haptics.tap(); library.requestPlay(song) } label: {
                            HStack(spacing: 12) {
                                OnlineCover(url: song.onlineTrack?.artworkURL, image: library.artwork[song.id], size: 44, accent: accent, fallbackURL: song.onlineTrack?.ytThumbFallback)
                                VStack(alignment: .leading, spacing: 2) {
                                    explicitTitle(song).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                    Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(L("Volver a ") + song.displayTitle)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            if library.song(withID: song.id) != nil {
                                Button { library.playNext(song) } label: { Label("A Cola", systemImage: "text.line.first.and.arrowtriangle.forward") }.tint(accent)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if library.song(withID: song.id) != nil {
                                Button(role: .destructive) { withAnimation(motion) { library.removeFromHistory(song.id) } } label: { Label("Quitar", systemImage: "minus.circle") }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(L("Historial")).font(.system(.title3, weight: .bold)).foregroundStyle(.primary).textCase(nil)
                        Spacer()
                        Button { Haptics.select(); withAnimation(motion) { library.clearQueueHistory() } } label: {
                            Text(L("Borrar")).font(.system(.subheadline, weight: .semibold)).foregroundStyle(.secondary).textCase(nil)
                        }.buttonStyle(.plain)
                    }.padding(.horizontal, 16)
                }
            }
            // b209 (BUILD 11): un solo scroll como en el video: Historial, la canción actual como cabecera y las pastillas, y «A continuación».
            Section {
                if !history.isEmpty, let current = shownSong {
                    queueCurrentRow(current).id("queueNow")
                        .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                }
                queueModePills.id(history.isEmpty ? "queueNow" : "queuePills")
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 10, trailing: 10))
            }
            if !library.forwardSongs.isEmpty {
                // 3.4.8: lo que quedó delante al ir hacia atrás: «siguiente» vuelve a reproducirlo (antes no se veía en ninguna lista).
                Section {
                    ForEach(library.forwardSongs) { song in
                        Button { Haptics.tap(); library.requestPlay(song) } label: {
                            HStack(spacing: 12) {
                                OnlineCover(url: song.onlineTrack?.artworkURL, image: library.artwork[song.id], size: 40, accent: accent, fallbackURL: song.onlineTrack?.ytThumbFallback)
                                VStack(alignment: .leading, spacing: 2) {
                                    explicitTitle(song).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                                    Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "forward.end").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(L("Volver adelante a ") + song.displayTitle)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    }
                } header: { queueHeader(L("Vuelve a sonar")) }
            }
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("A continuación")).font(.system(.title3, weight: .bold))
                    Text(L("De ") + contextName + (allSongs.isEmpty ? "" : (" · " + (totalSeconds > 0 ? LF("%lld canciones · %lld min", allSongs.count, Int((totalSeconds / 60).rounded())) : LF("%lld canciones", allSongs.count)))))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                if userSongs.isEmpty {
                    Text("Aquí van las canciones que tú pongas a continuación («Reproducir a continuación» o «Añadir a la cola»). Suenan antes que tu lista y no cambian su orden.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 4)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                }
                ForEach(Array(userSongs.enumerated()), id: \.element.id) { pair in
                    queueRow(pair.element, position: pair.offset, count: userSongs.count, inUserQueue: true, editable: true)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) { withAnimation(motion) { library.removeFromQueue(pair.element.id) } } label: { Label("Quitar", systemImage: "minus.circle") }
                        }
                        #if os(macOS)
                        .contextMenu { Button("Quitar de la cola", role: .destructive) { withAnimation(motion) { library.removeFromQueue(pair.element.id) } } }
                        #endif
                }
                .onMove { library.moveUserQueue(from: $0, to: $1) }
                .deleteDisabled(true)
                if !userSongs.isEmpty {
                    // 4.0.0 build 2: guardar la Cola como lista de reproducción (orden incluido).
                    Button { Haptics.select(); library.saveQueueAsPlaylist() } label: {
                        Label("Guardar Cola como lista", systemImage: "square.and.arrow.down").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.plain).tint(accent)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    Button(role: .destructive) { withAnimation(motion) { library.clearUserQueue() } } label: {
                        Label("Vaciar Cola", systemImage: "trash").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.plain).foregroundStyle(.red.opacity(0.9))
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
            Section {
                if listSongs.isEmpty {
                    Text(L(library.repeatMode != .off ? "La lista se repite al terminar." : (autoplaySimilar ? "No hay canciones en la cola." : "Para que siga sonando la música, activa la ∞ reproducción automática.")))
                        .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 4)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                }
                ForEach(Array(listSongs.enumerated()), id: \.element.id) { pair in
                    queueRow(pair.element, position: pair.offset, count: allSongs.count, inUserQueue: false, editable: editable)
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            if library.song(withID: pair.element.id) != nil {
                                Button { library.playNext(pair.element) } label: { Label("A Cola", systemImage: "text.line.first.and.arrowtriangle.forward") }.tint(accent)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if editable { Button(role: .destructive) { withAnimation(motion) { library.removeFromQueue(pair.element.id) } } label: { Label("Quitar", systemImage: "minus.circle") } }
                        }
                }
                .onMove { if editable { library.moveListUpcoming(from: $0, to: $1) } }
                .deleteDisabled(true)
                if editable && !listSongs.isEmpty {
                    Button(role: .destructive) { Haptics.select(); withAnimation(motion) { library.clearUpcoming() } } label: {
                        Label("Vaciar lista y Cola", systemImage: "trash").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.plain).foregroundStyle(.red.opacity(0.9))
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
        .contentMargins(.bottom, 24, for: .scrollContent)
        .contentMargins(.top, 8, for: .scrollContent)
        .onAppear { scrollQueueToNow(proxy) }
#if DEBUG && targetEnvironment(simulator)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("musyxDemo"))) { note in
            if note.object as? String == "queue-history", let first = history.first { proxy.scrollTo(first.id, anchor: .top) }
        }
#endif
        }
    }
    private func scrollQueueToNow(_ proxy: ScrollViewProxy) {
        Task { @MainActor in
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { proxy.scrollTo("queueNow", anchor: .top) }
        }
    }
    /// b156 (BUILD 4, punto 2): fila de la canción actual dentro de la cola (carátula pequeña, título, artista, estrella y «...»).
    private func queueCurrentRow(_ song: Song) -> some View {
        HStack(spacing: 12) {
            Button { withAnimation(reduceMotion ? nil : Self.coverCornerAnim) { showQueue = false } } label: {
                OnlineCover(url: song.onlineTrack?.artworkURL, image: library.artwork[song.id], size: 56, accent: accent, fallbackURL: song.onlineTrack?.ytThumbFallback)
            }.accessibilityLabel(L("Ocultar cola"))
            VStack(alignment: .leading, spacing: 3) {
                explicitTitle(song).font(.system(.headline, weight: .bold)).lineLimit(1)
                Text(song.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            PlayerSongActions(song: song, fav: library.isFav(song), yaxActive: yax.active, accentName: accentName, effects: false, pixel: false, stateKey: menuKey,
                              toggleFav: { s in withAnimation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.6)) { library.toggleFavoriteAny(s) } },
                              menuContent: { playerMenu }).equatable()
        }
        .buttonStyle(.plain)
    }
    private func time(_ v: Double) -> String { let s = Int(max(0, v.isFinite ? v : 0)); return String(format: "%d:%02d", s / 60, s % 60) }
}

/// b199 (BUILD 9, punto 4): tarjeta de «compartir lo que suena», estilo Wrapped (degradado fuerte,
/// carátula grande, logo). ESTÁTICA a propósito: se renderiza al momento con ImageRenderer.
struct NowPlayingShareCard: View {
    let title: String
    let artist: String
    let artwork: UIImage?
    let accent: Color
    var body: some View {
        ZStack {
            LinearGradient(colors: [accent, accent.opacity(0.5), Color(white: 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.white.opacity(0.14)).frame(width: 420).blur(radius: 70).offset(x: -140, y: -260)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 34, height: 34)
                    Text("Musyx").font(.title3.weight(.bold))
                    Spacer()
                }.padding(.horizontal, 36).padding(.top, 64)
                Spacer()
                Group {
                    if let artwork {
                        Image(uiImage: artwork).resizable().interpolation(.high).scaledToFill()
                    } else {
                        ZStack { Color(white: 0.16); Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 120, height: 120) }
                    }
                }
                .frame(width: 380, height: 380).clipShape(RoundedRectangle(cornerRadius: 28))
                .shadow(radius: 26, y: 14)
                Spacer()
                VStack(spacing: 10) {
                    Text(title).font(.system(size: 40, weight: .bold)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                    Text(artist).font(.title2.weight(.medium)).foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                }.padding(.horizontal, 36)
                Text("Escuchando en Musyx").font(.callout.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                    .padding(.top, 28).padding(.bottom, 60)
            }
        }
        .foregroundStyle(.white)
        .dynamicTypeSize(.large)
    }
}
/// b209 (BUILD 11): tamaño y borrado de la caché (miniaturas, temporales). No toca datos del usuario.
enum MusyxCache {
    static var folders: [URL] { [FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0], FileManager.default.temporaryDirectory] }
    static func bytes() -> Int64 {
        var total: Int64 = 0
        for folder in folders {
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { continue }
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
                if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
            }
        }
        return total
    }
    static func clear() {
        for folder in folders {
            for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: item) }
        }
        URLCache.shared.removeAllCachedResponses()
    }
}
/// b209 (BUILD 11): para un vídeo propio (importado desde Archivos), el vídeo se ve sobre la carátula con un botón para elegir
/// «Vídeo» o «Imagen» (carátula parada). El vídeo va SIN sonido; el audio sigue siendo el del reproductor y el vídeo se sincroniza con él.
/// b209 (BUILD 11): mientras suena un videoclip en el hueco de la carátula, la carátula se oculta del todo (el vídeo la sustituye).
struct HideCoverForVideo: ViewModifier {
    @ObservedObject var online: OnlinePlayback
    var active: Bool
    func body(content: Content) -> some View {
        content.opacity(active && online.isVideoPlayback ? 0 : 1).animation(.easeInOut(duration: 0.2), value: online.isVideoPlayback)
    }
}
/// b210 (BUILD 11): deslizador pequeño imagen | vídeo (sustituye al iconito redondo con menú). El fondo claro se desliza de un lado al otro.
struct VisualModeSlider: View {
    let isVideo: Bool
    let select: (Bool) -> Void
    private func segment(_ symbol: String, video: Bool) -> some View {
        Button { Haptics.select(); select(video) } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isVideo == video ? Color.black : Color.white)
                .frame(width: 34, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(video ? L("Vídeo") : L("Imagen"))
    }
    var body: some View {
        ZStack {
            Capsule().fill(Color.white.opacity(0.92)).frame(width: 34, height: 26).offset(x: isVideo ? 17 : -17)
            HStack(spacing: 0) { segment("photo.fill", video: false); segment("play.rectangle.fill", video: true) }
        }
        .padding(3).background(Color.black.opacity(0.5), in: Capsule())
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isVideo)
    }
}
struct MiniVideoThumb: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var online: OnlinePlayback
    let size: CGFloat
    @AppStorage("localVideoMode") private var mode = "video"
    @State private var videoURL: URL?
    var body: some View {
        #if os(iOS)
        Group {
            if online.isVideoPlayback, let player = online.presentationPlayer {
                VideoClipSurface(player: player).frame(width: size, height: size).background(Color.black).clipShape(RoundedRectangle(cornerRadius: 8))
            } else if mode == "video", let url = videoURL {
                LocalVideoPlayer(url: url, clock: library.clock, playing: library.isPlaying, width: size, height: size, shadow: false)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .task(id: library.currentSong?.id) { videoURL = library.currentSong.flatMap { library.videoFileURL(for: $0) } }
        #else
        EmptyView()
        #endif
    }
}
struct LocalVideoCover: View {
    @ObservedObject var library: MusicLibrary
    let side: CGFloat
    @AppStorage("localVideoMode") private var mode = "video"
    @State private var videoURL: URL?
    @State private var loadedID: UUID?
    @State private var picking = false
    @State private var pickingPhoto = false
    @State private var photoSel: [PhotosPickerItem] = []
    @State private var showFull = false
    var body: some View {
        #if os(iOS)
        Group {
            if let url = videoURL {
                ZStack {
                    if mode == "video" { LocalVideoPlayer(url: url, clock: library.clock, playing: library.isPlaying, width: side, height: side).transition(.opacity) }
                    VStack { HStack { Spacer(); VisualModeSlider(isVideo: mode == "video") { mode = $0 ? "video" : "image" }; Spacer() }; Spacer(); if mode == "video" { HStack { Spacer(); expandButton } } }.padding(8)
                }
                .fullScreenCover(isPresented: $showFull) { LocalVideoFullScreen(url: url, library: library, isPresented: $showFull) }
                .frame(width: side, height: side)
                .animation(.easeInOut(duration: 0.3), value: mode)
            } else if loadedID == library.currentSong?.id, library.currentSong?.isVideo == true, library.currentSong?.onlineTrack == nil {
                // b213: este vídeo se importó antes de b209 (solo se guardó el audio): se puede volver a elegir el archivo para ver el vídeo.
                VStack {
                    HStack {
                        Spacer()
                        Menu {
                            Button { picking = true } label: { Label(L("Desde Archivos"), systemImage: "folder") }
                            Button { pickingPhoto = true } label: { Label(L("Desde Fototeca"), systemImage: "photo.on.rectangle") }
                        } label: {
                            Label(L("Elige el vídeo otra vez"), systemImage: "film")
                                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 7).background(.black.opacity(0.6), in: Capsule())
                        }
                        Spacer()
                    }
                    Spacer()
                }.padding(8).frame(width: side, height: side)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie]) { result in
            if case .success(let picked) = result, let song = library.currentSong {
                Task { if await library.attachVideo(picked, to: song) { videoURL = library.videoFileURL(for: song) } }
            }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $photoSel, maxSelectionCount: 1, matching: .videos)
        .onChange(of: photoSel) { items in
            guard let item = items.first, let song = library.currentSong else { return }
            photoSel = []
            Task {
                if let received = try? await item.loadTransferable(type: ImportedVideo.self), await library.attachVideo(received.url, to: song) {
                    videoURL = library.videoFileURL(for: song)
                }
            }
        }
        .task(id: library.currentSong?.id) {
            videoURL = library.currentSong.flatMap { library.videoFileURL(for: $0) }
            loadedID = library.currentSong?.id
        }
        #else
        EmptyView()
        #endif
    }
    private var expandButton: some View {
        Button { showFull = true } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .padding(8).background(.black.opacity(0.55), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(L("Ampliar vídeo"))
    }
    private var menu: some View {
        Menu {
            Button { mode = "video" } label: { Label(L("Vídeo"), systemImage: mode == "video" ? "checkmark" : "play.rectangle") }
            Button { mode = "image" } label: { Label(L("Imagen"), systemImage: mode == "image" ? "checkmark" : "photo") }
        } label: {
            Image(systemName: mode == "video" ? "play.rectangle.fill" : "photo.fill")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(Color.black.opacity(0.45), in: Circle())
        }.accessibilityLabel(L("Vídeo o imagen"))
    }
}
#if os(iOS)
private final class LocalVideoLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
struct LocalVideoPlayer: View {
    let url: URL
    @ObservedObject var clock: PlaybackClock
    let playing: Bool
    let width: CGFloat
    let height: CGFloat
    var shadow: Bool = true
    var body: some View {
        LocalVideoSurface(url: url, target: clock.live(at: Date(), playing: playing), playing: playing)
            .frame(width: width, height: height)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(shadow ? 0.5 : 0), radius: shadow ? 16 : 0, y: shadow ? 8 : 0)
    }
}
private struct LocalVideoSurface: UIViewRepresentable {
    let url: URL
    let target: Double
    let playing: Bool
    final class Coordinator { var player: AVPlayer? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView {
        let view = LocalVideoLayerView()
        let player = AVPlayer(url: url)
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        context.coordinator.player = player
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if playing { player.play() }
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        guard let player = context.coordinator.player else { return }
        let current = player.currentTime().seconds
        if !current.isFinite || abs(current - target) > 0.6 {
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if playing { if player.rate == 0 { player.play() } } else if player.rate != 0 { player.pause() }
    }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) { coordinator.player?.pause(); coordinator.player = nil }
}
/// b209 (BUILD 11): vídeo propio ampliado a pantalla completa, con girar y el mini mando.
struct LocalVideoFullScreen: View {
    let url: URL
    @ObservedObject var library: MusicLibrary
    @Binding var isPresented: Bool
    @State private var landscape = false
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                let w: CGFloat = landscape ? geo.size.height : geo.size.width
                let h: CGFloat = landscape ? geo.size.width : geo.size.height
                LocalVideoPlayer(url: url, clock: library.clock, playing: library.isPlaying, width: w, height: h)
                    .rotationEffect(.degrees(landscape ? 90 : 0))
                    .frame(width: geo.size.width, height: geo.size.height)
                VStack {
                    HStack {
                        fullButton("xmark", "Cerrar") { isPresented = false }
                        Spacer()
                        fullButton("rotate.right", "Girar") { withAnimation(.easeInOut(duration: 0.3)) { landscape.toggle() } }
                    }
                    Spacer()
                    VideoMiniControls(library: library, clock: library.clock)
                }.padding(16)
            }
        }.background(Color.black.ignoresSafeArea())
    }
    private func fullButton(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                .padding(11).background(.black.opacity(0.55), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}
#endif
/// b209 (BUILD 11): mini mando del vídeo ampliado (offline y online): -10 s, pausa/play, +10 s y barra con tiempos.
struct VideoMiniControls: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var clock: PlaybackClock
    @State private var scrub = 0.0
    @State private var editing = false
    private func fmt(_ v: Double) -> String { let s = Int(max(0, v.isFinite ? v : 0)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        VStack(spacing: 6) {
            Slider(value: Binding(get: { editing ? scrub : clock.elapsed }, set: { scrub = $0 }), in: 0...max(0.01, clock.duration)) { active in
                if active { scrub = clock.elapsed; editing = true } else { library.seek(to: scrub); editing = false }
            }.tint(.white)
            HStack {
                Text(fmt(editing ? scrub : clock.elapsed))
                Spacer()
                Text("-" + fmt(max(0, clock.duration - (editing ? scrub : clock.elapsed))))
            }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            HStack(spacing: 44) {
                Button { Haptics.tap(); library.seek(to: max(0, clock.elapsed - 10)) } label: { Image(systemName: "gobackward.10").font(.system(size: 28)) }
                    .accessibilityLabel(L("Atrás 10 segundos"))
                Button { Haptics.tap(); library.togglePlayback() } label: { Image(systemName: library.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 38)) }
                    .accessibilityLabel(library.isPlaying ? L("Pausar") : L("Reproducir"))
                Button { Haptics.tap(); library.seek(to: min(max(0.01, clock.duration), clock.elapsed + 10)) } label: { Image(systemName: "goforward.10").font(.system(size: 28)) }
                    .accessibilityLabel(L("Adelante 10 segundos"))
            }.foregroundStyle(.white).buttonStyle(.plain)
        }
        .padding(14).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
    }
}
/// b209 (BUILD 11): desenfoque de entrada/salida de la letra (transición).
struct LyricsBlurIn: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}
/// b209 (BUILD 11): «Pantalla siempre encendida» mientras el reproductor abierto suena.
struct KeepAwakeModifier: ViewModifier {
    var active: Bool
    func body(content: Content) -> some View {
        content.onChange(of: active) { _, on in
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = on
            #endif
        }
    }
}
struct SettingsView: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @ObservedObject private var diag = Diagnostics.shared
    @State private var diagShare: ShareItems?
    @AppStorage("nudgeEnabled") private var nudgeEnabled = true
    @AppStorage("hapticsOn") private var hapticsOn = true
    @AppStorage("access.liveActivity") private var liveActivityOn = true
    /// b199 (BUILD 9, punto 2): modo coche/entrenar — botones gigantes y letra grande en el reproductor.
    @AppStorage("carMode") private var carMode = false
    /// b199 (BUILD 9, punto 3): letra sobre la carátula a pantalla completa.
    @AppStorage("coverLyrics") private var coverLyrics = true
    @AppStorage("access.reduceMotion") private var appReduceMotion = false
    @AppStorage("logoChoice") private var logoChoice = "nota"
    @AppStorage("statsEnabled") private var statsEnabled = true
    @AppStorage("downloadDest") private var downloadDest = "app"
    @AppStorage("downloadFolderName") private var downloadFolderName = ""
    @AppStorage(YaxDJ.streamingKey) private var yaxStreaming = true
    @AppStorage(YaxDJ.spokenTitlesKey) private var yaxSpoken = true
    @AppStorage(YaxDJ.hueKey) private var yaxHue = 0.78
    @State private var pickingFolder = false
    @State private var folderError: String?
#if os(iOS)
    /// b228 (petición suya del 9 dic): sesión de YouTube que ÉL inicia dentro de la app.
    @State private var ytSession = false
    @State private var showYTLogin = false
    private func refrescarSesionYT() { Task { ytSession = await OnlineCatalog.youTubeSessionActive() } }
    private func cerrarSesionYT() { Task { await OnlineCatalog.signOutYouTube(); ytSession = await OnlineCatalog.youTubeSessionActive() } }
#endif
#if os(iOS)
    /// b228 (petición suya del 9 dic): iniciar/cerrar la sesión de Google para YouTube, SOLO si él quiere. La sesión queda en
    /// este iPhone (cookies del almacén web de la app); la app nunca ve ni guarda su contraseña.
    /// Sin sesión, el streaming sigue usando las vías anónimas de siempre.
    /// b232: la hoja vive aquí (raíz de Ajustes) y no en la sección de la lista: con la hoja colgada de una
    /// sección re-renderizada SwiftUI la cerraba a mitad del login («te metes y se sale de la pantalla»).
    private var youtubeSesionSheet: some View {
        NavigationStack {
            YouTubeLoginView { refrescarSesionYT() }
                .navigationTitle(L("Sesión de YouTube")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Listo")) { showYTLogin = false } } }
        }
    }
#endif
    var body: some View {
        settingsPage("Ajustes") {
            seccionesNavSection
            categoriasSection
#if os(iOS)
            youtubeSesionSection
#endif
            informacionSection
        }
        .onChange(of: nudgeEnabled) { _, on in if on { ListenNudge.requestPermission() } }
        .onChange(of: liveActivityOn) { _, on in if !on { NowPlayingActivity.endLiveActivitiesOnly() } }
#if os(iOS)
        .sheet(isPresented: $showYTLogin, onDismiss: refrescarSesionYT) { youtubeSesionSheet }
#endif
#if DEBUG && targetEnvironment(simulator)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("musyxDemo"))) { note in
            if note.object as? String == "settings-biblioteca" { demoDest = "biblioteca" }
        }
        .navigationDestination(item: $demoDest) { _ in paginaBiblioteca.miniPlayerInset() }
#endif
    }

    // 4.0.0 b209 (BUILD 11): Ajustes remodelado. La raiz lista 5 categorias; cada una abre su pagina con las
    // secciones de siempre (nada se quita) mas las funciones nuevas. Cada pagina sigue partida en propiedades
    // con tipo explicito por el limite de type-check (b180).
    @AppStorage("keepAwake") private var keepAwake = false
    @AppStorage("wifiOnly") private var wifiOnly = false
    @AppStorage("videoDest") private var videoDest = "app"
    @AppStorage("startTab") private var startTab = "inicio"
    @AppStorage("resumeOnOpen") private var resumeOnOpen = false
    @AppStorage("lyricsSize") private var lyricsSize = 1
    @AppStorage("autoplaySimilar") private var autoplaySimilar = false
    @AppStorage("remainingTime") private var remainingTime = true
    @State private var cacheBytes: Int64 = 0
#if DEBUG && targetEnvironment(simulator)
    @State private var demoDest: String?
#endif
    @State private var confirmClearCache = false

    private func settingsPage<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        List { content() }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(night).navigationTitle(title).tint(accent)
    }
    private func categoryLink<Dest: View>(_ title: String, _ subtitle: String, _ symbol: String, @ViewBuilder _ dest: @escaping () -> Dest) -> some View {
        NavigationLink { dest().miniPlayerInset() } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(accent).frame(width: 36, height: 36)
                    .background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L(title)).font(.body.weight(.semibold))
                    Text(L(subtitle)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }.padding(.vertical, 3)
        }.listRowBackground(Color(white: 0.11))
    }
    private var categoriasSection: some View {
        Section(L("Ajustes")) {
            categoryLink("Reproducción", "Audio, Mix, ecualizador, reproductor, modo coche", "play.circle.fill") { paginaReproduccion }
            categoryLink("Biblioteca y descargas", "Descargas, letras, modelos, Solo con Wi-Fi, caché", "square.and.arrow.down.fill") { paginaBiblioteca }
            categoryLink("Yax IA y estadísticas", "Yax IA, estadísticas, recordatorios", "sparkles") { paginaYax }
            categoryLink("Aspecto y accesibilidad", "Icono, pestaña de inicio, tamaño de letra, movimiento", "paintpalette.fill") { paginaAspecto }
            categoryLink("Avanzado", "Diagnóstico y caché", "wrench.and.screwdriver.fill") { paginaAvanzado }
        }
    }
    private var paginaReproduccion: some View {
        settingsPage("Reproducción") {
            audioSection
            reproductorSection
            reproduccionNuevaSection
            cocheSection
        }
    }
    private var paginaBiblioteca: some View {
        settingsPage("Biblioteca y descargas") {
            descargasSection
            redSection
            videosSection
            importarSection
            LyricsDownloadSection(songs: library.songs)
            KrokoModelSection()
        }
            .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                        UserDefaults.standard.set(data, forKey: "downloadFolderBookmark")
                        downloadFolderName = url.lastPathComponent
                    } catch { folderError = error.localizedDescription }
                case .failure(let error): folderError = error.localizedDescription
                }
            }
            .alert("No se pudo usar esa carpeta", isPresented: Binding(get: { folderError != nil }, set: { if !$0 { folderError = nil } })) { Button("Vale") { folderError = nil } } message: { Text(folderError ?? "") }
    }
    private var paginaYax: some View {
        settingsPage("Yax IA y estadísticas") {
            yaxSection
            estadisticasSection
            recordatoriosSection
        }
    }
    private var paginaAspecto: some View {
        settingsPage("Aspecto y accesibilidad") {
            #if os(iOS)
            iconoSection
            #endif
            aspectoNuevaSection
            accesibilidadSection
            vibracionSection
        }
    }
    private var paginaAvanzado: some View {
        settingsPage("Avanzado") {
            cacheSection
            diagnosticoSection
        }
        .sheet(item: $diagShare) { ActivityView(items: $0.items) }
        .onAppear { refreshCacheSize() }
        .alert(L("¿Borrar la caché?"), isPresented: $confirmClearCache) {
            Button(L("Borrar"), role: .destructive) { MusyxCache.clear(); refreshCacheSize() }
            Button(L("Cancelar"), role: .cancel) {}
        } message: { Text(L("Se liberan ") + ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file) + ".") }
    }
    private var reproduccionNuevaSection: some View {
        Section(L("Más opciones de reproducción")) {
            #if os(iOS)
            Toggle(L("Pantalla siempre encendida"), isOn: $keepAwake).listRowBackground(Color(white: 0.11))
            #endif
            Toggle(L("Reanudar al abrir"), isOn: $resumeOnOpen).listRowBackground(Color(white: 0.11))
            Toggle(L("Reproducción automática (∞)"), isOn: $autoplaySimilar).listRowBackground(Color(white: 0.11))
            Toggle(L("Tiempo restante en la barra"), isOn: $remainingTime).listRowBackground(Color(white: 0.11))
            Text(L("Pantalla siempre encendida: la pantalla no se apaga mientras el reproductor abierto está sonando. Reanudar al abrir: al abrir la app, la última canción empieza a sonar sola donde la dejaste. Reproducción automática: al acabar la cola sigue con canciones parecidas (mismo artista o álbum). Tiempo restante: la barra muestra lo que queda (-2:31) en vez de la duración total."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var videosSection: some View {
        Section(L("Vídeos")) {
            Picker(L("Guardar vídeos descargados"), selection: $videoDest) {
                Text(L("Solo en Musyx")).tag("app")
                Text(L("En Musyx y en Archivos")).tag("files")
                #if os(iOS)
                Text(L("En Musyx y en Fotos")).tag("photos")
                #endif
            }.listRowBackground(Color(white: 0.11))
            Text(L("Los vídeos que descargas del streaming siempre quedan dentro de Musyx (para el botón Vídeo/Imagen y el mini mando). Con «Archivos» además se copia a la misma carpeta que las descargas de audio (la que eliges arriba, o Archivos > En mi iPhone > Musyx > Descargas Musyx); si arriba ya elegiste «En la app y en Archivos», los vídeos van a esa carpeta aunque aquí dejes «Solo en Musyx». Con «Fotos» además se guarda en tu carrete (iOS pide permiso solo para añadir). Si la copia falla, la app avisa. Los vídeos que importas tú desde Archivos no se copian: ya están donde los pusiste."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var redSection: some View {
        Section(L("Red")) {
            Toggle(L("Solo con Wi-Fi"), isOn: $wifiOnly).listRowBackground(Color(white: 0.11))
            Text(L("Con datos móviles (o un punto de acceso personal) no se reproduce streaming ni se descargan canciones. La música que ya tienes en el dispositivo suena siempre."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var aspectoNuevaSection: some View {
        Section(L("Pantalla")) {
            Picker(L("Pestaña de inicio"), selection: $startTab) {
                ForEach(MainTab.allCases) { tab in Text(tab.title).tag(tab.rawValue) }
            }.listRowBackground(Color(white: 0.11))
            Picker(L("Tamaño de la letra"), selection: $lyricsSize) {
                Text(L("Pequeña")).tag(0)
                Text(L("Normal")).tag(1)
                Text(L("Grande")).tag(2)
            }.pickerStyle(.segmented).listRowBackground(Color(white: 0.11))
            Text(L("La pestaña de inicio es la que se abre al entrar en la app (la próxima vez que la abras). El tamaño de la letra cambia la letra sincronizada del reproductor."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var cacheSection: some View {
        Section(L("Almacenamiento")) {
            Button(role: .destructive) { confirmClearCache = true } label: {
                HStack {
                    Label(L("Borrar caché"), systemImage: "trash")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)).foregroundStyle(.secondary)
                }
            }.disabled(!library.downloadProgress.isEmpty).listRowBackground(Color(white: 0.11))
            Text(L("Borra miniaturas y datos temporales; se vuelven a crear solos. No toca tu música, tus listas, tus letras ni tus descargas. No se puede borrar mientras hay descargas en curso."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func refreshCacheSize() {
        Task.detached(priority: .utility) {
            let n = MusyxCache.bytes()
            await MainActor.run { cacheBytes = n }
        }
    }

    // 4.0.0 b180: el List entero en un solo ViewBuilder superaba el limite de type-check
    /// ("unable to type-check this expression in reasonable time" en iOS y Mac). Cada seccion
    /// pasa a una propiedad con tipo explicito; el cuerpo solo las referencia. Sin cambios visuales.
    private var seccionesNavSection: some View {
Section(L("Secciones")) {
            NavigationLink { MandoView(library: library, accent: accent).miniPlayerInset() } label: {
                Label("Mando", systemImage: "airplayaudio")
            }.listRowBackground(Color(white: 0.11))
            NavigationLink { OnlyView(library: library, accent: accent).miniPlayerInset() } label: {
                Label("ONLY", systemImage: "moon.fill")
            }.listRowBackground(Color(white: 0.11))
        }
    }

    private var importarSection: some View {
Section("Musyx") {
            NavigationLink { PlaylistImportView(library: library, accent: accent).miniPlayerInset() } label: {
                Label("Importar playlist por enlace", systemImage: "square.and.arrow.down.on.square")
            }.listRowBackground(Color(white: 0.11))
        }
    }

    #if os(iOS)
    /// 4.0.0 b184 (peticion suya): selector de logo — Nota (predeterminado) o clave de sol
    /// clasica. Cambia el icono de la pantalla de inicio, el logo dentro de la app y el widget.
    private var iconoSection: some View {
        Section("Icono de la app") {
            Button { AppLogoChoice.apply("nota"); logoChoice = "nota" } label: {
                HStack(spacing: 12) {
                    Image("AboutLogo").resizable().scaledToFit().frame(width: 30, height: 30)
                        .padding(7).background(Color(white: 0.16)).clipShape(RoundedRectangle(cornerRadius: 10))
                    Text("Nota (predeterminado)").foregroundStyle(.primary)
                    Spacer()
                    if logoChoice != "clave" { Image(systemName: "checkmark").foregroundStyle(accent) }
                }
            }.listRowBackground(Color(white: 0.11))
            Button { AppLogoChoice.apply("clave"); logoChoice = "clave" } label: {
                HStack(spacing: 12) {
                    Image("AboutLogoClave").resizable().scaledToFit().frame(width: 30, height: 30)
                        .padding(7).background(Color(white: 0.16)).clipShape(RoundedRectangle(cornerRadius: 10))
                    Text("Clave de sol").foregroundStyle(.primary)
                    Spacer()
                    if logoChoice == "clave" { Image(systemName: "checkmark").foregroundStyle(accent) }
                }
            }.listRowBackground(Color(white: 0.11))
            Text("Cambia el icono de la pantalla de inicio, el logo dentro de la app y el del widget. La primera vez iOS puede mostrar un aviso al cambiar el icono.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
    }
    #endif

    private var descargasSection: some View {
Section("Descargas") {
            Picker("Guardar descargas", selection: $downloadDest) {
                Text("Solo en la app").tag("app")
                Text("En la app y en Archivos").tag("both")
            }.listRowBackground(Color(white: 0.11))
            if downloadDest == "both" {
                Button { pickingFolder = true } label: {
                    Label(downloadFolderName.isEmpty ? "Elegir carpeta de destino" : "Carpeta: " + downloadFolderName, systemImage: "folder.badge.plus")
                }.listRowBackground(Color(white: 0.11))
                if !downloadFolderName.isEmpty {
                    Button("Usar la carpeta por defecto de Musyx", role: .destructive) {
                        UserDefaults.standard.removeObject(forKey: "downloadFolderBookmark"); downloadFolderName = ""
                    }.listRowBackground(Color(white: 0.11))
                }
            }
            Text("Con \"En la app y en Archivos\" cada descarga nueva también se copia a la carpeta que elijas (si no eliges, a Archivos > En mi iPhone > Musyx > Descargas Musyx). Ocupa el doble de espacio. Las descargas anteriores no se mueven.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
    }

    private var yaxSection: some View {
        // 3.4.3 (petición suya): Yax IA sin IA real — la cola va por estadísticas y la voz son
        /// frases grabadas con la voz de Yax que van en la app. Sin clave, sin internet para esto.
Section("Yax IA") {
            Toggle(L("Incluir streaming en la cola"), isOn: $yaxStreaming).listRowBackground(Color(white: 0.11))
            Toggle(L("Yax dice el título y el artista"), isOn: $yaxSpoken).listRowBackground(Color(white: 0.11))
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Color de Yax IA")).font(.body)
                HStack(spacing: 14) {
                    ForEach(YaxDJ.hueChoices, id: \.hue) { choice in
                        Circle()
                            .fill(Color(hue: choice.hue, saturation: 0.6, brightness: 0.9))
                            .frame(width: 30, height: 30)
                            .overlay(Circle().stroke(.white, lineWidth: abs(yaxHue - choice.hue) < 0.001 ? 3 : 0))
                            .onTapGesture { Haptics.select(); yaxHue = choice.hue }
                            .accessibilityLabel(choice.name)
                    }
                }
            }.listRowBackground(Color(white: 0.11))
            Text(L("Yax tiene en cuenta tus escuchas, repeticiones, saltos y artistas que exploras. Los gustos recientes también influyen en tu mezcla. Su voz grabada va dentro de la app. Tú eliges si guardar el perfil en tu cuenta. El color solo cambia el reproductor de Yax.")).font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
    }

    private var audioSection: some View {
Section("Audio") {
            Toggle("Mix (transiciones entre canciones)", isOn: $library.mixEnabled).listRowBackground(Color(white: 0.11))
            NavigationLink { MixView(library: library, analysis: MixAnalysis.shared, accent: accent).miniPlayerInset() } label: { Label("Ajustes de Mix", systemImage: "arrow.triangle.merge") }.listRowBackground(Color(white: 0.11))
            NavigationLink { EQSettings(library: library).miniPlayerInset() } label: { Label("Ecualizador", systemImage: "slider.horizontal.3") }.listRowBackground(Color(white: 0.11))
        }
    }

    private var estadisticasSection: some View {
Section("Estadísticas") {
            Toggle("Guardar estadísticas de escucha", isOn: $statsEnabled).listRowBackground(Color(white: 0.11))
            NavigationLink { StatsView(stats: ListeningStats.shared, library: library, accent: accent).miniPlayerInset() } label: { Label("Estadísticas", systemImage: "chart.bar") }.listRowBackground(Color(white: 0.11))
        }
    }

    private var recordatoriosSection: some View {
Section("Recordatorios") {
            Toggle("Recordarme escuchar música", isOn: $nudgeEnabled).listRowBackground(Color(white: 0.11))
            Text("Un aviso al día que dice «Recuerda escuchar música». Sin horas que elegir ni aprendizaje automático. No avisa mientras tienes la app abierta. Si no te llega, activa las notificaciones de Musyx en los Ajustes de iOS.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
    }

    private var cocheSection: some View {
Section("Modo coche / entrenar") {
            Toggle("Botones gigantes en el reproductor", isOn: $carMode).listRowBackground(Color(white: 0.11))
            Text("Anterior, reproducir y siguiente pasan a tamaño gigante y el título y el artista se ven más grandes, para tocar sin mirar. El resto del reproductor no cambia; al apagarlo vuelve todo a su tamaño.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
    }

    private var reproductorSection: some View {
Section("Reproductor") {
            Toggle("Letra sobre la carátula", isOn: $coverLyrics).listRowBackground(Color(white: 0.11))
            // 4.0.0 b202 (BUILD 10, petición suya): igualación de volumen entre canciones.
            Toggle("Igualar volumen entre canciones", isOn: $library.volumeNormalize).listRowBackground(Color(white: 0.11))
            Text("Al activarlo, la primera vez que suena una canción la app mide su volumen real en segundo plano y ajusta el de salida para que todas se oigan parecido (sin cambiar tus archivos). Solo canciones guardadas en el iPhone; lo que suena en streaming no se puede medir por adelantado y sigue igual. El análisis tarda unos segundos y se hace una sola vez por canción.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
            Text("Al abrir el reproductor con la carátula a toda pantalla, la línea de la letra que está sonando se ve encima de la carátula, con la anterior y la siguiente más tenues. Solo con letras con tiempos (LRC o detectadas con la IA). Al apagarlo, la carátula se ve como siempre.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
    }

    private var accesibilidadSection: some View {
        // 4.0.0 b179 (BUILD 7 punto 1, petición suya): sección de accesibilidad — elegir si hay
        /// actividad en vivo y más opciones. La actividad sigue disponible; aquí solo se elige.
Section("Accesibilidad") {
            Toggle("Actividad en vivo", isOn: $liveActivityOn).listRowBackground(Color(white: 0.11))
            Toggle("Reducir movimiento", isOn: $appReduceMotion).listRowBackground(Color(white: 0.11))
            Text("La actividad en vivo muestra lo que suena en la pantalla de bloqueo y en la isla dinámica; al apagarla, el widget de inicio sigue funcionando. Reducir movimiento quita las animaciones grandes de la app; si ya está activado en Ajustes de iOS, no hace falta activarlo aquí.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
    }

    private var vibracionSection: some View {
Section("Vibración") {
            Toggle("Respuesta háptica", isOn: $hapticsOn).listRowBackground(Color(white: 0.11))
        }
    }

    private var diagnosticoSection: some View {
Section("Diagnóstico") {
            Toggle("Registro de diagnóstico", isOn: Binding(get: { diag.enabled }, set: { diag.setEnabled($0) })).listRowBackground(Color(white: 0.11))
            Button { diagShare = ShareItems(items: [diag.report()]) } label: {
                Label("Compartir informe", systemImage: "square.and.arrow.up")
            }.disabled(diag.eventCount == 0).listRowBackground(Color(white: 0.11))
            Text("Ayuda a localizar los bloqueos: guarda solo tiempos y conteos (nunca títulos ni datos personales), hasta 500 marcas, y se apaga solo a los 10 minutos. El informe no sale del iPhone si tú no lo compartes. Es temporal: se quitará cuando se encuentre la causa.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
    }

    private var informacionSection: some View {
Section("Información") {
            NavigationLink { AboutView().miniPlayerInset() } label: { Label("Acerca de Musyx", systemImage: "info.circle") }.listRowBackground(Color(white: 0.11))
        }
    }
#if os(iOS)
    /// b228: iniciar/cerrar la sesión de Google para YouTube, SOLO si él quiere. La sesión queda en
    /// este iPhone (cookies del almacén web de la app); la app nunca ve ni guarda su contraseña.
    /// Sin sesión, el streaming sigue usando las vías anónimas de siempre.
    private var youtubeSesionSection: some View {
        Section("YouTube") {
            HStack {
                Label("Sesión de YouTube", systemImage: "person.crop.circle")
                Spacer()
                Text(ytSession ? L("Iniciada") : L("Sin sesión")).foregroundStyle(ytSession ? accent : Color.secondary)
            }.listRowBackground(Color(white: 0.11))
            if ytSession {
                Button(role: .destructive) { cerrarSesionYT() } label: { Text(L("Cerrar sesión de YouTube")) }.listRowBackground(Color(white: 0.11))
            } else {
                Button { showYTLogin = true } label: { Label(L("Iniciar sesión con Google"), systemImage: "person.badge.key") }.listRowBackground(Color(white: 0.11))
            }
            Text("Voluntaria: con tu sesión iniciada YouTube deja de pedir el comprobante de no-bot y el streaming vuelve aunque las vías anónimas estén cerradas. La sesión queda solo en este iPhone; la app nunca ve tu contraseña. Puedes cerrarla aquí cuando quieras.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
        }
        .task { refrescarSesionYT() }
    }
#endif
}
struct AboutView: View {
    /// Credits shown on the About screen. Edit this line to change the names.
    static let creators = "Yax y Yitxhak"
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(alignment: .center, spacing: 16) {
                    Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 72, height: 72)
                    Text("Musyx").font(Font.system(size: 44, weight: .bold))
                }.padding(.top, 28)
                Text("Versión 4.0.0 beta 4 · b238").font(.subheadline).foregroundStyle(.secondary)
                Text("Tu música, sin suscripción.").font(.musixSerif(.title3, .semibold)).multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 10) {
                    Label("MP3, M4A, WAV, FLAC y vídeos como audio", systemImage: "music.note")
                    Label("Crossfade y ecualizador de 10 bandas con 13 presets", systemImage: "slider.vertical.3")
                    Label("Streaming: búsqueda en YouTube, sin cuenta de Google", systemImage: "network")
                    Label("Mix: transiciones automáticas entre canciones", systemImage: "arrow.triangle.merge")
                    Label("Mixes: edita las transiciones de tus playlists", systemImage: "wand.and.stars")
                    Label("Estadísticas de escucha solo en tu iPhone", systemImage: "chart.bar")
                    Label("Temporizador de noche y recordatorios", systemImage: "moon.zzz")
                    Label("Widgets y Siri", systemImage: "waveform")
                    Label("ONLY: enfoque, temporizador y 10 sonidos ambiente", systemImage: "moon.fill")
                    Label("Mando 2.0: tus dispositivos con cuenta", systemImage: "airplayaudio")
                }.font(.subheadline).padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 20)
                Text("Importa los archivos en este iPhone; la biblioteca del Mac no se sincroniza sola. Las carátulas vienen del archivo o de una imagen que elijas. Liquid Glass en iOS 26, material translúcido en anteriores.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 28)
                VStack(spacing: 6) {
                    Text("Creadores").font(.caption).foregroundStyle(.secondary).textCase(.uppercase)
                    Text(AboutView.creators).font(Font.system(size: 28, weight: .semibold))
                }.padding(.top, 10).padding(.bottom, 40)
            }.frame(maxWidth: .infinity)
        }.background(night).navigationTitle("Acerca de Musyx")
    }
}
struct CrossfadeSettings: View {
    @ObservedObject var library: MusicLibrary
    var body: some View {
        Form {
            Toggle("Activar crossfade", isOn: $library.crossfadeEnabled)
            HStack { Text("Duración"); Spacer(); Text("\(Int(library.crossfadeSeconds)) segundos") }
            Slider(value: $library.crossfadeSeconds, in: 1...15, step: 1).disabled(!library.crossfadeEnabled)
            Text("Solapa el final y el inicio con volumen gradual. En canciones cortas se limita a la mitad. Repetir una canción no mezcla consigo misma.").font(.caption).foregroundStyle(.secondary)
        }.scrollContentBackground(.hidden).background(night).navigationTitle("Crossfade")
    }
}
/// One vertical EQ band: drag up or down, double tap to reset. Range -12 ... +12 dB in 0.5 dB steps.
/// 3.0.18: the player's volume slider. While dragging, only this small view changes and the audio is updated without
/// publishing the library; the saved/published volume is written once when the finger lifts.
#if os(iOS)
/// 4.0.0 beta 4 rehecho (punto 14): línea de progreso fina estilo Apple — sin bola visible, la
/// pista engorda mientras se arrastra. UISlider por dentro para conservar gesto y accesibilidad.
private final class AppleLineSlider: UISlider {
    var onBegin: () -> Void = {}
    var onChanged: (Double) -> Void = { _ in }
    var onEnded: (Double) -> Void = { _ in }
    private(set) var lineTracking = false
    override func trackRect(forBounds bounds: CGRect) -> CGRect {
        let base = super.trackRect(forBounds: bounds)
        let h: CGFloat = lineTracking ? 5 : 2.5
        return CGRect(x: base.minX, y: base.midY - h / 2, width: base.width, height: h)
    }
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        jump(to: touch)
        lineTracking = true
        setNeedsDisplay()
        onBegin()
        onChanged(Double(value))
        return true
    }
    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        jump(to: touch)
        onChanged(Double(value))
        return true
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch { jump(to: touch) }
        lineTracking = false
        setNeedsDisplay()
        onEnded(Double(value))
    }
    override func cancelTracking(with event: UIEvent?) {
        lineTracking = false
        setNeedsDisplay()
        onEnded(Double(value))
    }
    private func jump(to touch: UITouch) {
        let width = max(1, bounds.width)
        let fraction = min(1, max(0, touch.location(in: self).x / width))
        setValue(minimumValue + Float(fraction) * (maximumValue - minimumValue), animated: false)
    }
}
private struct AppleProgressLine: UIViewRepresentable {
    let value: Double
    let duration: Double
    let onBegin: () -> Void
    let onChanged: (Double) -> Void
    let onEnded: (Double) -> Void
    func makeUIView(context: Context) -> AppleLineSlider {
        let slider = AppleLineSlider(frame: .zero)
        slider.minimumValue = 0
        slider.maximumValue = Float(max(0.01, duration))
        slider.minimumTrackTintColor = .white.withAlphaComponent(0.95)
        slider.maximumTrackTintColor = .white.withAlphaComponent(0.25)
        slider.setThumbImage(Self.clearThumb, for: .normal)
        slider.setThumbImage(Self.clearThumb, for: .highlighted)
        slider.onBegin = onBegin; slider.onChanged = onChanged; slider.onEnded = onEnded
        slider.accessibilityLabel = "Posición de reproducción"
        return slider
    }
    func updateUIView(_ slider: AppleLineSlider, context: Context) {
        slider.maximumValue = Float(max(0.01, duration))
        if !slider.lineTracking, abs(Double(slider.value) - value) > 0.05 { slider.setValue(Float(value), animated: false) }
    }
    private static let clearThumb: UIImage? = {
        let size = CGSize(width: 4, height: 4)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in UIColor.clear.setFill(); UIRectFill(CGRect(origin: .zero, size: size)) }
    }()
}
/// 4.0.0 b139 (BUILD 2, punto 5): barra gruesa y redondeada estilo Apple Music (en reposo ~8 pt, al tocarla se engorda a ~14 pt).
/// Misma logica que la linea fina anterior: begin / changed / ended con la fraccion 0...1.
private struct ThickLine: View {
    let fraction: Double
    let active: Bool
    let onBegin: () -> Void
    let onChange: (Double) -> Void
    let onEnd: (Double) -> Void
    @State private var dragging = false
    var body: some View {
        GeometryReader { geo in
            let h: CGFloat = active ? 14 : 8
            let f = CGFloat(min(1, max(0, fraction.isFinite ? fraction : 0)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25))
                Capsule().fill(Color.white.opacity(active ? 0.95 : 0.8)).frame(width: max(h, geo.size.width * f))
            }
            .frame(height: h)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let x = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                    if !dragging { dragging = true; onBegin() }
                    onChange(x)
                }
                .onEnded { value in
                    let x = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                    dragging = false
                    onEnd(x)
                })
        }
        .animation(.easeOut(duration: 0.2), value: active)
    }
}
/// 4.0.0 b139 (punto 5): volumen REAL del dispositivo con la misma barra gruesa. Un MPVolumeView casi
/// invisible aporta el deslizador del sistema (el unico que puede cambiar el volumen de verdad).
@MainActor private final class ThickVolumeModel: ObservableObject {
    @Published var level: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    /// 4.0.0 b140 (causa real): en b139 el UISlider del MPVolumeView se buscaba una sola vez al crearlo, cuando todavia no existe
    /// (MPVolumeView lo añade al maquetarse), asi que `slider` quedaba nil y arrastrar la barra no cambiaba el volumen del telefono.
    /// Ahora se guarda el MPVolumeView y el deslizador se busca en el momento de usarlo.
    weak var host: MPVolumeView?
    private var observation: NSKeyValueObservation?
    private var poll: Timer?
    private var touching = false
    init() {
        try? AVAudioSession.sharedInstance().setActive(true)
        observation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            Task { @MainActor in
                guard let self, !self.touching else { return }
                self.level = Double(value)
            }
        }
        // Respaldo: lee el volumen del sistema 4 veces por segundo (una lectura barata) por si el aviso KVO no llega
        // (botones fisicos, centro de control). Solo mueve la barra si el valor cambio de verdad.
        poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            guard self != nil else { timer.invalidate(); return }
            Task { @MainActor in
                guard let self, !self.touching else { return }
                let now = Double(AVAudioSession.sharedInstance().outputVolume)
                if abs(now - self.level) > 0.004 { self.level = now }
            }
        }
    }
    private func systemSlider() -> UISlider? {
        guard let host else { return nil }
        host.layoutIfNeeded()
        return host.subviews.compactMap { $0 as? UISlider }.first
    }
    func begin() { touching = true }
    func set(_ value: Double) {
        level = value
        if let slider = systemSlider() {
            slider.setValue(Float(value), animated: false)
            slider.sendActions(for: .valueChanged)
        }
    }
    func end() { touching = false }
}
private struct VolumeSliderHost: UIViewRepresentable {
    let model: ThickVolumeModel
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 120, height: 40))
        view.showsVolumeSlider = true
        model.host = view
        return view
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) { model.host = uiView }
}
private struct ThickVolumeBar: View {
    @StateObject private var model = ThickVolumeModel()
    @State private var active = false
    var body: some View {
        ThickLine(fraction: model.level, active: active,
                  onBegin: { active = true; model.begin() },
                  onChange: { model.set($0) },
                  onEnd: { model.set($0); active = false; model.end() })
            .background(VolumeSliderHost(model: model).frame(width: 120, height: 40).opacity(0.011).allowsHitTesting(false))
    }
}
/// 4.0.0 beta 4 rehecho (punto 14): volumen REAL del dispositivo (MPVolumeView) con dibujo de línea
/// fina Apple. Los tintes se aplican al UISlider INTERNO: los miembros de tinte propios de
/// MPVolumeView no existen en el SDK (eso rompió la build 124 y se arregló así en la 125).
private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.showsVolumeSlider = true
        view.clipsToBounds = true
        if let slider = view.subviews.compactMap({ $0 as? UISlider }).first {
            slider.minimumTrackTintColor = .white.withAlphaComponent(0.95)
            slider.maximumTrackTintColor = .white.withAlphaComponent(0.25)
            slider.setThumbImage(Self.thumb, for: .normal)
            slider.setThumbImage(Self.thumb, for: .highlighted)
        }
        return view
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
    private static let thumb: UIImage? = {
        let size = CGSize(width: 10, height: 10)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in UIColor.white.setFill(); UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill() }
    }()
}
#endif
/// 4.0.0 beta 4 rehecho (punto 5): vídeo traído de la Fototeca para importarlo como videoclip.
/// El archivo recibido solo vive dentro del cierre: se copia a temporal y de ahí lo importa la biblioteca.
struct ImportedVideo: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in
            SentTransferredFile(video.url)
        } importing: { received in
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: tmp)
            return ImportedVideo(url: tmp)
        }
    }
}
struct PlayerVolumeSlider: View {
    @ObservedObject var library: MusicLibrary
    /// 3.4.7: dibujo de píxeles solo con la sesión Yax activa; el Slider y su lógica no cambian.
    var pixel = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = 0.0
    @State private var dragging = false
    var body: some View {
        Group {
            if pixel {
                YaxPixelSlider(fraction: dragging ? draft : library.volume, label: L("Volumen"),
                               valueText: "\(Int(((dragging ? draft : library.volume) * 100).rounded())) %",
                               began: { draft = library.volume; dragging = true },
                               changed: { value in draft = value; dragging = true; library.previewVolume(value) },
                               ended: { value in
                                   draft = value
                                   if dragging { dragging = false; library.commitVolume(draft) }
                               },
                               adjust: { direction in
                                   let target = min(1, max(0, library.volume + (direction == .increment ? 0.05 : -0.05)))
                                   library.commitVolume(target)
                               })
            } else {
                Slider(value: Binding(get: { dragging ? draft : library.volume }, set: { value in
                    draft = value; dragging = true; library.previewVolume(value)
                }), onEditingChanged: { active in
                    if !active, dragging { dragging = false; library.commitVolume(draft) }
                }).tint(.white).accessibilityLabel(L("Volumen"))
            }
        }
        .onDisappear { if dragging { dragging = false; library.commitVolume(draft) } }
        .onChange(of: scenePhase) { _, phase in if phase != .active, dragging { dragging = false; library.commitVolume(draft) } }
    }
}
/// 3.0.18: preamp / bass / treble slider with a label; same preview-then-commit idea as the volume slider.
struct EQTuneSlider: View {
    @ObservedObject var library: MusicLibrary
    @Environment(\.scenePhase) private var scenePhase
    let kind: Int
    let label: LocalizedStringKey
    let range: ClosedRange<Double>
    let enabled: Bool
    let format: (Double) -> String
    @State private var draft = 0.0
    @State private var dragging = false
    private var stored: Double { kind == 0 ? library.eqPreamp : kind == 1 ? library.eqBass : library.eqTreble }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(label); Spacer(); Text(format(dragging ? draft : stored)).monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: Binding(get: { dragging ? draft : stored }, set: { value in
                draft = value; dragging = true; library.previewTune(kind, value)
            }), in: range, step: 0.5, onEditingChanged: { active in
                if !active, dragging { dragging = false; library.commitTune(kind, draft) }
            }).disabled(!enabled)
        }
        .onDisappear { if dragging { dragging = false; library.commitTune(kind, draft) } }
        .onChange(of: scenePhase) { _, phase in if phase != .active, dragging { dragging = false; library.commitTune(kind, draft) } }
    }
}
struct VerticalEQSlider: View {
    @Binding var value: Double
    let enabled: Bool
    let accent: Color
    var onEnd: () -> Void = {}
    private let range = 12.0
    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let fraction = CGFloat((value + range) / (2 * range))
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.white.opacity(0.10)).frame(width: 6)
                // 3.0.0 Alpha 11.4: relleno del tirador hacia ABAJO hasta el pie de la pista, como en la
                // captura del ecualizador de la app de referencia (antes iba del centro al tirador).
                Capsule().fill(enabled ? accent : Color.secondary.opacity(0.4))
                    .frame(width: 6, height: max(2, fraction * height))
                // 3.0.0 Alpha 11: tirador blanco como en la captura del ecualizador.
                Capsule().fill(enabled ? Color.white : Color.secondary).frame(width: 14, height: 30)
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .position(x: geo.size.width / 2, y: height * (1 - fraction))
            }
            .frame(width: geo.size.width, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled else { return }
                let clamped = min(max(0, drag.location.y), height)
                let raw = (1 - Double(clamped / height)) * 2 * range - range
                let stepped = (raw * 2).rounded() / 2
                if stepped != value { value = min(range, max(-range, stepped)) }
            }.onEnded { _ in onEnd() })
            .simultaneousGesture(TapGesture(count: 2).onEnded { if enabled { Haptics.select(); value = 0; onEnd() } })
        }
    }
}
struct EQSettings: View {
    @ObservedObject var library: MusicLibrary
    /// 3.0.18: band values while a slider is dragged (sent to the audio without publishing the library).
    @State private var liveGains: [Double]?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var showSave = false
    @State private var saveName = ""
    @State private var editorVersion: EQVersion?
    @State private var editorIsNew = false
    // 3.0.0 Alpha 11.4: etiqueta de la banda grave corregida (la estantería real es de 80 Hz).
    private let hz = ["80", "125", "250", "500", "1k", "2k", "4k", "8k", "12k", "16k"]
    /// 3.0.0 Alpha 11.4: un decimal sin signo «+», como en la captura («0.0», «-3.0»).
    private func db(_ value: Double) -> String { String(format: "%.1f", value) }
    private var newDraft: EQVersion { EQVersion(name: "", gains: library.gains, preamp: library.eqPreamp, bass: library.eqBass, treble: library.eqTreble) }
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                // 3.0.0 Alpha 11.4: cabecera de la captura — pastilla «Activar», título y ✓ para cerrar.
                ZStack {
                    Text("Ecualizador").font(.headline)
                    HStack {
                        Button(library.eqEnabled ? "Desactivar" : "Activar") { Haptics.select(); library.eqEnabled.toggle() }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(Color(white: 0.22), in: Capsule())
                        Spacer(minLength: 0)
                        Button { dismiss() } label: {
                            Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(.white)
                                .frame(width: 34, height: 34).background(Color(white: 0.22), in: Circle())
                        }.accessibilityLabel("Listo")
                    }
                }.padding(.horizontal, 16).padding(.top, 34)
                // 3.0.0 Beta 1: 34 pt arriba para que la cabecera (Desactivar / titulo / tic) quede
                // claramente por debajo de la linea de bajada que dibuja el sistema en la hoja.
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<10, id: \.self) { i in
                        VStack(spacing: 6) {
                            Text(db(liveGains?[i] ?? library.gains[i])).font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(library.eqEnabled ? Color.primary : Color.secondary).lineLimit(1).minimumScaleFactor(0.6)
                            VerticalEQSlider(value: Binding(get: { liveGains?[i] ?? library.gains[i] }, set: { value in
                                var next = liveGains ?? library.gains; next[i] = value; liveGains = next; library.previewGains(next)
                            }), enabled: library.eqEnabled, accent: Color.accentColor, onEnd: {
                                if let done = liveGains { liveGains = nil; library.commitGains(done) }
                            })
                                .frame(height: 230)
                            Text(hz[i]).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }.padding(.horizontal, 8)
                .onDisappear { if let done = liveGains { liveGains = nil; library.commitGains(done) } }
                .onChange(of: scenePhase) { _, phase in if phase != .active, let done = liveGains { liveGains = nil; library.commitGains(done) } }
                // 3.0.0 Alpha 11.4: «Restablecer» / «Guardar como…» como texto suelto a cada lado, como en la captura.
                HStack {
                    Button("Restablecer") { library.preset("Plano"); library.eqPreamp = 0; library.eqBass = 0; library.eqTreble = 0 }
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Guardar como…") { saveName = ""; showSave = true }
                        .font(.subheadline).foregroundStyle(.secondary)
                }.buttonStyle(MusixPressStyle()).padding(.horizontal, 20)
                // 3.0.0 Alpha 11.4: parrilla de pastillas de presets en dos columnas, con «Personalizado…»
                // primero (abre el editor con las bandas actuales), como en la captura.
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                    Button {
                        Haptics.tap(); editorIsNew = true; editorVersion = newDraft
                    } label: {
                        Text("Personalizado…").font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(MusixPressStyle())
                    ForEach(MusicLibrary.eqPresets, id: \.name) { item in
                        let selected = library.eqEnabled && library.gains == item.gains && library.activeVersionID == nil
                        Button { Haptics.select(); library.preset(item.name) } label: {
                            Text(L(item.name)).font(.subheadline.weight(.semibold))
                                .foregroundStyle(selected ? Color.black : Color.primary)
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                                .background(selected ? Color.accentColor : Color(white: 0.16), in: RoundedRectangle(cornerRadius: 14))
                        }.buttonStyle(MusixPressStyle())
                        .contextMenu {
                            Button { library.saveBuiltinPresetCopy(item.name) } label: { Label("Guardar como preset mío para editarlo", systemImage: "square.and.arrow.down") }
                        }
                    }
                }.padding(.horizontal, 16)
                // El EQ actúa sobre la biblioteca y las descargas; el streaming de YouTube no pasa por el motor.
                Text("Desliza cada banda (-12 a +12 dB); doble toque para dejarla en 0. El EQ actúa sobre tu biblioteca y descargas (el streaming de YouTube no pasa por el EQ), también durante una mezcla.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Mis presets").font(.headline)
                    if library.eqVersions.isEmpty {
                        Text("Aquí salen los presets que crees. Toca uno para usarlo; mantén pulsado para editarlo, duplicarlo o borrarlo.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(library.eqVersions) { version in
                        let selected = library.eqEnabled && library.eqMatches(version)
                        Button { Haptics.select(); library.loadEQVersion(version) } label: {
                            HStack(spacing: 12) {
                                EQMiniCurve(gains: version.gains, color: selected ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(version.name).foregroundStyle(.primary).lineLimit(1)
                                    Text(version.date, style: .date).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }.contentShape(Rectangle())
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 14))
                        }.buttonStyle(MusixPressStyle())
                        .contextMenu {
                            Button { editorIsNew = false; editorVersion = version } label: { Label("Editar (nombre y bandas)", systemImage: "slider.horizontal.3") }
                            Button { library.updateEQVersion(version.id); Haptics.success() } label: { Label("Guardar aquí los ajustes actuales", systemImage: "arrow.triangle.2.circlepath") }
                            Button { library.duplicateEQVersion(version.id) } label: { Label("Duplicar", systemImage: "plus.square.on.square") }
                            Button(role: .destructive) { library.deleteEQVersion(version.id) } label: { Label("Eliminar", systemImage: "trash") }
                        }
                    }
                    if library.activeVersionModified, let id = library.activeVersionID, let active = library.eqVersions.first(where: { $0.id == id }) {
                        Button { library.updateEQVersion(id); Haptics.success() } label: { Label("Guardar cambios en «\(active.name)»", systemImage: "checkmark.circle") }
                    }
                    HStack(spacing: 18) {
                        Button { Haptics.tap(); editorIsNew = true; editorVersion = newDraft } label: { Label("Crear preset nuevo", systemImage: "plus.circle") }
                        if let backup = library.eqBackup, !library.eqMatches(backup) {
                            Button { Haptics.select(); library.restoreEQBackup() } label: { Label("Volver a la que tenías", systemImage: "arrow.uturn.backward") }
                        }
                    }.font(.subheadline)
                }.padding(.horizontal, 20)
                VStack(alignment: .leading, spacing: 14) {
                    Text("Más ajustes").font(.headline)
                    EQTuneSlider(library: library, kind: 0, label: "Ganancia previa", range: -12...12, enabled: library.eqEnabled, format: { v in db(v) + " dB" })
                    EQTuneSlider(library: library, kind: 1, label: "Refuerzo de graves", range: 0...9, enabled: library.eqEnabled, format: { v in "+" + db(v).replacingOccurrences(of: "+", with: "") + " dB" })
                    EQTuneSlider(library: library, kind: 2, label: "Refuerzo de agudos", range: 0...9, enabled: library.eqEnabled, format: { v in "+" + db(v).replacingOccurrences(of: "+", with: "") + " dB" })
                    Text("Graves y 12/16 kHz son filtros de estantería; las otras ocho bandas son campanas de una octava. Al subir bandas se baja la ganancia global para evitar saturación. El audio no se analiza en vivo y no hay gráfica de espectro.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 20)
            }.padding(.bottom, 32)
        }
        .background(Color(white: 0.12).ignoresSafeArea())
        .alert("Guardar versión", isPresented: $showSave) {
            TextField("Nombre", text: $saveName)
            Button("Guardar") { library.saveEQVersion(name: saveName); Haptics.success() }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Se guardan las 10 bandas, la ganancia previa y los refuerzos.") }
        .sheet(item: $editorVersion) { draft in
            PresetEditor(draft: draft, isNew: editorIsNew) { saved in
                if editorIsNew { library.addEQVersion(saved) } else { library.replaceEQVersion(saved) }
            }
        }
        .onChange(of: library.gains) { _, _ in Haptics.select() }
    }
}

struct SearchBar: View {
    @Binding var text: String
    let accent: Color
    var placeholder = "Buscar"
    var focusTrigger = 0
    var debounceSearch = false
    /// b144: botón redondo «X» a la derecha cuando el campo está enfocado o tiene texto (como el vídeo de Buscar).
    var cancelable = false
    var onActiveChange: ((Bool) -> Void)? = nil
    /// b145: el padre decide cuándo está «activo» (tocar Streaming/Biblioteca quita el foco y NO debe salir de la búsqueda).
    var showCancel = false
    var onCancel: (() -> Void)? = nil
    @FocusState private var focused: Bool
    @State private var draft = ""
    @State private var lastPublished = ""
    var body: some View {
        HStack(spacing: 10) {
            field
            if cancelable && (showCancel || focused || !text.isEmpty) {
                Button { Haptics.tap(); focused = false; draft = ""; lastPublished = ""; text = ""; onCancel?() } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(.primary).frame(width: 52, height: 52).contentShape(Circle())
                }
                .buttonStyle(.plain).modifier(LiquidGlassCapsule())
                .accessibilityLabel(L("Cancelar"))
                // b147 (hipótesis): la X entra deslizando desde la derecha mientras el campo se encoge.
                .transition(.move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.6)))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: cancelable && (showCancel || focused || !text.isEmpty))
        .onChange(of: focused) { _, value in onActiveChange?(value) }
    }
    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: cancelable ? 20 : 17, weight: .medium)).foregroundStyle(accent)
            TextField(placeholder, text: debounceSearch ? $draft : $text).font(.system(size: cancelable ? 19 : 17)).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused).frame(maxWidth: .infinity)
            if !(debounceSearch ? draft : text).isEmpty { Button { focused = true; draft = ""; lastPublished = ""; text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(.borderless).accessibilityLabel(L("Borrar búsqueda")) }
        }.padding(.horizontal, 18).padding(.vertical, cancelable ? 16 : 14)
        // Toda la capsula enfoca el campo: antes solo respondia el TextField en si (zona pequena).
        // 3.4.8: el toque que enfoca el campo va en una capa DETRÁS, no sobre toda la cápsula: así la X (y el campo) reciben su toque
        // sin competir con el gesto del contenedor ni con el toque de fila de la lista.
        .background(Color.clear.contentShape(Rectangle()).onTapGesture { focused = true })
        .background(SearchFieldAnchor())
        .onAppear { draft = text; lastPublished = text }
        .onChange(of: text) { _, value in
            if value != lastPublished { draft = value; lastPublished = value }
        }
        .task(id: draft) {
            guard debounceSearch, draft != text else { return }
            do { try await Task.sleep(nanoseconds: 120_000_000) } catch { return }
            lastPublished = draft
            text = draft
        }
        .onChange(of: focusTrigger) { _, _ in focused = true }
        .modifier(LiquidGlassCapsule())
    }
}
/// Big cover at the top of album / artist / playlist screens. It blurs, shrinks and fades as the list scrolls up.
/// 3.0.0 Alpha 11: cabecera del nuevo diseño. Artista (round): imagen a todo lo ancho con degradado,
/// nombre grande abajo a la izquierda y play redondo en acento. Álbum/lista: carátula centrada, título,
/// artista en acento y aleatorio + Reproducir como en las capturas.
struct DetailHeader: View {
    let image: UIImage?
    /// 0.6.2: carátula online de respaldo cuando no hay imagen local (listas solo online).
    var onlineURL: URL? = nil
    let title: String
    let subtitle: String?
    let round: Bool
    let accent: Color
    var symbol: String? = nil
    /// 4.0.0 beta 4 rehecho (punto 12): línea de metadatos del álbum (género · nº de canciones ·
    /// minutos), como la línea «Música latina · 2026 · …» de la página de álbum de la referencia.
    var meta: String? = nil
    let play: () -> Void
    let shuffle: () -> Void
    /// Save this group as a numbered custom playlist.
    var enqueue: (() -> Void)? = nil
    /// 4.0.0 build 1 (petición suya: «que los títulos grandes se vayan encogiendo al bajar»).
    /// Se mide la posición del título en pantalla; cuanto más sube, más encoge (hasta un 60%),
    /// como en Apple Music. El resto de la cabecera no cambia.
    @State private var titleBaseY: CGFloat? = nil
    @State private var titleCollapse: CGFloat = 0
    /// 0.6.3 (petición suya, punto 4): mantener pulsado el título muestra la FICHA GRANDE
    /// (título enorme y, si lo hay, el autor debajo), sin salir de la pantalla.
    @State private var showBigTitle = false
    private func trackTitle(_ y: CGFloat) {
        if titleBaseY == nil { titleBaseY = y }
        if let base = titleBaseY { titleCollapse = min(1, max(0, (base - y) / 140)) }
    }
    private func titleTracker() -> some View {
        GeometryReader { geo in Color.clear
            .onAppear { trackTitle(geo.frame(in: .global).minY) }
            .onChange(of: geo.frame(in: .global).minY) { _, y in trackTitle(y) }
        }
    }
    var body: some View {
        if round {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let image { Image(uiImage: image).resizable().interpolation(.high).scaledToFill() }
                    else { LinearGradient(colors: [Color(white: 0.22), Color(white: 0.10)], startPoint: .top, endPoint: .bottom) }
                }.frame(maxWidth: .infinity).frame(height: 340).clipped()
                LinearGradient(colors: [.clear, Color.black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                    .frame(height: 340).allowsHitTesting(false)
                HStack(alignment: .bottom) {
                    Text(title).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.6)
                        .scaleEffect(1 - titleCollapse * 0.4, anchor: .leading)
                        .opacity(1 - titleCollapse * 0.3)
                        .onLongPressGesture(minimumDuration: 0.45) { showBigTitle = true }
                        .background(titleTracker())
                    Spacer(minLength: 0)
                    Button(action: play) {
                        Image(systemName: "play.fill").font(.title2).foregroundStyle(.black)
                            .frame(width: 62, height: 62).background(accent, in: Circle())
                    }.buttonStyle(MusixPressStyle()).accessibilityLabel(L("Reproducir"))
                }.padding(18)
            }
            .sheet(isPresented: $showBigTitle) { bigTitleSheet }
        } else {
            VStack(spacing: 14) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 150)).foregroundStyle(accent)
                        .frame(height: 200).padding(.top, 16)
                } else {
                    ZStack {
                        CoverView(image: image, size: 260, accent: accent)
                        if image == nil, let onlineURL {
                            AsyncImage(url: onlineURL, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                                if let loaded = phase.image { loaded.resizable().scaledToFill().transition(.opacity) }
                            }.frame(width: 260, height: 260).clipped().clipShape(RoundedRectangle(cornerRadius: max(8, 260 * 0.07)))
                        }
                    }
                    .shadow(color: .black.opacity(0.5), radius: 16, y: 8).padding(.top, 10)
                }
                Text(title).font(.title2.weight(.bold)).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 24)
                    .scaleEffect(1 - titleCollapse * 0.4)
                    .opacity(1 - titleCollapse * 0.3)
                    .onLongPressGesture(minimumDuration: 0.45) { showBigTitle = true }
                    .background(titleTracker())
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(accent).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 24)
                }
                // 4.0.0 beta 4 rehecho (punto 12): línea de metadatos en gris pequeño, centrada.
                if let meta, !meta.isEmpty {
                    Text(meta).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 24)
                }
                HStack(spacing: 16) {
                    Button(action: shuffle) {
                        Image(systemName: "shuffle").font(.title3).foregroundStyle(accent)
                            .frame(width: 56, height: 56).background(Color(white: 0.13), in: Circle())
                    }.buttonStyle(MusixPressStyle()).accessibilityLabel(L("Aleatorio"))
                    Button(action: play) {
                        Label(L("Reproducir"), systemImage: "play.fill").font(.headline.weight(.semibold)).foregroundStyle(accent)
                            .padding(.horizontal, 28).padding(.vertical, 15).background(Color(white: 0.13), in: Capsule())
                    }.buttonStyle(MusixPressStyle())
                    if let enqueue {
                        Button(action: enqueue) {
                            Image(systemName: "plus").font(.title3).foregroundStyle(accent)
                                .frame(width: 56, height: 56).background(Color(white: 0.13), in: Circle())
                        }.buttonStyle(MusixPressStyle()).accessibilityLabel(L("Guardar como playlist"))
                    }
                }
            }.frame(maxWidth: .infinity).padding(.bottom, 12)
            // 4.0.0 beta 4 rehecho (punto 12): fondo de la página teñido por la carátula del álbum
            // (copia desenfocada en caché, en degradado hacia el fondo), como la página de la referencia.
            .background(alignment: .top) {
                if let image {
                    Image(uiImage: BackdropCache.blurred(source: image)).resizable().interpolation(.high).scaledToFill()
                        .frame(maxWidth: .infinity).frame(height: 430).clipped()
                        .mask(LinearGradient(colors: [Color.black.opacity(0.5), Color.black.opacity(0.22), .clear], startPoint: .top, endPoint: .bottom))
                        .allowsHitTesting(false)
                }
            }
            .sheet(isPresented: $showBigTitle) { bigTitleSheet }
        }
    }
    /// 0.6.3 (punto 4): la ficha grande que sale al mantener pulsado el título.
    @ViewBuilder private var bigTitleSheet: some View {
        VStack(spacing: 14) {
            Text(title).font(.system(size: 46, weight: .bold)).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.5)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(night.ignoresSafeArea())
        .presentationDetents([.height(240)])
    }
}
struct StretchHeader: View {
    let image: UIImage?
    let title: String
    let subtitle: String?
    let round: Bool
    let accent: Color
    var body: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .global).minY
            let pull = max(0, minY - 60)
            let scrolled = max(0, 60 - minY)
            let amount = min(1, scrolled / 260)
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let image { Image(uiImage: image).resizable().interpolation(.high).scaledToFill() }
                    else { LinearGradient(colors: [accent.opacity(0.5), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                }
                .frame(width: geo.size.width, height: 340 + pull).clipped()
                .blur(radius: amount * 22).opacity(1 - amount * 0.85)
                .offset(y: -pull)
                LinearGradient(colors: [.clear, Color.black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.musixSerif(.largeTitle, .bold)).lineLimit(2).minimumScaleFactor(0.6)
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.8)) }
                }.padding(18).opacity(1 - amount * 1.4)
            }
        }.frame(height: 340)
    }
}
struct CoverView: View {
    let image: UIImage?
    let size: CGFloat
    let accent: Color
    var round = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        // Slightly larger small covers on iPad (regular width); iPhone sizes are unchanged.
        // Whole points only: a fractional size (64 x 1.18) left a thin line at the bottom of round covers on iPad.
        let size = sizeClass == .regular && self.size < 100 ? (self.size * 1.18).rounded() : self.size
        return ZStack {
            if let image { Image(uiImage: image).resizable().interpolation(.high).scaledToFill().frame(width: size, height: size).clipped() }
            else { LinearGradient(colors: [Color(white: 0.15), night], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note").font(.system(size: size * 0.35)).foregroundStyle(.white.opacity(0.65)) }
        }.frame(width: size, height: size).clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: max(8, size * 0.07))))
    }
}

/// 0.6.1 (pedido suyo: «las carátulas de las listas no se ven»): las listas que solo tienen
/// canciones online no tienen archivo local de carátula; usa la local y, si no hay, la carátula
/// online de la primera canción de la lista que la tenga.
struct PlaylistCoverView: View {
    let library: MusicLibrary
    let playlist: Playlist
    let size: CGFloat
    let accent: Color
    /// 0.6.2: radio e icono del hueco configurables para usar la MISMA vista (con respaldo online)
    /// en todos los sitios donde sale una lista: filas, baldosas de Inicio, anclados, cabecera y editor.
    var radius: CGFloat? = nil
    var placeholderIcon: CGFloat? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        let size = sizeClass == .regular && self.size < 100 ? (self.size * 1.18).rounded() : self.size
        let radius = self.radius ?? max(8, size * 0.07)
        let local = library.playlistThumbnail(for: playlist.id)
        return ZStack {
            if let local {
                Image(uiImage: local).resizable().interpolation(.high).scaledToFill().frame(width: size, height: size).clipped()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.15), night], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: placeholderIcon ?? size * 0.35)).foregroundStyle(.white.opacity(0.65))
                }
                // 0.6.1: listas con canciones solo online (sin archivo local de carátula): la
                // carátula online de la primera canción de la lista que la tenga.
                if let url = library.playlistOnlineArtworkURL(for: playlist.id) {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        if let image = phase.image { image.resizable().scaledToFill().transition(.opacity) }
                    }.frame(width: size, height: size).clipped()
                }
            }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: radius))
    }
}
/// 3.2 beta 5: retrato REAL del artista cuando ArtistPhotoStore ya lo tiene verificado; en cualquier
/// otro caso (sin resolver, sin conexión, sin foto verificada) se muestra la carátula circular de
/// siempre. Nunca iniciales ni la cara de un homónimo presentadas como el artista.
struct ArtistPhotoView: View {
    let name: String
    let songs: [Song]
    let fallback: UIImage?
    let size: CGFloat
    let accent: Color
    /// Sin carátula ni retrato: el círculo con micrófono que usan las secciones de artistas destacados.
    var micPlaceholder: Bool = false
    /// Variante clara sobre fondo oscuro (fila de «Artistas destacados» de Inicio).
    var micOnDark: Bool = false
    @ObservedObject private var store = ArtistPhotoStore.shared
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        let size = sizeClass == .regular && self.size < 100 ? (self.size * 1.18).rounded() : self.size
        Group {
            if let photo = store.images[ArtistCredit.key(name)] {
                Image(uiImage: photo).resizable().interpolation(.high).scaledToFill()
                    .frame(width: size, height: size).clipped().clipShape(Circle())
            } else if fallback == nil, micPlaceholder, micOnDark {
                ZStack {
                    Circle().fill(Color.white.opacity(0.14))
                    Image(systemName: "music.mic").font(.system(size: self.size >= 100 ? 40 : 28)).foregroundStyle(.white.opacity(0.6))
                }.frame(width: size, height: size)
            } else if fallback == nil, micPlaceholder {
                ZStack {
                    Circle().fill(Color(white: 0.13))
                    Image(systemName: "music.mic").font(self.size >= 100 ? .largeTitle : .title2).foregroundStyle(Color(white: 0.45))
                }.frame(width: size, height: size)
            } else {
                CoverView(image: fallback, size: self.size, accent: accent, round: true)
            }
        }
        .task { _ = store.image(forArtist: name, songs: songs) }
        // Mientras la vista es visible su clave no puede ser expulsada de la caché en memoria
        // (una expulsión la cambiaría por la carátula sin que .task volviera a dispararse).
        .onAppear { store.setActive(ArtistCredit.key(name), true) }
        .onDisappear { store.setActive(ArtistCredit.key(name), false) }
    }
}

/// 3.0.0 Alpha 11: el nuevo diseño usa tarjetas y píldoras planas gris oscuro sobre negro
/// (sin cristal ni bordes), como en las referencias.
/// b145: Liquid Glass real (iOS 26 con Xcode 26); en sistemas anteriores, el fondo gris de siempre.
struct LiquidGlassCapsule: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else { content.background(Color(white: 0.13), in: Capsule()) }
        #else
        content.background(Color(white: 0.13), in: Capsule())
        #endif
    }
}
struct MusixGlass: ViewModifier {
    let accent: Color
    var capsule = false
    var radius: CGFloat = 18
    @ViewBuilder func body(content: Content) -> some View {
        if capsule {
            content.background(Color(white: 0.13), in: Capsule())
        } else {
            content.background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: radius))
        }
    }
}
/// Beta 4: the big play button is Liquid Glass tinted with the accent on iOS 26, and a plain accent circle on older systems.
struct GlassPlayCircle: ViewModifier {
    let tint: Color
    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular.tint(tint), in: Circle())
        } else { fallback(content) }
        #else
        fallback(content)
        #endif
    }
    @ViewBuilder private func fallback(_ content: Content) -> some View {
        content.background(tint, in: Circle()).overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
    }
}
struct PlayPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reducedSystem
    @Environment(\.appReduceMotion) private var reducedApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduced: Bool { reducedSystem || reducedApp }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? 0.92 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(reduced ? nil : .spring(response: 0.3, dampingFraction: 0.55), value: configuration.isPressed)
    }
}
struct MusixPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reducedSystem
    @Environment(\.appReduceMotion) private var reducedApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduced: Bool { reducedSystem || reducedApp }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1).scaleEffect(configuration.isPressed && !reduced ? 0.94 : 1)
            .animation(reduced ? nil : .spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
struct PlayingBars: View {
    let isPlaying: Bool
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reducedSystem
    @Environment(\.appReduceMotion) private var reducedApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduced: Bool { reducedSystem || reducedApp }
    var body: some View {
        // 2.8.0: a simple pulse while the song plays (the animated waveform cost CPU non-stop) and stops when paused.
        Image(systemName: isPlaying ? "waveform" : "pause.fill")
            .font(.callout.weight(.semibold)).foregroundStyle(accent).frame(width: 28, height: 28)
            .symbolEffect(.pulse, options: .repeating, isActive: isPlaying && !reduced)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityLabel(isPlaying ? L("Reproduciendo") : L("Seleccionada"))
    }
}
struct CanvasStyle: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    var dismiss: ScrollDismissesKeyboardMode = .interactively
    /// b156 (BUILD 4, punto 4): color de la carátula; tiñe la franja de arriba (bajo la barra) y se funde al negro.
    var tint: Color? = nil
    @ViewBuilder private var canvasBackground: some View {
        if let tint {
            ZStack(alignment: .top) {
                night
                LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.45), tint.opacity(0.0)], startPoint: .top, endPoint: .bottom).frame(height: 560)
            }.ignoresSafeArea()
        } else { night }
    }
    func body(content: Content) -> some View {
        content.listStyle(.plain).scrollContentBackground(.hidden).background(canvasBackground).scrollDismissesKeyboard(dismiss)
            .contentMargins(.horizontal, sizeClass == .regular ? 28 : 0, for: .scrollContent)
            .contentMargins(.top, 0, for: .scrollContent)
    }
}
extension View {
    func rowCanvas() -> some View { self.listRowBackground(night).listRowSeparatorTint(.white.opacity(0.08)) }
    func canvas(dismiss: ScrollDismissesKeyboardMode = .interactively, tint: Color? = nil) -> some View { self.modifier(CanvasStyle(dismiss: dismiss, tint: tint)) }
}

struct SongEditor: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let song: Song
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var explicitMark = false
    @State private var photo: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var loading = false
    @State private var failure: String?
    @State private var lookupError: String?
    @State private var results: [LookupResult] = []
    @State private var searching = false
    @State private var searched = false
    @State private var picked: LookupResult?
    @State private var searchText = ""
    /// 3.0.0 Alpha 11.4: hoja de letras desde la fila «Añadir letra» (referencia).
    @State private var showLyrics = false
    private func lookup() {
        searching = true; searched = false; results = []; picked = nil; lookupError = nil
        let query = (searchText, title, artist)
        Task {
            do {
                let found = try await SongLookup.search(query: query.0, title: query.1, artist: query.2)
                results = found; searching = false; searched = true
            } catch {
                results = []; searching = false; searched = false; lookupError = error.localizedDescription
            }
        }
    }
    private func confirm(_ item: LookupResult) {
        title = item.title
        if !item.artist.isEmpty { artist = item.artist }
        if !item.album.isEmpty { album = item.album }
        picked = nil
        guard let url = item.artworkURL else { return }
        loading = true
        Task {
            if let data = await SongLookup.downloadImage(url) { imageData = data }
            loading = false
        }
    }
    @ViewBuilder private func diffRow(_ label: String, old: String, new: String) -> some View {
        if !new.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                if old == new { Text(new) }
                else {
                    Text(old.isEmpty ? "(vacío)" : old).strikethrough().foregroundStyle(.secondary)
                    Text(new).foregroundStyle(accent)
                }
            }
        }
    }
    /// 3.0.0 Alpha 11.7: campo con etiqueta encima y tarjeta con chip de icono, como «Editar canción»
    /// de la referencia (etiqueta «Artista principal» sobre su tarjeta, etc.).
    // Campo de edición: TODA la píldora visible enfoca el campo (antes solo respondía la línea del TextField).
    private struct EditorField: View {
        let label: String
        let icon: String
        @Binding var text: String
        let accent: Color
        @FocusState private var focused: Bool
        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(.subheadline.weight(.semibold)).padding(.horizontal, 4)
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.callout).foregroundStyle(accent)
                        .frame(width: 34, height: 34).background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                    TextField(label, text: $text).focused($focused)
                }.padding(.horizontal, 14).padding(.vertical, 12).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 20))
                .contentShape(Rectangle()).onTapGesture { focused = true }
            }
        }
    }
    /// 3.0.0 Alpha 11.7: tarjeta-píldora de acción con chip de icono en acento (referencia).
    @ViewBuilder private func editorPill(icon: String, title: String, chevron: Bool = false, trailing: AnyView? = nil, action: (() -> Void)? = nil) -> some View {
        let row = HStack(spacing: 12) {
            Image(systemName: icon).font(.callout).foregroundStyle(accent)
                .frame(width: 34, height: 34).background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
            Text(title).foregroundStyle(.primary)
            Spacer()
            if let trailing { trailing }
            if chevron { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
        }.padding(.horizontal, 14).padding(.vertical, 10).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 20))
        if let action { Button(action: action) { row } } else { row }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 3.0.0 Alpha 11.7: composición calcada de «Editar canción» (vídeo de referencia):
                    // tarjeta superior con carátula centrada, insignia de foto en acento y título debajo.
                    VStack(spacing: 14) {
                        CoverView(image: imageData.flatMap({ ArtworkImage.load(data: $0) }) ?? library.artwork[song.id], size: 190, accent: accent)
                            .overlay {
                                PhotosPicker(selection: $photo, matching: .images) {
                                    Image(systemName: "photo").font(.title3).foregroundStyle(.black)
                                        .frame(width: 56, height: 56).background(accent.opacity(0.85), in: Circle())
                                }.accessibilityLabel(L("Cambiar carátula"))
                            }
                        Text(title.isEmpty ? song.displayTitle : title).font(.headline).lineLimit(1)
                        if loading { ProgressView("Cargando imagen…") }
                    }.frame(maxWidth: .infinity).padding(.vertical, 18)
                    .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 20))
                    editorPill(icon: "star", title: L("Favorito"), trailing: AnyView(
                        Toggle("", isOn: Binding(get: { library.song(withID: song.id)?.favorite == true }, set: { _ in
                            withAnimation(.spring(response: 0.16, dampingFraction: 0.6)) { library.toggleFavorite(song) }
                        })).labelsHidden().tint(accent)
                    ))
                    editorPill(icon: "e.square", title: L("Contenido explícito (E)"), trailing: AnyView(
                        Toggle("", isOn: $explicitMark).labelsHidden().tint(accent)
                    ))
                    editorPill(icon: "quote.bubble", title: L("Añadir letra"), chevron: true) { showLyrics = true }
                    EditorField(label: L("Título"), icon: "music.note", text: $title, accent: accent)
                    EditorField(label: L("Artista principal"), icon: "music.mic", text: $artist, accent: accent)
                    EditorField(label: L("Álbum"), icon: "square.stack", text: $album, accent: accent)
                    Text("Solo cambia la copia de datos en Musyx. El archivo original no se modifica.").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                    // Buscador de datos reales (Deezer, iTunes y MusicBrainz), función existente de MusiX.
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Datos reales (online)")).font(.subheadline.weight(.semibold)).padding(.horizontal, 4)
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                Image(systemName: "magnifyingglass").font(.callout).foregroundStyle(accent)
                                    .frame(width: 34, height: 34).background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                                TextField("Texto a buscar (título y artista)", text: $searchText).submitLabel(.search).onSubmit { lookup() }
                            }
                            Button { lookup() } label: { Label("Buscar datos reales", systemImage: "magnifyingglass.circle").frame(maxWidth: .infinity) }
                                .disabled(searching || searchText.trimmingCharacters(in: .whitespaces).isEmpty)
                            if searching { ProgressView("Buscando en Deezer, iTunes y MusicBrainz…") }
                            if let lookupError { Text(lookupError).font(.caption).foregroundStyle(.red) }
                            if searched && results.isEmpty { Text("No se encontró nada. Prueba a corregir el título o el artista.").font(.caption).foregroundStyle(.secondary) }
                            ForEach(results) { item in
                                Button { picked = item } label: {
                                    HStack(spacing: 10) {
                                        AsyncImage(url: item.artworkURL) { phase in
                                            if let image = phase.image { image.resizable().scaledToFill() } else { Color(white: 0.2) }
                                        }.frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 6))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title).foregroundStyle(.primary).lineLimit(1)
                                            Text(item.artist + (item.album.isEmpty ? "" : " · " + item.album)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        Text(item.source).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if let item = picked {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Cambios propuestos").font(.headline)
                                    diffRow("Título", old: title, new: item.title)
                                    diffRow("Artista", old: artist, new: item.artist)
                                    diffRow("Álbum", old: album, new: item.album)
                                    if item.artworkURL != nil { Text("Carátula: se sustituirá por la del catálogo").font(.caption).foregroundStyle(accent) }
                                    HStack {
                                        Button("Confirmar cambios") { confirm(item) }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                                        Button("Descartar") { picked = nil }.buttonStyle(.bordered)
                                    }
                                    Text("Los cambios solo se rellenan aquí. No se guardan hasta que pulses Guardar.").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }.padding(14).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 20))
                    }
                }.padding(16)
            }.background(night).navigationTitle("Editar canción").navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
                .toolbar {
                    // 3.0.0 Alpha 11.7: atrás para cerrar y ✓ en círculo de acento para guardar (referencia).
                    ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Cancelar") }
                    ToolbarItem(placement: .confirmationAction) { Button {
                        if library.editSong(song.id, title: title, artist: artist, album: album, imageData: imageData, explicit: explicitMark) { dismiss() }
                        else { failure = library.errorMessage; library.errorMessage = nil }
                    } label: {
                        Image(systemName: "checkmark").font(.callout.weight(.bold)).foregroundStyle(Color.black)
                            .frame(width: 30, height: 30).background(accent, in: Circle())
                    }.accessibilityLabel("Guardar")
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loading) }
                }
        }.tint(accent).accentColor(accent).preferredColorScheme(.dark)
            .onAppear {
                title = song.title; artist = song.artist; album = song.album ?? ""; explicitMark = song.isExplicit
                searchText = SongLookup.suggestedQuery(title: song.title, artist: song.artist)
            }
            .task(id: photo) {
                guard let photo else { return }; loading = true; defer { loading = false }
                do { imageData = try await photo.loadTransferable(type: Data.self); if imageData == nil { failure = "No se pudo cargar la imagen." } }
                catch { failure = error.localizedDescription }
            }
            .alert("No se pudo guardar", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) { Button("Vale") { failure = nil } } message: { Text(failure ?? "") }
            .sheet(isPresented: $showLyrics) { LyricsEditor(song: song) }
    }
}
struct PlaylistEditor: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    var playlist: Playlist?
    var closeAction: (() -> Void)? = nil
    private func closeEditor() { if let closeAction { closeAction() } else { dismiss() } }
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var photo: PhotosPickerItem?
    @State private var data: Data?
    @State private var loading = false
    @State private var failure: String?
    var body: some View {
        NavigationStack {
            Form {
                // 3.0.0 Alpha 11.6: hueco discontinuo con el círculo de foto en acento encima, como en
                // «Nueva lista» de la referencia. Sin «Descripción» ni «Estilo de portada»: no existen
                // en el modelo de listas de MusiX y no se fingen.
                HStack { Spacer()
                    ZStack {
                        if let image = data.flatMap({ ArtworkImage.load(data: $0) }) ?? playlist.flatMap({ library.playlistThumbnail(for: $0.id) }) {
                            CoverView(image: image, size: 180, accent: accent)
                        } else if let playlist, let url = library.playlistOnlineArtworkURL(for: playlist.id) {
                            // 0.6.2: el editor también muestra el respaldo online de la lista.
                            AsyncImage(url: url) { phase in
                                if let loaded = phase.image { loaded.resizable().scaledToFill() }
                                else { Color(white: 0.10) }
                            }.frame(width: 180, height: 180).clipped().clipShape(RoundedRectangle(cornerRadius: 16))
                        } else {
                            RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.10))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(style: StrokeStyle(lineWidth: 1.5, dash: [6])).foregroundStyle(.secondary))
                                .frame(width: 180, height: 180)
                        }
                        PhotosPicker(selection: $photo, matching: .images) {
                            Image(systemName: "photo").font(.title3).foregroundStyle(Color.black)
                                .frame(width: 48, height: 48).background(accent, in: Circle())
                        }.accessibilityLabel(L("Elegir imagen de playlist"))
                    }
                    Spacer() }
                TextField(L("Título de lista"), text: $name)
                Text("Las canciones se añaden desde su menú. Editar esta lista conserva sus canciones.").font(.caption).foregroundStyle(.secondary)
                if loading { ProgressView("Cargando imagen…") }
            }.scrollContentBackground(.hidden).background(night)
                .navigationTitle(playlist == nil ? L("Nueva playlist") : L("Editar playlist"))
                .toolbar {
                    // 3.0.0 Alpha 11.4: X para cerrar y ✓ para guardar, como en la captura de «Nueva lista».
                    ToolbarItem(placement: .cancellationAction) { Button { closeEditor() } label: { Image(systemName: "xmark") }.accessibilityLabel("Cancelar") }
                    ToolbarItem(placement: .confirmationAction) { Button {
                        if library.savePlaylist(id: playlist?.id, name: name, imageData: data) { closeEditor() }
                        else { failure = library.errorMessage; library.errorMessage = nil }
                    } label: { Image(systemName: "checkmark") }.accessibilityLabel("Guardar")
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loading) }
                }
        }.tint(accent).accentColor(accent).preferredColorScheme(.dark)
            .onAppear { name = playlist?.name ?? "" }
            .task(id: photo) {
                guard let photo else { return }; loading = true; defer { loading = false }
                do { data = try await photo.loadTransferable(type: Data.self); if data == nil { failure = "No se pudo cargar la imagen." } }
                catch { failure = error.localizedDescription }
            }
            .alert("No se pudo guardar", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) { Button("Vale") { failure = nil } } message: { Text(failure ?? "") }
    }
}
#if os(iOS)
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView(); view.tintColor = .lightGray; view.activeTintColor = .white
        view.prioritizesVideoDevices = false; return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#else
struct RoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView(); view.isRoutePickerButtonBordered = false; return view
    }
    func updateNSView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

struct PlayerProgress: View {
    /// b209 (BUILD 11): Ajustes > Reproducción > Tiempo restante; tocar el tiempo de la derecha también lo cambia.
    @AppStorage("remainingTime") private var remainingTime = true
    @ObservedObject var clock: PlaybackClock
    let accent: Color
    var playing = true
    /// Falso cuando el reproductor esta cerrado (panel aparcado): sin ticks invisibles.
    var visible = true
    /// 3.4.7: dibujo de píxeles de la barra, solo con la sesión Yax activa; el Slider y su lógica son los mismos.
    var pixel = false
    let seek: (Double) -> Void
    @State private var scrub = 0.0
    @State private var editing = false
    @State private var shown = 0.0
    @Environment(\.scenePhase) private var scenePhase
    // Fix 4: la linea se mueve de forma continua con el MISMO diseño. Antes se redibujaba 10 veces por segundo y
    // se veia entrecortada. Ahora el valor visible se retargeta 2 veces por segundo con una animacion lineal de
    // medio segundo: el movimiento entre medias lo dibuja el sistema (60/120 fps reales, sin apenas CPU) y la
    // vista solo se reevalua 2 veces por segundo. En pausa no hay ticks, como antes.
    private let step = 0.5
    var body: some View {
        TimelineView(.animation(minimumInterval: step, paused: (!playing && !editing) || !visible)) { context in
            let now = clock.live(at: context.date, playing: playing)
            VStack(spacing: 4) {
                // Corrección 2: mientras arrastras la línea, el gesto de "tirar del panel para cerrarlo" queda bloqueado.
                // Antes, si el dedo se iba un poco hacia abajo, el panel se comía el arrastre y la línea no llegaba
                // adonde la llevabas (parecía que no buscaba al soltar). La canción sigue saltando una sola vez, al soltar.
                if pixel {
                    YaxPixelSlider(fraction: (editing ? scrub : shown) / max(0.01, clock.duration),
                                   label: "Posición de reproducción", valueText: time(editing ? scrub : now),
                                   began: {
                        PanelDrag.blocked = true
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { scrub = clock.live(at: Date(), playing: playing) }
                        editing = true
                    }, changed: { fraction in
                        scrub = fraction * max(0.01, clock.duration); editing = true
                    }, ended: { fraction in
                        scrub = fraction * max(0.01, clock.duration)
                        PanelDrag.blocked = false
                        editing = false
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { shown = scrub }
                        seek(scrub)
                    }, adjust: { direction in
                        let current = clock.live(at: Date(), playing: playing)
                        let target = direction == .increment ? current + 10 : current - 10
                        seek(min(max(0, target), max(0.01, clock.duration)))
                    })
                } else {
                #if os(iOS)
                // 4.0.0 beta 4 rehecho (punto 14): línea fina estilo Apple en iPhone/iPad. La lógica
                // de arrastre es la misma de antes: bloquea el gesto de cierre del panel, la canción
                // salta una sola vez al soltar.
                ThickLine(fraction: (editing ? scrub : shown) / max(0.01, clock.duration), active: editing,
                    onBegin: {
                        PanelDrag.blocked = true
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { scrub = clock.live(at: Date(), playing: playing) }
                        editing = true
                    }, onChange: { fraction in
                        scrub = fraction * max(0.01, clock.duration); editing = true
                    }, onEnd: { fraction in
                        scrub = fraction * max(0.01, clock.duration)
                        PanelDrag.blocked = false
                        editing = false
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { shown = scrub }
                        seek(scrub)
                    }).frame(height: 24)
                #else
                Slider(value: Binding(get: { editing ? scrub : shown }, set: { scrub = $0; editing = true }),
                       in: 0...max(0.01, clock.duration), onEditingChanged: { active in
                    PanelDrag.blocked = active
                    if active {
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { scrub = clock.live(at: Date(), playing: playing) }
                        editing = true
                    } else {
                        editing = false
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { shown = scrub }
                        seek(scrub)
                    }
                }).tint(accent).accessibilityLabel(L("Posición de reproducción"))
                #endif
                }
                // 3.0.18: while the thumb is being dragged the times follow the thumb (they used to keep showing the playing position).
                let shownNow = editing ? scrub : now
                // b207: los números del tiempo ruedan suaves al cambiar de segundo (contentTransition
                // de iOS 17), en vez de saltar de golpe. Solo anima cuando cambia el número entero.
                HStack {
                    Text(time(shownNow)).contentTransition(.numericText())
                    Spacer()
                    Text(remainingTime ? "-" + time(max(0, clock.duration - shownNow)) : time(clock.duration)).contentTransition(.numericText())
                        .contentShape(Rectangle()).onTapGesture { remainingTime.toggle() }
                }
                    .font(.caption.monospacedDigit()).foregroundStyle(editing ? Color.primary : Color.secondary)
                    .animation(.easeInOut(duration: 0.25), value: Int(shownNow))
            }
            .onAppear { snap(to: now) }
            .onChange(of: context.date) { _, _ in retarget(from: now) }
            .onChange(of: playing) { _, isPlaying in if !isPlaying { snap(to: clock.live(at: Date(), playing: false)) } }
            // 3.0.18: if the app leaves the foreground mid-drag, end the drag state WITHOUT seeking (nothing was applied to the audio) and unlock the panel gesture.
            .onChange(of: scenePhase) { _, phase in
                if phase != .active, editing { editing = false; PanelDrag.blocked = false; snap(to: clock.live(at: Date(), playing: playing)) }
            }
        }
    }
    /// Points the visible value at where the song will be in half a second; the system interpolates the drawing.
    private func retarget(from now: Double) {
        guard !editing else { return }
        guard playing else { snap(to: now); return }
        let limit = clock.duration > 0 ? clock.duration : now + step
        withAnimation(.linear(duration: step)) { shown = min(limit, now + step) }
    }
    private func snap(to value: Double) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { shown = value }
    }
    private func time(_ v: Double) -> String { let s = Int(max(0, v.isFinite ? v : 0)); return String(format: "%d:%02d", s / 60, s % 60) }
}



/// 2.6.5: set by the player while the queue list is open, so scrolling it never drags the player down.
enum PanelDrag { static var blocked = false }

// Full-screen panel, not a system sheet/card. Its transition starts at the measured mini frame.
private final class PlayerPresentationState: ObservableObject {
    @Published var isOpen = false
    @Published var closeRequested = false
    @Published var detent: PresentationDetent = .large
}
private struct PlayerPresentation: ViewModifier {
    @ObservedObject var state: PlayerPresentationState
    let library: MusicLibrary
    let accent: Color
    let reduceMotion: Bool
    let playerNS: Namespace.ID
    let goArtist: (String) -> Void
    let goAlbum: (Song) -> Void
    let delete: (Song) -> Void
    @ViewBuilder func body(content: Content) -> some View {
        #if os(macOS)
        // Mac: el reproductor es una hoja de ventana (Esc la cierra), con tamano de ventana de escritorio.
        content.sheet(isPresented: $state.isOpen) {
            player
                .frame(minWidth: 520, idealWidth: 600, maxWidth: 760, minHeight: 700, idealHeight: 780)
                .background(Color(white: 0.13))
                .preferredColorScheme(.dark)
                .onChange(of: state.closeRequested) { _, close in if close { state.isOpen = false } }
                .onDisappear { state.closeRequested = false; PanelDrag.blocked = false }
        }
        #else
        if #available(iOS 18.0, *) {
            content.fullScreenCover(isPresented: $state.isOpen) {
                historicalZoomCover
            }
        } else {
            legacyPanel(content: content)
        }
        #endif
    }
    static var windowSafeTop: CGFloat {
        platformSafeTop()
    }
    #if os(iOS)
    @available(iOS 18.0, *)
    private var historicalZoomCover: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                player
                    .frame(width: IOSOnMac.active ? min(geometry.size.width, 760) : geometry.size.width, height: geometry.size.height)
                // 3.2 beta 2: the handle sits below the notch / status bar (it used to be drawn under it).
                Capsule().fill(Color.secondary).frame(width: 38, height: 5)
                    .padding(.top, 12 + Self.windowSafeTop)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background(Color(white: 0.13).ignoresSafeArea())
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .navigationTransition(.zoom(sourceID: "nowPlaying", in: playerNS))
        .onChange(of: state.closeRequested) { _, close in
            if close { state.isOpen = false }
        }
        .accessibilityAction(.escape) { state.isOpen = false }
        .onDisappear { state.closeRequested = false; PanelDrag.blocked = false }
        .onAppear { Diagnostics.log("PLAYER zoom historico aparece") }
    }
    #endif
    private func legacyPanel(content: Content) -> some View {
        content.overlay {
            GeometryReader { geometry in
                if state.isOpen {
                    BottomSlidePanel(closeRequested: $state.closeRequested, close: {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) { state.isOpen = false }
                    }) {
                        player
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .transition(reduceMotion ? .identity : .move(edge: .bottom))
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(state.isOpen)
            .accessibilityHidden(!state.isOpen)
        }
    }
    private var player: some View {
        PlayerHost(state: state, library: library, accent: accent, goArtist: goArtist, goAlbum: goAlbum, delete: delete)
    }
}

/// 3.2 beta 2: one player panel for everything. A live radio shows the radio layout inside the same panel; otherwise the song player.
private struct PlayerHost: View {
    @ObservedObject var state: PlayerPresentationState
    let library: MusicLibrary
    let accent: Color
    let goArtist: (String) -> Void
    let goAlbum: (Song) -> Void
    let delete: (Song) -> Void
    @ObservedObject private var radio = RadioPlayer.shared
    var body: some View {
        // 3.2 beta 4: UN solo reproductor. La radio es un modo de PlayerView (misma presentacion y
        // transicion), ya no una pantalla aparte que lo sustituia entero.
        PlayerView(library: library, visible: state.isOpen, accent: accent, detent: $state.detent, goArtist: goArtist, goAlbum: goAlbum, delete: delete)
        // Radio switched off from its own panel: the panel closes instead of turning into an empty song player.
        .onChange(of: radio.station) { old, new in if old != nil && new == nil && library.currentSong == nil { state.closeRequested = true } }
    }
}

private struct BottomSlidePanel<PanelContent: View>: View {
    @Binding var closeRequested: Bool
    let close: () -> Void
    @ViewBuilder let content: () -> PanelContent
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @State private var panelOffset: CGFloat = 0
    @State private var closing = false
    @State private var ready = false
    @State private var middleDrag = false
    @State private var crossedHaptic = false
    /// Altura real de la barra de estado (el panel se extiende por debajo de ella).
    private var panelSafeTop: CGFloat {
        platformSafeTop()
    }
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                content().frame(maxWidth: .infinity, maxHeight: .infinity) // el hueco del asa va dentro del reproductor (Beta 1)
                    // 2.6.5: the player can also be pulled down from the upper half (cover and title), not only from the top handle.
                    .simultaneousGesture(DragGesture(minimumDistance: 16, coordinateSpace: .named("slide-panel"))
                        .onChanged { value in
                            guard ready, !closing, !PanelDrag.blocked else { return }
                            if !middleDrag {
                                let vertical = value.translation.height > 0 && value.translation.height > abs(value.translation.width) * 1.6
                                guard vertical, value.startLocation.y < geometry.size.height * 0.52 else { return }
                                middleDrag = true
                            }
                            var transaction = Transaction(); transaction.disablesAnimations = true
                            withTransaction(transaction) { panelOffset = max(0, value.translation.height) }
                            if panelOffset > 100 && !crossedHaptic { crossedHaptic = true; Haptics.soft() }
                            if panelOffset <= 100 { crossedHaptic = false }
                        }
                        .onEnded { value in
                            defer { middleDrag = false; crossedHaptic = false }
                            guard middleDrag, ready, !closing else { return }
                            if value.translation.height > 100 || value.predictedEndTranslation.height > 240 {
                                Haptics.tap()
                                slideClosed(height: geometry.size.height)
                            } else {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.95)) { panelOffset = 0 }
                            }
                        })
                ZStack {
                    Color.clear
                    Capsule().fill(Color.secondary).frame(width: 38, height: 5)
                }
                .frame(height: 44).padding(.top, panelSafeTop) // debajo del reloj: el panel cubre toda la pantalla
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("slide-panel"))
                    .onChanged { value in
                        guard ready, !closing else { return }
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { panelOffset = max(0, value.translation.height) }
                    }
                    .onEnded { value in
                        guard ready, !closing else { return }
                        if value.translation.height > 100 || value.predictedEndTranslation.height > 220 {
                            slideClosed(height: geometry.size.height)
                        } else {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.95)) { panelOffset = 0 }
                        }
                    })
                .accessibilityLabel(L("Arrastra hacia abajo para cerrar"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { slideClosed(height: geometry.size.height) }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(Color(white: 0.11)) // base opaca = extremo bajo del degradado, sin franjas negras
            // 3.0.0 Beta 1: pestaña con esquinas REDONDEADAS (petición expresa suya; la app de
            // referencia también muestra la tarjeta redondeada al subir).
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
            .offset(y: panelOffset)
            .allowsHitTesting(!closing)
            .onAppear { ready = true }
            .onChange(of: closeRequested) { _, requested in
                if requested { slideClosed(height: geometry.size.height) }
            }
            .accessibilityAction(.escape) { slideClosed(height: geometry.size.height) }
        }.coordinateSpace(name: "slide-panel")
    }
    private func slideClosed(height: CGFloat) {
        guard !closing else { return }
        closing = true
        // One offset, starting at the exact drag position. Remove only offscreen.
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.38), completionCriteria: .removed) {
            panelOffset = max(height, panelOffset)
        } completion: {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { close() }
        }
    }
}

struct AppearRise: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reducedSystem
    @Environment(\.appReduceMotion) private var reducedApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduced: Bool { reducedSystem || reducedApp }
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown || reduced ? 1 : 0)
            .offset(y: shown || reduced ? 0 : 12)
            .scaleEffect(shown || reduced ? 1 : 0.97)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8).delay(Double(min(index, 8)) * 0.015)) { shown = true }
            }
    }
}
struct TabRise: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reducedSystem
    @Environment(\.appReduceMotion) private var reducedApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduced: Bool { reducedSystem || reducedApp }
    @State private var risen = true
    func body(content: Content) -> some View {
        content
            .opacity(risen ? 1 : 0.4)
            .offset(y: risen ? 0 : 10)
            .onAppear {
                guard !reduced else { return }
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { risen = false }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 16_000_000)
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.88)) { risen = true }
                }
            }
    }
}
struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reducedSystem
    @Environment(\.appReduceMotion) private var reducedApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduced: Bool { reducedSystem || reducedApp }
    @State private var phase: CGFloat = -0.7
    func body(content: Content) -> some View {
        content.overlay {
            if !reduced {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.6)
                        .offset(x: geo.size.width * phase)
                }
            }
        }
        .clipped()
        .onAppear {
            guard !reduced else { return }
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1.1 }
        }
    }
}
extension View {
    func appearRise(_ index: Int = 0) -> some View { modifier(AppearRise(index: index)) }
    func shimmer() -> some View { modifier(Shimmer()) }
}
struct SkeletonRow: View {
    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)).frame(width: 52, height: 52).shimmer()
            VStack(alignment: .leading, spacing: 9) {
                Capsule().fill(Color.white.opacity(0.08)).frame(height: 12).shimmer()
                Capsule().fill(Color.white.opacity(0.08)).frame(width: 110, height: 10).shimmer()
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4).accessibilityHidden(true)
    }
}


// MARK: - 2.6.0 additions

/// First letter of a name for the A-Z index. Accents fold to their letter; numbers and symbols go under "#".
enum AlphaKey {
    static let all: [String] = (65...90).compactMap { UnicodeScalar($0).map { String(Character($0)) } }
    static func letter(_ text: String) -> String {
        guard let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "#" }
        let upper = String(first).uppercased()
        if let value = upper.unicodeScalars.first?.value, upper.unicodeScalars.count == 1, (65...90).contains(value) { return upper }
        let folded = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es_ES")).uppercased()
        if let value = folded.unicodeScalars.first?.value, (65...90).contains(value), let scalar = UnicodeScalar(value) { return String(Character(scalar)) }
        return "#"
    }
}

/// The fixed A-Z strip next to a list. It never scrolls: touch or drag on it to jump. Letters with no item are dimmed.
struct AlphaIndex: View {
    let descending: Bool
    let available: Set<String>
    let accent: Color
    var height: CGFloat = 400
    let onPick: (String) -> Void
    // Fix 5: dos estados distintos. "pickedInTouch" solo evita repetir la misma letra DURANTE un
    // arrastre (onChanged se dispara muchas veces por segundo) y se limpia al levantar el dedo;
    // "lit" solo controla el brillo. Antes un solo estado hacia las dos cosas y un segundo toque
    // sobre la misma letra se tragaba el salto.
    @State private var pickedInTouch = ""
    @State private var lit = ""
    private var letters: [String] { descending ? Array(AlphaKey.all.reversed()) + ["#"] : ["#"] + AlphaKey.all }
    var body: some View {
        let list = letters
        // 2.6.8: sized from the space the list really has (never from the whole screen), so it fits and stays clear of the bars.
        let step = max(9, min(18, (height - 8) / CGFloat(list.count)))
        let font = max(8, min(12, step * 0.72))
        VStack(spacing: 0) {
            ForEach(list, id: \.self) { letter in
                Text(letter).font(.system(size: font, weight: .bold, design: .rounded))
                    .foregroundStyle(!available.contains(letter) ? Color.secondary.opacity(0.35) : (letter == lit ? Color.black : accent))
                    .frame(width: 24, height: step)
                    .background(letter == lit ? accent : Color.clear, in: Circle())
            }
        }
        .padding(.vertical, 4)
        // 3.0.0 Alpha 11.6: letras sueltas en acento, sin cápsula, como la barra A-Z de la referencia.
        .contentShape(Rectangle())
        // 2.8.0: highPriorityGesture — con un gesto normal el scroll de la lista se comía el arrastre y la barra no iba.
        .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value in
            let index = min(list.count - 1, max(0, Int((value.location.y - 4) / step)))
            pick(list, index)
        }.onEnded { _ in
            // Al levantar el dedo cualquier letra vuelve a estar disponible: un segundo toque salta siempre.
            pickedInTouch = ""
            // Keep the touched letter lit briefly so the jump is visible, then clear it.
            let picked = lit
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if lit == picked { lit = "" } }
        })
        .accessibilityHidden(true)
    }
    private func pick(_ list: [String], _ index: Int) {
        var target: String?
        if available.contains(list[index]) { target = list[index] }
        else { target = list[index...].first(where: { available.contains($0) }) ?? list[..<index].reversed().first(where: { available.contains($0) }) }
        guard let target, target != pickedInTouch else { return }
        pickedInTouch = target; lit = target; Haptics.select(); onPick(target)
    }
}
/// 2.8.0: the letter table is cached and rebuilt only when the list really changes
/// (before, it was rebuilt on every redraw of the screen).
final class AlphaTableCache {
    var key = ""
    /// 3.0.0 Alpha 11.4: headersBefore = cuántas cabeceras de letra preceden a esa fila en la lista
    /// (para que el salto del índice A-Z siga cayendo en la fila correcta con cabeceras insertadas).
    var table: [String: (id: AnyHashable, index: Int, headersBefore: Int)] = [:]
}
/// Fix 6 (A-Z, la causa real): los saltos ya no dependen de las APIs de scroll de SwiftUI,
/// porque con una List NINGUNA es fiable en iOS recientes: Apple confirma que
/// scrollPosition(_:anchor:) no funciona con List, y ScrollViewReader/scrollTo con List quedo
/// roto para muchos al compilar con Xcode 16+ (foros de Apple, sep/oct-2024). Por eso en los
/// fixes 2-5 tocar una letra no hacia ABSOLUTAMENTE nada: las cuatro correcciones usaban esas
/// dos APIs. Esta sonda va como primera fila de la lista (1 pt, invisible), sube por la
/// jerarquia de vistas hasta el UICollectionView REAL que dibuja la List (desde iOS 16 toda
/// List es un UICollectionView) y el salto usa scrollToItem(at:) de UIKit, la misma llamada
/// con la que funcionan los indices A-Z nativos desde siempre. Todo va acotado con
/// numberOfItems: en el peor caso no salta, pero nunca crashea.
#if os(iOS)
final class ListJumpController {
    weak var collectionView: UICollectionView?
    weak var fallbackScrollView: UIScrollView?
    weak var tableView: UITableView?
    var itemCount = 0
    func jump(row: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let table = self.tableView, table.window != nil, table.numberOfSections > 0 {
                let count = table.numberOfRows(inSection: 0)
                guard count > 0 else { return }
                table.scrollToRow(at: IndexPath(row: max(0, min(row, count - 1)), section: 0), at: .top, animated: false)
            } else if let list = self.collectionView, list.window != nil, list.numberOfSections > 0 {
                let count = list.numberOfItems(inSection: 0)
                guard count > 0 else { return }
                list.scrollToItem(at: IndexPath(item: max(0, min(row, count - 1)), section: 0), at: .top, animated: false)
            } else if let scroll = self.fallbackScrollView, scroll.window != nil, self.itemCount > 1 {
                // Respaldo sin UICollectionView: salto proporcional por posicion del objetivo.
                let usable = max(1, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom)
                let fraction = CGFloat(max(0, min(row, self.itemCount - 1))) / CGFloat(self.itemCount - 1)
                scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top + usable * fraction), animated: false)
            }
        }
    }
}

/// Fila sonda invisible de 1 pt: va la primera en cada lista con barra A-Z y encuentra el
/// scroll view real que la contiene. Sin borde, sin fondo y sin toques: no se ve ni se nota.
struct ListJumpProbe: UIViewRepresentable {
    let jumper: ListJumpController
    func makeUIView(context: Context) -> ListJumpProbeView {
        let view = ListJumpProbeView()
        view.jumper = jumper
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: ListJumpProbeView, context: Context) {
        view.jumper = jumper
        view.resolve()
    }
}
final class ListJumpProbeView: UIView {
    weak var jumper: ListJumpController?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { resolve() }
    }
    func resolve() {
        var node = superview
        var scroll: UIScrollView?
        while let current = node {
            if let list = current as? UICollectionView {
                jumper?.collectionView = list
                return
            }
            if scroll == nil, let found = current as? UIScrollView { scroll = found }
            node = current.superview
        }
        if let scroll { jumper?.fallbackScrollView = scroll }
    }
}
#else
/// Mac: la List de SwiftUI es una NSTableView dentro de un NSScrollView. La sonda la localiza y el
/// salto mueve el scroll a la fila pedida (acotado: en el peor caso no salta, nunca falla).
final class ListJumpController {
    weak var tableView: NSTableView?
    weak var scrollView: NSScrollView?
    var itemCount = 0
    func jump(row: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let table = self.tableView, table.window != nil else { return }
            let count = table.numberOfRows
            guard count > 0 else { return }
            let target = max(0, min(row, count - 1))
            let rect = table.rect(ofRow: target)
            if let scroll = self.scrollView ?? table.enclosingScrollView {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: rect.origin.y - scroll.contentInsets.top))
                scroll.reflectScrolledClipView(scroll.contentView)
            } else {
                table.scrollRowToVisible(target)
            }
        }
    }
}
struct ListJumpProbe: NSViewRepresentable {
    let jumper: ListJumpController
    func makeNSView(context: Context) -> ListJumpProbeView {
        let view = ListJumpProbeView(); view.jumper = jumper; return view
    }
    func updateNSView(_ view: ListJumpProbeView, context: Context) { view.jumper = jumper; view.resolve() }
}
final class ListJumpProbeView: NSView {
    weak var jumper: ListJumpController?
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { resolve() } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func resolve() {
        var node = superview
        while let current = node {
            if let scroll = current as? NSScrollView, let table = scroll.documentView as? NSTableView {
                jumper?.tableView = table; jumper?.scrollView = scroll; return
            }
            node = current.superview
        }
    }
}
#endif

/// Wraps a list: when it is sorted A-Z or Z-A, a fixed letter index appears on the right and scrolls the list.
/// prefixRows: cuantas filas hay en la List ANTES de la primera fila de datos (sonda incluida),
/// para traducir el indice del item al numero de fila real del UICollectionView.
struct AlphaScroller<Content: View>: View {
    let sortRaw: String
    let items: [(id: AnyHashable, name: String)]
    /// 3.0.0 Alpha 11.4: true si la lista muestra cabeceras de letra entre las filas (afecta al salto).
    var headersInList = false
    let accent: Color
    let jumper: ListJumpController
    let prefixRows: () -> Int
    @ViewBuilder let content: () -> Content
    @State private var cache = AlphaTableCache()
    var body: some View {
        let sort = LibrarySort(rawValue: sortRaw)
        let on = (sort == .az || sort == .za) && !items.isEmpty
        let table = letterTable()
        // Fix 7: aquí no puede haber una asignación suelta (un statement dentro del
        // ViewBuilder da "Type '()' cannot conform to 'View'"). itemCount solo se usa
        // dentro de jump(), así que se actualiza en el propio toque, justo antes de saltar.
        ScrollViewReader { proxy in
            HStack(spacing: 0) {
                content()
                if on {
                    GeometryReader { geometry in
                        AlphaIndex(descending: sort == .za, available: Set(table.keys), accent: accent,
                                   height: max(160, geometry.size.height - 150)) { letter in
                            if let hit = table[letter] {
                                jumper.itemCount = items.count + prefixRows() + (headersInList ? table.count : 0)
                                // Salto principal: la fila REAL del UICollectionView (sonda + cabeceras + posicion).
                                jumper.jump(row: prefixRows() + hit.index + (headersInList ? hit.headersBefore : 0))
                                // Respaldo SwiftUI: donde funciona apunta a la misma fila; donde esta roto es un no-op inofensivo.
                                proxy.scrollTo(hit.id, anchor: .top)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    }
                    .frame(width: 28)
                    .padding(.trailing, 4)
                }
            }
        }
    }
    private func letterTable() -> [String: (id: AnyHashable, index: Int, headersBefore: Int)] {
        let t0 = ProcessInfo.processInfo.systemUptime
        defer { Diagnostics.eval("az", ms: (ProcessInfo.processInfo.systemUptime - t0) * 1000) }
        var hash = items.count &* 31 &+ sortRaw.hashValue
        for item in items { hash = hash &* 31 &+ item.id.hashValue }
        let key = String(hash)
        if cache.key == key { return cache.table }
        var table: [String: (id: AnyHashable, index: Int, headersBefore: Int)] = [:]
        for (index, item) in items.enumerated() { let letter = AlphaKey.letter(item.name); if table[letter] == nil { table[letter] = (item.id, index, table.count) } }
        cache.key = key; cache.table = table
        return table
    }
}

/// Full-height artwork: sharp upper half, increasingly blurred lower half to the bottom.
/// Neither layer ends at the title. Both fill the complete player rectangle.
/// b199 (BUILD 9, punto 3): la línea que suena de la letra, sobre la carátula a pantalla completa.
/// Anterior y siguiente más tenues, como en el karaoke de la referencia. Solo con letras con
/// tiempos (LRC o detectadas con la IA); sin tiempos no sale nada y la carátula se ve como antes.
private struct FullCoverLyrics: View {
    @ObservedObject var library: MusicLibrary
    let song: Song?
    @ObservedObject private var store = LyricsStore.shared
    @State private var lines: [LyricLine] = []
    @State private var linesKey = ""
    private func refreshLines() {
        let key = (song?.id.uuidString ?? "-") + "#\(store.lyricsRevision)"
        guard key != linesKey else { return }
        linesKey = key
        guard let song, let saved = store.cached(song) else { lines = []; return }
        let parsed = LRCParser.lines(saved.text)
        lines = parsed.isEmpty ? [] : parsed
    }
    var body: some View {
        let now = library.elapsed
        let current = lines.lastIndex(where: { $0.time <= now + 0.15 })
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            if let current {
                if current > 0, !lines[current - 1].text.isEmpty {
                    Text(lines[current - 1].text).font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
                }
                Text(lines[current].text)
                    .font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                    .lineLimit(3).minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.55), radius: 8, y: 2)
                    .id(lines[current].id).transition(.opacity.combined(with: .move(edge: .bottom)))
                if current + 1 < lines.count, !lines[current + 1].text.isEmpty {
                    Text(lines[current + 1].text).font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        .animation(.easeInOut(duration: 0.25), value: current)
        .onAppear { refreshLines() }
        .onChange(of: song?.id) { _, _ in refreshLines() }
        .onChange(of: store.lyricsRevision) { _, _ in refreshLines() }
    }
}
/// b201 (BUILD 9, punto 4 rehecho): modo coche según su captura (reproductor apaisado estilo
/// Apple Music): la carátula tiñe el fondo (modo ambiente, la «imagen» que pidió), carátula grande
/// a la izquierda y a la derecha título y artista, estrella y «...», línea de progreso con tiempos,
/// anterior/play/siguiente gigantes, barra de volumen y la fila letra/AirPlay/cola/aleatorio.
/// Al entrar pide el giro a horizontal y al salir lo devuelve a vertical (iOS 16+; el Info.plist ya
/// admite las dos horizontales). Solo canciones: la radio conserva su propio panel.
struct CarModeView: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var mix = MixVisual.shared
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var shareItems: ShareItems?
    @State private var phoneTilt = false
    @State private var prevTick = 0
    @State private var nextTick = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    private var shownSong: Song? {
        let id = mix.shownID(current: library.currentID)
        return id.flatMap { library.song(withID: $0) } ?? library.currentSong
    }
    /// HIPÓTESIS (sin probar en dispositivo): el giro usa requestGeometryUpdate (iOS 16+). Si el
    /// sistema no gira en algún iPhone, la pantalla igualmente se ve bien en vertical.
    private func lockOrientation(_ landscape: Bool) {
        #if os(iOS)
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscape : .portrait))
        #endif
    }
    /// Misma tarjeta de compartir del menú «...» del reproductor (render instantáneo, lección b186).
    @MainActor private func shareCard() {
        let title: String
        let artist: String
        var art: UIImage? = nil
        if library.online.isActive, let track = library.online.track {
            title = track.title; artist = track.artist; art = library.online.cover
        } else if let song = library.currentSong {
            title = song.displayTitle; artist = song.displayArtist; art = library.artwork[song.id]
        } else { return }
        Haptics.success()
        let renderer = ImageRenderer(content: NowPlayingShareCard(title: title, artist: artist, artwork: art, accent: accent).frame(width: 540, height: 960))
        renderer.scale = 2
        #if os(iOS)
        if let image = renderer.uiImage { shareItems = ShareItems(items: [image]) }
        #else
        if let image = renderer.nsImage { shareItems = ShareItems(items: [image]) }
        #endif
    }
    private var queueSheet: some View {
        NavigationStack {
            List {
                if library.queuedSongs.isEmpty { Text(L("La cola está vacía")).foregroundStyle(.secondary) }
                ForEach(library.queuedSongs) { song in
                    Button { Haptics.tap(); library.requestPlay(song); showQueue = false } label: {
                        HStack(spacing: 12) {
                            OnlineCover(url: song.onlineTrack?.artworkURL, image: library.artwork[song.id], size: 48, accent: accent, fallbackURL: song.onlineTrack?.ytThumbFallback)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .navigationTitle(L("Cola"))
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L("Cerrar")) { showQueue = false } } }
        }
        .presentationDetents([.medium, .large])
    }
    var body: some View {
        GeometryReader { geo in
            let side = max(170, min(geo.size.height - 190, geo.size.width * 0.34))
            ZStack {
                PlayerBackdrop(library: library, dim: 0.5).ignoresSafeArea()
                if geo.size.height > geo.size.width {
                    // b203: pantalla «gira el teléfono» cuando el modo coche está en vertical
                    // (pedido expreso: si el sistema no gira solo, la app misma lo pide).
                    VStack(spacing: 20) {
                        Spacer(minLength: 0)
                        Image(systemName: "iphone")
                            .font(.system(size: 92)).foregroundStyle(.white)
                            .rotationEffect(.degrees(phoneTilt ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: phoneTilt)
                            .padding(.bottom, 8)
                        Text("Gira el teléfono").font(.system(size: 34, weight: .black)).foregroundStyle(.white)
                        Text("El modo coche se ve en horizontal").font(.title3).foregroundStyle(.white.opacity(0.75))
                        Spacer(minLength: 0)
                        Button { Haptics.tap(); dismiss() } label: {
                            Text("Salir del modo coche").font(.headline).foregroundStyle(.white)
                                .padding(.horizontal, 22).padding(.vertical, 12)
                                .background(Color.white.opacity(0.18), in: Capsule())
                        }.buttonStyle(.plain)
                        .padding(.bottom, 40)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { phoneTilt = true }
                } else {
                VStack(spacing: 0) {
                    Capsule().fill(Color.white.opacity(0.35)).frame(width: 140, height: 5).padding(.top, 8)
                    HStack(alignment: .center, spacing: 28) {
                        CoverView(image: shownSong.flatMap { library.artwork[$0.id] }, size: side, accent: accent)
                            .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(shownSong?.displayTitle ?? "Musyx").font(.system(size: 32, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                                        ExplicitBadge(known: shownSong?.isExplicit)
                                    }
                                    Text(shownSong?.displayArtist ?? "").font(.system(size: 22)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                if let song = shownSong {
                                    Button { Haptics.select(); library.toggleFavoriteAny(song) } label: {
                                        Image(systemName: library.isFav(song) ? "star.fill" : "star").font(.title2)
                                            .symbolEffect(.bounce, value: library.isFav(song))
                                            .foregroundStyle(library.isFav(song) ? accent : Color.white)
                                            .frame(width: 52, height: 52).contentShape(Rectangle())
                                    }.accessibilityLabel(library.isFav(song) ? L("Quitar favorito") : L("Favorito"))
                                }
                                Menu {
                                    Button { Haptics.select(); shareCard() } label: { Label("Compartir lo que suena", systemImage: "square.and.arrow.up") }
                                    Button { Haptics.tap(); dismiss() } label: { Label("Salir del modo coche", systemImage: "car") }
                                } label: {
                                    Image(systemName: "ellipsis").font(.title2).foregroundStyle(.white)
                                        .frame(width: 52, height: 52).contentShape(Rectangle())
                                }.accessibilityLabel(L("Opciones de la canción"))
                            }
                            PlayerProgress(clock: library.clock, accent: accent, playing: library.isPlaying, seek: { library.seek(to: $0) }).id(library.currentID)
                            HStack(spacing: 0) {
                                Button { Haptics.tap(); prevTick += 1; library.previous() } label: {
                                    Image(systemName: "backward.end.fill").font(.system(size: 44)).foregroundStyle(.white)
                                        .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : prevTick)
                                        .frame(maxWidth: .infinity, minHeight: 96).contentShape(Rectangle())
                                }.buttonStyle(PlayPressStyle()).accessibilityLabel(L("Anterior"))
                                Button { Haptics.tap(); library.togglePlayback() } label: {
                                    Image(systemName: library.playbackRequested ? "pause.fill" : "play.fill").playMorph(library.playbackRequested)
                                        .font(.system(size: 76, weight: .semibold)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity, minHeight: 96).contentShape(Rectangle())
                                }.buttonStyle(PlayPressStyle()).accessibilityLabel(library.playbackRequested ? L("Pausar") : L("Reproducir"))
                                Button { Haptics.tap(); nextTick += 1; library.next() } label: {
                                    Image(systemName: "forward.end.fill").font(.system(size: 44)).foregroundStyle(.white)
                                        .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : nextTick)
                                        .frame(maxWidth: .infinity, minHeight: 96).contentShape(Rectangle())
                                }.buttonStyle(PlayPressStyle()).accessibilityLabel(L("Siguiente"))
                            }
                            HStack(spacing: 12) {
                                Image(systemName: "speaker.fill").font(.subheadline).foregroundStyle(.secondary)
                                #if os(iOS)
                                ThickVolumeBar().frame(height: 28)
                                #else
                                PlayerVolumeSlider(library: library)
                                #endif
                                Image(systemName: "speaker.wave.3.fill").font(.subheadline).foregroundStyle(.secondary)
                            }
                            HStack(spacing: 0) {
                                Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { showLyrics.toggle() } } label: {
                                    Image(systemName: "quote.bubble").font(.title3).foregroundStyle(.white)
                                        .frame(width: 52, height: 52)
                                        .background(showLyrics ? Color(white: 0.22) : Color.clear, in: Circle())
                                        .contentShape(Rectangle())
                                }.accessibilityLabel("Letra")
                                Spacer(minLength: 0)
                                VStack(spacing: 2) {
                                    RoutePicker().frame(width: 28, height: 28)
                                    Text(library.outputRoute).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }.accessibilityLabel(L("Salida de audio: ") + library.outputRoute)
                                Spacer(minLength: 0)
                                Button { Haptics.tap(); showQueue = true } label: {
                                    Image(systemName: "list.bullet").font(.title3).foregroundStyle(.white)
                                        .frame(width: 52, height: 52).contentShape(Rectangle())
                                }.accessibilityLabel("Cola")
                                Button { Haptics.select(); library.shuffle.toggle() } label: {
                                    Image(systemName: "shuffle").font(.title3)
                                        .foregroundStyle(library.shuffle ? accent : Color.white)
                                        .frame(width: 52, height: 52).contentShape(Rectangle())
                                }.accessibilityLabel("Aleatorio")
                            }
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 18)
                    .frame(maxHeight: .infinity)
                }
                }
                if showLyrics {
                    FullCoverLyrics(library: library, song: shownSong)
                        .background(Color.black.opacity(0.45).ignoresSafeArea())
                        .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .buttonStyle(MusixPressStyle())
        .sheet(isPresented: $showQueue) { queueSheet }
        .sheet(item: $shareItems) { item in ActivityView(items: item.items).presentationDetents([.medium, .large]) }
        .onAppear { lockOrientation(true) }
        .onDisappear { lockOrientation(false) }
    }
}
private struct FullCoverBackdrop: View {
    let library: MusicLibrary
    let id: UUID?
    @State private var loaded: UIImage?
    var body: some View {
        GeometryReader { geometry in
            if let image = loaded ?? id.flatMap({ library.artwork[$0] }) {
                ZStack {
                    artwork(image, size: geometry.size)
                    artwork(image, size: geometry.size)
                        .blur(radius: 36, opaque: true)
                        .mask(LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .clear, location: 0.50),
                            .init(color: .black.opacity(0.3), location: 0.64),
                            .init(color: .black.opacity(0.75), location: 0.82),
                            .init(color: .black, location: 1)
                        ], startPoint: .top, endPoint: .bottom))
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: 0.50),
                        .init(color: .black.opacity(0.3), location: 0.72),
                        .init(color: .black.opacity(0.72), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
            }
        }
        .task(id: id) {
            loaded = nil
            let image = await library.playerArtwork(for: id)
            guard !Task.isCancelled else { return }
            loaded = image
        }
    }
    private func artwork(_ image: UIImage, size: CGSize) -> some View {
        Image(uiImage: image).resizable().scaledToFill()
            .frame(width: size.width, height: size.height).clipped()
    }
}
/// Cover that changes during a Mix. 2.6.7: driven by a smooth clock (not by the 10-per-second value), and the swap is a short move
/// of about 1.2 s in the middle of the transition. Reduce Motion gets a plain swap.
struct BlendCover: View {
    let library: MusicLibrary
    @StateObject private var gate = MiniPlayerGate.shared
    @ObservedObject private var mix = MixVisual.shared
    @ObservedObject private var yax = YaxDJ.shared
    /// 3.4.4: 0 = canción, 1 = carátula de Yax IA (se anima con el giro RGB de Mix+). `yaxShowing` mantiene la capa mientras gira de vuelta.
    @State private var yaxBlend = 0.0
    @State private var yaxShowing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    let full: Bool
    let size: CGFloat
    let accent: Color
    /// Falso en las caratulas del reproductor mientras el panel esta cerrado (aparcado): sin
    /// redibujos a 30 fps durante la mezcla cuando nadie las ve. El mini reproductor sigue animando.
    var visible: Bool = true
    var body: some View {
        Group {
            if yaxShowing || yax.presenting {
                YaxFlipCover(blend: yaxBlend, size: size, tint: yax.tint, accent: accent,
                             ghost: library.currentID.flatMap { library.artwork[$0] }, reduceMotion: reduceMotion, base: songLayers)
            } else { songLayers }
        }
        .frame(width: size, height: size)
        // 3.4.11: si esta carátula aparece cuando Yax YA está presentando (abrir el panel después de empezar la sesión), onChange no se dispara
        // y se quedaba la carátula de la canción anterior. Ahora arranca ya en la carátula de Yax.
        .onAppear { if yax.presenting { yaxShowing = true; var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { yaxBlend = 1 } } }
        .onChange(of: yax.presenting) { _, on in
            if on {
                yaxShowing = true
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 1.0)) { yaxBlend = 1 }
            } else {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 1.0)) { yaxBlend = 0 }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_100_000_000)
                    if !yax.presenting { yaxShowing = false }
                }
            }
        }
    }
    private var songLayers: some View {
        Group {
            if mix.active && !reduceMotion && visible {
                // Corrección 2: tope de 30 redibujos por segundo durante la mezcla (antes sin tope: hasta 120).
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    layers(blend: mix.coverBlend(at: context.date))
                }
            } else {
                layers(blend: mix.active ? (mix.progress >= 0.45 ? 1 : 0) : 0)
            }
        }
        .frame(width: size, height: size)
    }
    @ViewBuilder private func layers(blend: Double) -> some View {
        // 3.4.4 (petición suya): el giro de carátula con separación RGB que tenía Mix+ (versión 2.7.0,
        // BlendCover) ahora también en el Mix normal, solo en la carátula grande.
        let flip = full && !reduceMotion
        let travel: CGFloat = full && !reduceMotion ? size * 0.12 : 0
        ZStack {
            PlayerCoverImage(library: library, id: library.currentID, full: full, size: size, accent: accent, animateChange: !mix.active)
                .scaleEffect(1 - (full && !reduceMotion ? 0.08 * blend : 0))
                .rotation3DEffect(.degrees(flip ? 180 * blend : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .rotationEffect(.degrees(full && !reduceMotion && !flip ? -5 * blend : 0))
                .offset(x: flip ? 0 : -travel * blend)
                .opacity(mix.active ? (flip ? (blend < 0.5 ? 1 : 0) : 1 - blend) : 1)
            if let next = mix.toID {
                PlayerCoverImage(library: library, id: next, full: full, size: size, accent: accent, animateChange: false)
                    .scaleEffect(1 - (full && !reduceMotion ? 0.08 * (1 - blend) : 0))
                    .rotation3DEffect(.degrees(flip ? -180 * (1 - blend) : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                    .rotationEffect(.degrees(full && !reduceMotion && !flip ? 5 * (1 - blend) : 0))
                    .offset(x: flip ? 0 : travel * (1 - blend))
                    .opacity(flip ? (blend >= 0.5 ? 1 : 0) : blend)
            }
            if flip && mix.active {
                // Separación RGB: fantasmas rojo y azul de la carátula se abren en mitad del giro y se juntan.
                let split = sin(blend * Double.pi)
                let ghostID = blend < 0.5 ? library.currentID : mix.toID
                CoverView(image: ghostID.flatMap { library.artwork[$0] }, size: size, accent: accent)
                    .colorMultiply(YaxRGB.red).blendMode(.plusLighter)
                    .opacity(0.45 * split).offset(x: size * 0.04 * split)
                    .allowsHitTesting(false)
                CoverView(image: ghostID.flatMap { library.artwork[$0] }, size: size, accent: accent)
                    .colorMultiply(YaxRGB.blue).blendMode(.plusLighter)
                    .opacity(0.45 * split).offset(x: -size * 0.04 * split)
                    .allowsHitTesting(false)
            }
        }
    }
}
/// 3.4.4: colores del giro RGB de Mix+ (valores de la versión 2.7.0).
enum YaxRGB {
    static let red = Color(red: 1.0, green: 0.16, blue: 0.28)
    static let blue = Color(red: 0.20, green: 0.45, blue: 1.0)
}
/// 3.4.4 (petición suya): la carátula de Yax IA mientras habla. Es la misma identidad de la tarjeta
/// de Yax IA de Streaming (degradado del color elegido, destello y el nombre), no un dibujo nuevo.
struct YaxCoverArt: View {
    let size: CGFloat
    let tint: Color
    var body: some View {
        // 3.4.7: carátula de píxeles (arte original). `tint` se conserva por compatibilidad; el tono sale de Ajustes > Yax.
        YaxPixelArt(rows: YaxPixelData.cover, hue: YaxPixelData.currentHue)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: min(10, size * 0.06)))
            .accessibilityHidden(true)
    }
}
/// 3.4.4: giro de la carátula de la canción a la de Yax IA con la separación RGB de Mix+. Conforma
/// Animatable para que el cambio de cara y los fantasmas se evalúen en cada fotograma.
struct YaxFlipCover<Base: View>: View, Animatable {
    var blend: Double
    let size: CGFloat
    let tint: Color
    let accent: Color
    let ghost: UIImage?
    let reduceMotion: Bool
    let base: Base
    var animatableData: Double {
        get { blend }
        set { blend = newValue }
    }
    var body: some View {
        let flip = !reduceMotion
        let split = sin(blend * Double.pi)
        ZStack {
            base
                .rotation3DEffect(.degrees(flip ? 180 * blend : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .opacity(flip ? (blend < 0.5 ? 1 : 0) : 1 - blend)
            YaxCoverArt(size: size, tint: tint)
                .rotation3DEffect(.degrees(flip ? -180 * (1 - blend) : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .opacity(flip ? (blend >= 0.5 ? 1 : 0) : blend)
            if flip {
                ghostLayer.colorMultiply(YaxRGB.red).blendMode(.plusLighter)
                    .opacity(0.45 * split).offset(x: size * 0.04 * split).allowsHitTesting(false)
                ghostLayer.colorMultiply(YaxRGB.blue).blendMode(.plusLighter)
                    .opacity(0.45 * split).offset(x: -size * 0.04 * split).allowsHitTesting(false)
            }
        }
    }
    @ViewBuilder private var ghostLayer: some View {
        if blend < 0.5 { CoverView(image: ghost, size: size, accent: accent) } else { YaxCoverArt(size: size, tint: tint) }
    }
}
/// Disk decoding happens outside the main actor, never inside a view body or panel animation.
private struct PlayerCoverImage: View {
    @ObservedObject var library: MusicLibrary
    let id: UUID?
    let full: Bool
    let size: CGFloat
    let accent: Color
    /// False during a Mix: the cover swap is driven by BlendCover, so no extra fade on top of it.
    var animateChange = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @State private var loaded: UIImage?
    var body: some View {
        CoverView(image: loaded ?? id.flatMap { library.artwork[$0] }, size: size, accent: accent)
            .task(id: (id?.uuidString ?? "") + (id.flatMap { library.song(withID: $0)?.artworkFilename } ?? "")) {
                loaded = nil
                guard full else { return }
                let image = await library.playerArtwork(for: id)
                guard !Task.isCancelled else { return }
                loaded = image
            }
            .id(id)
            // 4.0.0 beta 4 rehecho (puntos 4 y 5): al cambiar de canción la carátula nueva entra
            // volando desde abajo con muelle (el efecto del streaming que pidió copiar al
            // reproductor normal); la saliente se funde encogiéndose un poco.
            .transition(animateChange ? .asymmetric(insertion: .opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.94)).combined(with: .offset(y: reduceMotion ? 0 : 42)), removal: .opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.96))) : .identity)
            .animation(reduceMotion || !animateChange ? nil : .spring(response: 0.45, dampingFraction: 0.82), value: id)
    }
}
/// Player background. A 24 px copy of each cover, stretched and smooth (no live blur), cross-faded during a Mix.
struct PlayerBackdrop: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var mix = MixVisual.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    /// 4.0.0 beta 4 rehecho: velo oscuro regulable. 0.78 en letras a pantalla completa (lectura),
    /// 0.45 en el reproductor (modo ambiente de la app de referencia, punto 10).
    var dim: Double = 0.78
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                layer(library.currentID)
                if let next = mix.toID {
                    if reduceMotion { layer(next).opacity(mix.progress >= 0.45 ? 1 : 0) }
                    else { TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in layer(next).opacity(mix.coverBlend(at: context.date)) } }
                }
                Color.black.opacity(dim)
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }.ignoresSafeArea()
    }
    @ViewBuilder private func layer(_ id: UUID?) -> some View {
        if let id, let art = library.artwork[id] {
            // 4.0.0 beta 4 rehecho (punto 6): copia desenfocada de verdad (una vez, en caché), no el
            // estirado de 24 px que se veía «hiper borroso».
            Image(uiImage: BackdropCache.blurred(id: id, source: art)).resizable().interpolation(.high).scaledToFill()
        }
    }
}
/// Mini player. Cover, title and artist follow a Mix as it happens.
/// A single system-owned bottom accessory follows the tab bar between expanded and inline.
/// No scroll listeners, geometry readers, timers or UIKit hierarchy scans on this path.
#if compiler(>=6.2) && os(iOS)
@available(iOS 26.0, *)
struct NativeMiniPlayerBar: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let library: MusicLibrary
    @StateObject private var gate = MiniPlayerGate.shared
    let accent: Color
    let open: () -> Void
    let playerNS: Namespace.ID
    let chooseSong: () -> Void
    @ObservedObject private var radio = RadioPlayer.shared
    var body: some View {
        Group {
            // 3.2 beta 2: also while a streaming song is loading or between tracks, so the player does not blink away.
            if library.currentSong != nil || radio.isActive || library.online.isActive {
                MiniPlayerBar(library: library, accent: accent, open: open,
                              systemAccessory: true, inline: placement == .inline)
                    // 3.0.0 Alpha 11.4: el mini es la fuente del zoom al abrir el reproductor.
                    .matchedTransitionSource(id: "nowPlaying", in: playerNS)
            } else {
                // Keep the TabView's identity and navigation stacks stable when playback begins.
                // This meaningful idle state also avoids iOS 26's empty accessory space bug.
                Button(action: chooseSong) {
                    HStack(spacing: 12) {
                        Image(systemName: "music.note").font(.title3).foregroundStyle(accent)
                        Text("Elige una canción").font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.padding(.horizontal, 16).frame(height: 64).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}
#endif

/// 3.0.0 Alpha 11.6: artistas anclados en Biblioteca, como en la referencia. Persistente y real
/// (UserDefaults); se fijan y quitan desde la página de cada artista y del modo edición de Biblioteca.
/// 3.0.0 Alpha 11.8: un anclado de Biblioteca con tipo — artista (círculo), álbum o playlist
/// (cuadrados), como en la referencia.
private struct PinEditWiggle: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    @State private var tilted = false
    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(active && !reduceMotion ? (tilted ? 1.6 : -1.6) : 0))
            .task(id: active && !reduceMotion) {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { tilted = false }
                guard active && !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.13).repeatForever(autoreverses: true)) { tilted = true }
            }
    }
}
struct BiblioPin: Hashable {
    enum Kind: String { case artist, album, playlist, radio, song, onlinePlaylist }
    var kind: Kind
    var value: String
}
enum BiblioPins {
    static let key = "biblio.pins"
    private static let sep = "\u{1}"
    private static let part = "\u{2}"
    static func parse(_ raw: String) -> [BiblioPin] {
        // Las entradas antiguas (sin tipo) eran solo artistas y se conservan como tales.
        raw.split(separator: Character(sep)).map { entry in
            let bits = entry.split(separator: Character(part), maxSplits: 1, omittingEmptySubsequences: false)
            if bits.count == 2, let kind = BiblioPin.Kind(rawValue: String(bits[0])) {
                return BiblioPin(kind: kind, value: String(bits[1]))
            }
            return BiblioPin(kind: .artist, value: String(entry))
        }
    }
    static func all() -> [BiblioPin] {
        parse(UserDefaults.standard.string(forKey: key) ?? "")
    }
    static func contains(_ pin: BiblioPin) -> Bool { all().contains(pin) }
    static func toggle(_ pin: BiblioPin) {
        var pins = all()
        if let index = pins.firstIndex(of: pin) { pins.remove(at: index) } else { pins.append(pin) }
        UserDefaults.standard.set(pins.map { $0.kind.rawValue + part + $0.value }.joined(separator: sep), forKey: key)
    }
    /// 4.0.0 build 3: fijados que llevan datos propios (canción o lista online sin guardar) se guardan como JSON en base64.
    static func encode<T: Encodable>(_ value: T) -> String { ((try? JSONEncoder().encode(value))?.base64EncodedString()) ?? "" }
    static func decode<T: Decodable>(_ raw: String) -> T? { Data(base64Encoded: raw).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    @MainActor static func songPin(_ song: Song) -> BiblioPin {
        if song.onlineTrack == nil || MusicLibrary.shared?.song(withID: song.id) != nil { return BiblioPin(kind: .song, value: song.id.uuidString) }
        return BiblioPin(kind: .song, value: "o:" + encode(song.onlineTrack!))
    }
    @MainActor static func songPin(track: OnlineTrack) -> BiblioPin {
        if let saved = MusicLibrary.shared?.songs.first(where: { $0.onlineTrack?.id == track.id && $0.onlineTrack?.source == track.source }) {
            return BiblioPin(kind: .song, value: saved.id.uuidString)
        }
        return BiblioPin(kind: .song, value: "o:" + encode(track))
    }
    static func radioPin(_ station: RadioStation) -> BiblioPin { BiblioPin(kind: .radio, value: station.id) }
    static func onlinePlaylistPin(_ list: PublicPlaylist) -> BiblioPin { BiblioPin(kind: .onlinePlaylist, value: encode(list)) }
    /// Compatibilidad con las llamadas que fijan un artista por nombre.
    static func toggle(artist name: String) { toggle(BiblioPin(kind: .artist, value: name)) }
}
/// 3.0.0 Alpha 11.6: «Editar secciones» de Biblioteca (menú «...» de la referencia): muestra u oculta
/// las categorías reales de MusiX. 3.0.0 Alpha 11.8: Vídeos musicales, Géneros y Compositores ya son
/// reales (metadatos) y también se pueden ocultar aquí.
struct BiblioSectionsSheet: View {
    @AppStorage("biblio.hidden") private var hiddenRaw = ""
    @Environment(\.dismiss) private var dismiss
    private let rows: [(id: String, title: String, icon: String)] = [
        ("listas", "Listas de reproducción", "music.note.list"),
        ("artistas", "Artistas", "music.mic"),
        ("albumes", "Álbumes", "square.stack"),
        ("canciones", "Canciones", "music.note"),
        ("videos", "Vídeos musicales", "music.note.tv"),
        ("generos", "Géneros", "guitars"),
    ]
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(rows, id: \.id) { row in
                        Toggle(isOn: Binding(get: { !hiddenRaw.split(separator: ",").contains(where: { String($0) == row.id }) }, set: { on in
                            var set = Set(hiddenRaw.split(separator: ",").map(String.init))
                            if on { set.remove(row.id) } else { set.insert(row.id) }
                            hiddenRaw = set.sorted().joined(separator: ",")
                        })) {
                            Label(L(row.title), systemImage: row.icon)
                        }
                    }
                } footer: { Text(L("Toca para mostrar u ocultar.")) }
            }
            .navigationTitle(L("Editar secciones")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button { dismiss() } label: { Image(systemName: "checkmark") }.accessibilityLabel(L("Listo")) }
            }
        }
    }
}
/// 3.0.0 Alpha 11.1: secciones de Inicio con visibilidad y orden editables (captura «Editar pantalla de inicio»).
/// Solo secciones con datos reales de MusiX: Mood Station, vídeos y Replay no existen y no se simulan.
enum HomeSection: String, CaseIterable, Identifiable {
    case recomendado, recientes, principales, favoritos, nunca
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recomendado: return L("Top selecciones para ti")
        case .recientes: return L("Reproducciones recientes")
        case .principales: return L("Canciones principales")
        case .favoritos: return L("Favoritos")
        case .nunca: return L("Nunca reproducidos")
        }
    }
    var icon: String {
        switch self {
        case .recomendado: return "sparkles"
        case .recientes: return "arrow.counterclockwise"
        case .principales: return "chart.bar.fill"
        case .favoritos: return "star.fill"
        case .nunca: return "play.slash"
        }
    }
}
/// 3.0.0 Alpha 11.1: tarjeta de «Recomendado para ti» construida con listas reales (novedades, más escuchadas, nunca).
struct RecCard: Identifiable {
    let id: String
    let title: String
    let songs: [Song]
    let colors: [Color]
}
/// 3.0.0 Alpha 11.1: línea de artistas reales de una lista («Hecho para ti»), como en las capturas.
func homeArtistLine(_ songs: [Song], max: Int) -> String {
    var names: [String] = []
    var seen = Set<String>()
    for song in songs {
        for name in ArtistCredit.names(song.displayArtist) {
            if !name.isEmpty && seen.insert(ArtistCredit.key(name)).inserted { names.append(name) }
            if names.count >= max { break }
        }
        if names.count >= max { break }
    }
    if names.isEmpty { return "" }
    return names.joined(separator: ", ") + (songs.count > names.count ? L(" y más") : "")
}
/// 3.0.0 Alpha 11.1: listas inteligentes de Inicio (reproducidas, nunca, principales) con la cabecera
/// de símbolo grande de las capturas, Reproducir/Aleatorio, filas con «...» y resumen abajo.
struct SmartListScreen: View {
    @ObservedObject var library: MusicLibrary
    let title: String
    let symbol: String
    /// 3.0.0 Alpha 11.3: «Nunca reproducidos» va sin simbolo grande — titulo grande y pastillas
    /// Reproducir/Aleatorio, como en su captura; el resto de listas inteligentes conserva el simbolo.
    var glyph = true
    let songs: [Song]
    let accent: Color
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    @State private var search = ""
    var body: some View {
        SongScreen(library: library, title: title, songs: songs, search: $search, accent: accent,
                   openPlayer: openPlayer, delete: delete,
                   headerSubtitle: nil, showHeader: glyph, headerSymbol: glyph ? symbol : nil)
            .miniPlayerInset()
    }
}
/// 3.0.0 Alpha 11.1: destino de las tarjetas «Recomendado para ti»: degradado a pantalla completa,
/// título enorme, «Hecho para ti» con artistas reales, Reproducir blanca y filas con «...», como en las capturas.
struct HomeMixScreen: View {
    @ObservedObject var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let title: String
    let songs: [Song]
    let colors: [Color]
    let accent: Color
    let openPlayer: () -> Void
    let delete: (Song) -> Void
    private func playAll(shuffle: Bool) {
        guard let first = shuffle ? songs.randomElement() : songs.first else { return }
        library.shuffle = shuffle
        library.play(first, in: songs)
    }
    /// 3.0.0 Alpha 11.7: artistas de la lista, sin repetir, en orden de aparición (máx. 10).
    private var featuredArtists: [String] {
        var seen = Set<String>(); var out: [String] = []
        for song in songs { for name in ArtistCredit.names(song.displayArtist) where seen.insert(name).inserted { out.append(name); if out.count == 10 { return out } } }
        return out
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).font(.system(size: 56, weight: .bold)).lineLimit(3).minimumScaleFactor(0.5)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .padding(.horizontal, 20).padding(.top, 24)
                VStack(spacing: 6) {
                    Text(L("Hecho para ti")).font(.subheadline.weight(.semibold))
                    Text(homeArtistLine(songs, max: 8)).font(.subheadline).foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center).padding(.horizontal, 30)
                }.frame(maxWidth: .infinity)
                HStack(spacing: 16) {
                    Button { playAll(shuffle: true) } label: {
                        Image(systemName: "shuffle").font(.title3).foregroundStyle(.white)
                            .frame(width: 56, height: 56).background(Color.white.opacity(0.22), in: Circle())
                    }.buttonStyle(MusixPressStyle()).accessibilityLabel(L("Aleatorio"))
                    Button { playAll(shuffle: false) } label: {
                        Label(L("Reproducir"), systemImage: "play.fill").font(.headline.weight(.semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 30).padding(.vertical, 15).background(Color.white, in: Capsule())
                    }.buttonStyle(MusixPressStyle())
                    // Save the whole group as a numbered, persistent playlist.
                    Button { if library.savePersonalizedPlaylist(songs) != nil { Haptics.success() } } label: {
                        Image(systemName: "text.badge.plus").font(.title3).foregroundStyle(.white)
                            .frame(width: 56, height: 56).background(Color.white.opacity(0.22), in: Circle())
                    }.buttonStyle(MusixPressStyle()).accessibilityLabel(L("Guardar como playlist"))
                }.frame(maxWidth: .infinity)
                ForEach(songs) { song in
                    HStack(spacing: 12) {
                        Button { Haptics.select(); library.requestPlay(song, in: songs); openPlayer() } label: {
                            HStack(spacing: 12) {
                                CoverView(image: library.artwork[song.id], size: 52, accent: accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    explicitTitle(song).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(song.displayArtist).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(MusixPressStyle())
                        Menu {
                            Button { library.playNext(song) } label: { Label(L("Reproducir a continuación"), systemImage: "text.line.first.and.arrowtriangle.forward") }
                            Button { library.enqueue(song) } label: { Label(L("Añadir a la cola"), systemImage: "text.badge.plus") }
                            Button(library.isFav(song) ? L("Quitar favorito") : L("Añadir favorito"), systemImage: library.isFav(song) ? "star.fill" : "star") { library.toggleFavorite(song) }
                            Button(L("Eliminar de Musyx"), role: .destructive) { delete(song) }
                        } label: {
                            Image(systemName: "ellipsis").foregroundStyle(.white.opacity(0.8))
                                .frame(width: 38, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel(L("Opciones de la canción"))
                    }.padding(.horizontal, 20).padding(.vertical, 6)
                    // 3.0.0 Alpha 11.4: separador fino entre filas, como en las capturas del destino.
                    Rectangle().fill(Color.white.opacity(0.18)).frame(height: 0.5).padding(.leading, 84).padding(.trailing, 20)
                }
                Text(LF("%lld canciones, %lld minutos", songs.count, Int(songs.compactMap(\.seconds).reduce(0, +)) / 60))
                    .font(.subheadline).foregroundStyle(.white.opacity(0.7)).padding(.horizontal, 20).padding(.top, 4)
                // 3.0.0 Alpha 11.7: «Artistas destacados» con círculos de artista, como en la referencia.
                if !featuredArtists.isEmpty {
                    Text(L("Artistas destacados")).font(.title2.weight(.bold)).padding(.horizontal, 20).padding(.top, 12)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(featuredArtists, id: \.self) { name in
                                NavigationLink {
                                    DetailSongScreen(library: library, title: name, groupKey: name, isAlbum: false, accent: accent,
                                                     openPlayer: openPlayer, delete: delete).miniPlayerInset()
                                } label: {
                                    VStack(spacing: 8) {
                                        ArtistPhotoView(name: name, songs: songs, fallback: songs.first(where: { ArtistCredit.names($0.displayArtist).contains(name) }).flatMap({ library.artwork[$0.id] }), size: 110, accent: accent, micPlaceholder: true, micOnDark: true)
                                        Text(name).font(.caption).foregroundStyle(.white).lineLimit(1)
                                    }.frame(width: 116)
                                }.buttonStyle(MusixPressStyle())
                            }
                        }.padding(.horizontal, 20)
                    }
                }
            }.padding(.bottom, 40)
        }
        // 3.0.0 Alpha 11.8: fondo radial con el brillo centrado arriba, como en la referencia
        // (los colores marrones de la tarjeta Novedades se conservan; no se usa el rosa de la referencia).
        .background(RadialGradient(colors: colors, center: .init(x: 0.5, y: 0.18), startRadius: 40, endRadius: 700).ignoresSafeArea())
        .foregroundStyle(.white)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            // 3.0.0 Alpha 11.8: atrás y «...» en círculo translúcido, como en la referencia (restaura
            // el menú superior que la 11.7 quitó por error).
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40).background(Color.white.opacity(0.18), in: Circle())
                }.accessibilityLabel(L("Atrás"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { if library.savePersonalizedPlaylist(songs) != nil { Haptics.success() } } label: { Label(L("Guardar como playlist"), systemImage: "text.badge.plus") }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40).background(Color.white.opacity(0.18), in: Circle())
                }.accessibilityLabel(L("Opciones de la lista"))
            }
        }

        .miniPlayerInset()
    }
}
/// 3.0.0 Alpha 11.1: «Editar pantalla de inicio» — activar/ocultar y reordenar secciones, como en la captura.
struct EditHomeSheet: View {
    @State private var order: [HomeSection]
    @State private var hidden: Set<HomeSection>
    let save: ([HomeSection], Set<HomeSection>) -> Void
    @Environment(\.dismiss) private var dismiss
    init(order: [HomeSection], hidden: Set<HomeSection>, save: @escaping ([HomeSection], Set<HomeSection>) -> Void) {
        _order = State(initialValue: order)
        _hidden = State(initialValue: hidden)
        self.save = save
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(order) { section in
                        Toggle(isOn: Binding(get: { !hidden.contains(section) }, set: { on in
                            if on { hidden.remove(section) } else { hidden.insert(section) }
                        })) {
                            Label(section.title, systemImage: section.icon)
                        }
                    }.onMove { from, to in order.move(fromOffsets: from, toOffset: to) }
                } header: { Text(L("Secciones de la pantalla de inicio")) } footer: { Text(L("Arrastra para reordenar. Toca para mostrar u ocultar.")) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(L("Editar pantalla de inicio")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("Cancelar")) }
                ToolbarItem(placement: .topBarTrailing) { Button { save(order, hidden); dismiss() } label: { Image(systemName: "checkmark") }.accessibilityLabel(L("Guardar")) }
            }
        }
    }
}
struct MiniPlayerBar: View {
    let library: MusicLibrary
    @StateObject private var gate = MiniPlayerGate.shared
    @ObservedObject private var mix = MixVisual.shared
    @ObservedObject private var yaxDJ = YaxDJ.shared
    let accent: Color
    let open: () -> Void
    var systemAccessory = false
    var inline = false
    var body: some View {
        Group {
            if systemAccessory {
                controls.padding(.horizontal, 10).frame(height: 64)
            } else {
                controls.padding(.horizontal, 14)
                    .frame(height: 64).modifier(MusixGlass(accent: accent, capsule: true))
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
                    .transition(.asymmetric(insertion: gate.anyBarVisible ? .identity : .move(edge: .bottom).combined(with: .opacity), removal: .move(edge: .bottom).combined(with: .opacity)))
                    .onAppear { gate.barAppeared() }
                    .onDisappear { gate.barGone() }
            }
        }
    }
    @ObservedObject private var radio = RadioPlayer.shared
    @ViewBuilder private var controls: some View {
        if radio.isActive, let station = radio.station { radioControls(station) } else { localControls }
    }
    /// 3.2 beta: while a live radio is the active source, the same mini player shows it (same size and style as for a song).
    @ViewBuilder private func radioControls(_ station: RadioStation) -> some View {
        HStack(spacing: inline ? 6 : 10) {
            Button(action: open) {
                HStack(spacing: inline ? 8 : 10) {
                    RadioLogo(station: station, size: inline ? 36 : (systemAccessory ? 42 : 46))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.name).font(Font.system(.subheadline, weight: .bold)).foregroundStyle(.primary).lineLimit(1)
                        Text(radio.phase == .loading ? L("Conectando…") : L("En directo")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            Button { Haptics.tap(); radio.toggle() } label: {
                Image(systemName: radio.phase == .paused ? "play.fill" : "pause.fill").font(.title3).foregroundStyle(.white).frame(width: 44, height: 44)
            }.accessibilityLabel(radio.phase == .paused ? L("Reanudar radio") : L("Pausar radio"))
            if !inline {
                Button { Haptics.tap(); radio.stop() } label: { Image(systemName: "xmark").font(.title3).foregroundStyle(.white).frame(width: 44, height: 44) }
                    .accessibilityLabel(L("Cerrar radio"))
            }
        }.buttonStyle(MusixPressStyle())
    }
    @ViewBuilder private var localControls: some View {
        let shownID = mix.shownID(current: library.currentID)
        if let song = shownID.flatMap({ library.song(withID: $0) }) ?? library.currentSong {
            HStack(spacing: inline ? 6 : 10) {
                Button(action: open) {
                    HStack(spacing: inline ? 8 : 10) {
                        BlendCover(library: library, full: false, size: inline ? 36 : (systemAccessory ? 42 : 46), accent: accent)
                            // b209 (BUILD 11): con el vídeo elegido, el mini reproductor muestra el vídeo en vez de la carátula.
                            .overlay { MiniVideoThumb(library: library, online: library.online, size: inline ? 36 : (systemAccessory ? 42 : 46)) }
                            .overlay { if !library.onlineStatus.isEmpty { ProgressView().tint(.white) } }
                        VStack(alignment: .leading, spacing: 3) {
                            (yaxDJ.presenting ? Text("Yax IA") : explicitTitle(song)).font(Font.system(.subheadline, weight: .bold)).foregroundStyle(.primary).lineLimit(1)
                            Text(library.isFading ? L("Mezclando…") : (library.onlineStatus.isEmpty ? song.displayArtist : library.onlineStatus)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                Button { Haptics.tap(); library.togglePlayback() } label: { Image(systemName: library.playbackRequested ? "pause.fill" : "play.fill").playMorph(library.playbackRequested).font(.title3).foregroundStyle(.white).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(PlayPressStyle())
                // 3.0.0 Alpha 11.3: en la pastilla estrecha minimizada solo cabe play (captura de tres piezas).
                if !inline {
                    Button { Haptics.tap(); library.next() } label: { Image(systemName: "forward.end.fill").font(.title3).foregroundStyle(.white).frame(width: 44, height: 44) }
                }
            }.buttonStyle(MusixPressStyle())
        }
    }
}
/// Animated card shown while files are being imported.
struct ImportBanner: View {
    @ObservedObject private var state = ImportState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    let accent: Color
    @State private var expanded = false
    var body: some View {
        Group {
            if state.active {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(accent.opacity(0.15))
                        if let cover = state.lastCover {
                            Image(uiImage: cover).resizable().scaledToFill().id(state.done)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        } else {
                            Image(systemName: state.finished ? "checkmark" : "music.note").font(.title3).foregroundStyle(accent)
                        }
                    }.frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(state.finished ? L("Importación terminada") : LF("Añadiendo %lld de %lld", min(state.done + 1, state.total), state.total)).font(.musixSerif(.subheadline, .semibold))
                            Spacer(minLength: 0)
                            Image(systemName: state.finished ? "checkmark.circle.fill" : "waveform").foregroundStyle(accent)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        ProgressView(value: Double(min(state.done, max(1, state.total))), total: Double(max(1, state.total))).tint(accent)
                        Text(state.finished ? LF("%lld añadidas · %lld omitidas · %lld errores", state.added, state.skipped, state.failed) : (state.currentName.isEmpty ? " " : state.currentName))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(12).modifier(MusixGlass(accent: accent, radius: 20))
                .contentShape(Rectangle())
                .onTapGesture { expanded = true }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Ver el progreso en grande")
                .padding(.horizontal, 16).padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.82), value: state.active)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.done)
        .sheet(isPresented: $expanded) { ImportProgressScreen(accent: accent) }
    }
}
private struct ImportProgressScreen: View {
    @ObservedObject private var state = ImportState.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    let accent: Color
    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 16)
                ZStack {
                    RoundedRectangle(cornerRadius: 28).fill(accent.opacity(0.12))
                    if let cover = state.lastCover {
                        Image(uiImage: cover).resizable().scaledToFill()
                            .id(state.done).transition(.opacity.combined(with: .scale(scale: 0.94)))
                    } else {
                        Image(systemName: state.finished ? "checkmark" : "square.and.arrow.down")
                            .font(.system(size: 56, weight: .light)).foregroundStyle(accent)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }.frame(width: 180, height: 180).clipShape(RoundedRectangle(cornerRadius: 28))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.done)
                VStack(spacing: 8) {
                    Text(state.finished ? "Importación terminada" : "Añadiendo tu música")
                        .font(.musixSerif(.title2, .semibold))
                    Text(LF("%lld de %lld procesadas", state.done, state.total))
                        .font(.title3.monospacedDigit()).contentTransition(.numericText())
                    Text(state.currentName).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }.multilineTextAlignment(.center)
                ProgressView(value: Double(state.done), total: Double(max(1, state.total))).tint(accent)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.done)
                Text(LF("%lld añadidas · %lld omitidas · %lld errores", state.added, state.skipped, state.failed))
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Puedes cerrar esta vista y seguir usando Musyx. Toca el aviso para volver. iOS puede pausar la importación si sales de la app; al volver continúa mientras la app siga abierta en memoria.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer(minLength: 16)
            }.padding(28).frame(maxWidth: .infinity)
            }.background(night)
                .navigationTitle("Importación")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cerrar") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(accent)
    }
}
/// 3.0.0 Beta 1 (build 59): diagnostico TEMPORAL y local para localizar los bloqueos de
/// «Canciones» sin Xcode. Registra SOLO tiempos y conteos (nunca titulos, rutas ni datos
/// personales), con tope de 500 marcas, auto-apagado a los 10 minutos y salida por la hoja de
/// compartir — nada sale del telefono si el usuario no lo envia. Se retira tras el diagnostico.
final class Diagnostics: NSObject, ObservableObject {
    static let shared = Diagnostics()
    @Published private(set) var enabled = false
    private var events: [String] = []
    private let limit = 500
    private var t0 = ProcessInfo.processInfo.systemUptime
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var meter: Timer?
    private var offTimer: Timer?
    private var lastCPU = 0.0
    private var cpuNoticeGiven = false
    private var evalStats: [String: (count: Int, maxMs: Int)] = [:]
    private let lock = NSLock()

    /// Contador de filas de lista CONSTRUIDAS (una por ejecucion del contenido de fila):
    /// discrimina montaje perezoso (~20) de materializacion ansiosa (~todas). Solo un numero.
    private var rowBuilds = 0
    static func noteRowBuilt() {
        let d = Diagnostics.shared
        guard d.enabled else { return }
        d.lock.lock(); d.rowBuilds += 1; d.lock.unlock()
    }
    static func rowBuildCount(reset: Bool) -> Int {
        let d = Diagnostics.shared
        d.lock.lock(); defer { d.lock.unlock() }
        let n = d.rowBuilds
        if reset { d.rowBuilds = 0 }
        return n
    }

    /// Marca de duracion de una operacion puntual (play, apertura del reproductor...).
    static func span(_ name: String, from t0: Double) {
        guard shared.enabled else { return }
        Diagnostics.log(name + " \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))ms")
    }

    /// Contadores de evaluacion por fase (body, indice A-Z): se resumen al cerrar la pantalla.
    static func eval(_ marker: String, ms: Double) {
        let d = shared
        d.lock.lock()
        let s = d.evalStats[marker] ?? (0, 0)
        d.evalStats[marker] = (s.count + 1, max(s.maxMs, Int(ms)))
        d.lock.unlock()
        if ms > 50 { Diagnostics.log("LENTO \(marker) \(Int(ms))ms") }
    }

    static func evalSummary() -> String {
        let d = shared
        d.lock.lock()
        let body = d.evalStats["body:LISTA"] ?? (0, 0)
        let az = d.evalStats["az"] ?? (0, 0)
        let player = d.evalStats["body:PLAYER"] ?? (0, 0)
        d.evalStats.removeAll()
        let montadas = d.rowBuilds
        d.lock.unlock()
        return "body evals=\(body.count) max=\(body.maxMs)ms az evals=\(az.count) max=\(az.maxMs)ms player evals=\(player.count) max=\(player.maxMs)ms filas montadas=\(montadas)"
    }

    var eventCount: Int { events.count }

    func setEnabled(_ on: Bool) { on ? start() : stop() }

    private func start() {
        guard !enabled else { return }
        events.removeAll(); t0 = ProcessInfo.processInfo.systemUptime; enabled = true
        Diagnostics.log("INICIO")
        lastTimestamp = nil
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastCPU = Diagnostics.cpuSeconds() ?? 0
        cpuNoticeGiven = false
        meter = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
        offTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: false) { [weak self] _ in
            Diagnostics.log("AUTO-APAGADO 10min")
            self?.stop()
        }
    }

    func stop() {
        guard enabled else { return }
        enabled = false
        link?.invalidate(); link = nil
        meter?.invalidate(); meter = nil
        offTimer?.invalidate(); offTimer = nil
        Diagnostics.log("FIN")
    }

    static func log(_ event: String) {
        let d = shared
        d.lock.lock(); defer { d.lock.unlock() }
        guard d.enabled, d.events.count < d.limit else { return }
        d.events.append("t=\(Int((ProcessInfo.processInfo.systemUptime - d.t0) * 1000))ms \(event)")
    }

    @objc private func frame(_ link: CADisplayLink) {
        if let last = lastTimestamp {
            let gap = link.timestamp - last
            if gap > 0.1 {
                // Intervalo explicito (misma base de tiempo que t0): los huecos NO se suman.
                let startMs = Int((last - t0) * 1000)
                Diagnostics.log("HITCH ini=\(startMs)ms dur=\(Int(gap * 1000))ms")
            }
        }
        lastTimestamp = link.timestamp
    }

    private func sample() {
        let mem = Diagnostics.residentMB()
        guard let cpu = Diagnostics.cpuSeconds() else {
            if !cpuNoticeGiven { cpuNoticeGiven = true; Diagnostics.log("CPU no disponible (task_info fallo)") }
            Diagnostics.log("MEM \(mem >= 0 ? String(mem) : "?")MB")
            return
        }
        Diagnostics.log("CPU +\(String(format: "%.1f", cpu - lastCPU))s/2s MEM \(mem >= 0 ? String(mem) : "?")MB")
        lastCPU = cpu
    }

    private static func cpuSeconds() -> Double? {
        // Los tiempos de CPU del proceso viven en task_basic_info_64 (user_time/system_time),
        // NO en task_events_info (que solo cuenta fallos/paginas/llamadas): error de la build 59.
        var info = task_basic_info_64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_basic_info_64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO_64), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000_000
    }

    private static func residentMB() -> Int {
        var info = task_basic_info_64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_basic_info_64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO_64), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Int(info.resident_size / 1_048_576)
    }

    func report() -> String {
        lock.lock(); let copy = events; lock.unlock()
        let head = ["Musyx - diagnostico - Version " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "desconocida"),
                    ISO8601DateFormatter().string(from: Date()),
                    "eventos: \(copy.count) - solo tiempos y conteos, sin titulos ni datos personales", ""]
        return (head + copy).joined(separator: "\n")
    }
}

/// 3.0.0 Beta 1 (build 60): sonda de fase del diagnostico — mide la construccion del arbol de
/// la vista envuelta SIN borrar su tipo (no AnyView): la identidad SwiftUI se conserva.
/// Mide la evaluacion del body (construccion del valor), NO el render/layout interno del
/// framework: esa parte solo se acota comparando con «PRIMERA fila» / «LISTA aparece».
struct PhaseProbe<Content: View>: View {
    let marker: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        let t0 = ProcessInfo.processInfo.systemUptime
        let built = content()
        Diagnostics.eval("body:" + marker, ms: (ProcessInfo.processInfo.systemUptime - t0) * 1000)
        return built
    }
}

struct ShareItems: Identifiable { let id = UUID(); let items: [Any] }
#if os(iOS)
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#else
/// Mac: el menú de compartir del sistema (NSSharingServicePicker) en lugar de UIActivityViewController.
struct ActivityView: NSViewRepresentable {
    let items: [Any]
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            NSSharingServicePicker(items: items).show(relativeTo: .zero, of: view, preferredEdge: .minY)
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif


/// 2.6.5: tiny picture of an equalizer curve (10 bars) for the preset lists.
struct EQMiniCurve: View {
    let gains: [Double]
    let color: Color
    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<10, id: \.self) { i in
                let g = i < gains.count ? gains[i] : 0
                Capsule().fill(color).frame(width: 3, height: max(3, 5 + abs(g) * 1.4)).offset(y: -g * 0.7)
            }
        }.frame(width: 46, height: 32).clipped()
    }
}

/// 2.6.5: edit a preset's name and values (or build a new one).
struct PresetEditor: View {
    @State var draft: EQVersion
    let isNew: Bool
    let onSave: (EQVersion) -> Void
    @Environment(\.dismiss) private var dismiss
    private let hz = ["60", "125", "250", "500", "1k", "2k", "4k", "8k", "12k", "16k"]
    private func db(_ value: Double) -> String { String(format: "%+.1f", value).replacingOccurrences(of: ".0", with: "") }
    init(draft: EQVersion, isNew: Bool, onSave: @escaping (EQVersion) -> Void) {
        var fixed = draft
        if fixed.gains.count != 10 { fixed.gains = Array(repeating: 0, count: 10) }
        _draft = State(initialValue: fixed); self.isNew = isNew; self.onSave = onSave
    }
    var body: some View {
        NavigationStack {
            List {
                Section("Nombre") {
                    TextField("Nombre del preset", text: $draft.name).listRowBackground(Color(white: 0.10))
                }
                Section("Bandas (dB)") {
                    ForEach(0..<10, id: \.self) { i in
                        HStack(spacing: 10) {
                            Text(hz[i]).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 32, alignment: .trailing)
                            Slider(value: $draft.gains[i], in: -12...12, step: 0.5)
                            Text(db(draft.gains[i])).font(.caption.monospacedDigit()).frame(width: 44, alignment: .trailing)
                        }.listRowBackground(Color(white: 0.10))
                    }
                    Button("Poner todo en 0") { draft.gains = Array(repeating: 0, count: 10); Haptics.tap() }.listRowBackground(Color(white: 0.10))
                }
                Section("Más ajustes") {
                    VStack(alignment: .leading) {
                        HStack { Text("Ganancia previa"); Spacer(); Text(db(draft.preamp) + " dB").monospacedDigit().foregroundStyle(.secondary) }
                        Slider(value: $draft.preamp, in: -12...12, step: 0.5)
                    }.listRowBackground(Color(white: 0.10))
                    VStack(alignment: .leading) {
                        HStack { Text("Refuerzo de graves"); Spacer(); Text(db(draft.bass) + " dB").monospacedDigit().foregroundStyle(.secondary) }
                        Slider(value: $draft.bass, in: 0...9, step: 0.5)
                    }.listRowBackground(Color(white: 0.10))
                    VStack(alignment: .leading) {
                        HStack { Text("Refuerzo de agudos"); Spacer(); Text(db(draft.treble) + " dB").monospacedDigit().foregroundStyle(.secondary) }
                        Slider(value: $draft.treble, in: 0...9, step: 0.5)
                    }.listRowBackground(Color(white: 0.10))
                }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Color.black)
            .navigationTitle(isNew ? L("Preset nuevo") : L("Editar preset")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("Guardar") { onSave(draft); dismiss() }.bold() }
            }
        }
        .presentationDetents([.large]).preferredColorScheme(.dark)
    }
}

/// 2.6.5: sleep timer (minutes, or at the end of the song) and the night sound that follows.
struct SleepTimerSheet: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var ambient = AmbientPlayer.shared
    let accent: Color
    @Environment(\.dismiss) private var dismiss
    @State private var custom = ""
    private let options = [5, 10, 15, 20, 30, 45, 60, 90, 120]
    private let soundMinutes = [10, 20, 30, 45, 60, 90, 120, 180]
    private var active: Bool { library.sleepEndsAt != nil || library.sleepAfterSong || library.ambientEndsAt != nil }
    private func minutesText(_ m: Int) -> String { m >= 60 && m % 60 == 0 ? "\(m / 60) h" : "\(m) min" }
    var body: some View {
        NavigationStack {
            List {
                if active {
                    Section("Activo") {
                        if library.sleepFading {
                            Label("Bajando el volumen poco a poco…", systemImage: "speaker.wave.1.fill").foregroundStyle(.secondary).listRowBackground(Color(white: 0.10))
                        }
                        if let end = library.sleepEndsAt {
                            HStack { Label("La música se detiene en", systemImage: "moon.zzz.fill"); Spacer(); Text(end, style: .timer).monospacedDigit().foregroundStyle(.secondary) }
                                .listRowBackground(Color(white: 0.10))
                        }
                        if library.sleepAfterSong {
                            Label("La música se detiene al acabar esta canción", systemImage: "moon.zzz.fill").listRowBackground(Color(white: 0.10))
                        }
                        if let end = library.ambientEndsAt, let kind = ambient.current {
                            HStack { Label(kind.title, systemImage: kind.icon); Spacer(); Text(end, style: .timer).monospacedDigit().foregroundStyle(.secondary) }
                                .listRowBackground(Color(white: 0.10))
                        }
                        Button(role: .destructive) { library.cancelSleepTimer(); Haptics.warning() } label: { Label("Desactivar todo", systemImage: "xmark.circle") }
                            .listRowBackground(Color(white: 0.10))
                    }
                }
                Section("La música se detiene en") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
                        ForEach(options, id: \.self) { minutes in
                            Button { library.startSleepTimer(minutes: minutes) } label: {
                                Text(minutesText(minutes)).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                                    .background(accent.opacity(0.16), in: Capsule())
                            }.buttonStyle(.plain)
                        }
                    }.listRowBackground(Color(white: 0.10))
                    Button { library.startSleepAfterSong() } label: { Label("Al acabar esta canción", systemImage: "music.note") }
                        .listRowBackground(Color(white: 0.10))
                    HStack {
                        TextField("Otro tiempo (minutos)", text: $custom).keyboardType(.numberPad)
                        Button("Activar") {
                            if let minutes = Int(custom), minutes > 0 { library.startSleepTimer(minutes: minutes); custom = "" }
                        }.disabled(Int(custom) == nil)
                    }.listRowBackground(Color(white: 0.10))
                }
                Section {
                    Picker("Bajar el volumen al final", selection: $library.sleepFadeSeconds) {
                        Text("15 s").tag(15)
                        Text("30 s").tag(30)
                        Text("1 min").tag(60)
                    }.listRowBackground(Color(white: 0.10))
                } header: { Text("Bajada de volumen") } footer: {
                    Text("La música baja poco a poco durante ese tiempo antes de detenerse, en vez de cortar de golpe. También vale para «Al acabar esta canción».")
                }
                Section {
                    Button { Haptics.select(); library.sleepAmbient = nil } label: {
                        HStack { Label("Sin sonido", systemImage: "speaker.slash"); Spacer(); if library.sleepAmbient == nil { Image(systemName: "checkmark").foregroundStyle(accent) } }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).listRowBackground(Color(white: 0.10))
                    ForEach(SleepAmbient.allCases) { kind in
                        HStack(spacing: 12) {
                            Button { Haptics.select(); library.sleepAmbient = kind } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: kind.icon).frame(width: 28).foregroundStyle(accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(kind.title).foregroundStyle(.primary)
                                        Text(kind.detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    if library.sleepAmbient == kind { Image(systemName: "checkmark").foregroundStyle(accent) }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button { Haptics.tap(); ambient.togglePreview(kind) } label: {
                                Image(systemName: ambient.current == kind ? "stop.circle.fill" : "play.circle").font(.title2).foregroundStyle(accent).frame(width: 40, height: 40)
                            }.buttonStyle(.plain).accessibilityLabel(L("Probar sonido"))
                        }.listRowBackground(Color(white: 0.10))
                    }
                    if library.sleepAmbient != nil {
                        Picker("El sonido dura", selection: $library.sleepAmbientMinutes) {
                            ForEach(soundMinutes, id: \.self) { Text(minutesText($0)).tag($0) }
                        }.listRowBackground(Color(white: 0.10))
                        Button { library.playNightSoundNow(); Haptics.success() } label: { Label("Poner el sonido ahora (sin música)", systemImage: "play.fill") }
                            .listRowBackground(Color(white: 0.10))
                    }
                } header: { Text("Después, un sonido de noche") } footer: {
                    Text("Empieza cuando la música se detiene y se apaga solo con un fundido. Se genera en el iPhone: no usa archivos ni internet. Si das a reproducir música, el sonido se para.")
                }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Color.black)
            .navigationTitle("Temporizador").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Listo") { dismiss() } } }
            .onDisappear { if library.ambientEndsAt == nil { ambient.stop(fadeOut: 0.5) } }
        }
    }
}

/// Tells its content whether a live radio is the active source (only this small view observes the radio player).
struct RadioPresence<Content: View>: View {
    @ObservedObject private var radio = RadioPlayer.shared
    @ViewBuilder let content: (Bool) -> Content
    var body: some View { content(radio.isActive) }
}

/// 3.2.4 (petición suya): sección «Por la letra» de Buscar. Observa SOLO LyricsStore y recalcula
/// cuando cambian las letras guardadas (índice con revisión propia); sin letra descargada no hay fila.
private struct BuscarLyricsSection: View {
    @ObservedObject private var store = LyricsStore.shared
    let library: MusicLibrary
    let query: String
    let excluding: Set<UUID>
    let accent: Color
    let play: (Song, [Song]) -> Void
    var body: some View {
        let hits = store.lyricHits(query, library: library, excluding: excluding)
        if !hits.isEmpty {
            Section {
                ForEach(Array(hits.prefix(5).enumerated()), id: \.element.song.id) { _, hit in
                    Button { play(hit.song, hits.map { $0.song }) } label: {
                        HStack(spacing: 12) {
                            CoverView(image: library.artwork[hit.song.id], size: 48, accent: accent)
                            VStack(alignment: .leading, spacing: 3) {
                                explicitTitle(hit.song).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(L("Se parece la letra a «") + hit.line + L("»")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.padding(.vertical, 4)
                    }.rowCanvas()
                }
            } header: { Text(L("Por la letra")) }.headerProminence(.increased)
        }
    }
}

/// Márgenes seguros de la ventana principal: en iOS los reales; en Mac no hay muesca ni isla (0).
func platformSafeTop() -> CGFloat {
    #if os(iOS)
    (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first(where: { $0.isKeyWindow })?.safeAreaInsets.top ?? 0
    #else
    0
    #endif
}
func platformSafeBottom() -> CGFloat {
    #if os(iOS)
    (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first(where: { $0.isKeyWindow })?.safeAreaInsets.bottom ?? 0
    #else
    0
    #endif
}


// MARK: - Musyx Lab 0.1.0: vista de importación de playlists por enlace
struct PlaylistImportView: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @State private var link = ""
    @State private var loading = false
    @State private var importError: String?
    @State private var result: (name: String, matched: [Song], missing: [ImportedTrack])?
    @State private var created = false
    @State private var searchingOnline = false
    @State private var onlineProgress = ""
    var body: some View {
        List {
            Section {
                TextField("Pega el enlace de la playlist", text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .listRowBackground(Color(white: 0.11))
                Button {
                    Task { await run() }
                } label: {
                    HStack {
                        if loading { ProgressView() }
                        Text(loading ? "Buscando canciones…" : "Buscar canciones")
                    }
                }.disabled(loading || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .listRowBackground(Color(white: 0.11))
            } header: { Text("Importar playlist") } footer: {
                Text("Vale con listas PÚBLICAS de Spotify o de Apple Music (Compartir > Copiar enlace). Se crea una playlist en Musyx con las canciones que YA tienes; las que falten salen abajo para buscarlas en YouTube Music. No se usa tu cuenta de Spotify ni de Apple y no se sube nada tuyo. Ojo: el enlace público de Spotify solo deja leer las 100 primeras canciones de la lista.")
            }
            if let importError {
                Section { Text(importError).foregroundStyle(.red).listRowBackground(Color(white: 0.11)) }
            }
            if let result {
                Section {
                    if created {
                        Text("Playlist «\(result.name)» creada con \(result.matched.count) canciones.").listRowBackground(Color(white: 0.11))
                    } else {
                        Button {
                            if library.createImportedPlaylist(name: result.name, songIDs: result.matched.map(\.id)) { created = true }
                        } label: {
                            Label("Crear playlist con \(result.matched.count) canciones", systemImage: "plus.rectangle.on.folder")
                        }.disabled(result.matched.isEmpty).listRowBackground(Color(white: 0.11))
                    }
                } header: { Text("En tu biblioteca: \(result.matched.count)") }
                if !result.missing.isEmpty {
                    Section {
                        if !created {
                            Button {
                                Task { await completeOnline() }
                            } label: {
                                HStack {
                                    if searchingOnline { ProgressView() }
                                    Text(searchingOnline ? onlineProgress : "Buscar las \(result.missing.count) que faltan en YouTube Music")
                                }
                            }.disabled(searchingOnline).listRowBackground(Color(white: 0.11))
                        }
                        ForEach(result.missing, id: \.self) { track in
                            VStack(alignment: .leading) {
                                Text(track.title)
                                if !track.artist.isEmpty { Text(track.artist).font(.caption).foregroundStyle(.secondary) }
                            }.listRowBackground(Color(white: 0.11))
                        }
                    } header: { Text("No están en tu biblioteca: \(result.missing.count)") } footer: {
                        Text("«Buscar en YouTube Music» las añade como canciones Online: suenan por streaming, sin descargar y sin cuenta de Google (se comprueban de 4 en 4 en paralelo y las que fallan se reintentan con otra búsqueda; si aun así queda alguna es que no se encontró con seguridad). También puedes descargarlas tú y volver a importar el enlace.")
                    }
                }
            }
        }.listStyle(.insetGrouped).scrollContentBackground(.hidden).background(night).navigationTitle("Importar playlist").tint(accent)
    }
    /// Lab 0.5.0 (petición suya: todas las canciones y más rápido): busca en YouTube (sin cuenta)
    /// las pistas que no estaban en la biblioteca y guarda las encontradas como canciones Online.
    /// Antes: de una en una, con pausa y máximo 30 por tanda. Ahora: búsquedas de 4 en 4 en
    /// paralelo, TODAS las que falten en una sola pasada, y cada pista que no encaja a la primera
    /// se reintenta con una búsqueda más amplia (título limpio, sin «(feat. …)»). La biblioteca se
    /// toca solo al final, en orden, como antes. Si aun así queda alguna, es que no se encontró
    /// con seguridad: nunca se añade una coincidencia dudosa.
    private func completeOnline() async {
        guard var current = result else { return }
        searchingOnline = true
        defer { searchingOnline = false; onlineProgress = "" }
        let pending = current.missing
        var picks: [Int: OnlineTrack] = [:]
        var done = 0
        onlineProgress = "Buscando 0/\(pending.count)…"
        await withTaskGroup(of: (Int, OnlineTrack?).self) { group in
            var nextIndex = 0
            while nextIndex < pending.count, nextIndex < 4 {
                let index = nextIndex; nextIndex += 1
                group.addTask { (index, await Self.matchOnline(pending[index])) }
            }
            var launched = nextIndex
            while let (index, pick) = await group.next() {
                done += 1
                onlineProgress = "Buscando \(done)/\(pending.count)…"
                if let pick { picks[index] = pick }
                if launched < pending.count {
                    let newIndex = launched; launched += 1
                    group.addTask { (newIndex, await Self.matchOnline(pending[newIndex])) }
                }
            }
        }
        var stillMissing: [ImportedTrack] = []
        for (index, track) in pending.enumerated() {
            guard let pick = picks[index] else { stillMissing.append(track); continue }
            let key = MusicLibrary.downloadKey(pick)
            if let existing = library.songs.first(where: { ($0.downloadedKey ?? $0.onlineTrack.map(MusicLibrary.downloadKey)) == key }) {
                current.matched.append(existing)
            } else {
                library.saveOnline(pick, checkDuplicates: false)
                if let saved = library.songs.first(where: { $0.onlineTrack.map(MusicLibrary.downloadKey) == key }) {
                    current.matched.append(saved)
                } else { stillMissing.append(track) }
            }
        }
        current.missing = stillMissing
        result = current
    }
    /// Búsqueda online de UNA pista importada: primero «título artista»; si no hay coincidencia
    /// segura, otra pasada con el título limpio (sin «(feat. …)» ni corchetes), que a veces es lo
    /// que estropea la búsqueda. Devuelve nil si no hay coincidencia con confianza.
    private static func matchOnline(_ track: ImportedTrack) async -> OnlineTrack? {
        let primary = track.artist.isEmpty ? track.title : track.title + " " + track.artist
        if let results = try? await OnlineCatalog.shared.searchSongsAndVideos(primary, source: .youtube),
           let pick = OnlineTrackMatcher.pick(track, in: results) { return pick }
        let cleanTitle = track.title
            .replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(feat\.?|featuring|con)\s+.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, cleanTitle != track.title else { return nil }
        let relaxed = track.artist.isEmpty ? cleanTitle : cleanTitle + " " + track.artist
        guard let results = try? await OnlineCatalog.shared.searchSongsAndVideos(relaxed, source: .youtube) else { return nil }
        return OnlineTrackMatcher.pick(track, in: results)
    }
    private func run() async {
        loading = true; importError = nil; result = nil; created = false
        do {
            let imported = try await PlaylistImporter.fetch(link)
            let songs = library.songs
            var matched: [Song] = []
            var missing: [ImportedTrack] = []
            for track in imported.tracks {
                if let song = TrackMatcher.match(track, in: songs) { matched.append(song) } else { missing.append(track) }
            }
            result = (imported.name, matched, missing)
        } catch {
            importError = error.localizedDescription
        }
        loading = false
    }
}

// MARK: - Cuenta Musyx Lab 0.6
@MainActor final class MusyxProfileImage: ObservableObject {
    static let shared = MusyxProfileImage()
    @Published private(set) var image: UIImage?
    private var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("musyx-profile-avatar.jpg")
    }
    private init() { if let data = try? Data(contentsOf: url) { image = ArtworkImage.load(data: data, maxPixel: 240) } }
    func save(_ data: Data) throws {
        guard data.count <= 20_000_000, let source = ArtworkImage.load(data: data, maxPixel: 240), let jpeg = source.jpegData(compressionQuality: 0.85) else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try jpeg.write(to: url, options: .atomic)
        #endif
        image = source
    }
    func remove() { try? FileManager.default.removeItem(at: url); image = nil }
}
struct MusyxAccountAvatar: View {
    @ObservedObject private var profile = MusyxProfileImage.shared
    var size: CGFloat = 34
    let accent: Color
    var body: some View {
        Group {
            if let image = profile.image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: "person.crop.circle.fill").resizable().scaledToFit().foregroundStyle(accent) }
        }.frame(width: size, height: size).clipShape(Circle())
            .overlay(Circle().stroke(accent.opacity(0.4), lineWidth: 1)).accessibilityHidden(true)
    }
}
/// 0.6.1 (pedido suyo): Cuenta por «mini ventanitas» — tarjetas como en la referencia de
/// «Cuenta de Apple», donde cada fila abre su propia pantalla u hoja (no todo el formulario
/// metido en tarjetas compactas). Mismas funciones que antes.
struct MusyxAccountCenter: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @ObservedObject private var profile = MusyxProfileImage.shared
    @ObservedObject private var account = MusyxAccount.shared
    @State private var photo: PhotosPickerItem?
    @State private var photoError: String?
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 20))
    }
    private var cardDivider: some View { Divider().overlay(Color.white.opacity(0.08)) }
    private func row<Destination: View>(_ title: String, _ symbol: String, subtitle: String? = nil, @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination().miniPlayerInset() } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.body).foregroundStyle(accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }.padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                card {
                    HStack(spacing: 16) {
                        MusyxAccountAvatar(size: 64, accent: accent)
                        VStack(alignment: .leading, spacing: 4) {
                            // 0.6.2 (pedido suyo: «la cuenta esa de Music falsa»): con sesión se ve
                            // SU nombre de usuario real, no un texto genérico.
                            Text(account.username ?? "Tu cuenta Musyx").font(.title3.weight(.bold))
                            Text(account.userID != nil ? L("Sesión iniciada en Musyx") : "Tu música, tus gustos y tus ajustes").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.padding(.vertical, 10)
                    cardDivider
                    PhotosPicker(selection: $photo, matching: .images) {
                        HStack(spacing: 12) {
                            Image(systemName: "photo").font(.body).foregroundStyle(accent).frame(width: 28)
                            Text("Elegir foto").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }.padding(.vertical, 12).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if profile.image != nil {
                        cardDivider
                        Button(role: .destructive) { profile.remove() } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "trash").font(.body).frame(width: 28)
                                Text("Quitar foto").font(.subheadline.weight(.semibold))
                                Spacer(minLength: 0)
                            }.padding(.vertical, 12).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if let photoError { Text(photoError).font(.caption).foregroundStyle(.secondary).padding(.vertical, 8) }
                }
                card {
                    row("Cuenta y copia", "person.crop.circle.badge.checkmark",
                        subtitle: account.userID != nil ? ("Sesión iniciada: " + (account.username ?? account.userID ?? "")) : "Acceso, copia online y borrado") {
                        MusyxAccountCloudScreen(library: library, accent: accent)
                    }
                }
                card {
                    row("Todos los ajustes", "gearshape") { SettingsView(library: library, accent: accent) }
                    cardDivider
                    row("Ecualizador", "slider.horizontal.3") { EQSettings(library: library) }
                    cardDivider
                    row("Tus gustos y estadísticas", "sparkles") { StatsView(stats: ListeningStats.shared, library: library, accent: accent) }
                }
            }.padding(16)
        }
        .background(night).miniPlayerInset().navigationTitle("Cuenta").navigationBarTitleDisplayMode(.inline).tint(accent)
        .onChange(of: photo) { _, item in
            Task {
                do { if let data = try await item?.loadTransferable(type: Data.self) { try profile.save(data); photoError = nil } }
                catch { photoError = L("No se pudo guardar esta foto. Prueba con otra imagen.") }
            }
        }
    }
}
/// 0.6.2 (pedido suyo: «mejora el diseño de crear una cuenta o iniciar sesión, que es muy cutre»
/// y «necesito ya hacer la mía»): pantalla de acceso con el diseño de la app — logo, campos con
/// icono, botón principal en acento y cambio Crear cuenta / Iniciar sesión. Misma función de
/// siempre (usuario y contraseña con Clerk); no se crea ninguna cuenta sin que la escriba él.
struct MusyxAccountAuthView: View {
    let accent: Color
    @ObservedObject private var account = MusyxAccount.shared
    @State private var username = ""
    @State private var password = ""
    @State private var create = true
    private var canSubmit: Bool {
        !account.busy && account.ready && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }
    private func submit() {
        Task {
            await account.authenticate(username: username, password: password, create: create)
            if account.userID != nil { password = "" }
        }
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 12) {
                    Image(musyxLogoImageName()).resizable().scaledToFit().frame(width: 84, height: 84)
                    Text(create ? "Crea tu cuenta Musyx" : "Inicia sesión en Musyx").font(.title2.weight(.bold)).multilineTextAlignment(.center)
                    Text("Tu copia online, tus ajustes y el Mando en todos tus dispositivos. Entra con tu usuario o tu correo y tu contraseña, o con Google.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding(.top, 30)
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Image(systemName: "person").foregroundStyle(accent).frame(width: 22)
                        TextField("Usuario o correo", text: $username)
                            .textContentType(.username).autocorrectionDisabled().musyxUsernameInput()
                            .disabled(account.busy)
                    }.padding(14).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    HStack(spacing: 12) {
                        Image(systemName: "lock").foregroundStyle(accent).frame(width: 22)
                        SecureField("Contraseña", text: $password)
                            .textContentType(create ? .newPassword : .password)
                            .disabled(account.busy)
                            .onSubmit(submit)
                    }.padding(14).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                }
                Button(action: submit) {
                    HStack(spacing: 8) {
                        Text(create ? L("Crear cuenta") : L("Iniciar sesión")).font(.headline)
                        if account.busy { ProgressView().tint(.black) }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 15)
                    .background(accent, in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(.black)
                }.buttonStyle(.plain).disabled(!canSubmit).opacity(canSubmit ? 1 : 0.45)
                Button { Task { await account.authenticateWithGoogle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "globe")
                        Text("Continuar con Google").font(.headline)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 15)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(.white)
                }.buttonStyle(.plain).disabled(account.busy || !account.ready).opacity(account.busy || !account.ready ? 0.45 : 1)
                Button(create ? "¿Ya tienes cuenta? Inicia sesión" : "¿No tienes cuenta? Créala aquí") {
                    withAnimation(.easeInOut(duration: 0.2)) { create.toggle() }
                }.font(.subheadline.weight(.semibold)).foregroundStyle(accent).disabled(account.busy)
                if let message = account.message {
                    Text(message).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                }
                if !account.ready {
                    Button("Reintentar conexión") { Task { await account.refresh() } }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(accent).disabled(account.busy)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Label("Copia online de canciones y ajustes", systemImage: "icloud")
                    Label("Mando: tus dispositivos conectados", systemImage: "airplayaudio")
                    Label("Guarda la contraseña en Contraseñas de Apple si el sistema te lo ofrece", systemImage: "key")
                }.font(.footnote).foregroundStyle(.secondary)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
            }.padding(20)
        }.background(night)
    }
}
/// 0.6.2: sin sesión se ve la pantalla de acceso diseñada; con sesión, la copia online y el borrado
/// de siempre (sin cambios de función).
struct MusyxAccountCloudScreen: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @ObservedObject private var account = MusyxAccount.shared
    #if os(iOS)
    /// b230: tras entrar con Google en la cuenta, se abre sola la conexión de las canciones.
    @State private var showYTLink = false
    @State private var ytLinked = false
    private func refrescarYTLink() { Task { ytLinked = await OnlineCatalog.youTubeSessionActive() } }
    #endif
    var body: some View {
        Group {
            if account.userID == nil {
                MusyxAccountAuthView(accent: accent)
            } else {
                List { MusyxAccountCloudSection(library: library, accent: accent) }.canvas()
            }
        }
        .miniPlayerInset().navigationTitle("Cuenta y copia").navigationBarTitleDisplayMode(.inline).tint(accent)
        .task { await account.refresh() }
        #if os(iOS)
        .onChange(of: account.justLinkedGoogle) { _, linked in
            guard linked else { return }
            Task {
                if await OnlineCatalog.youTubeSessionActive() { account.justLinkedGoogle = false }
                else { showYTLink = true }
            }
        }
        .sheet(isPresented: $showYTLink, onDismiss: {
            account.justLinkedGoogle = false
            refrescarYTLink()
        }) {
            NavigationStack {
                VStack(spacing: 0) {
                    Text("Último paso para las canciones: inicia aquí la MISMA cuenta de Google. Es una vez y queda solo en este iPhone; desde entonces la cuenta Musyx y el streaming van conectados.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    YouTubeLoginView { refrescarYTLink() }
                }
                .navigationTitle("Canciones con Google").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Listo")) { showYTLink = false } } }
            }
        }
        #endif
    }
}
struct MusyxAccountCloudSection: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @ObservedObject private var account = MusyxAccount.shared
    @StateObject private var cloud = MusyxCloudStore()
    @State private var selection = MusyxCloudSelection()
    @State private var pending: CloudAction?
    private enum CloudAction: String, Identifiable { case upload, restore, delete, support, account; var id: String { rawValue } }
    private var selected: Bool { selection.online || selection.eq || selection.yax || selection.settings || selection.avatar || selection.offline }
    var body: some View {
        Section("Cuenta y copia") {
            if let userID = account.userID {
                Label(account.username ?? userID, systemImage: "person.crop.circle.badge.checkmark").rowCanvas()
                Text("Tu sesión está activa. Tus archivos descargados siguen solo en este dispositivo.")
                    .font(.caption).foregroundStyle(.secondary).rowCanvas()
                if let date = cloud.dateLabel { Text(L("Última copia: ") + date).font(.caption).foregroundStyle(.secondary).rowCanvas() }
                else if cloud.revision != nil { Text("Esta cuenta todavía no tiene una copia online.").font(.caption).foregroundStyle(.secondary).rowCanvas() }
                MusyxCloudCategoryPicker(selection: $selection).disabled(cloud.busy)
                Button("Guardar copia online") { pending = .upload }.disabled(cloud.busy || account.busy || cloud.revision == nil || !selected).rowCanvas()
                Button("Recuperar categorías elegidas") { pending = .restore }.disabled(cloud.busy || account.busy || !cloud.hasSnapshot || !selected).rowCanvas()
                Button("Actualizar estado") { Task { await cloud.inspect() } }.disabled(cloud.busy).rowCanvas()
                if cloud.hasSnapshot { Button("Borrar copia online", role: .destructive) { pending = .delete }.disabled(cloud.busy).rowCanvas() }
                Text("Ayuda: puedes generar un código para permitir leer tu copia online durante una hora. El código caduca en 10 minutos y solo se puede usar una vez. No cambia tu contraseña ni permite escribir o borrar datos.")
                    .font(.caption).foregroundStyle(.secondary).rowCanvas()
                Button("Generar código de ayuda") { pending = .support }.disabled(cloud.busy || !cloud.hasSnapshot).rowCanvas()
                if let code = cloud.supportCode, let expiry = cloud.supportExpires {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        if context.date < expiry {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(code).font(.title2.monospaced().bold()).textSelection(.enabled)
                                Text(L("Caduca: ") + expiry.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                                Text("Compártelo solo si quieres dar ese acceso de ayuda. No se envía automáticamente.").font(.caption).foregroundStyle(.secondary)
                            }
                        } else { Text("Código caducado. Puedes generar otro.").font(.caption).foregroundStyle(.secondary) }
                    }.rowCanvas()
                }
                if cloud.busy { ProgressView().rowCanvas() }
                if let message = cloud.message { Text(message).font(.caption).foregroundStyle(.secondary).rowCanvas() }
                Button("Borrar cuenta definitivamente", role: .destructive) { pending = .account }.disabled(account.busy || cloud.busy).rowCanvas()
                // 0.6.2: el Mando usa esta misma sesión; este dispositivo se quita de su lista
                // ANTES de cerrar la sesión (con el token todavía válido).
                Button("Cerrar sesión", role: .destructive) { Task { await MandoService.shared.signOutDevice(); await account.signOut() } }.disabled(account.busy || cloud.busy).rowCanvas()
            }
            if let message = account.message { Text(message).font(.caption).foregroundStyle(.secondary).rowCanvas() }
            if !account.ready { Button("Reintentar conexión") { Task { await account.refresh() } }.disabled(account.busy).rowCanvas() }
        }.task { await account.refresh(); if account.userID != nil { await cloud.inspect() } }
        .onChange(of: account.userID) { _, userID in
            cloud.reset(); selection = MusyxCloudSelection()
            if userID != nil { Task { await cloud.inspect() } }
        }
        .confirmationDialog(confirmationTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { action in
            switch action {
            case .upload: Button("Guardar copia online") { Task { await cloud.upload(selection, library: library) } }
            case .restore: Button("Recuperar categorías elegidas") { Task { await cloud.restore(selection, library: library) } }
            case .delete: Button("Borrar copia online", role: .destructive) { Task { await cloud.delete() } }
            case .support: Button("Generar código de ayuda") { Task { await cloud.generateSupportCode() } }
            case .account: Button("Borrar cuenta definitivamente", role: .destructive) { Task { await cloud.deleteAccount() } }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { action in
            Text(action == .upload ? L("Se reemplazará la copia online por las categorías marcadas. Lo que desmarques se quitará de la copia online.") : action == .restore ? L("Se combinarán las canciones online y se reemplazarán los ajustes y gustos de las categorías elegidas. No se tocarán archivos descargados.") : action == .delete ? L("Se borrará la copia online de esta cuenta. Este dispositivo conservará sus datos.") : action == .support ? L("El código permite a quien lo reciba vincular acceso de lectura a tu copia durante una hora. Caduca en 10 minutos y solo se puede usar una vez. No se compartirá automáticamente.") : L("Esta acción es irreversible: se eliminarán tu cuenta Musyx y su copia online y se cerrará tu sesión. No podrás recuperarlas. Tus archivos y datos locales no se borrarán. No es lo mismo que borrar solo la copia."))
        }
    }
    private var confirmationTitle: String { L("Confirmar operación") }
}
private extension View {
    @ViewBuilder func musyxUsernameInput() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never)
        #else
        self
        #endif
    }
}

/// Misma selección para subir y para recuperar. Elegir una categoría no inicia una transferencia.
struct MusyxCloudCategoryPicker: View {
    @Binding var selection: MusyxCloudSelection
    var body: some View {
        Toggle("Canciones y guardados online", isOn: $selection.online).rowCanvas()
        Toggle("Ecualizador y versiones", isOn: $selection.eq).rowCanvas()
        Toggle("Gustos y aprendizaje de Yax", isOn: $selection.yax).rowCanvas()
        Toggle("Ajustes de la app", isOn: $selection.settings).rowCanvas()
        // 0.6.3 (punto 2): la copia también lleva la lista de canciones offline (sin audio)
        // y la foto de perfil.
        Toggle("Canciones offline (solo la lista; al restaurar se buscan online)", isOn: $selection.offline).rowCanvas()
        Toggle("Foto de perfil", isOn: $selection.avatar).rowCanvas()
        Text("No incluye archivos descargados, acceso a carpetas ni contraseñas.")
            .font(.caption).foregroundStyle(.secondary).rowCanvas()
    }
}


/// 4.0.0 build 3: al abrir las letras los controles bajan y se esconden dejando el alto a las letras;
/// al cerrarlas suben de nuevo. Con «reducir movimiento» solo se desvanecen.
struct LyricsControlsHide: ViewModifier {
    let hidden: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotionSystem
    @Environment(\.appReduceMotion) private var reduceMotionApp
    /// 4.0.0 b183: el ajuste propio (Ajustes > Accesibilidad) se suma al de iOS.
    private var reduceMotion: Bool { reduceMotionSystem || reduceMotionApp }
    func body(content: Content) -> some View {
        content
            .opacity(hidden ? 0 : 1)
            .offset(y: hidden && !reduceMotion ? 90 : 0)
            .frame(height: hidden ? 0 : nil)
            .clipped()
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.5), value: hidden)
    }
}

/// 4.0.0 build 5: progreso, controles y volumen bajan y se desvanecen tras unos segundos con las letras abiertas (sin cambiar el
/// alto de nada, así las letras no saltan); al mover las letras vuelven a subir. No quita ningún botón: solo los desplaza.
struct IdleControlsHKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}
struct LyricsIdleDown: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        content
            .offset(y: hidden ? 140 : 0)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
    }
}

#if os(iOS)
/// b228 (petición suya del 9 dic): vista web del sistema donde ÉL inicia sesión de Google para
/// YouTube. La contraseña la escribe en la página de Google: la app nunca la ve, la pide ni la
/// guarda. La sesión queda solo en este iPhone (cookies del almacén web de la app).
struct YouTubeLoginView: UIViewRepresentable {
    var onNavigate: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onNavigate: onNavigate) }
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.navigationDelegate = context.coordinator
        // b232: sin uiDelegate, los window.open del login de Google se tragaban el toque y la página
        // rebotaba (otra forma de «te metes y se sale de la pantalla»); y los enlaces a apps externas
        // (esquemas no-http) intentaban navegar y fallaban. Ahora se cargan aquí mismo o se ignoran.
        web.uiDelegate = context.coordinator
        web.customUserAgent = OnlineCatalog.webUA
        web.load(URLRequest(url: URL(string: "https://m.youtube.com")!))
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onNavigate: () -> Void
        init(onNavigate: @escaping () -> Void) { self.onNavigate = onNavigate }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onNavigate() }
        /// window.open / target=_blank (el flujo de Google los usa): se abren en esta misma vista.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url, navigationAction.targetFrame == nil { webView.load(URLRequest(url: url)) }
            return nil
        }
        /// Esquemas que no son web (abrir la app de YouTube, mailto, intent://...): se cancelan en
        /// silencio para que no saquen a nadie de la pantalla ni rompan la navegación.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let scheme = navigationAction.request.url?.scheme?.lowercased(), scheme != "http", scheme != "https", scheme != "about" {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
#endif


