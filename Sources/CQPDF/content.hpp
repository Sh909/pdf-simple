#pragma once
// Contenido de una página: localiza sus instrucciones y cambia solo las indicadas.
#include "cqpdf.h"
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <qpdf/Buffer.hh>
#include <qpdf/Pl_Buffer.hh>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFNumberTreeObjectHelper.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <qpdf/QPDFWriter.hh>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>
using OH = QPDFObjectHandle;
extern const int *cqStandardWidths; // de `cq_set_standard_widths`

namespace {
struct Op { std::string name; std::vector<OH> args; size_t start, end; };

struct Collector : OH::ParserCallbacks {
    std::vector<Op> ops; std::vector<OH> args; size_t start = 0;
    void handleObject(OH o, size_t off, size_t len) override {
        if (o.isOperator()) {
            ops.push_back({o.getOperatorValue(), args, args.empty() ? off : start, off + len});
            args.clear();
        } else { if (args.empty()) start = off; args.push_back(o); }
    }
    void handleEOF() override {}
};

struct State { std::string font; double size = 0, tc = 0, tw = 0, rise = 0; std::string fill = "0 g"; };
struct Show { size_t op; State st; std::vector<size_t> marks; };
struct Edit { size_t from, to; std::string text; };
struct Image { size_t first, last; std::string name; std::vector<size_t> marks; };

double num(OH o) { return o.isNumber() ? o.getNumericValue() : 0; }
std::string fmt(double d) { return OH::newReal(d, 5).unparse(); }
std::string times(std::string const &s, size_t n) { std::string r; while (n--) r += s; return r; }

/// ¿La fuente escribe de arriba abajo?
bool writesDown(OH font) {
    if (!font.isDictionary() || !font.getKey("/Subtype").isNameAndEquals("/Type0")) return false;
    auto e = font.getKey("/Encoding");
    if (e.isName()) { auto n = e.getName(); return n == "/V" || (n.size() > 2 && n.substr(n.size() - 2) == "-V"); }
    return e.isStream() && e.getDict().getKey("/WMode").isInteger() && e.getDict().getKey("/WMode").getIntValue() == 1;
}

struct Content {
    std::unique_ptr<QPDF> own; QPDF &pdf; OH page, stream; std::string data;
    std::vector<Op> ops; std::vector<Show> shows; std::vector<Image> images;
    OH original; // recursos antes de cualquier cambio, quizá compartidos con otras páginas

    Content(const uint8_t *p, size_t n, int index, const char *password = nullptr) : own(std::make_unique<QPDF>()), pdf(*own) {
        pdf.setSuppressWarnings(true);
        pdf.processMemoryFile("in", reinterpret_cast<const char *>(p), n, password);
        auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
        if (index < 0 || size_t(index) >= pages.size()) throw std::runtime_error("página inexistente");
        page = pages[index].getObjectHandle();
        read();
    }
    /// Una página de un documento ya abierto, para cambiar varias a la vez.
    Content(QPDF &shared, OH page) : pdf(shared), page(page) { read(); }
    void read() {
        Pl_Buffer b("contents"); page.pipePageContents(&b); data = b.getString();
        // Stream propio: el original puede estar compartido con otras páginas.
        stream = pdf.newStream(data);
        Collector c; stream.parseAsContents(&c); ops = std::move(c.ops);
        original = resources(); scan();
    }
    OH resources() { return QPDFPageObjectHelper(page).getAttribute("/Resources", false); }

