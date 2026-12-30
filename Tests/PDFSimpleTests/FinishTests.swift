#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Página escaneada: una imagen que la ocupa entera, con el texto reconocido invisible encima.
private func scannedPDF(visibleText: Bool = false) -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
        "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 200]/Contents 4 0 R/Resources<<\(helvetica)/XObject<</X 5 0 R>>>>>>",
        rawStream("q 300 0 0 200 0 0 cm /X Do Q BT 3 Tr /F 12 Tf 20 100 Td (RECONOCIDO) Tj ET" + (visibleText ? " BT 0 Tr /F 12 Tf 20 50 Td (Visible) Tj ET" : "")),
        rawStream("ESCANEOSECRETO16", "/Type/XObject/Subtype/Image/Width 4/Height 4/BitsPerComponent 8/ColorSpace/DeviceGray"),
    ])
}

/// PDF con un campo de firma, firmado o vacío.
private func signaturePDF(signed: Bool) -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R/AcroForm<</SigFlags 3/Fields[4 0 R]>>>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
        "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 200]/Annots[4 0 R]>>",
        "<</Type/Annot/Subtype/Widget/FT/Sig/T(Firma)/Rect[0 0 0 0]\(signed ? "/V 5 0 R" : "")>>",
        "<</Type/Sig/Filter/Adobe.PPKLite/SubFilter/adbe.pkcs7.detached/ByteRange[0 1 2 3]/Contents<30820102>>>",
    ])
}

private func kinds(_ engine: PDFEngine) async throws -> [PageElement.Kind] { try await engine.elements(page: 0).items.map(\.kind) }

@MainActor @Suite struct FinishTests {
    @Test func signedFilesAreAnnounced() async throws {
        let model = EditorModel()
        await model.open(try tempFile(signaturePDF(signed: true), "firmado.pdf"))
        #expect(model.openNotice?.title == "PDF firmado")
        await model.open(try tempFile(signaturePDF(signed: false), "sin firmar.pdf"))
        #expect(model.document?.name == "sin firmar.pdf" && model.openNotice == nil)
    }

    @Test func scannedPagesAreRecognized() async throws {
        let scan = try await PDFEngine(data: scannedPDF()).elements(page: 0)
        #expect(scan.isPicture && scan.items.map(\.kind) == [.image])
        let mixed = try await PDFEngine(data: scannedPDF(visibleText: true)).elements(page: 0)
        #expect(!mixed.isPicture && Set(mixed.items.map(\.kind.name)) == ["texto", "imagen"])
        #expect(try await !PDFEngine(data: elementsPDF()).elements(page: 0).isPicture)
        #expect(try await !PDFEngine(data: makePDF()).elements(page: 0).isPicture)
    }

    /// Borrar o reemplazar un escaneo quita también su texto invisible, y solo ese.
    @Test func hiddenTextGoesWithTheImage() async throws {
        let engine = try await PDFEngine(data: scannedPDF(visibleText: true))
        let image = try #require(try await engine.elements(page: 0).items.first { $0.kind == .image })
        #expect(everything(in: try await engine.export(pages: [0])).contains("RECONOCIDO"))
        let deleted = try await engine.deleting(image, page: 0)
        let replaced = try await engine.replacingImage(image, page: 0, with: NewImage(data: picture(.png)))
        for result in [deleted, replaced] {
            let text = everything(in: try await result.export(pages: [0]))
            #expect(!text.contains("RECONOCIDO") && !text.contains("ESCANEOSECRETO") && text.contains("Visible"))
        }
        #expect(try await kinds(deleted) == [.text("Visible")])
    }

    @Test func licensesAreFound() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, text) in [("Licenses/PDFium/zlib.txt", "z"), ("Licenses/PDFium/pdfium.txt", "p"), ("Licenses/QPDF/qpdf.txt", "q"), ("Fonts/LICENSE", "f")] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        #expect(License.all(in: root).map(\.name) == ["PDFium", "qpdf", "Fuentes Liberation", "zlib"])
    }

    #if os(macOS)
    /// VoiceOver encuentra cada texto e imagen, en orden de lectura, y puede actuar sobre ellos.
    @Test func voiceOverSeesTheElements() async throws {
        let model = EditorModel()
        await model.open(try tempFile(elementsPDF(), "doc.pdf"))
        let view = PageView(model: model)
        view.setFrameSize(CGSize(width: 300, height: 200))
        view.elements = try await model.document?.elements(0)
        let children = try #require(view.accessibilityChildren() as? [ElementAccessibility])
        #expect(children.map { $0.accessibilityValue() as? String ?? $0.accessibilityLabel() } == ["SECRETO uno", "columna", "queda", "Imagen"])
        #expect(children[0].accessibilityCustomActions()?.map(\.name) == ["Editar", "Duplicar", "Borrar"])
        #expect(children[3].accessibilityCustomActions()?.map(\.name) == ["Reemplazar", "Ampliar", "Reducir", "Duplicar", "Borrar"])
        #expect(children[3].accessibilityPerformPress() && model.selection?.element.kind == .image)
        // El sitio que anuncia en pantalla y la selección salen de la vista, que es del hilo principal.
        #expect(children[3].accessibilityFrame() == .zero)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        #expect(children[3].accessibilityFrame() == window.convertToScreen(view.convert(children[3].element.bounds, to: nil)))
        #expect(children[3].accessibilityFrame().width > 0)
        view.selected = children[3].element
        #expect(children[3].isAccessibilitySelected() && !children[0].isAccessibilitySelected())
        let before = try #require(model.selection).element.bounds
        let shrink = try #require(children[3].accessibilityCustomActions()?[2].handler)
        #expect(shrink())
        for _ in 0..<100 where model.isEditing || !model.canUndo || model.selection == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(abs(try #require(model.selection).element.bounds.width - before.width * 0.9) < 0.1)
    }
    #endif

    /// Comprobación final de la guía: cambiar, borrar, reemplazar, borrar página, deshacer, rehacer y guardar.
    @Test func wholeWorkflow() async throws {
        let original = elementsPDF(), model = EditorModel(fonts: testFonts), url = try tempFile(original, "factura.pdf")
        await model.open(url)
        func pick(_ match: (PageElement.Kind) -> Bool) async throws {
            model.select(try #require(try await model.document?.elements(0).items.first { match($0.kind) }))
        }
        try await pick { $0 == .text("queda") }
        await model.replaceText(try #require(model.selection), with: "Total: 25 €")
        try await pick { $0 == .text("SECRETO uno") }
        await model.deleteSelection()
        try await pick { $0 == .image }
        #expect(await model.replaceImage(with: try tempFile(picture(.jpeg), "logo.jpg")))
        model.goToPage(1)
        model.deleteCurrentPage()
        var steps = 0
        while model.canUndo { model.undo(); steps += 1 }
        #expect(steps == 4 && !model.hasUnsavedChanges && model.pageCount == 2)
        while model.canRedo { model.redo() }
        #expect(await model.saveCopy(in: url.deletingLastPathComponent()))
        let copy = try Data(contentsOf: #require(model.savedCopy)), text = everything(in: copy)
        let shown = try #require(PDFDocument(data: copy))
        #expect(shown.pageCount == 1 && shown.string?.contains("Total: 25 €") == true && shown.string?.contains("columna") == true)
        for gone in ["SECRETO", "queda", "IMAGENSECRETA", "FOTO", "segunda"] { #expect(!text.contains(gone), "\(gone)") }
        #expect(try Data(contentsOf: url) == original)
    }
}
