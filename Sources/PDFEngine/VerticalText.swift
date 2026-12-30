import CoreGraphics
import CPDFium
import CQPDF
import Foundation

enum Script {
    /// Kanji, kana, signos japoneses o chinos y letras de ancho completo. No se separan con espacios.
    static func isIdeographic(_ u: UInt32) -> Bool {
        switch u {
        case 0x2E80...0x312F, 0x3190...0x9FFF, 0xF900...0xFAFF, 0xFE10...0xFE1F, 0xFE30...0xFE4F, 0xFF01...0xFFEF, 0x20000...0x3FFFF: true
        default: false
        }
    }
    static func isHangul(_ u: UInt32) -> Bool {
        switch u {
        case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7A3: true
        default: false
        }
    }
    static func isEastAsian(_ u: UInt32) -> Bool { isIdeographic(u) || isHangul(u) }
    static func isIdeographic(_ c: Character?) -> Bool { c?.unicodeScalars.first.map { isIdeographic($0.value) } ?? false }

    /// Unicode tiene signos aparte para el texto vertical, como «︒». Se leen como los normales. La misma lista está en `codes.hpp`.
    static let verticalForms: [UInt32: UInt32] = [
        0xFE10: 0xFF0C, 0xFE11: 0x3001, 0xFE12: 0x3002, 0xFE13: 0xFF1A, 0xFE14: 0xFF1B, 0xFE15: 0xFF01, 0xFE16: 0xFF1F, 0xFE17: 0x3016, 0xFE18: 0x3017, 0xFE19: 0x2026,
        0xFE30: 0x2025, 0xFE31: 0x2014, 0xFE35: 0xFF08, 0xFE36: 0xFF09, 0xFE37: 0xFF5B, 0xFE38: 0xFF5D, 0xFE39: 0x3014, 0xFE3A: 0x3015, 0xFE3B: 0x3010, 0xFE3C: 0x3011,
        0xFE3D: 0x300A, 0xFE3E: 0x300B, 0xFE3F: 0x3008, 0xFE40: 0x3009, 0xFE41: 0x300C, 0xFE42: 0x300D, 0xFE43: 0x300E, 0xFE44: 0x300F, 0xFE47: 0xFF3B, 0xFE48: 0xFF3D]

    static func isRightToLeft(_ u: UInt32) -> Bool { (0x590...0x8FF).contains(u) || (0xFB1D...0xFDFF).contains(u) || (0xFE70...0xFEFC).contains(u) }

    /// Cada corchete con su pareja.
    static let mirrored: [UInt32: UInt32] = {
        let pairs = Array("「」『』（）〔〕【】《》〈〉［］｛｝〖〗｢｣()[]{}<>«»".unicodeScalars.map(\.value))
        return Dictionary(uniqueKeysWithValues: pairs.indices.map { (pairs[$0], pairs[$0 ^ 1]) })
    }()

    /// Cómo va cada letra en una columna. `isLying`: los números sueltos también van tumbados, como los de al lado; `isStacked`: todo va derecho.
    static func kinds(_ text: [UInt32], isLying: Bool = false, isStacked: Bool = false) -> [UInt8] {
        func isUpright(_ u: UInt32) -> Bool { isEastAsian(u) || [0x2014, 0x2015, 0x2025, 0x2026].contains(u) }
        var kinds: [UInt8] = [], i = 0
        while i < text.count {
            if isUpright(text[i]) { kinds.append(UInt8(cq_upright)); i += 1; continue }
            var end = i
            while end < text.count, !isUpright(text[end]) { end += 1 }
            // Los espacios de los lados solo separan.
            let run = Array(text[i..<end]), head = run.prefix { $0 == 32 }.count, tail = head == run.count ? 0 : run.reversed().prefix { $0 == 32 }.count
            let inside = run[head..<run.count - tail], isShort = !isLying && inside.count <= 2 && inside.allSatisfy { (48...57).contains($0) || $0 == 33 || $0 == 63 }
            kinds += Array(repeating: UInt8(cq_gap), count: head)
                + Array(repeating: UInt8(isStacked ? cq_stacked : isShort ? cq_combined : cq_sideways), count: inside.count) + Array(repeating: UInt8(cq_gap), count: tail)
            i = end
        }
        return kinds
    }
}