    void scan() {
        State s; std::vector<State> stack; std::vector<size_t> marks; auto xo = resources().getKey("/XObject"); size_t bi = 0;
        for (size_t i = 0; i < ops.size(); ++i) {
            auto &o = ops[i]; auto &n = o.name; auto &a = o.args;
            if (n == "q") stack.push_back(s);
            else if (n == "Q") { if (!stack.empty()) { s = stack.back(); stack.pop_back(); } }
            else if (n == "Tf" && a.size() == 2 && a[0].isName()) { s.font = a[0].getName(); s.size = num(a[1]); }
            else if (n == "Tc" && a.size() == 1) s.tc = num(a[0]);
            else if (n == "Tw" && a.size() == 1) s.tw = num(a[0]);
            else if (n == "Ts" && a.size() == 1) s.rise = num(a[0]);
            // Color de relleno, tal como está escrito, para poder repetirlo.
            else if (n == "g" || n == "rg" || n == "k" || n == "cs") { s.fill = data.substr(o.start, o.end - o.start); std::replace(s.fill.begin(), s.fill.end(), '\n', ' '); }
            else if (n == "sc" || n == "scn") s.fill = s.fill.substr(0, s.fill.find('\n')) + "\n" + data.substr(o.start, o.end - o.start);
            else if (n == "BMC" || n == "BDC") marks.push_back(i);
            else if (n == "EMC") { if (!marks.empty()) marks.pop_back(); }
            else if (n == "BI") bi = i;
            else if (n == "EI") images.push_back({bi, i, "", marks});
            else if (n == "Do" && a.size() == 1 && a[0].isName() && xo.isDictionary()) {
                auto x = xo.getKey(a[0].getName());
                if (x.isStream() && x.getDict().getKey("/Subtype").isNameAndEquals("/Image"))
                    images.push_back({i, i, a[0].getName(), marks});
            } else if (n == "Tj" || n == "TJ" || n == "'" || n == "\"") {
                if (n == "\"" && a.size() == 3) { s.tw = num(a[0]); s.tc = num(a[1]); }
                bool any = false;
                for (auto &x : pieces(o)) any |= x.isString() && !x.getStringValue().empty();
                if (any) shows.push_back({i, s, marks});
            }
        }
    }
    static std::vector<OH> pieces(Op &o) {
        if (o.args.empty()) return {};
        return o.args.back().isArray() ? o.args.back().getArrayAsVector() : std::vector<OH>{o.args.back()};
    }
    /// ¿El siguiente texto empieza donde acaba este, sin recolocarse?
    bool nextIsRelative(size_t i) {
        for (++i; i < ops.size(); ++i) {
            auto &n = ops[i].name;
            if (n == "Td" || n == "TD" || n == "T*" || n == "Tm" || n == "BT" || n == "ET" || n == "'" || n == "\"") return false;
            if (n == "Tj" || n == "TJ") return true;
        }
        return false;
    }
    /// Avance de cada letra de una fuente, en milésimas. En una vertical es negativo: hacia abajo.
    struct Metrics {
        bool cid, vertical = false; double scale = 1, dw = 1000; std::vector<double> w = std::vector<double>(65536, -1);
        bool isComplete = false; // `w` ya trae el valor de todas
        double width(size_t c) const { return (w[c] < 0 && !isComplete ? dw : w[c]) * scale; }
    };
    std::map<std::string, std::shared_ptr<Metrics>> measured;
    Metrics const &metrics(std::string const &font) {
        auto &m = measured[font];
        if (!m) m = std::make_shared<Metrics>(readMetrics(font));
        return *m;
    }
    Metrics readMetrics(std::string const &font) {
        auto f = resources().getKey("/Font").getKey(font);
        if (!f.isDictionary()) throw std::runtime_error("fuente desconocida");
        Metrics m; m.cid = f.getKey("/Subtype").isNameAndEquals("/Type0");
        if (m.cid) {
            auto e = f.getKey("/Encoding"); m.vertical = writesDown(f);
            if (m.vertical) {
                auto name = e.isName() ? e.getName() : ""; bool identity = name == "/Identity-V";
                // De dos bytes por letra. En las demás no se sabe dónde acaba cada una.
                if (!identity && name.find("UCS2") == std::string::npos && name.find("UTF16") == std::string::npos) throw std::runtime_error("codificación CID no admitida");
                auto d = f.getKey("/DescendantFonts").getArrayItem(0); auto dw = d.getKey("/DW2"), W = d.getKey("/W2");
                m.dw = dw.isArray() && dw.getArrayNItems() == 2 ? num(dw.getArrayItem(1)) : -1000;
                if (W.isArray() && !identity) throw std::runtime_error("codificación CID no admitida");
                for (int i = 0; W.isArray() && i + 1 < W.getArrayNItems();) {
                    int c = int(num(W.getArrayItem(i))); auto x = W.getArrayItem(i + 1);
                    if (x.isArray()) { for (int k = 0; k + 2 < x.getArrayNItems(); k += 3, ++c) if (c >= 0 && c < 65536) m.w[size_t(c)] = num(x.getArrayItem(k)); i += 2; }
                    else { for (int end = int(num(x)); c <= end && c < 65536; ++c) if (c >= 0) m.w[size_t(c)] = num(W.getArrayItem(i + 2)); i += 5; }
                }
                // Una letra vertical puede medir lo que sea, también hacia abajo: no hay valor libre para «no dice nada».
                for (auto &w : m.w) if (w == -1) w = m.dw;
                m.isComplete = true;
                return m;
            }
            if (!e.isNameAndEquals("/Identity-H")) throw std::runtime_error("codificación CID no admitida");
            auto d = f.getKey("/DescendantFonts").getArrayItem(0);
            if (d.getKey("/DW").isNumber()) m.dw = num(d.getKey("/DW"));
            auto W = d.getKey("/W");
            for (int i = 0; W.isArray() && i + 1 < W.getArrayNItems();) {
                int c = int(num(W.getArrayItem(i))); auto x = W.getArrayItem(i + 1);
                if (x.isArray()) { for (auto &v : x.getArrayAsVector()) { if (c >= 0 && c < 65536) m.w[c] = num(v); ++c; } i += 2; }
                else { for (int e = int(num(x)); c <= e && c < 65536; ++c) if (c >= 0) m.w[c] = num(W.getArrayItem(i + 2)); i += 3; }
            }
        } else {
            auto W = f.getKey("/Widths"); if (!W.isArray()) return standardMetrics(f);
            int c = int(num(f.getKey("/FirstChar")));
            for (auto &v : W.getArrayAsVector()) { if (c >= 0 && c < 256) m.w[c] = num(v); ++c; }
            m.dw = num(f.getKey("/FontDescriptor").isDictionary() ? f.getKey("/FontDescriptor").getKey("/MissingWidth") : OH::newInteger(0));
            if (f.getKey("/Subtype").isNameAndEquals("/Type3")) m.scale = 1000 * num(f.getKey("/FontMatrix").getArrayItem(0));
        }
        return m;
    }
    /// Las fuentes que trae todo programa de PDF pueden ir sin anchuras. Queda en -1 la letra que no se sabe cuánto mide.
    static Metrics standardMetrics(OH f) {
        auto unknown = std::runtime_error("fuente sin anchuras");
        if (!cqStandardWidths || f.getKey("/Subtype").isNameAndEquals("/Type3") || !f.getKey("/BaseFont").isName()) throw unknown;
        auto encoding = f.getKey("/Encoding"); if (encoding.isDictionary()) throw unknown;
        auto name = f.getKey("/BaseFont").getName();
        bool bold = name.find("Bold") != std::string::npos, italic = name.find("Italic") != std::string::npos || name.find("Oblique") != std::string::npos;
        int kind;
        if (name.find("Helvetica") == 1 || name.find("Arial") == 1) kind = bold ? 1 : 0;
        else if (name.find("Times") == 1) kind = 2 + (bold ? 1 : 0) + (italic ? 2 : 0);
        else if (name.find("Courier") == 1) kind = 6;
        else throw unknown;
        Metrics m; m.cid = false; m.dw = -1;
        // Fuera del alfabeto básico, cada codificación pone letras distintas.
        int last = encoding.isNameAndEquals("/WinAnsiEncoding") ? 255 : 126;
        for (int i = 32; i <= last; ++i) m.w[size_t(i)] = kind == 6 ? 600 : cqStandardWidths[kind * 224 + i - 32];
        return m;
    }
    /// Anchura de una letra que hace falta saber.
    static double known(Metrics const &m, size_t c) {
        if (!m.isComplete && m.w[c] < 0 && m.dw < 0) throw std::runtime_error("letra sin anchura");
        return m.width(c);
    }
    /// Avance del texto en milésimas del tamaño de fuente.
    double advance(Show &sh) {
        if (sh.st.size == 0) throw std::runtime_error("tamaño de letra no válido");
        auto &m = metrics(sh.st.font); double total = 0;
        for (auto &x : pieces(ops[sh.op])) {
            if (x.isNumber()) { total -= num(x); continue; }
            auto s = x.getStringValue();
            for (size_t i = 0; i < s.size(); i += m.cid ? 2 : 1) {
                size_t c = uint8_t(s[i]); if (m.cid) c = c << 8 | (i + 1 < s.size() ? uint8_t(s[i + 1]) : 0);
                total += known(m, c) + 1000 * (sh.st.tc + (!m.cid && c == 32 ? sh.st.tw : 0)) / sh.st.size;
            }
        }
        return total;
    }
    /// Copia privada de un subdiccionario de recursos, para no afectar a otras páginas.
    OH ownResource(std::string const &key) {
        auto r = resources(); r = r.isDictionary() ? r.shallowCopy() : OH::newDictionary();
        auto d = r.getKey(key); d = d.isDictionary() ? d.shallowCopy() : OH::newDictionary();
        r.replaceKey(key, d); page.replaceKey("/Resources", r); return d;
    }
    std::string addFont(const cq_font &f) {
        auto file = pdf.newStream(std::string(reinterpret_cast<const char *>(f.data), f.size));
        file.getDict().replaceKey("/Length1", OH::newInteger((long long)f.size));
        auto desc = OH::parse("<< /Type /FontDescriptor /FontName /PDFSimpleSans /Flags 32 /FontBBox [-665 -325 2000 1040] "
                              "/ItalicAngle 0 /Ascent 905 /Descent -212 /CapHeight 716 /StemV 80 >>");
        desc.replaceKey("/FontFile2", file);
        auto w = OH::newArray(); for (int i = 0; i < 224; ++i) w.appendItem(OH::newInteger(f.widths[i]));
        auto d = OH::parse("<< /Type /Font /Subtype /TrueType /BaseFont /PDFSimpleSans /FirstChar 32 /LastChar 255 /Encoding /WinAnsiEncoding >>");
        d.replaceKey("/Widths", w); d.replaceKey("/FontDescriptor", pdf.makeIndirectObject(desc));
        auto fonts = ownResource("/Font"); std::string name;
        for (int i = 1; fonts.hasKey(name = "/PSF" + std::to_string(i)); ++i) {}
        fonts.replaceKey(name, pdf.makeIndirectObject(d)); return name;
    }
    OH properties(Op &o) {
        if (o.name != "BDC" || o.args.size() != 2) return OH::newNull();
        auto props = o.args[1];
        if (!props.isName()) return props;
        auto all = resources().getKey("/Properties");
        return all.isDictionary() ? all.getKey(props.getName()) : OH::newNull();
    }

