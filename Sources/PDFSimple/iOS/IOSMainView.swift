#if os(iOS)
import PDFEngine
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @Bindable var model: EditorModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ViewState private var showsPages = false
    @ViewState private var showsAbout = false
    @ViewState private var showsSidebar = true
    @ViewState private var isSelecting = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(model.document?.name ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .toolbarRole(.editor)
        }
        .overlay { if !showsPages { ProgressPanel(model: model) } }
        .modifier(ModelAlerts(model: model, isActive: !showsPages))
        .sheet(isPresented: $showsPages) { PagesSheet(model: model) }
        .sheet(isPresented: $showsAbout) { AboutView(licenses: License.all()) }
        .sheet(isPresented: $model.isChoosingSplit) { SplitSheet(model: model, pageCount: model.pageCount) }
        .sheet(isPresented: $model.isChoosingCopy) { if let document = model.document { CopySheet(model: model, engine: document.engine) } }
        .sheet(item: $model.noteRequest) { NoteSheet(model: model, request: $0) }
        .sheet(isPresented: $model.isCreatingSignature) { SignatureSheet(model: model) }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isPDF) else { return false }
            Task { await model.confirmAndOpen(url) }
            return true
        }
        .onChange(of: noticeText) { _, text in
            // VoiceOver lee los avisos que aparecen sobre la página.
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
        .onChange(of: model.document == nil) { if model.document == nil { showsPages = false } }
    }

    private var isWide: Bool { sizeClass == .regular }

    @ViewBuilder private var content: some View {
        if let document = model.document, model.pages.indices.contains(model.currentPage) {
            HStack(spacing: 0) {
                if isWide, showsSidebar {
                    sidebar(document).frame(width: 170)
                    Divider()
                }
                PageCanvas(model: model, document: document, page: model.pages[model.currentPage],
                           label: "Página \(model.currentPage + 1) de \(model.pageCount)", zoom: model.zoom, selection: model.selection,
                           tool: model.tool, mark: model.mark, markColor: model.markColor, newTextStyle: model.newTextStyle,
                           matches: model.search.matches(on: model.pages[model.currentPage]), currentMatch: model.search.currentResult)
                    // El lienzo se aparta él mismo del teclado.
                    .ignoresSafeArea(.keyboard)
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 0) {
                            if isFormatBelow { formatBar }
                            bottomBars
                        }
                        .padding(.horizontal, 8)
                    }
                    .overlay(alignment: .top) { if !isFormatBelow { formatBar.padding(.horizontal, 8) } }
                    .safeAreaInset(edge: .top, spacing: 0) { if model.search.isVisible { SearchBar(search: model.search) } }
            }
        } else if model.isLoading {
            Color.clear
        } else {
            ContentUnavailableView {
                Label("Ningún PDF abierto", systemImage: "doc.richtext")
            } description: {
                Text("Ábrelo desde Archivos. El original nunca se modifica: siempre se guarda una copia.")
            } actions: {
                Button("Abrir PDF…") { model.chooseFile() }.buttonStyle(.borderedProminent)
                Button("Unir varios PDF…") { model.chooseFilesAndMerge() }
            }
        }
    }

    private func sidebar(_ document: OpenDocument) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(isSelecting ? "\(model.selectedPages.count) de \(model.pageCount)" : "Páginas").font(.headline).monospacedDigit()
                Spacer()
                Button(isSelecting ? "Hecho" : "Elegir") { isSelecting.toggle() }.font(.subheadline).accessibilityLabel(isSelecting ? "Hecho" : "Elegir varias páginas")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            PageGrid(model: model, document: document, pages: model.pages, isSelecting: isSelecting, isSidebar: true)
        }
        .background(.background)
    }

    /// Al escribir, la barra va arriba: abajo está el teclado.
    private var isFormatBelow: Bool { model.isFormattingNearTop && !model.isEditingText }

    @ViewBuilder private var formatBar: some View {
        if model.tool == .mark { MarkBar(model: model) }
        else if let format = model.textFormat {
            ViewThatFits(in: .horizontal) {
                TextStyleBar(model: model, format: format)
                ScrollView(.horizontal, showsIndicators: false) { TextStyleBar(model: model, format: format) }
            }
        }
    }

    private var noticeText: String? {
        switch model.tool {
        case .text: "Toca donde quieras escribir."
        case .note: "Toca donde quieras poner la nota."
        case .mark: model.hint ?? "Pasa el dedo por el texto. Con dos dedos se desplaza la página."
        case .none: model.selectionNotice ?? model.hint
        }
    }

    @ViewBuilder private var bottomBars: some View {
        if !model.isEditingText {
            if let element = model.selection?.element {
                if case .annotation(let annotation) = element.kind { AnnotationBar(model: model, annotation: annotation) }
                else if element.isEditable { SelectionBar(model: model, element: element) }
            }
            if let text = noticeText {
                HStack(spacing: 12) {
                    Label(text, systemImage: model.selectionNotice == nil ? "info.circle" : "lock").font(.callout)
                    if model.tool == .text || model.tool == .note { Button("Cancelar") { model.cancelTool() }.font(.callout.bold()) }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)).padding(.bottom, 10)
            }
            if model.selection == nil, noticeText == nil {
                pageIndicator
            }
        }
    }

    private var pageIndicator: some View {
        HStack(spacing: 4) {
            Button("Página anterior", systemImage: "chevron.left") { model.goToPage(model.currentPage - 1) }.disabled(!model.canGoBack).padding(8)
            Text("\(model.currentPage + 1) de \(model.pageCount)").monospacedDigit().accessibilityLabel("Página \(model.currentPage + 1) de \(model.pageCount)")
            Button("Página siguiente", systemImage: "chevron.right") { model.goToPage(model.currentPage + 1) }.disabled(!model.canGoForward).padding(8)
        }
        .font(.callout).labelStyle(.iconOnly).padding(.horizontal, 6)
        .background(.regularMaterial, in: Capsule()).padding(.bottom, 10)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.document != nil {
            ToolbarItem(placement: .topBarLeading) {
                Button("Páginas", systemImage: isWide ? "sidebar.left" : "square.grid.2x2") {
                    if isWide { showsSidebar.toggle() } else { Task { await model.finishTextEditing(); showsPages = true } }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Buscar", systemImage: "magnifyingglass") { Task { await model.startSearch() } }
                Button("Guardar copia", systemImage: "square.and.arrow.down") { Task { await model.chooseFolderAndSave() } }
                    .disabled(model.isSaving || model.isEditing)
                Menu("Más", systemImage: "ellipsis.circle") { moreMenu }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Deshacer", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
                Button("Rehacer", systemImage: "arrow.uturn.forward") { model.redo() }.disabled(!model.canRedo)
                Spacer()
                Button("Añadir texto", systemImage: "character.textbox") { Task { await model.startPlacingText() } }.disabled(!model.canAdd)
                Menu("Añadir imagen", systemImage: "photo.badge.plus") { ImageSources { source in await model.chooseImageAndAdd(from: source) } }.disabled(!model.canAdd)
                Menu("Anotar y firmar", systemImage: "highlighter") { AnnotationCommands(model: model) }
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) { Button("Acerca de", systemImage: "info.circle") { showsAbout = true } }
        }
    }

    @ViewBuilder private var moreMenu: some View {
        Section {
            Button("Compartir copia…", systemImage: "square.and.arrow.up") { Task { await model.shareCopy() } }.disabled(model.isSaving || model.isEditing)
            Button("Reducir o proteger la copia…", systemImage: "lock.doc") { Task { await model.chooseCopyOptions() } }.disabled(model.isSaving || model.isEditing)
            Button("Dividir en varios PDF…", systemImage: "square.split.2x1") { model.isChoosingSplit = true }.disabled(!model.canSplit)
        }
        Section {
            Menu("Página", systemImage: "doc") { PageCommands(model: model, position: model.currentPage, isCurrentPage: true) }
            Button("Ajustar a la pantalla", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { model.zoom = .fit }
        }
        Section {
            Button("Abrir otro PDF…", systemImage: "folder") { model.chooseFile() }
            Button("Unir varios PDF…", systemImage: "doc.on.doc") { model.chooseFilesAndMerge() }
            Button("Cerrar", systemImage: "xmark") { Task { await model.confirmAndClose() } }
            Button("Acerca de PDF Simple", systemImage: "info.circle") { showsAbout = true }
        }
    }
}

/// De dónde sale la imagen.
struct ImageSources: View {
    let choose: @MainActor (EditorModel.ImageSource) async -> Void

    var body: some View {
        Button("Fotos", systemImage: "photo.on.rectangle") { Task { await choose(.photos) } }
        Button("Archivos", systemImage: "folder") { Task { await choose(.files) } }
    }
}

/// Qué se puede hacer con el texto o la imagen seleccionados.
struct SelectionBar: View {
    let model: EditorModel
    let element: PageElement

    var body: some View {
        HStack(spacing: 18) {
            if case .text(let text) = element.kind {
                Button("Editar", systemImage: "pencil") { (model.pageArea as? PageScrollView)?.editSelection() }
                Button("Copiar", systemImage: "doc.on.doc") { Platform.copy(text) }
            } else {
                Menu("Reemplazar", systemImage: "photo.badge.arrow.down") { ImageSources { source in await model.chooseImageAndReplace(from: source) } }
            }
            Button("Borrar", systemImage: "trash", role: .destructive) { Task { await model.deleteSelection() } }
        }
        .disabled(model.isEditing)
        .labelStyle(.titleAndIcon).font(.callout).lineLimit(1)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selección")
    }
}

/// Avisos del modelo. Los enseña la pantalla que está delante: desde debajo de una hoja no aparecerían.
struct ModelAlerts: ViewModifier {
    @Bindable var model: EditorModel
    var isActive = true
    @ViewState private var password = ""

    func body(content: Content) -> some View {
        content
            .alert(model.errorTitle, isPresented: isPresent($model.errorMessage)) {
                Button("Aceptar") {}
            } message: { Text(model.errorMessage ?? "") }
            .alert(model.openNotice?.title ?? "", isPresented: isPresent($model.openNotice), presenting: model.openNotice) { _ in
                Button("Entendido") {}
            } message: { Text($0.message) }
            .alert("Copia guardada", isPresented: isPresent($model.savedCopy), presenting: model.savedCopy) { _ in
                Button("Aceptar") {}
            } message: { url in
                Text("Se ha guardado «\(url.lastPathComponent)» en «\(EditorModel.shownName(of: url.deletingLastPathComponent()))». \(model.savedNote.map { $0 + " " } ?? "")El original no ha cambiado.")
            }
            .alert("PDF protegido", isPresented: isPresent($model.passwordRequest), presenting: model.passwordRequest) { request in
                SecureField("Contraseña", text: $password)
                Button("Abrir") {
                    let entered = password
                    password = ""
                    Task { await model.submitPassword(entered, for: request) }
                }
                Button("Cancelar", role: .cancel) { password = ""; model.cancelPassword(request) }
            } message: { request in
                Text(request.wasWrong
                     ? "La contraseña no es correcta. Vuelve a escribir la de «\(request.url.lastPathComponent)»."
                     : "Escribe la contraseña de «\(request.url.lastPathComponent)».")
            }
    }

    private func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding { isActive && value.wrappedValue != nil } set: { if !$0, isActive { value.wrappedValue = nil } }
    }
}

