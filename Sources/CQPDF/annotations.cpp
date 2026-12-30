#include "rewrite.hpp"
#include "removal.hpp"
#include <algorithm>
#include <cmath>
#include <ctime>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
std::string fmt(double d) { return OH::newReal(d, 4).unparse(); }

OH pageAt(QPDF &pdf, int index) {
    auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
    if (index < 0 || size_t(index) >= pages.size()) throw std::runtime_error("página inexistente");
    return pages[size_t(index)].getObjectHandle();
}

OH now() {
    char text[32]; time_t t = time(nullptr); tm utc; gmtime_r(&t, &utc);
    strftime(text, sizeof text, "D:%Y%m%d%H%M%SZ", &utc);
    return OH::newString(text);
}

struct Box {
    double l = 1e9, b = 1e9, r = -1e9, t = -1e9;
    void add(double x, double y, double margin = 0) {
        l = std::min(l, x - margin); r = std::max(r, x + margin); b = std::min(b, y - margin); t = std::max(t, y + margin);
    }
    OH array() const { return OH::newArray({OH::newReal(l, 4), OH::newReal(b, 4), OH::newReal(r, 4), OH::newReal(t, 4)}); }
};

/// Añade la anotación, dibujada en coordenadas de la página. La lista puede estar compartida: la página recibe una propia.
void append(QPDF &pdf, OH page, OH annotation, Box const &box, std::string const &drawing, OH resources) {
    auto form = pdf.newStream(drawing);
    auto d = form.getDict();
    d.replaceKey("/Type", OH::newName("/XObject"));
    d.replaceKey("/Subtype", OH::newName("/Form"));
    d.replaceKey("/BBox", box.array());
    d.replaceKey("/Resources", resources);
    auto look = OH::newDictionary(); look.replaceKey("/N", form);
    annotation.replaceKey("/Type", OH::newName("/Annot"));
    annotation.replaceKey("/Rect", box.array());
    annotation.replaceKey("/AP", look);
    annotation.replaceKey("/F", OH::newInteger(4)); // se imprime
    annotation.replaceKey("/P", page);
    annotation.replaceKey("/M", now());
    auto list = OH::newArray(), old = page.getKey("/Annots");
    if (old.isArray()) for (auto &a : old.getArrayAsVector()) list.appendItem(a);
    list.appendItem(pdf.makeIndirectObject(annotation));
    page.replaceKey("/Annots", list);
}

std::string rgb(const double *c, const char *op) { return fmt(c[0]) + " " + fmt(c[1]) + " " + fmt(c[2]) + " " + op + "\n"; }

void addMark(QPDF &pdf, int index, int kind, const double *quads, size_t count, const double *color) {
    if (count == 0 || kind < cq_highlight || kind > cq_strikeout) throw std::runtime_error("marca no válida");
    auto page = pageAt(pdf, index);
    std::string s = kind == cq_highlight ? "/G gs\n" + rgb(color, "rg") : rgb(color, "RG");
    Box box; auto points = OH::newArray();
    for (size_t i = 0; i < count; ++i) {
        const double *q = quads + i * 8; // arriba izquierda, arriba derecha, abajo izquierda, abajo derecha
        double height = std::hypot(q[0] - q[4], q[1] - q[5]);
        for (int k = 0; k < 8; ++k) points.appendItem(OH::newReal(q[k], 4));
        for (int k = 0; k < 4; ++k) box.add(q[2 * k], q[2 * k + 1], kind == cq_highlight ? 0 : 0.1 * height);
        auto point = [&](int k) { return fmt(q[2 * k]) + " " + fmt(q[2 * k + 1]); };
        if (kind == cq_highlight) {
            s += point(0) + " m " + point(1) + " l " + point(3) + " l " + point(2) + " l h f\n";
        } else {
            // Entre la base (0) y lo alto (1) del texto.
            double k = kind == cq_underline ? -0.04 : 0.38;
            auto at = [&](int low, int high) { return fmt(q[low] + (q[high] - q[low]) * k) + " " + fmt(q[low + 1] + (q[high + 1] - q[low + 1]) * k); };
            s += fmt(std::max(0.5, height * 0.06)) + " w " + at(4, 0) + " m " + at(6, 2) + " l S\n";
        }
    }
    auto resources = OH::newDictionary();
    if (kind == cq_highlight) resources = OH::parse("<</ExtGState<</G<</Type/ExtGState/BM/Multiply>>>>>>");
    auto a = OH::newDictionary();
    a.replaceKey("/Subtype", OH::newName(kind == cq_highlight ? "/Highlight" : kind == cq_underline ? "/Underline" : "/StrikeOut"));
    a.replaceKey("/QuadPoints", points);
    a.replaceKey("/C", OH::newArray({OH::newReal(color[0], 4), OH::newReal(color[1], 4), OH::newReal(color[2], 4)}));
    append(pdf, page, a, box, s, resources);
}