    /// Quita el texto alternativo guardado en la estructura de accesibilidad para una marca y sus antecesores.
    void cleanStructure(long long mcid) {
        auto parents = page.getKey("/StructParents"), root = pdf.getRoot().getKey("/StructTreeRoot");
        if (!parents.isInteger() || !root.isDictionary() || !root.getKey("/ParentTree").isDictionary()) return;
        OH list;
        QPDFNumberTreeObjectHelper tree(root.getKey("/ParentTree"), pdf);
        if (!tree.findObject(parents.getIntValue(), list) || !list.isArray() || mcid < 0 || mcid >= list.getArrayNItems()) return;
        cleanAncestors(list.getArrayItem(int(mcid)));
    }
    void cleanAncestors(OH e) {
        for (int depth = 0; e.isDictionary() && depth < 100 && !e.getKey("/Type").isNameAndEquals("/StructTreeRoot"); ++depth) {
            for (auto k : {"/ActualText", "/Alt", "/E", "/T"}) e.removeKey(k); // T: título, a menudo el propio texto
            e = e.getKey("/P");
        }
    }

    /// Aplica los cambios y quita el texto oculto (ActualText, Alt, E) de las marcas que los rodean.
    void apply(std::vector<Edit> edits, std::set<size_t> const &marks) {
        for (auto m : marks) {
            auto &o = ops[m]; auto props = properties(o);
            if (!props.isDictionary()) continue;
            if (props.getKey("/MCID").isInteger()) cleanStructure(props.getKey("/MCID").getIntValue());
            if (!props.hasKey("/ActualText") && !props.hasKey("/Alt") && !props.hasKey("/E")) continue;
            auto clean = props.shallowCopy();
            for (auto k : {"/ActualText", "/Alt", "/E"}) clean.removeKey(k);
            if (o.args[1].isName()) ownResource("/Properties").replaceKey(o.args[1].getName(), clean);
            else edits.push_back({o.start, o.end, o.args[0].unparse() + " " + clean.unparseResolved() + " BDC"});
        }
        // De atrás adelante: las posiciones anteriores no se desplazan.
        std::sort(edits.begin(), edits.end(), [](auto &a, auto &b) { return a.from != b.from ? a.from > b.from : a.to > b.to; });
        auto d = data;
        for (auto &e : edits) d.replace(e.from, e.to - e.from, " " + e.text + " ");
        page.replaceKey("/Contents", pdf.newStream(d));
        page.removeKey("/Thumb"); // miniatura incrustada: enseñaría el contenido anterior
    }

