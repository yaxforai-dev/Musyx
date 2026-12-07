// Capa de compatibilidad para el target macOS (3.5.x en preparación). SIN COMPILAR.
// En iOS este archivo no aporta nada: todo va dentro de #if os(macOS).
#if os(macOS)
import AppKit
import SwiftUI
import CoreGraphics


import AVFoundation
import CoreAudio

/// macOS no tiene AVAudioSession: el reproductor no necesita activar ni configurar una sesión.
/// Esta versión mínima conserva la API que usa el código para que compile igual y no hace nada.
final class AVAudioSession {
    static let sharedInstance_: AVAudioSession = {
        let session = AVAudioSession()
        RouteWatcher.shared.start()
        return session
    }()
    static func sharedInstance() -> AVAudioSession { sharedInstance_ }
    struct Category: Equatable { let raw: String; static let playback = Category(raw: "playback") }
    struct Mode: Equatable { let raw: String; static let `default` = Mode(raw: "default") }
    struct CategoryOptions: OptionSet { let rawValue: UInt }
    enum InterruptionType: UInt { case began = 1, ended = 0 }
    struct InterruptionOptions: OptionSet { let rawValue: UInt; static let shouldResume = InterruptionOptions(rawValue: 1) }
    enum RouteChangeReason: UInt { case oldDeviceUnavailable = 2 }
    struct Port { let portName: String }
    struct Route { let outputs: [Port] }
    var category: Category = .playback
    var mode: Mode = .default
    var categoryOptions: CategoryOptions = []
    /// Salida de audio real del Mac (dispositivo predeterminado de CoreAudio), para mostrar su nombre.
    var currentRoute: Route {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else { return Route(outputs: []) }
        var name: CFString = "" as CFString
        var nameSize = UInt32(MemoryLayout<CFString>.size)
        var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, $0) }
        return Route(outputs: status == noErr ? [Port(portName: name as String)] : [])
    }
    func setCategory(_ category: Category, mode: Mode = .default, options: CategoryOptions = []) throws {}
    func setActive(_ active: Bool) throws {}
    static let interruptionNotification = Notification.Name("MusyxMacNoAudioSessionInterruption")
    static let routeChangeNotification = Notification.Name("MusyxMacNoAudioSessionRouteChange")
    static let mediaServicesWereResetNotification = Notification.Name("MusyxMacNoAudioSessionReset")
}

/// Vigila la salida de audio del Mac con CoreAudio. Equivale a routeChangeNotification de iOS:
/// publica la notificación al cambiar la salida predeterminada o el destino de la salida integrada
/// (altavoz/auriculares del jack). Si la salida anterior era de auriculares (jack, Bluetooth, USB, AirPlay)
/// y ya no está, la razón es oldDeviceUnavailable, que hace que la app pause como en iOS.
final class RouteWatcher {
    static let shared = RouteWatcher()
    private var started = false
    private var lastWasHeadphones = false
    private var lastDevice = AudioObjectID(kAudioObjectUnknown)
    private func defaultOutput() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown); var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return id
    }
    private func isHeadphones(_ device: AudioObjectID) -> Bool {
        guard device != kAudioObjectUnknown else { return false }
        var transport: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
        var t = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &t, 0, nil, &size, &transport) == noErr else { return false }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeAirPlay:
            return true
        case kAudioDeviceTransportTypeBuiltIn:
            // Salida integrada: fuente de datos 'hdpn' = auriculares del jack, 'ispk' = altavoz.
            var source: UInt32 = 0; var sourceSize = UInt32(MemoryLayout<UInt32>.size)
            var d = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(device, &d, 0, nil, &sourceSize, &source) == noErr else { return false }
            return source == 0x6864706E // 'hdpn'
        default: return false
        }
    }
    private func changed() {
        let device = defaultOutput(); let nowHeadphones = isHeadphones(device)
        let lost = lastWasHeadphones && (device != lastDevice || !nowHeadphones)
        lastDevice = device; lastWasHeadphones = nowHeadphones
        var info: [AnyHashable: Any] = [:]
        if lost { info[AVAudioSessionRouteChangeReasonKey] = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue }
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: info)
    }
    func start() {
        guard !started else { return }; started = true
        lastDevice = defaultOutput(); lastWasHeadphones = isHeadphones(lastDevice)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main) { [weak self] _, _ in self?.changed() }
        // Cambio de altavoz a auriculares del jack dentro de la misma salida integrada.
        var d = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        if lastDevice != kAudioObjectUnknown {
            AudioObjectAddPropertyListenerBlock(lastDevice, &d, DispatchQueue.main) { [weak self] _, _ in self?.changed() }
        }
    }
}
let AVAudioSessionInterruptionTypeKey = "AVAudioSessionInterruptionTypeKey"
let AVAudioSessionInterruptionOptionKey = "AVAudioSessionInterruptionOptionKey"
let AVAudioSessionRouteChangeReasonKey = "AVAudioSessionRouteChangeReasonKey"