void addNote(QPDF &pdf, int index, const double *m, const char *text) {
    auto page = pageAt(pdf, index);
    Box box;
    for (int x = 0; x < 2; ++x) for (int y = 0; y < 2; ++y) box.add(m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
    std::string s = "q ";
    for (int i = 0; i < 6; ++i) s += fmt(m[i]) + " ";
    // Hoja amarilla con tres renglones, en un cuadrado de lado 1.
    s += "cm 1 0.85 0.3 rg 0.55 0.42 0.05 RG 0.05 w 0.05 0.05 0.9 0.9 re B 0.07 w "
         "0.22 0.72 m 0.78 0.72 l 0.22 0.5 m 0.78 0.5 l 0.22 0.28 m 0.58 0.28 l S Q";
    auto a = OH::newDictionary();
    a.replaceKey("/Subtype", OH::newName("/Text"));
    a.replaceKey("/Name", OH::newName("/Note"));
    a.replaceKey("/Contents", OH::newUnicodeString(text));
    a.replaceKey("/C", OH::parse("[1 0.85 0.3]"));
    append(pdf, page, a, box, s, OH::newDictionary());
}

void addDrawing(QPDF &pdf, int index, cq_drawing const &d) {
    static const char *const names[] = {"/Line", "/Line", "/Square", "/Circle", "/Ink", "/Stamp"};
    if (d.kind < cq_line_shape || d.kind > cq_stamp || !(d.box[2] > d.box[0]) || !(d.box[3] > d.box[1])) throw std::runtime_error("dibujo no válido");
    auto page = pageAt(pdf, index);
    Box box; box.add(d.box[0], d.box[1]); box.add(d.box[2], d.box[3]);
    auto color = OH::newArray({OH::newReal(d.color[0], 4), OH::newReal(d.color[1], 4), OH::newReal(d.color[2], 4)});
    auto a = OH::newDictionary();
    a.replaceKey("/Subtype", OH::newName(names[d.kind]));
    a.replaceKey("/C", color);
    if (d.kind != cq_stamp) {
        auto border = OH::newDictionary();
        border.replaceKey("/W", OH::newReal(d.width, 4));
        a.replaceKey("/BS", border);
    }
    auto strokes = OH::newArray();
    const double *p = d.points;
    for (size_t i = 0; i < d.strokes; ++i) {
        auto stroke = OH::newArray();
        for (size_t k = 0; k < d.lengths[i]; ++k) stroke.appendItem(OH::newReal(*p++, 3));
        strokes.appendItem(stroke);
    }
    if (d.kind == cq_line_shape || d.kind == cq_arrow) {
        if (d.strokes != 1 || d.lengths[0] != 4) throw std::runtime_error("línea no válida");
        a.replaceKey("/L", strokes.getArrayItem(0));
        if (d.kind == cq_arrow) {
            a.replaceKey("/LE", OH::parse("[/None /ClosedArrow]"));
            a.replaceKey("/IC", color); // punta rellena
            a.replaceKey("/IT", OH::newName("/LineArrow"));
            a.replaceKey("/Subj", OH::newString("Arrow")); // PDFium no sabe leer lo anterior
        }
    } else if (d.kind == cq_ink) {
        if (d.strokes == 0) throw std::runtime_error("trazo no válido");
        a.replaceKey("/InkList", strokes);
    } else if (d.kind == cq_stamp) {
        a.replaceKey("/Name", OH::newName("/Custom")); // sin nombre se entendería «Borrador»
    }
    if (d.text) a.replaceKey("/Contents", OH::newUnicodeString(d.text));
    append(pdf, page, a, box, d.drawing, OH::newDictionary());
}

std::vector<OH> annotations(OH page, int index, int expected) {
    auto list = page.getKey("/Annots");
    auto all = list.isArray() ? list.getArrayAsVector() : std::vector<OH>();
    if (int(all.size()) != expected || index < 0 || index >= expected || !all[size_t(index)].isDictionary())
        throw std::runtime_error("PDFium y qpdf no ven las mismas anotaciones");
    return all;
}

/// La anotación, para cambiarla. Si otra página enseña la misma, esta recibe una propia.
OH ownAnnotation(QPDF &pdf, int index, int which, int expected) {
    auto page = pageAt(pdf, index); auto all = annotations(page, which, expected);
    auto a = all[size_t(which)], list = page.getKey("/Annots");
    bool shared = false;
    for (auto &other : QPDFPageDocumentHelper(pdf).getAllPages()) {
        auto o = other.getObjectHandle(); auto shown = o.getKey("/Annots");
        if (o.getObjGen() == page.getObjGen() || !shown.isArray()) continue;
        if (list.isIndirect() && shown.isIndirect() && shown.getObjGen() == list.getObjGen()) shared = true;
        else if (a.isIndirect()) for (auto &b : shown.getArrayAsVector()) shared |= b.isIndirect() && b.getObjGen() == a.getObjGen();
        if (shared) break;
    }
    if (!shared) return a;
    a = a.shallowCopy();
    for (auto key : {"/NM", "/Popup", "/StructParent"}) a.removeKey(key);
    a.replaceKey("/P", page);
    all[size_t(which)] = pdf.makeIndirectObject(a);
    page.replaceKey("/Annots", OH::newArray(all));
    return all[size_t(which)];
}

void setText(QPDF &pdf, int index, int which, int expected, const char *text) {
    auto a = ownAnnotation(pdf, index, which, expected);
    if (*text) a.replaceKey("/Contents", OH::newUnicodeString(text)); else a.removeKey("/Contents");
    a.removeKey("/RC"); // el mismo texto, con formato
    a.replaceKey("/M", now());
    auto popup = a.getKey("/Popup");
    if (popup.isDictionary()) { popup.removeKey("/Contents"); popup.removeKey("/RC"); }
}

/// El dibujo se ajusta solo al recuadro (`/Rect`). Las coordenadas propias se cambian también: otros programas lo vuelven a dibujar con ellas.
void moveAnnotation(QPDF &pdf, int index, int which, int expected, const double *scale, const double *offset) {
    auto a = ownAnnotation(pdf, index, which, expected);
    if (!(scale[0] > 0) || !(scale[1] > 0)) throw std::runtime_error("tamaño no válido");
    auto moved = [&](OH list) {
        auto all = list.getArrayAsVector(), result = std::vector<OH>();
        for (size_t i = 0; i < all.size(); ++i) {
            if (!all[i].isNumber()) throw std::runtime_error("coordenadas no válidas");
            result.push_back(OH::newReal(all[i].getNumericValue() * scale[i % 2] + offset[i % 2], 4));
        }
        return OH::newArray(result);
    };
    auto rect = a.getKey("/Rect");
    if (!rect.isArray() || rect.getArrayNItems() != 4) throw std::runtime_error("anotación sin recuadro");
    a.replaceKey("/Rect", moved(rect));
    for (auto key : {"/L", "/Vertices", "/CL", "/QuadPoints"}) if (a.getKey(key).isArray()) a.replaceKey(key, moved(a.getKey(key)));
    if (auto ink = a.getKey("/InkList"); ink.isArray()) {
        auto strokes = OH::newArray();
        for (auto &s : ink.getArrayAsVector()) strokes.appendItem(s.isArray() ? moved(s) : s);
        a.replaceKey("/InkList", strokes);
    }
    if (scale[0] != 1 || scale[1] != 1) {
        if (auto inner = a.getKey("/RD"); inner.isArray()) {
            auto list = OH::newArray(); int i = 0;
            for (auto &n : inner.getArrayAsVector()) list.appendItem(OH::newReal((n.isNumber() ? n.getNumericValue() : 0) * scale[i++ % 2], 4));
            a.replaceKey("/RD", list);
        }
        if (auto border = a.getKey("/BS"); border.isDictionary() && border.getKey("/W").isNumber()) {
            auto copy = border.shallowCopy();
            copy.replaceKey("/W", OH::newReal(border.getKey("/W").getNumericValue() * std::sqrt(scale[0] * scale[1]), 4));
            a.replaceKey("/BS", copy);
        }
    }
    a.replaceKey("/M", now());
}

void copyAnnotation(QPDF &pdf, int index, int which, int expected, const double *offset) {
    auto page = pageAt(pdf, index); auto all = annotations(page, which, expected);
    auto a = all[size_t(which)].shallowCopy();
    // Lo que la une a otras: su nombre, su ventana, el hilo de respuestas y la estructura de accesibilidad.
    for (auto key : {"/NM", "/Popup", "/IRT", "/RT", "/StructParent"}) a.removeKey(key);
    a.replaceKey("/P", page);
    all.push_back(pdf.makeIndirectObject(a));
    page.replaceKey("/Annots", OH::newArray(all));
    const double same[2] = {1, 1};
    moveAnnotation(pdf, index, expected, expected + 1, same, offset);
}

void deleteAnnotation(QPDF &pdf, int index, int which, int expected) {
    auto page = pageAt(pdf, index);
    annotations(page, which, expected);
    removeAnnotations(pdf, page, {size_t(which)});
}
} // namespace

