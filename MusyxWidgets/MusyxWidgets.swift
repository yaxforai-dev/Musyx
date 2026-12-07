import WidgetKit
import SwiftUI
import Foundation
import ActivityKit
import AppIntents

struct MusixEntry: TimelineEntry {
    let date: Date
}

struct MusixProvider: TimelineProvider {
    func placeholder(in context: Context) -> MusixEntry {
        MusixEntry(date: Date())
    }
    func getSnapshot(in context: Context, completion: @escaping (MusixEntry) -> Void) {
        completion(MusixEntry(date: Date()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<MusixEntry>) -> Void) {
        completion(Timeline(entries: [MusixEntry(date: Date())], policy: .never))
    }
}

// The X made of two crossed notes, drawn with vector paths (no image files),
// so it always renders, also on the Lock Screen.
struct GlyphLines: Shape {
    func path(in r: CGRect) -> Path {
        let pt = { (u: CGFloat, v: CGFloat) -> CGPoint in
            CGPoint(x: r.minX + u * r.width, y: r.minY + v * r.height)
        }
        var p = Path()
        p.move(to: pt(0.26, 0.80))
        p.addLine(to: pt(0.83, 0.02))
        p.move(to: pt(0.74, 0.80))
        p.addLine(to: pt(0.17, 0.02))
        p.move(to: pt(0.83, 0.02))
        p.addQuadCurve(to: pt(0.93, 0.43), control: pt(0.97, 0.22))
        p.move(to: pt(0.17, 0.02))
        p.addQuadCurve(to: pt(0.07, 0.43), control: pt(0.03, 0.22))
        return p
    }
}

struct GlyphHeads: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let items: [(CGFloat, Double)] = [(0.16, -25.0), (0.84, 25.0)]
        for item in items {
            let c = CGPoint(x: r.minX + item.0 * r.width, y: r.minY + 0.88 * r.height)
            let box = CGRect(x: c.x - r.width * 0.13, y: c.y - r.height * 0.085, width: r.width * 0.26, height: r.height * 0.17)
            let t = CGAffineTransform(translationX: c.x, y: c.y)
                .rotated(by: CGFloat(item.1) * CGFloat.pi / 180)
                .translatedBy(x: -c.x, y: -c.y)
            p.addPath(Path(ellipseIn: box).applying(t))
        }
        return p
    }
}

// Render a NEW bitmap at the presentation's own size. A SwiftUI frame alone does
// not reduce the bitmap submitted to WidgetKit's archive.
private func widgetBitmap(_ image: UIImage, side: CGFloat) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
    return renderer.image { _ in image.draw(in: CGRect(x: 0, y: 0, width: side, height: side)) }
}

private enum LabWidgetImages {
    /// 4.0.0 b184: el widget sigue la eleccion de Ajustes > Icono de la app (via App Group).
    private static var usaClave: Bool {
        (UserDefaults(suiteName: "group.com.yax.musix.iphone")?.string(forKey: "logoChoice") ?? "nota") == "clave"
    }
    static var color: UIImage? { load(usaClave ? "lab-color-alt" : "lab-color") }
    static var mask: UIImage? { load(usaClave ? "lab-mask-alt" : "lab-mask") }
    private static func load(_ name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "WidgetImages"),
              let image = UIImage(contentsOfFile: url.path) else {
            NSLog("MusyxWidgets: missing bundled PNG %@ in %@", name, Bundle.main.bundlePath)
            return nil
        }
        return image
    }
}

struct MusixGlyph: View {
    let color: Color
    var side: CGFloat = 30
    @Environment(\.widgetRenderingMode) private var mode
    var body: some View {
        Group {
            if let image = mode == .fullColor ? LabWidgetImages.color : LabWidgetImages.mask {
                if mode == .fullColor {
                    Image(uiImage: widgetBitmap(image, side: side))
                        .renderingMode(.original).resizable().scaledToFit()
                } else {
                    Image(uiImage: widgetBitmap(image, side: side))
                        .renderingMode(.template).resizable().scaledToFit().foregroundStyle(Color.primary)
                }
            } else {
                // Keep a missing resource visible and logged, rather than a silent empty Image.
                Text("Musyx").font(.system(size: side * 0.32, weight: .bold)).foregroundStyle(color)
            }
        }.widgetAccentable()
    }
}

