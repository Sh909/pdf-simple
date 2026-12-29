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
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                // Varios PDF a la vez se unen.
                let pdfs = urls.filter(\.isPDF)
                if pdfs.count > 1 { Task { await model.confirmAndMerge(pdfs) }; return true }
                // Una imagen se añade a la página; cualquier otro archivo se abre.
                let type = UTType(filenameExtension: url.pathExtension)
                if model.canAdd || model.isEditingText, type == .png || type == .jpeg { Task { await model.addImage(from: url) } }
                else { Task { await model.confirmAndOpen(url) } }
                return true
            } isTargeted: { isDropTarget = $0 }
            .onOpenURL { url in Task { await model.confirmAndOpen(url) } }
            .onAppear { model.watchPageKeys() }
            .background(WindowGuard(model: model))
            .navigationTitle(model.document?.name ?? "PDF Simple")
            .toolbar { toolbar }
            .alert(model.errorTitle, isPresented: isPresent($model.errorMessage)) {
                Button("Aceptar") {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .alert(model.openNotice?.title ?? "", isPresented: isPresent($model.openNotice), presenting: model.openNotice) { _ in
                Button("Entendido") {}
            } message: { Text($0.message) }
            .onChange(of: noticeText) { _, text in
                // VoiceOver lee los avisos que aparecen sobre la página.
                if let text { AccessibilityNotification.Announcement(text).post() }
            }
            .alert("Copia guardada", isPresented: isPresent($model.savedCopy), presenting: model.savedCopy) { url in
                Button("Aceptar") {}
                Button("Mostrar en el Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } message: { url in
                Text("Se ha guardado «\(url.lastPathComponent)» en «\(url.deletingLastPathComponent().lastPathComponent)». \(model.savedNote.map { $0 + " " } ?? "")El original no ha cambiado.")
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

    @ViewBuilder private var content: some View {
        if let document = model.document, model.pages.indices.contains(model.currentPage) {
            NavigationSplitView {
                ThumbnailList(model: model, document: document, pages: model.pages)
                    .navigationSplitViewColumnWidth(min: 140, ideal: 180, max: 280)
            } detail: {
                PageCanvas(model: model, document: document, page: model.pages[model.currentPage],
                           label: "Página \(model.currentPage + 1) de \(model.pageCount)", zoom: model.zoom, selection: model.selection,
                           tool: model.tool, mark: model.mark, markColor: model.markColor, newTextStyle: model.newTextStyle,
                           matches: model.search.matches(on: model.pages[model.currentPage]), currentMatch: model.search.currentResult)
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 0) {
                            if model.isFormattingNearTop { formatBar }
                            notice
                        }
                    }
                    .overlay(alignment: .top) { if !model.isFormattingNearTop { formatBar } }
                    .safeAreaInset(edge: .top, spacing: 0) { if model.search.isVisible { SearchBar(search: model.search) } }
            }
        } else {
            ContentUnavailableView {
                Label("Ningún PDF abierto", systemImage: "doc.richtext")
            } description: {
                Text("Arrastra un PDF aquí o ábrelo desde tu Mac.")
            } actions: {
                Button("Abrir PDF…") { model.chooseFile() }.buttonStyle(.borderedProminent)
                Button("Unir varios PDF…") { model.chooseFilesAndMerge() }
            }
        }
    }

    @ViewBuilder private var progress: some View {
        if let reading = model.recognition {
            VStack(spacing: 12) {
                if reading.total == 0 { ProgressView("Buscando páginas escaneadas…").frame(width: 220) } else {
                    ProgressView("Leídas \(reading.done) de \(reading.total) páginas", value: Double(reading.done), total: Double(reading.total)).frame(width: 220)
                }
                if reading.total > 0, reading.done == 0 {
                    Text("La primera vez puede tardar un minuto en empezar.").font(.callout).foregroundStyle(.secondary)
                }
                Button("Cancelar", role: .cancel) { model.cancelRecognition() }.keyboardShortcut(.cancelAction)
            }
            .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else if let split = model.splitProgress {
            VStack(spacing: 12) {
                ProgressView("\(split.done) de \(split.total) archivos", value: Double(split.done), total: Double(split.total)).frame(width: 220)
                Button("Cancelar", role: .cancel) { model.cancelSplit() }.keyboardShortcut(.cancelAction)
            }
            .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else if model.isLoading || model.isSaving || (model.isAddingFiles && model.passwordRequest == nil) {
            ProgressView().controlSize(.large)
        }
    }

    @ViewBuilder private var formatBar: some View {
        if model.tool == .mark { MarkBar(model: model) }
        else if let format = model.textFormat { TextStyleBar(model: model, format: format) }
    }

    private var noticeText: String? {
        switch model.tool {
        case .text: "Haz clic donde quieras escribir. Esc para cancelar."
        case .note: "Haz clic donde quieras poner la nota. Esc para cancelar."
        case .mark: model.hint ?? "Pasa el ratón por el texto manteniendo pulsado. Esc para terminar."
        case .none: model.selectionNotice ?? model.hint
        }
    }

    @ViewBuilder private var notice: some View {
        if let element = model.selection?.element, case .annotation(let annotation) = element.kind { AnnotationBar(model: model, annotation: annotation) }
        if let text = noticeText {
            Label(text, systemImage: model.selectionNotice == nil ? "info.circle" : "lock").padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule()).padding(.bottom, 16)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.document != nil {
            ToolbarItemGroup {
                Button("Página anterior", systemImage: "chevron.up") { model.goToPage(model.currentPage - 1) }
                    .disabled(!model.canGoBack)
                Text("\(model.currentPage + 1) de \(model.pageCount)").monospacedDigit()
                    .accessibilityLabel("Página \(model.currentPage + 1) de \(model.pageCount)").padding(.horizontal, 4)
                Button("Página siguiente", systemImage: "chevron.down") { model.goToPage(model.currentPage + 1) }
                    .disabled(!model.canGoForward)
            }
            ToolbarItemGroup {
                Button("Alejar", systemImage: "minus.magnifyingglass") { model.zoomOut() }
                Text(Double(model.visibleScale), format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(minWidth: 44)
                Button("Acercar", systemImage: "plus.magnifyingglass") { model.zoomIn() }
                Button("Ajustar a la ventana", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { model.zoom = .fit }
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.document != nil {
                Button("Buscar", systemImage: "magnifyingglass") { Task { await model.startSearch() } }.help("Buscar texto en el PDF (⌘F)")
                Button("Añadir texto", systemImage: "character.textbox") { Task { await model.startPlacingText() } }
                    .disabled(!model.canAdd)
                    .help("Añadir texto: después, haz clic donde quieras escribir")
                Button("Añadir imagen", systemImage: "photo.badge.plus") { Task { await model.chooseImageAndAdd() } }
                    .disabled(!model.canAdd)
                    .help("Añadir una imagen PNG o JPEG a la página")
                Menu("Anotar y firmar", systemImage: "highlighter") { AnnotationCommands(model: model) }
                    .help("Resaltar, subrayar, poner notas y firmar")
                Button("Borrar selección", systemImage: "eraser") { Task { await model.deleteSelection() } }
                    .disabled(!model.canDeleteSelection)
                    .help("Borrar lo seleccionado")
                Button("Reemplazar imagen", systemImage: "photo.badge.arrow.down") { Task { await model.chooseImageAndReplace() } }
                    .disabled(!model.canReplaceImage)
                    .help("Cambiar la imagen seleccionada por un PNG o un JPEG")
                Button("Añadir PDF", systemImage: "doc.badge.plus") { model.chooseFilesAndAdd(after: model.currentPage) }
                    .disabled(!model.canAdd || model.isAddingFiles)
                    .help("Añadir las páginas de otro PDF detrás de la actual")
                Button("Girar página", systemImage: "rotate.right") { Task { await model.rotatePage(at: model.currentPage, clockwise: true) } }
                    .disabled(!model.canRotatePage)
                    .help("Girar la página a la derecha")
                Button(model.targets(at: model.currentPage).count > 1 ? "Borrar páginas" : "Borrar página", systemImage: "trash") { model.deleteCurrentPage() }
                    .disabled(!model.canDeletePage)
                    .help(model.canDeletePage ? "Borrar las páginas seleccionadas" : "Tiene que quedar al menos una página")
                Button("Guardar copia", systemImage: "square.and.arrow.down") { Task { await model.chooseFolderAndSave() } }
                    .disabled(model.isSaving || model.isEditing)
            }
            Button("Abrir PDF", systemImage: "folder") { model.chooseFile() }
        }
    }

    private func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding { value.wrappedValue != nil } set: { if !$0 { value.wrappedValue = nil } }
    }
}

/// Letra del texto nuevo o de la línea seleccionada. Los botones no quitan el cursor del campo.
struct TextStyleBar: View {
    static let sizes: [CGFloat] = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 60, 72]
    let model: EditorModel
    let format: TextFormat

    var body: some View {
        HStack(spacing: 10) {
            Picker("Fuente", selection: style.family) {
                if format.family == nil { Text("Del documento").tag(NewText.Family?.none) }
                ForEach(NewText.Family.allCases, id: \.self) { Text($0.rawValue).tag(NewText.Family?.some($0)) }
            }
            .frame(width: 150)
            Picker("Tamaño", selection: style.size) {
                // El tamaño puede venir de una línea del documento y no estar en la lista.
                ForEach(Set(Self.sizes + [format.size]).sorted(), id: \.self) { Text(Double($0), format: .number).tag($0) }
            }
            .frame(width: 70)
            Toggle("Negrita", systemImage: "bold", isOn: style.isBold).keyboardShortcut("b").help("Negrita (⌘B)")
            Toggle("Cursiva", systemImage: "italic", isOn: style.isItalic).keyboardShortcut("i").help("Cursiva (⌘I)")
            Picker("Color", selection: style.color) {
                if format.color == nil { Text("Original").tag(NewText.Color?.none) }
                ForEach(NewText.Color.allCases, id: \.self) { Text($0.name).tag(NewText.Color?.some($0)) }
            }
            .frame(width: 90)
        }
        .disabled(model.isEditing)
        .labelsHidden()
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Formato del texto")
    }

    private var style: Binding<TextFormat> { Binding { format } set: { new in Task { await model.setTextFormat(new) } } }
}

extension NewText.Color {
    var name: String {
        switch self {
        case .black: "Negro"
        case .gray: "Gris"
        case .red: "Rojo"
        case .blue: "Azul"
        case .green: "Verde"
        }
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

/// Acciones sobre una página, por su posición actual, o sobre todas las seleccionadas si es una de ellas. Las comparten el menú Página y el de cada miniatura.
struct PageCommands: View {
    let model: EditorModel
    let position: Int
    var hasShortcuts = false

    var body: some View {
        let count = model.targets(at: position).count, several = count > 1
        Button("Girar a la izquierda") { rotate(clockwise: false) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("l") : nil).disabled(!model.canRotatePage)
        Button("Girar a la derecha") { rotate(clockwise: true) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("r") : nil).disabled(!model.canRotatePage)
        Divider()
        Button("Mover hacia arriba") { model.movePage(from: position, by: -1) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut(.upArrow, modifiers: [.command, .option]) : nil)
            .disabled(!model.canMovePage(from: position, by: -1))
        Button("Mover hacia abajo") { model.movePage(from: position, by: 1) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut(.downArrow, modifiers: [.command, .option]) : nil)
            .disabled(!model.canMovePage(from: position, by: 1))
        Divider()
        Button("Añadir PDF detrás…") { model.chooseFilesAndAdd(after: position) }.disabled(!model.canAdd || model.isAddingFiles)
        Button(several ? "Extraer \(count) páginas…" : "Extraer página…") { Task { await model.chooseFolderAndExtract(at: position) } }
            .disabled(count == 0 || model.isSaving || model.isEditing)
        Divider()
        // Desde las miniaturas la página puede no ser la que se ve: estas órdenes solo están en el menú de arriba.
        if hasShortcuts {
            Button(several ? "Reconocer texto en \(count) páginas" : "Reconocer texto en la página") { Task { await model.recognizeText() } }.disabled(!model.canAdd)
            Button("Reconocer texto en todo el documento") { Task { await model.recognizeText(inWholeDocument: true) } }.disabled(!model.canAdd)
        }
        Button(several ? "Copiar el texto de \(count) páginas" : "Copiar el texto de la página") { Task { await model.copyText(at: position) } }.disabled(count == 0)
        Divider()
        Button(several ? "Borrar \(count) páginas" : "Borrar página") { model.deletePage(at: position) }.disabled(!model.canDeletePages(at: position))
    }

    private func rotate(clockwise: Bool) { Task { await model.rotatePage(at: position, clockwise: clockwise) } }
}

/// Pregunta cuántas páginas tendrá cada archivo.
struct SplitSheet: View {
    let model: EditorModel
    let pageCount: Int
    @ViewState private var size = 1
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Dividir en varios PDF").font(.headline)
            HStack {
                TextField("Páginas por archivo", value: $size, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
                Stepper("páginas por archivo", value: $size, in: 1...max(1, pageCount - 1))
            }
            Text(isValid ? "Se crearán \((pageCount + size - 1) / size) archivos en una carpeta nueva. El original no cambia."
                         : "Escribe un número entre 1 y \(pageCount - 1).").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Elegir carpeta…") { [size] in
                    dismiss()
                    Task { await model.chooseFolderAndSplit(every: size) }
                }
                .keyboardShortcut(.defaultAction).disabled(!isValid)
            }
        }
        .padding(20).frame(width: 380)
    }

    private var isValid: Bool { size >= 1 && size < pageCount }
}

struct Thumbnail: View {
    static let width: CGFloat = 110
    let document: OpenDocument
    let page: Int
    let number: Int
    @ViewState private var image: CGImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let size = document.pageSizes[page]
        VStack(spacing: 4) {
            ZStack {
                Color.white
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            }
            .frame(width: Self.width, height: min(max(Self.width * size.height / size.width, 20), 300))
            .border(.separator)
            Text("\(number)").font(.caption).monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Página \(number)")
        // Se dibuja al aparecer y se cancela si se pasa de largo.
        .task(id: document.thumbnailKey(page), priority: .utility) {
            // Mientras se dibuja la versión nueva sigue a la vista la anterior.
            if let new = await document.thumbnail(page, pixelWidth: Self.width * displayScale) { image = new }
        }
    }
}

extension EditorModel {
    /// RePág y AvPág no usan atajos de menú: macOS los frena al repetirse y las páginas
    /// seguirían pasando después de soltar la tecla.
    func watchPageKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let step = switch event.specialKey {
            case .pageUp: -1
            case .pageDown: 1
            default: 0
            }
            let handled = MainActor.assumeIsolated {
                guard step != 0, let self, self.document != nil, let window = event.window,
                      window.attachedSheet == nil, !(window is NSPanel), !(window.firstResponder is NSText)
                else { return false }
                self.goToPage(self.currentPage + step)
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
        let urls = choosePDFs(message: "Elige los PDF que quieres unir. Irán por orden de nombre; después podrás reordenar las páginas.", prompt: "Unir")
        if !urls.isEmpty { Task { await confirmAndMerge(urls) } }
    }

    func confirmAndMerge(_ urls: [URL]) async {
        guard await confirmDiscardingChanges() else { return }
        await merge(urls)
    }

    func chooseFilesAndAdd(after position: Int) {
        guard canAdd, !isAddingFiles else { return }
        let urls = choosePDFs(message: "Elige los PDF cuyas páginas quieres añadir detrás de la página \(position + 1).", prompt: "Añadir")
        if !urls.isEmpty { Task { await addPages(from: urls, at: position + 1) } }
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
        guard canAdd, let url = chooseImage(message: "Elige la imagen que quieres añadir a la página.", prompt: "Añadir") else { return }
        await addImage(from: url)
    }

    func chooseImageAndReplace() async {
        guard canReplaceImage else { return }
        guard let url = chooseImage(message: "Elige la imagen nueva. Se ajustará al hueco de la actual sin deformarse.", prompt: "Reemplazar") else { return }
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
        guard !isSaving, let folder = chooseFolder(message: "Elige la carpeta donde guardar la copia. El original no se modificará.") else { return false }
        return await saveCopy(in: folder, options: options)
    }

    func chooseCopyOptions() async {
        await finishTextEditingBeforePanel()
        isChoosingCopy = document != nil && !isSaving
    }

    func chooseFolderAndExtract(at position: Int) async {
        await finishTextEditingBeforePanel()
        guard !isSaving, let folder = chooseFolder(message: "Elige la carpeta donde guardar el PDF con las páginas extraídas.") else { return }
        await extractPages(at: position, in: folder)
    }

    func chooseFolderAndSplit(every size: Int) async {
        await finishTextEditingBeforePanel()
        guard canSplit, let folder = chooseFolder(message: "Elige dónde crear la carpeta con los PDF.") else { return }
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
        panel.prompt = "Guardar aquí"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Si hay cambios sin guardar, pregunta qué hacer. Devuelve si se puede continuar.
    func confirmDiscardingChanges() async -> Bool {
        await finishTextEditingBeforePanel()
        guard hasUnsavedChanges, let document else { return true }
        guard !isConfirming else { return false }
        isConfirming = true
        defer { isConfirming = false }
        let alert = NSAlert()
        alert.messageText = "¿Quieres guardar una copia de «\(document.name)» con los cambios?"
        alert.informativeText = "Si no la guardas, los cambios se perderán. El original no se modifica."
        alert.addButton(withTitle: "Guardar copia…")
        alert.addButton(withTitle: "Cancelar")
        let discard = alert.addButton(withTitle: "No guardar")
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

/// En el SDK 27, `@State` es una macro que necesita Xcode. Con este alias se usa el tipo directamente.
typealias ViewState = SwiftUI.State

extension URL {
    var isPDF: Bool { UTType(filenameExtension: pathExtension) == .pdf }
}