/// Lo que dice PDFium de las letras de una página.
struct PageLetters {
    struct Object {
        typealias Letter = (index: Int32, scalar: UInt32, origin: CGPoint)
        /// Todas sus letras, también los espacios, y dónde está cada una.
        var letters: [Letter] = []
        /// Las que se ven.
        var visible: [Letter] = []
        var text: String { String(String.UnicodeScalarView(letters.compactMap { Unicode.Scalar($0.scalar) })) }
        var isLinked = false, isDownward = false
        /// Su fuente trae las letras ya giradas y la línea entera va tumbada: vistas juntas, son una columna.
        var isTurned = false
        /// Va de arriba abajo: por su fuente, o porque es una letra derecha encima o debajo de otra.
        var isVertical: Bool { isTurned || isDownward || (isLinked && visible.count == 1) }
        /// El punto donde está queda encima de la letra, y no en su base: la fuente es vertical.
        var hangs = false
        /// De una letra a la siguiente, si hay varias.
        var pitch: CGFloat?
    }
    var objects: [FPDF_PAGEOBJECT: Object] = [:]
    /// Todo lo que dibuja la página y, en su sitio, lo que hay dentro de sus grupos. `matrix` lleva a la página lo que está en un grupo.
    typealias Drawn = (object: FPDF_PAGEOBJECT, matrix: CGAffineTransform, isGrouped: Bool)
    static func drawn(on sheet: FPDF_PAGE) -> [Drawn] {
        var result: [Drawn] = []
        func add(_ object: FPDF_PAGEOBJECT, _ matrix: CGAffineTransform, _ level: Int) {
            result.append((object, matrix, level > 0))
            guard level < 20, FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_FORM else { return }
            var m = FS_MATRIX()
            FPDFPageObj_GetMatrix(object, &m)
            let inside = CGAffineTransform(a: CGFloat(m.a), b: CGFloat(m.b), c: CGFloat(m.c), d: CGFloat(m.d), tx: CGFloat(m.e), ty: CGFloat(m.f)).concatenating(matrix)
            for k in 0..<UInt(max(0, FPDFFormObj_CountObjects(object))) { if let next = FPDFFormObj_GetObject(object, k) { add(next, inside, level + 1) } }
        }
        for k in 0..<max(0, FPDFPage_CountObjects(sheet)) { if let object = FPDFPage_GetObject(sheet, k) { add(object, .identity, 0) } }
        return result
    }
    /// Hueco que ocupa cada letra de una columna y dirección de lectura, en coordenadas de la página.
    var cells: [Int32: (box: CGRect, center: CGFloat, down: CGVector)] = [:]

    /// Orden de lectura en una página con columnas: el número de cada letra en PDFium, -1 donde hay un hueco y -2 al final de una línea. Nil: el de PDFium.
    var order: [Int32]?
    /// Letras que PDFium da cambiadas, y cuáles son.
    var fixed: [Int32: UInt32] = [:]
    var hasEastAsian = false
    /// Esquinas de lo que se lee con un texto alternativo: PDFium no dice dónde está cada letra.
    var replaced: [FPDF_PAGEOBJECT: [CGPoint]] = [:]
    func source(_ position: Int) -> Int32 { order.map { $0.indices.contains(position) ? $0[position] : -1 } ?? Int32(position) }

    /// Windows pone «@» delante del nombre de las fuentes con las letras giradas para el texto vertical.
    private static func hasTurnedLetters(_ font: FPDF_FONT) -> Bool {
        var name = [CChar](repeating: 0, count: 128)
        _ = FPDFFont_GetBaseFontName(font, &name, name.count)
        let bytes = name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return bytes.first == 0x40 || (bytes.count > 7 && bytes[6] == 0x2B && bytes[7] == 0x40)
    }