// 2.6.7: with the Clear or Tinted widget style the system removes the dark background and repaints everything in one color.
// Ivory-on-ivory and black-on-ivory then vanished. In those styles the widgets now draw with the primary color and an outline.
struct WidgetBackground: View {
    @Environment(\.widgetRenderingMode) private var mode
    var body: some View {
        if mode == .fullColor { widgetCanvas } else { Color.clear }
    }
}

struct RoundPlay: View {
    @Environment(\.widgetRenderingMode) private var mode
    let symbol: String
    let side: CGFloat
    let glyph: CGFloat
    var body: some View {
        if mode == .fullColor {
            Image(systemName: symbol).font(.system(size: glyph, weight: .semibold)).foregroundColor(Color.black)
                .frame(width: side, height: side).background(widgetAccent, in: Circle())
        } else {
            Image(systemName: symbol).font(.system(size: glyph, weight: .semibold)).foregroundStyle(Color.primary)
                .frame(width: side, height: side)
                .background(Circle().strokeBorder(Color.primary, lineWidth: 3))
                .widgetAccentable()
        }
    }
}

// Beta 4: three different widgets instead of one, so each one looks and does something different.
//  1. "MusiX": the logo (small and medium, dark canvas, ivory).
//  2. "Reproducir": medium and large, with buttons that open MusiX and start music (musix://play, musix://shuffle, musix://streaming).
//  3. "Pantalla de bloqueo": lock screen (circular, rectangular, inline), drawn with system symbols so they always render.
//  4. "Ahora suena": Live Activity on the lock screen and Dynamic Island (see MusixNowPlayingAttributes).
// 4.0.0 b182 (BUILD 7): acento azul de la nueva marca, el mismo del icono (#0088FF).
let widgetAccent = Color(red: 0, green: 0.5333, blue: 1)
let widgetCanvas = LinearGradient(colors: [Color(white: 0.14), Color.black], startPoint: .topLeading, endPoint: .bottomTrailing)

struct LogoWidgetView: View {
    @Environment(\.widgetRenderingMode) private var renderMode
    private var ink: Color { renderMode == .fullColor ? widgetAccent : Color.primary }
    @Environment(\.widgetFamily) var family
    var body: some View {
        Group {
            if family == .systemMedium {
                HStack(spacing: 18) {
                    MusixGlyph(color: widgetAccent, side: 96).frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Musyx").font(.system(size: 30, weight: .bold, design: .serif)).foregroundColor(ink)
                        Text("Toca para abrir tu música").font(.subheadline).foregroundColor(Color(white: 0.7))
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 8)
            } else {
                VStack(spacing: 6) {
                    MusixGlyph(color: widgetAccent, side: 80).frame(width: 80, height: 80)
                    Text("Musyx").font(.system(size: 18, weight: .bold, design: .serif)).foregroundColor(ink)
                }
            }
        }
        .containerBackground(for: .widget) { WidgetBackground() }
    }
}

