#include "rewrite.hpp"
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

std::vector<OH> annotations(OH page, int index, int expected) {
    auto list = page.getKey("/Annots");
    auto all = list.isArray() ? list.getArrayAsVector() : std::vector<OH>();
    if (int(all.size()) != expected || index < 0 || index >= expected || !all[size_t(index)].isDictionary())
        throw std::runtime_error("PDFium y qpdf no ven las mismas anotaciones");
    return all;
}

void setText(QPDF &pdf, int index, int which, int expected, const char *text) {
    auto a = annotations(pageAt(pdf, index), which, expected)[size_t(which)];
    if (*text) a.replaceKey("/Contents", OH::newUnicodeString(text)); else a.removeKey("/Contents");
    a.removeKey("/RC"); // el mismo texto, con formato
    a.replaceKey("/M", now());
    auto popup = a.getKey("/Popup");
    if (popup.isDictionary()) { popup.removeKey("/Contents"); popup.removeKey("/RC"); }
}

void deleteAnnotation(QPDF &pdf, int index, int which, int expected) {
    auto page = pageAt(pdf, index);
    auto all = annotations(page, which, expected);
    std::set<size_t> gone = {size_t(which)};
    std::set<QPDFObjGen> ids;
    auto mark = [&](size_t i) {
        gone.insert(i);
        if (all[i].isIndirect()) ids.insert(all[i].getObjGen());
        auto popup = all[i].getKey("/Popup");
        if (popup.isIndirect()) ids.insert(popup.getObjGen());
    };
    mark(size_t(which));
    auto refers = [&](OH a, char const *key) { auto o = a.getKey(key); return o.isIndirect() && ids.count(o.getObjGen()) > 0; };
    for (size_t before = 0; before != gone.size();) {
        before = gone.size();
        for (size_t i = 0; i < all.size(); ++i) {
            if (gone.count(i) || !all[i].isDictionary()) continue;
            bool isPopup = all[i].getKey("/Subtype").isNameAndEquals("/Popup");
            if (refers(all[i], "/IRT") || (isPopup && refers(all[i], "/Parent")) || (all[i].isIndirect() && ids.count(all[i].getObjGen()))) mark(i);
        }
    }
    auto list = OH::newArray();
    for (size_t i = 0; i < all.size(); ++i) if (!gone.count(i)) list.appendItem(all[i]);
    if (list.getArrayNItems() > 0) page.replaceKey("/Annots", list); else page.removeKey("/Annots");
    // La estructura de accesibilidad u otra referencia podrían conservarlas en el archivo.
    for (auto &id : ids) pdf.replaceObject(id, OH::newNull());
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
int cq_set_annotation_text(const uint8_t *p, size_t n, const char *password, int page, int index, int expected, const char *text,
                           uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { setText(pdf, page, index, expected, text); }, out, on, err, en);
}
int cq_delete_annotation(const uint8_t *p, size_t n, const char *password, int page, int index, int expected,
                         uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { deleteAnnotation(pdf, page, index, expected); }, out, on, err, en);
}
