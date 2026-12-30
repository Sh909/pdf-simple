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
                .navigationTitle(title)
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
        .sheet(isPresented: $model.isChoosingStamp) { StampSheet(model: model) }
        .sheet(item: $model.photoRequest) { PhotoSheet(model: model, request: $0) }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isPDF) else {
                let photos = urls.filter(\.isPhoto)
                guard model.document == nil, !photos.isEmpty else { return false }
                Task { await model.confirmAndAskAboutPhotos(EditorModel.photos(from: photos), folder: .documentsDirectory) }
                return true
            }
            Task { await model.confirmAndOpen(url) }
            return true
        }
        .onChange(of: noticeText) { _, text in
            // VoiceOver lee los avisos que aparecen sobre la página.
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
        .onChange(of: model.document == nil) { if model.document == nil { showsPages = false } }
    }

    /// En un iPhone no cabe la extensión, y ya se sabe que es un PDF.
    private var title: String { (isWide ? model.document?.name : model.document?.url.deletingPathExtension().lastPathComponent) ?? "" }

    private var isWide: Bool { sizeClass == .regular }

    @ViewBuilder private var content: some View {
        if let document = model.document, model.pages.indices.contains(model.currentPage) {
            HStack(spacing: 0) {
                if isWide, showsSidebar {
                    sidebar(document).frame(width: 170)
                    Divider()
                }
                Group {
                    if model.isReading {
                        ReaderCanvas(model: model, document: document, pages: Array(model.pages[model.spread]), position: model.spread.lowerBound,
                                     isRightToLeft: model.isRightToLeft, zoom: model.zoom,
                                     matches: Dictionary(uniqueKeysWithValues: model.pages[model.spread].map { ($0, model.search.matches(on: $0)) }), currentMatch: model.search.currentResult)
                    } else {
                        PageCanvas(model: model, document: document, page: model.pages[model.currentPage],
                                   label: L("Página \(model.currentPage + 1) de \(model.pageCount)"), zoom: model.zoom, selection: model.selection,
                                   tool: model.tool, mark: model.mark, markColor: model.markColor, redactionMode: model.redactionMode, drawingStyle: model.drawingStyle,
                                   drafts: model.drafts.filter { $0.page == model.pages[model.currentPage] }.map(\.drawing), newTextStyle: model.newTextStyle,
                                   matches: model.search.matches(on: model.pages[model.currentPage]), currentMatch: model.search.currentResult)
                    }
                }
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
                    .safeAreaInset(edge: .top, spacing: 0) { if model.search.isVisible { SearchBar(search: model.search, model: model) } }
            }
        } else if model.isLoading {
            Color.clear
        } else {
            ContentUnavailableView {
                Label(L("Ningún PDF abierto"), systemImage: "doc.richtext")
            } description: {
                Text(L("Ábrelo desde Archivos. El original nunca se modifica: siempre se guarda una copia."))
            } actions: {
                Button(L("Abrir PDF…")) { model.chooseFile() }.buttonStyle(.borderedProminent).controlSize(.large)
                Button(L("Unir varios PDF…")) { model.chooseFilesAndMerge() }
                PhotoPDFMenu(model: model).labelStyle(.titleOnly)
            }
        }
    }

    private func sidebar(_ document: OpenDocument) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(isSelecting ? L("\(model.selectedPages.count) de \(model.pageCount)") : L("Páginas")).font(.headline).monospacedDigit()
                Spacer()
                Button(isSelecting ? L("Hecho") : L("Elegir")) { isSelecting.toggle() }.font(.subheadline).accessibilityLabel(isSelecting ? L("Hecho") : L("Elegir varias páginas"))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            PagesOrOutline(model: model, document: document) { PageGrid(model: model, document: document, pages: model.pages, isSelecting: isSelecting, isSidebar: true) }
        }
        .background(.background)
    }

    /// Al escribir, la barra va arriba: abajo está el teclado.
    private var isFormatBelow: Bool { model.isFormattingNearTop && !model.isEditingText }

    @ViewBuilder private var formatBar: some View {
        if model.tool == .mark { MarkBar(model: model) }
        else if model.tool == .redact { RedactionBar(model: model) }
        else if model.tool == .draw { DrawingBar(model: model) }
        else if let format = model.textFormat {
            ViewThatFits(in: .horizontal) {
                TextStyleBar(model: model, format: format)
                TextStyleBar(model: model, format: format, isCompact: true)
                ScrollView(.horizontal, showsIndicators: false) { TextStyleBar(model: model, format: format, isCompact: true) }
            }
        }
    }

    private var noticeText: String? {
        switch model.tool {
        case .text: L("Toca donde quieras escribir.")
        case .note: L("Toca donde quieras poner la nota.")
        case .mark: model.hint ?? L("Pasa el dedo por el texto. Con dos dedos se desplaza la página.")
        case .redact: model.hint ?? (model.redactionMode == .text ? L("Pasa el dedo por el texto que quieras eliminar. Con dos dedos se desplaza la página.") : L("Dibuja con el dedo un recuadro sobre lo que quieras eliminar. Con dos dedos se desplaza la página."))
        case .draw: model.hint ?? L("Dibuja con el dedo. Con dos dedos se desplaza la página.")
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
                // El aviso de un grupo es largo: con el botón al lado, el texto quedaría en una columna estrecha.
                let isGroup = model.selection?.element.kind == .group
                let layout = isGroup ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Label(text, systemImage: model.selectionNotice == nil ? "info.circle" : "lock").font(.callout)
                    if model.tool == .text || model.tool == .note { Button(L("Cancelar")) { model.cancelTool() }.font(.callout.bold()) }
                    if isGroup { Button(L("Desagrupar")) { Task { await model.ungroupSelection() } }.font(.callout.bold()).disabled(!model.canUngroup) }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .floatingBar(RoundedRectangle(cornerRadius: 18)).padding(.bottom, 10)
            }
            ReturnButton(model: model)
            if model.selection == nil, noticeText == nil {
                pageIndicator
            }
        }
    }

    private var pageIndicator: some View {
        // Al leer de derecha a izquierda, la página siguiente está a la izquierda.
        let isReversed = model.isReading && model.isRightToLeft
        return HStack(spacing: 4) {
            turnButton(isReversed ? 1 : -1, "chevron.left")
            Text(model.pageStatus).monospacedDigit().accessibilityLabel(model.spokenPageStatus)
            turnButton(isReversed ? -1 : 1, "chevron.right")
        }
        .font(.callout).labelStyle(.iconOnly).padding(.horizontal, 6)
        .floatingBar(Capsule()).padding(.bottom, 10)
    }

    @ViewBuilder private var editingButtons: some View {
        Button(L("Deshacer"), systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
        Button(L("Rehacer"), systemImage: "arrow.uturn.forward") { model.redo() }.disabled(!model.canRedo)
        Spacer()
        if !isWide {
            Button(L("Leer"), systemImage: "book") { Task { await model.setReading(true) } }
            Spacer()
        }
        Button(L("Añadir texto"), systemImage: "character.textbox") { Task { await model.startPlacingText() } }.disabled(!model.canAdd)
        Menu(L("Añadir imagen"), systemImage: "photo.badge.plus") { ImageSources { source in await model.chooseImageAndAdd(from: source) } }.disabled(!model.canAdd)
        Menu(L("Anotar y firmar"), systemImage: "highlighter") { AnnotationCommands(model: model) }
    }

    private func turnButton(_ step: Int, _ image: String) -> some View {
        Button(step > 0 ? L("Página siguiente") : L("Página anterior"), systemImage: image) { model.turnPage(step) }.disabled(step > 0 ? !model.canGoForward : !model.canGoBack).padding(8)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.document != nil {
            ToolbarItem(placement: .topBarLeading) {
                Button(L("Páginas"), systemImage: isWide ? "sidebar.left" : "square.grid.2x2") {
                    if isWide { showsSidebar.toggle() } else { Task { await model.finishTextEditing(); showsPages = true } }
                }
            }
            // En un iPhone va abajo: arriba no quedaría sitio para el título.
            if !model.isReading, isWide {
                ToolbarItem(placement: .topBarLeading) { Button(L("Leer"), systemImage: "book") { Task { await model.setReading(true) } } }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(L("Buscar"), systemImage: "magnifyingglass") { Task { await model.startSearch() } }
                Button(L("Guardar copia"), systemImage: "square.and.arrow.down") { Task { await model.chooseFolderAndSave() } }
                    .disabled(model.isSaving || model.isEditing)
                Menu(L("Más"), systemImage: "ellipsis.circle") { moreMenu }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                if model.isReading {
                    Button(L("Editar"), systemImage: "pencil") { Task { await model.setReading(false) } }
                    Spacer()
                    Menu(L("Opciones de lectura"), systemImage: "book.pages") { ReadingOptions(model: model) }
                } else { editingButtons }
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                LanguageMenu()
                Button(L("Acerca de"), systemImage: "info.circle") { showsAbout = true }
            }
        }
    }

    @ViewBuilder private var moreMenu: some View {
        Section {
            Button(L("Compartir copia…"), systemImage: "square.and.arrow.up") { Task { await model.shareCopy() } }.disabled(model.isSaving || model.isEditing)
            Button(L("Imprimir…"), systemImage: "printer") { Task { await model.printPages() } }.disabled(!model.canPrint)
            Button(L("Reducir o proteger la copia…"), systemImage: "lock.doc") { Task { await model.chooseCopyOptions() } }.disabled(model.isSaving || model.isEditing)
            Button(L("Dividir en varios PDF…"), systemImage: "square.split.2x1") { model.isChoosingSplit = true }.disabled(!model.canSplit)
        }
        Section {
            Menu(L("Página"), systemImage: "doc") { PageCommands(model: model, position: model.currentPage, isCurrentPage: true) }
            Button(L("Ajustar a la pantalla"), systemImage: "arrow.up.left.and.down.right.magnifyingglass") { model.zoom = .fit }
        }
        Section {
            Button(L("Abrir otro PDF…"), systemImage: "folder") { model.chooseFile() }
            Button(L("Unir varios PDF…"), systemImage: "doc.on.doc") { model.chooseFilesAndMerge() }
            PhotoPDFMenu(model: model)
            Button(L("Cerrar"), systemImage: "xmark") { Task { await model.confirmAndClose() } }
            LanguageMenu()
            Button(L("Acerca de PDF Simple"), systemImage: "info.circle") { showsAbout = true }
        }
    }
}