struct MusixLogoWidget: Widget {
    let kind: String = "MusixLogoWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MusixProvider()) { _ in LogoWidgetView() }
            .configurationDisplayName("Musyx")
            .description("El logo de Musyx. Toca para abrir la app.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct PlayButtonLabel: View {
    @Environment(\.widgetRenderingMode) private var renderMode
    private var ink: Color { renderMode == .fullColor ? widgetAccent : Color.primary }
    let symbol: String
    let title: LocalizedStringKey
    var body: some View {
        VStack(spacing: 6) {
            RoundPlay(symbol: symbol, side: 56, glyph: 26)
            Text(title).font(.system(size: 12, weight: .semibold, design: .serif)).foregroundColor(ink)
        }.frame(maxWidth: .infinity)
    }
}

struct PlayWidgetView: View {
    @Environment(\.widgetRenderingMode) private var renderMode
    private var ink: Color { renderMode == .fullColor ? widgetAccent : Color.primary }
    let entry: MusixEntry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.widgetFamily) var family
    var body: some View {
        VStack(spacing: family == .systemLarge ? 22 : 10) {
            HStack(spacing: 8) {
                MusixGlyph(color: widgetAccent, side: 26).frame(width: 26, height: 26)
                    .id(entry.date)
                    .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.82)))
                    .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: entry.date)
                Text("Musyx").font(.system(size: 20, weight: .bold, design: .serif)).foregroundColor(ink)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Button(intent: MusixTransportIntent(action: .previous)) { PlayButtonLabel(symbol: "backward.end.fill", title: "Anterior") }
                Button(intent: MusixTransportIntent(action: .toggle)) { PlayButtonLabel(symbol: "playpause.fill", title: "Play / Pausa") }
                Button(intent: MusixTransportIntent(action: .next)) { PlayButtonLabel(symbol: "forward.end.fill", title: "Siguiente") }
            }.buttonStyle(.plain)
            HStack {
                Button(intent: MusixTransportIntent(action: .shuffle)) { Label("Aleatorio", systemImage: "shuffle") }
                Spacer(minLength: 4)
                Link(destination: URL(string: "musix://streaming")!) { Label("Streaming", systemImage: "magnifyingglass") }
            }.font(.caption2).foregroundStyle(ink).buttonStyle(.plain)
            if family == .systemLarge { Spacer(minLength: 0) }
        }
        .padding(2)
        .containerBackground(for: .widget) { WidgetBackground() }
    }
}

struct MusixPlayWidget: Widget {
    let kind: String = "MusixPlayWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MusixProvider()) { entry in PlayWidgetView(entry: entry) }
            .configurationDisplayName("Reproducir")
            .description("Anterior, Play/Pausa y Siguiente con controles de audio. Aleatorio y acceso a Streaming.")
            .supportedFamilies([.systemMedium, .systemLarge])
    }
}

// 2.6.6: small widget with one big play button (toggles play / pause through the same audio intent).
struct PlayButtonWidgetView: View {
    @Environment(\.widgetRenderingMode) private var renderMode
    private var ink: Color { renderMode == .fullColor ? widgetAccent : Color.primary }
    var body: some View {
        VStack(spacing: 8) {
            Button(intent: MusixTransportIntent(action: .toggle)) {
                RoundPlay(symbol: "play.fill", side: 76, glyph: 34)
            }.buttonStyle(.plain)
            Text("Musyx").font(.system(size: 13, weight: .bold, design: .serif)).foregroundColor(ink)
        }
        .containerBackground(for: .widget) { WidgetBackground() }
    }
}

struct MusixPlayButtonWidget: Widget {
    let kind: String = "MusixPlayButtonWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MusixProvider()) { _ in PlayButtonWidgetView() }
            .configurationDisplayName("Botón de play")
            .description("Un botón grande: pone o pausa tu música sin abrir la app.")
            .supportedFamilies([.systemSmall])
    }
}

// Dedicated lock-screen mark: original supplied clef, no reconstructed Lab wordmark.
// 120px backing at 3x gives a crisp 40pt image without rasterising it down to 30px.
private enum OriginalLockMark {
    /// 4.0.0 b184: sigue la eleccion de logo (nota = lock-original-clef, clave = lock-alt-clef).
    static var image: UIImage? {
        let clave = (UserDefaults(suiteName: "group.com.yax.musix.iphone")?.string(forKey: "logoChoice") ?? "nota") == "clave"
        let name = clave ? "lock-alt-clef" : "lock-original-clef"
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "WidgetImages"),
              let loaded = UIImage(contentsOfFile: url.path), let pixels = loaded.cgImage else {
            NSLog("MusyxWidgets: missing original lock clef")
            return nil
        }
        return UIImage(cgImage: pixels, scale: 3, orientation: .up)
    }
}
private struct OriginalLockGlyph: View {
    var body: some View {
        Group {
            if let image = OriginalLockMark.image {
                Image(uiImage: image).renderingMode(.template).resizable().interpolation(.high)
                    .scaledToFit().foregroundStyle(Color.primary)
            } else {
                Text("Musyx").font(.caption2).foregroundStyle(Color.primary)
            }
        }.frame(width: 40, height: 40).widgetAccentable()
    }
}