    /// `isRightToLeft`: el documento lo dice en sus preferencias, como muchos libros japoneses. PDFium invierte entonces los trozos de cada línea
    /// y cambia por su pareja los corchetes que van antes de la primera letra.
    init(_ sheet: FPDF_PAGE, _ page: FPDF_TEXTPAGE?, isRightToLeft: Bool) {
        if isRightToLeft {
            var line: [(index: Int32, scalar: UInt32)] = []
            func isWide(_ i: Int32) -> Bool {
                var box = FS_RECTF(), m = FS_MATRIX()
                guard FPDFText_GetLooseCharBox(page, i, &box) != 0, FPDFText_GetMatrix(page, i, &m) != 0 else { return false }
                let length = abs(m.b) > abs(m.a) ? abs(box.top - box.bottom) : abs(box.right - box.left)
                return Double(length) > 0.8 * FPDFText_GetFontSize(page, i) * Double(hypot(m.a, m.b))
            }
            func finish() {
                defer { line = [] }
                guard line.contains(where: { Script.isEastAsian($0.scalar) }), !line.contains(where: { Script.isRightToLeft($0.scalar) }) else { return }
                for (index, scalar) in line {
                    if Unicode.Scalar(scalar)?.properties.isAlphabetic == true { break }
                    let own = Script.mirrored[scalar] ?? scalar
                    // También pasa a latinos los signos de ancho japonés: se distinguen por el hueco que ocupan.
                    let isWide = (0x21...0x7E).contains(own) && !(48...57).contains(own) && isWide(index)
                    if own != scalar || isWide { fixed[index] = isWide ? own + 0xFEE0 : own }
                }
            }
            for i in 0..<max(0, FPDFText_CountChars(page)) {
                let value = FPDFText_GetUnicode(page, i)
                if value == 10 || value == 13 { finish() } else { line.append((i, Script.verticalForms[value] ?? value)) }
            }
            finish()
        }
        let drawn = Self.drawn(on: sheet), places = Dictionary(drawn.lazy.filter(\.isGrouped).map { ($0.object, $0.matrix) }, uniquingKeysWith: { first, _ in first })
        var turned: [FPDF_FONT: Bool] = [:]
        var last: (object: FPDF_PAGEOBJECT, scalar: UInt32, origin: CGPoint)?, shapes: [FPDF_PAGEOBJECT: (angle: CGFloat, size: CGFloat, position: CGPoint)] = [:]
        func shape(_ object: FPDF_PAGEOBJECT) -> (angle: CGFloat, size: CGFloat, position: CGPoint) {
            if let known = shapes[object] { return known }
            var m = FS_MATRIX(), size: Float = 0
            FPDFPageObj_GetMatrix(object, &m)
            FPDFTextObj_GetFontSize(object, &size)
            let full = CGAffineTransform(a: CGFloat(m.a), b: CGFloat(m.b), c: CGFloat(m.c), d: CGFloat(m.d), tx: CGFloat(m.e), ty: CGFloat(m.f)).concatenating(places[object] ?? .identity)
            let new = (angle: atan2(full.b, full.a), size: abs(CGFloat(size) * hypot(full.c, full.d)), position: CGPoint(x: full.tx, y: full.ty))
            shapes[object] = new
            return new
        }
        for i in 0..<max(0, FPDFText_CountChars(page)) where FPDFText_IsGenerated(page, i) != 1 {
            guard let object = FPDFText_GetTextObject(page, i) else { continue }
            let read = FPDFText_GetUnicode(page, i), value = fixed[i] ?? Script.verticalForms[read] ?? read
            // PDFium marca con 2 el guion que parte una palabra al final de la línea.
            guard let scalar = Unicode.Scalar(value == 2 ? 45 : value), value != 0 else { continue }
            var x = 0.0, y = 0.0
            FPDFText_GetCharOrigin(page, i, &x, &y)
            objects[object, default: Object()].letters.append((i, scalar.value, CGPoint(x: x, y: y)))
            if !scalar.properties.isWhitespace { objects[object]?.visible.append((i, scalar.value, CGPoint(x: x, y: y))) }
        }
        for object in objects.keys where ReplacedText.mark(of: object) != nil { replaced[object] = ReplacedText.corners(of: object, in: places[object] ?? .identity) }
        for (object, one) in objects {
            let isEastAsian = one.visible.contains { Script.isEastAsian($0.scalar) }
            guard isEastAsian || (isRightToLeft && !one.visible.contains { Script.isRightToLeft($0.scalar) }) else { continue }
            hasEastAsian = hasEastAsian || isEastAsian
            guard let font = FPDFTextObj_GetFont(object) else { continue }
            let isMarked = turned[font] ?? Self.hasTurnedLetters(font), isTurned = isMarked && isEastAsian
            turned[font] = isMarked
            objects[object]?.isTurned = isTurned
            // PDFium desordena a veces las letras de una columna: van según su sitio.
            guard one.visible.count > 1 else { continue }
            let (angle, size, _) = shape(object), (c, s) = (cos(angle), sin(angle)), first = one.visible[0].origin
            func along(_ p: CGPoint) -> CGFloat { p.x * c + p.y * s }
            func down(_ p: CGPoint) -> CGFloat { p.x * s - p.y * c }
            let isDownward = !isTurned && one.visible.allSatisfy { abs(along($0.origin) - along(first)) < 0.25 * size }
            guard isTurned || isDownward || isRightToLeft else { continue }
            let place = isDownward ? down : along
            objects[object]?.letters.sort { (place($0.origin), $0.index) < (place($1.origin), $1.index) }
            objects[object]?.visible.sort { (place($0.origin), $0.index) < (place($1.origin), $1.index) }
        }
        // Con esas fuentes, un signo suelto puede ir derecho dentro de la columna.
        var before: FPDF_PAGEOBJECT?
        for (object, _, _) in drawn {
            guard let one = objects[object], one.isTurned else { continue }
            defer { before = object }
            guard let last = before, let old = objects[last] else { continue }
            func follows(_ up: FPDF_PAGEOBJECT, _ other: FPDF_PAGEOBJECT) -> Bool {
                let (a, b) = (shape(up), shape(other)), turn = a.angle - .pi / 2 - b.angle
                return abs(atan2(sin(turn), cos(turn))) < 0.05 && hypot(a.position.x - b.position.x, a.position.y - b.position.y) < 2.5 * max(a.size, b.size)
            }
            for (up, other, letter) in [(object, last, one), (last, object, old)] where letter.visible.count == 1 && objects[other]?.isTurned == true && follows(up, other) {
                objects[up]?.isTurned = false
                objects[up]?.isLinked = true
            }
        }
        // En el orden del dibujo: el de PDFium cambia si la página está girada.
        for (object, _, _) in drawn {
            guard let visible = objects[object]?.visible, !visible.isEmpty else { continue }
            if objects[object]?.isTurned == true { last = nil; continue }
            for letter in visible {
                defer { last = (object, letter.scalar, letter.origin) }
                guard Script.isEastAsian(letter.scalar), let before = last, Script.isEastAsian(before.scalar) else { continue }
                let a = shape(before.object), b = shape(object), size = min(a.size, b.size)
                let (dx, dy) = (letter.origin.x - before.origin.x, letter.origin.y - before.origin.y), (c, s) = (cos(a.angle), sin(a.angle))
                let across = dx * c + dy * s, down = dx * s - dy * c, isSame = before.object == object
                guard abs(a.angle - b.angle) < 0.05, size > 0.6 * max(a.size, b.size), abs(across) < 0.25 * size, (isSame ? 0.3 : 0.7) * size < down,
                      down < (isSame ? 4 : 1.4) * size else { continue }
                if isSame { objects[object]?.isDownward = true } else {
                    objects[object]?.isLinked = true
                    objects[before.object]?.isLinked = true
                }
            }
        }
        for (object, var one) in objects where one.isVertical || (one.visible.count == 1 && Script.isEastAsian(one.visible[0].scalar)) {
            let (drawn, size, position) = shape(object), angle = one.isTurned ? drawn + .pi / 2 : drawn, up = CGVector(dx: -sin(angle), dy: cos(angle)), right = CGVector(dx: cos(angle), dy: sin(angle))
            var (l, r, b, t) = (0.0, 0.0, 0.0, 0.0)
            one.hangs = one.isDownward || one.isTurned
            if !one.hangs, FPDFText_GetCharBox(page, one.visible[0].index, &l, &r, &b, &t) != 0 {
                one.hangs = ((l + r) / 2 - position.x) * up.dx + ((b + t) / 2 - position.y) * up.dy < 0
            }
            let steps = zip(one.visible.dropFirst(), one.visible).map { hypot($0.origin.x - $1.origin.x, $0.origin.y - $1.origin.y) }.sorted()
            if !steps.isEmpty { one.pitch = steps[steps.count / 2] }
            objects[object] = one
            guard one.isVertical else { continue }
            // El centro del borde superior de cada letra.
            for letter in one.visible where !one.isTurned || Script.isEastAsian(letter.scalar) {
                let moved = CGPoint(x: position.x + letter.origin.x - one.visible[0].origin.x, y: position.y + letter.origin.y - one.visible[0].origin.y)
                let rise = one.hangs ? 0 : 0.88 * size, side = one.isTurned ? 0.38 * size : one.hangs ? 0 : 0.5 * size
                let top = CGPoint(x: moved.x + up.dx * rise + right.dx * side, y: moved.y + up.dy * rise + right.dy * side)
                // El cuadrado de una letra, girado lo que haga falta.
                let turn = CGAffineTransform(a: right.dx, b: right.dy, c: up.dx, d: up.dy, tx: top.x, ty: top.y)
                let box = CGRect(x: -size / 2, y: -size, width: size, height: size).applying(turn)
                cells[letter.index] = (box, top.x * right.dx + top.y * right.dy, CGVector(dx: -up.dx, dy: -up.dy))
            }
        }
    }

