import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Archivos poco habituales que la app tiene que tratar bien.
struct UnusualFileTests {
    /// Los nombres de un PDF pueden no estar en UTF-8: «Männlich» en Latin-1 o una fuente japonesa en Shift-JIS.
    private func oldNames() -> Data {
        rawPDF(["<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[4 0 R 5 0 R]/DA(/F 10 Tf 0 g)/DR<</Font<</F 6 0 R>>>>>>>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 300]>>",
                "<</Type/Page/Parent 2 0 R/Annots[4 0 R 5 0 R]>>",
                "<</Type/Annot/Subtype/Widget/FT/Tx/T(nombre)/Rect[10 10 200 30]/DA(/F 10 Tf 0 g)>>",
                "<</Type/Annot/Subtype/Widget/FT/Btn/T(sexo)/Rect[10 50 30 70]/AS/Off/AP<</N<</M#E4nnlich 7 0 R/Off 7 0 R>>>>>>",
                "<</Type/Font/Subtype/TrueType/BaseFont/#82l#82r#83S#83V#83b#83N>>", rawStream("", "/Type/XObject/Subtype/Form/BBox[0 0 20 20]")])
    }

    @Test func formWithNamesInOldEncodings() async throws {
        let engine = try await PDFEngine(data: oldNames()), fields = try await engine.form().fields
        #expect(fields.map(\.name) == ["nombre", "sexo"])
        let box = try #require(fields.last)
        let filled = try await engine.filling(box, with: [box.state], fonts: testFonts)
        let isOn = try await filled.form().fields.last?.isOn
        #expect(isOn == true)
        let copy = try await filled.export(pages: [0])
        #expect(copy.range(of: Data("/AS /M#e4nnlich".utf8)) != nil)
        #expect(PDFDocument(data: copy)?.page(at: 0)?.annotations.last?.buttonWidgetState == .onState)
    }

    /// Dos páginas con la misma lista de anotaciones: borrar una no se las quita a la otra.
    @Test func annotationsSharedWithADeletedPage() async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[6 0 R]>>>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 300]>>",
            "<</Type/Page/Parent 2 0 R/Annots 5 0 R>>", "<</Type/Page/Parent 2 0 R/Annots 5 0 R>>", "[6 0 R 7 0 R]",
            "<</Type/Annot/Subtype/Widget/FT/Tx/T(campo)/V(valor)/Rect[10 10 200 30]/DA(/Helv 10 Tf 0 g)>>",
            "<</Type/Annot/Subtype/Link/Rect[10 50 100 70]/A<</S/URI/URI(https://example.com)>>>>"]))
        let copy = try await engine.export(pages: [1])
        #expect(PDFDocument(data: copy)?.page(at: 0)?.annotations.count == 2)
        let fields = try await PDFEngine(data: copy).form().fields
        #expect(fields.map(\.name) == ["campo"])
    }

    /// El texto de accesibilidad puede estar en un elemento que no dice su página: la dicen sus hijos.
    @Test func hiddenTextOfDeletedPages() async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R/MarkInfo<</Marked true>>/StructTreeRoot 5 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 300]>>",
            "<</Type/Page/Parent 2 0 R/StructParents 0>>", "<</Type/Page/Parent 2 0 R/StructParents 1>>", "<</Type/StructTreeRoot/K 6 0 R>>",
            "<</Type/StructElem/S/Document/P 5 0 R/T(titulo-queda)/K[7 0 R 8 0 R 9 0 R 11 0 R]>>",
            "<</Type/StructElem/S/P/P 6 0 R/ActualText(SECRETO-hijo)/K[<</Type/MCR/Pg 3 0 R/MCID 0>>]>>",
            "<</Type/StructElem/S/P/P 6 0 R/ActualText(texto-queda)/K[<</Type/MCR/Pg 4 0 R/MCID 0>>]>>",
            "<</Type/StructElem/S/Sect/P 6 0 R/Alt(SECRETO-nieto)/T(SECRETO-titulo)/K 10 0 R>>", "<</Type/StructElem/S/P/P 9 0 R/Pg 3 0 R/K 1/E(SECRETO-propio)>>",
            "<</Type/StructElem/S/P/P 6 0 R/Alt(SECRETO-ambas)/K[<</Type/MCR/Pg 3 0 R/MCID 2>><</Type/MCR/Pg 4 0 R/MCID 1>>]>>"]))
        let copy = try await engine.export(pages: [1]), all = String(decoding: copy, as: UTF8.self)
        for secret in ["hijo", "nieto", "propio", "ambas", "titulo"] { #expect(!all.contains("SECRETO-\(secret)")) }
        #expect(all.contains("texto-queda") && all.contains("titulo-queda"))
    }

    /// Quitar un marcador que estaba dentro de otro cambia el recuento de los de arriba.
    @Test func outlineCountsAfterDeleting() async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R/Outlines 5 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 300]>>",
            "<</Type/Page/Parent 2 0 R>>", "<</Type/Page/Parent 2 0 R>>", "<</Type/Outlines/First 6 0 R/Last 6 0 R/Count 3>>",
            "<</Title(uno)/Parent 5 0 R/Dest[4 0 R/Fit]/First 7 0 R/Last 8 0 R/Count 2>>",
            "<</Title(dos)/Parent 6 0 R/Dest[3 0 R/Fit]/Next 8 0 R>>", "<</Title(tres)/Parent 6 0 R/Dest[4 0 R/Fit]/Prev 7 0 R>>"]))
        let copy = try await engine.export(pages: [1]), pdf = try #require(CGPDFDocument(CGDataProvider(data: copy as CFData)!)), root = try #require(pdf.catalog)
        var outlines: CGPDFDictionaryRef?, count = 0
        #expect(CGPDFDictionaryGetDictionary(root, "Outlines", &outlines))
        #expect(CGPDFDictionaryGetInteger(try #require(outlines), "Count", &count) && count == 2)
        withExtendedLifetime(pdf) {}
    }

    /// Páginas de un tamaño disparatado: se ven o dan un error, pero no cierran la app.
    @Test(arguments: ["0 0 100000000 100000000", "0 0 1000000000000 1", "0 0 30000000 200", "0 0 0.001 0.001"]) func hugePages(box: String) async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[\(box)]>>", "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<<\(helvetica)>>>>",
            rawStream("BT /F 20 Tf 10 10 Td (hola) Tj ET")]))
        for scale in [0.01, 1, 5.0] { _ = try? await engine.render(page: 0, scale: scale) }
        let size = try #require(engine.pageSizes.first)
        _ = try? await engine.render(page: 0, scale: 4, area: CGRect(x: size.width / 2, y: size.height / 2, width: 100, height: 100))
        _ = try? await engine.elements(page: 0)
        _ = try? await engine.links(page: 0)
        _ = try? await engine.span(from: .zero, to: CGPoint(x: 100, y: 100), page: 0)
    }
}

