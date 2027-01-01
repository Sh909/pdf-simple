import CoreText
import CPDFium
import CQPDF
import Foundation
import Vision

/// Palabra leída en una imagen, en puntos de la página tal como se ve.
struct RecognizedWord: Sendable, Equatable {
    let text: String
    /// Extremos de su borde inferior y altura.
    let start: CGPoint, end: CGPoint
    let height: CGFloat
    /// Detrás viene otra palabra de la misma línea.
    let isFollowed: Bool
    /// Una columna japonesa o china: va de `start` a `end`, hacia abajo, con las letras derechas.
    var isVertical = false

    var width: CGFloat { hypot(end.x - start.x, end.y - start.y) }
    var center: CGPoint {
        let k = height / 2 / max(width, 0.01)
        return CGPoint(x: (start.x + end.x) / 2 + (end.y - start.y) * k, y: (start.y + end.y) / 2 - (end.x - start.x) * k)
    }
    func covers(_ point: CGPoint) -> Bool {
        let x = CGVector(dx: (end.x - start.x) / max(width, 0.01), dy: (end.y - start.y) / max(width, 0.01)), dx = point.x - start.x, dy = point.y - start.y
        return (0...width).contains(dx * x.dx + dy * x.dy) && (0...height).contains(dx * x.dy - dy * x.dx)
    }
}

/// Lee el texto de una imagen con Vision, sin salir del Mac.
enum TextRecognizer {
    /// Vision bloquea su hilo mientras trabaja. Los de la concurrencia de Swift son pocos y no deben bloquearse.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static func words(in image: RenderedPage, size: CGSize) async throws -> [RecognizedWord] {
        // La primera lectura puede tardar un minuto, mientras macOS prepara su modelo: cancelar no la espera.
        let answer = Answer()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                answer.wait(reply)
                queue.addOperation {
                    guard !answer.isDone else { return }
                    answer.send(Result { try autoreleasepool { try read(image.image, size: size) } })
                }
            }
        } onCancel: { answer.send(.failure(CancellationError())) }
    }

    /// Responde una sola vez: con las palabras o con la cancelación, lo que llegue antes.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var reply: CheckedContinuation<[RecognizedWord], any Error>?
        private var result: Result<[RecognizedWord], any Error>?
        var isDone: Bool { lock.withLock { result != nil } }

        func wait(_ reply: CheckedContinuation<[RecognizedWord], any Error>) {
            let ready = lock.withLock { if result == nil { self.reply = reply }; return result }
            if let ready { reply.resume(with: ready) }
        }
        func send(_ new: Result<[RecognizedWord], any Error>) {
            let waiting = lock.withLock { () -> CheckedContinuation<[RecognizedWord], any Error>? in
                guard result == nil else { return nil }
                result = new
                defer { reply = nil }
                return reply
            }
            waiting?.resume(with: new)
        }
    }

    /// Columnas de texto japonés o chino. El lector de siempre no ve el texto vertical; el de documentos, sí, desde macOS 26 e iOS 26.
    @available(macOS 26, iOS 26, *)
    static func columns(in image: RenderedPage, size: CGSize) async throws -> [RecognizedWord] {
        var request = RecognizeDocumentsRequest(), languages: [Locale.Language] = []
        for name in Locale.preferredLanguages + ["ja-JP"] where ["ja", "zh"].contains(name.prefix(2)) { languages.append(Locale.Language(identifier: name)) }
        request.textRecognitionOptions.recognitionLanguages = languages
        return try await request.perform(on: image.image).flatMap(\.document.text.lines).compactMap { line in
            let text = line.transcript.filter { !$0.isWhitespace }.precomposedStringWithCanonicalMapping
            // Su confianza va en otra escala: una columna sin errores ronda 0,2.
            guard line.textDirection == .topToBottom, line.confidence >= 0.05, !text.isEmpty, text.contains(where: { Script.isIdeographic($0) }) else { return nil }
            let corners = [line.topLeft, line.topRight, line.bottomLeft, line.bottomRight].map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) }.sorted { $0.y < $1.y }
            func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            let top = middle(corners[0], corners[1]), bottom = middle(corners[2], corners[3]), length = hypot(bottom.x - top.x, bottom.y - top.y)
            let width = min(hypot(corners[0].x - corners[1].x, corners[0].y - corners[1].y), 1.2 * length / CGFloat(text.count))
            guard length > 0.5, width > 0.5 else { return nil }
            // El borde de la izquierda, que es la base de las letras tumbadas.
            let left = CGVector(dx: -(bottom.y - top.y) / length * width / 2, dy: (bottom.x - top.x) / length * width / 2)
            return RecognizedWord(text: text, start: CGPoint(x: top.x + left.dx, y: top.y + left.dy), end: CGPoint(x: bottom.x + left.dx, y: bottom.y + left.dy),
                                  height: width, isFollowed: false, isVertical: true)
        }
    }

    /// Los que el lector conoce, en el orden pedido. La escritura cuenta: «zh-Hant-TW» es chino tradicional, no el primer chino de la lista.
    static func languages(for preferred: [String], among known: [String]) -> [String] {
        var languages: [String] = []
        for wanted in preferred {
            let language = Locale(identifier: wanted).language
            func matches(_ name: String, script: Bool) -> Bool {
                let other = Locale(identifier: name).language
                return other.languageCode == language.languageCode && (!script || other.script == language.script)
            }
            if let found = known.first(where: { $0 == wanted }) ?? known.first(where: { matches($0, script: true) }) ?? known.first(where: { matches($0, script: false) }),
               !languages.contains(found) { languages.append(found) }
        }
        return languages
    }

    private static func read(_ image: CGImage, size: CGSize) throws -> [RecognizedWord] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        // Los del usuario primero; el español y el inglés, siempre.
        let known = (try? request.supportedRecognitionLanguages()) ?? []
        request.recognitionLanguages = languages(for: Locale.preferredLanguages + ["es", "en"], among: known)
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        return (request.results ?? []).flatMap { line -> [RecognizedWord] in
            guard let best = line.topCandidates(1).first, best.confidence >= 0.3 else { return [] }
            var ranges: [Range<String.Index>] = []
            best.string.enumerateSubstrings(in: best.string.startIndex..., options: .byComposedCharacterSequences) { letter, range, _, _ in
                guard letter?.allSatisfy(\.isWhitespace) == false else { return }
                if let last = ranges.last, last.upperBound == range.lowerBound { ranges[ranges.count - 1] = last.lowerBound..<range.upperBound } else { ranges.append(range) }
            }
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height) }
            return ranges.enumerated().compactMap { i, range in
                guard let box = try? best.boundingBox(for: range) else { return nil }
                let start = point(box.bottomLeft), end = point(box.bottomRight), top = point(box.topLeft)
                let word = RecognizedWord(text: String(best.string[range]).precomposedStringWithCanonicalMapping, start: start, end: end,
                                          height: hypot(top.x - start.x, top.y - start.y), isFollowed: i + 1 < ranges.count)
                return word.width > 0.5 && word.height > 0.5 ? word : nil
            }
        }
    }
}

