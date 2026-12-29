// Desagrupar: el contenido de un objeto agrupado (formulario XObject) pasa a la página, donde se puede editar.
#include "matrix.hpp"
#include "purge.hpp"

namespace {
struct CannotOpen : std::runtime_error { using std::runtime_error::runtime_error; };
struct OnlyDrawings : std::runtime_error { using std::runtime_error::runtime_error; };

bool isForm(OH x) { return x.isStream() && x.getDict().getKey("/Subtype").isNameAndEquals("/Form"); }
bool isImage(OH x) { return x.isStream() && x.getDict().getKey("/Subtype").isNameAndEquals("/Image"); }
bool isShow(std::string const &n) { return n == "Tj" || n == "TJ" || n == "'" || n == "\""; }
bool isPaint(std::string const &n) {
    static const std::set<std::string> all{"S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "sh", "Do", "EI"};
    return all.count(n) > 0 || isShow(n);
}
std::string text(OH x) { return x.isIndirect() ? x.unparse() : x.unparseResolved(); }
/// ¿Son el mismo recurso?
bool equal(OH a, OH b) { return a.isIndirect() || b.isIndirect() ? a.isIndirect() && b.isIndirect() && a.getObjGen() == b.getObjGen() : text(a) == text(b); }

/// Lo que decide cómo se mezcla un grupo con lo que hay debajo.
struct Blend {
    bool fill = true, stroke = true, mode = true, mask = true; // true: lo normal, sin mezcla
    bool isPlain() const { return fill && stroke && mode && mask; }
    void set(OH gs) {
        if (!gs.isDictionary()) return;
        if (gs.hasKey("/ca")) fill = num(gs.getKey("/ca")) >= 1;
        if (gs.hasKey("/CA")) stroke = num(gs.getKey("/CA")) >= 1;
        if (gs.hasKey("/BM")) {
            auto m = gs.getKey("/BM"); if (m.isArray() && m.getArrayNItems() > 0) m = m.getArrayItem(0);
            mode = m.isNameAndEquals("/Normal") || m.isNameAndEquals("/Compatible");
        }
        if (gs.hasKey("/SMask")) mask = !gs.getKey("/SMask").isDictionary();
    }
};
struct Now {
    M ctm; Blend blend; bool white = false; // el relleno es blanco
    /// Un fondo blanco es como no haber pintado nada: mezclar con él da el mismo color.
    bool leavesBlank(std::string const &n) const { return white && blend.isPlain() && (n == "f" || n == "F" || n == "f*"); }
    void setFill(Op const &o) {
        auto &n = o.name; if (n != "g" && n != "rg" && n != "k" && n != "cs" && n != "sc" && n != "scn") return;
        white = n == "g" || n == "rg" || n == "k";
        for (auto &a : o.args) white = white && num(a) == (n == "k" ? 0 : 1);
    }
};

struct Opener {
    Content &c;
    size_t skipped = 0;          // la instrucción de la página que se abre
    std::set<QPDFObjGen> gone;   // grupos abiertos
    struct Lost { QPDFObjGen id; std::vector<OH> keys; };
    std::vector<Lost> untagged;  // los que pierden sus marcas de accesibilidad
    std::set<QPDFObjGen> elsewhere; bool looked = false;
    std::set<std::string> own;   // clases de recursos que ya son solo de esta página
    std::map<QPDFObjGen, bool> known;
    size_t written = 0;

    static std::vector<Op> parse(Content &c, std::string const &data) { Collector all; c.pdf.newStream(data).parseAsContents(&all); return std::move(all.ops); }
    static std::string read(OH x) { Pl_Buffer b("grupo"); x.pipeStreamData(&b, 0, qpdf_dl_specialized); return b.getString(); }
    static OH resource(OH resources, char const *kind, std::string const &name) {
        auto all = resources.isDictionary() ? resources.getKey(kind) : OH::newNull();
        return all.isDictionary() ? all.getKey(name) : OH::newNull();
    }

    /// ¿Hay texto o imágenes dentro?
    bool hasContent(OH x, OH outer, int level = 0) {
        auto found = known.find(x.getObjGen()); if (found != known.end()) return found->second;
        if (level > 20) return false;
        known[x.getObjGen()] = false; // por si se contiene a sí mismo
        auto r = x.getDict().getKey("/Resources"); if (!r.isDictionary()) r = outer;
        bool any = false;
        for (auto &o : parse(c, read(x))) {
            any |= isShow(o.name) || o.name == "EI";
            if (o.name == "Do" && o.args.size() == 1 && o.args[0].isName()) {
                auto inner = resource(r, "/XObject", o.args[0].getName());
                any |= isImage(inner) || (isForm(inner) && hasContent(inner, r, level + 1));
            }
            if (any) break;
        }
        return known[x.getObjGen()] = any;
    }

    // MARK: Transparencias

    struct Uses { bool alpha = false, blend = false; };
    /// Qué transparencias aparecen en unos recursos y en los objetos que contienen.
    void transparency(OH r, Uses &uses, std::set<QPDFObjGen> &seen) {
        if (!r.isDictionary()) return;
        if (auto all = r.getKey("/ExtGState"); all.isDictionary()) for (auto &k : all.getKeys()) {
            Blend b; b.set(all.getKey(k)); uses.blend |= !b.mode; uses.alpha |= !b.fill || !b.stroke || !b.mask;
        }
        if (auto all = r.getKey("/XObject"); all.isDictionary()) for (auto &k : all.getKeys()) {
            auto x = all.getKey(k); if (!x.isStream() || !seen.insert(x.getObjGen()).second) continue;
            uses.alpha |= x.getDict().getKey("/SMask").isStream();
            transparency(x.getDict().getKey("/Resources"), uses, seen);
        }
    }
    /// Cuántos componentes tiene el color con el que se mezcla un grupo; 0 si no lo dice.
    static int components(OH group) {
        auto s = group.isDictionary() ? group.getKey("/CS") : OH::newNull();
        if (s.isArray() && s.getArrayNItems() > 1 && s.getArrayItem(0).isNameAndEquals("/ICCBased") && s.getArrayItem(1).isStream()) return int(num(s.getArrayItem(1).getDict().getKey("/N")));
        if (s.isArray() && s.getArrayNItems() > 0) s = s.getArrayItem(0);
        if (!s.isName()) return 0;
        auto n = s.getName(); return n == "/DeviceCMYK" ? 4 : n == "/DeviceRGB" || n == "/CalRGB" ? 3 : n == "/DeviceGray" || n == "/CalGray" ? 1 : 0;
    }
    /// Un grupo transparente se mezcla aparte y después se pone sobre la página. Solo da lo mismo dibujarlo directamente en algunos casos.
    void checkGroup(OH x, OH resources, Blend const &blend, bool painted, bool alone) {
        auto g = x.getDict().getKey("/Group"); if (!g.isDictionary() || !g.getKey("/S").isNameAndEquals("/Transparency")) return;
        if (!blend.isPlain()) throw CannotOpen("grupo con transparencia");
        Uses uses; std::set<QPDFObjGen> seen; transparency(resources, uses, seen);
        auto isTrue = [&](char const *k) { return g.getKey(k).isBool() && g.getKey(k).getBoolValue(); };
        if (isTrue("/K") && (uses.alpha || uses.blend)) throw CannotOpen("grupo de cobertura");
        // Aunque no esté aislado: Vista Previa lo dibuja como si lo estuviera, y se vería distinto.
        if (uses.blend && painted) throw CannotOpen("grupo con mezcla sobre otro contenido");
        int mine = components(g), outer = components(c.page.getKey("/Group"));
        if (!mine || mine == outer || (!uses.alpha && !uses.blend)) return;
        if (!alone) throw CannotOpen("grupo con otro espacio de color");
        // No hay nada más en la página: se mezcla como lo hacía el grupo.
        auto fresh = g.shallowCopy(); fresh.removeKey("/K"); c.page.replaceKey("/Group", fresh);
    }

    // MARK: Recursos

    /// Se lee cada vez: al hacer propia otra clase de recursos, qpdf copia también las demás.
    OH all(char const *kind) { return own.insert(kind).second ? c.ownResource(kind) : c.resources().getKey(kind); }
    std::string freshName(char const *kind) {
        std::string name; auto mine = all(kind);
        for (size_t i = mine.getKeys().size() + 1; mine.hasKey(name = "/PSG" + std::to_string(i)); ++i) {}
        return name;
    }
    /// Pone un recurso del grupo en la página. Conserva el nombre si está libre o ya es el mismo.
    std::string bring(char const *kind, std::string const &name, OH value) {
        auto mine = all(kind);
        if (mine.hasKey(name) && equal(mine.getKey(name), value)) return name;
        auto chosen = mine.hasKey(name) ? freshName(kind) : name;
        mine.replaceKey(chosen, value); return chosen;
    }
    /// Los colores sin perfil toman el que digan los recursos de cada sitio.
    void checkDefaults(OH resources, bool alone) {
        for (auto k : {"/DefaultGray", "/DefaultRGB", "/DefaultCMYK"}) {
            auto a = resource(resources, "/ColorSpace", k), b = resource(c.resources(), "/ColorSpace", k);
            if ((a.isNull() && b.isNull()) || equal(a, b)) continue;
            if (!alone) throw CannotOpen("grupo con otros colores");
            if (a.isNull()) all("/ColorSpace").removeKey(k); else all("/ColorSpace").replaceKey(k, a);
        }
    }
    /// `copyStream` de qpdf deja sin datos la copia si después se hace indirecta: se copian aquí.
    OH copy(OH stream) {
        auto raw = stream.getRawStreamData(); auto fresh = c.pdf.newStream(std::string(reinterpret_cast<char *>(raw->getBuffer()), raw->getSize()));
        for (auto &k : stream.getDict().getKeys()) if (k != "/Length") fresh.getDict().replaceKey(k, stream.getDict().getKey(k));
        return fresh;
    }
    /// Un motivo se coloca según el objeto que lo usa: al pasar a la página, su matriz incluye la del grupo.
    OH placed(OH pattern, M const &ctm) {
        auto fresh = pattern.isStream() ? copy(pattern) : c.pdf.makeIndirectObject(pattern.shallowCopy());
        auto d = fresh.isStream() ? fresh.getDict() : fresh; M m;
        if (auto k = d.getKey("/Matrix"); k.isArray() && k.getArrayNItems() == 6) m = matrix(k);
        m = mul(m, ctm); auto list = OH::newArray();
        for (double v : {m.a, m.b, m.c, m.d, m.e, m.f}) list.appendItem(OH::newReal(v, 7));
        d.replaceKey("/Matrix", list); return fresh;
    }
    static M matrix(OH a) { return {num(a.getArrayItem(0)), num(a.getArrayItem(1)), num(a.getArrayItem(2)), num(a.getArrayItem(3)), num(a.getArrayItem(4)), num(a.getArrayItem(5))}; }

    // MARK: Accesibilidad

    /// Elementos de la estructura que corresponden a un número: una lista o, para un objeto entero, uno solo.
    OH parents(OH key) {
        auto root = c.pdf.getRoot().getKey("/StructTreeRoot"); OH found = OH::newNull();
        if (!key.isInteger() || !root.isDictionary() || !root.getKey("/ParentTree").isDictionary()) return found;
        QPDFNumberTreeObjectHelper tree(root.getKey("/ParentTree"), c.pdf);
        if (!tree.findObject(key.getIntValue(), found)) return OH::newNull();
        return found;
    }
    /// Pasa una marca del grupo a la página: el elemento de la estructura deja de citar al grupo. Devuelve su número nuevo, o -1.
    long long adopt(OH element, OH x, long long mcid) {
        if (!element.isDictionary()) return -1;
        auto fresh = OH::newDictionary(); bool found = false;
        auto matches = [&](OH k) {
            if (!k.isDictionary()) return false;
            if (mcid < 0) return k.getKey("/Obj").isStream() && k.getKey("/Obj").getObjGen() == x.getObjGen();
            return k.getKey("/Stm").isStream() && k.getKey("/Stm").getObjGen() == x.getObjGen() && k.getKey("/MCID").isInteger() && k.getKey("/MCID").getIntValue() == mcid;
        };
        auto kids = element.getKey("/K");
        if (kids.isArray()) { for (int i = 0; i < kids.getArrayNItems() && !found; ++i) if (matches(kids.getArrayItem(i))) { kids.setArrayItem(i, fresh); found = true; } }
        else if (matches(kids)) { element.replaceKey("/K", fresh); found = true; }
        if (!found) return -1;

        auto root = c.pdf.getRoot().getKey("/StructTreeRoot"); QPDFNumberTreeObjectHelper tree(root.getKey("/ParentTree"), c.pdf);
        auto key = c.page.getKey("/StructParents"); OH list = parents(key); long long at = key.isInteger() ? key.getIntValue() : -1;
        if (at < 0) {
            at = root.getKey("/ParentTreeNextKey").isInteger() ? root.getKey("/ParentTreeNextKey").getIntValue() : 0;
            for (auto &[used, value] : tree) at = std::max(at, used + 1);
            c.page.replaceKey("/StructParents", OH::newInteger(at)); root.replaceKey("/ParentTreeNextKey", OH::newInteger(at + 1));
        }
        list = list.isArray() ? list.shallowCopy() : OH::newArray();
        // Un número que tampoco use la página sin haberlo anotado.
        long long next = std::max<long long>(list.getArrayNItems(), lastMark() + 1);
        while (list.getArrayNItems() < next) list.appendItem(OH::newNull());
        list.appendItem(element); tree.insert(at, c.pdf.makeIndirectObject(list));
        fresh.replaceKey("/Type", OH::newName("/MCR")); fresh.replaceKey("/Pg", c.page); fresh.replaceKey("/MCID", OH::newInteger(next));
        return next;
    }
    long long highest = -2;
    long long lastMark() {
        if (highest > -2) return highest;
        highest = -1;
        for (auto &o : c.ops) if (auto p = c.properties(o); p.isDictionary() && p.getKey("/MCID").isInteger()) highest = std::max<long long>(highest, p.getKey("/MCID").getIntValue());
        return highest;
    }
    /// ¿Lo dibuja alguien más? Entonces su estructura no es solo de esta página.
    bool isShared(OH x) {
        if (looked) return elsewhere.count(x.getObjGen()) > 0;
        looked = true; std::vector<OH> pending;
        auto add = [&](OH r) {
            if (!r.isDictionary()) return;
            if (auto all = r.getKey("/XObject"); all.isDictionary()) for (auto &k : all.getKeys()) if (isForm(all.getKey(k))) pending.push_back(all.getKey(k));
        };
        for (auto &p : QPDFPageDocumentHelper(c.pdf).getAllPages()) if (p.getObjectHandle().getObjGen() != c.page.getObjGen()) add(p.getAttribute("/Resources", false));
        auto mine = c.original;
        for (size_t i = 0; i < c.ops.size(); ++i) {
            auto &o = c.ops[i]; if (i == skipped || o.name != "Do" || o.args.size() != 1 || !o.args[0].isName()) continue;
            auto other = resource(mine, "/XObject", o.args[0].getName()); if (isForm(other)) pending.push_back(other);
        }
        while (!pending.empty()) {
            auto o = pending.back(); pending.pop_back();
            if (elsewhere.insert(o.getObjGen()).second) add(o.getDict().getKey("/Resources"));
        }
        return elsewhere.count(x.getObjGen()) > 0;
    }

    // MARK: Abrir

    /// Instrucciones que dibujan lo mismo que el grupo. `now`: el estado en el punto donde se dibujaba.
    std::string open(OH x, OH outer, Now now, bool painted, bool alone, std::vector<QPDFObjGen> inside) {
        if (inside.size() > 20 || std::count(inside.begin(), inside.end(), x.getObjGen())) throw CannotOpen("demasiados niveles");
        inside.push_back(x.getObjGen());
        auto d = x.getDict(), b = d.getKey("/BBox"), r = d.getKey("/Resources"); if (!r.isDictionary()) r = outer;
        if (!b.isArray() || b.getArrayNItems() != 4 || d.hasKey("/Ref")) throw CannotOpen("grupo sin tamaño");
        checkDefaults(r, alone); checkGroup(x, r, now.blend, painted, alone);

        std::string start = "q ", end;
        if (auto m = d.getKey("/Matrix"); m.isArray() && m.getArrayNItems() == 6) {
            now.ctm = mul(matrix(m), now.ctm); auto k = matrix(m);
            if (k.a != 1 || k.b != 0 || k.c != 0 || k.d != 1 || k.e != 0 || k.f != 0) { for (auto &v : m.getArrayAsVector()) start += v.unparseResolved() + " "; start += "cm "; }
        }
        const M base = now.ctm; // con la que empieza su contenido
        double x0 = std::min(num(b.getArrayItem(0)), num(b.getArrayItem(2))), x1 = std::max(num(b.getArrayItem(0)), num(b.getArrayItem(2)));
        double y0 = std::min(num(b.getArrayItem(1)), num(b.getArrayItem(3))), y1 = std::max(num(b.getArrayItem(1)), num(b.getArrayItem(3)));
        if (!coversPage(now.ctm, x0, y0, x1, y1)) start += fmt(x0) + " " + fmt(y0) + " " + fmt(x1 - x0) + " " + fmt(y1 - y0) + " re W n ";
        if (d.getKey("/OC").isDictionary()) { start += "/OC " + bring("/Properties", "/PSGOC", d.getKey("/OC")) + " BDC "; end = "EMC " + end; }

        // Marcas de accesibilidad: solo se pasan si el grupo era de esta página nada más.
        bool shared = isShared(x), lost = false; auto list = parents(d.getKey("/StructParents"));
        if (d.hasKey("/StructParent")) {
            auto n = shared ? -1 : adopt(parents(d.getKey("/StructParent")), x, -1);
            if (n >= 0) { start += "/Span <</MCID " + std::to_string(n) + ">> BDC "; end = "EMC " + end; } else lost = true;
        }

        auto data = read(x); auto ops = parse(c, data);
        written += data.size(); if (written > 200'000'000) throw CannotOpen("grupo demasiado grande");
        std::vector<Edit> edits; std::vector<Now> stack; std::map<std::string, std::string> names; std::map<long long, long long> marks;
        size_t open = 0; bool inText = false;
        auto renamed = [&](char const *kind, std::string const &name) {
            auto key = std::string(kind) + name; auto found = names.find(key); if (found != names.end()) return found->second;
            auto value = resource(r, kind, name);
            // Falta también en el grupo: que no lo encuentre por casualidad en la página.
            if (value.isNull()) return names[key] = resource(c.resources(), kind, name).isNull() ? name : freshName(kind);
            if (std::string(kind) == "/Pattern") value = placed(value, base);
            return names[key] = std::string(kind) == "/Pattern" ? addPattern(value) : bring(kind, name, value);
        };
        auto joined = [](std::vector<OH> const &args) { std::string s; for (auto a : args) s += (a.isString() ? a.unparseBinary() : a.unparseResolved()) + " "; return s; };
        auto rename = [&](Op &o, char const *kind, size_t at) {
            auto fresh = renamed(kind, o.args[at].getName()); if (fresh == o.args[at].getName()) return;
            auto args = o.args; args[at] = OH::newName(fresh); edits.push_back({o.start, o.end, joined(args) + o.name});
        };
        auto isSpace = [](OH a) {
            static const std::set<std::string> device{"/DeviceGray", "/DeviceRGB", "/DeviceCMYK", "/Pattern", "/G", "/RGB", "/CMYK", "/I", "/Indexed"};
            return a.isName() && !device.count(a.getName());
        };
        for (size_t i = 0; i < ops.size(); ++i) {
            auto &o = ops[i]; auto &n = o.name; auto &a = o.args; bool named = !a.empty() && a.back().isName(); now.setFill(o);
            if (n == "q") stack.push_back(now);
            else if (n == "Q") {
                // Uno de más cerraría el nivel que envuelve al grupo.
                if (stack.empty()) edits.push_back({o.start, o.end, ""}); else { now = stack.back(); stack.pop_back(); }
            } else if (n == "cm" && a.size() == 6) now.ctm = mul({num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5])}, now.ctm);
            else if (n == "BT") inText = true;
            else if (n == "ET") inText = false;
            else if (n == "gs" && named) { now.blend.set(resource(r, "/ExtGState", a[0].getName())); rename(o, "/ExtGState", 0); }
            else if (n == "Tf" && a.size() == 2 && a[0].isName()) rename(o, "/Font", 0);
            else if ((n == "cs" || n == "CS") && named && isSpace(a[0])) rename(o, "/ColorSpace", 0);
            else if ((n == "scn" || n == "SCN") && named) rename(o, "/Pattern", a.size() - 1);
            else if (n == "sh" && named) rename(o, "/Shading", 0);
            else if (n == "ID") {
                for (size_t k = 0; k + 1 < a.size(); k += 2)
                    if ((a[k].isNameAndEquals("/CS") || a[k].isNameAndEquals("/ColorSpace")) && isSpace(a[k + 1])) { rename(o, "/ColorSpace", k + 1); break; }
            } else if (n == "BMC") ++open;
            else if (n == "EMC") { if (open) --open; else edits.push_back({o.start, o.end, ""}); }
            else if ((n == "BDC" || n == "DP") && a.size() == 2) {
                if (n == "BDC") ++open;
                auto props = a[1].isName() ? resource(r, "/Properties", a[1].getName()) : a[1];
                if (props.isDictionary() && props.getKey("/MCID").isInteger()) {
                    auto old = props.getKey("/MCID").getIntValue(); auto found = marks.find(old);
                    if (found == marks.end()) found = marks.emplace(old, !shared && list.isArray() && old >= 0 && old < list.getArrayNItems() ? adopt(list.getArrayItem(int(old)), x, old) : -1).first;
                    auto fresh = props.shallowCopy();
                    if (found->second >= 0) fresh.replaceKey("/MCID", OH::newInteger(found->second)); else { fresh.removeKey("/MCID"); lost = true; }
                    edits.push_back({o.start, o.end, a[0].unparse() + " " + fresh.unparseResolved() + " " + n});
                } else if (a[1].isName()) rename(o, "/Properties", 1);
            } else if (n == "Do" && named) {
                auto inner = resource(r, "/XObject", a[0].getName());
                if (isForm(inner) && !inText && hasContent(inner, r)) {
                    try {
                        edits.push_back({o.start, o.end, this->open(inner, r, now, painted, false, inside)}); painted = true; continue;
                    } catch (CannotOpen &) {} // ese se queda como estaba
                }
                if (isForm(inner) && !inner.getDict().hasKey("/Resources")) {
                    // Usaba los recursos de este grupo: ahora los lleva consigo.
                    auto fresh = copy(inner); fresh.getDict().replaceKey("/Resources", r);
                    auto name = freshName("/XObject"); all("/XObject").replaceKey(name, fresh);
                    edits.push_back({o.start, o.end, name + " Do"});
                } else rename(o, "/XObject", 0);
            }
            painted |= isPaint(n) && !now.leavesBlank(n);
        }
        static const std::set<std::string> path{"m", "l", "c", "v", "y", "h", "re", "W", "W*"};
        std::string close = "\n"; if (!ops.empty() && path.count(ops.back().name)) close += "n ";
        if (inText) close += "ET ";
        close += times("EMC ", open) + times("Q ", stack.size());
        for (size_t i = edits.size(); i-- > 0;) data.replace(edits[i].from, edits[i].to - edits[i].from, " " + edits[i].text + " ");
        gone.insert(x.getObjGen()); if (lost) untagged.push_back({x.getObjGen(), {d.getKey("/StructParents"), d.getKey("/StructParent")}});
        return start + "\n" + data + close + end + "Q";
    }
    std::string addPattern(OH value) { auto name = freshName("/Pattern"); all("/Pattern").replaceKey(name, value); return name; }

