import AppKit
import CPDFium
import PDFKit
import Testing
@testable import Phase0

/// PDF que vienen con macOS, de programas distintos. Se omiten si no existen.
let realFiles = [
    "/usr/share/doc/bash/bash.pdf",
    "/usr/share/doc/bash/bashref.pdf",
    "/usr/share/doc/bash/builtins.pdf",
    "/usr/share/doc/bash/article.pdf",
    "/usr/share/cups/ipptool/document-a4.pdf",  // comprimido con gzip
    "/Library/Documentation/License.lpdf/Contents/Resources/French.lproj/License.pdf",
    "/Library/Developer/CommandLineTools/Library/Developer/Acknowledgments.pdf",
    "/System/Applications/Freeform.app/Contents/Resources/Apple Creator Studio License Agreement.pdf",
    "/System/Library/PrivateFrameworks/PassKitMacHelper.framework/Versions/A/Resources/DailyCashIcon.pdf",
    "/System/Library/PrivateFrameworks/PassKitMacHelper.framework/Versions/A/Resources/CashBackIcon.pdf",
    "/System/Applications/QuickTime Player.app/Contents/Resources/RecordingControls_Stop_StatusItem_Template.pdf",
].enumerated().filter { FileManager.default.fileExists(atPath: $1) && $0 % shard.of == shard.index }.map(\.element)

/// PHASE0_SHARD="i/n" ejecuta una parte de los archivos, para repartirlos entre procesos.
let shard: (index: Int, of: Int) = {
    let v = (ProcessInfo.processInfo.environment["PHASE0_SHARD"] ?? "").split(separator: "/").compactMap { Int($0) }
    return v.count == 2 && v[1] > 0 ? (v[0], v[1]) : (0, 1)
}()

func load(_ path: String) throws -> Data {
    let d = try Data(contentsOf: URL(fileURLWithPath: path))
    guard d.starts(with: [0x1f, 0x8b]) else { return d }
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
    p.arguments = ["-c", path]
    p.standardOutput = pipe
    try p.run()
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return out
}

/// Porcentaje de píxeles distintos fuera de las cajas (puntos PDF, con margen de 4).
func diffOutside(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, _ boxes: [CGRect], origin: CGPoint) -> Double {
    guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, a.bytesPerRow == b.bytesPerRow,
          let pa = a.bitmapData, let pb = b.bitmapData else { return 100 }
    let rs = boxes.map { $0.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -4, dy: -4) }
    var n = 0
    for y in 0..<a.pixelsHigh {
        let ra = pa + y * a.bytesPerRow, rb = pb + y * a.bytesPerRow
        if memcmp(ra, rb, a.pixelsWide * 4) == 0 { continue }
        for x in 0..<a.pixelsWide {
            let i = x * 4
            if abs(Int(ra[i]) - Int(rb[i])) <= 32, abs(Int(ra[i+1]) - Int(rb[i+1])) <= 32, abs(Int(ra[i+2]) - Int(rb[i+2])) <= 32 { continue }
            if rs.contains(where: { $0.contains(CGPoint(x: Double(x) / 2, y: Double(a.pixelsHigh - y) / 2)) }) { continue }
            n += 1
        }
    }
    return 100 * Double(n) / Double(a.pixelsWide * a.pixelsHigh)
}

struct Item: Equatable {
    var text: String, box: CGRect
    static func == (a: Item, b: Item) -> Bool {
        a.text.trimmed == b.text.trimmed && abs(a.box.minX - b.box.minX) < 0.1 && abs(a.box.minY - b.box.minY) < 0.1
            && abs(a.box.maxX - b.box.maxX) < 0.1 && abs(a.box.maxY - b.box.maxY) < 0.1
    }
}