int cq_add_mark(const uint8_t *p, size_t n, const char *password, int page, int kind, const double *quads, size_t count, const double *color,
                uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { addMark(pdf, page, kind, quads, count, color); }, out, on, err, en);
}
int cq_add_note(const uint8_t *p, size_t n, const char *password, int page, const double *matrix, const char *text,
                uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { addNote(pdf, page, matrix, text); }, out, on, err, en);
}
int cq_add_drawing(const uint8_t *p, size_t n, const char *password, int page, const cq_drawing *drawing, uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { addDrawing(pdf, page, *drawing); }, out, on, err, en);
}
int cq_move_annotation(const uint8_t *p, size_t n, const char *password, int page, int index, int expected, const double *scale, const double *offset,
                       uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { moveAnnotation(pdf, page, index, expected, scale, offset); }, out, on, err, en);
}
int cq_copy_annotation(const uint8_t *p, size_t n, const char *password, int page, int index, int expected, const double *offset,
                       uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { copyAnnotation(pdf, page, index, expected, offset); }, out, on, err, en);
}
int cq_set_annotation_text(const uint8_t *p, size_t n, const char *password, int page, int index, int expected, const char *text,
                           uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { setText(pdf, page, index, expected, text); }, out, on, err, en);
}
int cq_delete_annotation(const uint8_t *p, size_t n, const char *password, int page, int index, int expected,
                         uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { deleteAnnotation(pdf, page, index, expected); }, out, on, err, en);
}
