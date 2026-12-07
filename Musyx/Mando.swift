import Foundation
import SwiftUI
import Security
import Combine
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// Mando 2.0.
// 0.6.2 (pedido suyo: «el Mando estaba con lo de Google; ponlo con lo mismo de ahora, usuario y
// contraseña, que ya inicia sesión directamente»): el Mando ya NO usa Firebase/Google. Usa la MISMA
// cuenta Musyx de Cuenta (sesión Clerk de usuario y contraseña) y el mismo servidor de la copia
// online (musyx-lab-api). Si la sesión de la app está iniciada, el Mando se conecta solo.
// Los dispositivos de la misma cuenta aparecen en una lista, como AirPlay; eliges en cuál suena la música
// y desde cualquiera de los demás la controlas. Solo suena en un dispositivo a la vez (el que eliges).
// Servidor: el estado de cada dispositivo y las órdenes son filas JSON por cuenta; las órdenes van en
// una fila aparte del estado para que el latido de un dispositivo nunca pise una orden pendiente.

private enum MandoKeychain {
    static func save(_ value: String, key: String) {
        let data = Data(value.utf8)
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "musix.mando", kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }
    static func load(key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "musix.mando", kSecAttrAccount as String: key,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func delete(key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "musix.mando", kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
    }
}

struct MandoDevice: Identifiable, Equatable {
    let id: String
    var name: String
    var kind: String
    var title: String
    var artist: String
    var playing: Bool
    var lastSeen: Date
    var position: Double = 0
    var duration: Double = 0
    var positionAt: Date = .distantPast
    var volume: Double = 1
    var onlineID: String = ""
    var onlineTitle: String = ""
    var onlineArtist: String = ""
    var onlineSource: String = ""
    var streamURL: String = ""
    var artworkURL: String = ""
    var artworkData: String = ""
    var songKey: String {
        onlineID.isEmpty ? ListeningStats.key(title: title, artist: artist) : (onlineSource + ":" + onlineID)
    }
    /// posición estimada ahora mismo (sigue avanzando mientras suena)
    var livePosition: Double { playing ? min(duration > 0 ? duration : .greatestFiniteMagnitude, position + max(0, Date().timeIntervalSince(positionAt))) : position }
    var online: Bool { Date().timeIntervalSince(lastSeen) < 75 }
}

struct MandoSongChoice: Identifiable {
    let id = UUID()
    let target: MandoDevice
    let songs: [MandoDevice]
}

struct MandoError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class MandoService: ObservableObject {
    static let shared = MandoService()
    @Published private(set) var signedIn = false
    @Published private(set) var devices: [MandoDevice] = []
    @Published private(set) var outputID = ""
    @Published private(set) var status = ""
    @Published private(set) var choosingOutput = false
    @Published var songChoice: MandoSongChoice?
    private var outputRequestActive = false
    private var coverCacheKey = ""
    private var coverCacheData = ""
    @Published var deviceName: String = UserDefaults.standard.string(forKey: "mandoDeviceName") ?? UIDevice.current.name {
        didSet { UserDefaults.standard.set(deviceName, forKey: "mandoDeviceName") }
    }
    var library: MusicLibrary? { MusicLibrary.shared }

