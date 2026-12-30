import CoreGraphics
import Foundation
import Observation
import PDFEngine

/// Campo de texto abierto sobre la página.
@MainActor protocol TextEditorSession: AnyObject {
    /// Cierra el campo y devuelve lo escrito.
    func end() -> TextEntry
}

enum TextEntry {
    case replace(EditorModel.Selection, with: String)
    case add(NewText, page: Int)
    /// `file`: documento al que pertenece el campo.
    case fill(FormField, with: String, file: UUID?)
}

/// Vista de la página, para colocar lo nuevo donde el usuario está mirando.
@MainActor protocol PageArea: AnyObject {
    /// Parte visible, en puntos de la página.
    var visiblePage: CGRect { get }
    /// Abre un campo para cambiar esa línea.
    func edit(_ selection: EditorModel.Selection)
}

/// Archivo abierto y sus miniaturas. Sus páginas se identifican por su posición original.
@MainActor final class OpenDocument {
    let engine: PDFEngine
    let url: URL
    /// Creado en la app: todavía no hay ningún archivo con él, y `url` es solo un nombre y una carpeta.
    let isNew: Bool
    var name: String { url.lastPathComponent }
    /// Lo comparten todas las versiones del mismo archivo abierto.
    let fileID: UUID
    private let thumbnails: NSCache<NSString, CGImage>
    /// Versión de cada página editada, para no reutilizar una miniatura antigua.
    private let pageVersions: [Int: UUID]
    private var elementCache: [Int: PageElements] = [:]
    private var textCache: [Int: PageText] = [:]
    private var linkCache: [Int: [PageLink]] = [:]
    private var knownOutline: [OutlineItem]?

    var pageSizes: [CGSize] { engine.pageSizes }

    init(engine: PDFEngine, url: URL, isNew: Bool = false) {
        self.engine = engine
        self.url = url
        self.isNew = isNew
        fileID = UUID()
        pageVersions = [:]
        thumbnails = NSCache()
        thumbnails.totalCostLimit = 80_000_000
    }

    /// Versión nueva del mismo archivo, con páginas cambiadas o añadidas.
    init(_ previous: OpenDocument, engine: PDFEngine, changedPages: [Int]) {
        self.engine = engine
        url = previous.url
        isNew = previous.isNew
        fileID = previous.fileID
        pageVersions = previous.pageVersions.merging(changedPages.map { ($0, UUID()) }) { $1 }
        thumbnails = previous.thumbnails
        textCache = previous.textCache
        for page in changedPages { textCache[page] = nil }
    }

    func thumbnailKey(_ page: Int) -> String { "\(page)-\(pageVersions[page]?.uuidString ?? "")" }

    func elements(_ page: Int) async throws -> PageElements {
        if let known = elementCache[page] { return known }
        let found = try await engine.elements(page: page)
        elementCache[page] = found
        return found
    }

    func links(_ page: Int) async -> [PageLink] {
        if let known = linkCache[page] { return known }
        guard let found = try? await engine.links(page: page) else { return [] }
        linkCache[page] = found
        return found
    }

    func outline() async -> [OutlineItem] {
        if let knownOutline { return knownOutline }
        var found = await engine.outline()
        // Un índice que no lleva a ninguna parte no sirve de nada.
        func leads(_ item: OutlineItem) -> Bool { item.target != nil || item.children?.contains(where: leads) == true }
        if !found.contains(where: leads) { found = [] }
        knownOutline = found
        return found
    }

    /// Texto para buscar. Se guarda: solo se vuelve a leer el de las páginas que cambian.
    func text(_ page: Int) async throws -> PageText {
        if let known = textCache[page] { return known }
        let found = try await engine.text(page: page)
        textCache[page] = found
        return found
    }

    func cachedThumbnail(_ page: Int) -> CGImage? { thumbnails.object(forKey: thumbnailKey(page) as NSString) }

    func thumbnail(_ page: Int, pixelWidth: CGFloat) async -> CGImage? {
        if let image = cachedThumbnail(page) { return image }
        guard let image = try? await engine.render(page: page, scale: pixelWidth / pageSizes[page].width).image
        else { return nil }
        thumbnails.setObject(image, forKey: thumbnailKey(page) as NSString, cost: image.bytesPerRow * image.height)
        return image
    }
}

@MainActor @Observable final class EditorModel {
    enum Zoom: Equatable { case fit, scale(CGFloat) }

    struct PasswordRequest {
        let data: Data
        let url: URL
        var wasWrong: Bool
        /// Quien espera la contraseña para añadir el PDF; nil si es para abrirlo.
        var reply: (@MainActor (String?) -> Void)?
    }

    static let zoomRange: ClosedRange<CGFloat> = 0.1...8

    /// Estado del documento en un momento dado. Deshacer es volver a uno anterior.
    struct Revision {
        let id: Int
        let document: OpenDocument
        /// Páginas que quedan, en su orden actual y por su posición en el archivo original.
        let pages: [Int]
    }

    /// Elemento seleccionado y la versión del documento a la que pertenece.
    struct Selection: Equatable {
        let element: PageElement
        let page: Int
        /// El grupo donde está, ya abierto en otro documento: los números de `element` son de ese.
        var group: OpenedGroup?
    }

    private var revision: Revision? {
        didSet {
            if knownGroup?.original !== revision?.document.engine { knownGroup = nil }
            search.update(revision?.document, pages: revision?.pages ?? [])
            scheduleRecovery()
        }
    }
    let search = SearchModel()
    var document: OpenDocument? { revision?.document }
    private(set) var selection: Selection? { didSet { if selection != nil { isReading = false } } }
    private(set) var isEditing = false
    /// Se está abriendo un grupo para cambiar algo suyo: en una página cargada tarda unos segundos.
    private(set) var isOpeningPart = false
    /// Aviso al abrir un PDF restringido o firmado.
    struct OpenNotice: Equatable { let title: String, message: String }
    var openNotice: OpenNotice?
    /// Ya se ha avisado de que este archivo tiene páginas que son una imagen.
    @ObservationIgnored private var hasExplainedPictures = false
    /// Aviso breve que desaparece solo.
    private(set) var hint: String?
    /// Campo donde se está escribiendo, si lo hay.
    @ObservationIgnored weak var textEditor: (any TextEditorSession)?
    private(set) var isEditingText = false
    /// Lo que se escribe es un texto nuevo.
    private(set) var isAddingText = false
    /// El próximo clic en la página coloca un texto nuevo.
    var isPlacingText: Bool { tool == .text }
    /// Qué hace el ratón sobre la página, además de seleccionar.
    enum Tool { case none, text, mark, note, redact, draw }
    /// Elegir una herramienta es ponerse a editar.
    private(set) var tool = Tool.none { didSet { if tool != .none { isReading = false } } }
    /// Marca y color que se usan al resaltar.
    var mark = Mark.highlight
    var markColor = MarkColor.yellow
    /// Forma, color y grosor de lo que se dibuja.
    var drawingStyle = Drawing.Style() { didSet { if drawingStyle != oldValue { releaseDrawing() } } }
    /// Dibujo que aún no está en la imagen de la página.
    struct Draft: Identifiable, Equatable {
        let id = UUID()
        let page: Int
        var drawing: Drawing
        /// Aún puede recibir más trazos.
        var isOpen: Bool
        /// Ya está en el documento.
        var isApplied = false
    }
    private(set) var drafts: [Draft] = []
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var draftTimer: Task<Void, Never>?
    /// Los trazos hechos con menos de esta pausa forman un solo dibujo.
    @ObservationIgnored var strokePause = Duration.milliseconds(900)
    var isChoosingStamp = false
    /// Qué se censura al arrastrar: letras o un rectángulo.
    enum RedactionMode: CaseIterable { case text, area }
    var redactionMode = RedactionMode.text
    private var hasExplainedRedaction = false
    /// Nota que se está escribiendo.
    struct NoteRequest: Identifiable {
        enum Target { case new(CGPoint), existing(PageElement) }
        let id = UUID()
        let page: Int
        let target: Target
        let text: String
    }
    var noteRequest: NoteRequest?
    /// Campos de formulario rellenados que aún no están en el documento.
    private(set) var pendingFills = 0
    @ObservationIgnored private var fillTask: Task<Void, Never>?
    /// Ya se ha avisado de que este formulario tiene cálculos.
    @ObservationIgnored private var hasExplainedCalculations = false
    var isCreatingSignature = false
    private(set) var hasSignature: Bool
    @ObservationIgnored private let signatures: SignatureStore
    /// Letra del texto nuevo. Sigue a la línea más cercana hasta que el usuario elige otra.
    private(set) var newTextStyle = NewText.Style()
    /// La letra es la que ha elegido el usuario, ahora o en otro documento.
    private(set) var hasChosenStyle = false
    /// Letra del texto más cercano a donde se escribe.
    @ObservationIgnored private var nearbyStyle = NewText.Style()
    /// Lo elegido para el texto nuevo; nil: como el texto cercano.
    private var chosenVertical: Bool?
    private var nearbyIsVertical = false
    /// El texto nuevo se escribe de arriba abajo.
    var isVerticalText: Bool { chosenVertical ?? nearbyIsVertical }
    /// Solo se ofrece a quien lee japonés, chino o coreano, o junto a un texto vertical.
    var offersVerticalText: Bool {
        isVerticalText || nearbyIsVertical || ([LanguageSettings.shared.current.tag] + Locale.preferredLanguages).contains { tag in ["ja", "zh", "ko"].contains { tag.hasPrefix($0) } }
    }
    /// Dónde se recuerda la letra. Lo pone la app: los tests no tocan sus preferencias.
    @ObservationIgnored private var styleSettings: UserDefaults?
    /// El texto está arriba de lo que se ve: la barra de formato lo taparía y se pone abajo.
    private(set) var isFormattingNearTop = false
    /// Formato que se está aplicando; mientras tanto la línea deja de estar seleccionada.
    private var pendingFormat: TextFormat?
    @ObservationIgnored weak var pageArea: (any PageArea)?
    @ObservationIgnored private let fonts: FontLibrary
    /// Espacio máximo en disco para las versiones que permite recuperar «Deshacer».
    @ObservationIgnored var historyLimit = 2_000_000_000
    private var undoStack: [Revision] = []
    private var redoStack: [Revision] = []
    private var savedID = 0 { didSet { scheduleRecovery() } }
    private(set) var isSaving = false
    /// Archivos escritos al dividir el PDF.
    private(set) var splitProgress: (done: Int, total: Int)?
    @ObservationIgnored private var splitTask: Task<URL, any Error>?
    /// Fotos elegidas para un PDF nuevo, mientras se pregunta cómo hacerlo.
    var photoRequest: PhotoRequest?
    private(set) var photoProgress: (done: Int, total: Int)?
    @ObservationIgnored private var photoTask: Task<Void, Never>?
    /// Páginas escaneadas leídas mientras se reconoce su texto. Total 0: aún se están buscando.
    private(set) var recognition: (done: Int, total: Int)?
    @ObservationIgnored private var recognitionTask: Task<PDFEngine.Recognition, any Error>?
    /// Se está eligiendo cómo dividirlo.
    var isChoosingSplit = false
    var savedCopy: URL?
    /// Lo que ha cambiado en la última copia: tamaño o contraseña.
    private(set) var savedNote: String?
    /// Se están eligiendo el tamaño y la contraseña de la copia.
    var isChoosingCopy = false
    private(set) var isLoading = false
    private(set) var currentPage = 0
    /// Páginas elegidas en las miniaturas, por su posición original. Incluye siempre la que se ve.
    private(set) var selectedPages: Set<Int> = []
    /// Se están leyendo otros PDF para añadirlos.
    private(set) var isAddingFiles = false
    /// PDF que se añadirán en cuanto se abra el primero.
    @ObservationIgnored private var filesToAdd: [URL] = []
    var zoom = Zoom.fit
    /// Modo lectura: los enlaces funcionan y se pueden ver dos páginas, pero no se edita.
    private(set) var isReading = false
    var showsTwoPages: Bool { didSet { settings.set(showsTwoPages, forKey: "ReadsTwoPages") } }
    /// Con dos páginas, la primera va sola, como en un libro.
    var showsCoverAlone: Bool { didSet { settings.set(!showsCoverAlone, forKey: "PairsCover") } }
    /// Empieza como lo indique el PDF.
    var isRightToLeft = false
    @ObservationIgnored private let settings: UserDefaults
    /// Dirección de un enlace, mientras se pregunta si abrirla.
    var linkToOpen: URL?
    /// Páginas desde las que se ha seguido un enlace, por su posición original.
    private var origins: [Int] = []
    /// Escala que se ve ahora mismo; la informa la vista de página.
    var visibleScale: CGFloat = 1
    var errorMessage: String?
    private(set) var errorTitle = ""
    var passwordRequest: PasswordRequest?
    @ObservationIgnored private var openID = 0
    @ObservationIgnored private var lastRevisionID = 0
    /// Lo que se está abriendo son cambios que quedaron sin guardar.
    @ObservationIgnored private var isRecovering = false
    @ObservationIgnored private var recoversNewDocument = false
    /// Último grupo abierto en este documento: abrirlo otra vez tardaría lo mismo.
    @ObservationIgnored private var knownGroup: OpenedGroup?
    /// Lo que se está abriendo es para cambiar su texto, no solo para seleccionarlo.
    @ObservationIgnored private var opensToEdit = false
    @ObservationIgnored private var keptRevision: Int?
    /// En iPhone y iPad, dónde están los cambios que se han dejado al pasar a segundo plano.
    @ObservationIgnored private var keptStore: RecoveryStore?
    /// En el Mac, guarda los cambios mientras se trabaja.
    @ObservationIgnored private var keeper: RecoveryKeeper?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var firstRecovery: Task<URL?, Never>?
    /// Antes de abrir nada hay que recuperar lo que quedó sin guardar. Los tests no tocan la carpeta de la app.
    @ObservationIgnored var recoversChanges = false
    /// Espera entre copias: agrupa los cambios seguidos y, en un PDF enorme, no está siempre copiando.
    @ObservationIgnored var recoveryDelay = Duration.seconds(2)
    @ObservationIgnored private var recoveryPause = Duration.zero
    @ObservationIgnored private var recoveryIsWaiting = false
    /// Hay una pregunta sobre cambios sin guardar en pantalla.
    @ObservationIgnored var isConfirming = false
    @ObservationIgnored var keyMonitor: Any?