    /// Un recorte que deja ver la página entera no hace falta.
    bool coversPage(M const &m, double x0, double y0, double x1, double y1) {
        if ((m.b != 0 || m.c != 0) && (m.a != 0 || m.d != 0)) return false;
        QPDFPageObjectHelper helper(c.page); auto box = helper.getAttribute("/CropBox", false); if (!box.isRectangle()) box = helper.getAttribute("/MediaBox", false);
        if (!box.isRectangle()) return false;
        auto v = box.getArrayAsRectangle(); double ax = x0 * m.a + y0 * m.c + m.e, ay = x0 * m.b + y0 * m.d + m.f, bx = x1 * m.a + y1 * m.c + m.e, by = x1 * m.b + y1 * m.d + m.f;
        const double e = 0.02;
        return std::min(ax, bx) <= std::min(v.llx, v.urx) + e && std::max(ax, bx) >= std::max(v.llx, v.urx) - e &&
               std::min(ay, by) <= std::min(v.lly, v.ury) + e && std::max(ay, by) >= std::max(v.lly, v.ury) - e;
    }

    void run(int index, int expected) {
        auto r = c.resources(); std::vector<size_t> groups; size_t paints = 0;
        for (size_t i = 0; i < c.ops.size(); ++i) {
            auto &o = c.ops[i]; paints += isPaint(o.name);
            if (o.name == "Do" && o.args.size() == 1 && o.args[0].isName() && isForm(resource(r, "/XObject", o.args[0].getName()))) groups.push_back(i);
        }
        if (int(groups.size()) != expected || index < 0 || index >= expected) throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
        skipped = groups[size_t(index)];
        Now now; std::vector<Now> stack; bool painted = false, inText = false;
        for (size_t i = 0; i < skipped; ++i) {
            auto &o = c.ops[i]; auto &n = o.name; auto &a = o.args; now.setFill(o); painted |= isPaint(n) && !now.leavesBlank(n);
            if (n == "q") stack.push_back(now);
            else if (n == "Q") { if (!stack.empty()) { now = stack.back(); stack.pop_back(); } }
            else if (n == "cm" && a.size() == 6) now.ctm = mul({num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5])}, now.ctm);
            else if (n == "gs" && a.size() == 1 && a[0].isName()) now.blend.set(resource(r, "/ExtGState", a[0].getName()));
            else if (n == "BT") inText = true;
            else if (n == "ET") inText = false;
        }
        auto x = resource(r, "/XObject", c.ops[skipped].args[0].getName());
        if (inText) throw CannotOpen("grupo dentro de un texto");
        if (!hasContent(x, r)) throw OnlyDrawings("solo dibujos");
        auto body = open(x, r, now, painted, paints == 1, {});
        c.apply({{c.ops[skipped].start, c.ops[skipped].end, body}}, {});
        c.dropUnusedResources(true); purge(c.pdf, c.page, gone);
        // Si el grupo ya no está en el archivo, tampoco debe quedar lo que decía de él la estructura.
        for (auto &old : untagged) {
            if (!c.pdf.getObject(old.id).isNull()) continue;
            for (auto &k : old.keys) {
                auto e = parents(k);
                if (e.isArray()) for (auto each : e.getArrayAsVector()) c.cleanAncestors(each); else c.cleanAncestors(e);
            }
        }
    }
};
} // namespace

int cq_ungroup(const uint8_t *p, size_t n, const char *password, int page, int index, int expectedTexts, int expectedImages, int expectedGroups,
               uint8_t **out, size_t *on, char *err, size_t en) {
    int special = 0;
    int status = guard(err, en, [&] {
        Content c(p, n, page, password);
        if (int(c.shows.size()) != expectedTexts || int(c.images.size()) != expectedImages) throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
        try { Opener{c}.run(index, expectedGroups); } catch (CannotOpen &) { special = 2; throw; } catch (OnlyDrawings &) { special = 3; throw; }
        c.write(out, on);
    });
    return status && special ? special : status;
}
