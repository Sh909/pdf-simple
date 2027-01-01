import Foundation
import Observation
import os
import SwiftUI

/// Idiomas de la interfaz: el elegido en la app; si no, el principal del dispositivo; y si no está, inglés.
enum Language: String, CaseIterable, Sendable {
    case english = "en", spanish = "es", portuguese = "pt", italian = "it", french = "fr", german = "de",
         greek = "el", dutch = "nl", danish = "da", norwegian = "nb", swedish = "sv", finnish = "fi", polish = "pl", czech = "cs",
         romanian = "ro", japanese = "ja", korean = "ko", traditionalChinese = "zh-Hant", vietnamese = "vi"

    /// Solo cuenta el primer idioma de la lista («pt-BR», «zh-Hans-CN»…).
    init(preferred: [String]) { self = preferred.first.flatMap(Language.init(tag:)) ?? .english }

    init?(tag: String) {
        let language = Locale(identifier: tag).language
        guard let code = language.languageCode?.identifier.lowercased() else { return nil }
        // Del chino (y del cantonés de Hong Kong) solo está la escritura tradicional. El sistema la deduce del país: «zh-TW».
        if ["zh", "yue"].contains(code) {
            guard language.script?.identifier == "Hant" else { return nil }
            self = .traditionalChinese
            return
        }
        // Las dos formas del noruego usan la misma traducción.
        self.init(rawValue: ["no", "nn"].contains(code) ? "nb" : code)
    }

    /// En su propio idioma, para que lo reconozca quien lo habla.
    var name: String {
        switch self {
        case .english: "English"
        case .spanish: "Español"
        case .portuguese: "Português"
        case .italian: "Italiano"
        case .french: "Français"
        case .german: "Deutsch"
        case .greek: "Ελληνικά"
        case .dutch: "Nederlands"
        case .danish: "Dansk"
        case .norwegian: "Norsk"
        case .swedish: "Svenska"
        case .finnish: "Suomi"
        case .polish: "Polski"
        case .czech: "Čeština"
        case .romanian: "Română"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .traditionalChinese: "繁體中文"
        case .vietnamese: "Tiếng Việt"
        }
    }

    /// Como lo escribe el sistema. Para Apple, «pt» a secas es el portugués de Brasil.
    var tag: String { self == .portuguese ? "pt-PT" : rawValue }

    /// Para escribir fechas.
    var locale: Locale { Locale(identifier: tag) }

    /// Textos del idioma. nil si la app no los lleva, como en los tests: se ve la clave, que es el texto en español.
    func bundle(in resources: Bundle = .main) -> Bundle? {
        resources.path(forResource: rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
    }
}

/// Idioma en uso. Las vistas que leen un texto con `L` se vuelven a dibujar al cambiarlo.
final class LanguageSettings: Observable, Sendable {
    static let shared = LanguageSettings()

    private struct State {
        var chosen: Language?
        var current: Language
        var bundle: Bundle?
    }
    private let state: OSAllocatedUnfairLock<State>
    private let registrar = ObservationRegistrar()
    private let domain: String
    private let resources: Bundle
    private static let key = "AppleLanguages"

    /// `domain` son las preferencias de la app. Ahí guarda también su elección la pantalla de Ajustes del sistema: es la misma.
    init(domain: String = Bundle.main.bundleIdentifier ?? "local.pdfsimple.app", preferred: [String] = Locale.preferredLanguages, resources: Bundle = .main) {
        self.domain = domain
        self.resources = resources
        let saved = UserDefaults.standard.persistentDomain(forName: domain)?[Self.key] as? [String], current = Language(preferred: preferred)
        state = OSAllocatedUnfairLock(uncheckedState: State(chosen: saved?.first.flatMap(Language.init(tag:)), current: current, bundle: current.bundle(in: resources)))
    }

    var current: Language {
        registrar.access(self, keyPath: \.current)
        return state.withLock { $0.current }
    }
    /// nil: el del dispositivo.
    var chosen: Language? {
        registrar.access(self, keyPath: \.current)
        return state.withLock { $0.chosen }
    }
    var bundle: Bundle {
        registrar.access(self, keyPath: \.current)
        return state.withLockUnchecked { $0.bundle } ?? resources
    }

    /// Cambia los textos al momento y lo recuerda. Los menús y paneles del sistema cambian al volver a abrir la app.
    func choose(_ language: Language?, device: [String]? = nil) {
        var saved = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
        // Primero se quita lo elegido antes: en iOS taparía los idiomas del dispositivo.
        saved[Self.key] = nil
        UserDefaults.standard.setPersistentDomain(saved, forName: domain)
        let device = device ?? Self.device
        // Los del dispositivo siguen detrás: el reconocimiento de texto los usa.
        saved[Self.key] = language.map { [$0.tag] + device.filter { $0 != language?.tag } }
        UserDefaults.standard.setPersistentDomain(saved, forName: domain)
        let current = language ?? Language(preferred: device), bundle = current.bundle(in: resources)
        registrar.withMutation(of: self, keyPath: \.current) {
            state.withLockUnchecked { $0 = State(chosen: language, current: current, bundle: bundle) }
        }
    }

    /// Idiomas del dispositivo. En iOS no se pueden leer aparte: son los de la app mientras no haya nada elegido.
    static var device: [String] {
        CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
            ?? UserDefaults.standard.stringArray(forKey: key) ?? Locale.preferredLanguages
    }

    /// Sin el idioma principal, el sistema usaría el segundo de la lista en sus menús y paneles. Los pone en el mismo que la app.
    /// Hay que llamarla antes de que se cargue la interfaz. No se guarda en las preferencias.
    static func alignSystem() {
        let preferred = Locale.preferredLanguages, defaults = UserDefaults.standard
        guard let first = preferred.first, shared.current == .english, Language(tag: first) != .english else { return }
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[key] = ["en"] + preferred
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }
}

/// Texto de la interfaz en el idioma de la app. La clave es el texto en español; las traducciones están en Resources/Localization.
/// No lo guardes en un `static let`: dejaría de cambiar con el idioma.
func L(_ text: String.LocalizationValue, in bundle: Bundle? = nil) -> String {
    String(localized: text, bundle: bundle ?? LanguageSettings.shared.bundle, locale: Locale.current)
}

/// Menú para cambiar el idioma de la app. El globo lo identifica aunque no se entienda el idioma actual.
struct LanguageMenu: View {
    private let settings = LanguageSettings.shared

    var body: some View {
        Menu(L("Idioma"), systemImage: "globe") {
            Picker(L("Idioma"), selection: Binding { settings.chosen } set: { settings.choose($0) }) {
                Text(L("El del dispositivo")).tag(Language?.none)
                ForEach(Language.allCases, id: \.self) { Text(verbatim: $0.name).tag(Language?.some($0)) }
            }
            .pickerStyle(.inline).labelsHidden()
            Section { Text(L("Los menús del sistema cambian al volver a abrir la app.")) }
        }
    }
}

@main enum Launch {
    @MainActor static func main() {
        LanguageSettings.alignSystem()
        PDFSimpleApp.main()
    }
}
