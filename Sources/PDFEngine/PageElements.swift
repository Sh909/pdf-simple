import CoreGraphics
import CPDFium
import CQPDF
import Foundation

/// Algo que se puede seleccionar en una página.
public struct PageElement: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// Una línea: puede estar formada por varios fragmentos.
        case text(String)
        case image
        /// Contenido anidado que esta versión no sabe editar.
        case group
        /// Marca, nota o dibujo puesto encima de la página, no parte de su contenido.
        case annotation(Annotation)
    }
    public let kind: Kind
    /// Posición en puntos, con el origen arriba a la izquierda y la rotación aplicada.
    public internal(set) var bounds: CGRect
    /// Números de los textos o imágenes que lo forman, en el orden del PDF.
    let objects: [Int]
    public let isEditable: Bool
    /// Tamaño de letra en puntos y nombre de la fuente, para editar con un aspecto parecido.
    public var fontSize: CGFloat = 12
    public var fontName = ""
    public internal(set) var isBold = false, isItalic = false
    /// Color del texto: rojo, verde y azul, de 0 a 255.
    public internal(set) var color: [Int] = [0, 0, 0]
    /// Texto que se lee de arriba abajo, como en los libros japoneses.
    public internal(set) var isVertical = false

    /// Zonas que ocupa, si no llena todo su recuadro: un texto inclinado o un subrayado de varias líneas.
    var shapes: [TextShape] = []
    /// Lo que se señala al seleccionarlo y responde al tocarlo.
    public var outline: [TextShape] { shapes.isEmpty ? [TextShape(bounds)] : shapes }
    public var isNote: Bool { if case .annotation(let found) = kind { found.type == .note } else { false } }

    public var id: String { "\(kind.name)-\(objects.first ?? -1)" }
}

extension PageElement.Kind {
    var name: String {
        switch self {
        case .text: "texto"
        case .image: "imagen"
        case .group: "grupo"
        case .annotation: "anotación"
        }
    }
}

public struct PageElements: Sendable {
    public let items: [PageElement]
    let textCount: Int
    let imageCount: Int
    /// La página es una imagen, por ejemplo escaneada: no hay texto visible que editar.
    public let isPicture: Bool
    /// Falso si no se sabe qué instrucción corresponde a cada elemento: entonces la página no se modifica.
    public let isEditable: Bool

    /// Anotaciones de cualquier tipo que tiene la página, también enlaces y campos.
    let annotationCount: Int
    /// Campos de formulario, en el orden del documento.
    public var fields: [FormField] = []
    public func field(at point: CGPoint) -> FormField? { fields.first { !$0.isReadOnly && $0.bounds.contains(point) } }

    /// La línea que contiene ahora el primer texto de otra: moverla o cambiar su color no altera los números.
    public func line(like old: PageElement) -> PageElement? {
        items.first { item in if case .text = item.kind { old.objects.first.map(item.objects.contains) ?? false } else { false } }
    }
    /// Elemento con el último texto, la última imagen o la última anotación: lo recién añadido.
    public var lastText: PageElement? { items.first { if case .text = $0.kind { $0.objects.contains(textCount - 1) } else { false } } }
    public var lastImage: PageElement? { items.first { $0.kind == .image && $0.objects == [imageCount - 1] } }

    public var lastAnnotation: PageElement? { items.first { if case .annotation = $0.kind { $0.objects == [annotationCount - 1] } else { false } } }

    /// Elemento bajo un punto. Las anotaciones están encima; el texto va antes que las imágenes, y lo pequeño antes que lo grande.
    public func element(at point: CGPoint, below: Bool = false) -> PageElement? {
        element(at: point) { item in if below, case .annotation = item.kind { false } else { true } }
    }

    func element(at point: CGPoint, where isWanted: (PageElement) -> Bool) -> PageElement? {
        func rank(_ e: PageElement) -> Int {
            switch e.kind {
            case .annotation: -1
            case .text: 0
            case .image: 1
            case .group: 2
            }
        }
        return items.filter { item in
            isWanted(item) && item.outline.contains { $0.grown(1.5, 1.5).contains(point) }
        }.min {
            (rank($0), $0.bounds.width * $0.bounds.height) < (rank($1), $1.bounds.width * $1.bounds.height)
        }
    }
}

/// Un grupo ya abierto, en un documento aparte. El original no cambia.
public final class OpenedGroup: Sendable, Equatable {
    public let engine: PDFEngine, original: PDFEngine
    public let page: Int
    /// Lo que hay en la página con el grupo abierto. Sus números solo valen en `engine`.
    public let elements: PageElements
    public let group: PageElement
    /// Lo que ya estaba suelto: de su nombre en `engine` al elemento original.
    private let outside: [String: PageElement]