extension PDFEngine {
    /// Zonas de una página sin texto reconocido, o nil si no hay nada que leer.
    private func picturesToRead(page: Int) throws -> (areas: [CGRect], texts: [CGRect])? {
        let seen = try scan(page: page), frame = CGRect(origin: .zero, size: pageSizes[page])
        guard !seen.texts.contains(where: \.isInvisible) else { return nil }
        let texts = seen.texts.filter { $0.bounds.intersects(frame) && $0.text.contains { !$0.isWhitespace } }
        func covered(_ boxes: [CGRect]) -> CGFloat {
            boxes.map { $0.intersection(frame) }.filter { !$0.isNull }.reduce(0) { $0 + $1.width * $1.height } / (frame.width * frame.height)
        }
        let areas = seen.images + seen.groups
        // Un escaneado puede llevar encima un número de página o un sello; una página de libro con una foto no se lee.
        let isScan = texts.isEmpty ? covered(areas) >= 0.05 : covered(seen.images) >= 0.7 && texts.reduce(0) { $0 + $1.text.count } < 100
        return isScan ? (areas, texts.map(\.bounds)) : nil
    }

    public struct Recognition: Sendable {
        public let engine: PDFEngine
        /// Páginas en las que se ha encontrado texto, y las que se han leído.
        public let found: [Int], read: Int
    }