    /// Pone las letras en el orden en que se leen: PDFium mezcla las de algunas columnas y mete en medio las lecturas pequeñas del margen.
    /// `texts` incluye los de los grupos (`scan(page:openingGroups:)`).
    mutating func arrange(_ texts: [TextFragment], on sheet: FPDF_PAGE) {
        var own: [[Int32]] = []
        for (object, _, _) in Self.drawn(on: sheet) where FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_TEXT {
            own.append(objects[object]?.letters.map(\.index) ?? [])
        }
        guard own.count == texts.count else { return }
        let lines = LineGrouping.lines(texts), columns = lines.filter { $0.contains(where: \.isVertical) }
        func isSmall(_ line: [TextFragment]) -> Bool {
            let size = line[0].size, center = line[0].baseline
            return line[0].isVertical && columns.contains { other in
                let big = other[0]
                return size < 0.7 * big.size && abs(big.angle - line[0].angle) < 0.05 && abs(center - big.baseline) < 1.3 * big.size
                    && other.contains { $0.start < (line.last?.end ?? 0) && $0.end > line[0].start }
            }
        }
        let sorted = lines.map { (line: $0, isSmall: isSmall($0), first: $0.map(\.index).min() ?? 0) }.sorted { ($0.isSmall ? 1 : 0, $0.first) < ($1.isSmall ? 1 : 0, $1.first) }
        var result: [Int32] = []
        for (line, _, _) in sorted {
            let (once, copies) = LineGrouping.separateCopies(line), composed = LineGrouping.compose(once)
            for (k, fragment) in once.enumerated() {
                if k > 0, composed.ranges[k].lowerBound > composed.ranges[k - 1].upperBound { result.append(-1) }
                result += own[fragment.index]
            }
            result.append(-2)
            for copy in copies { result += own[copy.fragment.index] + [-2] }
        }
        order = result
    }

