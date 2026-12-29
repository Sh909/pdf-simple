import Foundation

/// Idiomas de la interfaz: el principal del dispositivo o, si no está, inglés.
enum Language: String, CaseIterable, Sendable {
    case english = "en", spanish = "es", portuguese = "pt", italian = "it", french = "fr", german = "de",
         greek = "el", dutch = "nl", danish = "da", norwegian = "nb", polish = "pl", czech = "cs",
         romanian = "ro", japanese = "ja", korean = "ko"

    /// Solo cuenta el primer idioma de la lista («pt-BR», «zh-Hans-CN»…).
    init(preferred: [String]) {
        let code = preferred.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier.lowercased() }
        self = switch code {
        // Las dos formas del noruego usan la misma traducción.
        case "no", "nn": .norwegian
        default: code.flatMap(Language.init(rawValue:)) ?? .english
        }
    }

    static let current = Language(preferred: Locale.preferredLanguages)

    /// Textos del idioma. nil si la app no los lleva, como en los tests: se ve la clave, que es el texto en español.
    func bundle(in resources: Bundle = .main) -> Bundle? {
        resources.path(forResource: rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
    }

    fileprivate static let currentBundle = current.bundle() ?? .main

    /// Sin el idioma principal, el sistema usaría el segundo de la lista en sus menús y paneles. Los pone en el mismo que la app.
    /// Hay que llamarla antes de que se cargue la interfaz. No se guarda en las preferencias.
    static func alignSystem() {
        let preferred = Locale.preferredLanguages, defaults = UserDefaults.standard
        guard let first = preferred.first, current == .english, Locale(identifier: first).language.languageCode?.identifier != "en" else { return }
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        // Los demás siguen detrás: el reconocimiento de texto los usa.
        arguments["AppleLanguages"] = ["en"] + preferred
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }
}

/// Texto de la interfaz en el idioma de la app. La clave es el texto en español; las traducciones están en Resources/Localization.
func L(_ text: String.LocalizationValue, in bundle: Bundle? = nil) -> String {
    String(localized: text, bundle: bundle ?? Language.currentBundle, locale: Locale.current)
}

@main enum Launch {
    @MainActor static func main() {
        Language.alignSystem()
        PDFSimpleApp.main()
    }
}