struct LockWidgetView: View {
    @Environment(\.widgetFamily) var family
    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                // 3.2.4 (2º pase): el circular también es un botón real de play/pausa, no solo un
                // enlace. El formato inline (una línea de texto) no admite botones: conserva el enlace.
                Button(intent: MusixTransportIntent(action: .toggle)) {
                    ZStack {
                        AccessoryWidgetBackground()
                        // 0.5.11 (petición suya): el icono del widget es el LOGO REAL de Musyx
                        // (clave de sol), no el matraz del laboratorio. Misma ruta de dibujo que el
                        // widget de inicio (MusixGlyph), que en su iPhone ya se ve.
                        OriginalLockGlyph()
                    }
                }.buttonStyle(.plain)
            case .accessoryInline:
                Label { Text("Musyx") } icon: {
                    MusixGlyph(color: .primary, side: 14).frame(width: 14, height: 14)
                }
            default:
                // 0.5.7: el rectangular ya no existe (retirado a petición suya); cualquier otra
                // familia muestra el mismo botón circular.
                Button(intent: MusixTransportIntent(action: .toggle)) {
                    ZStack {
                        AccessoryWidgetBackground()
                        OriginalLockGlyph()
                    }
                }.buttonStyle(.plain)
            }
        }
        .widgetURL(URL(string: "musix://play"))
        .containerBackground(for: .widget) { Color.clear }
    }
}

struct MusixLockWidget: Widget {
    let kind: String = "MusixLockWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MusixProvider()) { _ in LockWidgetView() }
            .configurationDisplayName("Musyx (pantalla de bloqueo)")
            .description("Abre Musyx y pone tu música desde la pantalla de bloqueo.")
            // 0.5.7 (petición suya, «el grande quítale»): fuera el widget GRANDE de bloqueo
            // (rectangular); quedan el pequeño circular y la línea de texto.
            .supportedFamilies([.accessoryCircular, .accessoryInline])
    }
}


// 0.5.13: each published state keeps its own immutable image; changing tracks cannot
// overwrite a file still referenced by an older rendered activity.
private func liveArtwork(_ state: MusixNowPlayingAttributes.ContentState, side: CGFloat) -> UIImage? {
    if let filename = state.artworkFile, let data = NowPlayingSnapshot.artwork(named: filename),
       let image = UIImage(data: data) { return widgetBitmap(image, side: side) }
    if let data = state.artwork, let image = UIImage(data: data) { return widgetBitmap(image, side: side) }
    return nil
}

// Now playing as a Live Activity: needs no App Group, so it works with a free Apple ID.
struct NowPlayingLockView: View {
    let state: MusixNowPlayingAttributes.ContentState
    var body: some View {
        HStack(spacing: 12) {
            // 0.5.2 (fix widget de bloqueo: «Ahora suena no pone la carátula, solo el logo»): si la
            // actividad trae carátula se muestra; el logo queda como reserva cuando no hay imagen.
            Group {
                if let image = liveArtwork(state, side: 44) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color(white: 0.16)
                        // 0.5.11 (petición suya): la reserva es el logo real (clave de sol), no el
                        // matraz: la misma imagen que el widget de inicio ya enseña en su iPhone.
                        MusixGlyph(color: widgetAccent, side: 24).padding(10)
                    }
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title).font(.system(.headline, design: .serif)).foregroundColor(.white).lineLimit(1)
                    .id(state.title).transition(.push(from: .trailing)).invalidatableContent()
                Text(state.artist).font(.subheadline).foregroundColor(Color(white: 0.7)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(intent: MusixTransportIntent(action: .toggle)) {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.title3).foregroundColor(widgetAccent).frame(width: 44, height: 44)
            }.buttonStyle(.plain).invalidatableContent()
            Button(intent: MusixTransportIntent(action: .next)) {
                Image(systemName: "forward.end.fill").foregroundStyle(widgetAccent).frame(width: 36, height: 44)
            }.buttonStyle(.plain)
        }
        .padding(14)
    }
}