    let deviceID: String = {
        if let id = UserDefaults.standard.string(forKey: "mandoDeviceID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "mandoDeviceID")
        return id
    }()
    private var loop: Task<Void, Never>?
    /// 0.6.2: persistidos: una orden ya aplicada NO se repite aunque la app se cierre y se abra.
    private var lastCmdSeq = UserDefaults.standard.integer(forKey: "mandoLastCmdSeq") { didSet { UserDefaults.standard.set(lastCmdSeq, forKey: "mandoLastCmdSeq") } }
    private var lastServerSeq = UserDefaults.standard.integer(forKey: "mandoLastServerSeq") { didSet { UserDefaults.standard.set(lastServerSeq, forKey: "mandoLastServerSeq") } }
    private var lastHeartbeat = Date.distantPast
    private var lastSnapshot = ""
    var isMeOutput: Bool { outputID == deviceID }

    // 0.6.2: el mismo servidor que la copia online de Cuenta; la sesión es la de la cuenta Musyx.
    private let base = "https://musyx-lab-api.yax-for-ai.workers.dev/"
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCache = nil; config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    init() {
        // 0.6.2: la sesión vieja del Mando era de Firebase (Google) y ya no sirve: se borra del llavero.
        MandoKeychain.delete(key: "refresh"); MandoKeychain.delete(key: "email")
    }

    // MARK: sesión (la misma de Cuenta, sin otro acceso)
    /// La sesión del Mando ES la de la cuenta Musyx. La app y la vista llaman a esto cuando cambia.
    func syncSession() {
        let active = MusyxAccount.shared.userID != nil
        guard active != signedIn else { return }
        if active {
            signedIn = true; status = ""
            startLoop()
            Task { await refreshDevices() }
        } else {
            loop?.cancel(); loop = nil
            signedIn = false; devices = []; outputID = ""; status = ""; songChoice = nil; lastCmdSeq = 0; lastServerSeq = 0
        }
    }
    /// Se llama ANTES de cerrar la sesión de la cuenta, con el token todavía válido, para quitar
    /// este dispositivo de la lista. Si ya no hay sesión, no hace nada (la fila queda obsoleta y se
    /// descarta por antigüedad).
    func signOutDevice() async {
        guard signedIn else { return }
        _ = try? await request("DELETE", path: "v1/mando/device/" + deviceID)
        loop?.cancel(); loop = nil
        signedIn = false; devices = []; outputID = ""; status = ""; songChoice = nil; lastCmdSeq = 0; lastServerSeq = 0
    }

    // MARK: HTTP (mismo contrato que la copia online: Bearer con el token de la sesión Clerk)
    private func request(_ method: String, path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        guard MusyxAccount.shared.userID != nil else { throw MandoError(message: L("Inicia sesión en Cuenta para usar el Mando.")) }
        var req = URLRequest(url: URL(string: base + path)!, timeoutInterval: 20)
        req.httpMethod = method
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        req.setValue("Bearer " + (try await MusyxAccount.shared.token()), forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if http.statusCode == 401 || http.statusCode == 403 {
                // Mismo contrato que la copia: la cuenta borrada cierra la sesión local y no reintenta.
                if (json["error"] as? String) == "account_deleted" {
                    await MusyxAccount.shared.closeDeletedAccountSession()
                    throw MandoError(message: L("Esta cuenta ya no existe. Se ha cerrado la sesión en este dispositivo."))
                }
                throw MandoError(message: L("Inicia sesión en Cuenta para usar el Mando."))
            }
            if http.statusCode == 404 { throw MandoError(message: L("El Mando todavía no está activado en el servidor. Prueba más tarde.")) }
            throw MandoError(message: (json["error"] as? String) ?? "Error \(http.statusCode)")
        }
        return json
    }
    private func string(_ field: String, _ f: [String: Any]) -> String { f[field] as? String ?? "" }
    private func number(_ field: String, _ f: [String: Any]) -> Double { (f[field] as? NSNumber)?.doubleValue ?? 0 }
    private func flag(_ field: String, _ f: [String: Any]) -> Bool { (f[field] as? NSNumber)?.boolValue ?? false }
    private func date(_ field: String, _ f: [String: Any]) -> Date {
        guard let s = f[field] as? String else { return .distantPast }
        let precise = ISO8601DateFormatter(); precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = precise.date(from: s) { return d }
        return ISO8601DateFormatter().date(from: s) ?? .distantPast
    }

    // MARK: estado de este dispositivo
    private func nowPlayingFields() -> [String: Any] {
        guard let library else { return [:] }
        let song = library.currentSong
        let iso = ISO8601DateFormatter()
        var f: [String: Any] = [
            "name": deviceName, "kind": UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : (UIDevice.current.userInterfaceIdiom == .mac ? "Mac" : "iPhone"),
            "title": song?.displayTitle ?? "", "artist": song?.displayArtist ?? "",
            "playing": library.isPlaying || library.online.isPlaying, "position": library.elapsed, "duration": library.duration,
            "positionAt": iso.string(from: Date()), "lastSeen": iso.string(from: Date()),
            "onlineId": song?.onlineTrack?.id ?? "", "volume": library.volume
        ]
        f["onlineTitle"] = song?.onlineTrack?.title ?? ""
        f["onlineArtist"] = song?.onlineTrack?.artist ?? ""
        f["onlineSource"] = song?.onlineTrack?.source.rawValue ?? ""
        f["streamURL"] = song?.onlineTrack?.streamURL?.absoluteString ?? ""
        f["artworkURL"] = song?.onlineTrack?.artworkURL?.absoluteString ?? ""
        // Una miniatura de 160 px, no el archivo de audio ni la carátula original.
        let image = song.flatMap { library.artwork[$0.id] } ?? library.online.cover
        let coverKey = (song?.id.uuidString ?? "") + ":" + (image.map { String(describing: ObjectIdentifier($0)) } ?? "")
        if coverKey != coverCacheKey {
            coverCacheKey = coverKey
            coverCacheData = ArtworkImage.shrink(image, to: 160)?.jpegData(compressionQuality: 0.65)?.base64EncodedString() ?? ""
        }
        f["artworkData"] = coverCacheData
        return f
    }
    private func heartbeat(force: Bool = false) async {
        guard signedIn else { return }
        let fields = nowPlayingFields()
        guard !fields.isEmpty else { return }
        let snapshot = [string("title", fields), string("artist", fields), string("onlineId", fields), string("artworkData", fields), String(flag("playing", fields))].joined(separator: "|")
        if !force, snapshot == lastSnapshot, Date().timeIntervalSince(lastHeartbeat) < 25 { return }
        lastSnapshot = snapshot; lastHeartbeat = Date()
        do { _ = try await request("PUT", path: "v1/mando/device", body: ["deviceId": deviceID, "state": fields]) } catch { status = error.localizedDescription }
    }

    // MARK: bucle (solo con la app abierta, para gastar poco)
    func startLoop() {
        loop?.cancel()
        loop = Task { @MainActor [weak self] in
            await self?.heartbeat(force: true)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: self?.pollDelay() ?? 4_000_000_000)
                if Task.isCancelled { return }
                guard let self, self.signedIn else { return }
                if UIApplication.shared.applicationState != .active { continue }
                await self.pollOwnCommands()
                await self.heartbeat()
                if self.listening { await self.refreshDevices() }
            }
        }
    }
    /// Ritmo del bucle. Rápido (1 s) justo después de tocar un botón, 2 s con el Mando abierto o con
    /// música sonando aquí, y 5 s si no pasa nada.
    fileprivate var fastUntil = Date.distantPast
    private func pollDelay() -> UInt64 {
        if Date() < fastUntil { return 1_000_000_000 }
        if listening || (library?.isPlaying ?? false) || (library?.online.isPlaying ?? false) { return 2_000_000_000 }
        return 5_000_000_000
    }
    /// Tras una orden: refresca la lista enseguida (sin esperar al siguiente ciclo) para que el botón refleje el cambio.
    private func refreshSoon() {
        fastUntil = Date().addingTimeInterval(20)
        Task { @MainActor [weak self] in
            for delay in [700_000_000, 1_200_000_000] as [UInt64] {
                try? await Task.sleep(nanoseconds: delay)
                await self?.refreshDevices()
            }
        }
    }
    /// La pantalla Mando abierta pide la lista de dispositivos con más frecuencia.
    var listening = false
    @discardableResult
    func refreshDevices() async -> Bool {
        guard signedIn else { return false }
        do {
            // Las dos lecturas a la vez (antes una detrás de otra)
            async let devicesCall = request("GET", path: "v1/mando/devices")
            async let stateCall = request("GET", path: "v1/mando/state?deviceId=" + deviceID)
            let json = try await devicesCall
            let rows = json["devices"] as? [[String: Any]] ?? []
            var list: [MandoDevice] = []
            for row in rows {
                guard let id = row["deviceId"] as? String, let fields = row["state"] as? [String: Any] else { continue }
                list.append(device(id: id, fields: fields))
            }
            devices = list.sorted { $0.name < $1.name }
            let state = (try? await stateCall) ?? [:]
            if let out = state["outputDevice"] as? String { outputID = out }
            return true
        } catch {
            status = error.localizedDescription
            return false
        }
    }