    /// Si se ve de arriba abajo en la pantalla, con la página girada `pageTurns` cuartos de vuelta.
    static func isTall(_ down: CGVector, pageTurns: Int) -> Bool { (abs(down.dy) > abs(down.dx)) == (pageTurns % 2 == 0) }

    /// Recuadros de unas letras seguidas, uno por línea o columna, en coordenadas de la página. `down` es nil si no es una columna.
    func boxes(of range: Range<Int>, in page: FPDF_TEXTPAGE) -> [(box: CGRect, down: CGVector?)] {
        var result: [(box: CGRect, down: CGVector?)] = [], center: CGFloat?, rest: Range<Int32>?
        func flush() {
            guard let run = rest else { return }
            for i in 0..<max(0, FPDFText_CountRects(page, run.lowerBound, Int32(run.count))) {
                var (l, t, r, b) = (0.0, 0.0, 0.0, 0.0)
                guard FPDFText_GetRect(page, i, &l, &t, &r, &b) != 0, r > l, t > b else { continue }
                result.append((CGRect(x: l, y: b, width: r - l, height: t - b), nil))
            }
            rest = nil
        }
        if cells.isEmpty, order == nil { rest = Int32(range.lowerBound)..<Int32(range.upperBound); flush(); return result }
        for i in range.map(source) where i >= 0 {
            guard let cell = cells[i] else {
                // Los saltos que PDFium pone entre letras apiladas no parten la columna.
                if center != nil, FPDFText_IsGenerated(page, i) == 1 { continue }
                center = nil
                if let old = rest, old.upperBound != i { flush() }
                rest = (rest?.lowerBound ?? i)..<i + 1
                continue
            }
            flush()
            if let old = center, let last = result.last, last.down == cell.down, abs(old - cell.center) < 0.25 * min(cell.box.width, cell.box.height),
               last.box.insetBy(dx: -0.6 * cell.box.width, dy: -0.6 * cell.box.height).intersects(cell.box) {
                result[result.count - 1].box = last.box.union(cell.box)
            } else { result.append((cell.box, cell.down)) }
            center = cell.center
        }
        flush()
        // Una palabra tumbada o un número van con la columna en la que están.
        func join(_ k: Int, into j: Int) -> Bool {
            guard let down = result[j].down, result[k].down == nil else { return false }
            let column = result[j].box, word = result[k].box, isTall = abs(down.dy) > abs(down.dx), size = isTall ? column.width : column.height
            guard isTall ? column.insetBy(dx: -0.1 * size, dy: 0).contains(CGPoint(x: word.midX, y: column.midY)) && word.width < 1.4 * size
                : column.insetBy(dx: 0, dy: -0.1 * size).contains(CGPoint(x: column.midX, y: word.midY)) && word.height < 1.4 * size,
                column.insetBy(dx: isTall ? 0 : -0.6 * size, dy: isTall ? -0.6 * size : 0).intersects(word) else { return false }
            let all = column.union(word)
            result[j].box = isTall ? CGRect(x: column.minX, y: all.minY, width: column.width, height: all.height) : CGRect(x: all.minX, y: column.minY, width: all.width, height: column.height)
            result.remove(at: k)
            return true
        }
        var i = 0
        while i < result.count {
            if i + 1 < result.count, join(i + 1, into: i) { continue }
            if i > 0, join(i - 1, into: i) { i -= 1; continue }
            // Dos trozos de la misma columna que ha unido la palabra de en medio.
            if i > 0, let down = result[i].down, result[i - 1].down == down {
                let a = result[i - 1].box, b = result[i].box, size = min(a.width, a.height, b.width, b.height)
                if a.insetBy(dx: -0.6 * size, dy: -0.6 * size).intersects(b),
                   abs(down.dy) > abs(down.dx) ? abs(a.midX - b.midX) < 0.25 * size : abs(a.midY - b.midY) < 0.25 * size {
                    result[i - 1].box = a.union(b)
                    result.remove(at: i)
                    i -= 1
                    continue
                }
            }
            i += 1
        }
        return result
    }
}

extension TextFragment {
    /// El mismo texto en el mismo sitio. PDFium redondea, y puede variar una centésima de punto.
    func isSame(as other: TextFragment) -> Bool {
        text == other.text && abs(bounds.minX - other.bounds.minX) < 0.05 && abs(bounds.minY - other.bounds.minY) < 0.05
            && abs(bounds.maxX - other.bounds.maxX) < 0.05 && abs(bounds.maxY - other.bounds.maxY) < 0.05
    }

    /// Lo coloca en una columna: se lee hacia abajo y `baseline` es su centro.
    mutating func standUp(top: CGPoint, height: CGFloat) {
        angle = atan2(sin(angle - .pi / 2), cos(angle - .pi / 2))
        let (c, s) = (cos(angle), sin(angle))
        start = top.x * c + top.y * s
        end = start + height
        baseline = top.y * c - top.x * s
        lastStart = end - size
        isVertical = true
    }