    /// Lee las páginas escaneadas que no tengan ya su texto y lo añade, invisible, encima de la imagen.
    public nonisolated func recognizingText(pages: [Int], fonts: FontLibrary, progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async throws -> Recognition {
        var pending: [(page: Int, areas: [CGRect], texts: [CGRect])] = []
        for page in pages.sorted() {
            try Task.checkCancellation()
            if let found = try await picturesToRead(page: page) { pending.append((page, found.areas, found.texts)) }
        }
        guard !pending.isEmpty else { return Recognition(engine: self, found: [], read: 0) }
        await progress(0, pending.count)
        var words: [Int: [RecognizedWord]] = [:]
        try await withThrowingTaskGroup(of: (Int, [RecognizedWord]).self) { group in
            var next = pending.makeIterator(), done = 0
            func start() {
                guard let (page, areas, texts) = next.next() else { return }
                group.addTask(priority: .userInitiated) { [self] in
                    // 300 puntos por pulgada: lo habitual para leer bien la letra pequeña.
                    let image = try await render(page: page, scale: 300 / 72)
                    try Task.checkCancellation()
                    let frame = CGRect(origin: .zero, size: pageSizes[page])
                    var words = try await TextRecognizer.words(in: image, size: pageSizes[page])
                    // Una página llena de letras latinas no tiene columnas que buscar.
                    let isLatin = words.reduce(0) { $0 + $1.text.count } > 200 && !words.contains { $0.text.contains { Script.isIdeographic($0) } }
                    if #available(macOS 26, iOS 26, *), !isLatin {
                        let columns = (try? await TextRecognizer.columns(in: image, size: pageSizes[page])) ?? []
                        try Task.checkCancellation()
                        words = words.filter { word in !columns.contains { $0.covers(word.center) } } + columns
                    }
                    let found = words.filter { word in
                        // Solo lo que está en una imagen y no es ya texto.
                        frame.contains(word.center) && areas.contains { $0.contains(word.center) } && !texts.contains { $0.insetBy(dx: -1, dy: -1).contains(word.center) }
                    }
                    return (page, found)
                }
            }
            for _ in 0..<3 { start() }
            while let (page, found) = try await group.next() {
                try Task.checkCancellation()
                words[page] = found
                done += 1
                await progress(done, pending.count)
                start()
            }
        }
        let found = words.filter { !$0.value.isEmpty }
        guard !found.isEmpty else { return Recognition(engine: self, found: [], read: pending.count) }
        return Recognition(engine: try await addingHidden(found, fonts: fonts), found: found.keys.sorted(), read: pending.count)
    }