struct MusixNowPlayingActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MusixNowPlayingAttributes.self) { context in
            NowPlayingLockView(state: context.state)
                .activityBackgroundTint(Color.black)
                .activitySystemActionForegroundColor(widgetAccent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    // 0.5.7 («la actividad en directo no enseña la carátula»): la isla también la pone.
                    if let image = liveArtwork(context.state, side: 44) {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 9))
                    } else {
                        MusixGlyph(color: widgetAccent, side: 34).frame(width: 34, height: 34)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: MusixTransportIntent(action: .toggle)) {
                        Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                            .contentTransition(.symbolEffect(.replace)).foregroundStyle(widgetAccent)
                    }.buttonStyle(.plain).invalidatableContent()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 2) {
                        Text(context.state.title).font(.headline).lineLimit(1)
                        Text(context.state.artist).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                }
            } compactLeading: {
                if let image = liveArtwork(context.state, side: 22) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    MusixGlyph(color: widgetAccent, side: 18).frame(width: 18, height: 18)
                }
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill").foregroundColor(widgetAccent)
                        .contentTransition(.symbolEffect(.replace))
            } minimal: {
                Image(systemName: "music.note").foregroundColor(widgetAccent)
            }
        }
    }
}

// 2.8.0 fix 4: "Ahora suena" — card in the style of the Spotify widget Yitxhak showed: artwork top left,
// the MusiX logo top right, song + artist, and a big round play/pause button.
// 0.5.5: los datos llegan por el canal DOCUMENTADO app -> extensión, un snapshot en el contenedor
// compartido del App Group group.com.yax.musix.iphone (capability gratuita según la tabla
// oficial de Apple; el canal ActivityKit de antes no garantiza que la extensión vea las
// actividades de la app, y era la causa de «el widget home ni va»).
/// Rellena una continuación una sola vez: gana el primero que la toca (actividad real o temporizador).
private final class WidgetResumeOnce<Value>: @unchecked Sendable {
    private var fired = false
    private let lock = NSLock()
    func fire(_ cont: CheckedContinuation<Value, Never>, _ value: Value) {
        lock.lock()
        let go = !fired
        fired = true
        lock.unlock()
        if go { cont.resume(returning: value) }
    }
}

struct NowPlayingEntry: TimelineEntry, Sendable {
    let date: Date
    let title: String
    let artist: String
    let isPlaying: Bool
    let artwork: Data?
    let hasTrack: Bool
}