final class UIApplication {
    static let shared = UIApplication()
    static let didBecomeActiveNotification = NSApplication.didBecomeActiveNotification
    enum State { case active, inactive, background }
    var applicationState: State { NSApplication.shared.isActive ? .active : .inactive }
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
    func beginReceivingRemoteControlEvents() {}
}

typealias UIImage = NSImage
typealias UIColor = NSColor

extension NSImage {
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
    /// Equivalente al cgImage de UIImage (en NSImage es un método).
    var cgImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
    func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
    func pngData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
extension Image {
    init(uiImage: NSImage) { self.init(nsImage: uiImage) }
}
// NSColor(Color) ya existe en macOS 11+; no hace falta puente.

// MARK: - UIGraphicsImageRenderer
/// Equivalente mínimo sobre un bitmap de NSImage. OJO: el contexto es el de AppKit (origen ABAJO a la izquierda),
/// no el de UIKit; el código que coloca varias imágenes por filas debe tenerlo en cuenta (ver drawMosaic).
struct UIGraphicsImageRendererFormat {
    var scale: CGFloat = 1
    static func `default`() -> UIGraphicsImageRendererFormat { UIGraphicsImageRendererFormat() }
}
final class UIGraphicsImageRendererContext {
    let cgContext: CGContext
    init(_ cg: CGContext) { cgContext = cg }
}
struct UIGraphicsImageRenderer {
    let size: CGSize
    let format: UIGraphicsImageRendererFormat
    init(size: CGSize, format: UIGraphicsImageRendererFormat = .default()) { self.size = size; self.format = format }
    func image(actions: (UIGraphicsImageRendererContext) -> Void) -> NSImage {
        let w = max(1, Int((size.width * format.scale).rounded())), h = max(1, Int((size.height * format.scale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return NSImage(size: size) }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        actions(UIGraphicsImageRendererContext(graphics.cgContext))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - Tamaño de ventana y dispositivo
/// En macOS no existe horizontalSizeClass: la ventana de Mac se trata siempre como ancho regular.
enum UserInterfaceSizeClass { case compact, regular }
private struct MacHorizontalSizeClassKey: EnvironmentKey { static let defaultValue: UserInterfaceSizeClass? = .regular }
extension EnvironmentValues {
    var horizontalSizeClass: UserInterfaceSizeClass? {
        get { self[MacHorizontalSizeClassKey.self] }
        set { self[MacHorizontalSizeClassKey.self] = newValue }
    }
}
enum UIUserInterfaceIdiom { case phone, pad, mac }
final class UIDevice {
    static let current = UIDevice()
    var userInterfaceIdiom: UIUserInterfaceIdiom { .mac }
    var name: String { Host.current().localizedName ?? "Mac" }
}

// MARK: - EditMode
/// macOS no tiene el modo de edición de las listas de iOS: reordenar con .onMove y borrar con la tecla/arrastre
/// funcionan sin él. Este tipo existe para que el código compile; NO activa nada en Mac.
enum EditMode { case inactive, transient, active
    var isEditing: Bool { self != .inactive }
}
private struct MacEditModeKey: EnvironmentKey { static let defaultValue: Binding<EditMode>? = nil }
extension EnvironmentValues {
    var editMode: Binding<EditMode>? {
        get { self[MacEditModeKey.self] }
        set { self[MacEditModeKey.self] = newValue }
    }
}

// MARK: - Modificadores SwiftUI que solo existen en iOS (en Mac: equivalente nativo o sin efecto)
enum MacTitleDisplayMode { case automatic, inline, large }
enum TextInputAutocapitalization { case never, words, sentences, characters }
enum UIKeyboardType { case `default`, numberPad, emailAddress, URL, decimalPad, numbersAndPunctuation, phonePad, asciiCapable }

extension ToolbarItemPlacement {
    static var topBarLeading: ToolbarItemPlacement { .navigation }
    static var topBarTrailing: ToolbarItemPlacement { .primaryAction }
}
extension ListStyle where Self == InsetListStyle {
    /// En Mac, la lista agrupada equivalente es la inset.
    static var insetGrouped: InsetListStyle { .inset }
}
extension View {
    func navigationBarTitleDisplayMode(_ mode: MacTitleDisplayMode) -> some View { self }
    func textInputAutocapitalization(_ value: TextInputAutocapitalization?) -> some View { self }
    func keyboardType(_ type: UIKeyboardType) -> some View { self }
    /// En Mac no hay pantalla completa modal: se presenta como hoja.
    func fullScreenCover<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
    }
}
#endif