    nonisolated func addingHidden(_ words: [Int: [RecognizedWord]], fonts: FontLibrary) async throws -> PDFEngine {
        // Las columnas llevan otra fuente: con «@», que es como se reconocen (`PageLetters`).
        let isVertical = words.values.contains { $0.contains(where: \.isVertical) }
        if isVertical, words.values.contains(where: { $0.contains { !$0.isVertical } }) {
            let across = words.mapValues { $0.filter { !$0.isVertical } }.filter { !$0.value.isEmpty }, down = words.mapValues { $0.filter(\.isVertical) }.filter { !$0.value.isEmpty }
            return try await addingHidden(across, fonts: fonts).addingHidden(down, fonts: fonts)
        }
        // Los códigos son números correlativos, no letras de la fuente.
        var codes: [UInt32: UInt16] = [:], unicodes: [UInt32] = [], widths: [Int32] = []
        let ruler = CTFontCreateWithName("Helvetica" as CFString, 1000, nil)
        func code(_ unicode: UInt32) -> UInt16? {
            if let known = codes[unicode] { return known }
            guard unicodes.count < 65000, let scalar = Unicode.Scalar(unicode) else { return nil }
            var units = Array(String(scalar).utf16), glyphs = [CGGlyph](repeating: 0, count: units.count)
            let isKnown = CTFontGetGlyphsForCharacters(ruler, &units, &glyphs, units.count)
            let width = isKnown ? Int32(CTFontGetAdvancesForGlyphs(ruler, .horizontal, &glyphs, nil, 1).rounded()) : 1000
            unicodes.append(unicode)
            widths.append(max(width, 100))
            codes[unicode] = UInt16(unicodes.count)
            return UInt16(unicodes.count)
        }
        struct Placed { let page: Int, matrix: CGAffineTransform, size: CGFloat, stretch: CGFloat, codes: [UInt16] }
        var placed: [Placed] = []
        for (page, list) in words.sorted(by: { $0.key < $1.key }) {
            let toPage = try await viewToPage(page: page)
            for word in list {
                let own = word.text.unicodeScalars.compactMap { code($0.value) }
                let natural = own.reduce(0) { $0 + CGFloat(widths[Int($1) - 1]) } / 1000 * word.height
                guard !own.isEmpty, natural > 0 else { continue }
                // Eje de la escritura y, hacia arriba, su perpendicular. La base queda un poco por encima del borde del recuadro.
                let x = (word.end.x - word.start.x) / word.width, y = (word.end.y - word.start.y) / word.width
                let up = CGPoint(x: y, y: -x), rise = word.height * (word.isVertical ? 0.12 : 0.2), base = CGPoint(x: word.start.x + up.x * rise, y: word.start.y + up.y * rise)
                let view = CGAffineTransform(a: x, b: y, c: up.x, d: up.y, tx: base.x, ty: base.y)
                placed.append(Placed(page: page, matrix: view.concatenating(toPage), size: word.height, stretch: 100 * word.width / natural,
                                     codes: own + (word.isFollowed ? [code(32)].compactMap { $0 } : [])))
            }
        }
        guard !placed.isEmpty, let shape = fonts.subset(for: FontTraits(), text: [72]) else { throw PDFError.edit("Falta la fuente.") }
        let font = FontSubset(displayName: "", postScriptName: isVertical ? "@TextoReconocido" : "TextoReconocido", data: shape.data, unicodes: unicodes, glyphs: (1...unicodes.count).map(UInt16.init), widths: widths,
                              ascent: shape.ascent, descent: shape.descent, capHeight: shape.capHeight, italicAngle: 0, box: shape.box)
        let glyph = shape.glyphs[0], list = placed
        let data = try await Task.detached(priority: .userInitiated) { [self] in
            try list.flatMap(\.codes).withUnsafeBufferPointer { all in
                var position = 0
                let items = list.map { word in
                    defer { position += word.codes.count }
                    let m = word.matrix
                    return cq_word(page: Int32(word.page), matrix: (m.a, m.b, m.c, m.d, m.tx, m.ty), size: word.size, stretch: word.stretch,
                                   codes: all.baseAddress.map { $0 + position }, length: word.codes.count)
                }
                return try output { bytes, size, password, out, outSize, error, capacity in
                    font.withC(whole: true) { cq_add_hidden_text(bytes, size, password, items, items.count, $0, glyph, out, outSize, error, capacity) }
                }
            }
        }.value
        let result = try await PDFEngine(data: data, password: password), counts = Dictionary(grouping: placed, by: \.page).mapValues(\.count)
        guard result.pageSizes == pageSizes else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        for (page, count) in counts {
            let before = try await scan(page: page), after = try await result.scan(page: page)
            guard after.images == before.images, after.groups == before.groups, after.texts.count == before.texts.count + count,
                  zip(after.texts, before.texts).allSatisfy({ $0.text == $1.text && $0.bounds == $1.bounds }),
                  after.texts.suffix(count).allSatisfy(\.isInvisible) else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        }
        return result
    }

    /// Texto de la página en orden de lectura, para copiarlo.
    public func plainText(page: Int) throws -> String {
        try withText(page: page) { loaded, text in
            let letters = try self.letters(loaded, text, index: page)
            if let order = letters.order {
                var result = ""
                for i in order {
                    let read = i < 0 ? 0 : FPDFText_GetUnicode(text, i), value = i == -2 ? 10 : i == -1 ? 32 : letters.fixed[i] ?? Script.verticalForms[read] ?? read
                    if value != 0, let scalar = Unicode.Scalar(value == 2 ? 45 : value) { result.unicodeScalars.append(scalar) }
                }
                return result.trimmingCharacters(in: .newlines)
            }
            var units = [UInt16](repeating: 0, count: Int(max(0, FPDFText_CountChars(text))) + 1)
            let written = FPDFText_GetText(text, 0, Int32(units.count - 1), &units)
            // PDFium marca así el guion que parte una palabra.
            return String(decoding: units.prefix(Int(max(0, written - 1))), as: UTF16.self)
                .replacingOccurrences(of: "\u{2}\r\n", with: "").replacingOccurrences(of: "\u{2}", with: "-").replacingOccurrences(of: "\r\n", with: "\n")
        }
    }
}