/// De dónde sale la imagen.
struct ImageSources: View {
    let choose: @MainActor (EditorModel.ImageSource) async -> Void

    var body: some View {
        Button(L("Fotos"), systemImage: "photo.on.rectangle") { Task { await choose(.photos) } }
        Button(L("Archivos"), systemImage: "folder") { Task { await choose(.files) } }
    }
}

struct PhotoPDFMenu: View {
    let model: EditorModel

    var body: some View {
        Menu(L("Crear PDF con fotos"), systemImage: "photo.stack") { ImageSources { source in await model.choosePhotosAndCreate(from: source) } }
    }
}

/// Qué se puede hacer con el texto o la imagen seleccionados.
struct SelectionBar: View {
    let model: EditorModel
    let element: PageElement

    var body: some View {
        // Con cuatro botones, en un iPhone pueden no caber los nombres.
        ViewThatFits(in: .horizontal) {
            buttons.labelStyle(.titleAndIcon)
            buttons.labelStyle(.iconOnly).imageScale(.large)
        }
        .disabled(model.isEditing)
        .font(.callout).lineLimit(1)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .floatingBar(Capsule())
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Selección"))
    }

    private var buttons: some View {
        HStack(spacing: 18) {
            if case .text(let text) = element.kind {
                Button(L("Editar"), systemImage: "pencil") { (model.pageArea as? PageScrollView)?.editSelection() }
                Button(L("Copiar"), systemImage: "doc.on.doc") { Platform.copy(text) }
            } else {
                Menu(L("Reemplazar"), systemImage: "photo.badge.arrow.down") { ImageSources { source in await model.chooseImageAndReplace(from: source) } }
            }
            Button(L("Duplicar"), systemImage: "plus.square.on.square") { Task { await model.duplicateSelection() } }
            Button(L("Borrar"), systemImage: "trash", role: .destructive) { Task { await model.deleteSelection() } }
        }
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
                Button(L("Aceptar")) {}
            } message: { Text(model.errorMessage ?? "") }
            .alert(model.openNotice?.title ?? "", isPresented: isPresent($model.openNotice), presenting: model.openNotice) { _ in
                Button(L("Entendido")) {}
            } message: { Text($0.message) }
            .asksBeforeOpeningLinks(model, isActive: isActive)
            .alert(model.savedTitle, isPresented: isPresent($model.savedCopy), presenting: model.savedCopy) { _ in
                Button(L("Aceptar")) {}
            } message: { url in
                Text(L("Se ha guardado «\(url.lastPathComponent)» en «\(EditorModel.shownName(of: url.deletingLastPathComponent()))».") + " " + (model.savedNote.map { $0 + " " } ?? "") + model.untouchedNote)
            }
            .alert(L("PDF protegido"), isPresented: isPresent($model.passwordRequest), presenting: model.passwordRequest) { request in
                SecureField(L("Contraseña"), text: $password)
                Button(L("Abrir")) {
                    let entered = password
                    password = ""
                    Task { await model.submitPassword(entered, for: request) }
                }
                Button(L("Cancelar"), role: .cancel) { password = ""; model.cancelPassword(request) }
            } message: { request in
                Text(request.wasWrong
                     ? L("La contraseña no es correcta. Vuelve a escribir la de «\(request.url.lastPathComponent)».")
                     : L("Escribe la contraseña de «\(request.url.lastPathComponent)»."))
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
                if reading.total == 0 { ProgressView(L("Buscando páginas escaneadas…")) } else {
                    ProgressView(L("Leídas \(reading.done) de \(reading.total) páginas"), value: Double(reading.done), total: Double(reading.total))
                }
                if reading.total > 0, reading.done == 0 {
                    Text(L("La primera vez puede tardar un minuto en empezar.")).font(.callout).foregroundStyle(.secondary)
                }
            }
        } else if let split = model.splitProgress {
            panel(cancel: model.cancelSplit) { ProgressView(L("\(split.done) de \(split.total) archivos"), value: Double(split.done), total: Double(split.total)) }
        } else if let photos = model.photoProgress {
            panel(cancel: model.cancelPhotos) { ProgressView(L("\(photos.done) de \(photos.total) fotos"), value: Double(photos.done), total: Double(photos.total)) }
        } else if model.isLoading || model.isSaving || model.isOpeningPart || (model.isAddingFiles && model.passwordRequest == nil) {
            ProgressView().controlSize(.large)
        }
    }

    private func panel(cancel: @escaping () -> Void, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 12) {
            content().frame(width: 220)
            Button(L("Cancelar"), role: .cancel, action: cancel)
        }
        .padding(20).floatingBar(RoundedRectangle(cornerRadius: 12))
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
                        Text(L("PDF Simple")).font(.title2.bold())
                        Text(L("Versión \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L("de desarrollo"))")).foregroundStyle(.secondary)
                        Text(Platform.privacy)
                    }
                    PrivacyLink()
                }
                Section(L("Licencias")) {
                    ForEach(licenses) { license in
                        NavigationLink(license.name) {
                            ScrollView { Text(license.text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                                .navigationTitle(license.name).navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
            }
            .navigationTitle(L("Acerca de")).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L("Cerrar"), systemImage: "xmark") { dismiss() } }
        }
    }
}
#endif