    /// Une a las columnas lo que llevan dentro: palabras tumbadas, números derechos y letras sueltas entre ellos.
    static func completeColumns(_ all: inout [TextFragment]) {
        guard all.contains(where: { $0.isVertical || $0.hangs != nil }) else { return }
        func isNear(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(atan2(sin(a - b), cos(a - b))) < 0.05 }
        /// Pone derecho el fragmento `k` si sigue o precede, en el orden del dibujo, a otro de una columna.
        /// `isAfter`: `k` va debajo de `j`.
        func join(_ k: Int, _ j: Int, isAfter: Bool? = nil) -> Bool {
            guard all.indices.contains(j), !all[k].isVertical, isNear(all[k].angle - .pi / 2, all[j].angle), !all[k].text.isEmpty, all[k].text.count <= 4 else { return false }
            let me = all[k], other = all[j], size = other.size
            let otherCenter = other.isVertical ? other.baseline : other.baseline + 0.35 * size
            // Una palabra tumbada solo hace columna con una letra japonesa al lado, o si ya está en una.
            guard other.isVertical || me.hangs != nil || all.contains(where: {
                $0.isVertical && isNear($0.angle, other.angle) && abs($0.baseline - otherCenter) < 0.25 * size && $0.start < other.end + 1.5 * size && $0.end > other.start - 1.5 * size
            }) else { return false }
            let (c, s) = (cos(me.angle), sin(me.angle)), height = me.baseline + (me.hangs == true ? 0 : 0.88 * me.size)
            // `start` y `end` miden a lo ancho de la columna, y `baseline`, hacia arriba. Los signos no están en el centro de su hueco.
            let center = me.hangs.map { $0 ? me.origin : me.origin + 0.5 * me.size } ?? (me.start + me.end) / 2
            let gap = isAfter ?? (j < k) ? -height - other.end : other.start - (-height + me.size)
            guard me.end - me.start < 1.3 * size, abs(center - otherCenter) < 0.25 * size, abs(gap) < 0.6 * size, me.size > 0.5 * size else { return false }
            all[k].standUp(top: CGPoint(x: center * c - height * s, y: center * s + height * c), height: me.size)
            // El mismo centro que la columna, aunque el número sea algo asimétrico.
            if other.isVertical { all[k].baseline = other.baseline }
            return true
        }
        /// Si está justo encima o debajo, y en su centro.
        func isInside(_ k: Int, _ j: Int) -> Bool {
            let me = all[k], other = all[j], top = -(me.baseline + 0.88 * me.size)
            return abs((me.start + me.end) / 2 - other.baseline) < 0.15 * other.size && me.size > 0.8 * other.size && me.size < 1.2 * other.size
                && (abs(top - other.end) < 0.3 * other.size || abs(other.start - top - me.size) < 0.3 * other.size)
        }
        while true {
            var isDone = true
            for k in all.indices where join(k, k - 1) { isDone = false }
            for k in all.indices.reversed() where join(k, k + 1) { isDone = false }
            if isDone { break }
        }
        // Hay programas que dibujan los números aparte, después de todo lo demás.
        for k in all.indices where !all[k].isVertical && all[k].hangs == nil && !all[k].text.isEmpty && all[k].text.count <= 3 && all[k].text.allSatisfy(\.isNumber) {
            if let j = all.indices.first(where: { all[$0].isVertical && isNear(all[k].angle - .pi / 2, all[$0].angle) && isInside(k, $0) }) { _ = join(k, j, isAfter: all[j].start < -(all[k].baseline + 0.88 * all[k].size)) }
        }
        // La copia de un texto dibujado dos veces, como contorno y relleno, llega sin letras: va en la misma columna.
        for k in all.indices where all[k].text.isEmpty && !all[k].isVertical && !all[k].bounds.isEmpty {
            func isCopy(of f: TextFragment) -> Bool {
                let margin = 0.25 * f.size, a = all[k].bounds, b = f.bounds
                return f.isVertical && !f.text.isEmpty && abs(all[k].size - f.size) < 0.05 * f.size && abs(a.minX - b.minX) < margin && abs(a.minY - b.minY) < margin
                    && abs(a.maxX - b.maxX) < margin && abs(a.maxY - b.maxY) < margin
            }
            guard let one = all.first(where: { isCopy(of: $0) }) else { continue }
            (all[k].angle, all[k].start, all[k].end, all[k].baseline) = (one.angle, one.start, one.end, one.baseline)
            (all[k].lastStart, all[k].pitch, all[k].isVertical) = (one.lastStart, one.pitch, true)
        }
        // Algunas fuentes traen las letras latinas ya tumbadas. Se nota en que van más juntas que las derechas.
        func isLatin(_ f: TextFragment) -> Bool { f.isVertical && f.hangs == nil && f.text.count == 1 }
        var lying: Set<Int> = []
        for k in all.indices.dropFirst() where isLatin(all[k]) && isLatin(all[k - 1]) && all[k].angle == all[k - 1].angle && abs(all[k].start - all[k - 1].start) < 0.85 * all[k].size {
            lying.formUnion([k - 1, k])
        }
        for k in lying {
            all[k].isVertical = false
            (all[k].start, all[k].end, all[k].origin) = (all[k].ink.lowerBound, all[k].ink.upperBound, all[k].ink.lowerBound)
        }
        let columns = all.filter(\.isVertical)
        for k in all.indices where !all[k].isVertical && !lying.contains(k) {
            let center = all[k].baseline + 0.35 * all[k].size
            guard let column = columns.first(where: {
                isNear($0.angle, all[k].angle) && abs($0.baseline - center) < 0.25 * $0.size && min($0.size, all[k].size) > 0.6 * max($0.size, all[k].size)
            }) else { continue }
            all[k].angle = column.angle
            all[k].baseline = column.baseline
        }
    }
}