    /// Dibuja algo encima de todo, con el estado gráfico inicial de la página. Lo que ya había se ve igual.
    void append(std::string const &drawing) {
        static const std::set<std::string> state{"cm", "w", "J", "j", "M", "d", "ri", "i", "gs", "CS", "cs", "SC", "SCN", "sc", "scn", "G", "g", "RG", "rg",
                                                 "K", "k", "Tc", "Tw", "Tz", "TL", "Tf", "Tr", "Ts", "TD", "\"", "W", "W*"},
            path{"m", "l", "c", "v", "y", "h", "re", "W", "W*"};
        std::vector<Edit> edits; size_t depth = 0, open = 0; bool dirty = false, inText = false;
        for (auto &o : ops) {
            auto &n = o.name;
            if (n == "q") ++depth;
            // Un Q de más no hace nada, pero cerraría el nivel que se añade aquí.
            else if (n == "Q") { if (depth) --depth; else edits.push_back({o.start, o.end, ""}); }
            else if (n == "BT") inText = true;
            else if (n == "ET") inText = false;
            else if (n == "BMC" || n == "BDC") ++open;
            else if (n == "EMC") { if (open) --open; }
            else if (!depth && state.count(n)) dirty = true;
        }
        std::string end = "\n";
        if (!ops.empty() && path.count(ops.back().name)) end += "n ";
        if (inText) end += "ET ";
        end += times("EMC ", open) + times("Q ", depth);
        // Solo si hace falta: al añadir muchas cosas, los niveles no se acumulan.
        if (dirty) { edits.push_back({0, 0, "q"}); end += "Q "; }
        edits.push_back({data.size(), data.size(), end + "q " + drawing + "Q"});
        apply(edits, {});
    }