    // MARK: órdenes
    /// Envía una orden al dispositivo de destino (fila de órdenes de ese dispositivo; él la lee en su siguiente ronda).
    private func send(_ cmd: String, to target: String, arg: Double = 0, extra: [String: Any] = [:]) async {
        guard signedIn else { return }
        var f: [String: Any] = ["cmd": cmd, "cmdArg": arg, "cmdSeq": Int(Date().timeIntervalSince1970 * 1000) % 2_000_000_000,
                                "cmdFrom": deviceID, "cmdAt": ISO8601DateFormatter().string(from: Date())]
        for (k, v) in extra { f[k] = v }
        do { _ = try await request("POST", path: "v1/mando/command/" + target, body: f) } catch { status = error.localizedDescription }
    }
    func control(_ cmd: String, arg: Double = 0) async {
        guard !choosingOutput, songChoice == nil else { return }
        let target = outputID.isEmpty ? deviceID : outputID
        fastUntil = Date().addingTimeInterval(20)
        // El botón cambia al instante en pantalla; la confirmación real llega después
        if let i = devices.firstIndex(where: { $0.id == target }) {
            var d = devices[i]
            switch cmd {
            case "toggle": d.position = d.livePosition; d.positionAt = Date(); d.playing.toggle()
            case "play": d.position = d.livePosition; d.positionAt = Date(); d.playing = true
            case "pause": d.position = d.livePosition; d.positionAt = Date(); d.playing = false
            case "seek": d.position = arg; d.positionAt = Date()
            case "volume": d.volume = arg
            default: break
            }
            devices[i] = d
        }
        if target == deviceID { apply(cmd: cmd, arg: arg); await heartbeat(force: true) }
        else { await send(cmd, to: target, arg: arg); refreshSoon() }
    }
    private func device(id: String, fields f: [String: Any]) -> MandoDevice {
        MandoDevice(id: id, name: string("name", f), kind: string("kind", f), title: string("title", f), artist: string("artist", f),
                    playing: flag("playing", f), lastSeen: date("lastSeen", f), position: number("position", f),
                    duration: number("duration", f), positionAt: date("positionAt", f), volume: f["volume"] == nil ? 1 : number("volume", f),
                    onlineID: string("onlineId", f), onlineTitle: string("onlineTitle", f), onlineArtist: string("onlineArtist", f),
                    onlineSource: string("onlineSource", f), streamURL: string("streamURL", f),
                    artworkURL: string("artworkURL", f), artworkData: string("artworkData", f))
    }
    private func localDevice() -> MandoDevice {
        device(id: deviceID, fields: nowPlayingFields())
    }
    private func availableDevices() -> [MandoDevice] {
        var list = devices.filter { $0.id != deviceID && $0.online }
        list.append(localDevice())
        return list
    }
    private func candidates(for target: MandoDevice, in list: [MandoDevice]) -> [MandoDevice] {
        // Con dos dispositivos se muestran las dos canciones, incluso si una está en pausa.
        // Con más dispositivos se conserva una opción por canción distinta.
        var seen = Set<String>()
        let ordered = [target] + list.filter { $0.id != target.id }
        return ordered.filter { !$0.title.isEmpty && seen.insert($0.songKey).inserted }
    }
    /// No cambia nada hasta resolver qué canción quiere el usuario.
    func setOutput(_ targetID: String) async {
        guard signedIn, !outputRequestActive else { return }
        outputRequestActive = true; choosingOutput = true; status = ""
        defer { outputRequestActive = false; choosingOutput = false }
        await heartbeat(force: true)
        guard await refreshDevices() else { status = "No se ha podido actualizar el Mando. Prueba otra vez."; return }
        let list = availableDevices()
        guard let target = list.first(where: { $0.id == targetID }) else { status = "Ese dispositivo ya no está conectado."; return }
        let songs = candidates(for: target, in: list)
        if songs.count > 1 {
            songChoice = MandoSongChoice(target: target, songs: songs)
            return
        }
        if let song = songs.first { await transfer(song, to: target, in: list, explicitChoice: false) }
        else {
            do { _ = try await request("PUT", path: "v1/mando/output", body: ["deviceId": targetID]); outputID = targetID }
            catch { status = error.localizedDescription }
        }
    }
    func chooseSong(_ source: MandoDevice, for choice: MandoSongChoice) async {
        guard signedIn, !outputRequestActive else { return }
        outputRequestActive = true; choosingOutput = true; status = ""
        defer { outputRequestActive = false; choosingOutput = false }
        guard await refreshDevices() else { status = "No se ha podido actualizar el Mando. Prueba otra vez."; return }
        let list = availableDevices()
        guard let target = list.first(where: { $0.id == choice.target.id }),
              let fresh = list.first(where: { $0.id == source.id }), fresh.songKey == source.songKey else {
            songChoice = nil
            status = "La canción o el dispositivo han cambiado. Toca de nuevo el dispositivo para elegir."
            return
        }
        await transfer(fresh, to: target, in: list, explicitChoice: true)
        songChoice = nil
    }
    private func transfer(_ song: MandoDevice, to target: MandoDevice, in list: [MandoDevice], explicitChoice: Bool) async {
        // Si ya está cargada en el destino, no la volvemos a cargar ni reiniciamos su posición.
        let keepTarget = song.id == target.id || song.songKey == target.songKey
        if !keepTarget, target.id == deviceID, song.onlineID.isEmpty,
           library?.songs.contains(where: { ListeningStats.key(title: $0.displayTitle, artist: $0.displayArtist) == ListeningStats.key(title: song.title, artist: song.artist) }) != true {
            status = "\(song.title) no está en este dispositivo. Importa el mismo archivo."
            return
        }
        let play = explicitChoice || song.playing
        do { _ = try await request("PUT", path: "v1/mando/output", body: ["deviceId": target.id]) }
        catch { status = error.localizedDescription; return }
        outputID = target.id
        // Nunca mandar pausa y handoff al mismo destino: la última orden pisaba la anterior.
        for other in list where other.id != target.id {
            if other.id == deviceID { apply(cmd: "pause", arg: 0) }
            else { await send("pause", to: other.id) }
        }
        if keepTarget {
            if target.id == deviceID { apply(cmd: play ? "play" : "pause", arg: 0) }
            else { await send(play ? "play" : "pause", to: target.id) }
        } else {
            let extra: [String: Any] = ["handTitle": song.title, "handArtist": song.artist,
                "handOnlineId": song.onlineID, "handOnlineTitle": song.onlineTitle, "handOnlineArtist": song.onlineArtist,
                "handSource": song.onlineSource, "handStreamURL": song.streamURL, "handArtworkURL": song.artworkURL, "handPlay": play]
            if target.id == deviceID {
                handOff(title: song.title, artist: song.artist, onlineId: song.onlineID, onlineTitle: song.onlineTitle,
                        onlineArtist: song.onlineArtist, position: song.livePosition, play: play,
                        source: song.onlineSource, streamURL: song.streamURL, artworkURL: song.artworkURL)
            } else { await send("handoff", to: target.id, arg: song.livePosition, extra: extra) }
        }
        await heartbeat(force: true)
        refreshSoon()
    }
    private func pollOwnCommands() async {
        guard signedIn, !outputRequestActive else { return }
        // Cola de órdenes + ack perezoso: confirmamos en ESTA lectura lo ya visto (sin petición
        // extra) y el servidor lo borra. Si la app se cierra antes del ack, la orden vuelve a
        // llegar pero cmdSeq (persistido) la descarta: nunca se aplica dos veces, ni tras relanzar.
        guard let json = try? await request("GET", path: "v1/mando/state?deviceId=" + deviceID + "&ack=\(lastServerSeq)"),
              let rows = json["commands"] as? [[String: Any]] else { return }
        var maxServer = lastServerSeq
        var applied = false
        for f in rows {
            maxServer = max(maxServer, Int(number("seq", f)))
            let seq = Int(number("cmdSeq", f))
            guard seq != 0, seq != lastCmdSeq else { continue }
            let first = lastCmdSeq == 0
            lastCmdSeq = seq
            // la primera vez (app recién instalada) no se ejecuta una orden vieja
            if first, Date().timeIntervalSince(date("cmdAt", f)) > 30 { continue }
            let cmd = string("cmd", f)
            let arg = number("cmdArg", f)
            if cmd == "handoff" {
                handOff(title: string("handTitle", f), artist: string("handArtist", f), onlineId: string("handOnlineId", f),
                        onlineTitle: string("handOnlineTitle", f), onlineArtist: string("handOnlineArtist", f), position: arg, play: flag("handPlay", f),
                        source: string("handSource", f), streamURL: string("handStreamURL", f), artworkURL: string("handArtworkURL", f))
            } else { apply(cmd: cmd, arg: arg) }
            applied = true
        }
        if maxServer != lastServerSeq { lastServerSeq = maxServer }
        if applied { await heartbeat(force: true) }
    }
    private func apply(cmd: String, arg: Double) {
        guard let library else { return }
        let playing = library.isPlaying || library.online.isPlaying
        switch cmd {
        case "play": if !playing { library.togglePlayback() }
        case "pause": if playing { library.togglePlayback() }
        case "toggle": library.togglePlayback()
        case "next": library.next()
        case "previous": library.previous()
        case "seek": library.seek(to: arg)
        case "volume": library.volume = min(1, max(0, arg))
        default: break
        }
    }
    private func handOff(title: String, artist: String, onlineId: String, onlineTitle: String, onlineArtist: String, position: Double, play: Bool, source: String = "", streamURL: String = "", artworkURL: String = "") {
        guard let library else { return }
        let key = ListeningStats.key(title: title, artist: artist)
        if let local = library.songs.first(where: { ListeningStats.key(title: $0.displayTitle, artist: $0.displayArtist) == key }) {
            library.play(local)
            if position > 2 { Task { @MainActor in try? await Task.sleep(nanoseconds: 700_000_000); library.seek(to: position) } }
            if !play { Task { @MainActor in try? await Task.sleep(nanoseconds: 900_000_000); if library.isPlaying { library.togglePlayback() } } }
        } else if !onlineId.isEmpty {
            let track = OnlineTrack(id: onlineId, source: OnlineSource(rawValue: source) ?? .youtube, title: onlineTitle.isEmpty ? title : onlineTitle, artist: onlineArtist.isEmpty ? artist : onlineArtist, artworkURL: URL(string: artworkURL), streamURL: URL(string: streamURL))
            library.performStartOnline(track, list: [track])
            if position > 2 { Task { @MainActor in try? await Task.sleep(nanoseconds: 2_500_000_000); library.seek(to: position) } }
        } else {
            status = "\(title) no está en este dispositivo. Importa el mismo archivo o ponla desde Streaming."
        }
    }
}

