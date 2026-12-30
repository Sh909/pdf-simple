import CoreGraphics
import CPDFium

/// Texto alternativo (`ActualText`): dice cómo se lee un trozo de la página. PDFium da sus letras en lugar de las dibujadas y se inventa dónde está
/// cada una, así que para cambiar o censurar algo cuenta entero.
enum ReplacedText {
    /// La marca que lo contiene. Los objetos del mismo trozo comparten la misma.
    static func mark(of object: FPDF_PAGEOBJECT) -> FPDF_PAGEOBJECTMARK? {
        guard FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_TEXT else { return nil }
        for k in (0..<max(0, FPDFPageObj_CountMarks(object))).reversed() {
            var size: UInt = 0
            // Vacío ocupa los dos bytes del final.
            if let mark = FPDFPageObj_GetMark(object, UInt(k)), FPDFPageObjMark_GetParamStringValue(mark, "ActualText", nil, 0, &size) != 0, size > 2 { return mark }
        }
        return nil
    }

    /// Las cuatro esquinas de un texto, con su inclinación: abajo izquierda, abajo derecha, arriba derecha y arriba izquierda, según se lee.
    static func corners(of object: FPDF_PAGEOBJECT, in place: CGAffineTransform) -> [CGPoint]? {
        var q = FS_QUADPOINTSF()
        guard FPDFPageObj_GetRotatedBounds(object, &q) != 0 else { return nil }
        return [(q.x1, q.y1), (q.x2, q.y2), (q.x3, q.y3), (q.x4, q.y4)].map { CGPoint(x: CGFloat($0.0), y: CGFloat($0.1)).applying(place) }
    }
}
