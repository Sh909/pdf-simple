import Foundation
import Testing
@testable import PDFEngine
@testable import PDFSimple

private let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let folder = project.appendingPathComponent("Resources/Localization")

private func bundle(_ language: Language) throws -> Bundle {
    let all = try #require(Bundle(url: folder))
    return try #require(language.bundle(in: all))
}
private func table(_ language: Language) throws -> [String: String] {
    try #require(NSDictionary(contentsOf: folder.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings")) as? [String: String])
}
/// Huecos de un texto, por posición: «%2$lld de %1$@» → ["@", "lld"].
private func gaps(_ text: String) -> [String] {
    var next = 0
    return text.matches(of: /%(?:(\d)\$)?(lld|@)/).map { match in
        next += 1
        return (match.1.flatMap { Int($0) } ?? next, String(match.2))
    }.sorted { $0.0 < $1.0 }.map(\.1)
}

/// Literales de un archivo, con los huecos como «%», y si están dentro de L(…).
private func literals(_ source: String) -> [(text: String, isLocalized: Bool, line: String)] {
    let s = Array(source)
    var found: [(String, Bool, String)] = [], i = 0
    func read(_ start: Int) -> (end: Int, text: String) {
        var j = start + 1, text = ""
        while j < s.count, s[j] != "\"" {
            guard s[j] == "\\" else { text.append(s[j]); j += 1; continue }
            guard s[j + 1] == "(" else { text += s[j + 1] == "n" ? "\n" : String(s[j + 1]); j += 2; continue }
            j += 2
            text += "%"
            var depth = 1
            while depth > 0 {
                if s[j] == "\"" {
                    add(j)
                    j = read(j).end
                    continue
                }
                depth += s[j] == "(" ? 1 : s[j] == ")" ? -1 : 0
                j += 1
            }
        }
        return (j + 1, text)
    }
    func add(_ start: Int) {
        let line = s[..<start].lastIndex(of: "\n").map { $0 + 1 } ?? 0
        found.append((read(start).text, start > 1 && s[start - 1] == "(" && s[start - 2] == "L" && !s[start - 3].isLetter, String(s[line..<start])))
    }
    while i < s.count {
        if s[i] == "/", i + 1 < s.count, s[i + 1] == "/" { while i < s.count, s[i] != "\n" { i += 1 } }
        else if s[i] == "\"" { add(i); i = read(i).end }
        else { i += 1 }
    }
    return found
}

@Suite struct LanguageTests {
    @Test func followsTheMainLanguageOfTheDevice() {
        let cases: [([String], Language)] = [
            (["es-ES", "en"], .spanish), (["es-419"], .spanish), (["pt-BR"], .portuguese), (["de-AT"], .german), (["fr-CA"], .french), (["ja-JP"], .japanese),
            (["ko"], .korean), (["el-GR"], .greek), (["nb-NO"], .norwegian), (["nn-NO"], .norwegian), (["no"], .norwegian), (["en-GB"], .english),
            // Si el principal no está, inglés, aunque el segundo sí esté.
            (["zh-Hans-CN", "es-ES"], .english), (["ar"], .english), (["tr-TR", "de"], .english), ([], .english),
        ]
        for (preferred, language) in cases { #expect(Language(preferred: preferred) == language, "\(preferred)") }
    }

    /// La lista de Info.plist, la del código y las carpetas son la misma, y el inglés es el idioma por defecto.
    @Test(arguments: ["Info.plist", "iOS/Info.plist"]) func theAppDeclaresItsLanguages(file: String) throws {
        let info = try #require(NSDictionary(contentsOf: project.appendingPathComponent("Resources/" + file))), all = Set(Language.allCases.map(\.rawValue))
        #expect(all.count == 15)
        #expect(info["CFBundleDevelopmentRegion"] as? String == "en")
        #expect(Set(info["CFBundleLocalizations"] as? [String] ?? []) == all)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }) == all)
    }

    /// Cada texto del código está en todos los idiomas, con los mismos huecos, y no sobra ninguno.
    @Test func everyTextIsTranslated() throws {
        var used: Set<String> = [], loose: [String] = []
        let files = try #require(FileManager.default.enumerator(at: project.appendingPathComponent("Sources/PDFSimple"), includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        for file in files where file.pathExtension == "swift" {
            for literal in literals(try String(contentsOf: file, encoding: .utf8)) {
                if literal.isLocalized { used.insert(literal.text) }
                // Nombres de carpetas y errores internos, que no se ven.
                else if literal.text.contains(/[áéíóúñÁÉÍÓÚÑ¿¡«]|^[A-ZÁÉÍÓÚ][a-záéíóúñ]+ [a-záéíóúñ]+/), !literal.line.contains(/PDFError\.|appendingPathComponent\($/) {
                    loose.append("\(file.lastPathComponent): \(literal.text)")
                }
            }
        }
        #expect(loose.isEmpty, "Sin L(…): \(loose)")
        #expect(used.count > 300)
        for language in Language.allCases where language != .spanish {
            let table = try table(language), known = Set(table.keys.map { $0.replacing(/%(lld|@)/, with: "%") })
            #expect(used.subtracting(known).isEmpty, "\(language): faltan \(used.subtracting(known))")
            #expect(known.subtracting(used).isEmpty, "\(language): sobran \(known.subtracting(used))")
            for (key, text) in table {
                #expect(gaps(key) == gaps(text), "\(language): «\(key)» → «\(text)»")
                #expect(!text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    @Test func gapsAreFilledInEachLanguage() throws {
        let done = 3, total = 12, name = "a_b_*c*.pdf"
        #expect(L("Leídas \(done) de \(total) páginas", in: try bundle(.english)) == "3 of 12 pages read")
        #expect(L("Leídas \(done) de \(total) páginas", in: try bundle(.spanish)) == "Leídas 3 de 12 páginas")
        // El japonés cambia el orden.
        #expect(L("Leídas \(done) de \(total) páginas", in: try bundle(.japanese)) == "12ページ中3ページを読み取りました")
        #expect(L("«\(name)» no contiene ninguna página.", in: try bundle(.german)) == "„a_b_*c*.pdf“ enthält keine Seiten.")
    }

    /// Los nombres de las copias también se traducen y no repiten el añadido.
    @Test func copiesAreNamedInEachLanguage() throws {
        for language in Language.allCases {
            let bundle = try bundle(language), mark = L("editado", in: bundle), base = "Libro", part = "01", list = "2-4"
            let copy = CopyWriter.fileName(for: "Libro.pdf", mark: mark, attempt: 1)
            #expect(copy == "Libro - \(mark).pdf")
            #expect(CopyWriter.fileName(for: copy, mark: mark, attempt: 2) == "Libro - \(mark) 2.pdf")
            #expect(CopyWriter.baseName(of: "Libro - \(mark) 2.pdf", mark: mark) == "Libro")
            for name in [mark, L("\(base) - dividido", in: bundle), L("\(base) - parte \(part)", in: bundle), L("página \(list)", in: bundle), L("páginas \(list)", in: bundle)] {
                #expect(!name.contains("/") && !name.contains(":") && !name.hasPrefix("."), "\(language): \(name)")
            }
        }
    }
}