    var pages: [Int] { revision?.pages ?? [] }
    var pageCount: Int { pages.count }
    var hasUnsavedChanges: Bool { revision.map { $0.id != savedID || pendingFills > 0 || drafts.contains { !$0.isApplied } } ?? false }
    var canDeletePage: Bool { canDeletePages(at: currentPage) }
    var canRotatePage: Bool { document != nil && !isEditing }
    var canDeleteSelection: Bool { selection?.element.isEditable == true && !isEditing && !isEditingText }
    var canDuplicateSelection: Bool { canDeleteSelection && selection?.element.isMovable == true }
    var canUngroup: Bool { selection?.element.kind == .group && !isEditing && !isEditingText }
    var canReplaceImage: Bool { canDeleteSelection && selection?.element.kind == .image }
    var canAdd: Bool { document != nil && !isEditing && !isEditingText }
    var canUndo: Bool { (!undoStack.isEmpty || drafts.contains(where: \.isOpen)) && !isEditing }
    var canRedo: Bool { !redoStack.isEmpty && !isEditing }
    var canGoBack: Bool { spread.lowerBound > 0 }
    var canGoForward: Bool { spread.upperBound < pageCount }

    init(fonts: FontLibrary = .bundled, signatures: SignatureStore = .standard, settings: UserDefaults = .standard) {
        self.settings = settings
        showsTwoPages = settings.bool(forKey: "ReadsTwoPages")
        showsCoverAlone = !settings.bool(forKey: "PairsCover")
        self.fonts = fonts
        self.signatures = signatures
        hasSignature = signatures.exists
        search.showPage = { [weak self] in self?.goToPage($0) }
        search.visiblePage = { [weak self] in self?.currentPage ?? 0 }
    }

    func startSearch() async {
        await finishTextEditing()
        guard document != nil else { return }
        tool = .none
        // El aviso de lo que no se puede editar taparía los resultados.
        if selectionNotice != nil { selection = nil }
        search.open()
    }

    // MARK: Abrir

    func open(_ url: URL, adding others: [URL] = []) async {
        openID += 1
        cancelRecognition()
        isRecovering = false
        let id = openID
        isLoading = true
        filesToAdd = others
        cancelPassword(passwordRequest)
        let data = await Task.detached(priority: .userInitiated) { try? FileAccess.read(url) }.value
        guard id == openID else { return }
        guard let data else {
            isLoading = false
            errorTitle = L("No se ha podido abrir el PDF")
            errorMessage = L("No se puede leer «\(url.lastPathComponent)». Comprueba que existe y que tienes permiso para abrirlo.")
            return
        }
        await load(data, url: url, password: nil, id: id)
    }

    /// Recibe la petición porque el diálogo la borra de `passwordRequest` al cerrarse.
    func submitPassword(_ password: String, for request: PasswordRequest) async {
        passwordRequest = nil
        if let reply = request.reply { reply(password); return }
        openID += 1
        isLoading = true
        await load(request.data, url: request.url, password: password, id: openID)
    }

    func cancelPassword(_ request: PasswordRequest?) {
        passwordRequest = nil
        request?.reply?(nil)
    }

    // MARK: Recuperar

    /// iOS puede cerrar la app en segundo plano: los cambios sin guardar se dejan en su carpeta privada.
    func keepRecovery(in store: RecoveryStore) async {
        await finishTextEditing()
        await finishChange()
        guard let revision else { return }
        guard hasUnsavedChanges else { store.clear(); keptRevision = nil; return }
        guard keptRevision != revision.id, let data = try? await revision.document.engine.export(pages: revision.pages) else { return }
        // Mientras tanto se ha podido guardar, cerrar o seguir editando.
        guard self.revision?.id == revision.id, hasUnsavedChanges else { return }
        let name = revision.document.name, origin = Self.origin(of: revision.document)
        if await Task.detached(operation: { (try? store.save(data, name: name, origin: origin)) != nil }).value { (keptRevision, keptStore) = (revision.id, store) }
        forgetResolvedChanges()
    }

    /// Lo guardado, descartado o deshecho no se puede volver a ofrecer, aunque la app se cierre de golpe justo después.
    private func forgetResolvedChanges() {
        guard let keptStore, revision == nil || revision?.id == savedID else { return }
        keptStore.clear()
        (self.keptStore, keptRevision) = (nil, nil)
    }

    private static func origin(of document: OpenDocument) -> RecoveryStore.Origin {
        RecoveryStore.Origin(folder: document.url.deletingLastPathComponent().path, isNew: document.isNew)
    }

    /// Empieza a guardar los cambios por si la app se cierra de golpe, y abre los que quedaron de la última vez.
    /// Devuelve el archivo que se ha apartado, si no se podían abrir. Se puede llamar varias veces: solo cuenta la primera.
    @discardableResult func startRecovery(in store: RecoveryStore) async -> URL? {
        if let firstRecovery { return await firstRecovery.value }
        let task = Task { await openRecovery(in: store) }
        firstRecovery = task
        return await task.value
    }

    private func openRecovery(in store: RecoveryStore) async -> URL? {
        guard let keeper = RecoveryKeeper(store: store) else { return nil }
        var aside: URL?
        switch keeper.find() {
        case .none: break
        case .setAside(let url): aside = url
        case .changes(let data, let url, let isNew):
            await recover(data, url: url, isNew: isNew)
            if document == nil, passwordRequest == nil { aside = keeper.setAside() }
        }
        self.keeper = keeper
        if let aside {
            errorTitle = L("No se han podido recuperar los cambios")
            errorMessage = L("Los cambios de «\(aside.lastPathComponent)» no se pueden abrir. Se han dejado aparte, y el archivo se muestra en el Finder.")
        } else { scheduleRecovery() }
        return aside
    }

    /// Prepara una copia dentro de un momento, o borra la que hay si ya no queda nada pendiente.
    private func scheduleRecovery() {
        forgetResolvedChanges()
        // La espera no vuelve a empezar con cada cambio: editando sin parar, la copia no llegaría nunca.
        // Borrarla sí es urgente: lo ya guardado no se puede volver a ofrecer.
        let isDone = revision == nil || revision?.id == savedID
        guard keeper != nil, isDone || !recoveryIsWaiting else { return }
        if isDone { recoveryTask?.cancel() }
        recoveryIsWaiting = true
        let wait = isDone ? recoveryDelay : max(recoveryDelay, recoveryPause)
        recoveryTask = Task { [weak self, previous = recoveryTask] in
            try? await Task.sleep(for: wait)
            // De una en una: una copia anterior no puede acabar encima de esta.
            await previous?.value
            guard !Task.isCancelled else { return }
            self?.recoveryIsWaiting = false
            await self?.updateRecovery()
        }
    }

    private func updateRecovery() async {
        // Lo recuperado aún no se ha abierto: quizá espera su contraseña.
        guard let keeper, !isRecovering else { return }
        guard let revision, revision.id != savedID else {
            keptRevision = nil
            keeper.clear()
            return
        }
        keeper.confirm()
        guard keptRevision != revision.id else { return }
        let ticket = keeper.ticket, start = ContinuousClock.now, name = revision.document.name, origin = Self.origin(of: revision.document)
        guard let data = try? await revision.document.engine.export(pages: revision.pages),
              // Mientras tanto se ha podido guardar o cerrar. Si se ha seguido editando, esta copia sirve hasta la siguiente.
              hasUnsavedChanges, document?.fileID == revision.document.fileID else { return }
        if await Task.detached(priority: .utility, operation: { keeper.save(data, name: name, origin: origin, ticket: ticket) }).value { keptRevision = revision.id }
        recoveryPause = min((ContinuousClock.now - start) * 5, .seconds(60))
    }

