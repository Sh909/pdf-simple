#if os(iOS)
import PDFEngine
import SwiftUI
import UniformTypeIdentifiers

/// Miniaturas: una columna al lado de la página en el iPad, o una cuadrícula en su propia pantalla en el iPhone.
struct PageGrid: View {
    let model: EditorModel
    let document: OpenDocument
    /// Llega junto con `document`: leerla de `model` podría mezclar las páginas de dos PDF distintos.
    let pages: [Int]
    /// Se están eligiendo varias páginas.
    let isSelecting: Bool
    var isSidebar = false
    var onOpen: () -> Void = {}
    /// Página que se está arrastrando, por su posición original.
    @ViewState private var dragged: Int?
    @ViewState private var dropTarget: Int?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: isSidebar ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) {
                    ForEach(Array(pages.enumerated()), id: \.element) { position, page in
                        cell(page, at: position)
                    }
                }
                .padding(8)
            }
            .onChange(of: currentPage, initial: true) { _, page in
                if let page { Task { proxy.scrollTo(page) } }
            }
        }
        .id(document.fileID)
    }

    private var currentPage: Int? { pages.indices.contains(model.currentPage) ? pages[model.currentPage] : nil }

    private func cell(_ page: Int, at position: Int) -> some View {
        let isChosen = isSelecting ? model.selectedPages.contains(page) : page == currentPage
        return Button { tap(page, at: position) } label: {
            Thumbnail(document: document, page: page, number: position + 1)
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").font(.title3)
                            .symbolRenderingMode(.palette).foregroundStyle(isChosen ? .white : .secondary, isChosen ? Color.accentColor : .clear)
                            .padding(6)
                    }
                }
                .background(isChosen ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: isChosen ? 2 : 0) }
                .overlay { if dropTarget == page, dragged != page { RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.3)) } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .contextMenu { PageCommands(model: model, position: position) }
        .accessibilityActions { PageCommands(model: model, position: position) }
        .onDrag {
            dragged = page
            return NSItemProvider(object: L("Página \(position + 1)") as NSString)
        }
        .onDrop(of: [.text], isTargeted: Binding { dropTarget == page } set: { dropTarget = $0 ? page : (dropTarget == page ? nil : dropTarget) }) { _ in
            defer { dragged = nil }
            guard let dragged, dragged != page, let from = pages.firstIndex(of: dragged) else { return false }
            // Ocupa el sitio de la página donde se suelta. Las demás seleccionadas van con ella.
            model.movePages(from: model.targets(at: from), before: from < position ? position + 1 : position)
            return true
        }
    }

    private func tap(_ page: Int, at position: Int) {
        guard isSelecting else {
            Task { await model.finishTextEditing(); model.goToPage(position); onOpen() }
            return
        }
        var chosen = model.selectedPages
        if chosen.contains(page) { chosen.remove(page) } else { chosen.insert(page) }
        model.selectPages(chosen)
    }
}

/// Pantalla de páginas del iPhone.
struct PagesSheet: View {
    let model: EditorModel
    @ViewState private var isSelecting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let document = model.document {
                    PagesOrOutline(model: model, document: document, onOpen: { dismiss() }) {
                        PageGrid(model: model, document: document, pages: model.pages, isSelecting: isSelecting) { dismiss() }
                    }
                }
            }
            .navigationTitle(isSelecting ? L("\(model.selectedPages.count) de \(model.pageCount)") : L("Páginas"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(isSelecting ? L("Hecho") : L("Seleccionar")) { isSelecting.toggle() } }
                ToolbarItem(placement: .topBarTrailing) { Button(L("Cerrar"), systemImage: "xmark") { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) { PageToolbar(model: model) }
            }
        }
        .modifier(ModelAlerts(model: model))
        .overlay { ProgressPanel(model: model) }
    }
}

/// Lo más usado con las páginas elegidas, a la vista.
struct PageToolbar: View {
    let model: EditorModel

    var body: some View {
        Button(L("Deshacer"), systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
        Spacer()
        Button(L("Girar a la derecha"), systemImage: "rotate.right") { Task { await model.rotatePage(at: model.currentPage, clockwise: true) } }.disabled(!model.canRotatePage)
        Spacer()
        Button(L("Borrar"), systemImage: "trash") { model.deleteCurrentPage() }.disabled(!model.canDeletePage)
        Spacer()
        Menu(L("Más"), systemImage: "ellipsis.circle") { PageCommands(model: model, position: model.currentPage, isCurrentPage: true) }
    }
}
#endif