/// Lo que se está haciendo cuando tarda.
struct ProgressPanel: View {
    let model: EditorModel

    var body: some View {
        if let reading = model.recognition {
            panel(cancel: model.cancelRecognition) {
                if reading.total == 0 { ProgressView("Buscando páginas escaneadas…") } else {
                    ProgressView("Leídas \(reading.done) de \(reading.total) páginas", value: Double(reading.done), total: Double(reading.total))
                }
                if reading.total > 0, reading.done == 0 {
                    Text("La primera vez puede tardar un minuto en empezar.").font(.callout).foregroundStyle(.secondary)
                }
            }
        } else if let split = model.splitProgress {
            panel(cancel: model.cancelSplit) { ProgressView("\(split.done) de \(split.total) archivos", value: Double(split.done), total: Double(split.total)) }
        } else if model.isLoading || model.isSaving || (model.isAddingFiles && model.passwordRequest == nil) {
            ProgressView().controlSize(.large)
        }
    }

    private func panel(cancel: @escaping () -> Void, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 12) {
            content().frame(width: 220)
            Button("Cancelar", role: .cancel, action: cancel)
        }
        .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct AboutView: View {
    let licenses: [License]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("PDF Simple").font(.title2.bold())
                        Text("Versión \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "de desarrollo")").foregroundStyle(.secondary)
                        Text("Todo se hace en \(Platform.device). El PDF original nunca se modifica.")
                    }
                }
                Section("Licencias") {
                    ForEach(licenses) { license in
                        NavigationLink(license.name) {
                            ScrollView { Text(license.text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                                .navigationTitle(license.name).navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
            }
            .navigationTitle("Acerca de").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cerrar", systemImage: "xmark") { dismiss() } }
        }
    }
}
#endif