    /// Instrucción que sustituye a un texto borrado: conserva el salto de línea y el avance.
    std::string removal(Show &sh, double added = 0, std::string const &replacement = "") {
        auto &o = ops[sh.op]; std::string s;
        if (o.name == "'") s = "T* ";
        if (o.name == "\"") s = o.args[0].unparse() + " Tw " + o.args[1].unparse() + " Tc T* ";
        s += replacement;
        // Compensa el avance para que el texto siguiente no se mueva.
        if (nextIsRelative(sh.op)) s += "[" + fmt(added - advance(sh)) + "] TJ";
        return s;
    }

    /// Quita las imágenes y objetos que la página no dibuja. qpdf conserva los que se llaman igual que una fuente en uso.
    static void dropUnusedObjects(QPDF &pdf, OH page) {
        auto r = QPDFPageObjectHelper(page).getAttribute("/Resources", false), all = r.isDictionary() ? r.getKey("/XObject") : OH::newNull();
        if (!all.isDictionary()) return;
        Content c(pdf, page); std::set<std::string> used;
        for (auto &o : c.ops) if (o.name == "Do" && o.args.size() == 1 && o.args[0].isName()) {
            auto x = all.getKey(o.args[0].getName());
            // Un objeto sin recursos propios usa los de la página.
            if (x.isStream() && x.getDict().getKey("/Subtype").isNameAndEquals("/Form") && !x.getDict().hasKey("/Resources")) return;
            used.insert(o.args[0].getName());
        }
        auto keys = all.getKeys();
        if (std::all_of(keys.begin(), keys.end(), [&](auto &k) { return used.count(k) > 0; })) return;
        auto mine = c.ownResource("/XObject");
        for (auto &k : keys) if (!used.count(k)) mine.removeKey(k);
    }

    /// Quita de la página los recursos que ya no usa. Si otras páginas comparten el diccionario
    /// sin usar la imagen, también se limpia en ellas: si no, seguiría dentro del archivo.
    void dropUnusedResources(bool images) {
        // Los recursos heredados del árbol de páginas pasan a cada página; si no, seguirían citados allí.
        QPDFPageDocumentHelper(pdf).pushInheritedAttributesToPage();
        std::set<QPDFObjGen> shared;
        auto r = original;
        if (images) {
            if (r.isIndirect()) shared.insert(r.getObjGen());
            if (r.isDictionary() && r.getKey("/XObject").isIndirect()) shared.insert(r.getKey("/XObject").getObjGen());
        }
        QPDFPageObjectHelper(page).removeUnreferencedResources();
        if (images) dropUnusedObjects(pdf, page);
        if (shared.empty()) return;
        for (auto &other : QPDFPageDocumentHelper(pdf).getAllPages()) {
            if (other.getObjectHandle().getObjGen() == page.getObjGen()) continue;
            auto x = other.getAttribute("/Resources", false);
            if ((x.isIndirect() && shared.count(x.getObjGen())) ||
                (x.isDictionary() && x.getKey("/XObject").isIndirect() && shared.count(x.getKey("/XObject").getObjGen()))) {
                other.removeUnreferencedResources(); dropUnusedObjects(pdf, other.getObjectHandle());
            }
        }
    }
    void write(uint8_t **out, size_t *n) {
        QPDFWriter w(pdf); w.setOutputMemory(); w.write(); auto b = w.getBufferSharedPointer();
        *n = b->getSize(); *out = static_cast<uint8_t *>(malloc(*n)); memcpy(*out, b->getBuffer(), *n);
    }
};


template <class F> int guard(char *err, size_t n, F f) {
    try { f(); return 0; } catch (std::exception &e) { if (n) { strncpy(err, e.what(), n - 1); err[n - 1] = 0; } return 1; }
}
} // namespace