    /// La app se cierra con todo resuelto: no hay nada que recuperar.
    func endRecovery() {
        recoveryTask?.cancel()
        // Si no se llegó a escribir la contraseña de lo recuperado, se volverá a ofrecer.
        if !isRecovering { keeper?.clear() }
        keeper = nil
    }

    /// Vuelve a abrir lo que quedó sin guardar. Sigue pendiente de guardar.
    func recover(from store: RecoveryStore) async {
        guard document == nil, let (data, url, isNew) = store.load() else { return }
        // Desde ya: si pide la contraseña, se abrirá más tarde.
        keptStore = store
        await recover(data, url: url, isNew: isNew)
        keptRevision = revision?.id
    }

    private func recover(_ data: Data, url: URL, isNew: Bool) async {
        openID += 1
        isLoading = true
        isRecovering = true
        recoversNewDocument = isNew
        await load(data, url: url, password: nil, id: openID)
    }

    private func load(_ data: Data, url: URL, password: String?, id: Int) async {
        let result: Result<PDFEngine, Error>
        do { result = .success(try await PDFEngine(data: data, password: password)) } catch { result = .failure(error) }
        guard id == openID else { return }
        isLoading = false
        switch result {
        case .success(let engine):
            start(OpenDocument(engine: engine, url: url, isNew: isRecovering && recoversNewDocument), isSaved: !isRecovering)
            openNotice = isRecovering ? OpenNotice(title: L("Cambios recuperados"), message: L("PDF Simple se cerró antes de que guardaras una copia de «\(url.lastPathComponent)». Aquí están tus cambios."))
                : Self.notice(for: engine)
            isRecovering = false
            let others = filesToAdd
            filesToAdd = []
            if await addPages(from: others), id == openID { goToPage(0) }
        case .failure(PDFError.passwordRequired):
            passwordRequest = PasswordRequest(data: data, url: url, wasWrong: false)
        case .failure(PDFError.wrongPassword):
            passwordRequest = PasswordRequest(data: data, url: url, wasWrong: true)
        case .failure(let error):
            errorTitle = L("No se ha podido abrir el PDF")
            errorMessage = Self.message(for: error, name: url.lastPathComponent)
        }
    }

    /// Empieza a editar un documento, sin nada del anterior.
    private func start(_ document: OpenDocument, isSaved: Bool) {
        dropDrafts()
        undoStack = []
        redoStack = []
        selection = nil
        let opened = newRevision(document, Array(document.pageSizes.indices))
        revision = opened
        savedID = isSaved ? opened.id : 0
        currentPage = 0
        selectedPages = Set(opened.pages.prefix(1))
        hasExplainedPictures = false
        hasExplainedCalculations = false
        tool = .none
        nearbyStyle = NewText.Style()
        nearbyIsVertical = false
        if styleSettings == nil { (hasChosenStyle, chosenVertical) = (false, nil) }
        if !hasChosenStyle { newTextStyle = nearbyStyle }
        hint = nil
        zoom = .fit
        isRightToLeft = document.engine.isRightToLeft
        origins = []
        linkToOpen = nil
    }

    private static func notice(for engine: PDFEngine) -> OpenNotice? {
        let restricted = L("El autor de este PDF ha restringido su edición. Puedes continuar si tienes permiso para modificarlo. La copia mantendrá la restricción.")
        let signed = L("Este PDF tiene una firma digital. Si cambias algo, la firma dejará de ser válida en la copia. El original no se modifica.")
        return switch (engine.restrictsEditing, engine.isSigned) {
        case (true, true): OpenNotice(title: L("Edición restringida y PDF firmado"), message: restricted + "\n\n" + signed)
        case (true, false): OpenNotice(title: L("Edición restringida"), message: restricted)
        case (false, true): OpenNotice(title: L("PDF firmado"), message: signed)
        case (false, false): nil
        }
    }

    /// Explica que en una página escaneada no hay texto que editar. `asked`: el usuario ha intentado editarla.
    func explainPicture(asked: Bool = false) {
        guard asked || !hasExplainedPictures else { return }
        hasExplainedPictures = true
        showHint(L("Esta página es una imagen, quizá escaneada: su texto no se puede editar.") + " " + Platform.recognizeHint)
    }

    private static func message(for error: Error, name: String) -> String {
        switch error as? PDFError {
        case .unsupportedSecurity: L("«\(name)» usa un tipo de protección que PDF Simple no admite.")
        case .noPages: L("«\(name)» no contiene ninguna página.")
        default: L("«\(name)» no es un PDF o está dañado.")
        }
    }

    /// Cierra el documento y descarta sus cambios.
    func close() {
        dropDrafts()
        openID += 1
        cancelRecognition()
        cancelPassword(passwordRequest)
        filesToAdd = []
        revision = nil
        selectedPages = []
        selection = nil
        undoStack = []
        redoStack = []
        savedID = 0
        isReading = false
        origins = []
        linkToOpen = nil
        currentPage = 0
        tool = .none
        isLoading = false
    }

    // MARK: Cambios

    private func newRevision(_ document: OpenDocument, _ pages: [Int]) -> Revision {
        lastRevisionID += 1
        return Revision(id: lastRevisionID, document: document, pages: pages)
    }

    private func commit(_ next: Revision, at page: Int) {
        guard let revision else { return }
        undoStack.append(revision)
        redoStack = []
        show(next, at: page)
        trimHistory()
    }

    /// Olvida los pasos más antiguos si las versiones guardadas ocupan demasiado.
    private func trimHistory() {
        var seen: Set<ObjectIdentifier> = [], total = 0
        for (offset, step) in ([revision].compactMap { $0 } + undoStack.reversed()).enumerated() {
            if seen.insert(ObjectIdentifier(step.document)).inserted { total += step.document.engine.byteCount }
            if total > historyLimit, offset > 0 {
                undoStack.removeFirst(undoStack.count - offset + 1)
                return
            }
        }
    }

    // MARK: Selección

    func select(_ element: PageElement?) {
        guard let element, pages.indices.contains(currentPage) else { selection = nil; return }
        let page = pages[currentPage]
        // Con un grupo abierto, la página enseña los elementos del otro documento.
        if let group = selection?.group, group.elements.items.contains(element) {
            let original = group.original(of: element)
            selection = Selection(element: original ?? element, page: page, group: original == nil ? group : nil)
        } else { selection = Selection(element: element, page: page) }
        updateBarPlace(element.bounds.minY)
    }

    private func updateBarPlace(_ y: CGFloat) {
        guard let visible = pageArea?.visiblePage, visible.height > 0 else { return }
        isFormattingNearTop = y - visible.minY < 0.15 * visible.height
    }

    /// Explica por qué no se puede editar lo seleccionado.
    var selectionNotice: String? {
        guard let element = selection?.element, !element.isEditable else { return nil }
        return element.kind == .group
            ? Platform.groupNotice
            : L("La estructura de esta página no permite editarla con seguridad.")
    }

    func deleteSelection() async {
        guard canDeleteSelection, let selection else { return }
        await edit(selection, failure: L("No se ha podido borrar")) { engine in
            (try await engine.deleting(selection.element, page: selection.page), nil)
        }
    }

    /// Dibuja otra vez lo seleccionado, un poco más allá, y selecciona la copia.
    @discardableResult func duplicateSelection() async -> Bool {
        guard canDuplicateSelection, let selection else { return false }
        var copy: PageElement?
        return await editAndSelect(selection, failure: L("No se ha podido duplicar"), {
            let result = try await $0.duplicating(selection.element, page: selection.page)
            copy = result.element
            return (result.engine, nil)
        }) { _ in copy }
    }

    private static var ungrouped: String { L("El contenido ya no está agrupado. Puedes editar cada parte.") }

    /// Saca a la página lo que hay en el grupo seleccionado, para poder editarlo.
    func ungroupSelection() async {
        guard canUngroup, let selection else { return }
        await edit(page: selection.page, failure: L("No se ha podido desagrupar")) { engine in
            (try await engine.ungrouping(selection.element, page: selection.page), Self.ungrouped)
        }
    }

    /// El resultado actual de la búsqueda está a la vista y se puede intentar cambiar.
    var canEditResult: Bool {
        guard let result = search.currentResult, pages.indices.contains(currentPage) else { return false }
        // Al terminar un cambio, los resultados son los de antes hasta que se vuelve a buscar.
        return canAdd && !isReading && !search.isRunning && pages[currentPage] == result.page
    }

    /// Abre la línea del resultado actual, también si está en un grupo.
    func editResult() async {
        await finishTextEditing()
        guard canEditResult, let result = search.currentResult else { return }
        opensToEdit = true
        await open(page: result.page) { try await $0.openingText(of: result.match, page: result.page, known: $1) } orElse: { page in
            if page?.isPicture == true { explainPicture(asked: true) } else { explain(nil, failure: Self.cannotChange) }
        }
    }

    /// Selecciona lo que se ve en un punto del grupo seleccionado y, si se pide y es texto, lo abre para cambiarlo. Si ahí no hay nada, no hace nada.
    func openPart(at point: CGPoint, editing: Bool = false) async {
        // Con el grupo ya seleccionado, el doble clic llega como un clic y, enseguida, otro.
        if isOpeningPart { opensToEdit = opensToEdit || editing; return }
        guard canUngroup, let selection else { return }
        opensToEdit = editing
        await open(page: selection.page) { try await $0.openingPart(at: point, in: selection.element, page: selection.page, known: $1) } orElse: { _ in }
    }

    /// Abre un grupo y selecciona su primera parte, para recorrerlo con el teclado o con VoiceOver.
    func openGroup(_ element: PageElement) async {
        guard element.kind == .group, canAdd, pages.indices.contains(currentPage) else { return }
        // Con otro grupo abierto, la página enseña los elementos de ese documento.
        let group = selection?.group?.original(of: element) ?? element, page = pages[currentPage]
        opensToEdit = false
        await open(page: page) { try await $0.openingFirstPart(in: group, page: page, known: $1) } orElse: { _ in }
    }

