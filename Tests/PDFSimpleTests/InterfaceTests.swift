#if os(macOS)
import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import PDFSimple

@MainActor @Suite struct InterfaceTests {
    /// Cambiar a un PDF con más páginas llegó a cerrar la app: la lista mezclaba un documento con las páginas del otro.
    @Test func switchingDocumentsKeepsViewsConsistent() async throws {
        let model = EditorModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        for pages in [3, 40, 2, 60] {
            await model.open(try tempFile(makePDF(pages: pages), "\(pages).pdf"))
            #expect(model.pageCount == pages)
            try await settle(window)
            model.goToPage(pages - 1)
            try await settle(window)
            model.deleteCurrentPage()
            try await settle(window)
            model.undo()
            try await settle(window)
            #expect(model.pageCount == pages)
        }
        model.close()
        try await settle(window)
    }

    /// El panel de impresión se abre sobre la ventana, y cerrarlo no cambia el documento.
    @Test func opensThePrintPanel() async throws {
        let model = EditorModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        await model.open(try tempFile(makePDF(pages: 3), "imprimir.pdf"))
        await model.printPages(on: window)
        for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
        let panel = try #require(window.attachedSheet)
        window.endSheet(panel, returnCode: .cancel)
        try await settle(window)
        #expect(model.pageCount == 3 && !model.hasUnsavedChanges && model.canPrint && model.errorMessage == nil)
    }

    /// Las fotos elegidas abren la pregunta, y al crearlo aparece el PDF en la ventana.
    @Test func asksAboutThePhotos() async throws {
        let model = EditorModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        try await settle(window)
        await model.confirmAndAskAboutPhotos([try tempFile(picture(.png), "b.png"), try tempFile(picture(.heic), "a.heic")])
        let request = try #require(model.photoRequest)
        #expect(request.photos.map(\.name) == ["a.heic", "b.png"])
        for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(window.attachedSheet != nil)
        model.photoRequest = nil
        for _ in 0..<200 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(window.attachedSheet == nil && model.document == nil)
        await model.createPDF(from: request, paper: .letter)
        try await settle(window)
        #expect(model.pageCount == 2 && window.title == "Fotos.pdf")
        model.close()
    }

    /// Pasa a leer, a dos páginas y a otro documento con la ventana abierta.
    @Test func readsInTheWindow() async throws {
        let settings = try #require(UserDefaults(suiteName: "local.pdfsimple.tests." + UUID().uuidString)), model = EditorModel(settings: settings)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        await model.open(try tempFile(bookPDF(), "libro.pdf"))
        await model.setReading(true)
        try await settle(window)
        func reader() -> ReaderScrollView? {
            func find(_ view: NSView) -> ReaderScrollView? { view as? ReaderScrollView ?? view.subviews.lazy.compactMap(find).first }
            return window.contentView.flatMap(find)
        }
        let single = try #require(reader()).documentView?.frame.size
        #expect(single == CGSize(width: 200, height: 300))
        model.showsTwoPages = true
        model.turnPage(1)
        try await settle(window)
        #expect(reader()?.documentView?.frame.size == CGSize(width: 400, height: 300))
        // Caben enteras en la ventana.
        let scroll = try #require(reader())
        #expect(scroll.documentVisibleRect.contains(CGRect(x: 0, y: 0, width: 400, height: 300)))
        await model.open(try tempFile(makePDF(pages: 1), "corto.pdf"))
        try await settle(window)
        await model.setReading(false)
        try await settle(window)
        #expect(reader() == nil)
        model.close()
    }

    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<3 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
#endif