struct NowPlayingCardProvider: TimelineProvider, Sendable {
    private var fallback: NowPlayingEntry {
        NowPlayingEntry(date: Date(), title: "Musyx", artist: "Tu música", isPlaying: false, artwork: nil, hasTrack: false)
    }
    private func entry(from state: MusixNowPlayingAttributes.ContentState) -> NowPlayingEntry {
        NowPlayingEntry(date: Date(), title: state.title, artist: state.artist,
                        isPlaying: state.isPlaying, artwork: state.artwork, hasTrack: true)
    }
    // Fix 5 (la causa real de "el widget no saca la carátula"): la extensión de widget es OTRO proceso y
    // Activity.activities ahí solo ve las actividades creadas por la propia extensión — o sea, ninguna,
    // porque quien crea la actividad es la app. Por eso el widget se quedaba siempre en "MusiX / Tu música".
    // La vía que sí ve las actividades de la app desde la extensión es Activity.activityUpdates: al
    // suscribirse entrega primero las actividades ya activas (con su estado y carátula actuales).
    //
    // Fix 8 (la causa real de "el widget sale todo en cuadrados"): los cuadrados grises son el estado de
    // carga del widget, o sea que getTimeline no llegaba a responder. El withTaskGroup anterior esperaba a
    // que TODAS sus tareas hijas terminaran: si la secuencia de actividades del sistema no cerraba al
    // cancelarla, el completion nunca se llamaba y el widget se quedaba en cuadrados para siempre (la
    // política .never impedía reintentos). Ahora el primero que llega (actividad real o temporizador de
    // 1,5 s) rellena el widget SIEMPRE, y la tarea que queda esperando no bloquea nada.
    private func currentEntry() async -> NowPlayingEntry {
        // 0.5.5: vía durable — el snapshot que la app escribe en el contenedor compartido en cada
        // cambio de canción/estado (y vacía al parar). Es el canal con garantía Apple; el canal
        // ActivityKit de abajo se conserva como respaldo.
        if let snap = NowPlayingSnapshot.read() {
            return NowPlayingEntry(date: Date(), title: snap.state.title, artist: snap.state.artist,
                                   isPlaying: snap.state.isPlaying, artwork: snap.artwork, hasTrack: true)
        }
        // Vía inmediata: si el proceso ya ve una actividad activa, no hay que esperar al canal.
        if let state = Activity<MusixNowPlayingAttributes>.activities.first?.content.state {
            return entry(from: state)
        }
        let once = WidgetResumeOnce<NowPlayingEntry>()
        return await withCheckedContinuation { (cont: CheckedContinuation<NowPlayingEntry, Never>) in
            Task {
                for await activity in Activity<MusixNowPlayingAttributes>.activityUpdates
                where activity.activityState == .active {
                    once.fire(cont, entry(from: activity.content.state))
                    return
                }
                once.fire(cont, fallback)
            }
            Task {
                // Sin actividad activa la secuencia se queda esperando: a los 2,2 s se rinde y
                // el widget muestra el estado neutro en vez de quedarse cargando en cuadrados.
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                once.fire(cont, fallback)
            }
        }
    }
    func placeholder(in context: Context) -> NowPlayingEntry { fallback }
    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        // Snapshot es para la galería de widgets: instantáneo, sin esperar al canal de actividades.
        if let snap = NowPlayingSnapshot.read() {
            completion(NowPlayingEntry(date: Date(), title: snap.state.title, artist: snap.state.artist,
                                       isPlaying: snap.state.isPlaying, artwork: snap.artwork, hasTrack: true))
        } else if let state = Activity<MusixNowPlayingAttributes>.activities.first?.content.state {
            completion(entry(from: state))
        } else {
            completion(fallback)
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        // Reloaded by the app (and by the transport intent) every time the song or play/pause changes.
        Task {
            let entry = await currentEntry()
            // .after (no .never): si una recarga pedida por la app se pierde, el widget reintenta solo
            // en vez de quedarse congelado; la app lo sigue recargando al cambiar de canción.
            completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(10 * 60))))
        }
    }
}

struct NowPlayingCardView: View {
    let entry: NowPlayingEntry
    @Environment(\.widgetFamily) var family
    @Environment(\.widgetRenderingMode) private var renderMode
    private var full: Bool { renderMode == .fullColor }
    private var titleInk: Color { full ? .white : .primary }
    private var subInk: Color { full ? Color(white: 0.7) : .secondary }

    var body: some View {
        Group {
            if family == .systemMedium { medium } else { small }
        }
        .widgetURL(URL(string: "musix://play"))
        .containerBackground(for: .widget) { WidgetBackground() }
    }