extension PDFEngine {
    /// Lo mismo que `rewriting`, para una línea que se lee de arriba abajo.
    nonisolated func rewritingColumn(_ line: [TextFragment], _ copies: [(fragment: TextFragment, of: Int)], _ change: LineChange, before: Scan, page: Int,
                                     fonts: FontLibrary, forced: FontTraits?) async throws -> TextEdit {
        let first = line[change.fragments.lowerBound], last = line[change.fragments.upperBound - 1]
        let text = change.text.unicodeScalars.map { $0.value == 0xA0 ? 32 : $0.value }
        let steps = (line.compactMap(\.pitch) + zip(line.dropFirst(), line).filter { $0.isVertical && $1.isVertical }.map { $0.start - $1.lastStart })
            .filter { $0 > 0.6 * first.size && $0 < 2.5 * first.size }.sorted()
        let pitch = steps.isEmpty ? first.size : steps[steps.count / 2], (c, s) = (cos(first.angle), sin(first.angle))
        let start = first.isVertical ? first.start : first.origin
        // Hay quien pone los números uno encima de otro.
        func isLatin(_ f: TextFragment) -> Bool { f.isVertical && f.text.count == 1 && f.text.unicodeScalars.allSatisfy { !Script.isEastAsian($0.value) } }
        let isStacked = zip(line.dropFirst(), line).contains { isLatin($0) && isLatin($1) }
        let kinds = Script.kinds(text, isLying: !first.isVertical, isStacked: isStacked && first.isVertical)
        // Si lo siguiente va pegado, lo que se cambia acaba donde empieza.
        let next = line.indices.contains(change.fragments.upperBound) ? line[change.fragments.upperBound].start : .infinity
        let end = last.isVertical ? min(last.lastStart + pitch, max(next, last.lastStart)) : last.end
        let place = cq_column(x: start * c - first.baseline * s, y: start * s + first.baseline * c, downX: c, downY: s, em: first.size, pitch: pitch,
                              length: end - start)
        let cells = (line.enumerated().map { ($1, $0, false) } + copies.map { ($0.fragment, $0.of, true) }).filter { $0.1 >= change.fragments.lowerBound }.map { fragment, position, isCopy in
            let isKept = forced != nil && !isCopy && fragment.text.isEmpty && !fragment.isContinued
            let role = isKept || !change.fragments.contains(position) ? cq_shift : position == change.fragments.lowerBound && !isCopy ? cq_write : cq_remove
            return cq_cell(index: Int32(fragment.index), role: Int32(role))
        }
        let columns = before.texts.filter(\.isVertical).map { Int32($0.index) }, wanted = Set(line.map(\.index) + copies.map(\.fragment.index))
        let others = before.texts.filter { !wanted.contains($0.index) }
        // La línea entera, tal como debe quedar.
        let old = LineGrouping.compose(line), letters = Array(old.text)
        let whole = (letters[..<old.ranges[change.fragments.lowerBound].lowerBound] + Array(change.text) + letters[old.ranges[change.fragments.upperBound - 1].upperBound...]).filter { !$0.isWhitespace }

        func attempt(_ font: FontSubset?, whole isWhole: Bool = false) async throws -> PDFEngine {
            let data = try await Task.detached(priority: .userInitiated) { [self] in
                try output { bytes, size, password, out, outSize, error, capacity in
                    func call(_ new: UnsafePointer<cq_new_font>?) -> Int32 {
                        cq_write_column(bytes, size, password, Int32(page), place, cells, cells.count, columns, columns.count, text, kinds, text.count, new,
                                        Int32(before.texts.count), Int32(before.images.count), out, outSize, error, capacity)
                    }
                    return font.map { $0.withC(whole: isWhole, call) } ?? call(nil)
                }
            }.value
            let result = try await PDFEngine(data: data, password: password), after = try await result.scan(page: page)
            var next = after.texts[...]
            guard result.pageSizes == pageSizes, after.images == before.images,
                  // Lo demás sigue igual y en el mismo orden.
                  others.allSatisfy({ old in
                      guard let i = next.firstIndex(where: { $0.isSame(as: old) }) else { return false }
                      next = next[(i + 1)...]
                      return true
                  }),
                  LineGrouping.lines(after.texts).contains(where: { LineGrouping.compose(LineGrouping.separateCopies($0).line).text.filter { !$0.isWhitespace } == String(whole) })
            else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
            return result
        }
        if forced == nil, let result = try? await attempt(nil) { return TextEdit(engine: result, substituteFont: nil) }
        let upright = Set(zip(text, kinds).filter { $1 == UInt8(cq_upright) }.map(\.0))
        guard let font = fonts.subset(for: forced ?? LineGrouping.main(line).font, text: text.filter { $0 != 32 } + (text.contains(32) ? [32] : []), upright: upright) else { throw PDFError.missingGlyphs }
        return TextEdit(engine: try await attempt(font, whole: forced != nil), substituteFont: font.displayName)
    }