struct MandoView: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    @ObservedObject private var mando = MandoService.shared
    @ObservedObject private var account = MusyxAccount.shared
    @State private var seek = 0.0
    @State private var volumeDrag = 1.0
    @State private var volumeEditing = false
    private func icon(_ kind: String) -> String {
        switch kind { case "iPad": return "ipad"; case "Mac": return "laptopcomputer"; default: return "iphone" }
    }
    private func subtitle(_ device: MandoDevice) -> String {
        if !device.online { return "Sin conexión" }
        if device.title.isEmpty { return "Libre" }
        let prefix = device.playing ? "Sonando: " : "En pausa: "
        return prefix + device.title
    }
    private var output: MandoDevice? { mando.devices.first(where: { $0.id == (mando.outputID.isEmpty ? mando.deviceID : mando.outputID) }) }
    /// 0.6.2: sin acceso propio ni Google. El Mando usa la sesión de la cuenta Musyx (Cuenta).
    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mando 2.0").font(.title2.weight(.bold))
            Text("El Mando usa tu cuenta Musyx, la misma de Cuenta: inicia sesión allí con tu nombre de usuario y tu contraseña y el Mando se conecta solo, sin otro acceso.")
                .font(.footnote).foregroundStyle(.secondary)
            Label("Abre Cuenta desde el avatar de cualquier pestaña para entrar o crear tu cuenta.", systemImage: "person.crop.circle")
                .font(.footnote.weight(.semibold)).foregroundStyle(accent)
        }.padding(16).modifier(MusixGlass(accent: accent, radius: 24))
    }
    private var devicesList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Dispositivos de tu cuenta").font(.headline)
            if mando.devices.isEmpty { Text("Buscando…").font(.footnote).foregroundStyle(.secondary) }
            ForEach(mando.devices) { device in
                let selected = device.id == (mando.outputID.isEmpty ? mando.deviceID : mando.outputID)
                Button { Haptics.select(); Task { await mando.setOutput(device.id) } } label: {
                    HStack(spacing: 14) {
                        Image(systemName: icon(device.kind)).font(.title3).frame(width: 44, height: 44)
                            .background((selected ? accent : Color.white).opacity(selected ? 0.9 : 0.1), in: Circle())
                            .foregroundStyle(selected ? Color.black : Color.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name + (device.id == mando.deviceID ? " (este)" : "")).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text(subtitle(device))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if selected { Image(systemName: "speaker.wave.2.fill").foregroundStyle(accent) }
                    }.padding(12).modifier(MusixGlass(accent: accent, radius: 24))
                }.buttonStyle(MusixPressStyle()).disabled(mando.choosingOutput || (!device.online && device.id != mando.deviceID))
            }
        }
    }
    private var controls: some View {
        VStack(spacing: 12) {
            if let output {
                Text(output.title.isEmpty ? "Nada sonando" : output.title).font(.headline).lineLimit(1)
                Text(output.title.isEmpty ? "" : output.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 34) {
                Button { Task { await mando.control("previous") } } label: { Image(systemName: "backward.fill").font(.title2) }
                Button { Task { await mando.control("toggle") } } label: { Image(systemName: (output?.playing ?? false) ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 54)) }
                Button { Task { await mando.control("next") } } label: { Image(systemName: "forward.fill").font(.title2) }
            }.foregroundStyle(accent).buttonStyle(.plain)
            if let output, output.duration > 1 {
                MandoSeek(device: output, accent: accent) { value in Task { await mando.control("seek", arg: value) } }
            }
            HStack {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: Binding(get: { volumeEditing ? volumeDrag : (output?.volume ?? 1) }, set: { v in volumeDrag = v }), in: 0...1) { editing in
                    if editing { volumeDrag = output?.volume ?? 1; volumeEditing = true }
                    else { volumeEditing = false; Task { await mando.control("volume", arg: volumeDrag) } }
                }
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            }.tint(accent)
            Text("Controla el dispositivo marcado con el altavoz.").font(.caption2).foregroundStyle(.secondary)
        }.padding(16).frame(maxWidth: .infinity).modifier(MusixGlass(accent: accent, radius: 24))
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !mando.signedIn {
                    connectCard
                } else {
                    HStack {
                        Label(account.username ?? L("Tu cuenta Musyx"), systemImage: "person.crop.circle").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text("La sesión se cierra desde Cuenta").font(.caption2).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Nombre de este dispositivo").font(.footnote).foregroundStyle(.secondary)
                        TextField("Nombre", text: $mando.deviceName).multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                    }
                    devicesList
                    controls.disabled(mando.choosingOutput || mando.songChoice != nil)
                    if mando.choosingOutput { ProgressView("Preparando dispositivo…") }
                }
                if !mando.status.isEmpty { Text(mando.status).font(.footnote).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading) }
                Text("Elige el dispositivo donde quieres escuchar. Si hay canciones diferentes, elige cuál debe sonar antes de hacer el cambio. Si eliges la que ya está en el destino, no se reinicia. Las canciones tienen que estar también en el otro dispositivo (mismo archivo importado) o ser de Streaming. Los dispositivos se actualizan con la app abierta.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }
        .background(Color.black).navigationTitle("Mando").tint(accent)
        .onAppear {
            mando.listening = true
            mando.syncSession()
        }
        .onDisappear { mando.listening = false }
        .task { await account.refresh(); mando.syncSession() }
        .onChange(of: account.userID) { _, _ in mando.syncSession() }
        .sheet(item: $mando.songChoice) { choice in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("¿Qué canción quieres escuchar?").font(.title2.bold())
                        Text(L("Sonará en ") + choice.target.name).font(.subheadline).foregroundStyle(.secondary)
                        ForEach(choice.songs) { song in
                            Button {
                                Task { await mando.chooseSong(song, for: choice) }
                            } label: {
                                HStack(spacing: 14) {
                                    MandoSongCover(device: song, accent: accent)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(song.title).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                        Text(song.artist).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                        Text(song.name + (song.playing ? " · Sonando" : " · En pausa"))
                                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(accent)
                                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                            }.buttonStyle(.plain).disabled(mando.choosingOutput)
                        }
                        if mando.choosingOutput { ProgressView("Cambiando dispositivo…") }
                        Text("Hasta que elijas no se cambia la música. Cancelar lo deja todo como está.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.padding(20)
                }.background(Color.black).navigationTitle("Elegir canción").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("Cancelar") { mando.songChoice = nil }.disabled(mando.choosingOutput)
                    } }
            }.tint(accent).preferredColorScheme(.dark)
                .interactiveDismissDisabled(mando.choosingOutput)
        }
    }
}


