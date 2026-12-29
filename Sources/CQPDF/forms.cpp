// Campos de formulario: los enumera, cambia su valor y vuelve a dibujarlos.
#include "font.hpp"
#include "rewrite.hpp"
#include <cmath>
#include <map>
#include <qpdf/JSON.hh>
#include <qpdf/QPDFAcroFormDocumentHelper.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QUtil.hh>
#include <set>
#include <sstream>
#include <stdexcept>

namespace {
using Field = QPDFFormFieldObjectHelper;
enum { readOnly = 1, required = 1 << 1, multiline = 1 << 12, password = 1 << 13, radio = 1 << 15, push = 1 << 16,
       combo = 1 << 17, editable = 1 << 18, fileSelect = 1 << 20, multiSelect = 1 << 21, comb = 1 << 24 };

std::string fmt(double d) { return OH::newReal(d, 4).unparse(); }
double num(OH o) { return o.isNumber() ? o.getNumericValue() : 0; }
bool isUTF8(std::string const &s) { bool high, valid, wide; QUtil::analyze_encoding(s, high, valid, wide); return !high || valid; }
/// Los nombres de un PDF son bytes y pueden no estar en UTF-8, pero el JSON sí: con uno solo mal, no se leería ningún campo.
std::string readable(std::string const &s) {
    if (isUTF8(s)) return s;
    std::string out; for (unsigned char c : s) out += QUtil::toUTF8(c);
    return out;
}
std::string text(OH o) { return readable(o.isString() ? o.getUTF8Value() : o.isName() ? o.getName().substr(1) : std::string()); }
/// El estado de una casilla tiene que poder volver a su nombre exacto: si no está en UTF-8, lleva una marca delante.
std::string shownState(std::string const &name) { return isUTF8(name) ? name : "\x01" + readable(name); }
std::string stateName(std::string const &shown) {
    if (shown.empty() || shown[0] != 1) return shown;
    std::string out; size_t at = 1;
    while (at < shown.size()) { bool wrong = false; out += char(QUtil::get_next_utf8_codepoint(shown, at, wrong)); }
    return out;
}
std::string fullName(QPDFFormFieldObjectHelper &f) { return readable(f.getFullyQualifiedName()); }

struct Look { double w = 0, h = 0, border = 0; int turn = 0; };

/// Medidas del campo tal como se lee, con su giro aplicado.
Look look(OH widget) {
    Look l;
    auto r = widget.getKey("/Rect");
    if (!r.isArray() || r.getArrayNItems() != 4) return l;
    l.w = std::fabs(num(r.getArrayItem(2)) - num(r.getArrayItem(0)));
    l.h = std::fabs(num(r.getArrayItem(3)) - num(r.getArrayItem(1)));
    auto mk = widget.getKey("/MK");
    if (mk.isDictionary() && mk.getKey("/R").isInteger()) l.turn = ((mk.getKey("/R").getIntValueAsInt() % 360) + 360) % 360;
    if (l.turn % 180 == 90) std::swap(l.w, l.h);
    auto bs = widget.getKey("/BS"), old = widget.getKey("/Border");
    bool drawn = mk.isDictionary() && mk.getKey("/BC").isArray() && mk.getKey("/BC").getArrayNItems() > 0;
    if (bs.isDictionary() && bs.getKey("/W").isNumber()) l.border = num(bs.getKey("/W"));
    else if (old.isArray() && old.getArrayNItems() > 2) l.border = num(old.getArrayItem(2));
    else l.border = drawn ? 1 : 0;
    if (!drawn) l.border = 0;
    return l;
}

/// Fuente, tamaño y color de la apariencia por defecto: «0 g /Helv 10 Tf».
struct Style { std::string font, color = "0 g"; double size = 0; };
Style style(std::string const &da) {
    Style s; std::vector<std::string> args; std::istringstream in(da); std::string t;
    while (in >> t) {
        if (t == "Tf" && args.size() >= 2) { s.font = args[args.size() - 2]; s.size = std::fabs(atof(args.back().c_str())); args.clear(); }
        else if (t == "g" || t == "rg" || t == "k") {
            size_t n = t == "g" ? 1 : t == "rg" ? 3 : 4;
            if (args.size() >= n) { s.color.clear(); for (size_t i = args.size() - n; i < args.size(); ++i) s.color += fmt(atof(args[i].c_str())) + " "; s.color += t; }
            args.clear();
        } else args.push_back(t);
    }
    return s;
}

/// Nombre del estado activado de una casilla u opción.
std::string onState(OH widget) {
    auto ap = widget.getKey("/AP");
    if (ap.isDictionary()) for (auto key : {"/N", "/D"}) {
        auto states = ap.getKey(key);
        if (states.isDictionary()) for (auto &k : states.getKeys()) if (k != "/Off") return k.substr(1);
    }
    return "Yes";
}

std::string kind(Field &f) {
    auto type = f.getFieldType(); int flags = f.getFlags();
    if (type == "/Tx") return flags & (password | fileSelect) ? "" : "text";
    if (type == "/Btn") return flags & push ? "" : flags & radio ? "radio" : "check";
    if (type == "/Ch") return flags & combo ? "choice" : "list";
    return "";
}

std::string baseFont(Field &f, std::string const &name) {
    auto dr = f.getDefaultResources();
    auto fonts = dr.isDictionary() ? dr.getKey("/Font") : OH::newNull();
    auto font = fonts.isDictionary() && !name.empty() ? fonts.getKey(name) : OH::newNull();
    return font.isDictionary() ? text(font.getKey("/BaseFont")) : name.empty() ? "" : readable(name.substr(1));
}

std::string listFields(QPDF &pdf) {
    auto result = JSON::makeDictionary(), list = result.addDictionaryMember("fields", JSON::makeArray());
    auto form = pdf.getRoot().getKey("/AcroForm");
    auto order = form.isDictionary() ? form.getKey("/CO") : OH::newNull();
    result.addDictionaryMember("calculates", JSON::makeBool(order.isArray() && order.getArrayNItems() > 0));
    if (!form.isDictionary()) return result.unparse();
    QPDFAcroFormDocumentHelper forms(pdf);
    auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
    for (size_t p = 0; p < pages.size(); ++p) {
        auto annots = pages[p].getObjectHandle().getKey("/Annots");
        if (!annots.isArray()) continue;
        for (int i = 0; i < annots.getArrayNItems(); ++i) {
            auto w = annots.getArrayItem(i);
            if (!w.isDictionary() || !w.isIndirect() || !w.getKey("/Subtype").isNameAndEquals("/Widget")) continue;
            auto f = forms.getFieldForAnnotation(QPDFAnnotationObjectHelper(w));
            if (f.isNull()) continue;
            auto type = kind(f); auto l = look(w);
            int shown = w.getKey("/F").isInteger() ? w.getKey("/F").getIntValueAsInt() : 0;
            // Ocultos o que solo salen al imprimir.
            if (type.empty() || l.w <= 0 || l.h <= 0 || shown & (2 | 32)) continue;
            auto j = list.addArrayElement(JSON::makeDictionary());
            auto add = [&](char const *key, JSON v) { j.addDictionaryMember(key, v); };
            auto number = [&](char const *key, double v) { add(key, JSON::makeNumber(fmt(v))); };
            int flags = f.getFlags(); auto s = style(f.getDefaultAppearance());
            add("page", JSON::makeInt((long long)p)); add("annotation", JSON::makeInt(i));
            add("name", JSON::makeString(fullName(f)));
            add("label", JSON::makeString(readable(f.getAlternativeName())));
            add("kind", JSON::makeString(type));
            auto values = j.addDictionaryMember("values", JSON::makeArray());
            auto v = f.getInheritableFieldValue("/V");
            if (type == "check" || type == "radio") {
                auto on = shownState(onState(w)); add("state", JSON::makeString(on));
                auto now = w.getKey("/AS").isName() ? w.getKey("/AS") : v;
                if ((now.isName() ? shownState(now.getName().substr(1)) : text(now)) == on) values.addArrayElement(JSON::makeString(on));
            } else {
                add("state", JSON::makeString(""));
                if (v.isArray()) { for (auto &x : v.getArrayAsVector()) values.addArrayElement(JSON::makeString(text(x))); }
                else if (v.isStream()) {
                    auto b = v.getStreamData();
                    values.addArrayElement(JSON::makeString(text(OH::newString(std::string(reinterpret_cast<char *>(b->getBuffer()), b->getSize())))));
                } else if (!text(v).empty()) values.addArrayElement(JSON::makeString(text(v)));
            }
            auto options = j.addDictionaryMember("options", JSON::makeArray());
            auto opt = f.getInheritableFieldValue("/Opt");
            if (f.isChoice() && opt.isArray()) for (auto &x : opt.getArrayAsVector()) {
                bool pair = x.isArray() && x.getArrayNItems() > 1;
                auto o = options.addArrayElement(JSON::makeDictionary());
                o.addDictionaryMember("value", JSON::makeString(text(pair ? x.getArrayItem(0) : x)));
                o.addDictionaryMember("label", JSON::makeString(text(pair ? x.getArrayItem(1) : x)));
            }
            auto max = f.getInheritableFieldValue("/MaxLen");
            add("maxLength", JSON::makeInt(max.isInteger() ? std::max(0, max.getIntValueAsInt()) : 0));
            add("isReadOnly", JSON::makeBool(flags & readOnly || shown & 64));
            add("isRequired", JSON::makeBool(flags & required));
            add("isMultiline", JSON::makeBool(type == "text" && flags & multiline));
            add("isComb", JSON::makeBool(type == "text" && flags & comb && max.isInteger() && !(flags & multiline)));
            add("isEditable", JSON::makeBool(type == "choice" && flags & editable));
            add("allowsMultiple", JSON::makeBool(type == "list" && flags & multiSelect));
            add("alignment", JSON::makeInt(f.getQuadding()));
            auto top = f.getInheritableFieldValue("/TI");
            add("firstOption", JSON::makeInt(top.isInteger() ? std::max(0, top.getIntValueAsInt()) : 0));
            number("fontSize", s.size); add("fontName", JSON::makeString(baseFont(f, s.font)));
            number("width", l.w); number("height", l.h); number("border", l.border);
            auto r = j.addDictionaryMember("rect", JSON::makeArray());
            for (int k = 0; k < 4; ++k) r.addArrayElement(JSON::makeNumber(fmt(num(w.getKey("/Rect").getArrayItem(k)))));
        }
    }
    return result.unparse();
}

std::string color(OH c, bool stroke) {
    if (!c.isArray()) return "";
    auto n = c.getArrayNItems();
    if (n != 1 && n != 3 && n != 4) return "";
    std::string s; for (auto &x : c.getArrayAsVector()) s += fmt(num(x)) + " ";
    return s + (n == 1 ? (stroke ? "G" : "g") : n == 3 ? (stroke ? "RG" : "rg") : (stroke ? "K" : "k")) + "\n";
}

/// Fondo y borde descritos en el campo.
std::string frame(OH widget, Look const &l) {
    auto mk = widget.getKey("/MK");
    if (!mk.isDictionary()) return "";
    std::string s, fill = color(mk.getKey("/BG"), false), line = color(mk.getKey("/BC"), true);
    if (!fill.empty()) s += "q " + fill + "0 0 " + fmt(l.w) + " " + fmt(l.h) + " re f Q\n";
    if (!line.empty() && l.border > 0) {
        auto bs = widget.getKey("/BS");
        s += "q " + line + fmt(l.border) + " w ";
        if (bs.isDictionary() && bs.getKey("/S").isNameAndEquals("/U")) s += "0 " + fmt(l.border / 2) + " m " + fmt(l.w) + " " + fmt(l.border / 2) + " l S Q\n";
        else s += fmt(l.border / 2) + " " + fmt(l.border / 2) + " " + fmt(l.w - l.border) + " " + fmt(l.h - l.border) + " re S Q\n";
    }
    return s;
}

OH makeForm(QPDF &pdf, std::string const &data, Look const &l) {
    auto form = pdf.newStream(data); auto d = form.getDict();
    d.replaceKey("/Type", OH::newName("/XObject")); d.replaceKey("/Subtype", OH::newName("/Form"));
    d.replaceKey("/BBox", OH::newArray({OH::newInteger(0), OH::newInteger(0), OH::newReal(l.w, 4), OH::newReal(l.h, 4)}));
    // El recuadro de la página mide al revés que el campo cuando está girado un cuarto de vuelta.
    if (l.turn == 90) d.replaceKey("/Matrix", OH::parse("[0 1 -1 0 " + fmt(l.h) + " 0]"));
    if (l.turn == 180) d.replaceKey("/Matrix", OH::parse("[-1 0 0 -1 " + fmt(l.w) + " " + fmt(l.h) + "]"));
    if (l.turn == 270) d.replaceKey("/Matrix", OH::parse("[0 -1 1 0 0 " + fmt(l.w) + "]"));
    d.replaceKey("/Resources", OH::newDictionary());
    return form;
}

/// Lo que dibuja el campo antes de su texto, si el diseño original lo separa y mide lo mismo.
bool background(OH widget, Look const &l, std::string &before, OH &resources) {
    auto ap = widget.getKey("/AP"); auto n = ap.isDictionary() ? ap.getKey("/N") : OH::newNull();
    if (!n.isStream()) return false;
    auto box = n.getDict().getKey("/BBox");
    if (!box.isArray() || box.getArrayNItems() != 4 || std::fabs(num(box.getArrayItem(0))) > 0.1 || std::fabs(num(box.getArrayItem(1))) > 0.1 ||
        std::fabs(num(box.getArrayItem(2)) - l.w) > 0.5 || std::fabs(num(box.getArrayItem(3)) - l.h) > 0.5) return false;
    auto b = n.getStreamData(); std::string s(reinterpret_cast<char *>(b->getBuffer()), b->getSize());
    auto at = s.find("/Tx BMC");
    if (at == std::string::npos) return false;
    before = s.substr(0, at);
    // Con texto fuera de la marca, se quedaría el valor antiguo.
    if (before.find("BT") != std::string::npos) return false;
    // Cada «q» sin cerrar haría que lo nuevo heredase su estado.
    long depth = 0; std::istringstream in(before); std::string t;
    while (in >> t) { if (t == "q") ++depth; if (t == "Q") --depth; }
    if (depth != 0) return false;
    resources = n.getDict().getKey("/Resources");
    return true;
}

void drawText(QPDF &pdf, OH widget, Style const &st, std::vector<cq_line const *> const &lines, OH font, std::map<uint32_t, uint16_t> const &glyphs) {
    auto l = look(widget); std::string s; OH old = OH::newNull();
    if (!background(widget, l, s, old)) s = frame(widget, l);
    s += "\n/Tx BMC\n";
    if (!lines.empty()) {
        double m = std::max(1.0, l.border);
        s += "q " + fmt(m) + " " + fmt(m) + " " + fmt(std::max(0.0, l.w - 2 * m)) + " " + fmt(std::max(0.0, l.h - 2 * m)) + " re W n\n";
        for (auto line : lines) if (line->fill[2] > 0)
            s += "0.6 0.757 0.855 rg " + fmt(line->fill[0]) + " " + fmt(line->fill[1]) + " " + fmt(line->fill[2]) + " " + fmt(line->fill[3]) + " re f\n";
        s += "BT " + st.color + "\n";
        for (auto line : lines) {
            std::string codes;
            for (size_t i = 0; i < line->length; ++i) { auto g = glyphs.at(line->text[i]); codes += char(g >> 8); codes += char(g & 255); }
            if (!codes.empty()) s += "/PSF1 " + fmt(line->size) + " Tf 1 0 0 1 " + fmt(line->x) + " " + fmt(line->y) + " Tm " + hexString(codes) + " Tj\n";
        }
        s += "ET Q\n";
    }
    s += "EMC";
    auto form = makeForm(pdf, s, l), resources = form.getDict().getKey("/Resources");
    if (old.isDictionary()) for (auto &k : old.getKeys()) if (k != "/Font") resources.replaceKey(k, old.getKey(k));
    if (!lines.empty()) { auto fonts = OH::newDictionary(); fonts.replaceKey("/PSF1", font); resources.replaceKey("/Font", fonts); }
    auto ap = OH::newDictionary(); ap.replaceKey("/N", form);
    widget.replaceKey("/AP", ap);
}

/// Casillas que no traen dibujo propio.
void drawCheck(QPDF &pdf, OH widget, std::string const &on) {
    auto ap = widget.getKey("/AP");
    if (ap.isDictionary() && ap.getKey("/N").isDictionary() && ap.getKey("/N").hasKey("/" + on)) return;
    auto l = look(widget); auto back = frame(widget, l); double k = std::min(l.w, l.h), x = (l.w - k) / 2, y = (l.h - k) / 2;
    auto at = [&](double a, double b) { return fmt(x + a * k) + " " + fmt(y + b * k); };
    auto states = OH::newDictionary();
    states.replaceKey("/" + on, makeForm(pdf, back + "q 0 G " + fmt(k * 0.12) + " w 1 J 1 j " + at(0.22, 0.52) + " m " + at(0.42, 0.28) + " l " + at(0.78, 0.76) + " l S Q", l));
    states.replaceKey("/Off", makeForm(pdf, back, l));
    auto dict = OH::newDictionary(); dict.replaceKey("/N", states);
    widget.replaceKey("/AP", dict);
}

void fill(QPDF &pdf, int page, int annotation, std::string const &name, std::vector<std::string> const &values,
          const cq_line *lines, size_t lineCount, const cq_new_font *font) {
    QPDFAcroFormDocumentHelper forms(pdf);
    auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
    std::map<uint32_t, uint16_t> glyphs; OH embedded = OH::newNull();
    if (font) { for (size_t i = 0; i < font->count; ++i) glyphs[font->unicodes[i]] = font->glyphs[i]; embedded = makeFont(pdf, *font); }
    bool found = false; std::set<QPDFObjGen> done; std::string type;
    for (size_t p = 0; p < pages.size(); ++p) {
        auto annots = pages[p].getObjectHandle().getKey("/Annots");
        if (!annots.isArray()) continue;
        for (int i = 0; i < annots.getArrayNItems(); ++i) {
            auto w = annots.getArrayItem(i);
            if (!w.isDictionary() || !w.isIndirect() || !w.getKey("/Subtype").isNameAndEquals("/Widget")) continue;
            auto f = forms.getFieldForAnnotation(QPDFAnnotationObjectHelper(w));
            if (f.isNull() || fullName(f) != name) continue;
            auto k = kind(f);
            if (k.empty()) continue;
            if (int(p) == page && i == annotation) found = true;
            auto field = f.getObjectHandle();
            bool isNew = done.insert(field.getObjGen()).second;
            if (k == "check" || k == "radio") {
                auto on = onState(w); bool active = !values.empty() && stateName(values[0]) == on;
                drawCheck(pdf, w, on);
                w.replaceKey("/AS", OH::newName(active ? "/" + on : "/Off"));
                if (isNew) field.replaceKey("/V", OH::newName(values.empty() ? "/Off" : "/" + stateName(values[0])));
                continue;
            }
            if (isNew) {
                if (values.size() > 1) { auto a = OH::newArray(); for (auto &v : values) a.appendItem(OH::newUnicodeString(v)); field.replaceKey("/V", a); }
                else field.replaceKey("/V", OH::newUnicodeString(values.empty() ? "" : values[0]));
                field.removeKey("/RV"); // el mismo valor, con formato
                field.removeKey("/I");  // posiciones de las opciones elegidas antes
            }
            std::vector<cq_line const *> mine;
            for (size_t n = 0; n < lineCount; ++n) if (lines[n].page == int(p) && lines[n].annotation == i) mine.push_back(lines + n);
            drawText(pdf, w, style(f.getDefaultAppearance()), mine, embedded, glyphs);
        }
    }
    if (!found) throw std::runtime_error("el campo ya no está");
    auto root = pdf.getRoot(), form = root.getKey("/AcroForm"), rights = root.getKey("/Perms");
    // Otra copia de los valores, que algunos programas enseñarían en lugar de los nuevos.
    if (form.isDictionary()) form.removeKey("/XFA");
    // Permisos especiales de Adobe Reader: dejan de valer con cualquier cambio y provocarían un aviso.
    if (rights.isDictionary()) { rights.removeKey("/UR3"); rights.removeKey("/UR"); if (rights.getKeys().empty()) root.removeKey("/Perms"); }
}
} // namespace

int cq_list_fields(const uint8_t *p, size_t n, const char *password, uint8_t **out, size_t *on, char *err, size_t en) {
    try {
        QPDF pdf;
        pdf.setSuppressWarnings(true);
        pdf.processMemoryFile("in", reinterpret_cast<const char *>(p), n, password);
        auto s = listFields(pdf);
        *out = static_cast<uint8_t *>(malloc(s.size() + 1));
        if (!*out) throw std::bad_alloc();
        memcpy(*out, s.data(), s.size()); *on = s.size();
        return 0;
    } catch (std::exception &e) {
        if (en) { strncpy(err, e.what(), en - 1); err[en - 1] = 0; }
        return 1;
    }
}

int cq_fill_field(const uint8_t *p, size_t n, const char *password, int page, int annotation, const char *name, const char *const *values, size_t count,
                  const cq_line *lines, size_t lineCount, const cq_new_font *font, uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) {
        fill(pdf, page, annotation, name, std::vector<std::string>(values, values + count), lines, lineCount, font);
    }, out, on, err, en);
}
