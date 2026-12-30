import PDFEngine
import SwiftUI

/// Páginas que se ven a la vez al leer, una o dos, con sus enlaces y los resultados de la búsqueda. Aquí no se edita nada.
struct SpreadView: View {
    let model: EditorModel
    let document: OpenDocument
    /// Páginas por su posición en el archivo, en el orden en que se leen.
    let pages: [Int]
    /// Posición de la primera en el documento.
    let position: Int
    let isRightToLeft: Bool
    /// Píxeles por punto.
    let scale: CGFloat
    let matches: [Int: [PageText.Match]]
    let currentMatch: SearchModel.Result?
    /// Recibe dónde está el resultado actual.
    var onMatch: (CGRect) -> Void = { _ in }

    static func size(of pages: [Int], in document: OpenDocument) -> CGSize {
        let sizes = pages.filter(document.pageSizes.indices.contains).map { document.pageSizes[$0] }
        return CGSize(width: sizes.reduce(0) { $0 + $1.width }, height: sizes.map(\.height).max() ?? 0)
    }

    private var ordered: [(page: Int, number: Int)] {
        let all = pages.enumerated().map { (page: $1, number: position + $0 + 1) }
        return isRightToLeft ? all.reversed() : all
    }

    var body: some View {
        let size = Self.size(of: pages, in: document), all = ordered
        HStack(spacing: 0) {
            ForEach(Array(all.enumerated()), id: \.element.page) { index, item in
                let own = document.pageSizes[item.page]
                ReaderPage(model: model, document: document, page: item.page, number: item.number, scale: scale, matches: matches[item.page] ?? [],
                           currentMatch: currentMatch.flatMap { $0.page == item.page ? $0.match : nil }) { box in
                    let before = all.prefix(index).reduce(0) { $0 + document.pageSizes[$1.page].width }
                    onMatch(box.offsetBy(dx: before, dy: (size.height - own.height) / 2))
                }
                .overlay(alignment: .leading) { if index > 0 { Rectangle().fill(.black.opacity(0.15)).frame(width: 0.5) } }
                // VoiceOver las lee en su orden, no de izquierda a derecha.
                .accessibilitySortPriority(-Double(item.number))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(width: size.width, height: size.height)
        .accessibilityElement(children: .contain)
    }
}

private struct ReaderPage: View {
    let model: EditorModel
    let document: OpenDocument
    let page: Int
    let number: Int
    let scale: CGFloat
    let matches: [PageText.Match]
    let currentMatch: PageText.Match?
    let onMatch: (CGRect) -> Void
    @ViewState private var image: CGImage?
    @ViewState private var isBroken = false
    @ViewState private var links: [PageLink] = []
    @ViewState private var boxes: [[TextShape]] = []

    private struct Drawing: Equatable { let version: String, scale: CGFloat }
    private struct Marks: Equatable { let version: String, matches: [PageText.Match], current: PageText.Match? }

    var body: some View {
        let size = document.pageSizes[page], version = document.fileID.uuidString + document.thumbnailKey(page)
        ZStack(alignment: .topLeading) {
            Color.white
            if let shown = image ?? document.cachedThumbnail(page) { Image(decorative: shown, scale: 1).resizable().interpolation(.high) }
            if isBroken { Text(L("No se puede mostrar esta página")).foregroundStyle(.gray).frame(maxWidth: .infinity, maxHeight: .infinity) }
            Canvas { context, _ in
                context.blendMode = .multiply
                for (index, areas) in boxes.enumerated() {
                    let isCurrent = matches.indices.contains(index) && matches[index] == currentMatch
                    for area in areas {
                        context.fill(Path(area.grown(1, 1.5).path), with: .color(isCurrent ? Color(red: 1, green: 0.62, blue: 0.2) : Color(red: 1, green: 0.93, blue: 0.45)))
                    }
                }
            }
            .blendMode(.multiply).allowsHitTesting(false).accessibilityHidden(true)
            ForEach(links) { link in LinkButton(link: link, name: name(of: link)) { model.follow(link.target) } }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Página \(number)"))
        .task(id: Drawing(version: version, scale: scale)) {
            // Agrupa los cambios seguidos de tamaño.
            if image != nil { try? await Task.sleep(for: .milliseconds(80)) }
            guard !Task.isCancelled else { return }
            let drawn = try? await document.engine.render(page: page, scale: scale).image
            guard !Task.isCancelled else { return }
            image = drawn
            isBroken = drawn == nil
        }
        .task(id: version) { links = await document.links(page) }
        .task(id: Marks(version: version, matches: matches, current: currentMatch)) {
            boxes = matches.isEmpty ? [] : (try? await document.engine.shapes(of: matches, page: page)) ?? []
            guard !Task.isCancelled, let currentMatch, let index = matches.firstIndex(of: currentMatch), boxes.indices.contains(index), let first = boxes[index].first else { return }
            onMatch(boxes[index].dropFirst().reduce(first.bounds) { $0.union($1.bounds) })
        }
    }

    private func name(of link: PageLink) -> String {
        switch link.target {
        case .page(let page): model.pages.firstIndex(of: page).map { L("Ir a la página \($0 + 1)") } ?? L("Enlace a una página borrada")
        case .web(let url): url.absoluteString
        }
    }
}

private struct LinkButton: View {
    let link: PageLink
    let name: String
    let open: () -> Void
    @ViewState private var isHovered = false

    var body: some View {
        let frame = link.areas.reduce(CGRect.null) { $0.union($1) }
        // Un enlace en varias líneas solo responde en ellas.
        let shape = Path { path in for area in link.areas { path.addRect(area.offsetBy(dx: -frame.minX, dy: -frame.minY)) } }
        Button(action: open) { shape.fill(Color.accentColor.opacity(isHovered ? 0.2 : 0.08)).contentShape(shape) }
            .buttonStyle(.plain)
            .frame(width: frame.width, height: frame.height)
            .onHover { inside in
                isHovered = inside
                Platform.showsHand(inside)
            }
            .help(name)
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isLink)
            .offset(x: frame.minX, y: frame.minY)
    }
}

/// Páginas en miniatura o, si el PDF lo trae, su índice.
struct PagesOrOutline<Pages: View>: View {
    let model: EditorModel
    let document: OpenDocument
    var onOpen: () -> Void = {}
    @ViewBuilder let pages: Pages
    @ViewState private var items: [OutlineItem] = []
    @ViewState private var showsOutline = false

    var body: some View {
        VStack(spacing: 0) {
            if !items.isEmpty {
                Picker(L("Ver"), selection: $showsOutline) {
                    Text(L("Páginas")).tag(false)
                    Text(L("Índice")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().padding(8)
            }
            if showsOutline, !items.isEmpty { OutlineList(model: model, items: items, onOpen: onOpen) } else { pages }
        }
        .task(id: ObjectIdentifier(document)) { items = await document.outline() }
    }
}

struct OutlineList: View {
    let model: EditorModel
    let items: [OutlineItem]
    var onOpen: () -> Void = {}

    var body: some View {
        List(items, children: \.children) { item in
            let position = position(of: item)
            Button {
                guard let target = item.target else { return }
                Task {
                    await model.finishTextEditing()
                    model.follow(target)
                    if position != nil { onOpen() }
                }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title).lineLimit(3).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if let position { Text(verbatim: "\(position + 1)").foregroundStyle(.secondary).monospacedDigit().accessibilityLabel(L("Página \(position + 1)")) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Lleva a una página borrada, o a nada.
            .disabled(position == nil && !isWeb(item))
        }
    }

    private func position(of item: OutlineItem) -> Int? {
        if case .page(let page) = item.target { model.pages.firstIndex(of: page) } else { nil }
    }
    private func isWeb(_ item: OutlineItem) -> Bool { if case .web = item.target { true } else { false } }
}

/// Cómo se ven las páginas al leer.
struct ReadingOptions: View {
    @Bindable var model: EditorModel
    var hasShortcuts = false

    var body: some View {
        Toggle(L("Dos páginas a la vez"), systemImage: "book.pages", isOn: $model.showsTwoPages)
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("d", modifiers: [.command, .control]) : nil).disabled(!model.isReading)
        Toggle(L("La portada, sola"), systemImage: "book.closed", isOn: $model.showsCoverAlone).disabled(!model.isReading || !model.showsTwoPages)
        Toggle(L("De derecha a izquierda"), systemImage: "arrow.left", isOn: $model.isRightToLeft).disabled(!model.isReading)
    }
}

/// Vuelve al sitio desde el que se siguió un enlace.
struct ReturnButton: View {
    let model: EditorModel

    var body: some View {
        if let position = model.returnPosition {
            Button(L("Volver a la página \(position + 1)"), systemImage: "arrow.uturn.backward") { model.goBackFromLink() }
                .font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
                .buttonStyle(.plain).background(.regularMaterial, in: Capsule()).padding(.bottom, 10)
        }
    }
}

extension View {
    /// Antes de salir de la app se enseña la dirección completa: el texto de un enlace puede decir otra.
    func asksBeforeOpeningLinks(_ model: EditorModel, isActive: Bool = true) -> some View {
        alert(L("¿Abrir este enlace?"), isPresented: Binding { isActive && model.linkToOpen != nil } set: { if !$0, isActive { model.linkToOpen = nil } },
              presenting: model.linkToOpen) { url in
            Button(L("Abrir")) { Platform.open(url) }
            Button(L("Cancelar"), role: .cancel) {}
        } message: { Text(verbatim: $0.absoluteString) }
    }
}