/// Barra de posición del dispositivo que suena: se mueve sola y manda la orden al soltar.
struct MandoSeek: View {
    let device: MandoDevice
    let accent: Color
    let commit: (Double) -> Void
    @State private var dragging = false
    @State private var value = 0.0
    private func clock(_ t: Double) -> String { let s = Int(max(0, t)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 2) {
                Slider(value: Binding(get: { dragging ? value : min(device.livePosition, device.duration) }, set: { value = $0 }), in: 0...max(1, device.duration)) { editing in
                    if editing { value = device.livePosition; dragging = true } else { commit(value); dragging = false }
                }.tint(accent)
                HStack {
                    Text(clock(dragging ? value : device.livePosition)); Spacer(); Text(clock(device.duration))
                }.font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// Carátula del dispositivo remoto, con miniatura compartida y respaldo del catálogo.
private struct MandoSongCover: View {
    let device: MandoDevice
    let accent: Color
    private var image: UIImage? {
        guard let data = Data(base64Encoded: device.artworkData) else { return nil }
        return ArtworkImage.load(data: data, maxPixel: 160)
    }
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else if let url = URL(string: device.artworkURL), !device.artworkURL.isEmpty {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { placeholder }
                }
            } else { placeholder }
        }.frame(width: 76, height: 76).clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }
    private var placeholder: some View {
        ZStack { accent.opacity(0.15); Image(systemName: "music.note").font(.title).foregroundStyle(accent) }
    }
}