    /// El documento no cambia: el grupo se abre en otro, y de ahí sale el resultado del primer cambio.
    private func open(page: Int, _ find: (PDFEngine, OpenedGroup?) async throws -> OpenedPart?, orElse: (PageElements?) -> Void) async {
        guard let revision else { return }
        let start = selection
        (isEditing, isOpeningPart) = (true, true)
        let result: Result<OpenedPart?, Error>
        do { result = .success(try await find(revision.document.engine, knownGroup)) } catch { result = .failure(error) }
        let content = try? await revision.document.elements(page)
        (isEditing, isOpeningPart) = (false, false)
        // Mientras tanto se ha podido pasar de página, seleccionar otra cosa, abrir otro documento o empezar algo.
        guard self.revision?.id == revision.id, pages.indices.contains(currentPage), pages[currentPage] == page, canAdd, !isReading, selection == start else { return }
        let failure = opensToEdit ? Self.cannotChange : L("No se ha podido desagrupar")
        switch result {
        case .failure(let error): explain(error, failure: failure)
        case .success(nil): orElse(content)
        case .success(let part?):
            if let group = part.group { knownGroup = group }
            guard part.element.isEditable else { explain(nil, failure: failure); return }
            tool = .none
            let found = Selection(element: part.element, page: page, group: part.group)
            selection = found
            updateBarPlace(part.element.bounds.minY)
            if opensToEdit, case .text = part.element.kind { pageArea?.edit(found) }
        }
    }

    private static var cannotChange: String { L("No se ha podido cambiar el texto") }

    func replaceText(_ selection: Selection, with text: String) async {
        guard selection.element.isEditable, !isEditing else { return }
        let fonts = fonts
        await edit(selection, failure: Self.cannotChange) { engine in
            let edit = try await engine.replacingText(of: selection.element, page: selection.page, with: text, fonts: fonts)
            return (edit.engine, edit.substituteFont.map { L("La fuente original no incluye alguna letra. En esas palabras se ha usado \($0).") })
        }
    }

    /// Letra del texto nuevo o de la línea seleccionada; nil si no hay nada a lo que darle formato.
    var textFormat: TextFormat? {
        if isAddingText { return TextFormat(newTextStyle) }
        if let pendingFormat { return pendingFormat }
        guard canDeleteSelection, let element = selection?.element, case .text = element.kind else { return nil }
        return TextFormat(of: element)
    }

    func setTextFormat(_ format: TextFormat) async {
        if isAddingText { chooseStyle(format.style); return }
        guard canDeleteSelection, let selection, case .text = selection.element.kind, format != TextFormat(of: selection.element) else { return }
        pendingFormat = format
        defer { pendingFormat = nil }
        let fonts = fonts, wantsSameFont = format.family == nil
        var changed: PageElement?
        _ = await editAndSelect(selection, failure: L("No se ha podido cambiar el formato"), { engine in
            let result = try await engine.formatting(selection.element, page: selection.page, as: format, fonts: fonts)
            changed = result.element
            return (result.engine, wantsSameFont ? result.font.map { L("Se ha usado \($0), la fuente disponible más parecida.") } : nil)
        }) { found in changed.flatMap { new in found.items.first { $0.id == new.id } } }
    }

    /// Mueve el texto, la imagen o la anotación, o cambia su tamaño.
    func move(_ selection: Selection, to target: CGRect) async -> Bool {
        if case .annotation = selection.element.kind {
            guard selection.element.isMovable, !isEditing, !isEditingText else { return false }
            return await editAndSelect(page: selection.page, failure: L("No se ha podido mover la anotación"), {
                (try await $0.movingAnnotation(selection.element, page: selection.page, to: target), nil)
            }) { found in found.items.first { $0.id == selection.element.id } }
        }
        guard case .text = selection.element.kind else { return await moveImage(selection, to: target) }
        guard selection.element.isEditable, !isEditing, !isEditingText else { return false }
        return await editAndSelect(selection, failure: L("No se ha podido mover el texto"), {
            (try await $0.movingText(selection.element, page: selection.page, to: target.origin), nil)
        }) { $0.line(like: selection.element) }
    }

    /// Devuelve si se ha podido. La imagen queda seleccionada para seguir ajustándola.
    @discardableResult func moveImage(_ selection: Selection, to target: CGRect) async -> Bool {
        guard selection.element.kind == .image, selection.element.isEditable, !isEditing, !isEditingText else { return false }
        return await editImage(selection, failure: L("No se ha podido mover la imagen")) { engine in
            try await engine.moving(selection.element, page: selection.page, to: target)
        }
    }

    @discardableResult func replaceImage(with url: URL) async -> Bool { await replaceImage { try await Self.readImage(url) } }
    @discardableResult func replaceImage(with data: Data) async -> Bool { await replaceImage { try NewImage(data: data) } }

    private func replaceImage(_ read: () async throws -> NewImage) async -> Bool {
        guard canReplaceImage, let selection else { return false }
        return await editImage(selection, failure: L("No se ha podido reemplazar la imagen")) { engine in
            try await engine.replacingImage(selection.element, page: selection.page, with: read())
        }
    }

    private func editImage(_ selection: Selection, failure: String, _ change: (PDFEngine) async throws -> PDFEngine) async -> Bool {
        await editAndSelect(selection, failure: failure, { (try await change($0), nil) }) { found in
            found.items.first { $0.id == selection.element.id }
        }
    }

    /// Cambia lo seleccionado. Si está en un grupo, el resultado sale del documento donde ya está abierto: es un solo paso.
    private func edit(_ selection: Selection, failure: String, _ change: (PDFEngine) async throws -> (PDFEngine, String?)) async {
        await edit(page: selection.page, failure: failure) { try await Self.change($0, in: selection.group, change) }
    }
    private func editAndSelect(_ selection: Selection, failure: String, _ change: (PDFEngine) async throws -> (PDFEngine, String?), _ pick: (PageElements) -> PageElement?) async -> Bool {
        await editAndSelect(page: selection.page, failure: failure, { try await Self.change($0, in: selection.group, change) }, pick)
    }
    private static func change(_ engine: PDFEngine, in group: OpenedGroup?, _ change: (PDFEngine) async throws -> (PDFEngine, String?)) async throws -> (PDFEngine, String?) {
        guard let group else { return try await change(engine) }
        // Los números de lo seleccionado son de ese documento.
        guard group.original === engine else { throw PDFError.edit("El documento ha cambiado.") }
        let (result, note) = try await change(group.engine)
        // Sin cambios, el grupo sigue como estaba.
        return result === group.engine ? (engine, nil) : (result, note ?? ungrouped)
    }

    /// Aplica un cambio y deja seleccionado un elemento del resultado. Devuelve si se ha podido.
    private func editAndSelect(page: Int, failure: String, reason: String? = nil, _ change: (PDFEngine) async throws -> (PDFEngine, String?),
                               _ pick: (PageElements) -> PageElement?) async -> Bool {
        let previous = revision?.id
        await edit(page: page, failure: failure, reason: reason, change)
        guard let document, let id = revision?.id, id != previous else { return false }
        let found = (try? await document.elements(page)).flatMap(pick)
        // Mientras tanto se ha podido seleccionar otra cosa.
        if revision?.id == id, self.selection == nil, pages.indices.contains(currentPage), pages[currentPage] == page { select(found) }
        return true
    }