    init(_ group: PageElement, page: Int, original: PDFEngine, before: PageElements, engine: PDFEngine, elements: PageElements) {
        (self.group, self.page, self.original, self.engine, self.elements) = (group, page, original, engine, elements)
        var free = before.items.filter { $0 != group }, outside: [String: PageElement] = [:]
        func isSame(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) < 0.05 && abs(a.minY - b.minY) < 0.05 && abs(a.maxX - b.maxX) < 0.05 && abs(a.maxY - b.maxY) < 0.05 }
        for item in elements.items {
            guard let i = free.firstIndex(where: { $0.kind == item.kind && isSame($0.bounds, item.bounds) }) else { continue }
            outside[item.id] = free.remove(at: i)
        }
        self.outside = outside
    }

    /// El elemento del documento original, si no hace falta abrir el grupo para tocarlo. Un dibujo que sigue agrupado cuenta como el grupo entero.
    public func original(of element: PageElement) -> PageElement? { outside[element.id] ?? (element.kind == .group ? group : nil) }

    /// Dibujos del grupo que siguen agrupados: no se pueden tocar por separado.
    public func isRemainder(_ element: PageElement) -> Bool { element.kind == .group && outside[element.id] == nil }

    /// La primera parte, de arriba abajo.
    var firstPart: PageElement? { elements.items.filter { original(of: $0) == nil }.min { ($0.bounds.minY.rounded(), $0.bounds.minX) < ($1.bounds.minY.rounded(), $1.bounds.minX) } }

    /// Lo que se ve del grupo en un punto. El texto va antes que las imágenes.
    func part(at point: CGPoint) -> PageElement? { elements.element(at: point) { self.original(of: $0) == nil } }

    public static func == (a: OpenedGroup, b: OpenedGroup) -> Bool { a === b }
}

/// Algo que se puede cambiar, y el grupo donde está, ya abierto.
public struct OpenedPart: Sendable {
    public let element: PageElement
    public let group: OpenedGroup?
}

/// Fragmento de texto con su posición a lo largo de la línea (`start`, `end`) y la altura de su base.
struct TextFragment {
    let index: Int
    /// Puesto entre todo lo que dibuja la página.
    var order = 0
    let text: String
    let size: CGFloat
    var angle: CGFloat
    var start: CGFloat, end: CGFloat, baseline: CGFloat
    let bounds: CGRect
    /// Punto donde empieza a escribirse, sobre la línea, y unidades de página por unidad de texto.
    var origin: CGFloat = 0
    var scale: CGFloat = 1
    var font = FontTraits()
    /// Los PDF escaneados llevan a menudo el texto reconocido, invisible, sobre la imagen.
    var isInvisible = false
    /// De unidades de texto a la página, sin el tamaño de letra.
    var matrix = CGAffineTransform.identity
    var color: [Int] = [0, 0, 0]
    /// Es parte de una columna: letras derechas que se leen de arriba abajo. `baseline` es entonces su centro.
    var isVertical = false
    /// Dónde empieza su última letra y, si hay varias, cuánto va de una a otra.
    var lastStart: CGFloat = 0, pitch: CGFloat?
    /// Para una sola letra japonesa, china o coreana: si cuelga del punto donde está o se apoya en él.
    var hangs: Bool?
    /// Hasta dónde llega el dibujo, en perpendicular a la línea y hacia abajo.
    var ink: ClosedRange<CGFloat> = 0...0
    /// Si está inclinado, lo que ocupa.
    var slant: SlantedRun?
    /// El texto alternativo que comparte con otros. PDFium lo da en uno solo de ellos, no siempre el primero.
    var replacement: UInt?
    /// Lo que dice está en otro fragmento.
    var isContinued: Bool { text.isEmpty && replacement != nil }

    func isHidden(over image: CGRect) -> Bool { isInvisible && image.insetBy(dx: -2, dy: -2).contains(CGPoint(x: bounds.midX, y: bounds.midY)) }
}

