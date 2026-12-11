import Foundation
import Combine
#if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
import ClerkKit
#endif

/// La clave publicada identifica la instancia de desarrollo; no es una clave de servidor.
@MainActor final class MusyxAccount: ObservableObject {
    static let shared = MusyxAccount()
    static let publishableKey = "pk_test_b3V0Z29pbmctZG9scGhpbi01NDE5LmNsZXJrLmFjY291bnRzLmRldiQ"
    @Published private(set) var ready = false
    @Published private(set) var userID: String?
    @Published private(set) var username: String?
    @Published private(set) var busy = false
    @Published var message: String?
    /// b230 (pedido suyo: «conecta la cuenta con lo de las canciones»): tras entrar con Google en la
    /// cuenta Musyx, la app abre sola el ÚLTIMO paso que conecta las canciones (la sesión de YouTube
    /// con la misma cuenta de Google). Los tokens de Clerk no sirven para YouTube, así que ese paso
    /// va en la vista web de la app y se hace una vez; después queda conectado para siempre.
    @Published var justLinkedGoogle = false
    private init() {}
    static func configure() {
        #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
        Clerk.configure(publishableKey: publishableKey)
        #endif
    }
    func refresh() async {
        #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
        // Solo espera de arranque acotada, no polling de una web ni autenticación simulada.
        for _ in 0..<60 {
            if Clerk.shared.isLoaded || Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        ready = Clerk.shared.isLoaded
        if ready { message = nil }
        let restoredID = Clerk.shared.user?.id
        let deletedID = UserDefaults.standard.string(forKey: "musyx.deletedAccountID")
        userID = restoredID == deletedID ? nil : restoredID
        username = userID == nil ? nil : Clerk.shared.user?.username
        if !ready { message = L("No se pudo conectar con tu cuenta. Comprueba la conexión y reintenta.") }
        #else
        ready = false
        message = L("Este proyecto necesita la dependencia de cuenta configurada en Xcode.")
        #endif
    }
    func authenticate(username: String, password: String, create: Bool) async {
        guard !busy else { return }; busy = true; message = nil
        defer { busy = false }
        #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
        do {
            let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !password.isEmpty else { throw AccountError.emptyCredentials }
            let sessionID: String?
            if create {
                let attempt = try await Clerk.shared.auth.signUp(password: password, username: name)
                guard attempt.status == .complete else { throw AccountError.incomplete }
                sessionID = attempt.createdSessionId
            } else {
                let attempt = try await Clerk.shared.auth.signInWithPassword(identifier: name, password: password)
                guard attempt.status == .complete else { throw AccountError.incomplete }
                sessionID = attempt.createdSessionId
            }
            if let sessionID { try await Clerk.shared.auth.setActive(sessionId: sessionID) }
            UserDefaults.standard.removeObject(forKey: "musyx.deletedAccountID")
            await refresh()
            guard userID != nil else { throw AccountError.incomplete }
        } catch { message = error.localizedDescription }
        #else
        message = L("Este proyecto necesita la dependencia de cuenta configurada en Xcode.")
        #endif
    }
    /// 4.0.0 build 3: acceso con Google a través de la cuenta Musyx (Clerk). Requiere activar Google en el panel de Clerk.
    /// b229: el viaje a Google devuelve un ACCESO (cuenta ya existente) o un ALTA nueva; antes se
    /// descartaba ese resultado y cualquier alta nueva acababa en «No se pudo completar el acceso».
    /// Ahora se mira el estado real: si el alta queda a medias porque esta instancia pide nombre de
    /// usuario, se completa aquí con uno derivado de su correo de Google; y si falta otra cosa, el
    /// mensaje dice QUÉ falta en vez del error genérico.
    func authenticateWithGoogle() async {
        guard !busy else { return }; busy = true; message = nil
        defer { busy = false }
        #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
        do {
            let result = try await Clerk.shared.auth.signInWithOAuth(provider: .google)
            switch result {
            case .signIn(let signIn):
                if signIn.status == .complete, let sessionID = signIn.createdSessionId {
                    try await Clerk.shared.auth.setActive(sessionId: sessionID)
                } else {
                    throw AccountError.oauthDetail("Google respondió bien, pero el acceso quedó a medias (" + signIn.status.rawValue + "). Reintenta o entra con tu usuario y contraseña.")
                }
            case .signUp(let signUp):
                var current = signUp
                if current.status == .missingRequirements, current.missingFields.contains(.username) {
                    current = try await completeGoogleUsername(current)
                }
                if current.status == .complete, let sessionID = current.createdSessionId {
                    try await Clerk.shared.auth.setActive(sessionId: sessionID)
                } else {
                    let missing = current.missingFields.map { $0.rawValue }.joined(separator: ", ")
                    let detail = missing.isEmpty ? current.status.rawValue : missing
                    throw AccountError.oauthDetail("El alta con Google quedó a medias; faltan: " + detail + ". Reintenta o crea la cuenta con usuario y contraseña.")
                }
            }
            UserDefaults.standard.removeObject(forKey: "musyx.deletedAccountID")
            await refresh()
            guard userID != nil else { throw AccountError.incomplete }
            justLinkedGoogle = true
        } catch { message = error.localizedDescription }
        #else
        message = L("Este proyecto necesita la dependencia de cuenta configurada en Xcode.")
        #endif
    }
    #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
    /// b229: completa el nombre de usuario que pide esta instancia cuando el alta viene de Google
    /// (Google no lo trae). Se deriva del correo y, si está pillado, se prueba con sufijo numérico.
    private func completeGoogleUsername(_ signUp: SignUp) async throws -> SignUp {
        let base = googleUsernameBase(signUp)
        var candidate = base
        var lastError: Error = AccountError.incomplete
        for attempt in 0..<5 {
            do { return try await signUp.update(username: candidate) }
            catch {
                lastError = error
                candidate = base + String(Int.random(in: 100...999))
            }
            if attempt == 4 { throw lastError }
        }
        throw lastError
    }
    private func googleUsernameBase(_ signUp: SignUp) -> String {
        let email = signUp.emailAddress ?? ""
        let prefix = email.split(separator: "@").first.map(String.init) ?? ""
        let cleaned = String(prefix.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" })
        var base = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if base.isEmpty { base = "musyx" }
        if base.count < 4 { base += String("musyx".prefix(4 - base.count)) }
        return base
    }
    #endif
    func signOut() async {
        guard !busy else { return }; busy = true; message = nil
        defer { busy = false }
        #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
        do {
            // Cierra este dispositivo, no todas las sesiones del usuario.
            if let session = Clerk.shared.session { try await Clerk.shared.auth.signOut(sessionId: session.id) }
            userID = nil; username = nil
            justLinkedGoogle = false
        } catch { message = error.localizedDescription }
        #endif
    }
    /// El servicio responde 401 account_deleted: la cuenta ya no existe (borrada aquí o en otro dispositivo).
    func closeDeletedAccountSession() async {
        if let userID { UserDefaults.standard.set(userID, forKey: "musyx.deletedAccountID") }
        userID = nil; username = nil
        #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
        do {
            try await Clerk.reconfigure(publishableKey: Self.publishableKey)
            message = L("Esta cuenta ya no existe. Se ha cerrado la sesión en este dispositivo; tus archivos y datos locales se conservan.")
        } catch {
            message = L("Esta cuenta ya no existe. No se pudo limpiar toda la sesión local; cierra y vuelve a abrir la app.")
        }
        #endif
    }
    func finishAccountDeletion() async {
        if let userID { UserDefaults.standard.set(userID, forKey: "musyx.deletedAccountID") }
        userID = nil; username = nil
        #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
        do {
            // 1.7.1 reconfigure borra almacenamiento local y caché de tokens antes de reinstalar.
            try await Clerk.reconfigure(publishableKey: Self.publishableKey)
            message = L("Cuenta y copia online eliminadas. Los archivos de este dispositivo se conservan.")
        } catch {
            message = L("Cuenta eliminada. No se pudo limpiar toda la sesión local; cierra y vuelve a abrir la app. Este usuario ya no tendrá acceso.")
        }
        #endif
    }
    func token() async throws -> String {
        guard userID != nil else { throw AccountError.noSession }
        #if canImport(ClerkKit) && !MUSYX_VISUAL_TEST
        guard let token = try await Clerk.shared.auth.getToken(), !token.isEmpty else { throw AccountError.noSession }
        return token
        #else
        throw AccountError.noSession
        #endif
    }
    enum AccountError: LocalizedError {
        case emptyCredentials, incomplete, noSession
        case oauthDetail(String)
        var errorDescription: String? {
            switch self {
            case .emptyCredentials: return L("Escribe tu usuario y contraseña.")
            case .incomplete: return L("No se pudo completar el acceso. Revisa los datos de tu cuenta.")
            case .noSession: return L("Inicia sesión para acceder a tu copia.")
            case .oauthDetail(let detail): return detail
            }
        }
    }
}

@MainActor final class MusyxCloudStore: ObservableObject {
    @Published private(set) var revision: Int?
    @Published private(set) var updatedAt: String?
    @Published private(set) var supportCode: String?
    @Published private(set) var supportExpires: Date?
    @Published private(set) var hasSnapshot = false
    @Published private(set) var busy = false
    @Published var message: String?
    private var owner: String?
    private let base = URL(string: "https://musyx-lab-api.yax-for-ai.workers.dev")!
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCache = nil; config.timeoutIntervalForRequest = 25
        return URLSession(configuration: config)
    }()
    private struct Envelope: Decodable {
        var revision: Int
        var updatedAt: String?
        var snapshot: MusyxCloudSnapshot?
    }
    private struct Receipt: Decodable { var revision: Int; var updatedAt: String }
    var dateLabel: String? {
        guard let updatedAt else { return nil }
        let precise = ISO8601DateFormatter(); precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = precise.date(from: updatedAt) ?? ISO8601DateFormatter().date(from: updatedAt) else { return updatedAt }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
    func reset() {
        revision = nil; updatedAt = nil; hasSnapshot = false; owner = nil; message = nil; supportCode = nil; supportExpires = nil
    }
    private func request(_ method: String, path: String = "v1/snapshot", revision: Int? = nil, body: Data? = nil) async throws -> Data {
        guard let userID = MusyxAccount.shared.userID else { throw MusyxAccount.AccountError.noSession }
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if let revision { components.queryItems = [URLQueryItem(name: "baseRevision", value: String(revision))] }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method; request.httpBody = body
        request.setValue("Bearer " + (try await MusyxAccount.shared.token()), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: request)
        guard MusyxAccount.shared.userID == userID else { throw MusyxAccount.AccountError.noSession }
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        if code == 409 { self.revision = nil; throw CloudError.conflict }
        if code == 401 || code == 403 {
            // El servicio marca account_deleted en GET/PUT/link-code; DELETE v1/account sigue permitido para reintentar.
            struct ErrorEnvelope: Decodable { var error: String? }
            if path != "v1/account", (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error == "account_deleted" { throw CloudError.accountDeleted }
            throw MusyxAccount.AccountError.noSession
        }
        if code == 413 { throw MusyxCloudData.CloudDataError.tooLarge }
        if code == 502 && path == "v1/account" { throw CloudError.partialDeletion }
        guard (200..<300).contains(code) else { throw CloudError.server }
        return data
    }
    /// Cuenta eliminada según el servicio: cerrar sesión local y no reintentar estas peticiones.
    private func closeDeletedAccount() async {
        reset()
        await MusyxAccount.shared.closeDeletedAccountSession()
    }
    func inspect() async {
        guard !busy else { return }; busy = true; message = nil
        defer { busy = false }
        do {
            let data = try await request("GET")
            let result = try JSONDecoder().decode(Envelope.self, from: data)
            owner = MusyxAccount.shared.userID
            revision = result.revision; updatedAt = result.updatedAt
            hasSnapshot = result.snapshot != nil
        } catch CloudError.accountDeleted { await closeDeletedAccount() }
        catch { message = error.localizedDescription }
    }
    func upload(_ selection: MusyxCloudSelection, library: MusicLibrary) async {
        guard !busy, let revision, owner == MusyxAccount.shared.userID else { return }
        busy = true; message = nil; defer { busy = false }
        do {
            let snapshot = MusyxCloudData.capture(selection, library: library)
            let body = try MusyxCloudData.encoded(snapshot)
            let data = try await request("PUT", revision: revision, body: body)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            self.revision = result.revision; updatedAt = result.updatedAt; hasSnapshot = true
            message = L("Copia guardada. Solo se han enviado las categorías elegidas.")
        } catch CloudError.accountDeleted { await closeDeletedAccount() }
        catch { message = error.localizedDescription }
    }
    func restore(_ selection: MusyxCloudSelection, library: MusicLibrary) async {
        guard !busy else { return }; busy = true; message = nil; defer { busy = false }
        do {
            // Leer de nuevo al recuperar evita usar una copia que otro dispositivo ya haya cambiado.
            let data = try await request("GET")
            let result = try JSONDecoder().decode(Envelope.self, from: data)
            guard let snapshot = result.snapshot else { throw CloudError.empty }
            try MusyxCloudData.restore(snapshot, selection: selection, library: library)
            owner = MusyxAccount.shared.userID; revision = result.revision; updatedAt = result.updatedAt; hasSnapshot = true
            // 0.6.3 (punto 2): la lista de canciones offline guardada en la copia se busca online al recuperar.
            let offlineRefs = await MusyxCloudData.restoreOfflineRefs(snapshot, selection: selection, library: library)
            var restoredMessage = L("Categorías recuperadas. Los archivos descargados no se han modificado.")
            if offlineRefs.1 > 0 { restoredMessage += L(" Canciones offline: \(offlineRefs.0) de \(offlineRefs.1) encontradas online.") }
            message = restoredMessage
        } catch CloudError.accountDeleted { await closeDeletedAccount() }
        catch { message = error.localizedDescription }
    }
    func generateSupportCode() async {
        guard !busy else { return }; busy = true; message = nil
        defer { busy = false }
        do {
            struct LinkReceipt: Decodable { var code: String; var expiresAt: String }
            let data = try await request("POST", path: "v1/link-code")
            let result = try JSONDecoder().decode(LinkReceipt.self, from: data)
            let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard result.code.count == 8, let date = formatter.date(from: result.expiresAt) ?? ISO8601DateFormatter().date(from: result.expiresAt) else { throw CloudError.server }
            supportCode = result.code; supportExpires = date
        } catch CloudError.accountDeleted { await closeDeletedAccount() }
        catch { message = error.localizedDescription }
    }
    func deleteAccount() async {
        guard !busy else { return }; busy = true; message = nil
        defer { busy = false }
        do {
            struct DeletedReceipt: Decodable { var deleted: Bool }
            let data = try await request("DELETE", path: "v1/account")
            let receipt = try JSONDecoder().decode(DeletedReceipt.self, from: data)
            guard receipt.deleted else { throw CloudError.server }
            reset()
            await MusyxAccount.shared.finishAccountDeletion()
        } catch CloudError.partialDeletion {
            // El backend ya quitó D1, pero Clerk sigue existiendo. Conservar sesión para reintentar.
            revision = 0; updatedAt = nil; hasSnapshot = false; supportCode = nil; supportExpires = nil
            message = CloudError.partialDeletion.localizedDescription
        } catch { message = error.localizedDescription }
    }
    func delete() async {
        guard !busy else { return }; busy = true; message = nil
        do {
            _ = try await request("DELETE")
            reset(); busy = false
            await inspect()
            if message == nil { message = L("Copia online borrada. Los datos de este dispositivo se conservan.") }
        } catch CloudError.accountDeleted { busy = false; await closeDeletedAccount() }
        catch { busy = false; message = error.localizedDescription }
    }
    enum CloudError: LocalizedError {
        case conflict, server, empty, partialDeletion, accountDeleted
        var errorDescription: String? {
            switch self {
            case .conflict: return L("Otro dispositivo cambió la copia. Pulsa Actualizar estado y revísala antes de guardar otra vez.")
            case .server: return L("No se pudo completar la operación. Tu copia local se conserva. Reintenta más tarde.")
            case .partialDeletion: return L("La copia online se ha borrado, pero no se pudo eliminar la cuenta. Tu sesión sigue abierta para que puedas reintentar Borrar cuenta definitivamente.")
            case .empty: return L("Esta cuenta todavía no tiene una copia online.")
            case .accountDeleted: return L("Esta cuenta ya no existe. Se ha cerrado la sesión en este dispositivo.")
            }
        }
    }
}