    /// Espera a que termine el cambio en marcha. Reconocer texto puede tardar minutos: a eso no se le espera.
    func finishChange() async {
        while isEditing, recognition == nil { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// Hay algo que se perdería al cerrar.
    var isUnresolved: Bool { hasUnsavedChanges || isEditingText || (isEditing && recognition == nil) }

    /// Aplica un cambio a la página y lo añade al historial. Si falla, el documento queda como estaba.
    private func edit(page: Int, failure: String, reason: String? = nil,
                      _ change: (PDFEngine) async throws -> (PDFEngine, String?)) async {
        await edit(pages: [page], failure: failure, reason: reason, change)
    }

    /// Igual, con varias páginas cambiadas. Si el resultado tiene páginas nuevas, van en la posición `place`.
    /// `staying`: sin cambiar de página.
    private func edit(pages changed: [Int], insertingAt place: Int = 0, staying: Bool = false, failure: String, reason: String? = nil,
                      _ change: (PDFEngine) async throws -> (PDFEngine, String?)) async {
        guard let revision else { return }
        isEditing = true
        defer { isEditing = false }
        do {
            let (engine, note) = try await change(revision.document.engine)
            if engine === revision.document.engine { return }
            // Mientras tanto se ha podido abrir otro documento.
            guard self.revision?.id == revision.id else { return }
            let added = Array(revision.document.pageSizes.count..<engine.pageSizes.count), affected = changed + added
            var list = revision.pages
            list.insert(contentsOf: added, at: place)
            // De varias páginas cambiadas, se sigue viendo la actual si es una de ellas.
            let visible = added.first ?? (staying || changed.contains(pages[currentPage]) ? pages[currentPage] : changed.first)
            guard let visible, let position = list.firstIndex(of: visible) else { return }
            commit(newRevision(OpenDocument(revision.document, engine: engine, changedPages: affected), list), at: position)
            // Las añadidas no: la lista tarda en tener sus filas y no las mostraría seleccionadas.
            if changed.count > 1, !staying { selectedPages = Set(changed) }
            if let note { showHint(note) }
        } catch is CancellationError {
        } catch {
            guard self.revision?.id == revision.id else { return }
            explain(error, failure: failure, reason: reason)
        }
    }

    private func explain(_ error: Error?, failure: String, reason: String? = nil) {
        errorTitle = failure
        errorMessage = switch error as? PDFError {
        case .missingGlyphs: L("Ninguna fuente disponible tiene todas esas letras o símbolos. El documento no ha cambiado.")
        case .unreadableImage: L("No se puede leer esa imagen. Elige un archivo PNG o JPEG. El documento no ha cambiado.")
        case .cannotUngroup: L("Este grupo no se puede deshacer sin que la página se vea distinta. El documento no ha cambiado.")
        case .onlyDrawings: L("Este grupo solo contiene dibujos, y la app no puede editarlos. El documento no ha cambiado.")
        default: reason ?? L("Este elemento no se puede modificar sin afectar al resto de la página. El documento no ha cambiado.")
        }
    }

    private func showHint(_ text: String) {
        hint = text
        Task {
            try? await Task.sleep(for: .seconds(6))
            if hint == text { hint = nil }
        }
    }

    // MARK: Añadir

    private static var cannotAdd: String { L("La estructura de esta página no permite añadir nada con seguridad. El documento no ha cambiado.") }

    /// Espera a que el usuario elija dónde escribir. Repetirlo lo cancela.
    func startPlacingText() async {
        if isPlacingText { tool = .none; return }
        await finishTextEditing()
        guard canAdd, let document, pages.indices.contains(currentPage) else { return }
        let page = pages[currentPage], found = try? await document.elements(page)
        guard canAdd, document === self.document, pages.indices.contains(currentPage), pages[currentPage] == page else { return }
        guard found?.isEditable != false else {
            errorTitle = L("No se ha podido añadir texto")
            errorMessage = Self.cannotAdd
            return
        }
        select(nil)
        tool = .text
    }

    func cancelTool() {
        releaseDrawing()
        tool = .none
    }

    /// El usuario ha elegido el sitio. Devuelve la página, o nil si no se puede escribir ahora.
    func placeText(at point: CGPoint, in elements: PageElements?) -> Int? {
        guard isPlacingText, canAdd, pages.indices.contains(currentPage) else { return nil }
        tool = .none
        updateBarPlace(point.y)
        do {
            let lines = (elements?.items ?? []).filter { if case .text = $0.kind { $0.isVertical || $0.bounds.width > $0.bounds.height } else { false } }
            let nearest = lines.min { distance($0.bounds, point) < distance($1.bounds, point) }
            nearbyStyle = nearest.map(NewText.Style.init(matching:)) ?? NewText.Style()
            nearbyIsVertical = nearest?.isVertical == true
            if !hasChosenStyle { newTextStyle = nearbyStyle }
        }
        return pages[currentPage]
    }

    private func distance(_ box: CGRect, _ p: CGPoint) -> CGFloat {
        hypot(max(box.minX - p.x, 0, p.x - box.maxX), max(box.minY - p.y, 0, p.y - box.maxY))
    }

    func chooseStyle(_ style: NewText.Style) {
        newTextStyle = style
        hasChosenStyle = true
        styleSettings?.set(style.saved, forKey: Self.styleKey)
    }

    func chooseVertical(_ isVertical: Bool) {
        chosenVertical = isVertical
        styleSettings?.set(isVertical, forKey: Self.verticalKey)
    }

    private static let styleKey = "NewTextStyle", verticalKey = "NewTextIsVertical"

    /// Usa la última letra elegida, y recuerda las siguientes.
    func rememberStyle(in settings: UserDefaults) {
        styleSettings = settings
        chosenVertical = settings.object(forKey: Self.verticalKey) as? Bool
        guard let style = settings.dictionary(forKey: Self.styleKey).flatMap(NewText.Style.init(saved:)) else { return }
        newTextStyle = style
        hasChosenStyle = true
    }

    /// Vuelve a seguir la letra del texto cercano.
    func followNearbyStyle() {
        hasChosenStyle = false
        newTextStyle = nearbyStyle
        chosenVertical = nil
        for key in [Self.styleKey, Self.verticalKey] { styleSettings?.removeObject(forKey: key) }
    }

    func addText(_ text: NewText, page: Int) async {
        guard !isEditing else { return }
        let fonts = fonts, isVertical = text.isVertical || isVerticalText
        var text = text
        text.isVertical = isVertical
        _ = await editAndSelect(page: page, failure: L("No se ha podido añadir el texto"), reason: Self.cannotAdd, { [text] engine in
            let result = try await engine.addingText(text, page: page, fonts: fonts)
            return (result.engine, result.fits ? nil : isVertical ? L("El texto es más largo que la página: una parte no se ve.") : L("El texto es más ancho que la página: una parte no se ve."))
        }) { $0.lastText }
    }

    /// Añade un PNG o un JPEG en el centro de lo que se ve y lo deja seleccionado para ajustarlo.
    @discardableResult func addImage(from url: URL) async -> Bool {
        await addImage({ try await Self.readImage(url) }) { $0.initialBox(around: $1, page: $2) }
    }

    @discardableResult func addImage(data: Data) async -> Bool {
        await addImage({ try NewImage(data: data) }) { $0.initialBox(around: $1, page: $2) }
    }

    private func addImage(_ read: @escaping () async throws -> NewImage, box: @escaping (NewImage, CGPoint, CGSize) -> CGRect) async -> Bool {
        await finishTextEditing()
        guard canAdd, let (page, size, center) = visibleCenter else { return false }
        tool = .none
        return await editAndSelect(page: page, failure: L("No se ha podido añadir la imagen"), reason: Self.cannotAdd, { engine in
            let image = try await read()
            return (try await engine.addingImage(image, page: page, in: box(image, center, size)), nil)
        }) { $0.lastImage }
    }

    /// Página actual, su tamaño y el centro de lo que se ve de ella.
    private var visibleCenter: (page: Int, size: CGSize, center: CGPoint)? {
        guard let document, pages.indices.contains(currentPage) else { return nil }
        let page = pages[currentPage], size = document.pageSizes[page]
        let visible = (pageArea?.visiblePage ?? .null).intersection(CGRect(origin: .zero, size: size))
        return (page, size, visible.isEmpty ? CGPoint(x: size.width / 2, y: size.height / 2) : CGPoint(x: visible.midX, y: visible.midY))
    }

    private static func readImage(_ url: URL) async throws -> NewImage {
        try await Task.detached(priority: .userInitiated) {
            guard let data = try? FileAccess.read(url) else { throw PDFError.unreadableImage }
            return try NewImage(data: data)
        }.value
    }

    // MARK: Anotar

    private static var cannotAnnotate: String { L("Este PDF no permite añadir anotaciones con seguridad. El documento no ha cambiado.") }

    /// Marca la línea seleccionada o, si no hay ninguna, espera a que el usuario pase el ratón por el texto.
    func startMarking(_ mark: Mark? = nil) async {
        await finishTextEditing()
        guard canAdd, let document else { return }
        if let mark { self.mark = mark }
        if let selection, case .text = selection.element.kind {
            let span = await span(of: selection, in: document)
            guard document === self.document else { return }
            if let span {
                await addMark(span, page: selection.page)
                return
            }
        }
        select(nil)
        tool = .mark
    }

    /// Letras de la línea seleccionada. Marcar o censurar no necesita abrir su grupo.
    private func span(of selection: Selection, in document: OpenDocument) async -> TextSpan? {
        guard let group = selection.group else { return try? await document.engine.span(of: selection.element, page: selection.page) }
        return try? await document.engine.span(of: selection.element, in: group)
    }

    /// Devuelve si se ha podido. Se puede marcar otro texto antes de que termine la marca anterior.
    @discardableResult func addMark(_ span: TextSpan, page: Int) async -> Bool {
        let file = document?.fileID, mark = mark, color = markColor
        while isEditing { try? await Task.sleep(for: .milliseconds(20)) }
        guard let file, document?.fileID == file, pages.contains(page) else { return false }
        let before = revision?.id
        await edit(page: page, failure: L("No se ha podido marcar el texto"), reason: Self.cannotAnnotate) { engine in
            (try await engine.marking(span, as: mark, color: color, page: page), nil)
        }
        return revision?.id != before
    }

    func explainNothingToMark() { showHint(tool == .redact ? L("Aquí no hay texto que censurar. Prueba a censurar una zona.") : L("Aquí no hay texto que marcar.")) }

    // MARK: Censurar

    /// Censura la línea seleccionada, o deja elegir texto o zonas hasta terminar.
    func startRedacting(_ mode: RedactionMode) async {
        await finishTextEditing()
        guard canAdd, let document else { return }
        redactionMode = mode
        if mode == .text, let selection, case .text = selection.element.kind {
            let span = await span(of: selection, in: document)
            guard document === self.document else { return }
            if let span {
                await redact(.text(span), page: selection.page)
                return
            }
        }
        select(nil)
        tool = .redact
    }

    /// Devuelve si se ha podido. Las letras elegidas son las del documento actual: no puede haber otro cambio a medias.
    @discardableResult func redact(_ target: RedactionTarget, page: Int) async -> Bool {
        guard document != nil, !isEditing, pages.contains(page) else { return false }
        let before = revision?.id
        await edit(page: page, failure: L("No se ha podido censurar"),
                   reason: L("En esa zona hay algo que no se puede quitar por separado, como un relleno hecho con otra imagen. Prueba con una zona que lo incluya entero. El documento no ha cambiado.")) { engine in
            let result = try await engine.redacting(target, page: page)
            if result.removedMore { return (result.engine, L("Había un texto que no se podía separar y se ha quitado entero.")) }
            defer { hasExplainedRedaction = true }
            return (result.engine, hasExplainedRedaction ? nil : L("Eliminado de esta página. Comprueba si el mismo dato aparece en otras páginas, en los marcadores o en el título del documento."))
        }
        return revision?.id != before
    }

    func startPlacingNote() async {
        await finishTextEditing()
        guard canAdd else { return }
        select(nil)
        tool = tool == .note ? .none : .note
    }

    func placeNote(at point: CGPoint) {
        guard tool == .note, canAdd, pages.indices.contains(currentPage) else { return }
        tool = .none
        noteRequest = NoteRequest(page: pages[currentPage], target: .new(point), text: "")
    }

    /// Abre la nota seleccionada, o el comentario de la marca.
    func editNote() {
        guard canDeleteSelection, let selection, case .annotation(let annotation) = selection.element.kind, annotation.hasComment else { return }
        noteRequest = NoteRequest(page: selection.page, target: .existing(selection.element), text: annotation.text)
    }

    /// Recibe la petición porque la hoja la borra al cerrarse.
    func saveNote(_ text: String, for request: NoteRequest) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != request.text, !isEditing, pages.contains(request.page) else { return }
        switch request.target {
        case .new(let point):
            _ = await editAndSelect(page: request.page, failure: L("No se ha podido añadir la nota"), reason: Self.cannotAnnotate, {
                (try await $0.addingNote(text, at: point, page: request.page), nil)
            }) { $0.lastAnnotation }
        case .existing(let element):
            _ = await editAndSelect(page: request.page, failure: L("No se ha podido cambiar la nota"), reason: Self.cannotAnnotate, {
                (try await $0.changingText(of: element, page: request.page, to: text), nil)
            }) { found in found.items.first { $0.id == element.id } }
        }
    }

    // MARK: Dibujar

    /// Deja dibujar en la página hasta terminar.
    func startDrawing() async {
        await finishTextEditing()
        guard canAdd else { return }
        select(nil)
        tool = tool == .draw ? .none : .draw
    }

    /// Se ve enseguida y se añade al documento en orden, sin esperar a los anteriores.
    func addDrawing(_ drawing: Drawing, page: Int) {
        guard tool == .draw, document != nil, pages.contains(page) else { return }
        draftTimer?.cancel()
        if let last = drafts.indices.last, drafts[last].isOpen, drafts[last].page == page, drafts[last].drawing.append(drawing) {} else {
            releaseDrawing()
            drafts.append(Draft(page: page, drawing: drawing, isOpen: true))
        }
        guard drawing.style.shape == .freehand else { releaseDrawing(); return }
        draftTimer = Task { [weak self, strokePause] in
            try? await Task.sleep(for: strokePause)
            if !Task.isCancelled { self?.releaseDrawing() }
        }
    }

    /// Ha empezado otro trazo: el dibujo sigue abierto.
    func holdDrawing() { draftTimer?.cancel() }

    /// El dibujo abierto ya no recibe más trazos.
    func releaseDrawing() {
        draftTimer?.cancel()
        guard let index = drafts.lastIndex(where: \.isOpen) else { return }
        drafts[index].isOpen = false
        let draft = drafts[index], file = document?.fileID, previous = draftTask
        draftTask = Task {
            await previous?.value
            while isEditing { try? await Task.sleep(for: .milliseconds(20)) }
            guard let file, document?.fileID == file, pages.contains(draft.page) else { drafts.removeAll { $0.id == draft.id }; return }
            let before = revision?.id
            await edit(pages: [draft.page], staying: true, failure: L("No se ha podido añadir el dibujo"), reason: Self.cannotAnnotate) { engine in
                (try await engine.addingDrawing(draft.drawing, page: draft.page), nil)
            }
            if revision?.id != before, let index = drafts.firstIndex(where: { $0.id == draft.id }) { drafts[index].isApplied = true } else { drafts.removeAll { $0.id == draft.id } }
        }
    }

    /// Antes de guardar, cerrar o hacer otra cosa.
    func finishDrawing() async {
        releaseDrawing()
        await draftTask?.value
    }

    /// La página ya se ha vuelto a dibujar con lo añadido.
    func forgetAppliedDrafts() { if drafts.contains(where: \.isApplied) { drafts.removeAll(where: \.isApplied) } }

    private func dropDrafts() {
        draftTimer?.cancel()
        drafts = []
    }

    /// Pone un sello en el centro de lo que se ve y lo deja seleccionado para ajustarlo.
    @discardableResult func addStamp(_ text: String, date: Date? = nil, color: InkColor) async -> Bool {
        await finishTextEditing()
        guard canAdd, let (page, size, center) = visibleCenter else { return false }
        tool = .none
        let detail = date?.formatted(.dateTime.day().month().year().locale(LanguageSettings.shared.current.locale))
        return await editAndSelect(page: page, failure: L("No se ha podido poner el sello"), reason: Self.cannotAnnotate, { engine in
            let stamp = try Stamp(text, detail: detail, color: color), scale = min(1, size.width * 0.8 / stamp.size.width, size.height * 0.8 / stamp.size.height)
            let w = stamp.size.width * scale, h = stamp.size.height * scale
            let box = CGRect(x: min(max(center.x - w / 2, 0), size.width - w), y: min(max(center.y - h / 2, 0), size.height - h), width: w, height: h)
            return (try await engine.addingStamp(stamp, page: page, in: box), nil)
        }) { $0.lastAnnotation }
    }

    // MARK: Firmar

    /// Pone la firma guardada en la página; si no hay, abre la ventana para crearla.
    func sign() async {
        await finishTextEditing()
        guard canAdd else { return }
        tool = .none
        guard let saved = signatures.load() else { hasSignature = false; isCreatingSignature = true; return }
        await addSignature(saved)
    }

    /// `png`: la firma sobre fondo transparente.
    @discardableResult func addSignature(_ png: Data, saving: Bool = false) async -> Bool {
        if saving {
            do { try signatures.save(png); hasSignature = true } catch { showHint(L("No se ha podido guardar la firma para la próxima vez.")) }
        }
        return await addImage({ try NewImage(data: png) }) { $0.signatureBox(around: $1, page: $2) }
    }

    func forgetSignature() {
        signatures.delete()
        hasSignature = signatures.exists
    }

    // MARK: Escribir texto

    func beginTextEditing(_ session: any TextEditorSession, isNew: Bool = false) {
        textEditor = session
        isEditingText = true
        isAddingText = isNew
    }

    /// Termina de escribir y aplica el cambio. Hay que llamarla antes de guardar, cerrar o cambiar de documento.
    func finishTextEditing(cancel: Bool = false) async {
        isEditingText = false
        isAddingText = false
        await finishDrawing()
        guard let session = textEditor else { await fillTask?.value; return }
        textEditor = nil
        let entry = session.end()
        guard !cancel else { return }
        // Con otro cambio a medias, lo escrito espera su turno: si no, se perdería.
        await finishChange()
        switch entry {
        case .replace(let selection, let text): await replaceText(selection, with: text)
        case .add(let text, let page): await addText(text, page: page)
        case .fill(let field, let text, let file): write(text, in: field, file: file)
        }
        await fillTask?.value
    }

    // MARK: Reconocer texto

    /// Lee las páginas escaneadas elegidas, o todas, y les añade su texto invisible. Se deshace de una vez.
    func recognizeText(inWholeDocument: Bool = false) async {
        await finishTextEditing()
        guard canAdd, recognition == nil else { return }
        let chosen = inWholeDocument ? pages : targets(at: currentPage).map { pages[$0] }, fonts = fonts
        guard !chosen.isEmpty else { return }
        tool = .none
        recognition = (0, 0)
        defer { recognition = nil; recognitionTask = nil }
        await edit(pages: chosen, staying: true, failure: L("No se ha podido reconocer el texto"),
                   reason: L("Este PDF no permite añadir el texto reconocido con seguridad. El documento no ha cambiado.")) { engine in
            let task = Task {
                try await engine.recognizingText(pages: chosen, fonts: fonts) { done, total in
                    await MainActor.run { [weak self] in if self?.recognition != nil { self?.recognition = (done, total) } }
                }
            }
            recognitionTask = task
            let result = try await task.value
            if result.read == 0 { showHint(chosen.count == 1 ? L("Esta página no es un escaneado o ya tiene su texto.") : L("No hay páginas escaneadas sin su texto.")) }
            else if result.found.isEmpty { showHint(L("No se ha encontrado texto que reconocer.")) }
            let count = result.found.count
            return (result.engine, count == 1 ? L("Texto reconocido en 1 página. Ya se puede buscar y copiar.") : L("Texto reconocido en \(count) páginas. Ya se puede buscar y copiar."))
        }
    }

    func cancelRecognition() { recognitionTask?.cancel() }

    /// Texto de las páginas elegidas, en orden de lectura.
    func textOfPages(at position: Int) async -> String {
        guard let document else { return "" }
        var parts: [String] = []
        for page in targets(at: position).map({ pages[$0] }) {
            if let text = try? await document.engine.plainText(page: page), !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: "\n\n")
    }

    func copyText(at position: Int) async {
        await finishTextEditing()
        let text = await textOfPages(at: position)
        guard !text.isEmpty else { showHint(L("Aquí no hay texto que copiar. Si es un escaneado, reconoce antes su texto.")); return }
        Platform.copy(text)
        showHint(L("Texto copiado."))
    }

    // MARK: Formularios

    /// Cierra el campo abierto y aplica lo escrito sin esperar, para seguir enseguida en otro.
    func finishField() {
        guard let session = textEditor else { return }
        textEditor = nil
        isEditingText = false
        isAddingText = false
        if case .fill(let field, let text, let file) = session.end() { write(text, in: field, file: file) }
    }

    private func write(_ text: String, in field: FormField, file: UUID?) {
        guard text != field.shownText else { return }
        fill(field, file: file) { field in [field.options.first { $0.label == text }?.value ?? text] }
    }

    /// Cambia un campo. Los cambios seguidos se aplican en orden; `values` recibe el campo como está al llegar su turno.
    func fill(_ field: FormField, file: UUID? = nil, _ values: @escaping (FormField) -> [String]) {
        guard let file = file ?? document?.fileID else { return }
        let previous = fillTask
        pendingFills += 1
        fillTask = Task {
            await previous?.value
            await apply(field, file: file, values)
            pendingFills -= 1
        }
    }

    private func apply(_ field: FormField, file: UUID, _ values: (FormField) -> [String]) async {
        while isEditing { try? await Task.sleep(for: .milliseconds(20)) }
        guard let document, document.fileID == file, pages.contains(field.page) else { return }
        let found = try? await document.engine.current(field), fonts = fonts, before = revision?.id
        guard revision?.id == before, document === self.document, !isEditing else { return await apply(field, file: file, values) }
        await edit(pages: found?.pages ?? [field.page], staying: true, failure: L("No se ha podido rellenar el campo"),
                   reason: L("Este campo no se puede rellenar con seguridad. El documento no ha cambiado.")) { engine in
            guard let field = found?.field else { throw PDFError.edit("El campo ya no está.") }
            return (try await engine.filling(field, with: values(field), fonts: fonts), nil)
        }
        guard revision?.id != before, !hasExplainedCalculations, await document.engine.calculatesFields, self.document?.fileID == file else { return }
        hasExplainedCalculations = true
        showHint(L("Este formulario calcula algunos campos y PDF Simple no lo hace. Revisa los totales."))
    }

    // MARK: Páginas

    /// Selecciona varias páginas. La que se ve cambia solo si deja de estar entre ellas o es la única.
    func selectPages(_ chosen: Set<Int>) {
        let chosen = chosen.intersection(pages)
        guard !chosen.isEmpty, chosen != selectedPages else { return }
        if chosen.count == 1 || !chosen.contains(pages[currentPage]) {
            let new = chosen.subtracting(selectedPages)
            let candidates = positions(of: new.isEmpty ? chosen : new)
            if let nearest = candidates.min(by: { abs($0 - currentPage) < abs($1 - currentPage) }) { goToPage(nearest) }
        }
        selectedPages = chosen
    }

    private func positions(of chosen: Set<Int>) -> [Int] { pages.indices.filter { chosen.contains(pages[$0]) } }

    /// Páginas a las que afecta una orden dada sobre una: toda la selección, si forma parte de ella.
    /// Las operaciones con páginas usan su posición actual, no la del archivo original.
    func targets(at position: Int) -> [Int] {
        guard pages.indices.contains(position) else { return [] }
        return selectedPages.contains(pages[position]) ? positions(of: selectedPages) : [position]
    }

    func canDeletePages(at position: Int) -> Bool {
        let count = targets(at: position).count
        return count > 0 && count < pageCount && !isEditing
    }

    func deleteCurrentPage() { deletePage(at: currentPage) }

    func deletePage(at position: Int) {
        guard canDeletePages(at: position), let document else { return }
        let targets = Set(targets(at: position))
        commit(newRevision(document, pages.indices.filter { !targets.contains($0) }.map { pages[$0] }), at: targets.min() ?? position)
    }

    /// Las páginas elegidas se mueven juntas: tienen que estar seguidas.
    func canMovePage(from position: Int, by step: Int) -> Bool {
        let targets = targets(at: position)
        guard document != nil, !isEditing, let first = targets.first, let last = targets.last else { return false }
        return last - first + 1 == targets.count && first + step >= 0 && last + step < pageCount
    }

    func movePage(from position: Int, by step: Int) {
        guard step != 0, canMovePage(from: position, by: step) else { return }
        let targets = targets(at: position)
        movePages(from: targets, before: step > 0 ? targets[targets.count - 1] + step + 1 : targets[0] + step)
    }

    /// Lleva una página a otra posición y la deja a la vista.
    func movePage(from position: Int, to target: Int) {
        guard position != target, pages.indices.contains(position), pages.indices.contains(target) else { return }
        movePages(from: [position], before: target > position ? target + 1 : target)
    }

    /// Coloca páginas, juntas y en su orden, delante de la que ocupa `target` (o al final).
    func movePages(from positions: [Int], before target: Int) {
        let positions = Set(positions).filter(pages.indices.contains)
        guard let document, !isEditing, !positions.isEmpty, (0...pageCount).contains(target) else { return }
        let moved = positions.sorted().map { pages[$0] }, start = target - positions.count { $0 < target }
        var next = pages.indices.filter { !positions.contains($0) }.map { pages[$0] }
        next.insert(contentsOf: moved, at: start)
        guard next != pages else { return }
        commit(newRevision(document, next), at: start)
        selectedPages = Set(moved)
    }

    func rotatePage(at position: Int, clockwise: Bool) async {
        guard canRotatePage, pages.indices.contains(position) else { return }
        // Lo que se esté escribiendo pertenece a la página sin girar.
        let chosen = targets(at: position).map { pages[$0] }, file = document?.fileID
        await finishTextEditing()
        guard canRotatePage, document?.fileID == file, chosen.allSatisfy(pages.contains) else { return }
        await edit(pages: chosen, failure: chosen.count > 1 ? L("No se han podido girar las páginas") : L("No se ha podido girar la página"),
                   reason: L("Este PDF no permite girar la página con seguridad. El documento no ha cambiado.")) { engine in
            (try await engine.rotating(pages: chosen, clockwise: clockwise), nil)
        }
    }

    // MARK: Crear con fotos

    /// Foto elegida. Se lee cuando le toca, para no tenerlas todas en memoria.
    struct Photo: Sendable {
        /// nil si solo se conoce su puesto.
        var name: String?
        let load: @Sendable () async -> Data?
    }

    struct PhotoRequest: Identifiable {
        let id = UUID()
        let photos: [Photo]
        /// Donde proponer guardar el PDF.
        let folder: URL
    }

    /// Fotos de archivos, por orden de nombre.
    static func photos(from urls: [URL]) -> [Photo] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.map { url in
            Photo(name: url.lastPathComponent) { await Task.detached(priority: .userInitiated) { try? FileAccess.read(url) }.value }
        }
    }

