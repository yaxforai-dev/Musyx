import Foundation
import AppIntents

// MusiX 3.0.0 alpha 2: ONLY sin crear atajos a mano.
// iOS no deja que una app encienda un Modo de Enfoque (ni crear atajos del usuario por código). Lo que sí deja,
// y esto hace la app sola:
//  1) Atajos propios de MusiX («Empezar ONLY», «Parar ONLY»): aparecen solos en la app Atajos y en Siri.
//  2) Filtro de Enfoque: se añade una vez a un Enfoque (Estudio, Trabajo...) y, cuando ese Enfoque se activa
//     (a mano, por horario, por lugar...), MusiX arranca el temporizador y el sonido; al apagarlo, los para.

enum OnlyPresetChoice: String, AppEnum {
    case study, work, long
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Temporizador"
    static var caseDisplayRepresentations: [OnlyPresetChoice: DisplayRepresentation] = [
        .study: "Estudio (25 + 5)", .work: "Trabajo (50 + 10)", .long: "Concentración (90 + 15)"
    ]
    var preset: FocusPreset {
        switch self { case .study: return .study; case .work: return .work; case .long: return .long }
    }
}

enum OnlySoundChoice: String, AppEnum {
    case none, rain, storm, cafe, white, brown, forest, waves, fire, library, crickets
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Sonido ambiente"
    static var caseDisplayRepresentations: [OnlySoundChoice: DisplayRepresentation] = [
        .none: "Ninguno", .rain: "Lluvia", .storm: "Tormenta", .cafe: "Cafetería", .white: "Ruido blanco", .brown: "Ruido marrón",
        .forest: "Bosque", .waves: "Olas", .fire: "Fuego", .library: "Biblioteca", .crickets: "Noche con grillos"
    ]
    var sound: FocusSound? { self == .none ? nil : FocusSound(rawValue: rawValue) }
}

@MainActor
enum OnlyController {
    static func start(preset: FocusPreset?, sound: FocusSound?) {
        if let preset {
            let timer = FocusTimer.shared
            timer.reset()
            timer.rememberFocus(seconds: Double(preset.focusMinutes * 60))
            timer.start(minutes: preset.focusMinutes, breakMinutes: preset.breakMinutes)
        }
        if let sound { FocusAmbient.shared.start(sound) }
    }
    static func stop() {
        FocusTimer.shared.reset()
        FocusAmbient.shared.stop()
    }
}

struct StartOnlyIntent: AppIntent {
    static let title: LocalizedStringResource = "Empezar ONLY"
    static let description = IntentDescription("Empieza el temporizador de estudio o trabajo de Musyx y un sonido ambiente.")
    static let openAppWhenRun: Bool = true
    @Parameter(title: "Temporizador", default: .study) var preset: OnlyPresetChoice
    @Parameter(title: "Sonido ambiente", default: .rain) var sound: OnlySoundChoice
    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        OnlyController.start(preset: preset.preset, sound: sound.sound)
        return .result()
    }
}

struct StopOnlyIntent: AppIntent {
    static let title: LocalizedStringResource = "Parar ONLY"
    static let description = IntentDescription("Para el temporizador y el sonido ambiente de Musyx.")
    static let openAppWhenRun: Bool = false
    @MainActor func perform() async throws -> some IntentResult {
        OnlyController.stop()
        return .result()
    }
}

/// Filtro de Enfoque: aparece en Ajustes > Enfoque > (un modo) > Filtros de Enfoque > Añadir filtro > MusiX.
/// Al activarse el Enfoque llega con los valores elegidos; al desactivarse llega sin valores y se para todo.
struct OnlyFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Musyx ONLY"
    static var description: IntentDescription? = IntentDescription("Empieza el temporizador y un sonido ambiente de Musyx cuando este Enfoque se activa, y los para cuando se apaga.")
    @Parameter(title: "Temporizador") var preset: OnlyPresetChoice?
    @Parameter(title: "Sonido ambiente") var sound: OnlySoundChoice?
    var displayRepresentation: DisplayRepresentation {
        var parts: [String] = []
        if let preset { parts.append(preset.preset.title) }
        if let sound, let kind = sound.sound { parts.append(kind.title) }
        return DisplayRepresentation(title: "Musyx ONLY", subtitle: LocalizedStringResource(stringLiteral: parts.isEmpty ? "Sin temporizador ni sonido" : parts.joined(separator: " + ")))
    }
    @MainActor func perform() async throws -> some IntentResult {
        if preset == nil && sound == nil {
            OnlyController.stop()
        } else {
            OnlyController.start(preset: preset?.preset, sound: sound?.sound)
        }
        return .result()
    }
}