enum LineGrouping {
    /// Une los fragmentos que forman una misma línea. Un hueco grande separa columnas y celdas.
    static func lines(_ fragments: [TextFragment]) -> [[TextFragment]] {
        var result: [[TextFragment]] = []
        let byAngle = Dictionary(grouping: fragments) { Int(($0.angle * 180 / .pi).rounded()) }
        for (_, group) in byAngle.sorted(by: { $0.key < $1.key }) {
            var rows: [[TextFragment]] = []
            for fragment in group.sorted(by: { $0.baseline > $1.baseline }) {
                if let last = rows.last?.last, abs(last.baseline - fragment.baseline) <= 0.2 * min(last.size, fragment.size) {
                    rows[rows.count - 1].append(fragment)
                } else { rows.append([fragment]) }
            }
            for row in rows {
                var line: [TextFragment] = [], end: CGFloat = 0
                for fragment in row.sorted(by: { ($0.start, $0.index) < ($1.start, $1.index) }) {
                    if let last = line.last {
                        let size = max(last.size, fragment.size), ratio = min(last.size, fragment.size) / size
                        // Una coma o un punto pueden colgar debajo de la columna, y acercarla a la de la altura siguiente.
                        let hangs = last.isVertical && last.text.last.map { "、。，．".contains($0) } == true
                        if fragment.start - end > (hangs ? 0.8 : 1.5) * size || ratio < 0.6 {
                            result.append(line)
                            line = []
                        }
                    }
                    end = line.isEmpty ? fragment.end : max(end, fragment.end)
                    line.append(fragment)
                }
                if !line.isEmpty { result.append(line) }
            }
        }
        return result.filter { $0.contains { !$0.text.allSatisfy(\.isWhitespace) } }
    }

    /// Algunos PDF dibujan el mismo texto varias veces en el mismo sitio, por ejemplo para simular negrita.
    /// Separa esas copias; `of` es la posición en `line` del fragmento que repiten.
    static func separateCopies(_ fragments: [TextFragment]) -> (line: [TextFragment], copies: [(fragment: TextFragment, of: Int)]) {
        func overlaps(_ a: TextFragment, _ b: TextFragment) -> Bool {
            abs(a.start - b.start) < 0.1 * a.size && abs(a.end - b.end) < 0.1 * a.size
        }
        func isBlank(_ f: TextFragment) -> Bool { f.text.allSatisfy(\.isWhitespace) }
        var line: [TextFragment] = [], repeated: [TextFragment] = []
        for fragment in fragments {
            // PDFium deja sin texto la copia que va justo detrás del original.
            let isCopy = fragment.text.isEmpty
                ? fragment.end > fragment.start && fragments.contains { !isBlank($0) && overlaps($0, fragment) }
                : !isBlank(fragment) && line.contains { $0.text == fragment.text && overlaps($0, fragment) }
            if isCopy { repeated.append(fragment) } else { line.append(fragment) }
        }
        let copies = repeated.compactMap { copy in
            line.firstIndex { !isBlank($0) && overlaps($0, copy) }.map { (fragment: copy, of: $0) }
        }
        return (line, copies)
    }

    /// Une los textos y pone un espacio donde solo hay un hueco.
    static func compose(_ line: [TextFragment]) -> ComposedLine {
        var text = "", ranges: [Range<Int>] = [], end: CGFloat = 0
        let latin: CGFloat = line.contains(where: \.isVertical) ? 0.25 : 0.15
        for fragment in line {
            // El japonés no separa palabras, y sus comas y puntos dejan mucho hueco.
            let gap: CGFloat = Script.isIdeographic(text.last) || Script.isIdeographic(fragment.text.first) || fragment.isVertical ? 0.6 : latin
            if !text.isEmpty, fragment.start - end > gap * fragment.size, text.last?.isWhitespace == false,
               fragment.text.first?.isWhitespace == false { text += " " }
            let start = text.count
            text += fragment.text
            ranges.append(start..<text.count)
            end = fragment.end
        }
        return ComposedLine(text: text, ranges: ranges)
    }

    /// El fragmento con más letras: el que da su aspecto a la línea. El primero puede ser solo una viñeta.
    static func main(_ line: [TextFragment]) -> TextFragment {
        func letters(_ f: TextFragment) -> Int { f.text.count { $0.isLetter || $0.isNumber } }
        return line.dropFirst().reduce(line[0]) { letters($1) > letters($0) ? $1 : $0 }
    }