    /// Pregunta cómo hacer un PDF con las fotos, después de resolver qué pasa con el documento abierto.
    func confirmAndAskAboutPhotos(_ photos: [Photo], folder: URL) async {
        guard !photos.isEmpty, photoProgress == nil, await confirmDiscardingChanges() else { return }
        photoRequest = PhotoRequest(photos: photos, folder: folder)
    }

    /// Abre un PDF nuevo, sin guardar, con una foto por página. Las que no se pueden leer se saltan y se dice cuáles son.
    func createPDF(from request: PhotoRequest, paper: PhotoPaper) async {
        guard photoProgress == nil else { return }
        let task = Task { await makePDF(from: request, paper: paper) }
        photoTask = task
        await task.value
    }

    func cancelPhotos() { photoTask?.cancel() }

    private func makePDF(from request: PhotoRequest, paper: PhotoPaper) async {
        let before = revision?.id, id = openID, total = request.photos.count
        photoProgress = (0, total)
        defer { photoProgress = nil; photoTask = nil }
        var unread: [String] = []
        do {
            let book = try PhotoBook(paper: paper)
            for (index, photo) in request.photos.enumerated() {
                do {
                    guard let data = await photo.load() else { throw PDFError.unreadableImage }
                    try Task.checkCancellation()
                    try await book.add(data)
                } catch PDFError.unreadableImage { unread.append(photo.name ?? "\(index + 1)") }
                try Task.checkCancellation()
                photoProgress?.done = index + 1
            }
            guard unread.count < total else {
                errorTitle = L("No se ha podido crear el PDF")
                errorMessage = L("No se ha podido leer ninguna de las fotos.")
                return
            }
            let engine = try await book.finish()
            try Task.checkCancellation()
            await finishTextEditing()
            // Mientras tanto se ha podido abrir otro archivo o seguir editando el que había.
            guard id == openID else { return }
            if revision?.id != before { guard await confirmDiscardingChanges(), id == openID else { return } }
            openID += 1
            cancelRecognition()
            start(OpenDocument(engine: engine, url: request.folder.appendingPathComponent(L("Fotos") + ".pdf"), isNew: true), isSaved: false)
            openNotice = unread.isEmpty ? nil : OpenNotice(title: L("Faltan fotos"), message:
                L("Estas fotos no se han podido leer y no están en el PDF: \(unread.prefix(10).joined(separator: ", ") + (unread.count > 10 ? "…" : ""))"))
        } catch is CancellationError {
        } catch {
            errorTitle = L("No se ha podido crear el PDF")
            errorMessage = L("Prueba con menos fotos o con otras.")
        }
    }

