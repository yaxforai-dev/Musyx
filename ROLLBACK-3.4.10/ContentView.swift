import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import PhotosUI
import AVKit
import Combine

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

enum Accent: String, CaseIterable {
    case purple, pink, blue, mint, orange, white, ivory
    var label: String {
        switch self { case .purple: return "Morado"; case .pink: return "Rosa"; case .blue: return "Azul"; case .mint: return "Menta"; case .orange: return "Naranja"; case .white: return "Blanco"; case .ivory: return "Marfil" }
    }
    var onAccent: Color { (self == .white || self == .ivory) ? .black : .white }
    var color: Color {
        switch self { case .purple: return Color(red: 0.69, green: 0.48, blue: 1)
        case .pink: return Color(red: 1, green: 0.18, blue: 0.33); case .blue: return Color(red: 0.35, green: 0.65, blue: 1)
        case .mint: return .mint; case .orange: return .orange; case .white: return .white
        case .ivory: return Color(red: 0.93, green: 0.86, blue: 0.68) }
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
                        Image("AboutLogo").resizable().scaledToFit().frame(width: 84, height: 84)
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
extension View { func offlineLoading() -> some View { modifier(OfflineLoadingOverlay()) } }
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
    case inicio, biblioteca, importar, mas, buscar
    var id: String { rawValue }
    var title: String {
        switch self {
        case .inicio: return L("Inicio")
        case .biblioteca: return L("Biblioteca")
        case .importar: return L("Radios")
        case .mas: return L("Más")
        case .buscar: return L("Buscar")
        }
    }
    var icon: String {
        switch self {
        case .inicio: return "house.fill"
        case .biblioteca: return "square.stack"
        case .importar: return "dot.radiowaves.left.and.right"
        case .mas: return "ellipsis"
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @AppStorage("accent") private var accentName = Accent.ivory.rawValue
    @State private var selectedTab = "inicio"
    @State private var navigationRevision: [String: Int] = [:]
    @State private var buscarFocusTrigger = 0
    @State private var didSelectStart = false
    /// 3.0.3 Beta 2: cartel de arranque «Cargando canciones…» hasta que la preparación real termina (bootPrepare).
    @State private var bootReady = false
    /// 3.2 beta 2: always on; Streaming has no separate section and cannot be hidden from Inicio.
    private let streamingIntegrated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sort.albums") private var albumSort = LibrarySort.az.rawValue
    @AppStorage("sort.artists") private var artistSort = LibrarySort.az.rawValue
    /// 3.0.0 Alpha 11.7: modo Cuadrícula/Lista de Álbumes y Artistas (opción de la referencia).
    @AppStorage("view.albumsGrid") private var albumsGrid = false
    @AppStorage("view.artistsGrid") private var artistsGrid = false
    @AppStorage("sort.playlists") private var playlistSort = LibrarySort.oldest.rawValue
    @State private var importer = false
    @State private var playerPresentation = PlayerPresentationState()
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
    private var accent: Color { Accent.ivory.color }
    private var motion: Animation? { reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.9) }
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
                                CoverView(image: library.playlistThumbnail(for: list.id), size: 52, accent: accent)
                                Text(list.name).font(.headline).lineLimit(1)
                            }.padding(.vertical, 6).padding(.trailing, indexPad(playlistSort))
                        }.rowCanvas().contextMenu {
                            Button("Editar playlist", systemImage: "pencil") { editingList = list }
                            let listPin = BiblioPin(kind: .playlist, value: list.id.uuidString)
                            Button { Haptics.tap(); BiblioPins.toggle(listPin) } label: {
                                Label(BiblioPins.contains(listPin) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: BiblioPins.contains(listPin) ? "pin.slash" : "pin")
                            }
                        } preview: {
                            previewCard(image: library.playlistThumbnail(for: list.id), round: false, title: list.name, subtitle: LF("%lld canciones", list.songIDs.count), third: nil)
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
    /// Más now has one destination. Existing tools live inside Ajustes, not removed.
    private var moreScreen: some View {
        List {
            NavigationLink { tabRoot(.settings) } label: {
                Label(L("Ajustes"), systemImage: "gearshape")
                    .padding(.vertical, 6)
            }.listRowBackground(Color(white: 0.11))
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(night)
        .navigationTitle(L("Más"))
        .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
    }
    @State private var globalSearch = ""
    @State private var genreRoute: String?
    @State private var buscarHitsCache = BuscarHitsCache()
    /// 3.0.0 Alpha 11 (nuevo diseño): las cinco secciones fijas de la barra.
    @ViewBuilder private func mainTabRoot(_ tab: MainTab) -> some View {
        switch tab {
        case .inicio: inicioScreen
        case .biblioteca: bibliotecaScreen
        case .importar: radioScreen
        case .mas: moreScreen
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
                        Button { Haptics.select(); library.play(song, in: list); openPlayer() } label: {
                            HStack(spacing: 10) {
                                CoverView(image: library.artwork[song.id], size: 52, accent: accent)
                                Text(song.displayTitle).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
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
            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: UnitPoint(x: 0.5, y: 0.45), endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Hecho para ti")).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(accent).textCase(.uppercase)
                Text(card.title).font(.system(size: 26, weight: .bold)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7)
                Text(homeArtistLine(card.songs, max: 8)).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
            }.padding(16).padding(.trailing, 64)
        }
        .containerRelativeFrame(.horizontal) { width, _ in width * 0.80 }
        .aspectRatio(1.09, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .contentShape(RoundedRectangle(cornerRadius: 22))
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
            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: UnitPoint(x: 0.5, y: 0.45), endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Hecho para ti")).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(accent).textCase(.uppercase)
                Text(title).font(.system(size: 26, weight: .bold)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7)
                Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
            }.padding(16)
        }
        .containerRelativeFrame(.horizontal) { width, _ in width * 0.80 }
        .aspectRatio(1.09, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .contentShape(RoundedRectangle(cornerRadius: 22))
    }
    /// 3.0.0 Beta 2 (build 70): tarjeta de vista previa al mantener pulsado — la misma presentación
    /// que la de las canciones (portada grande + datos), para álbumes, artistas, listas y tarjetas de
    /// Inicio. Se construye BAJO DEMANDA (solo al mantener pulsado), nunca por fila al pintar.
    /// 3.2 beta 3: Apple Music-style rail of large covers (cover, title, artist). Presentation only: same songs, same play/queue actions.
    private func homeCoverRail(_ songs: [Song], in list: [Song]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(songs) { song in
                    Button { Haptics.select(); library.play(song, in: list); openPlayer() } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CoverView(image: library.artwork[song.id], size: 150, accent: accent)
                            Text(song.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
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
    @ViewBuilder private func previewCard(image: UIImage?, round: Bool, title: String, subtitle: String, third: String?) -> some View {
        HStack(spacing: 14) {
            CoverView(image: image, size: 120, accent: accent, round: round)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline.weight(.semibold)).lineLimit(2)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let third { Text(third).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }.padding(14).frame(width: 330)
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
            Button { Haptics.select(); library.play(song, in: list); openPlayer() } label: {
                HStack(spacing: 12) {
                    CoverView(image: library.artwork[song.id], size: 52, accent: accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(MusixPressStyle())
            Menu {
                // 3.0.0 Alpha 11.7: Favorito primero, como en el menú de la referencia.
                Button(song.favorite == true ? L("Quitar favorito") : L("Favorito"), systemImage: song.favorite == true ? "star.fill" : "star") { library.toggleFavorite(song) }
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
            Button(song.favorite == true ? L("Quitar favorito") : L("Favorito"), systemImage: song.favorite == true ? "star.fill" : "star") { library.toggleFavorite(song) }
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
    private var inicioScreen: some View {
        IntegratedHomeObserver { catalog in inicioContent(catalog) }
    }
    private func inicioContent(_ streamingHome: IntegratedStreamingCatalog) -> some View {
        let recent = library.homeHistory
        let stats = ListeningStats.shared
        let statsKey = ListeningStats.enabled ? Int(stats.totalSeconds) : -1
        if homeInputsCache.revision != library.songsRevision || homeInputsCache.statsKey != statsKey {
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
            homeInputsCache.revision = library.songsRevision
            homeInputsCache.statsKey = statsKey
        }
        let favorites = homeInputsCache.favorites
        let top = homeInputsCache.top
        let neverPlayed = homeInputsCache.neverPlayed
        let novedades = Array(library.songs.suffix(25).reversed())
        // 3.0.0 Beta 2 (build 68): álbumes de los artistas que más escuchas y un mix diario personal,
        // con los datos REALES de ListeningStats y tu biblioteca. Sin IA, sin servidor y sin red; si no
        // hay escuchas todavía, no se muestra nada (igual que las tarjetas de arriba). El cálculo va
        // cacheado (HomeRecsCache): no se repite en cada render, solo cuando cambia algo de verdad.
        let dayStamp = Int(Date().timeIntervalSince1970 / 86400)
        let statsTracks = ListeningStats.enabled ? ListeningStats.shared.tracks.count : -1
        let statsSeconds = ListeningStats.enabled ? Int(ListeningStats.shared.totalSeconds) : -1
        if homeRecsCache.revision != library.songsRevision || homeRecsCache.day != dayStamp
            || homeRecsCache.statsTracks != statsTracks || homeRecsCache.statsSeconds != statsSeconds {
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
            }
            homeRecsCache.revision = library.songsRevision
            homeRecsCache.day = dayStamp
            homeRecsCache.statsTracks = statsTracks
            homeRecsCache.statsSeconds = statsSeconds
            homeRecsCache.albumRecs = newRecs
            homeRecsCache.dailyMix = newMix
        }
        let albumRecs = homeRecsCache.albumRecs
        let dailyMix = homeRecsCache.dailyMix
        var cards: [RecCard] = []
        // 3.0.0 Alpha 11.4: brillo opaco derivado del Marfil (sin opacity): el translucido dejaba ver Inicio
		// detras del destino y lavaba la tarjeta; el molde lleva color medio opaco y texto blanco.
		if !novedades.isEmpty { cards.append(RecCard(id: "novedades", title: L("Novedades en la biblioteca"), songs: novedades, colors: [Color(red: 0.62, green: 0.58, blue: 0.46), Color(white: 0.16)])) }
        if !top.isEmpty { cards.append(RecCard(id: "top", title: L("Tus más escuchadas"), songs: top, colors: [Color(hue: 0.62, saturation: 0.28, brightness: 0.55), Color(white: 0.14)])) }
        if !neverPlayed.isEmpty { cards.append(RecCard(id: "nunca", title: L("Nunca reproducidas"), songs: Array(neverPlayed.prefix(25)), colors: [Color(hue: 0.36, saturation: 0.30, brightness: 0.45), Color(white: 0.14)])) }
        // El mix diario es una tarjeta más de «Recomendado para ti» (misma fila que las demás).
        if !dailyMix.isEmpty { cards.append(RecCard(id: "mixdiario", title: L("Tu mix de hoy"), songs: dailyMix, colors: [Color(hue: 0.09, saturation: 0.35, brightness: 0.55), Color(white: 0.14)])) }
        let hidden = homeHidden
        return ScrollView {
            // 3.2 beta 4: LazyVStack — las secciones fuera de pantalla no se construyen hasta hacer scroll.
            // Antes TODO Inicio (secciones locales + streaming, cientos de vistas) se construía de golpe en cada
            // publicación, justo cuando el usuario cambia de pestaña. Mismo diseño, menos trabajo por frame.
            LazyVStack(alignment: .leading, spacing: 30) {
                // 3.2 beta 4: saludo según la hora del día, como en la referencia (Spotify), encima de los accesos rápidos.
                Text(homeGreeting).font(.title2.weight(.bold)).padding(.horizontal, 16)
                // 3.2 beta: cabecera de Inicio estilo Spotify: accesos rápidos (pastillas) y rejilla de 2 columnas con lo último que escuchaste.
                homeQuickAccess(recent: recent, favorites: favorites, fallback: novedades)
                ForEach(homeOrder) { section in
                    if !hidden.contains(section) {
                        switch section {
                        case .recomendado:
                            if !cards.isEmpty || (streamingIntegrated && (!streamingHome.tracks.isEmpty || !streamingHome.albums.isEmpty)) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(L("Recomendado para ti")).font(.title2.weight(.bold)).padding(.horizontal, 16)
                                    // 3.2 beta 5: raíl editorial paginado — una tarjeta casi a todo lo ancho y la siguiente
                                    // asoma. Las sugerencias de streaming van INTERCALADAS en el mismo raíl con la misma
                                    // tarjeta editorial (requisito de integración conservado: no son un bloque aparte).
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        LazyHStack(alignment: .top, spacing: 14) {
                                            ForEach(0..<max(cards.count, streamingIntegrated ? min(3, max(streamingHome.tracks.count, streamingHome.albums.count)) : 0), id: \.self) { index in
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
                                                if streamingIntegrated {
                                                    if index < streamingHome.albums.count {
                                                        let album = streamingHome.albums[index]
                                                        NavigationLink { ArtistAlbumScreen(library: library, album: album, accent: accent, channel: nil) } label: {
                                                            streamHero(title: album.title, subtitle: album.artist, artwork: album.artworkURL)
                                                        }.buttonStyle(MusixPressStyle())
                                                    }
                                                    if index < streamingHome.tracks.count {
                                                        let track = streamingHome.tracks[index]
                                                        Button { library.startOnline(track, list: streamingHome.tracks); openPlayer() } label: {
                                                            streamHero(title: track.title, subtitle: track.artist, artwork: track.artworkURL)
                                                        }.buttonStyle(MusixPressStyle()).contextMenu { StreamingTrackActions(library: library, track: track) }
                                                    }
                                                }
                                            }
                                        }
                                        .scrollTargetLayout()
                                        .padding(.horizontal, 16)
                                    }
                                    .scrollTargetBehavior(.viewAligned)
                                }
                            }
                        case .recientes:
                            if !recent.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    NavigationLink {
                                        SmartListScreen(library: library, title: L("Canciones reproducidas recientemente"), symbol: "arrow.counterclockwise", songs: recent, accent: accent,
                                                        openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                    } label: { homeHeader(L("Reproducido recientemente")).foregroundStyle(.primary) }
                                    NavigationLink {
                                        SmartListScreen(library: library, title: L("Canciones reproducidas recientemente"), symbol: "arrow.counterclockwise", songs: recent, accent: accent,
                                                        openPlayer: openPlayer, delete: { pendingDelete = $0 })
                                    } label: {
                                        homeTile("arrow.counterclockwise", L("Canciones reproducidas recientemente"), L("Lista") + " · " + LF("%lld canciones", recent.count))
                                    }.buttonStyle(MusixPressStyle()).padding(.horizontal, 16)
                                    homeCoverRail(Array(recent.prefix(15)), in: recent)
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
                            HomeSongPages(library: library, accent: accent, title: "Canciones para ti", local: Array(novedades.prefix(9)), online: Array(streamingHome.tracks.prefix(12)), openPlayer: openPlayer)
                        }
                        // 3.0.0 Beta 2 (build 68): los álbumes recomendados van MÁS ABAJO y con tarjeta normal
                        // (portada + título + artista, como en Biblioteca), pedido del usuario; datos del
                        // HomeRecsCache (no se recalcula por render).
                        if !albumRecs.isEmpty || (streamingIntegrated && !streamingHome.albums.isEmpty) {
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
                                                let albumSongs = library.songs.filter { $0.albumGroupKey == rec.key }
                                                Button { Haptics.select(); library.shuffle = false; if let first = albumSongs.first { library.play(first, in: albumSongs) } } label: { Label("Reproducir", systemImage: "play.fill") }
                                                Button { Haptics.tap(); BiblioPins.toggle(albumPin) } label: {
                                                    Label(BiblioPins.contains(albumPin) ? L("Dejar de fijar") : L("Fijar en Biblioteca"), systemImage: BiblioPins.contains(albumPin) ? "pin.slash" : "pin")
                                                }
                                            } preview: {
                                                previewCard(image: rec.artworkSong.flatMap { library.artwork[$0.id] }, round: false, title: rec.album, subtitle: rec.artist, third: nil)
                                            }
                                        }
                                        if streamingIntegrated {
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
                if streamingIntegrated {
                    HomeStreamingExplore(library: library, accent: accent, openPlayer: openPlayer)
                    if streamingHome.tracks.count > 12 {
                        HomeSongPages(library: library, accent: accent, title: "Más por descubrir", local: Array(neverPlayed.prefix(6)), online: Array(streamingHome.tracks.dropFirst(12).prefix(18)), openPlayer: openPlayer)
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
        .task(id: "\(streamingIntegrated)|\(library.songsRevision)") {
            guard streamingIntegrated else { streamingHome.cancelDiscovery(); return }
            // 3.2 beta 2: let the screen and the tab bar settle before the network and decoding work starts.
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            let names = library.songs.reversed().flatMap { ArtistCredit.names($0.displayArtist) }
                .filter { !$0.isEmpty && $0 != "Archivo local" && seen.insert(ArtistCredit.key($0)).inserted }
            await streamingHome.load(seeds: Array((names.isEmpty ? ["Bad Bunny", "Karol G", "Rosalía", "Quevedo"] : names).prefix(6)))
        }
        .toolbar {
            // Marca pedida por el usuario: el logotipo (clave de sol aprobada) junto al nombre.
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Image("AboutLogo").resizable().scaledToFit().frame(width: 24, height: 24)
                    Text("Musyx").font(.headline.weight(.bold))
                }.accessibilityElement(children: .combine).accessibilityLabel("Musyx")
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
                    Button { Haptics.select(); importer = true } label: {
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
                                            ZStack {
                                                if let thumb = library.playlistThumbnail(for: list.id) {
                                                    Image(uiImage: thumb).resizable().interpolation(.high).scaledToFill()
                                                } else {
                                                    RoundedRectangle(cornerRadius: 24).fill(Color(white: 0.12))
                                                    Image(systemName: "music.note").font(.system(size: 52)).foregroundStyle(accent)
                                                }
                                            }.frame(width: 150, height: 150).clipShape(RoundedRectangle(cornerRadius: 24))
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
                if editPins {
                    Button { withAnimation(motion) { editPins = false } } label: { Image(systemName: "checkmark") }
                        .accessibilityLabel(L("Listo"))
                } else {
                    Button { Haptics.select(); importer = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel(L("Importar música"))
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
            }
        }()
        let title: String = {
            switch pin.kind {
            case .artist: return pin.value
            case .album: return songs.first?.album ?? pin.value
            case .playlist:
                guard let id = UUID(uuidString: pin.value) else { return pin.value }
                return library.playlists.first(where: { $0.id == id })?.name ?? pin.value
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
            }
        }
        if pin.kind != .playlist || UUID(uuidString: pin.value).flatMap({ id in library.playlists.first(where: { $0.id == id }) }) != nil {
            ZStack(alignment: .topLeading) {
                NavigationLink { destination } label: {
                    VStack(spacing: 8) {
                        // 3.2.3: los artistas anclados muestran su retrato real (antes solo la carátula).
                        if pin.kind == .artist {
                            ArtistPhotoView(name: pin.value, songs: songs, fallback: songs.first.flatMap { library.artwork[$0.id] }, size: 110, accent: accent, micPlaceholder: true)
                        } else if let image = songs.first.flatMap({ library.artwork[$0.id] }) {
                            CoverView(image: image, size: 110, accent: accent, round: round)
                        } else if pin.kind == .playlist, let id = UUID(uuidString: pin.value), let thumb = library.playlistThumbnail(for: id) {
                            CoverView(image: thumb, size: 110, accent: accent, round: false)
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
            .background(night).navigationTitle(L("Radios"))
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        Image("AboutLogo").resizable().scaledToFit().frame(width: 24, height: 24)
                        Text("Musyx").font(.headline.weight(.bold))
                    }.accessibilityElement(children: .combine).accessibilityLabel("Musyx")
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
                Button { Haptics.select(); importer = true } label: {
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
        let genreState = globalSearch.isEmpty && !genres.isEmpty
        // 3.2 beta 2: concrete return type (no AnyView), so SwiftUI keeps the structural identity of this screen between evaluations.
        return List {
                SearchBar(text: $globalSearch, accent: accent, placeholder: L("Artistas, canciones y más"), focusTrigger: buscarFocusTrigger, debounceSearch: true)
                    .listRowInsets(genreState ? EdgeInsets(top: 16, leading: 16, bottom: 8, trailing: 16) : nil)
                    .listRowSeparator(genreState ? .hidden : .automatic)
                    .rowCanvas()
                if !globalSearch.isEmpty {
                    StreamingSearchTop(library: library, accent: accent, query: globalSearch,
                                       localArtistHits: artistHits, localArtistGroups: artistData.groups,
                                       localAlbumHits: albumHits, localAlbumGroups: albumData.groups,
                                       openPlayer: openPlayer, delete: { pendingDelete = $0 })
                }
                if genreState {
                    StreamingSearchHome(library: library, accent: accent, pick: { globalSearch = $0 }, openPlayer: openPlayer)
                    // Two cards per List row: List rows are built lazily (the old LazyVGrid was lazy too), unlike one big grid row.
                    // 3.2.4 (iPad): en ancho regular, 4 tarjetas por fila conservando su tamaño de
                    // siempre; en iPhone, las 2 de la referencia. Misma altura y estilo.
                    let genreColumns = sizeClass == .regular ? 4 : 2
                    let genreRows = stride(from: 0, to: genres.count, by: genreColumns).map { Array(genres[$0..<min($0 + genreColumns, genres.count)]) }
                    ForEach(Array(genreRows.enumerated()), id: \.offset) { rowIndex, pair in
                        HStack(spacing: 12) {
                            ForEach(pair, id: \.self) { genre in
                                Button { Haptics.select(); genreRoute = genre } label: {
                                    ZStack(alignment: .bottomLeading) {
                                        RoundedRectangle(cornerRadius: 12).fill(genreCardColor(genre))
                                        Text(genre).font(.title3.weight(.semibold)).foregroundStyle(.white)
                                            .lineLimit(1).minimumScaleFactor(0.6).padding(14)
                                    }.frame(maxWidth: .infinity).frame(height: 118)
                                }.buttonStyle(MusixPressStyle())
                            }
                            if pair.count < genreColumns { ForEach(0..<(genreColumns - pair.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity).frame(height: 118) } }
                        }
                        .listRowInsets(EdgeInsets(top: rowIndex == 0 ? 8 : 12, leading: 16, bottom: rowIndex == genreRows.count - 1 ? 16 : 0, trailing: 16))
                        .listRowSeparator(.hidden).listRowBackground(night)
                    }
                } else {
                    if globalSearch.isEmpty {
                        Text(L("Busca canciones, artistas, álbumes y listas de tu biblioteca.")).foregroundStyle(.secondary).rowCanvas()
                    } else {
                // 3.2.3: las secciones locales respetan el filtro (Vídeos = solo vídeos locales,
                // Artistas = solo artistas); antes lo ignoraban y los filtros parecían no hacer nada.
                // Song.isVideo es Bool? (nil = audio): comparar explícito preserva nil como canción.
                let visibleSongHits = streamingFilter.filter == .videos ? songHits.filter { $0.isVideo == true } : (streamingFilter.filter == .songs ? songHits.filter { $0.isVideo != true } : songHits)
                if streamingFilter.filter != .artists, !visibleSongHits.isEmpty {
                    Section {
                        ForEach(Array(visibleSongHits.prefix(15))) { song in
                            Button { Haptics.select(); library.play(song, in: visibleSongHits); openPlayer() } label: {
                                HStack(spacing: 12) {
                                    CoverView(image: library.artwork[song.id], size: 48, accent: accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(song.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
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
                                        play: { song, list in Haptics.select(); library.play(song, in: list); openPlayer() })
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
                                    CoverView(image: library.playlistThumbnail(for: list.id), size: 48, accent: accent)
                                    Text(list.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                }.padding(.vertical, 4)
                            }.rowCanvas()
                        }
                    } header: { Text(L("Listas")) }.headerProminence(.increased)
                }
            }
                    if globalSearch.isEmpty {
                        StreamingSearchHome(library: library, accent: accent, pick: { globalSearch = $0 }, openPlayer: openPlayer)
                    } else {
                        StreamingSearchRest(library: library, accent: accent, query: globalSearch,
                                            localEmpty: songHits.isEmpty && artistHits.isEmpty && albumHits.isEmpty && listHits.isEmpty)
                    }
                }
            }
            .canvas(dismiss: genreState ? .automatic : .interactively).offlineLoading()
            .navigationDestination(item: $genreRoute) { genre in
                DetailSongScreen(library: library, title: genre, accent: accent,
                                 openPlayer: openPlayer, delete: { pendingDelete = $0 }, genre: genre).miniPlayerInset()
            }
            .navigationTitle(L("Buscar"))
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        Image("AboutLogo").resizable().scaledToFit().frame(width: 24, height: 24)
                        Text("Musyx").font(.headline.weight(.bold))
                    }.accessibilityElement(children: .combine).accessibilityLabel("Musyx")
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
                        Image("AboutLogo").resizable().scaledToFit().frame(width: 24, height: 24)
                        Text("Musyx").font(.headline.weight(.bold))
                    }.accessibilityElement(children: .combine).accessibilityLabel("Musyx")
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
                Text(song.displayTitle).font(.system(.headline, weight: .bold)).lineLimit(1)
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
            .tabBarMinimizeBehavior(reduceMotion ? .never : .onScrollDown) // restored: the bar collapses on scroll with the two side circles; the player stays present (never removed)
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
            phoneTabs.background(TabBarTopReader(inset: $tabBarInset))
        }
        #else
        if sizeClass == .regular || IOSOnMac.active {
            splitLayout
        } else {
            phoneTabs.background(TabBarTopReader(inset: $tabBarInset))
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
        Group {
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
        .overlay(alignment: .bottom) {
            RadioPresence { radioOn in
                if sizeClass != .regular, !usesNativeAccessory, library.currentSong != nil || radioOn {
                    miniPlayerView(open: openPlayer)
                        .padding(.bottom, tabBarInset)
                        .ignoresSafeArea(.container, edges: .bottom)
                }
            }
        }
        .tint(accent).accentColor(accent).preferredColorScheme(.dark)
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
                                     library: library, accent: accent, reduceMotion: reduceMotion, playerNS: playerNS,
                                     goArtist: jumpArtist, goAlbum: jumpAlbum,
                                     delete: { playerPresentation.isOpen = false; pendingDelete = $0 }))
        .sheet(item: $editingList) { list in PlaylistEditor(library: library, accent: accent, playlist: list) }
        .sheet(isPresented: $newList) { PlaylistEditor(library: library, accent: accent) }
        .alert("Canción duplicada", isPresented: Binding(get: { library.duplicatePrompt != nil }, set: { _ in })) {
            Button("Reemplazar") { library.resolveDuplicate(replace: true) }
            Button("No añadir", role: .cancel) { library.resolveDuplicate(replace: false) }
        } message: { Text(library.duplicatePrompt?.message ?? "") }
        .alert("Musyx", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("Vale", role: .cancel) { library.errorMessage = nil }
        } message: { Text(library.errorMessage ?? "") }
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
        #if os(macOS)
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
        // 3.0.3 Beta 2: cartel de arranque pedido por el usuario — «Cargando canciones…» al abrir
        // la app, por encima de todo, hasta que la preparación REAL de toda la lista termina.
        .overlay {
            if !bootReady {
                ZStack {
                    night.ignoresSafeArea()
                    VStack(spacing: 18) {
                        Image("AboutLogo").resizable().scaledToFit().frame(width: 84, height: 84)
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
            RadioPresence { radioOn in
                if library.currentSong != nil || radioOn { Color.clear.frame(height: 82).allowsHitTesting(false) }
            }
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
    @State private var homeRecsCache = HomeRecsCache()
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
                   headerImage: headerArt, headerRound: groupKey != nil && !isAlbum, headerSubtitle: subtitle, showHeader: true, albumStrip: albumStrip,
                   numbered: isAlbum, bottomStrip: artistStrip, headerSymbol: headerSymbol)
            .offlineLoading()
            // 3.2 beta 5: en la página de un artista se inicia la resolución de su retrato real y se
            // protege su clave de la caché en memoria mientras la cabecera lo muestra.
            .task {
                if isArtistPage, let groupKey { _ = photoStore.image(forArtist: groupKey, songs: songs) }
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
    var statsKey = Int.min
    var favorites: [Song] = []
    var top: [Song] = []
    var neverPlayed: [Song] = []
}
final class HomeRecsCache {
    var revision = -1
    var day = -1
    var statsTracks = -1
    var statsSeconds = -1
    var albumRecs: [(key: String, album: String, artist: String, artworkSong: Song?)] = []
    var dailyMix: [Song] = []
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
}

/// Hojas que una fila puede pedir al SongScreen (escribe su @State; una copia antigua del
/// cierre sigue escribiendo el estado actual, por eso no forma parte de la igualdad de la fila).
enum SongRowSheet { case share(URL), edit, album, info, lyrics }

/// 3.0.0 Beta 1 (build 62): fila de cancion como vista Equatable con `.equatable()`. Las List de
/// SwiftUI procesan TODAS las filas en cada transaccion (metadatos de seguimiento de cambios; en
/// builds Debug — como las que se ejecutan desde Xcode — llegan a dibujar cada fila aunque no se
/// vea): con ~960 canciones eso son segundos al entrar en la lista. Con la fila Equatable, las
/// filas sin cambios se saltan ese trabajo. Contenido, gestos, menus y acciones: identicos.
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
    let flat: Int
    let numbered: Bool
    let selecting: Bool
    let isSelected: Bool
    let accent: Color
    let playlistID: UUID?
    let delete: (Song) -> Void
    let toggleSelection: (UUID) -> Void
    let openSheet: (SongRowSheet, Song) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Igualdad por lo que AFECTA al dibujo de la fila. Los cierres (delete/toggleSelection/openSheet)
    /// solo escriben @State del padre: una copia antigua escribe el estado actual igualmente.
    /// La cola se lee de `cache` en el momento del toque, asi que tampoco entra en la igualdad.
    static func == (a: SongRowView, b: SongRowView) -> Bool {
        a.song == b.song && a.flat == b.flat && a.numbered == b.numbered &&
        a.selecting == b.selecting && a.isSelected == b.isSelected &&
        a.accent == b.accent && a.playlistID == b.playlistID &&
        a.library === b.library && a.cache === b.cache && a.artwork === b.artwork &&
        a.isCurrent == b.isCurrent && a.isPlaying == b.isPlaying
    }

    var body: some View {
        HStack(spacing: 12) {
            Button { if selecting { toggleSelection(song.id) } else { Haptics.tap(); library.play(song, in: cache.queue) } } label: {
                HStack(spacing: 12) {
                    if selecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(accent).font(.title3)
                    } else if numbered {
                        Text("\(flat + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .leading)
                    }
                    CoverView(image: artwork, size: 52, accent: accent)
                        // 3.0.0 Alpha 11.6: las barras de «sonando» van DENTRO de la caratula, abajo a la
                        // izquierda, como en la fila sonando de la referencia (antes al final de la fila).
                        .overlay(alignment: .bottomLeading) {
                            if isCurrent {
                                PlayingBars(isPlaying: isPlaying, accent: accent)
                                    .padding(2).background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6)).padding(3)
                            }
                        }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(song.displayTitle).font(.headline).foregroundStyle(.primary).lineLimit(2)
                        Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }; Spacer(minLength: 0)
                    if song.favorite == true { Image(systemName: "star.fill").foregroundStyle(accent).font(.caption).transition(.scale.combined(with: .opacity)) }
                }.padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(MusixPressStyle())
            if !selecting {
                Menu { SongRowView.menuContent(library: library, song: song, reduceMotion: reduceMotion, playlistID: playlistID, delete: delete, openSheet: openSheet) } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.secondary)
                        .frame(width: 40, height: 48).contentShape(Rectangle())
                }.accessibilityLabel(L("Opciones de la canción"))
            }
        }
    }

    /// El menu de la fila (puntos) y del gesto de pulsacion larga: UN solo contenido, como antes.
    @ViewBuilder static func menuContent(library: MusicLibrary, song: Song, reduceMotion: Bool, playlistID: UUID?, delete: @escaping (Song) -> Void, openSheet: @escaping (SongRowSheet, Song) -> Void) -> some View {
        ControlGroup {
            Button(song.favorite == true ? L("Quitar favorito") : L("Favorito"), systemImage: song.favorite == true ? "star.fill" : "star") { withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.55)) { library.toggleFavorite(song) } }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                Image("AboutLogo").resizable().scaledToFit().frame(width: 84, height: 84)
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

            .navigationTitle(L(title))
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
                                .accessibilityLabel("Ordenar canciones")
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
                DetailHeader(image: headerImage, title: title, subtitle: headerSubtitle, round: headerRound, accent: accent, symbol: headerSymbol,
                             play: { playAll(shuffle: false) }, shuffle: { playAll(shuffle: true) },
                             enqueue: numbered ? { if library.savePersonalizedPlaylist(filtered) != nil { Haptics.success() } } : nil)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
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
                            isCurrent: song.id == library.currentID, isPlaying: library.isPlaying, song: song, flat: row.flat,
                            numbered: numbered, selecting: selecting, isSelected: selectedIDs.contains(song.id),
                            accent: accent, playlistID: playlistID, delete: delete,
                            toggleSelection: toggleSelection, openSheet: openRowSheet)
                    .equatable()
                .onAppear { if row.flat == 0 { Diagnostics.log("PRIMERA fila visible") } }
                .appearRise().rowCanvas()
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        if !selecting {
                        Button { library.playNext(song) } label: { Label("Después", systemImage: "text.line.first.and.arrowtriangle.forward") }.tint(accent)
                        Button { withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.55)) { library.toggleFavorite(song) } } label: { Label("Favorito", systemImage: song.favorite == true ? "star.fill" : "star") }.tint(accent)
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
                                Text(song.displayTitle).font(.headline.weight(.semibold)).lineLimit(2)
                                Text(song.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                if let album = song.album, !album.isEmpty { Text(album).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer(minLength: 0)
                        }.padding(14).frame(width: 330)
                    }
                }
            }
            // 3.0.0 Alpha 11: resumen bajo la lista, como en las capturas («N canciones · M minutos»).
            if showHeader && !filtered.isEmpty && search.isEmpty {
                Text(LF("%lld canciones", filtered.count) + " · " + LF("%lld minutos", Int(filtered.compactMap(\.seconds).reduce(0, +)) / 60))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).rowCanvas()
            }
            if showHeader, let albumStrip { albumStrip.rowCanvas() }
            if let bottomStrip { bottomStrip.rowCanvas() }
        }.canvas().scrollIndicators(indexOn ? .hidden : .automatic)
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
    /// Contenido ORDENADO de la lista para SongListView (UITableView).
    /// Mismos bloques y condiciones que la List original (conservada en legacyListView).
    private var songListItems: [SongListItem] {
        _ = filtered
        var items: [SongListItem] = []
        if showHeader {
            items.append(.custom(id: "header", separator: false, flush: true, view: AnyView(
                DetailHeader(image: headerImage, title: title, subtitle: headerSubtitle, round: headerRound, accent: accent, symbol: headerSymbol,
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
                Text(LF("%lld canciones", filtered.count) + " · " + LF("%lld minutos", Int(filtered.compactMap(\.seconds).reduce(0, +)) / 60))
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
                Text(song.displayTitle).font(.headline.weight(.semibold)).lineLimit(2)
                Text(song.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let album = song.album, !album.isEmpty { Text(album).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }.padding(14).frame(width: 330)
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
            snap.reloadItems(Array(changed))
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
                                song: song, flat: row.flat,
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
            withAnimation(self.model.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.55)) {
                self.model.library.toggleFavorite(song)
            }
            done(true)
        }
        favorite.image = UIImage(systemName: song.favorite == true ? "star.fill" : "star")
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
        let config = UISwipeActionsConfiguration(actions: [remove])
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
            UIAction(title: song.favorite == true ? L("Quitar favorito") : L("Favorito"),
                     image: UIImage(systemName: song.favorite == true ? "star.fill" : "star")) { [weak self] _ in
                guard let self else { return }
                withAnimation(self.model.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.55)) {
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
                    Text(song.displayTitle).font(.title3.weight(.bold)).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).padding(.top, 6)
                    Button { Haptics.select(); library.play(song, in: library.songs); dismiss() } label: {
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
    @AppStorage("accent") private var accentName = Accent.ivory.rawValue
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrub = 0.0
    @State private var prevTick = 0
    @State private var nextTick = 0
    @State private var editing = false
    @AppStorage("player.showQueue") private var showQueue = false
    /// 3.2 beta 2: the queue list is mounted a moment after the panel starts fading in, like the lyrics pane (which is light),
    /// so building the rows does not compete with the first frames of the animation.
    @State private var queueMounted = false
    @State private var showEQ = false
    @State private var showMando = false
    @State private var showSleep = false
    @State private var showLyrics = false
    @State private var lyricsEditorSong: Song?
    /// 3.0.0 Alpha 11.8: «Vista de portada completa» del menú «...» (punto 7) — la carátula ocupa
    /// todo el ancho arriba y se funde con el fondo, manteniendo los controles debajo.
    @State private var fullCover = false
    /// 3.0.0 Alpha 11.4: «Editar canción» desde el menú «...» del reproductor.
    @State private var editSong: Song?
    @State private var queueEditing = false
    @State private var shareItems: ShareItems?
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
    private var expanded: Bool { detent == .large }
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
        var top = Color(white: 0.16)
        if let bgTint, let ui = Optional(UIColor(bgTint)) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
                top = Color(red: Double(r) * 0.34 + 0.10, green: Double(g) * 0.34 + 0.10, blue: Double(b) * 0.34 + 0.10)
            }
        }
        // 3.0.0 Beta 1: la parte baja ya no baja a 0.11 (se leia como una banda negra); la app de
        // referencia lleva el fondo casi uniforme. Degradado sutil 0.16/tenido -> 0.13.
        return LinearGradient(colors: [top, Color(white: 0.13)], startPoint: .top, endPoint: .bottom)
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
                            .onTapGesture { withAnimation(.smooth(duration: 0.6)) { fullCover = false; showLyrics = true } }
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
                            .overlay { if !showLyrics && !showQueue && !library.onlineStatus.isEmpty { ProgressView().controlSize(.large).tint(.white) } }
                            .scaleEffect(showLyrics || showQueue || library.isPlaying || reduceMotion ? 1 : 0.9)
                            .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.58), value: library.isPlaying)
                            .shadow(color: .white.opacity(0.04), radius: 20, y: 8)
                            .padding(.top, 4)
                            .contentShape(Rectangle()).onTapGesture { withAnimation(.smooth(duration: 0.6)) { if showQueue { showQueue = false } else { showLyrics.toggle() } } }
                            .accessibilityAddTraits(.isButton).accessibilityLabel(showQueue ? "Ocultar cola" : (showLyrics ? "Ocultar letras" : "Mostrar letras"))
                            .frame(maxWidth: .infinity, alignment: (showLyrics || showQueue) ? .leading : .center)
                            .overlay {
                                if showLyrics || showQueue {
                                    // 3.0.0 Alpha 11.8: cabecera compacta con estrella y «...» también en
                                    // letras, como en la referencia (antes solo había una flecha de cierre;
                                    // las letras se cierran tocando la carátula o el botón de abajo).
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(shownSong?.displayTitle ?? "Musyx").font(yax.active ? Font.system(.headline, design: .monospaced).weight(.bold) : .system(.headline, weight: .bold)).lineLimit(1)
                                            artistLink(shownSong, font: yax.active ? Font.system(.subheadline, design: .monospaced) : .subheadline, lines: 1)
                                        }
                                        Spacer(minLength: 0)
                                        if let song = shownSong, library.song(withID: song.id) != nil {
                                            Button { withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.55)) { library.toggleFavorite(song) } } label: {
                                                Group { if yax.active { YaxIcon(symbol: song.favorite == true ? "star.fill" : "star", pixel: true, size: 22) } else { Image(systemName: song.favorite == true ? "star.fill" : "star").font(.title3) } }
                                                    .foregroundStyle(song.favorite == true ? accent : Color.white)
                                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                                            }.accessibilityLabel(song.favorite == true ? L("Quitar favorito") : L("Añadir favorito"))
                                        }
                                        Menu { playerMenu } label: {
                                            Group { if yax.active { YaxIcon(symbol: "ellipsis", pixel: true, size: 22) } else { Image(systemName: "ellipsis").font(.title3) } }.foregroundStyle(.white)
                                                .frame(width: 44, height: 44).contentShape(Rectangle())
                                        }.accessibilityLabel(L("Opciones de la canción"))
                                    }
                                    .padding(.leading, 68)
                                    .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.3).delay(0.15)),
                                                            removal: .opacity.animation(.easeInOut(duration: 0.2))))
                                }
                            }
                    }
                    if showQueue && !radioMode {
                        VStack(spacing: expanded ? 16 : 12) {
                            queueModePills
                            // The real list fades in with the rest (same fade as Letras). Only its first rows are built at opening;
                            // the whole list is built after the animation (queueMounted), so the opening has less to lay out.
                            queueList.listStyle(.plain).frame(maxWidth: .infinity, maxHeight: .infinity)
                                .scrollContentBackground(.hidden)
                        }
                        .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.35).delay(0.15)),
                                                removal: .opacity.animation(.easeInOut(duration: 0.25))))
                    } else if expanded && showLyrics && !radioMode {
                        LyricsPane(library: library, visible: visible, onEdit: { lyricsEditorSong = library.currentSong })
                            .fontDesign(yax.active ? .monospaced : nil)
                            .frame(minHeight: 150, maxHeight: .infinity)
                            // 3.0.0 Beta 1: al CERRAR las letras el fundido ya no lleva retraso; antes
                            // esperaba 0.2 s y la letra se quedaba flotando sobre la caratula y el
                            // titulo que ya habian vuelto, y parecia que se cerraba sin animacion.
                            .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.35).delay(0.15)),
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
                        if !expanded { BlendCover(library: library, full: false, size: 62, accent: accent, visible: visible).onTapGesture { withAnimation(.smooth(duration: 0.6)) { showLyrics = true; detent = .large } }.accessibilityAddTraits(.isButton).accessibilityLabel("Mostrar letras") }
                        // 3.0.0 Alpha 11: título a la izquierda con corazón y «...» a la derecha, como en las capturas.
                        VStack(alignment: .leading, spacing: 4) {
                            Text(yax.presenting ? "Yax IA" : (shownSong?.displayTitle ?? "Musyx")).font(yax.active ? Font.system(expanded ? .title3 : .headline, design: .monospaced) : (expanded ? .title3 : .headline)).fontWeight(.bold).lineLimit(2)
                            if !yax.presenting && !library.isFading && library.onlineStatus.isEmpty {
                                artistLink(shownSong, font: yax.active ? Font.system(.subheadline, design: .monospaced) : .subheadline, lines: 2)
                            } else {
                            Text(yax.presenting ? L("Presentando tus canciones") : (library.isFading ? LF("Mix: %@", library.currentFadeTitle) : library.onlineStatus))
                                .font(.subheadline).foregroundStyle(library.onlineStatus.isEmpty ? Color.secondary : accent).lineLimit(2)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        // 3.4.8: el indicador de carga ya no suma altura al bloque del título (al aparecer/desaparecer con el estado
                        // de una canción online movía todo el reproductor); se dibuja encima, sin ocupar sitio.
                        .overlay(alignment: .bottomTrailing) { if !library.onlineStatus.isEmpty { ProgressView().controlSize(.small).tint(accent) } }
                        if let song = shownSong, library.song(withID: song.id) != nil {
                            Button { withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.55)) { library.toggleFavorite(song) } } label: {
                                Group { if yax.active { YaxIcon(symbol: song.favorite == true ? "star.fill" : "star", pixel: true, size: 22) } else { Image(systemName: song.favorite == true ? "star.fill" : "star").font(.title3) } }
                                    .contentTransition(.symbolEffect(.replace))
                                    .symbolEffect(.bounce, value: song.favorite == true)
                                    .foregroundStyle(song.favorite == true ? accent : Color.white)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }.accessibilityLabel(song.favorite == true ? L("Quitar favorito") : L("Añadir favorito"))
                        }
                        Menu { playerMenu } label: {
                            Group { if yax.active { YaxIcon(symbol: "ellipsis", pixel: true, size: 22) } else { Image(systemName: "ellipsis").font(.title3) } }.foregroundStyle(.white)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel(L("Opciones de la canción"))
                        }
                    } }
                    }
                    // 3.0.0 Beta 1: la zona central ocupa SIEMPRE todo el alto disponible, se abra
                    // o no letras/cola: el diseño ya no se "estira" al cambiar (queja suya) y los
                    // controles no se mueven nunca, como en la app de referencia.
                    }.frame(maxHeight: .infinity, alignment: .top)
                    // 3.2 beta 4: al cambiar cancion <-> radio la zona central hace un fundido, no un salto.
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: radioMode)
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
                        Button { Haptics.tap(); editing = false; prevTick += 1; library.previous() } label: {
                            Group { if yax.active { YaxIcon(symbol: "backward.end.fill", pixel: true, size: 26) } else { Image(systemName: "backward.end.fill").font(.system(size: 27)) } }.foregroundStyle(.white)
                                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : prevTick)
                                .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                        }.buttonStyle(PlayPressStyle()).accessibilityLabel("Anterior")
                        Button { Haptics.tap(); library.togglePlayback() } label: {
                            Group {
                                if yax.active { YaxIcon(symbol: library.playbackRequested ? "pause.fill" : "play.fill", pixel: true, size: expanded ? 44 : 36) }
                                else { Image(systemName: library.playbackRequested ? "pause.fill" : "play.fill").playMorph(library.playbackRequested) }
                            }
                                .font(.system(size: expanded ? 44 : 36, weight: .semibold))
                                .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: expanded ? 108 : 80)
                                .contentShape(Rectangle())
                        }.buttonStyle(PlayPressStyle()).accessibilityLabel(library.playbackRequested ? L("Pausar") : L("Reproducir"))
                        Button { Haptics.tap(); editing = false; nextTick += 1; library.next() } label: {
                            Group { if yax.active { YaxIcon(symbol: "forward.end.fill", pixel: true, size: 26) } else { Image(systemName: "forward.end.fill").font(.system(size: 27)) } }.foregroundStyle(.white)
                                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : nextTick)
                                .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
                        }.buttonStyle(PlayPressStyle()).accessibilityLabel("Siguiente")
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
                        PlayerVolumeSlider(library: library, pixel: yax.active)
                        Group { if yax.active { YaxIcon(symbol: "speaker.wave.3.fill", pixel: true, size: 16) } else { Image(systemName: "speaker.wave.3.fill").font(.caption) } }.foregroundStyle(.secondary)
                    }.padding(.horizontal, 6)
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
                        Button { withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { if showQueue { showQueue = false }; showLyrics.toggle(); if showLyrics { detent = .large } } } label: {
                            Group { if yax.active { YaxIcon(symbol: "quote.bubble", pixel: true, size: 22) } else { Image(systemName: "quote.bubble").font(.title3) } }
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .background(showLyrics && !showQueue ? Color(white: 0.22) : Color.clear, in: Circle())
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.accessibilityLabel(showLyrics ? "Ocultar letras" : "Mostrar letras")
                        // 3.0.0 Alpha 11.7: nombre de la salida bajo el icono, como en la referencia.
                        VStack(spacing: 2) {
                            RoutePicker().frame(width: 28, height: 28)
                            Text(library.outputRoute).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity)
                            .accessibilityLabel(L("Salida de audio: ") + library.outputRoute)
                        Button { Haptics.select(); withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { if showLyrics { showLyrics = false }; showQueue.toggle(); detent = .large } } label: {
                            Group { if yax.active { YaxIcon(symbol: "list.bullet", pixel: true, size: 22) } else { Image(systemName: "list.bullet").font(.title3) } }
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .background(showQueue ? Color(white: 0.22) : Color.clear, in: Circle())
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

                    if !radioMode, let onlineTrack = library.currentSong?.onlineTrack, library.online.isActive {
                        HStack(spacing: 14) {
                            DownloadButton(library: library, track: onlineTrack, accent: accent, size: 36)
                            if !library.songs.contains(where: { $0.onlineTrack?.id == onlineTrack.id && $0.onlineTrack?.source == onlineTrack.source }) {
                                Button { Haptics.success(); library.saveOnline(onlineTrack) } label: { Label("Guardar", systemImage: "plus") }.font(.footnote)
                            }
                            Spacer(minLength: 0)
                            Button("Cerrar online") { library.leaveOnline() }.font(.footnote).foregroundStyle(.secondary)
                        }.padding(.horizontal, 12)
                    }
                }
                .buttonStyle(MusixPressStyle())
                .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 12 + safeBottom) // safeBottom: la fila de abajo no queda bajo el indicador de home
                .frame(maxWidth: hSize == .regular ? 600 : 500).frame(maxWidth: .infinity)
            // 2.6.3: fixed layout. It only becomes scrollable when the content really does not fit (small screen, extra rows).
            // 3.0.0 alpha 2: con las letras abiertas el reproductor NO se desplaza ni se arrastra: solo se mueven las letras.
            Group {
                if (expanded && showLyrics) || showQueue {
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
        .onChange(of: showLyrics) { _, open in PanelDrag.blocked = open || showQueue }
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
        // 3.0.3 Beta 2: con el panel aparcado el estado ya no se reinicia solo al cerrar; al
        // reabrir se restaura el mismo estado inicial de antes (caratula, sin cola ni letras).
        .onChange(of: visible) { _, isVisible in
            if isVisible { showQueue = false; queueEditing = false; showLyrics = false; fullCover = false }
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
    @ViewBuilder private var playerMenu: some View {
        if let song = shownSong, library.song(withID: song.id) != nil {
            Button(song.favorite == true ? L("Quitar favorito") : L("Favorito"), systemImage: song.favorite == true ? "star.fill" : "star") {
                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.55)) { library.toggleFavorite(song) }
            }
            Button { shareCurrent() } label: { Label("Exportar", systemImage: "square.and.arrow.up") }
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
            Button { withAnimation(.smooth(duration: 0.6)) { showLyrics = true; detent = .large } } label: { Label("Ver letras", systemImage: "quote.bubble") }
            Button { Haptics.tap(); showEQ = true } label: { Label("Ecualizador", systemImage: "slider.vertical.3") }
            Button { Haptics.tap(); showMando = true } label: { Label("Mando", systemImage: "airplayaudio") }
        }
        Section(L("Modo")) {
            Button(library.shuffle ? L("Aleatorio ✓") : L("Aleatorio"), systemImage: "shuffle") { Haptics.select(); library.shuffle.toggle() }
            Button(library.mixEnabled ? L("Mix ✓") : L("Mix"), systemImage: "arrow.triangle.merge") { Haptics.select(); library.mixEnabled.toggle() }
            Button(repeatLabel, systemImage: library.repeatMode == .one ? "repeat.1" : "repeat") { Haptics.select(); library.cycleRepeat() }
        }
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
    private var queueModePills: some View {
        HStack(spacing: 12) {
            Button { Haptics.select(); library.shuffle.toggle() } label: {
                Image(systemName: "shuffle").font(.title3)
                    .foregroundStyle(library.shuffle ? Color.black : Color.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(library.shuffle ? accent : Color(white: 0.22), in: RoundedRectangle(cornerRadius: 16))
            }.accessibilityLabel("Aleatorio")
            Button { Haptics.select(); library.cycleRepeat() } label: {
                Image(systemName: library.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(library.repeatMode != .off ? Color.black : Color.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(library.repeatMode != .off ? accent : Color(white: 0.22), in: RoundedRectangle(cornerRadius: 16))
            }.accessibilityLabel("Repetir")
            Button { Haptics.select(); library.crossfadeEnabled.toggle() } label: {
                Image(systemName: "arrow.triangle.swap").font(.title3)
                    .foregroundStyle(library.crossfadeEnabled ? Color.black : Color.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(library.crossfadeEnabled ? accent : Color(white: 0.22), in: RoundedRectangle(cornerRadius: 16))
            }.accessibilityLabel("Fundido")
            Button { Haptics.select(); library.mixEnabled.toggle() } label: {
                Image(systemName: "arrow.triangle.merge").font(.title3)
                    .foregroundStyle(library.mixEnabled ? Color.black : Color.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(library.mixEnabled ? accent : Color(white: 0.22), in: RoundedRectangle(cornerRadius: 16))
            }.accessibilityLabel("Mix")
        }.padding(.horizontal, 6)
    }
    private func shareCurrent() {
        guard let song = shownSong else { return }
        if let url = library.shareFileURL(for: song) { shareItems = ShareItems(items: [url]) }
        else if let track = song.onlineTrack {
            let link = track.source == .youtube ? "\nhttps://www.youtube.com/watch?v=" + track.id : ""
            shareItems = ShareItems(items: [song.displayTitle + " - " + song.displayArtist + link])
        } else { library.errorMessage = L("No se encontró el archivo de esta canción.") }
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
            Button { Haptics.tap(); library.play(song) } label: {
                HStack(spacing: 12) {
                    CoverView(image: library.artwork[song.id], size: 48, accent: accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button { lyricsEditorSong = song } label: { Label("Letras", systemImage: "text.alignleft") }
            Button { Haptics.tap(); library.play(song) } label: { Label("Reproducir ahora", systemImage: "play.fill") }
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
        let previous = library.recentHistory
        // 3.0.0 Alpha 11.8: modo edición permanente — los tiradores ≡ se ven y funcionan SIEMPRE,
        // como en la referencia; los círculos rojos de borrar quedan desactivados (borrar va por
        // mantener pulsado o deslizar, como antes).
        return List {
            Section {
                HStack(spacing: 8) {
                    Text(L("Continuar reproduciendo")).font(.musixSerif(.title2, .bold)).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer()
                    if library.shuffle { queueChip("shuffle", L("Aleatorio")) }
                    if library.repeatMode != .off { queueChip(library.repeatMode == .one ? "repeat.1" : "repeat", L("Repetir")) }
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
            if !previous.isEmpty {
                Section {
                    ForEach(previous) { song in
                        Button { Haptics.tap(); library.play(song) } label: {
                            HStack(spacing: 12) {
                                CoverView(image: library.artwork[song.id], size: 40, accent: accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.displayTitle).font(.subheadline).foregroundStyle(.primary.opacity(0.8)).lineLimit(1)
                                    Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.counterclockwise").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(L("Volver a ") + song.displayTitle)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    }
                } header: { queueHeader(L("Anteriores")) }
            }
            if let song = shownSong {
                Section {
                    HStack(spacing: 14) {
                        CoverView(image: library.artwork[song.id], size: 60, accent: accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.displayTitle).font(.musixSerif(.headline, .semibold)).lineLimit(2)
                            Text(song.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        PlayingBars(isPlaying: library.isPlaying, accent: accent)
                    }
                    .padding(12)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(accent.opacity(0.35), lineWidth: 1))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                } header: { queueHeader(L("Sonando ahora")) }
            }
            if !library.forwardSongs.isEmpty {
                // 3.4.8: lo que quedó delante al ir hacia atrás: «siguiente» vuelve a reproducirlo (antes no se veía en ninguna lista).
                Section {
                    ForEach(library.forwardSongs) { song in
                        Button { Haptics.tap(); library.play(song) } label: {
                            HStack(spacing: 12) {
                                CoverView(image: library.artwork[song.id], size: 40, accent: accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.displayTitle).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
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
                    Button(role: .destructive) { withAnimation(motion) { library.clearUserQueue() } } label: {
                        Label("Vaciar Cola", systemImage: "trash").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.plain).foregroundStyle(.red.opacity(0.9))
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            } header: { queueHeader(L("Cola"), trailing: userSongs.isEmpty ? nil : LF("%lld canciones", userSongs.count)) }
            Section {
                if listSongs.isEmpty {
                    Text(L(library.repeatMode == .off ? "No hay más canciones en tu lista. Añade con «Reproducir a continuación» o «Añadir a la cola»." : "La lista se repite al terminar."))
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
            } header: {
                queueHeader(L("Tu lista de reproducción"), trailing: allSongs.isEmpty ? nil
                    : (totalSeconds > 0 ? LF("%lld canciones · %lld min", allSongs.count, Int((totalSeconds / 60).rounded())) : LF("%lld canciones", allSongs.count)))
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
        .contentMargins(.bottom, 24, for: .scrollContent)
        // 3.0.0 alpha 5: hueco arriba para que «Cola de reproducción» no se junte con la línea de la hoja.
        .contentMargins(.top, 28, for: .scrollContent)
    }
    private func time(_ v: Double) -> String { let s = Int(max(0, v.isFinite ? v : 0)); return String(format: "%d:%02d", s / 60, s % 60) }
}

struct SettingsView: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @ObservedObject private var diag = Diagnostics.shared
    @State private var diagShare: ShareItems?
    @AppStorage("nudgeEnabled") private var nudgeEnabled = true
    @AppStorage("hapticsOn") private var hapticsOn = true
    @AppStorage("statsEnabled") private var statsEnabled = true
    @AppStorage("downloadDest") private var downloadDest = "app"
    @AppStorage("downloadFolderName") private var downloadFolderName = ""
    @AppStorage(YaxDJ.streamingKey) private var yaxStreaming = true
    @AppStorage(YaxDJ.hueKey) private var yaxHue = 0.78
    @State private var pickingFolder = false
    @State private var folderError: String?
    var body: some View {
        List {
            Section(L("Secciones")) {
                NavigationLink { MandoView(library: library, accent: accent).miniPlayerInset() } label: {
                    Label("Mando", systemImage: "airplayaudio")
                }.listRowBackground(Color(white: 0.11))
                NavigationLink { OnlyView(library: library, accent: accent).miniPlayerInset() } label: {
                    Label("ONLY", systemImage: "moon.fill")
                }.listRowBackground(Color(white: 0.11))
            }
            LyricsDownloadSection(songs: library.songs)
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
            // 3.4.3 (petición suya): Yax IA sin IA real — la cola va por estadísticas y la voz son
            /// frases grabadas con la voz de Yax que van en la app. Sin clave, sin internet para esto.
            Section("Yax IA") {
                Toggle(L("Incluir streaming en la cola"), isOn: $yaxStreaming).listRowBackground(Color(white: 0.11))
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
                Text(L("La cola la ordenan tus estadísticas (lo más escuchado y tus favoritas) y entre canciones suenan frases grabadas con la voz de Yax, que van dentro de la app: no se usa internet, no sale nada del iPhone y no hay claves. El color solo tiñe el reproductor un poquito mientras suena Yax.")).font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
            }
            Section("Audio") {
                Toggle("Mix (transiciones entre canciones)", isOn: $library.mixEnabled).listRowBackground(Color(white: 0.11))
                NavigationLink { MixView(library: library, analysis: MixAnalysis.shared, accent: accent).miniPlayerInset() } label: { Label("Ajustes de Mix", systemImage: "arrow.triangle.merge") }.listRowBackground(Color(white: 0.11))
                NavigationLink { EQSettings(library: library).miniPlayerInset() } label: { Label("Ecualizador", systemImage: "slider.horizontal.3") }.listRowBackground(Color(white: 0.11))
            }
            Section("Estadísticas") {
                Toggle("Guardar estadísticas de escucha", isOn: $statsEnabled).listRowBackground(Color(white: 0.11))
                NavigationLink { StatsView(stats: ListeningStats.shared, library: library, accent: accent).miniPlayerInset() } label: { Label("Estadísticas", systemImage: "chart.bar") }.listRowBackground(Color(white: 0.11))
            }
            Section("Recordatorios") {
                Toggle("Recordarme escuchar música", isOn: $nudgeEnabled).listRowBackground(Color(white: 0.11))
                Text("Un aviso al día que dice «Recuerda escuchar música». Sin horas que elegir ni aprendizaje automático. No avisa mientras tienes la app abierta. Si no te llega, activa las notificaciones de Musyx en los Ajustes de iOS.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
            }
            Section("Vibración") {
                Toggle("Respuesta háptica", isOn: $hapticsOn).listRowBackground(Color(white: 0.11))
            }
            Section("Diagnóstico") {
                Toggle("Registro de diagnóstico", isOn: Binding(get: { diag.enabled }, set: { diag.setEnabled($0) })).listRowBackground(Color(white: 0.11))
                Button { diagShare = ShareItems(items: [diag.report()]) } label: {
                    Label("Compartir informe", systemImage: "square.and.arrow.up")
                }.disabled(diag.eventCount == 0).listRowBackground(Color(white: 0.11))
                Text("Ayuda a localizar los bloqueos: guarda solo tiempos y conteos (nunca títulos ni datos personales), hasta 500 marcas, y se apaga solo a los 10 minutos. El informe no sale del iPhone si tú no lo compartes. Es temporal: se quitará cuando se encuentre la causa.").font(.caption).foregroundStyle(.secondary).listRowBackground(Color(white: 0.11))
            }
            Section("Información") {
                NavigationLink { AboutView().miniPlayerInset() } label: { Label("Acerca de Musyx", systemImage: "info.circle") }.listRowBackground(Color(white: 0.11))
            }
        }.listStyle(.insetGrouped).scrollContentBackground(.hidden).background(night).navigationTitle("Ajustes").tint(accent)
            .sheet(item: $diagShare) { ActivityView(items: $0.items) }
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
        .onChange(of: nudgeEnabled) { _, on in if on { ListenNudge.requestPermission() } }
    }
}
struct AboutView: View {
    /// Credits shown on the About screen. Edit this line to change the names.
    static let creators = "Yax y Yitxhak"
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(alignment: .center, spacing: 16) {
                    Image("AboutLogo").resizable().scaledToFit().frame(width: 72, height: 72)
                    Text("Musyx").font(Font.system(size: 44, weight: .bold))
                }.padding(.top, 28)
                Text("Versión 3.2 beta 4").font(.subheadline).foregroundStyle(.secondary)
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
    @FocusState private var focused: Bool
    @State private var draft = ""
    @State private var lastPublished = ""
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(accent)
            TextField(placeholder, text: debounceSearch ? $draft : $text).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused).frame(maxWidth: .infinity)
            if !(debounceSearch ? draft : text).isEmpty { Button { focused = true; draft = ""; lastPublished = ""; text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(.borderless).accessibilityLabel("Borrar búsqueda") }
        }.padding(.horizontal, 18).padding(.vertical, 14)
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
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            lastPublished = draft
            text = draft
        }
        .onChange(of: focusTrigger) { _, _ in focused = true }
        .modifier(MusixGlass(accent: accent, capsule: true))
    }
}
/// Big cover at the top of album / artist / playlist screens. It blurs, shrinks and fades as the list scrolls up.
/// 3.0.0 Alpha 11: cabecera del nuevo diseño. Artista (round): imagen a todo lo ancho con degradado,
/// nombre grande abajo a la izquierda y play redondo en acento. Álbum/lista: carátula centrada, título,
/// artista en acento y aleatorio + Reproducir como en las capturas.
struct DetailHeader: View {
    let image: UIImage?
    let title: String
    let subtitle: String?
    let round: Bool
    let accent: Color
    var symbol: String? = nil
    let play: () -> Void
    let shuffle: () -> Void
    /// Save this group as a numbered custom playlist.
    var enqueue: (() -> Void)? = nil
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
                    Spacer(minLength: 0)
                    Button(action: play) {
                        Image(systemName: "play.fill").font(.title2).foregroundStyle(.black)
                            .frame(width: 62, height: 62).background(accent, in: Circle())
                    }.buttonStyle(MusixPressStyle()).accessibilityLabel(L("Reproducir"))
                }.padding(18)
            }
        } else {
            VStack(spacing: 14) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 150)).foregroundStyle(accent)
                        .frame(height: 200).padding(.top, 16)
                } else {
                    CoverView(image: image, size: 220, accent: accent)
                        .shadow(color: .black.opacity(0.5), radius: 16, y: 8).padding(.top, 10)
                }
                Text(title).font(.title2.weight(.bold)).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 24)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(accent).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 24)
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
        }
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
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? 0.92 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(reduced ? nil : .spring(response: 0.3, dampingFraction: 0.55), value: configuration.isPressed)
    }
}
struct MusixPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1).scaleEffect(configuration.isPressed && !reduced ? 0.94 : 1)
            .animation(reduced ? nil : .spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
struct PlayingBars: View {
    let isPlaying: Bool
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduced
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
    func body(content: Content) -> some View {
        content.listStyle(.plain).scrollContentBackground(.hidden).background(night).scrollDismissesKeyboard(dismiss)
            .contentMargins(.horizontal, sizeClass == .regular ? 28 : 0, for: .scrollContent)
            .contentMargins(.top, 0, for: .scrollContent)
    }
}
extension View {
    func rowCanvas() -> some View { self.listRowBackground(night).listRowSeparatorTint(.white.opacity(0.08)) }
    func canvas(dismiss: ScrollDismissesKeyboardMode = .interactively) -> some View { self.modifier(CanvasStyle(dismiss: dismiss)) }
}

struct SongEditor: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    let song: Song
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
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
                                    Image(systemName: "photo").font(.title3).foregroundStyle(.white)
                                        .frame(width: 56, height: 56).background(accent.opacity(0.85), in: Circle())
                                }.accessibilityLabel("Cambiar carátula")
                            }
                        Text(title.isEmpty ? song.displayTitle : title).font(.headline).lineLimit(1)
                        if loading { ProgressView("Cargando imagen…") }
                    }.frame(maxWidth: .infinity).padding(.vertical, 18)
                    .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 20))
                    editorPill(icon: "star", title: L("Favorito"), trailing: AnyView(
                        Toggle("", isOn: Binding(get: { library.song(withID: song.id)?.favorite == true }, set: { _ in
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { library.toggleFavorite(song) }
                        })).labelsHidden().tint(accent)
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
                        if library.editSong(song.id, title: title, artist: artist, album: album, imageData: imageData) { dismiss() }
                        else { failure = library.errorMessage; library.errorMessage = nil }
                    } label: {
                        Image(systemName: "checkmark").font(.callout.weight(.bold)).foregroundStyle(Accent.ivory.onAccent)
                            .frame(width: 30, height: 30).background(accent, in: Circle())
                    }.accessibilityLabel("Guardar")
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loading) }
                }
        }.tint(accent).accentColor(accent).preferredColorScheme(.dark)
            .onAppear {
                title = song.title; artist = song.artist; album = song.album ?? ""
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
                        } else {
                            RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.10))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(style: StrokeStyle(lineWidth: 1.5, dash: [6])).foregroundStyle(.secondary))
                                .frame(width: 180, height: 180)
                        }
                        PhotosPicker(selection: $photo, matching: .images) {
                            Image(systemName: "photo").font(.title3).foregroundStyle(Accent.ivory.onAccent)
                                .frame(width: 48, height: 48).background(accent, in: Circle())
                        }.accessibilityLabel("Elegir imagen de playlist")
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
                }).tint(accent).accessibilityLabel("Posición de reproducción")
                }
                // 3.0.18: while the thumb is being dragged the times follow the thumb (they used to keep showing the playing position).
                let shownNow = editing ? scrub : now
                HStack { Text(time(shownNow)); Spacer(); Text("-" + time(max(0, clock.duration - shownNow))) }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                .accessibilityLabel("Arrastra hacia abajo para cerrar")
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
    @Environment(\.accessibilityReduceMotion) private var reduced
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
    @Environment(\.accessibilityReduceMotion) private var reduced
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
    @Environment(\.accessibilityReduceMotion) private var reduced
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            .transition(animateChange ? .opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.97)) : .identity)
            .animation(reduceMotion || !animateChange ? nil : .easeOut(duration: 0.2), value: id)
    }
}
/// Player background. A 24 px copy of each cover, stretched and smooth (no live blur), cross-faded during a Mix.
struct PlayerBackdrop: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject private var mix = MixVisual.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                layer(library.currentID)
                if let next = mix.toID {
                    if reduceMotion { layer(next).opacity(mix.progress >= 0.45 ? 1 : 0) }
                    else { TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in layer(next).opacity(mix.coverBlend(at: context.date)) } }
                }
                Color.black.opacity(0.78)
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }.ignoresSafeArea()
    }
    @ViewBuilder private func layer(_ id: UUID?) -> some View {
        if let id, let art = library.artwork[id] {
            Image(uiImage: BackdropCache.tiny(id: id, source: art)).resizable().interpolation(.high).scaledToFill()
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    enum Kind: String { case artist, album, playlist }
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
        case .recomendado: return L("Recomendado para ti")
        case .recientes: return L("Reproducido recientemente")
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
                        Button { Haptics.select(); library.play(song, in: songs); openPlayer() } label: {
                            HStack(spacing: 12) {
                                CoverView(image: library.artwork[song.id], size: 52, accent: accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(song.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(song.displayArtist).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(MusixPressStyle())
                        Menu {
                            Button { library.playNext(song) } label: { Label(L("Reproducir a continuación"), systemImage: "text.line.first.and.arrowtriangle.forward") }
                            Button { library.enqueue(song) } label: { Label(L("Añadir a la cola"), systemImage: "text.badge.plus") }
                            Button(song.favorite == true ? L("Quitar favorito") : L("Añadir favorito"), systemImage: song.favorite == true ? "star.fill" : "star") { library.toggleFavorite(song) }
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
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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
                            .overlay { if !library.onlineStatus.isEmpty { ProgressView().tint(.white) } }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(yaxDJ.presenting ? "Yax IA" : song.displayTitle).font(Font.system(.subheadline, weight: .bold)).foregroundStyle(.primary).lineLimit(1)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                                Text(hit.song.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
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