extension String {
    /// PDFium añade espacios al final según lo cerca que esté el texto vecino.
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Lo que ve PDFium en una página, sin modificarla.
func inspect(_ data: Data, _ i: Int) throws -> (texts: [Item], images: [Item], forms: Int) {
    let doc = try Doc(data)
    let p = try #require(FPDF_LoadPage(doc.doc, Int32(i)))
    defer { FPDF_ClosePage(p) }
    let page = Page(doc: doc.doc, page: p)
    func item(_ o: FPDF_PAGEOBJECT, _ s: String) -> Item {
        var (l, b, r, t): (Float, Float, Float, Float) = (0, 0, 0, 0)
        FPDFPageObj_GetBounds(o, &l, &b, &r, &t)
        return Item(text: s, box: CGRect(x: Double(l), y: Double(b), width: Double(r - l), height: Double(t - b)))
    }
    return (page.texts.map { item($0, page.string($0)) }, page.images.map { item($0, "") }, page.forms.count)
}

extension Phase0Tests {
    @Test(arguments: realFiles) func surgical(path: String) throws {
        let name = String(URL(fileURLWithPath: path).lastPathComponent.prefix(16))
        let original = try load(path)
        let kit = try #require(PDFDocument(data: original))
        let font = try Data(contentsOf: arial)
        var edits = 0, images = 0, mismatched = 0, refused: [String: Int] = [:], worst = 0.0, bad: [String] = [], forms = 0, detected = 0, unseen: [String] = []
        let pages = Set([0, 1, 2, kit.pageCount / 2, kit.pageCount - 1]).filter { $0 >= 0 && $0 < kit.pageCount }.sorted()
        for n in pages {
            let before = try inspect(original, n)
            forms += before.forms
            let c = try Surgeon.count(original, page: n)
            // Sin correspondencia 1 a 1 entre PDFium y qpdf no se puede saber qué instrucción tocar.
            if c.texts != before.texts.count || c.images != before.images.count {
                mismatched += 1
                print("MISMATCH \(name) p\(n): textos \(c.texts)/\(before.texts.count) imgs \(c.images)/\(before.images.count)")
                continue
            }
            let base = bitmap(original, page: n), origin = kit.page(at: n)!.bounds(for: .mediaBox).origin
            func judge(_ what: String, _ out: Data, _ boxes: [CGRect]) throws {
                #expect(PDFDocument(data: out)?.pageCount == kit.pageCount)
                let d = diffOutside(base, bitmap(out, page: n), boxes, origin: origin)
                worst = max(worst, d)
                // Control: sin excluir la zona editada, el cambio debe detectarse.
                if diffOutside(base, bitmap(out, page: n), [], origin: origin) > 0 { detected += 1 } else { unseen.append("\(what) p\(n)") }
                if d >= 0.1 { bad.append("\(what) p\(n) diff \(d)") }
            }
            let candidates = before.texts.indices.filter { before.texts[$0].text.contains { !$0.isWhitespace } }
            let picks = Set([1, 3, 5].compactMap { candidates.isEmpty ? nil : candidates[candidates.count * $0 / 6] }).sorted()
            for t in picks {
                do {
                    let del = try Surgeon.deleteText(original, page: n, index: t)
                    var expected = before.texts
                    expected.remove(at: t)
                    if try inspect(del, n).texts != expected { bad.append("borrar p\(n) #\(t): cambian otros textos \(zip(try inspect(del, n).texts, expected).first { $0 != $1 }.debugDescription)") }
                    let chars = { (d: Data) in (PDFDocument(data: d)?.page(at: n)?.string ?? "").filter { !$0.isWhitespace }.count }
                    let gone = before.texts[t].text.filter { !$0.isWhitespace }.count
                    let lost = chars(original) - chars(del)
                    // Sin tabla de caracteres, cada lector cuenta distinto: solo importa que no quede texto.
                    if lost < gone { bad.append("borrar p\(n) #\(t): \(before.texts[t].text.debugDescription) pierde \(lost) de \(gone)") }
                    try judge("borrar #\(t)", del, [before.texts[t].box])

                    let rep = try Surgeon.replaceText(original, page: n, index: t, with: "ñandú €", font: font)
                    var after = try inspect(rep, n).texts
                    if after.count == before.texts.count {
                        let new = after.remove(at: t)
                        if after != expected { bad.append("cambiar p\(n) #\(t): cambian otros textos") }
                        if new.text.trimmed != "ñandú €" { bad.append("cambiar p\(n) #\(t): sale \(new.text)") }
                        try judge("cambiar #\(t)", rep, [before.texts[t].box, new.box])
                    } else { bad.append("cambiar p\(n) #\(t): \(after.count) textos") }
                    if PDFDocument(data: rep)?.page(at: n)?.string?.contains("ñandú €") != true { bad.append("cambiar p\(n) #\(t): PDFKit no lo extrae") }
                    if n == pages[0], t == picks[picks.count / 2] { dump(rep, "qpdf-\(name)") }
                    edits += 2
                } catch let e as SurgeonError { refused[e.message, default: 0] += 1 }
            }
            for (i, im) in before.images.enumerated().prefix(3) {
                let out = try Surgeon.deleteImage(original, page: n, index: i)
                let a = try inspect(out, n)
                if a.images.count != before.images.count - 1 || a.texts != before.texts { bad.append("imagen p\(n) #\(i)") }
                try judge("imagen #\(i)", out, [im.box])
                images += 1
            }
        }
        print("QPDF \(name): págs \(pages.count) ediciones \(edits) imágenes \(images) forms \(forms) sin correspondencia \(mismatched) rechazadas \(refused) peor diff \(String(format: "%.4f", worst))% detectados \(detected) no vistos \(unseen) fallos \(bad.count) \(bad.prefix(4))")
        #expect(bad.isEmpty)
        #expect(mismatched == 0)
        #expect(refused.isEmpty)
    }
}