    /// Pregunta al cerrar algo sin guardar.
    var unsavedQuestion: (title: String, message: String) {
        let name = document?.name ?? ""
        return document?.isNew == true ? (L("¿Quieres guardar «\(name)»?"), L("Si no lo guardas, se perderá. Tus fotos no se modifican."))
            : (L("¿Quieres guardar una copia de «\(name)» con los cambios?"), L("Si no la guardas, los cambios se perderán. El original no se modifica."))
    }
    var savedTitle: String { document?.isNew == true ? L("PDF guardado") : L("Copia guardada") }
    /// Lo que sigue igual después de guardar.
    var untouchedNote: String { document?.isNew == true ? L("Tus fotos no han cambiado.") : L("El original no ha cambiado.") }

    // MARK: Unir

    /// Abre el primero y le añade los demás al final.
    func merge(_ urls: [URL]) async {
        guard let first = urls.first else { return }
        await open(first, adding: Array(urls.dropFirst()))
    }

    /// Añade todas las páginas de otros PDF en una posición; al final, si es nil. Se deshace de una vez.
    @discardableResult func addPages(from urls: [URL], at position: Int? = nil) async -> Bool {
        await finishTextEditing()
        guard !urls.isEmpty, canAdd, !isAddingFiles, let file = document?.fileID else { return false }
        isAddingFiles = true
        defer { isAddingFiles = false }
        // Mientras se pide una contraseña las páginas pueden cambiar de sitio: cuenta la que queda delante.
        let position = min(max(position ?? pageCount, 0), pageCount), previous = position > 0 ? pages[position - 1] : nil
        var others: [PDFEngine] = [], hasSignature = false, hasPassword = false
        for url in urls {
            switch await readForAdding(url) {
            case .success(let other):
                guard document?.fileID == file else { return false }
                guard !other.restrictsEditing else {
                    return cannotAddFile(L("El autor de «\(url.lastPathComponent)» ha restringido su edición, así que no se puede unir a otro. El documento no ha cambiado."))
                }
                hasSignature = hasSignature || other.isSigned
                hasPassword = hasPassword || other.isProtected
                others.append(other)
            case .failure(is CancellationError): return false
            case .failure(let error):
                guard document?.fileID == file else { return false }
                return cannotAddFile(Self.message(for: error, name: url.lastPathComponent) + " " + L("El documento no ha cambiado."))
            }
        }
        guard document?.fileID == file, canAdd else { return false }
        var notes: [String] = []
        if hasSignature { notes.append(L("Las firmas digitales de lo añadido no serán válidas en la copia.")) }
        if hasPassword, document?.engine.isProtected == false { notes.append(L("La copia no tendrá contraseña.")) }
        let note = notes.isEmpty ? nil : notes.joined(separator: " "), before = revision?.id
        let place = previous.map { (pages.firstIndex(of: $0) ?? pageCount - 1) + 1 } ?? 0
        await edit(pages: [], insertingAt: place, failure: L("No se ha podido añadir el PDF"),
                   reason: L("Alguno de los archivos tiene una estructura que no se puede unir con seguridad. El documento no ha cambiado.")) { engine in
            var result = engine
            for other in others { result = try await result.appending(other) }
            return (result, note)
        }
        return revision?.id != before
    }

    private func cannotAddFile(_ message: String) -> Bool {
        errorTitle = L("No se ha podido añadir el PDF")
        errorMessage = message
        return false
    }

    /// Lee un PDF y pide su contraseña las veces que haga falta. Cancelar devuelve CancellationError.
    private func readForAdding(_ url: URL) async -> Result<PDFEngine, any Error> {
        guard let data = await Task.detached(priority: .userInitiated, operation: { try? FileAccess.read(url) }).value else { return .failure(PDFError.damaged) }
        var password: String?
        while true {
            do { return .success(try await PDFEngine(data: data, password: password)) }
            catch let error as PDFError where error == .passwordRequired || error == .wrongPassword {
                password = await withCheckedContinuation { reply in
                    cancelPassword(passwordRequest)
                    passwordRequest = PasswordRequest(data: data, url: url, wasWrong: error == .wrongPassword) { reply.resume(returning: $0) }
                }
                if password == nil { return .failure(CancellationError()) }
            } catch { return .failure(error) }
        }
    }

    func undo() {
        // Los trazos que aún no están en el documento son lo último que se ha hecho.
        if canUndo, let open = drafts.lastIndex(where: \.isOpen) { draftTimer?.cancel(); drafts.remove(at: open); return }
        guard canUndo, let revision, let previous = undoStack.popLast() else { return }
        redoStack.append(revision)
        show(previous, at: firstDifference(previous))
    }

    func redo() {
        guard canRedo, let revision, let next = redoStack.popLast() else { return }
        undoStack.append(revision)
        show(next, at: firstDifference(next))
    }

    /// Página donde se nota el cambio, para enseñarla.
    private func firstDifference(_ other: Revision) -> Int {
        if let moved = movedPage(other) { return moved }
        return zip(pages, other.pages).enumerated().first { position, page in
            page.0 != page.1 || document?.thumbnailKey(page.0) != other.document.thumbnailKey(page.1)
        }?.offset ?? min(pages.count, other.pages.count)
    }

    /// Si la única diferencia es una página cambiada de sitio, su posición en la otra versión.
    private func movedPage(_ other: Revision) -> Int? {
        let different = pages.indices.filter { pages.count == other.pages.count && pages[$0] != other.pages[$0] }
        guard let first = different.first, let last = different.last else { return nil }
        let targets = [(first, last), (last, first)].filter { from, to in
            var moved = pages
            moved.insert(moved.remove(at: from), at: to)
            return moved == other.pages
        }
        // Entre dos páginas vecinas, cualquiera pudo ser la que se movió: mejor la que se está viendo.
        return (targets.first { $0.0 == currentPage } ?? targets.first)?.1
    }

    private func show(_ revision: Revision, at page: Int) {
        self.revision = revision
        selection = nil
        goToPage(page)
    }

    // MARK: Guardar

    /// Guarda una copia en la carpeta. Devuelve si se ha podido.
    @discardableResult func saveCopy(in folder: URL, options: CopyOptions = CopyOptions()) async -> Bool {
        await finishDrawing()
        await finishChange()
        guard let revision, !isSaving, !isEditing else { return false }
        isSaving = true
        defer { isSaving = false }
        let document = revision.document, name = document.name, isNew = document.isNew
        do {
            let data = try await document.engine.export(pages: revision.pages, options: options)
            let url = try await Task.detached { try Self.write(data, name: name, isNew: isNew, in: folder) }.value
            if document.fileID == self.document?.fileID { savedID = revision.id }
            savedNote = Self.note(for: options, before: document.engine.byteCount, after: data.count)
            savedCopy = url
            return true
        } catch {
            errorTitle = L("No se ha podido guardar")
            errorMessage = Self.saveMessage(for: error, folder: folder)
            return false
        }
    }

