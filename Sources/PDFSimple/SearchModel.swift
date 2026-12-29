import Foundation
import Observation
import PDFEngine

/// Búsqueda en el documento abierto. Los resultados siguen el orden actual de las páginas.
@MainActor @Observable final class SearchModel {
    struct Result: Equatable {
        /// Posición de la página en el archivo original.
        let page: Int
        let match: PageText.Match
    }

    var query = "" { didSet { if query != oldValue { restart(isNew: true) } } }
    private(set) var isVisible = false
    /// Cambia cada vez que se pide escribir en el campo.
    private(set) var focusRequests = 0
    private(set) var results: [Result] = []
    private(set) var current: Int?
    private(set) var isRunning = false
    /// Ninguna página tiene texto: seguramente es un escaneado.
    private(set) var hasNoText = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var document: OpenDocument?
    @ObservationIgnored private var pages: [Int] = []
    /// Enseña una página, por su posición actual.
    @ObservationIgnored var showPage: (Int) -> Void = { _ in }
    @ObservationIgnored var visiblePage: () -> Int = { 0 }

    var currentResult: Result? { current.flatMap { results.indices.contains($0) ? results[$0] : nil } }

    var status: String? {
        guard isVisible, !query.allSatisfy(\.isWhitespace) else { return nil }
        if results.isEmpty { return isRunning ? L("Buscando…") : hasNoText ? L("Este PDF no tiene texto que buscar") : L("Sin resultados") }
        return if let current { L("\(current + 1) de \(results.count)") } else { results.count == 1 ? L("1 resultado") : L("\(results.count) resultados") }
    }

    func matches(on page: Int) -> [PageText.Match] { isVisible ? results.filter { $0.page == page }.map(\.match) : [] }

    func open() {
        focusRequests += 1
        guard !isVisible else { return }
        isVisible = true
        restart(isNew: true)
    }

    func close() {
        isVisible = false
        task?.cancel()
        isRunning = false
        results = []
        current = nil
    }

    /// El documento o sus páginas han cambiado.
    func update(_ document: OpenDocument?, pages: [Int]) {
        let isNew = document?.fileID != self.document?.fileID
        self.document = document
        self.pages = pages
        if document == nil { close(); query = "" } else { restart(isNew: isNew) }
    }

    private func restart(isNew: Bool) {
        task?.cancel()
        isRunning = false
        guard isVisible, let document, !query.allSatisfy(\.isWhitespace) else { results = []; current = nil; return }
        isRunning = true
        let query = query, pages = pages, previous = isNew ? nil : currentResult
        // Al editar se sustituyen todos a la vez: los anteriores siguen a la vista mientras tanto.
        if isNew { results = []; current = nil }
        task = Task {
            // Agrupa las letras que se escriben seguidas.
            if isNew { try? await Task.sleep(for: .milliseconds(150)) }
            var found: [Result] = [], hasText = false
            let start = visiblePage()
            for (position, page) in pages.enumerated() {
                guard !Task.isCancelled else { return }
                let text = try? await document.text(page)
                guard !Task.isCancelled else { return }
                hasText = hasText || text?.isEmpty == false
                let new = (text?.matches(of: query) ?? []).map { Result(page: page, match: $0) }
                guard !new.isEmpty else { continue }
                found += new
                if isNew {
                    results = found
                    // Primer resultado desde la página que se está viendo.
                    if current == nil, position >= start { select(found.count - new.count) }
                }
            }
            results = found
            hasNoText = !hasText
            isRunning = false
            if isNew { if current == nil, !found.isEmpty { select(0) } }
            else { current = previous.flatMap(found.firstIndex) }
        }
    }

    private func select(_ index: Int) {
        current = index
        if let position = pages.firstIndex(of: results[index].page) { showPage(position) }
    }

    /// Resultado siguiente o anterior; desde el último se vuelve al primero.
    func step(_ step: Int) {
        guard isVisible, !results.isEmpty else { return }
        let visible = visiblePage()
        // Si se ha pasado a otra página, se sigue desde ella.
        if let currentResult, pages.indices.contains(visible), currentResult.page == pages[visible], let current {
            let next = current + step
            // Mientras se busca, aún pueden aparecer más al final.
            if isRunning, !results.indices.contains(next) { return }
            select((next + results.count) % results.count)
            return
        }
        let positions = Dictionary(pages.enumerated().map { ($1, $0) }) { first, _ in first }
        func position(_ i: Int) -> Int { positions[results[i].page] ?? 0 }
        select(step > 0 ? results.indices.first { position($0) >= visible } ?? 0
                        : results.indices.last { position($0) <= visible } ?? results.count - 1)
    }
}
