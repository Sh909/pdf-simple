#if os(macOS)
import PDFEngine
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @Bindable var model: EditorModel
    @ViewState private var password = ""
    @ViewState private var isDropTarget = false

    var body: some View {
        content
            .overlay { progress }
            .sheet(isPresented: $model.isChoosingSplit) { SplitSheet(model: model, pageCount: model.pageCount) }
            .overlay {
                if isDropTarget {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 4).allowsHitTesting(false)
                }
            }
            .sheet(isPresented: $model.isChoosingCopy) { if let document = model.document { CopySheet(model: model, engine: document.engine) } }
            .sheet(item: $model.noteRequest) { NoteSheet(model: model, request: $0) }
            .sheet(isPresented: $model.isCreatingSignature) { SignatureSheet(model: model) }
            .sheet(isPresented: $model.isChoosingStamp) { StampSheet(model: model) }
            .sheet(item: $model.photoRequest) { PhotoSheet(model: model, request: $0) }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                // Varios PDF a la vez se unen.
                let pdfs = urls.filter(\.isPDF)
                if pdfs.count > 1 { Task { await model.confirmAndMerge(pdfs) }; return true }
                // Sin documento, las fotos forman uno nuevo.
                let photos = urls.filter(\.isPhoto)
                if model.document == nil, !photos.isEmpty { Task { await model.confirmAndAskAboutPhotos(photos) }; return true }
                // Una imagen se añade a la página; cualquier otro archivo se abre.
                let type = UTType(filenameExtension: url.pathExtension)
                if model.canAdd || model.isEditingText, type == .png || type == .jpeg { Task { await model.addImage(from: url) } }
                else { Task { await model.confirmAndOpen(url) } }
                return true
            } isTargeted: { isDropTarget = $0 }
            .onOpenURL { url in Task { await model.confirmAndOpen(url) } }
            .onAppear { model.watchPageKeys() }
            .background(WindowGuard(model: model))
            .navigationTitle(model.document?.name ?? L("PDF Simple"))
            .toolbar { toolbar }
            .alert(model.errorTitle, isPresented: isPresent($model.errorMessage)) {
                Button(L("Aceptar")) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .alert(model.openNotice?.title ?? "", isPresented: isPresent($model.openNotice), presenting: model.openNotice) { _ in
                Button(L("Entendido")) {}
            } message: { Text($0.message) }
            .onChange(of: noticeText) { _, text in
                // VoiceOver lee los avisos que aparecen sobre la página.
                if let text { AccessibilityNotification.Announcement(text).post() }
            }
            .asksBeforeOpeningLinks(model)
            .alert(model.savedTitle, isPresented: isPresent($model.savedCopy), presenting: model.savedCopy) { url in
                Button(L("Aceptar")) {}
                Button(L("Mostrar en el Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } message: { url in
                Text(L("Se ha guardado «\(url.lastPathComponent)» en «\(url.deletingLastPathComponent().lastPathComponent)».") + " " + (model.savedNote.map { $0 + " " } ?? "") + model.untouchedNote)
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

    @ViewBuilder private var content: some View {
        if let document = model.document, model.pages.indices.contains(model.currentPage) {
            NavigationSplitView {
                PagesOrOutline(model: model, document: document) { ThumbnailList(model: model, document: document, pages: model.pages) }
                    .navigationSplitViewColumnWidth(min: 140, ideal: 180, max: 280)
            } detail: {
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
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 0) {
                            if model.isFormattingNearTop { formatBar }
                            notice
                            ReturnButton(model: model)
                        }
                    }
                    .overlay(alignment: .top) { if !model.isFormattingNearTop { formatBar } }
                    .safeAreaInset(edge: .top, spacing: 0) { if model.search.isVisible { SearchBar(search: model.search, model: model) } }
            }
        } else {
            ContentUnavailableView {
                Label(L("Ningún PDF abierto"), systemImage: "doc.richtext")
            } description: {
                Text(L("Arrastra un PDF aquí o ábrelo desde tu Mac."))
            } actions: {
                // Uno debajo de otro: en fila, los textos largos se cortan.
                VStack(spacing: 12) {
                    Button(L("Abrir PDF…")) { model.chooseFile() }.buttonStyle(.borderedProminent)
                    Button(L("Unir varios PDF…")) { model.chooseFilesAndMerge() }
                    Button(L("Crear PDF con fotos…")) { model.choosePhotosAndCreate() }
                    LanguageMenu().menuStyle(.borderlessButton).fixedSize()
                }
            }
        }
    }

    @ViewBuilder private var progress: some View {
        if let reading = model.recognition {
            VStack(spacing: 12) {
                if reading.total == 0 { ProgressView(L("Buscando páginas escaneadas…")).frame(width: 220) } else {
                    ProgressView(L("Leídas \(reading.done) de \(reading.total) páginas"), value: Double(reading.done), total: Double(reading.total)).frame(width: 220)
                }
                if reading.total > 0, reading.done == 0 {
                    Text(L("La primera vez puede tardar un minuto en empezar.")).font(.callout).foregroundStyle(.secondary)
                }
                Button(L("Cancelar"), role: .cancel) { model.cancelRecognition() }.keyboardShortcut(.cancelAction)
            }
            .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else if let split = model.splitProgress {
            VStack(spacing: 12) {
                ProgressView(L("\(split.done) de \(split.total) archivos"), value: Double(split.done), total: Double(split.total)).frame(width: 220)
                Button(L("Cancelar"), role: .cancel) { model.cancelSplit() }.keyboardShortcut(.cancelAction)
            }
            .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else if let photos = model.photoProgress {
            VStack(spacing: 12) {
                ProgressView(L("\(photos.done) de \(photos.total) fotos"), value: Double(photos.done), total: Double(photos.total)).frame(width: 220)
                Button(L("Cancelar"), role: .cancel) { model.cancelPhotos() }.keyboardShortcut(.cancelAction)
            }
            .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else if model.isLoading || model.isSaving || model.isOpeningPart || (model.isAddingFiles && model.passwordRequest == nil) {
            ProgressView().controlSize(.large)
        }
    }

    @ViewBuilder private var formatBar: some View {
        if model.tool == .mark { MarkBar(model: model) }
        else if model.tool == .redact { RedactionBar(model: model) }
        else if model.tool == .draw { DrawingBar(model: model) }
        else if let format = model.textFormat { TextStyleBar(model: model, format: format) }
    }

    private var noticeText: String? {
        switch model.tool {
        case .text: L("Haz clic donde quieras escribir. Esc para cancelar.")
        case .note: L("Haz clic donde quieras poner la nota. Esc para cancelar.")
        case .mark: model.hint ?? L("Pasa el ratón por el texto manteniendo pulsado. Esc para terminar.")
        case .redact: model.hint ?? (model.redactionMode == .text ? L("Pasa el ratón por el texto que quieras eliminar. Esc para terminar.") : L("Arrastra para dibujar un recuadro sobre lo que quieras eliminar. Esc para terminar."))
        case .draw: model.hint ?? L("Arrastra para dibujar. Con Mayúsculas sale recto o proporcionado. Esc para terminar.")
        case .none: model.selectionNotice ?? model.hint
        }
    }

    @ViewBuilder private var notice: some View {
        if let element = model.selection?.element, case .annotation(let annotation) = element.kind { AnnotationBar(model: model, annotation: annotation) }
        if let text = noticeText {
            HStack(spacing: 12) {
                Label(text, systemImage: model.selectionNotice == nil ? "info.circle" : "lock")
                if model.selection?.element.kind == .group { Button(L("Desagrupar")) { Task { await model.ungroupSelection() } }.disabled(!model.canUngroup) }
            }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule()).padding(.bottom, 16)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.document != nil {
            ToolbarItemGroup {
                Button(L("Página anterior"), systemImage: "chevron.up") { model.turnPage(-1) }
                    .disabled(!model.canGoBack)
                Text(model.pageStatus).monospacedDigit()
                    .accessibilityLabel(model.spokenPageStatus).padding(.horizontal, 4)
                Button(L("Página siguiente"), systemImage: "chevron.down") { model.turnPage(1) }
                    .disabled(!model.canGoForward)
            }
            ToolbarItemGroup {
                Button(L("Alejar"), systemImage: "minus.magnifyingglass") { model.zoomOut() }
                Text(Double(model.visibleScale), format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(minWidth: 44)
                Button(L("Acercar"), systemImage: "plus.magnifyingglass") { model.zoomIn() }
                Button(L("Ajustar a la ventana"), systemImage: "arrow.up.left.and.down.right.magnifyingglass") { model.zoom = .fit }
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.document != nil {
                Button(L("Buscar"), systemImage: "magnifyingglass") { Task { await model.startSearch() } }.help(L("Buscar texto en el PDF (⌘F)"))
                Toggle(L("Leer"), systemImage: "book", isOn: Binding { model.isReading } set: { on in Task { await model.setReading(on) } })
                    .help(L("Leer sin editar: los enlaces funcionan y se pueden ver dos páginas"))
                if model.isReading { Menu(L("Opciones de lectura"), systemImage: "book.pages") { ReadingOptions(model: model) } } else { editingButtons }
                Button(L("Imprimir"), systemImage: "printer") { Task { await model.printPages() } }
                    .disabled(!model.canPrint)
                    .help(L("Imprimir todo el PDF o las páginas que elijas"))
                Button(L("Guardar copia"), systemImage: "square.and.arrow.down") { Task { await model.chooseFolderAndSave() } }
                    .disabled(model.isSaving || model.isEditing)
            }
            Button(L("Abrir PDF"), systemImage: "folder") { model.chooseFile() }
        }
    }

    @ViewBuilder private var editingButtons: some View {
        Button(L("Añadir texto"), systemImage: "character.textbox") { Task { await model.startPlacingText() } }
            .disabled(!model.canAdd)
            .help(L("Añadir texto: después, haz clic donde quieras escribir"))
        Button(L("Añadir imagen"), systemImage: "photo.badge.plus") { Task { await model.chooseImageAndAdd() } }
            .disabled(!model.canAdd)
            .help(L("Añadir una imagen PNG o JPEG a la página"))
        Menu(L("Anotar y firmar"), systemImage: "highlighter") { AnnotationCommands(model: model) }
            .help(L("Resaltar, subrayar, poner notas y firmar"))
        Button(L("Borrar selección"), systemImage: "eraser") { Task { await model.deleteSelection() } }
            .disabled(!model.canDeleteSelection)
            .help(L("Borrar lo seleccionado"))
        Button(L("Reemplazar imagen"), systemImage: "photo.badge.arrow.down") { Task { await model.chooseImageAndReplace() } }
            .disabled(!model.canReplaceImage)
            .help(L("Cambiar la imagen seleccionada por un PNG o un JPEG"))
        Button(L("Añadir PDF"), systemImage: "doc.badge.plus") { model.chooseFilesAndAdd(after: model.currentPage) }
            .disabled(!model.canAdd || model.isAddingFiles)
            .help(L("Añadir las páginas de otro PDF detrás de la actual"))
        Button(L("Girar página"), systemImage: "rotate.right") { Task { await model.rotatePage(at: model.currentPage, clockwise: true) } }
            .disabled(!model.canRotatePage)
            .help(L("Girar la página a la derecha"))
        Button(model.targets(at: model.currentPage).count > 1 ? L("Borrar páginas") : L("Borrar página"), systemImage: "trash") { model.deleteCurrentPage() }
            .disabled(!model.canDeletePage)
            .help(model.canDeletePage ? L("Borrar las páginas seleccionadas") : L("Tiene que quedar al menos una página"))
    }

    private func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding { value.wrappedValue != nil } set: { if !$0 { value.wrappedValue = nil } }
    }
}

struct ThumbnailList: View {
    let model: EditorModel
    let document: OpenDocument
    /// Llega junto con `document`: leerla de `model` podría mezclar las páginas de dos PDF distintos.
    let pages: [Int]

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: selection) {
                ForEach(Array(pages.enumerated()), id: \.element) { position, page in
                    Thumbnail(document: document, page: page, number: position + 1)
                        .contextMenu { PageCommands(model: model, position: position) }
                        .accessibilityActions { PageCommands(model: model, position: position) }
                }
                .onMove { from, to in
                    // SwiftUI puede avisar solo de la página arrastrada: las demás seleccionadas van con ella.
                    model.movePages(from: from.flatMap(model.targets(at:)), before: to)
                }
                .dropDestination(for: URL.self) { urls, position in
                    Task { await model.addPages(from: urls.filter(\.isPDF), at: position) }
                }
            }
            .onDeleteCommand { model.deleteCurrentPage() }
            .onKeyPress(.deleteForward) { model.deleteCurrentPage(); return .handled }
            .onChange(of: pages.indices.contains(model.currentPage) ? pages[model.currentPage] : nil) { _, page in
                // Después de que la lista termine de actualizarse.
                if let page { Task { proxy.scrollTo(page) } }
            }
        }
        .id(document.fileID)
    }

    /// La lista identifica las páginas por su posición original, que no cambia al borrar otras.
    private var selection: Binding<Set<Int>> {
        Binding { model.selectedPages.intersection(pages) } set: { model.selectPages($0) }
    }
}

extension EditorModel {
    /// RePág y AvPág no usan atajos de menú: macOS los frena al repetirse y las páginas
    /// seguirían pasando después de soltar la tecla.
    func watchPageKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let key = event.specialKey, hasModifiers = !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            let handled = MainActor.assumeIsolated {
                guard let self, self.document != nil, let window = event.window,
                      window.attachedSheet == nil, !(window is NSPanel), !(window.firstResponder is NSText)
                else { return false }
                // Al leer, las flechas pasan hacia el lado que señalan. Con zoom, desplazan.
                let usesArrows = self.isReading && self.zoom == .fit && !hasModifiers, left = self.isRightToLeft ? 1 : -1
                let step = switch key {
                case .pageUp: -1
                case .pageDown: 1
                case .leftArrow where usesArrows: left
                case .rightArrow where usesArrows: -left
                default: 0
                }
                guard step != 0 else { return false }
                self.turnPage(step)
                return true
            }
            return handled ? nil : event
        }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await confirmAndOpen(url) }
    }

    func confirmAndOpen(_ url: URL) async {
        guard await confirmDiscardingChanges() else { return }
        await open(url)
    }

    private func choosePDFs(message: String, prompt: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.message = message
        panel.prompt = prompt
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func chooseFilesAndMerge() {
        let urls = choosePDFs(message: L("Elige los PDF que quieres unir. Irán por orden de nombre; después podrás reordenar las páginas."), prompt: L("Unir"))
        if !urls.isEmpty { Task { await confirmAndMerge(urls) } }
    }

    func confirmAndMerge(_ urls: [URL]) async {
        guard await confirmDiscardingChanges() else { return }
        await merge(urls)
    }

    func chooseFilesAndAdd(after position: Int) {
        guard canAdd, !isAddingFiles else { return }
        let urls = choosePDFs(message: L("Elige los PDF cuyas páginas quieres añadir detrás de la página \(position + 1)."), prompt: L("Añadir"))
        if !urls.isEmpty { Task { await addPages(from: urls, at: position + 1) } }
    }

    func choosePhotosAndCreate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = L("Elige las fotos. Cada una será una página, por orden de nombre; después podrás reordenarlas.")
        panel.prompt = L("Elegir")
        guard panel.runModal() == .OK else { return }
        Task { [urls = panel.urls] in await confirmAndAskAboutPhotos(urls) }
    }

    func confirmAndAskAboutPhotos(_ urls: [URL]) async {
        guard let first = urls.first else { return }
        await confirmAndAskAboutPhotos(Self.photos(from: urls), folder: first.deletingLastPathComponent())
    }

    private func chooseImage(message: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    func chooseImageAndAdd() async {
        guard canAdd, let url = chooseImage(message: L("Elige la imagen que quieres añadir a la página."), prompt: L("Añadir")) else { return }
        await addImage(from: url)
    }

    func chooseImageAndReplace() async {
        guard canReplaceImage else { return }
        guard let url = chooseImage(message: L("Elige la imagen nueva. Se ajustará al hueco de la actual sin deformarse."), prompt: L("Reemplazar")) else { return }
        await replaceImage(with: url)
    }

    /// Mientras un panel está abierto la página no se redibuja: se le da tiempo a mostrar el texto nuevo.
    private func finishTextEditingBeforePanel() async {
        guard isEditingText || pendingFills > 0 else { return }
        await finishTextEditing()
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// Pide la carpeta y guarda. Devuelve si la copia se ha guardado.
    @discardableResult func chooseFolderAndSave(options: CopyOptions = CopyOptions()) async -> Bool {
        await finishTextEditingBeforePanel()
        guard !isSaving, let folder = chooseFolder(message: document?.isNew == true ? L("Elige la carpeta donde guardar el PDF.") : L("Elige la carpeta donde guardar la copia. El original no se modificará.")) else { return false }
        return await saveCopy(in: folder, options: options)
    }

    func chooseCopyOptions() async {
        await finishTextEditingBeforePanel()
        isChoosingCopy = document != nil && !isSaving
    }

    func chooseFolderAndExtract(at position: Int) async {
        await finishTextEditingBeforePanel()
        guard !isSaving, let folder = chooseFolder(message: L("Elige la carpeta donde guardar el PDF con las páginas extraídas.")) else { return }
        await extractPages(at: position, in: folder)
    }

    func chooseFolderAndSplit(every size: Int) async {
        await finishTextEditingBeforePanel()
        guard canSplit, let folder = chooseFolder(message: L("Elige dónde crear la carpeta con los PDF.")) else { return }
        await split(every: size, in: folder)
    }

    private func chooseFolder(message: String) -> URL? {
        guard let document else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = document.url.deletingLastPathComponent()
        panel.message = message
        panel.prompt = L("Guardar aquí")
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Si hay cambios sin guardar, pregunta qué hacer. Devuelve si se puede continuar.
    func confirmDiscardingChanges() async -> Bool {
        // Un archivo abierto desde el Finder llega a la vez que se recuperan los cambios de antes.
        if recoversChanges { await startRecovery(in: .standard) }
        await finishTextEditingBeforePanel()
        await finishChange()
        guard hasUnsavedChanges, document != nil else { return true }
        guard !isConfirming else { return false }
        isConfirming = true
        defer { isConfirming = false }
        let alert = NSAlert()
        alert.messageText = unsavedQuestion.title
        alert.informativeText = unsavedQuestion.message
        alert.addButton(withTitle: L("Guardar copia…"))
        alert.addButton(withTitle: L("Cancelar"))
        let discard = alert.addButton(withTitle: L("No guardar"))
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard await chooseFolderAndSave() else { return false }
            savedCopy = nil  // La ventana cambia o se cierra: sobra el aviso.
            return true
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
}
#endif