@MainActor struct RecoveryLeftoverTests {
    private func edited() async throws -> (EditorModel, RecoveryStore, URL) {
        let file = try tempFile(makePDF(pages: 2), "a.pdf"), folder = file.deletingLastPathComponent(), model = EditorModel()
        await model.open(file)
        model.deletePage(at: 0)
        let store = RecoveryStore(folder: folder.appendingPathComponent("Recuperación"))
        await model.keepRecovery(in: store)
        #expect(store.load() != nil)
        return (model, store, folder)
    }

    /// Lo guardado o descartado no puede volver a ofrecerse si la app se cierra de golpe después.
    @Test func resolvedChangesAreForgottenAtOnce() async throws {
        let (saved, store, folder) = try await edited()
        #expect(await saved.saveCopy(in: folder))
        #expect(store.load() == nil)
        let (other, second, place) = try await edited()
        await other.open(place.appendingPathComponent("a.pdf"))
        #expect(second.load() == nil)
        // Y lo que se cambie después se vuelve a conservar.
        other.deletePage(at: 1)
        await other.keepRecovery(in: second)
        #expect(second.load() != nil)
    }

    /// También si hubo que escribir la contraseña de lo recuperado.
    @Test func recoveredWithPasswordAndSaved() async throws {
        let folder = try tempFile(Data(), "x").deletingLastPathComponent(), store = RecoveryStore(folder: folder.appendingPathComponent("Recuperación")), model = EditorModel()
        try store.save(makePDF(pages: 2, password: "clave"), name: "cerrado.pdf")
        await model.recover(from: store)
        #expect(store.load() != nil)
        await model.submitPassword("clave", for: try #require(model.passwordRequest))
        #expect(model.hasUnsavedChanges && store.load() != nil)
        #expect(await model.saveCopy(in: folder))
        #expect(store.load() == nil)
    }

    @Test func hiddenFileNames() throws {
        let store = RecoveryStore(folder: try tempFile(Data(), "x").deletingLastPathComponent().appendingPathComponent("Recuperación"))
        try store.save(Data("a".utf8), name: ".oculto.pdf")
        #expect(store.load()?.data == Data("a".utf8))
    }

    /// Un nombre tan largo que no admite « - editado».
    @Test(arguments: [String(repeating: "n", count: 249), String(repeating: "名", count: 83)]) func longFileNames(name: String) async throws {
        let file = try tempFile(makePDF(pages: 2), name + ".pdf"), model = EditorModel()
        await model.open(file)
        model.deletePage(at: 0)
        #expect(await model.saveCopy(in: file.deletingLastPathComponent()))
        #expect(model.errorMessage == nil)
    }
}