    private func art(_ side: CGFloat) -> some View {
        Group {
            if let data = entry.artwork, let image = UIImage(data: data) {
                Image(uiImage: widgetBitmap(image, side: side)).resizable().scaledToFill().frame(width: side, height: side).clipped()
            } else {
                ZStack {
                    Color(white: 0.16)
                    MusixGlyph(color: widgetAccent, side: side * 0.56).padding(side * 0.22)
                }.frame(width: side, height: side)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: max(8, side * 0.14)))
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                art(58)
                Spacer(minLength: 0)
                MusixGlyph(color: full ? .white : .primary, side: 20).frame(width: 20, height: 20)
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.system(size: 14, weight: .bold)).foregroundColor(titleInk)
                        .lineLimit(2).minimumScaleFactor(0.85)
                    Text(entry.artist).font(.system(size: 12)).foregroundColor(subInk).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button(intent: MusixTransportIntent(action: .toggle)) {
                    RoundPlay(symbol: entry.isPlaying ? "pause.fill" : "play.fill", side: 42, glyph: 19)
                }.buttonStyle(.plain)
            }
        }
    }

    private var medium: some View {
        HStack(spacing: 14) {
            art(118)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Musyx").font(.system(size: 13, weight: .bold, design: .serif)).foregroundColor(subInk)
                    Spacer(minLength: 0)
                    MusixGlyph(color: full ? .white : .primary, side: 22).frame(width: 22, height: 22)
                }
                Spacer(minLength: 0)
                Text(entry.title).font(.system(size: 17, weight: .bold)).foregroundColor(titleInk).lineLimit(2)
                Text(entry.artist).font(.subheadline).foregroundColor(subInk).lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 22) {
                    Button(intent: MusixTransportIntent(action: .previous)) {
                        Image(systemName: "backward.end.fill").font(.system(size: 16, weight: .semibold))
                            .foregroundColor(titleInk).frame(width: 32, height: 32)
                    }
                    Button(intent: MusixTransportIntent(action: .toggle)) {
                        RoundPlay(symbol: entry.isPlaying ? "pause.fill" : "play.fill", side: 46, glyph: 21)
                    }
                    Button(intent: MusixTransportIntent(action: .next)) {
                        Image(systemName: "forward.end.fill").font(.system(size: 16, weight: .semibold))
                            .foregroundColor(titleInk).frame(width: 32, height: 32)
                    }
                }.buttonStyle(.plain)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MusixNowPlayingWidget: Widget {
    let kind: String = "MusixNowPlayingWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NowPlayingCardProvider()) { entry in NowPlayingCardView(entry: entry) }
            .configurationDisplayName("Ahora suena")
            .description("La canción que está sonando, con su carátula y un botón grande de play.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// 3.2.4 (petición suya, «mejora los widget para radio»): botón grande que pone o pausa la última
// emisora de radio (o la primera si nunca se usó), sin abrir la app. Mismo estilo que el botón de play.
struct RadioButtonWidgetView: View {
    @Environment(\.widgetRenderingMode) private var renderMode
    private var ink: Color { renderMode == .fullColor ? widgetAccent : Color.primary }
    var body: some View {
        VStack(spacing: 8) {
            Button(intent: MusixRadioIntent()) {
                ZStack {
                    Circle().fill(ink.opacity(0.15)).frame(width: 76, height: 76)
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 30, weight: .semibold)).foregroundColor(ink)
                }
            }.buttonStyle(.plain)
            Text("Radio").font(.system(size: 13, weight: .bold, design: .serif)).foregroundColor(ink)
        }
        .containerBackground(for: .widget) { WidgetBackground() }
    }
}

struct MusixRadioWidget: Widget {
    let kind: String = "MusixRadioWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MusixProvider()) { _ in RadioButtonWidgetView() }
            .configurationDisplayName("Radio")
            .description("Pone o pausa tu última emisora de radio sin abrir la app.")
            .supportedFamilies([.systemSmall])
    }
}

/// 2.8.0 fix 4: a WidgetBundle takes at most 5 widgets; nesting another bundle's body is the way to have 6
/// without removing any of the existing ones.
struct MusixMoreWidgets: WidgetBundle {
    var body: some Widget {
        MusixNowPlayingActivity()
        MusixNowPlayingWidget()
        MusixRadioWidget()
    }
}

@main
struct MusixWidgetBundle: WidgetBundle {
    var body: some Widget {
        MusixLogoWidget()
        // 0.5.7 (petición suya): fuera los dos widgets «Reproducir» de inicio (el de controles y
        // el botón de play). Sus structs se conservan por si quiere recuperarlos.
        MusixLockWidget()
        MusixMoreWidgets().body
    }
}