    /// Un documento nuevo no es copia de nada: lleva su nombre tal cual.
    private nonisolated static func write(_ data: Data, name: String, isNew: Bool, in folder: URL) throws -> URL {
        isNew ? try CopyWriter.write(data, named: (name as NSString).deletingPathExtension, in: folder)
            : try CopyWriter.write(data, copyOf: name, mark: L("editado"), in: folder)
    }

    /// Copia para enviar a otra app. No cuenta como guardar los cambios: nadie asegura que se quede en algún sitio.
    func copyToShare(in folder: URL) async -> URL? {
        await finishTextEditing()
        await finishChange()
        guard let revision, !isSaving, !isEditing else { return nil }
        isSaving = true
        defer { isSaving = false }
        do {
            let data = try await revision.document.engine.export(pages: revision.pages), name = revision.document.name, isNew = revision.document.isNew
            return try await Task.detached { try Self.write(data, name: name, isNew: isNew, in: folder) }.value
        } catch {
            errorTitle = L("No se ha podido preparar la copia")
            errorMessage = Self.saveMessage(for: error, folder: folder)
            return nil
        }
    }

    var canPrint: Bool { document != nil && !isSaving && !isEditing }

    /// PDF para el panel de impresión: el documento entero o, con `position`, esa página o las seleccionadas con ella.
    func dataToPrint(at position: Int? = nil) async -> Data? {
        // Las páginas se eligen antes: lo que se esté escribiendo no cambia cuáles son.
        let chosen = position.map { targets(at: $0).map { pages[$0] } }, file = document?.fileID
        await finishTextEditing()
        await finishChange()
        guard let revision, canPrint, revision.document.fileID == file, chosen?.isEmpty != true else { return nil }
        isSaving = true
        defer { isSaving = false }
        do {
            return try await revision.document.engine.forPrinting(pages: chosen ?? revision.pages)
        } catch {
            errorTitle = L("No se ha podido imprimir")
            errorMessage = revision.document.engine.allowsPrinting ? L("La estructura de este PDF no permite prepararlo para imprimir. El documento no ha cambiado.")
                : L("El autor de este PDF no permite imprimirlo.")
            return nil
        }
    }

    static func fileSize(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

    private static func note(for options: CopyOptions, before: Int, after: Int) -> String? {
        var parts: [String] = []
        if options.size != .same {
            parts.append(after < before ? L("Ocupa \(fileSize(after)); antes, \(fileSize(before)).") : L("No se ha podido reducir más: ya estaba bien comprimido."))
        }
        switch options.protection {
        case .keep: break
        case .password: parts.append(L("Se abre con la contraseña que has elegido."))
        case .none: parts.append(L("Se abre sin contraseña."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Guarda en un PDF nuevo solo unas páginas. No cuenta como guardar los cambios del documento.
    @discardableResult func extractPages(at position: Int, in folder: URL) async -> Bool {
        await finishChange()
        let positions = targets(at: position)
        guard let revision, !positions.isEmpty, !isSaving, !isEditing else { return false }
        isSaving = true
        defer { isSaving = false }
        let document = revision.document, name = CopyWriter.baseName(of: document.name, mark: L("editado")) + " - " + Self.describe(positions)
        do {
            let data = try await document.engine.export(pages: positions.map { revision.pages[$0] })
            savedNote = nil
            savedCopy = try await Task.detached { try CopyWriter.write(data, named: name, in: folder) }.value
            return true
        } catch {
            errorTitle = L("No se han podido extraer las páginas")
            errorMessage = Self.saveMessage(for: error, folder: folder)
            return false
        }
    }

    /// «página 3», «páginas 2-4», «páginas 1, 3-5» o, si son muchos tramos, «12 páginas».
    static func describe(_ positions: [Int]) -> String {
        var runs: [ClosedRange<Int>] = []
        for p in positions.sorted() {
            if let last = runs.last, last.upperBound + 1 == p { runs[runs.count - 1] = last.lowerBound...p } else { runs.append(p...p) }
        }
        if runs.count > 4 { return L("\(positions.count) páginas") }
        let text = runs.map { $0.count == 1 ? "\($0.lowerBound + 1)" : "\($0.lowerBound + 1)-\($0.upperBound + 1)" }
        let list = text.joined(separator: ", ")
        return positions.count == 1 ? L("página \(list)") : L("páginas \(list)")
    }

    var canSplit: Bool { pageCount > 1 && !isSaving && !isEditing }

    /// Reparte todas las páginas, en su orden actual, en archivos de `size` páginas dentro de una carpeta nueva.
    @discardableResult func split(every size: Int, in folder: URL) async -> Bool {
        guard canSplit, let revision, (1..<pageCount).contains(size) else { return false }
        isSaving = true
        defer { isSaving = false; splitProgress = nil; splitTask = nil }
        let base = CopyWriter.baseName(of: revision.document.name, mark: L("editado")), engine = revision.document.engine
        let parts = stride(from: 0, to: revision.pages.count, by: size).map { Array(revision.pages[$0..<min($0 + size, revision.pages.count)]) }
        let digits = String(parts.count).count
        splitProgress = (0, parts.count)
        let task = Task {
            let target = try CopyWriter.makeFolder(named: L("\(base) - dividido"), in: folder)
            var written: [URL] = []
            do {
                // Varias a la vez, pero pocas: cada una necesita memoria para el documento entero.
                try await withThrowingTaskGroup(of: URL.self) { group in
                    var pending = parts.enumerated().makeIterator()
                    func startNext() {
                        guard let (index, pages) = pending.next() else { return }
                        let number = String(index + 1), padded = String(repeating: "0", count: digits - number.count) + number
                        let name = L("\(base) - parte \(padded)")
                        group.addTask {
                            try Task.checkCancellation()
                            return try CopyWriter.write(try await engine.export(pages: pages), named: name, in: target)
                        }
                    }
                    for _ in 0..<4 { startNext() }
                    // Se recogen todas, también si una falla, para poder borrar lo que hayan escrito.
                    var failure: (any Error)?
                    while let result = await group.nextResult() {
                        switch result {
                        case .success(let url):
                            written.append(url)
                            splitProgress?.done = written.count
                            if failure == nil, !Task.isCancelled { startNext() }
                        case .failure(let error): failure = failure ?? error
                        }
                    }
                    if let failure { throw failure }
                    try Task.checkCancellation()
                }
                return target
            } catch {
                // Solo se borra lo que se acaba de crear; rmdir no quita una carpeta con algo más dentro.
                for url in written { unlink(url.path) }
                rmdir(target.path)
                throw error
            }
        }
        splitTask = task
        do {
            let folder = try await task.value
            savedNote = nil
            savedCopy = folder
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorTitle = L("No se ha podido dividir el PDF")
            errorMessage = Self.saveMessage(for: error, folder: folder)
            return false
        }
    }

    func cancelSplit() { splitTask?.cancel() }

    private static func saveMessage(for error: Error, folder: URL) -> String {
        let folder = folder.lastPathComponent
        return switch (error as? POSIXError)?.code ?? (error as NSError).underlyingErrors.lazy.compactMap({ ($0 as? POSIXError)?.code }).first {
        case .EACCES?, .EPERM?, .EROFS?: L("No tienes permiso para guardar en «\(folder)». Elige otra carpeta.")
        case .ENOSPC?: L("No hay espacio suficiente en el disco de «\(folder)».")
        default: L("No se ha podido guardar la copia en «\(folder)». El original sigue intacto.")
        }
    }

    // MARK: Navegación y zoom

    func goToPage(_ page: Int) {
        guard pageCount > 0 else { return }
        let target = min(max(page, 0), pageCount - 1)
        if target != currentPage { selection = nil }
        currentPage = target
        selectedPages = [pages[target]]
    }

    // MARK: Leer

    /// Posiciones de las páginas que se ven a la vez.
    var spread: Range<Int> { Self.spread(at: currentPage, of: pageCount, isDouble: isReading && showsTwoPages, coverAlone: showsCoverAlone) }

    nonisolated static func spread(at position: Int, of count: Int, isDouble: Bool, coverAlone: Bool) -> Range<Int> {
        guard position >= 0, position < count else { return 0..<0 }
        guard isDouble else { return position..<position + 1 }
        if coverAlone, position == 0 { return 0..<1 }
        let first = coverAlone ? (position - 1) / 2 * 2 + 1 : position / 2 * 2
        return first..<min(first + 2, count)
    }

    /// Pasa a las páginas siguientes (1) o a las anteriores (-1).
    func turnPage(_ step: Int) {
        guard step > 0 ? canGoForward : canGoBack else { return }
        goToPage(step > 0 ? spread.upperBound : spread.lowerBound - 1)
        goToPage(spread.lowerBound)
    }

    var pageStatus: String {
        let shown = spread
        return shown.count > 1 ? L("\(shown.lowerBound + 1)–\(shown.upperBound) de \(pageCount)") : L("\(currentPage + 1) de \(pageCount)")
    }
    /// Lo mismo, para VoiceOver.
    var spokenPageStatus: String {
        let shown = spread
        return shown.count > 1 ? L("Páginas \(shown.lowerBound + 1) y \(shown.upperBound) de \(pageCount)") : L("Página \(currentPage + 1) de \(pageCount)")
    }

    func setReading(_ reading: Bool) async {
        guard reading else { isReading = false; return }
        await finishTextEditing()
        guard document != nil else { return }
        tool = .none
        selection = nil
        isReading = true
    }

    /// Sigue un enlace o una entrada del índice.
    func follow(_ target: LinkTarget) {
        switch target {
        case .web(let url): linkToOpen = url
        case .page(let page):
            guard let position = pages.firstIndex(of: page) else { showHint(L("Esa página ya no está en el documento.")); return }
            guard !spread.contains(position) else { goToPage(position); return }
            if pages.indices.contains(currentPage) { origins.append(pages[currentPage]) }
            goToPage(position)
        }
    }

    /// Posición a la que se vuelve; nil si no se ha seguido ningún enlace o ya está a la vista.
    var returnPosition: Int? { origins.last.flatMap(pages.firstIndex).flatMap { spread.contains($0) ? nil : $0 } }
    func goBackFromLink() {
        guard let position = returnPosition else { return }
        origins.removeLast()
        goToPage(position)
    }

    func zoomIn() { setScale(currentScale * 1.25) }
    func zoomOut() { setScale(currentScale / 1.25) }
    /// `visibleScale` llega con retraso: con pulsaciones rápidas manda el zoom ya pedido.
    private var currentScale: CGFloat { if case .scale(let scale) = zoom { scale } else { visibleScale } }
    func setScale(_ scale: CGFloat) {
        zoom = .scale(min(max(scale, Self.zoomRange.lowerBound), Self.zoomRange.upperBound))
    }
}