    static func text(of line: [TextFragment]) -> String { compose(separateCopies(line).line).text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Texto de una línea y la parte que corresponde a cada fragmento.
struct ComposedLine: Equatable {
    let text: String
    let ranges: [Range<Int>]
}

extension PDFEngine {
    /// Textos e imágenes de una página.
    public nonisolated func elements(page: Int) async throws -> PageElements {
        async let seen = scan(page: page)
        let counts = try? await Task.detached(priority: .userInitiated) { [self] in try instructionCounts(page: page) }.value
        let (fragments, images, groups, _) = try await seen
        let notes = try await annotations(page: page), fields = try await form().fields.filter { $0.page == page }
        try Task.checkCancellation()
        // Si PDFium y qpdf no ven lo mismo, no se sabe qué instrucción tocar.
        let editable = counts.map { $0.texts == fragments.count && $0.images == images.count } ?? false
        let frame = CGRect(origin: .zero, size: pageSizes[page]), toView = try await viewToPage(page: page).inverted()
        // El texto invisible de una imagen no se ofrece para editar: el cambio no se vería. Se borra con la imagen.
        let shown = LineGrouping.lines(fragments).filter { line in !line.allSatisfy { f in (images + groups).contains { f.isHidden(over: $0) } } }
        let visibleImages = images.map { $0.intersection(frame) }.filter { !$0.isNull }
        let covered = visibleImages.reduce(0) { $0 + $1.width * $1.height }
        let isPicture = covered >= 0.7 * frame.width * frame.height && groups.isEmpty
            && !shown.contains { $0.contains { !$0.isInvisible && $0.bounds.intersects(frame) } }
        let lines = shown.map { line in
            let main = LineGrouping.main(line), slant = line.contains(where: \.isVertical) ? nil : SlantedRun.joined(line.compactMap(\.slant))
            return PageElement(kind: .text(LineGrouping.text(of: line)),
                        bounds: line.dropFirst().reduce(line[0].bounds) { $0.union($1.bounds) },
                        objects: line.map(\.index).sorted(), isEditable: editable,
                        fontSize: main.size, fontName: main.font.name,
                        isBold: main.font.bold, isItalic: main.font.italic, color: main.color, isVertical: line.contains(where: \.isVertical),
                        shapes: slant.map { [$0.shape(toView: toView)] } ?? [])
        }
        let items = lines
            + images.enumerated().map { PageElement(kind: .image, bounds: $1, objects: [$0], isEditable: editable) }
            + groups.enumerated().map { PageElement(kind: .group, bounds: $1, objects: [$0], isEditable: false) }
            + notes.items
        return PageElements(
            items: items.filter { !$0.bounds.isEmpty && $0.bounds.intersects(frame) }.map {
                var item = $0
                item.bounds = $0.bounds.intersection(frame)
                return item
            },
            textCount: fragments.count, imageCount: images.count, isPicture: isPicture, isEditable: editable, annotationCount: notes.count, fields: fields)
    }

    /// Cuántas instrucciones de texto e imagen encuentra qpdf en la página.
    nonisolated func instructionCounts(page: Int) throws -> (texts: Int, images: Int) {
        var texts: Int32 = 0, images: Int32 = 0
        try withPassword { bytes, size, password, error, capacity in
            cq_count_range(bytes, size, password, Int32(page), 1, &texts, &images, error, capacity)
        }
        return (Int(texts), Int(images))
    }

    /// `openingGroups`: también los textos que hay dentro de los grupos. Sirve para leer; para editar, sus números no valen.
    func scan(page index: Int, openingGroups: Bool = false) throws -> (texts: [TextFragment], images: [CGRect], groups: [CGRect], imageOrders: [Int]) {
        try Task.checkCancellation()
        guard pageSizes.indices.contains(index), let page = FPDF_LoadPage(document, Int32(index)) else { throw PDFError.page(index) }
        defer { FPDF_ClosePage(page) }
        let textPage = FPDFText_LoadPage(page)
        defer { FPDFText_ClosePage(textPage) }
        let letters = PageLetters(page, textPage, isRightToLeft: isRightToLeft)

        func toView(_ box: CGRect) -> CGRect { self.toView(box, page: page, index: index) }
        func box(_ object: FPDF_PAGEOBJECT) -> CGRect {
            var (l, b, r, t): (Float, Float, Float, Float) = (0, 0, 0, 0)
            guard FPDFPageObj_GetBounds(object, &l, &b, &r, &t) != 0 else { return .zero }
            return CGRect(x: CGFloat(l), y: CGFloat(b), width: CGFloat(r - l), height: CGFloat(t - b))
        }

        var texts: [TextFragment] = [], images: [CGRect] = [], groups: [CGRect] = [], imageOrders: [Int] = []
        let drawn = PageLetters.drawn(on: page).filter { openingGroups || !$0.isGrouped }
        for (i, (object, place, isGrouped)) in drawn.enumerated() {
            switch FPDFPageObj_GetType(object) {
            case FPDF_PAGEOBJ_TEXT:
                let bounds = box(object).applying(place)
                var matrix = FS_MATRIX(), fontSize: Float = 0
                FPDFPageObj_GetMatrix(object, &matrix)
                FPDFTextObj_GetFontSize(object, &fontSize)
                let full = CGAffineTransform(a: CGFloat(matrix.a), b: CGFloat(matrix.b), c: CGFloat(matrix.c), d: CGFloat(matrix.d), tx: CGFloat(matrix.e), ty: CGFloat(matrix.f)).concatenating(place)
                let a = full.a, b = full.b, angle = atan2(b, a)
                let height = CGFloat(fontSize) * hypot(full.c, full.d)
                let (cosine, sine) = (cos(angle), sin(angle))
                let along = [(bounds.minX, bounds.minY), (bounds.maxX, bounds.minY), (bounds.minX, bounds.maxY), (bounds.maxX, bounds.maxY)]
                    .map { $0.0 * cosine + $0.1 * sine }
                let (x, y) = (full.tx, full.ty)
                texts.append(TextFragment(
                    index: texts.count, order: i, text: letters.objects[object]?.text ?? "", size: max(abs(height), 0.1), angle: angle,
                    start: along.min() ?? 0, end: along.max() ?? 0, baseline: y * cosine - x * sine, bounds: toView(bounds),
                    origin: x * cosine + y * sine, scale: hypot(a, b), font: Self.traits(of: object),
                    isInvisible: FPDFTextObj_GetTextRenderMode(object) == FPDF_TEXTRENDERMODE_INVISIBLE,
                    matrix: full, color: Self.color(of: object)))
                texts[texts.count - 1].replacement = ReplacedText.mark(of: object).map { UInt(bitPattern: $0) }
                let deep = [(bounds.minX, bounds.minY), (bounds.maxX, bounds.minY), (bounds.minX, bounds.maxY), (bounds.maxX, bounds.maxY)].map { $0.0 * sine - $0.1 * cosine }
                texts[texts.count - 1].ink = (deep.min() ?? 0)...(deep.max() ?? 0)
                if let own = letters.objects[object], own.visible.count == 1, Script.isEastAsian(own.visible[0].scalar) { texts[texts.count - 1].hangs = own.hangs }
                texts[texts.count - 1].slant = textPage.flatMap { page in SlantedRun.joined(letters.objects[object]?.visible.compactMap { letters.slantedLetter($0.index, in: page) } ?? []) }
                if let own = letters.objects[object], own.isVertical, let first = own.visible.first(where: { letters.cells[$0.index] != nil }), let last = own.visible.last(where: { letters.cells[$0.index] != nil }),
                   let cell = letters.cells[first.index], let end = letters.cells[last.index] {
                    let size = texts[texts.count - 1].size, middle = CGPoint(x: cell.box.midX, y: cell.box.midY), final = CGPoint(x: end.box.midX, y: end.box.midY)
                    if own.isTurned { texts[texts.count - 1].angle += .pi / 2 }
                    texts[texts.count - 1].standUp(top: CGPoint(x: middle.x - cell.down.dx * size / 2, y: middle.y - cell.down.dy * size / 2),
                                                   height: hypot(final.x - middle.x, final.y - middle.y) + size)
                    texts[texts.count - 1].pitch = own.pitch
                }
            case FPDF_PAGEOBJ_IMAGE where !isGrouped:
                images.append(toView(Self.clipped(box(object), object)))
                imageOrders.append(i)
            case FPDF_PAGEOBJ_FORM where !isGrouped: groups.append(toView(Self.clipped(box(object), object)))
            default: break
            }
        }
        // Si no lo dice ninguno, puede ser un símbolo que PDFium no sabe leer.
        let read = Set(texts.lazy.filter { !$0.text.isEmpty }.compactMap(\.replacement))
        for k in texts.indices where texts[k].replacement.map(read.contains) == false { texts[k].replacement = nil }
        TextFragment.completeColumns(&texts)
        return (texts, images, groups, imageOrders)
    }

    private static func color(of object: FPDF_PAGEOBJECT) -> [Int] {
        var (r, g, b, a): (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        return FPDFPageObj_GetFillColor(object, &r, &g, &b, &a) != 0 ? [Int(r), Int(g), Int(b)] : [0, 0, 0]
    }

    private static func traits(of object: FPDF_PAGEOBJECT) -> FontTraits {
        guard let font = FPDFTextObj_GetFont(object) else { return FontTraits() }
        var name = [CChar](repeating: 0, count: 128)
        _ = FPDFFont_GetBaseFontName(font, &name, name.count)
        return FontTraits(name: String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self),
                          flags: Int(FPDFFont_GetFlags(font)), weight: Int(FPDFFont_GetWeight(font)))
    }

    /// Parte visible: muchos programas recortan la imagen con un trazado.
    private static func clipped(_ box: CGRect, _ object: FPDF_PAGEOBJECT) -> CGRect {
        guard let clip = FPDFPageObj_GetClipPath(object) else { return box }
        var result = box
        for path in 0..<max(0, FPDFClipPath_CountPaths(clip)) {
            var points: [CGPoint] = []
            for i in 0..<max(0, FPDFClipPath_CountPathSegments(clip, path)) {
                var x: Float = 0, y: Float = 0
                guard let segment = FPDFClipPath_GetPathSegment(clip, path, i), FPDFPathSegment_GetPoint(segment, &x, &y) != 0 else { continue }
                points.append(CGPoint(x: CGFloat(x), y: CGFloat(y)))
            }
            guard let first = points.first else { continue }
            let area = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            result = result.intersection(area)
        }
        return result.isNull ? .zero : result
    }

    /// Textos invisibles que acompañan a una imagen. Si la imagen se añadió después sobre otra mucho mayor, como una firma
    /// sobre un escaneado, el texto describe la de debajo y no es suyo.
    private nonisolated func hiddenTexts(over element: PageElement, page: Int) async throws -> [Int32] {
        let seen = try await scan(page: page)
        guard let index = element.objects.first, seen.images.indices.contains(index) else { return [] }
        let order = seen.imageOrders[index], area = element.bounds.width * element.bounds.height
        // Una copia de otra imagen, puesta después y en otro sitio: el texto es de la primera.
        func isCopy(of other: CGRect) -> Bool {
            let own = seen.images[index]
            return abs(own.width - other.width) < 0.5 && abs(own.height - other.height) < 0.5 && hypot(own.minX - other.minX, own.minY - other.minY) > 1
        }
        return seen.texts.filter { text in
            text.isHidden(over: element.bounds) && !(text.order < order && seen.images.indices.contains { i in
                seen.imageOrders[i] < order && (seen.images[i].width * seen.images[i].height > 4 * area || isCopy(of: seen.images[i])) && text.isHidden(over: seen.images[i])
            })
        }.map { Int32($0.index) }
    }

    /// Borra el texto invisible de una imagen, que describe lo que se veía en ella.
    nonisolated func deletingHiddenTexts(over element: PageElement, page: Int) async throws -> PDFEngine {
        let texts = try await hiddenTexts(over: element, page: page)
        if texts.isEmpty { return self }
        let before = try await elements(page: page)
        return try await deleting(texts: texts, images: [], before: before, page: page)
    }

    /// Saca a la página lo que hay en un grupo, para poder editarlo. La página se ve igual.
    public nonisolated func ungrouping(_ element: PageElement, page: Int) async throws -> PDFEngine {
        let before = try await elements(page: page), seen = try await scan(page: page)
        guard element.kind == .group, let index = element.objects.first, before.items.contains(element) else { throw PDFError.edit("El elemento ya no está en la página.") }
        let work = Task.detached(priority: .userInitiated) { [self] in
            var special: Int32 = 0
            let data = Result { try output { bytes, size, password, out, outSize, error, capacity in
                let status = cq_ungroup(bytes, size, password, Int32(page), Int32(index), Int32(before.textCount), Int32(before.imageCount), Int32(seen.groups.count),
                                        out, outSize, error, capacity)
                if status > 1 { special = status }
                return status
            } }
            switch special {
            case 2: throw PDFError.cannotUngroup
            case 3: throw PDFError.onlyDrawings
            default: return try data.get()
            }
        }
        let result = try await PDFEngine(data: work.value, password: password)
        let after = try await result.elements(page: page)
        // Una página que se podía editar no puede dejar de poderse, ni verse distinta.
        guard result.pageSizes == pageSizes, after.isEditable, after.textCount + after.imageCount > before.textCount + before.imageCount,
              try await looksSame(as: result, page: page) else { throw PDFError.cannotUngroup }
        return result
    }

    /// La línea donde está un resultado de la búsqueda, lista para cambiarla. Nil si no se ve o es de una imagen.
    /// `known`: un grupo abierto antes, que se aprovecha si es el mismo.
    public nonisolated func openingText(of match: PageText.Match, page: Int, known: OpenedGroup? = nil) async throws -> OpenedPart? {
        guard let place = try await locate(match, page: page) else { return nil }
        let found = try await elements(page: page)
        var group: OpenedGroup?
        if let index = place.group {
            guard let element = found.items.first(where: { $0.kind == .group && $0.objects == [index] }) else { throw PDFError.cannotUngroup }
            group = try await opening(element, page: page, known: known)
        }
        let lines = (group?.elements ?? found).items.filter { item in
            if case .text = item.kind { item.bounds.insetBy(dx: -1.5, dy: -1.5).contains(place.point) } else { false }
        }.sorted { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        // Dos textos pueden estar uno encima de otro.
        let exact = lines.first { line in
            if case .text(let own) = line.kind { !PageText(own.unicodeScalars.map { ($0, 0) }).matches(of: place.text).isEmpty } else { false }
        }
        guard let line = exact ?? lines.first else { return nil }
        if let original = group?.original(of: line) { return OpenedPart(element: original, group: nil) }
        return OpenedPart(element: line, group: group)
    }

    /// El texto o la imagen que se ve en un punto de un grupo. Nil si ahí no hay nada que se pueda editar.
    public nonisolated func openingPart(at point: CGPoint, in group: PageElement, page: Int, known: OpenedGroup? = nil) async throws -> OpenedPart? {
        // Desagrupar tarda: antes se mira si hay algo que cambiar.
        guard group.kind == .group, try await hasPart(at: point, page: page) else { return nil }
        let opened = try await opening(group, page: page, known: known)
        return opened.part(at: point).map { OpenedPart(element: $0, group: opened) }
    }

    /// La primera parte de un grupo, para recorrerlo sin ver la página.
    public nonisolated func openingFirstPart(in group: PageElement, page: Int, known: OpenedGroup? = nil) async throws -> OpenedPart {
        let opened = try await opening(group, page: page, known: known)
        guard let part = opened.firstPart else { throw PDFError.onlyDrawings }
        return OpenedPart(element: part, group: opened)
    }

    private nonisolated func opening(_ group: PageElement, page: Int, known: OpenedGroup?) async throws -> OpenedGroup {
        if let known, known.original === self, known.page == page, known.group == group { return known }
        let engine = try await ungrouping(group, page: page)
        return OpenedGroup(group, page: page, original: self, before: try await elements(page: page), engine: engine, elements: try await engine.elements(page: page))
    }

    /// Si dentro de algún grupo de la página hay un texto visible o una imagen en ese punto.
    private func hasPart(at point: CGPoint, page index: Int) throws -> Bool {
        let texts = try scan(page: index, openingGroups: true).texts.filter { !$0.isInvisible }
        if LineGrouping.lines(texts).contains(where: { $0.dropFirst().reduce($0[0].bounds) { $0.union($1.bounds) }.insetBy(dx: -1.5, dy: -1.5).contains(point) }) { return true }
        guard let page = FPDF_LoadPage(document, Int32(index)) else { throw PDFError.page(index) }
        defer { FPDF_ClosePage(page) }
        return PageLetters.drawn(on: page).contains { object, place, isGrouped in
            var (l, b, r, t): (Float, Float, Float, Float) = (0, 0, 0, 0)
            guard isGrouped, FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_IMAGE, FPDFPageObj_GetBounds(object, &l, &b, &r, &t) != 0 else { return false }
            let box = CGRect(x: CGFloat(l), y: CGFloat(b), width: CGFloat(r - l), height: CGFloat(t - b)).applying(place)
            return toView(box, page: page, index: index).insetBy(dx: -1.5, dy: -1.5).contains(point)
        }
    }

    /// Letras de una línea de un grupo abierto, con los números de este documento. Nil si no son las mismas.
    public func span(of element: PageElement, in group: OpenedGroup) async throws -> TextSpan? {
        guard let span = try await group.engine.span(of: element, page: group.page) else { return nil }
        // Al abrir un grupo las letras conservan su orden; si alguna cambia de sitio, no se puede saber cuáles son.
        guard let own = try? boxes(of: span.ranges, page: group.page).flatMap({ $0 }), own.count == span.boxes.count,
              zip(own, span.boxes).allSatisfy({ abs($0.midX - $1.midX) < 0.5 && abs($0.midY - $1.midY) < 0.5 }) else { return nil }
        return span
    }

    /// Dónde se ve el principio de un resultado, sus letras y, si está en un grupo de la página, en cuál.
    private func locate(_ match: PageText.Match, page index: Int) throws -> (point: CGPoint, text: String, group: Int?)? {
        try withText(page: index) { page, text in
            let letters = try self.letters(page, text, index: index)
            guard match.upperBound <= letters.order?.count ?? Int(max(0, FPDFText_CountChars(text))), let box = letters.boxes(of: match, in: text).first?.box else { return nil }
            let own = match.map(letters.source).filter { $0 >= 0 && FPDFText_IsGenerated(text, $0) == 0 }
            guard let object = own.lazy.compactMap({ FPDFText_GetTextObject(text, $0) }).first else { return nil }
            // Lo de dentro de un grupo sale detrás de él.
            var groups = 0, found: Int?
            for one in PageLetters.drawn(on: page) {
                if !one.isGrouped, FPDFPageObj_GetType(one.object) == FPDF_PAGEOBJ_FORM { groups += 1 }
                if one.object == object { found = one.isGrouped ? groups - 1 : nil; break }
            }
            let shown = toView(box, page: page, index: index), scalars = own.compactMap { Unicode.Scalar(letters.fixed[$0] ?? FPDFText_GetUnicode(text, $0)) }
            return (CGPoint(x: shown.midX, y: shown.midY), String(String.UnicodeScalarView(scalars)), found)
        }
    }

    /// Compara el dibujo de una página. Los bordes de las letras pueden variar un poco: un grupo se dibuja aparte.
    private nonisolated func looksSame(as other: PDFEngine, page: Int) async throws -> Bool {
        let size = pageSizes[page], scale = min(2, 2000 / max(size.width, size.height, 1))
        let a = try await render(page: page, scale: scale).image, b = try await other.render(page: page, scale: scale).image
        return await Task.detached(priority: .userInitiated) { Self.differs(a, b) <= 0.0002 }.value
    }

    /// Parte de la imagen que cambia de verdad: píxeles que no se parecen a los de alrededor en la otra.
    nonisolated static func differs(_ a: CGImage, _ b: CGImage) -> Double {
        guard a.width == b.width, a.height == b.height, a.bytesPerRow == b.bytesPerRow, let da = a.dataProvider?.data as Data?, let db = b.dataProvider?.data as Data? else { return 1 }
        let row = a.bytesPerRow, width = a.width, height = a.height
        return da.withUnsafeBytes { pa in db.withUnsafeBytes { pb in
            // Un borde suavizado puede caer en otro punto: vale cualquier tono entre los de alrededor.
            func near(_ p: UnsafeRawBufferPointer, _ i: Int, _ q: UnsafeRawBufferPointer, _ x: Int, _ y: Int) -> Bool {
                for channel in 0..<3 {
                    var least = 255, most = 0
                    for v in max(0, y - 1)...min(height - 1, y + 1) { for u in max(0, x - 1)...min(width - 1, x + 1) {
                        let value = Int(q[v * row + u * 4 + channel])
                        least = min(least, value)
                        most = max(most, value)
                    } }
                    let own = Int(p[i + channel])
                    if own < least - 32 || own > most + 32 { return false }
                }
                return true
            }
            var count = 0
            for y in 0..<height where !pa[y * row ..< y * row + width * 4].elementsEqual(pb[y * row ..< y * row + width * 4]) {
                for x in 0..<width {
                    let i = y * row + x * 4
                    if (0..<3).contains(where: { abs(Int(pa[i + $0]) - Int(pb[i + $0])) > 32 }), !near(pa, i, pb, x, y) || !near(pb, i, pa, x, y) { count += 1 }
                }
            }
            return Double(count) / Double(max(1, width * height))
        } }
    }

    /// Documento nuevo sin ese elemento, ya comprobado.
    public nonisolated func deleting(_ element: PageElement, page: Int) async throws -> PDFEngine {
        let before = try await elements(page: page)
        guard element.isEditable, before.items.contains(element) else { throw PDFError.edit("El elemento ya no está en la página.") }
        var texts: [Int32] = [], images: [Int32] = []
        switch element.kind {
        case .text: texts = element.objects.map(Int32.init)
        case .image:
            images = element.objects.map(Int32.init)
            texts = try await hiddenTexts(over: element, page: page)
        case .annotation: return try await deletingAnnotation(element, page: page)
        case .group: throw PDFError.edit("El contenido agrupado no se puede editar.")
        }
        return try await deleting(texts: texts, images: images, before: before, page: page)
    }

    private nonisolated func deleting(texts: [Int32], images: [Int32], before: PageElements, page: Int) async throws -> PDFEngine {
        let data = try await Task.detached(priority: .userInitiated) { [self] in
            try output { bytes, size, password, out, outSize, error, capacity in
                cq_delete(bytes, size, password, Int32(page), texts, texts.count, images, images.count,
                          Int32(before.textCount), Int32(before.imageCount), out, outSize, error, capacity)
            }
        }.value
        let result = try await PDFEngine(data: data, password: password)
        let after = try await result.scan(page: page)
        guard result.pageSizes == pageSizes, after.texts.count == before.textCount - texts.count,
              after.images.count == before.imageCount - images.count
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return result
    }
}