    /// Mueve, escala y colorea textos con cualquier dirección de escritura. `change`, en coordenadas de la página.
    nonisolated func transforming(_ line: [TextFragment], page: Int, by change: CGAffineTransform, color: [Double]?, before: Scan) async throws -> Data {
        let indexes = line.map { Int32($0.index) }, values = Self.values(change)
        return try await Task.detached(priority: .userInitiated) { [self] in
            try output { bytes, size, password, out, outSize, error, capacity in
                func call(_ color: UnsafePointer<Double>?) -> Int32 {
                    cq_transform_text(bytes, size, password, Int32(page), indexes, indexes.count, values, color, Int32(before.texts.count), Int32(before.images.count),
                                      out, outSize, error, capacity)
                }
                return color.map { $0.withUnsafeBufferPointer { call($0.baseAddress) } } ?? call(nil)
            }
        }.value
    }

    /// Añade una columna. La primera letra queda donde estaría la de una línea horizontal.
    nonisolated func addingColumn(_ new: NewText, page: Int, fonts: FontLibrary) async throws -> (engine: PDFEngine, fits: Bool) {
        let text = Self.singleLine(new.text), style = new.style, unicodes = text.unicodeScalars.map(\.value), kinds = Script.kinds(unicodes)
        let upright = Set(zip(unicodes, kinds).filter { $1 == UInt8(cq_upright) }.map(\.0))
        guard let font = fonts.subset(for: FontTraits(name: style.fontName), text: unicodes, upright: upright) else { throw PDFError.missingGlyphs }
        // Lo que va a ocupar, para que no se salga por abajo.
        let widths = Dictionary(uniqueKeysWithValues: zip(font.unicodes, font.widths))
        var length: CGFloat = 0, previous: UInt8?
        for (i, (unicode, kind)) in zip(unicodes, kinds).enumerated() {
            switch Int(kind) {
            case cq_upright, cq_stacked: length += 1
            case cq_sideways: length += CGFloat(widths[unicode] ?? 0) / 1000
            case cq_combined: length += previous == kind ? 0 : 1
            default: length += i > 0 && i + 1 < kinds.count && kinds[i - 1] == UInt8(cq_upright) && kinds[i + 1] == UInt8(cq_upright) ? 0.7 : 0.33
            }
            previous = kind
        }
        length *= style.size
        let frame = pageSizes[page], half = style.size / 2
        let top = CGPoint(x: min(max(new.origin.x + half, half), max(half, frame.width - half)), y: max(0, min(new.origin.y - 0.88 * style.size, frame.height - length)))
        let before = try await scan(page: page), t = try await viewToPage(page: page), start = top.applying(t), unit = hypot(t.c, t.d)
        guard unit > 0 else { throw PDFError.edit("Texto no válido.") }
        let place = cq_column(x: start.x, y: start.y, downX: t.c / unit, downY: t.d / unit, em: style.size * unit, pitch: style.size * unit, length: 0), color = style.color.rgb
        let data = try await Task.detached(priority: .userInitiated) { [self] in
            try output { bytes, size, password, out, outSize, error, capacity in
                font.withC(whole: true) { cq_add_column(bytes, size, password, Int32(page), place, color, unicodes, kinds, unicodes.count, $0, Int32(before.texts.count),
                                                        Int32(before.images.count), out, outSize, error, capacity) }
            }
        }.value
        let result = try await PDFEngine(data: data, password: password), after = try await result.scan(page: page), added = after.texts.dropFirst(before.texts.count)
        let area = CGRect(x: top.x - half, y: top.y, width: style.size, height: length).insetBy(dx: -half, dy: -half)
        guard result.pageSizes == pageSizes, after.images == before.images, !added.isEmpty,
              zip(after.texts, before.texts).allSatisfy({ $0.isSame(as: $1) }), added.allSatisfy({ area.contains($0.bounds) }),
              added.map(\.text).joined().filter({ !$0.isWhitespace }) == text.filter({ !$0.isWhitespace })
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return (result, length <= frame.height)
    }
}
