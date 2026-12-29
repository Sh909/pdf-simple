// Censura: quita del archivo todo lo que toca una zona de la página y deja un recuadro negro en su lugar.
#include "blank.hpp"
#include "removal.hpp"
#include <map>

namespace {
struct Zone {
    Polygon box;  // lo que se tapa y se borra
    Polygon core; // lo que tiene que tocar una letra para borrarse
};

// MARK: Trazados

/// Línea o curva, en coordenadas de la página.
struct Segment { bool curve; Point p[4]; }; // una línea usa el primero y el último
struct Outline { std::vector<Segment> segments; Point start; bool closed = false; };

Segment lineTo(Point a, Point b) { return {false, {a, a, b, b}}; }
bool same(Point a, Point b) { return std::hypot(a.x - b.x, a.y - b.y) < 1e-6; }

/// Añade a `out` las partes del segmento que quedan fuera de la zona. Devuelve si ha quitado algo.
bool outside(Segment const &s, Polygon const &zone, std::vector<Segment> &out, int level = 0) {
    double sign = signedArea(zone) < 0 ? -1 : 1; const double margin = 0.01;
    // Una línea dentro del borde no cuenta como dentro.
    double enter = 0, leave = 1; bool apart = false, inside = true;
    for (size_t side = 0; side < zone.size(); ++side) {
        double most = -1e18, least = 1e18, d[4];
        for (int i = 0; i < 4; ++i) { d[i] = depth(zone, side, sign, s.p[i]) - margin; most = std::max(most, d[i]); least = std::min(least, d[i]); }
        apart |= most <= 0; inside &= least > 0;
        if (d[0] <= 0 && d[3] > 0) enter = std::max(enter, d[0] / (d[0] - d[3]));
        if (d[0] > 0 && d[3] <= 0) leave = std::min(leave, d[0] / (d[0] - d[3]));
    }
    if (apart) { out.push_back(s); return false; }
    if (inside) return true;
    auto at = [&](double t) { return Point{s.p[0].x + (s.p[3].x - s.p[0].x) * t, s.p[0].y + (s.p[3].y - s.p[0].y) * t}; };
    double size = 0;
    for (int i = 1; i < 4; ++i) size = std::max(size, std::hypot(s.p[i].x - s.p[0].x, s.p[i].y - s.p[0].y));
    if (!s.curve || size < 0.2 || level > 24) {
        if (enter >= leave) { out.push_back(s); return false; }
        if (enter > 0) out.push_back(lineTo(s.p[0], at(enter)));
        if (leave < 1) out.push_back(lineTo(at(leave), s.p[3]));
        return true;
    }
    auto half = [](Point a, Point b) { return Point{(a.x + b.x) / 2, (a.y + b.y) / 2}; };
    auto a = half(s.p[0], s.p[1]), b = half(s.p[1], s.p[2]), c = half(s.p[2], s.p[3]), ab = half(a, b), bc = half(b, c), m = half(ab, bc);
    std::vector<Segment> parts; bool cut = outside({true, {s.p[0], a, ab, m}}, zone, parts, level + 1);
    cut |= outside({true, {m, bc, c, s.p[3]}}, zone, parts, level + 1);
    if (cut) out.insert(out.end(), parts.begin(), parts.end()); else out.push_back(s);
    return cut;
}

/// Quita de un trazado lo que cae en las zonas. En un relleno, une los cortes con una recta: como la zona es convexa,
/// la recta va por dentro de ella y la forma no cambia fuera. Una línea se queda cortada.
bool cut(Outline &o, std::vector<Zone> const &zones, bool filled) {
    bool any = false; auto segments = o.segments;
    if ((filled || o.closed) && !segments.empty() && !same(segments.back().p[3], o.start)) segments.push_back(lineTo(segments.back().p[3], o.start));
    for (auto &zone : zones) {
        std::vector<Segment> out; bool changed = false;
        for (auto &s : segments) changed |= outside(s, zone.box, out);
        if (!changed) continue;
        any = true; segments.clear();
        for (auto &s : out) {
            if (filled && !segments.empty() && !same(segments.back().p[3], s.p[0])) segments.push_back(lineTo(segments.back().p[3], s.p[0]));
            segments.push_back(s);
        }
        if (filled && !segments.empty() && !same(segments.back().p[3], segments.front().p[0])) segments.push_back(lineTo(segments.back().p[3], segments.front().p[0]));
    }
    // Una figura cerrada que ahora tiene un corte empieza en él: así conserva la esquina de su primer punto.
    if (any && !filled && o.closed && !segments.empty() && same(segments.back().p[3], segments.front().p[0]))
        for (size_t i = 1; i < segments.size(); ++i) if (!same(segments[i - 1].p[3], segments[i].p[0])) { std::rotate(segments.begin(), segments.begin() + long(i), segments.end()); break; }
    if (any) { o.segments = segments; o.closed = filled; if (!segments.empty()) o.start = segments.front().p[0]; }
    return any;
}

std::string write(std::vector<Outline> const &outlines, M const &toUser) {
    std::string s;
    // Suficientes decimales aunque la página esté muy ampliada.
    double k = std::max({std::fabs(toUser.a), std::fabs(toUser.b), std::fabs(toUser.c), std::fabs(toUser.d), 1e-9});
    int digits = std::clamp(int(std::ceil(4 - std::log10(k))), 3, 12);
    auto at = [&](Point p) { p = mapped(toUser, p); return OH::newReal(p.x, digits).unparse() + " " + OH::newReal(p.y, digits).unparse() + " "; };
    for (auto &o : outlines) {
        if (o.segments.empty()) continue;
        Point pen{NAN, NAN};
        for (auto &g : o.segments) {
            if (std::isnan(pen.x) || !same(pen, g.p[0])) s += at(g.p[0]) + "m ";
            s += g.curve ? at(g.p[1]) + at(g.p[2]) + at(g.p[3]) + "c " : at(g.p[3]) + "l ";
            pen = g.p[3];
        }
        if (o.closed) s += "h ";
    }
    return s;
}

// MARK: Contenido

struct Graphics {
    M ctm; std::string font; double size = 0, tc = 0, tw = 0, th = 1, tl = 0, rise = 0;
    OH fill = OH::newNull(), stroke = OH::newNull(); // motivos en uso
};

bool hasItems(OH d) { return d.isDictionary() && !d.getKeys().empty(); }
/// ¿Contiene letras o imágenes, y no solo un adorno?
bool holdsContent(OH stream) {
    if (!stream.isStream()) return false;
    auto r = stream.getDict().getKey("/Resources");
    if (r.isDictionary() && (hasItems(r.getKey("/XObject")) || hasItems(r.getKey("/Font")))) return true;
    Collector c; stream.parseAsContents(&c);
    return std::any_of(c.ops.begin(), c.ops.end(), [](Op &o) { return o.name == "BI" || o.name == "Do" || o.name == "Tj" || o.name == "TJ"; });
}

void dropUnused(QPDF &pdf, OH page);
bool redactContent(Content &c, Graphics const &start, std::vector<Zone> const &zones, Decoder const &decode, const int *standard, bool &whole, std::set<QPDFObjGen> &gone, int level);

struct Redactor {
    Content &c; std::vector<Zone> const &zones; Decoder const &decode; const int *standard; bool &whole;
    std::set<QPDFObjGen> &gone; Graphics start; int level = 0;
    std::vector<Edit> edits; std::set<size_t> marked; bool hasInline = false;
    std::map<std::string, std::unique_ptr<Content::Metrics>> known;

    bool touches(Polygon const &p) const {
        return std::any_of(zones.begin(), zones.end(), [&](Zone const &z) { return area(clip(p, z.box)) > 1e-3; });
    }
    bool isInside(Polygon const &p) const { return std::any_of(zones.begin(), zones.end(), [&](Zone const &z) { return contains(z.box, p); }); }
    bool touchesLetter(Polygon const &p) const {
        double size = area(p);
        return size > 0 && std::any_of(zones.begin(), zones.end(), [&](Zone const &z) { return area(clip(p, z.core)) > std::min(0.01 * size, 0.005 * area(z.core)); });
    }
    void remove(size_t first, size_t last, std::string const &instead, std::vector<size_t> const &marks) {
        edits.push_back({c.ops[first].start, c.ops[last].end, instead}); marked.insert(marks.begin(), marks.end());
    }

    // MARK: Texto

    /// Anchuras de la fuente; nulo si no se pueden saber.
    Content::Metrics *metrics(std::string const &font) {
        auto found = known.find(font);
        if (found != known.end()) return found->second.get();
        std::unique_ptr<Content::Metrics> m;
        try { m = std::make_unique<Content::Metrics>(c.metrics(font)); } catch (std::exception &) { m = standardMetrics(font); }
        return (known[font] = std::move(m)).get();
    }
    /// Las fuentes que trae todo programa de PDF pueden ir sin anchuras.
    std::unique_ptr<Content::Metrics> standardMetrics(std::string const &font) {
        auto all = c.resources().getKey("/Font"); auto f = all.isDictionary() ? all.getKey(font) : OH::newNull();
        if (!standard || !f.isDictionary() || f.getKey("/Subtype").isNameAndEquals("/Type0") || f.getKey("/Subtype").isNameAndEquals("/Type3") || !f.getKey("/BaseFont").isName()) return nullptr;
        auto encoding = f.getKey("/Encoding"); if (encoding.isDictionary()) return nullptr;
        auto name = f.getKey("/BaseFont").getName();
        bool bold = name.find("Bold") != std::string::npos, italic = name.find("Italic") != std::string::npos || name.find("Oblique") != std::string::npos;
        int kind;
        if (name.find("Helvetica") == 1 || name.find("Arial") == 1) kind = bold ? 1 : 0;
        else if (name.find("Times") == 1) kind = 2 + (bold ? 1 : 0) + (italic ? 2 : 0);
        else if (name.find("Courier") == 1) kind = 6;
        else return nullptr;
        auto m = std::make_unique<Content::Metrics>(); m->cid = false; m->dw = -1;
        // Fuera del alfabeto básico, cada codificación pone letras distintas.
        int last = encoding.isNameAndEquals("/WinAnsiEncoding") ? 255 : 126;
        for (int i = 32; i <= last; ++i) m->w[size_t(i)] = kind == 6 ? 600 : standard[kind * 224 + i - 32];
        return m;
    }
    /// Altura de las letras sobre la línea, en unidades del tamaño.
    std::pair<double, double> heights(std::string const &font) {
        auto all = c.resources().getKey("/Font"); auto f = all.isDictionary() ? all.getKey(font) : OH::newNull();
        if (!f.isDictionary()) return {-0.1, 0.7};
        if (f.getKey("/Subtype").isNameAndEquals("/Type3")) {
            auto box = f.getKey("/FontBBox"), m = f.getKey("/FontMatrix");
            if (box.isArray() && box.getArrayNItems() == 4 && m.isArray() && m.getArrayNItems() == 6) {
                double k = num(m.getArrayItem(3)), a = k * num(box.getArrayItem(1)), b = k * num(box.getArrayItem(3));
                if (std::fabs(b - a) > 0.05) return {std::min(a, b), std::max(a, b)};
            }
            return {-0.1, 0.7};
        }
        if (f.getKey("/DescendantFonts").isArray()) f = f.getKey("/DescendantFonts").getArrayItem(0);
        auto d = f.isDictionary() ? f.getKey("/FontDescriptor") : OH::newNull();
        if (d.isDictionary()) {
            // Los símbolos matemáticos grandes cuelgan de la línea en vez de apoyarse en ella.
            double up = num(d.getKey("/Ascent")) / 1000, down = num(d.getKey("/Descent")) / 1000;
            if (up < 0.3 && down < -0.5) return {std::max(down, -4.0), std::max(up, 0.1)};
        }
        return {-0.1, 0.7};
    }

    void text(size_t index, Graphics &g, M &tm, std::vector<size_t> const &marks, std::string prefix) {
        auto &o = c.ops[index]; auto m = metrics(g.font); auto [low, high] = heights(g.font);
        auto all = c.resources().getKey("/Font"); auto f = all.isDictionary() ? all.getKey(g.font) : OH::newNull();
        bool type0 = f.isDictionary() && f.getKey("/Subtype").isNameAndEquals("/Type0"), vertical = false;
        if (type0 && f.getKey("/Encoding").isName()) { auto e = f.getKey("/Encoding").getName(); vertical = e == "/V" || (e.size() > 2 && e.substr(e.size() - 2) == "-V"); }
        else if (type0 && f.getKey("/Encoding").isStream()) vertical = integer(f.getKey("/Encoding").getDict(), "/WMode") == 1;
        auto box = [&](double x0, double y0, double x1, double y1) {
            return mapped(mul(tm, g.ctm), Polygon{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}});
        };
        auto advance = [&](double x) { vertical ? tm = mul({1, 0, 0, 1, 0, x}, tm) : tm = mul({1, 0, 0, 1, x * g.th, 0}, tm); };
        bool measured = m && g.size != 0;
        if (measured) for (auto &x : Content::pieces(o)) if (x.isString()) for (unsigned char ch : x.getStringValue()) measured &= m->cid || m->width(ch) >= 0 || m->dw >= 0;
        if (!measured) {
            // Sin anchuras no se sabe qué letra está en la zona: va entero.
            double length = 0; auto start = tm;
            for (auto &x : Content::pieces(o)) length += x.isNumber() ? -num(x) / 1000 * g.size : double(x.getStringValue().size()) * 0.5 * (g.size + (type0 ? g.tc : 2 * g.tc));
            auto p = vertical ? box(-0.5 * g.size, -length, 0.5 * g.size, 0) : box(0, low * g.size + g.rise, length * g.th, high * g.size + g.rise);
            tm = start; advance(vertical ? -length : length);
            if (!touchesLetter(p)) return;
            if (c.nextIsRelative(index)) throw Unsupported("texto que no se puede medir");
            whole = true; remove(index, index, prefix, marks);
            return;
        }
        std::vector<OH> kept; std::string letters; double gap = 0; bool cut = false, wasCut = false;
        auto flush = [&] { if (!letters.empty()) { kept.push_back(OH::newString(letters)); letters.clear(); } };
        auto skip = [&](double n) { flush(); gap += n; };
        for (auto &x : Content::pieces(o)) {
            if (x.isNumber()) { skip(num(x)); advance(-num(x) / 1000 * g.size); continue; }
            if (!x.isString()) continue;
            auto s = x.getStringValue(); size_t step = m->cid ? 2 : 1;
            for (size_t i = 0; i < s.size(); i += step) {
                auto code = s.substr(i, step); size_t n = uint8_t(code[0]); if (m->cid) n = n << 8 | (code.size() > 1 ? uint8_t(code[1]) : 0);
                double w = m->width(n), more = g.tc + (!m->cid && n == 32 ? g.tw : 0), wide = w / 1000 * g.size * g.th, side = 0.18 * wide;
                auto p = box(side, low * g.size + g.rise, wide - side, high * g.size + g.rise);
                // Un acento suelto no ocupa sitio: va con la letra anterior.
                bool isMark = std::fabs(w) < 1, hit;
                if (isMark) { double e = 0.1 * g.size; hit = wasCut || touchesLetter(box(-e, low * g.size + g.rise, e, high * g.size + g.rise)); }
                else hit = touchesLetter(p);
                if (hit) { cut = true; skip(-(w + 1000 * more / g.size)); }
                else { if (gap != 0) { kept.push_back(OH::newReal(gap, 4)); gap = 0; } letters += code; }
                wasCut = hit; advance(w / 1000 * g.size + more);
            }
        }
        if (!cut) return;
        flush();
        // El hueco final solo hace falta si detrás sigue la misma línea: no se deja escrito cuánto medía lo borrado.
        if (gap != 0 && c.nextIsRelative(index)) kept.push_back(OH::newReal(gap, 4));
        std::string s = prefix;
        if (!kept.empty()) { s += "["; for (auto &x : kept) s += x.isString() ? x.unparseBinary() : x.unparse() + " "; s += "] TJ"; }
        remove(index, index, s, marks);
    }

    // MARK: Trazados

    void paint(size_t first, size_t last, std::vector<Outline> const &path, Graphics const &g, std::vector<size_t> const &marks, bool clips, bool evenOddClip) {
        auto n = c.ops[last].name; bool closes = n == "s" || n == "b" || n == "b*";
        bool fills = n[0] == 'f' || n[0] == 'F' || n[0] == 'B' || n[0] == 'b', strokes = n[0] == 'S' || n[0] == 's' || n[0] == 'B' || n[0] == 'b';
        if (!fills && !strokes && !clips) return;
        // Un motivo puede llevar dentro letras o imágenes, que no son un trazado.
        if ((fills && g.fill.isStream()) || (strokes && g.stroke.isStream())) {
            Point a{1e18, 1e18}, b{-1e18, -1e18};
            for (auto &o : path) for (auto &s : o.segments) for (auto &p : s.p) { a = {std::min(a.x, p.x), std::min(a.y, p.y)}; b = {std::max(b.x, p.x), std::max(b.y, p.y)}; }
            Polygon box{a, {b.x, a.y}, b, {a.x, b.y}};
            if (a.x < b.x && a.y < b.y && touches(box) && !isInside(box) && ((fills && holdsContent(g.fill)) || (strokes && holdsContent(g.stroke)))) throw Unsupported("relleno con contenido");
        }
        auto filled = path, stroked = path; bool any = false;
        if (closes && !stroked.empty()) stroked.back().closed = true;
        for (auto &o : filled) any |= cut(o, zones, true);
        for (auto &o : stroked) any |= cut(o, zones, false);
        if (!any) return;
        M back; try { back = inverse(g.ctm); } catch (std::exception &) { remove(first, last, clips ? "0 0 0 0 re W n" : "", marks); return; }
        std::string s; auto shape = write(filled, back), line = write(stroked, back);
        if (fills && !shape.empty()) s += shape + (n.back() == '*' ? "f* " : "f ");
        if (strokes && !line.empty()) s += line + "S ";
        // Un recorte sin nada dentro sigue sin dejar ver nada.
        if (clips) s += (shape.empty() ? "0 0 0 0 re " : shape) + (evenOddClip ? "W* n " : "W n ");
        remove(first, last, s, marks);
    }

    // MARK: Recorrido

    OH resource(char const *kind, std::string const &name) {
        auto r = c.resources(); auto d = r.isDictionary() ? r.getKey(kind) : OH::newNull();
        return d.isDictionary() ? d.getKey(name) : OH::newNull();
    }
    /// Una transparencia puede dibujarse con otro objeto, que también puede enseñar lo que hay en la zona.
    void state(size_t index, Graphics &g, OH d, std::vector<size_t> const &marks) {
        if (!d.isDictionary()) return;
        if (d.getKey("/Font").isArray()) { g.font = ""; g.size = num(d.getKey("/Font").getArrayItem(1)); }
        auto mask = d.getKey("/SMask"); if (!mask.isDictionary() || !mask.getKey("/G").isStream()) return;
        auto fresh = form(mask.getKey("/G"), g);
        if (fresh.isNull()) return;
        if (!fresh.isStream()) { // estaba entera en la zona: no enseña nada
            fresh = c.pdf.newStream(""); auto old = mask.getKey("/G").getDict();
            for (auto k : {"/Type", "/Subtype", "/BBox", "/Matrix", "/Group"}) if (old.hasKey(k)) fresh.getDict().replaceKey(k, old.getKey(k));
        }
        auto soft = mask.shallowCopy(), all = d.shallowCopy(); soft.replaceKey("/G", fresh); all.replaceKey("/SMask", soft);
        remove(index, index, add("/ExtGState", all) + " gs", marks);
    }

    /// Anota los cambios. Con `preparing`, solo busca imágenes escritas dentro del contenido.
    void run(bool preparing) {
        Graphics g = start; std::vector<Graphics> stack; std::vector<size_t> marks; M tm, line;
        std::vector<Outline> path; size_t pathStart = 0; bool inPath = false, clips = false, evenOdd = false; Point pen{0, 0};
        std::map<size_t, size_t> images; for (size_t i = 0; i < c.images.size(); ++i) images[c.images[i].first] = i;
        auto &ops = c.ops;
        for (size_t i = 0; i < ops.size(); ++i) {
            auto &o = ops[i]; auto &n = o.name; auto &a = o.args;
            auto at = [&](size_t k) { return mapped(g.ctm, {num(a[k]), num(a[k + 1])}); };
            auto begin = [&] { if (!inPath) { inPath = true; pathStart = i; path.clear(); clips = false; } };
            auto add = [&](Segment s) {
                if (path.empty()) path.push_back({{}, pen});
                // Después de cerrar, lo siguiente empieza otra figura en el mismo punto.
                else if (path.back().closed) { Point start = path.back().start; path.push_back({{}, start}); }
                path.back().segments.push_back(s); pen = s.p[3];
            };
            if (n == "q") stack.push_back(g);
            else if (n == "Q") { if (!stack.empty()) { g = stack.back(); stack.pop_back(); } }
            else if (n == "cm" && a.size() == 6) g.ctm = mul({num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5])}, g.ctm);
            else if (n == "gs" && a.size() == 1 && a[0].isName()) { if (!preparing) state(i, g, resource("/ExtGState", a[0].getName()), marks); }
            else if (n == "BMC" || n == "BDC") marks.push_back(i);
            else if (n == "EMC") { if (!marks.empty()) marks.pop_back(); }
            else if (n == "g" || n == "rg" || n == "k" || n == "cs") g.fill = OH::newNull();
            else if (n == "G" || n == "RG" || n == "K" || n == "CS") g.stroke = OH::newNull();
            else if (n == "scn" && !a.empty()) g.fill = a.back().isName() ? resource("/Pattern", a.back().getName()) : OH::newNull();
            else if (n == "SCN" && !a.empty()) g.stroke = a.back().isName() ? resource("/Pattern", a.back().getName()) : OH::newNull();
            // Trazados
            else if (n == "m" && a.size() == 2) { begin(); pen = at(0); path.push_back({{}, pen}); }
            else if (n == "l" && a.size() == 2) { begin(); add(lineTo(pen, at(0))); }
            else if (n == "c" && a.size() == 6) { begin(); add({true, {pen, at(0), at(2), at(4)}}); }
            else if (n == "v" && a.size() == 4) { begin(); add({true, {pen, pen, at(0), at(2)}}); }
            else if (n == "y" && a.size() == 4) { begin(); add({true, {pen, at(0), at(2), at(2)}}); }
            else if (n == "h") { if (!path.empty()) { path.back().closed = true; pen = path.back().start; } }
            else if (n == "re" && a.size() == 4) {
                begin(); double x = num(a[0]), y = num(a[1]), w = num(a[2]), h = num(a[3]);
                Point p[4] = {mapped(g.ctm, {x, y}), mapped(g.ctm, {x + w, y}), mapped(g.ctm, {x + w, y + h}), mapped(g.ctm, {x, y + h})};
                path.push_back({{lineTo(p[0], p[1]), lineTo(p[1], p[2]), lineTo(p[2], p[3]), lineTo(p[3], p[0])}, p[0], true}); pen = p[0];
            }
            else if (n == "W" || n == "W*") { clips = true; evenOdd = n == "W*"; }
            else if (n == "S" || n == "s" || n == "f" || n == "F" || n == "f*" || n == "B" || n == "B*" || n == "b" || n == "b*" || n == "n") {
                if (inPath && !preparing) paint(pathStart, i, path, g, marks, clips, evenOdd);
                inPath = clips = false; path.clear();
            }
            // Texto
            else if (n == "BT") tm = line = M();
            else if (n == "Tf" && a.size() == 2 && a[0].isName()) { g.font = a[0].getName(); g.size = num(a[1]); }
            else if (n == "Tc" && a.size() == 1) g.tc = num(a[0]);
            else if (n == "Tw" && a.size() == 1) g.tw = num(a[0]);
            else if (n == "Tz" && a.size() == 1) g.th = num(a[0]) / 100;
            else if (n == "TL" && a.size() == 1) g.tl = num(a[0]);
            else if (n == "Ts" && a.size() == 1) g.rise = num(a[0]);
            else if ((n == "Td" || n == "TD") && a.size() == 2) { if (n == "TD") g.tl = -num(a[1]); tm = line = mul({1, 0, 0, 1, num(a[0]), num(a[1])}, line); }
            else if (n == "Tm" && a.size() == 6) tm = line = {num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5])};
            else if (n == "T*") tm = line = mul({1, 0, 0, 1, 0, -g.tl}, line);
            else if (n == "Tj" || n == "TJ" || n == "'" || n == "\"") {
                std::string prefix;
                if (n == "\"" && a.size() == 3) { g.tw = num(a[0]); g.tc = num(a[1]); prefix = a[0].unparse() + " Tw " + a[1].unparse() + " Tc "; }
                if (n == "'" || n == "\"") { tm = line = mul({1, 0, 0, 1, 0, -g.tl}, line); prefix += "T* "; }
                if (!preparing) text(i, g, tm, marks, prefix);
            }
            // Imágenes y objetos agrupados
            else if (images.count(i)) image(c.images[images[i]], g, preparing);
            else if (n == "Do" && a.size() == 1 && a[0].isName()) {
                auto x = resource("/XObject", a[0].getName());
                if (!x.isStream() || !x.getDict().getKey("/Subtype").isNameAndEquals("/Form")) continue;
                if (preparing) continue;
                auto fresh = form(x, g);
                if (fresh.isNull()) continue;
                remove(i, i, fresh.isStream() ? this->add("/XObject", fresh) + " Do" : "", marks);
            }
        }
    }

    void image(Image const &im, Graphics const &g, bool preparing) {
        auto placed = mapped(g.ctm, Polygon{{0, 0}, {1, 0}, {1, 1}, {0, 1}});
        if (!touches(placed)) return;
        if (isInside(placed)) {
            if (preparing) return;
            remove(im.first, im.last, "", im.marks);
            if (!im.name.empty()) gone.insert(resource("/XObject", im.name).getObjGen());
            return;
        }
        if (preparing) { hasInline |= im.name.empty(); return; }
        if (im.name.empty()) throw Unsupported("imagen incrustada en el contenido");
        auto x = resource("/XObject", im.name); auto back = inverse(g.ctm); std::vector<Polygon> mine;
        for (auto &z : zones) mine.push_back(mapped(back, z.box));
        auto fresh = blankImage(c.pdf, x, mine, decode);
        gone.insert(x.getObjGen());
        for (auto k : {"/SMask", "/Mask"}) if (x.getDict().getKey(k).isStream()) gone.insert(x.getDict().getKey(k).getObjGen());
        remove(im.first, im.last, add("/XObject", fresh) + " Do", im.marks);
    }

    // MARK: Objetos agrupados

    /// Recurso nuevo de la página, con un nombre libre.
    std::string add(char const *kind, OH value) {
        auto all = c.ownResource(kind); std::string name;
        for (int i = 1; all.hasKey(name = "/PSR" + std::to_string(i)); ++i) {}
        all.replaceKey(name, value); return name;
    }
    /// Quita el texto alternativo que la estructura de accesibilidad guarda para un objeto agrupado.
    void cleanForm(OH x) {
        auto key = x.getDict().getKey("/StructParents"), root = c.pdf.getRoot().getKey("/StructTreeRoot");
        if (!key.isInteger() || !root.isDictionary() || !root.getKey("/ParentTree").isDictionary()) return;
        OH list; QPDFNumberTreeObjectHelper tree(root.getKey("/ParentTree"), c.pdf);
        if (!tree.findObject(key.getIntValue(), list) || !list.isArray()) return;
        for (auto e : list.getArrayAsVector()) c.cleanAncestors(e);
    }
    /// Copia de un objeto agrupado sin lo que toca la zona: nulo si no la toca, y falso si estaba entero dentro.
    OH form(OH x, Graphics const &g) {
        auto d = x.getDict(), b = d.getKey("/BBox"), m = d.getKey("/Matrix");
        if (!b.isArray() || b.getArrayNItems() != 4) throw Unsupported("objeto sin tamaño");
        double v[6]; for (int k = 0; k < 4; ++k) v[k] = num(b.getArrayItem(k));
        Polygon box{{v[0], v[1]}, {v[2], v[1]}, {v[2], v[3]}, {v[0], v[3]}};
        Graphics inside = g; inside.font = ""; inside.fill = inside.stroke = OH::newNull();
        if (m.isArray() && m.getArrayNItems() == 6) { for (int k = 0; k < 6; ++k) v[k] = num(m.getArrayItem(k)); inside.ctm = mul({v[0], v[1], v[2], v[3], v[4], v[5]}, g.ctm); }
        auto placed = mapped(inside.ctm, box);
        if (!touches(placed)) return OH::newNull();
        if (isInside(placed)) { gone.insert(x.getObjGen()); cleanForm(x); return OH::newBool(false); }
        if (level > 20) throw Unsupported("demasiados objetos agrupados");
        // Se trata como una página aparte, con su contenido y sus recursos.
        auto page = c.pdf.makeIndirectObject(OH::newDictionary()); Pl_Buffer data("form"); x.pipeStreamData(&data, 0, qpdf_dl_specialized);
        page.replaceKey("/Type", OH::newName("/Page")); page.replaceKey("/Contents", c.pdf.newStream(data.getString()));
        page.replaceKey("/Resources", d.getKey("/Resources").isDictionary() ? d.getKey("/Resources") : c.resources().isDictionary() ? c.resources() : OH::newDictionary());
        if (d.hasKey("/StructParents")) page.replaceKey("/StructParents", d.getKey("/StructParents"));
        Content mine(c.pdf, page);
        if (!redactContent(mine, inside, zones, decode, standard, whole, gone, level + 1)) return OH::newNull();
        Pl_Buffer result("form"); page.pipePageContents(&result);
        auto fresh = c.pdf.newStream(result.getString());
        for (auto &k : d.getKeys()) if (k != "/Length" && k != "/Filter" && k != "/DecodeParms" && k != "/Metadata" && k != "/PieceInfo") fresh.getDict().replaceKey(k, d.getKey(k));
        fresh.getDict().replaceKey("/Resources", page.getKey("/Resources"));
        gone.insert(x.getObjGen());
        return fresh;
    }
};

// MARK: Lo que rodea al contenido

/// Quita un campo del formulario si ya no se ve en ninguna parte.
void removeWidget(QPDF &pdf, OH widget) {
    auto form = pdf.getRoot().getKey("/AcroForm");
    auto drop = [](OH owner, char const *key, OH item) {
        auto list = owner.getKey(key); if (!list.isArray()) return;
        auto left = OH::newArray();
        for (auto &x : list.getArrayAsVector()) if (!(x.isIndirect() && x.getObjGen() == item.getObjGen())) left.appendItem(x);
        owner.replaceKey(key, left);
    };
    std::vector<OH> gone;
    for (auto now = widget; now.isDictionary() && gone.size() < 50;) {
        gone.push_back(now);
        auto parent = now.getKey("/Parent");
        if (!parent.isDictionary()) { if (form.isDictionary()) drop(form, "/Fields", now); break; }
        drop(parent, "/Kids", now);
        if (parent.getKey("/Kids").isArray() && parent.getKey("/Kids").getArrayNItems() > 0) break;
        now = parent;
    }
    if (form.isDictionary()) { for (auto &x : gone) drop(form, "/CO", x); form.removeKey("/XFA"); }
    for (auto &x : gone) if (x.isIndirect()) pdf.replaceObject(x.getObjGen(), OH::newNull());
}

void redactAnnotations(QPDF &pdf, OH page, std::vector<Zone> const &zones) {
    auto list = page.getKey("/Annots"); if (!list.isArray()) return;
    std::set<size_t> gone; std::vector<OH> widgets;
    for (int i = 0; i < list.getArrayNItems(); ++i) {
        auto a = list.getArrayItem(i); if (!a.isDictionary() || a.getKey("/Subtype").isNameAndEquals("/Popup")) continue;
        std::vector<Polygon> areas; auto q = a.getKey("/QuadPoints"), r = a.getKey("/Rect");
        if (q.isArray()) for (int k = 0; k + 7 < q.getArrayNItems(); k += 8) {
            auto at = [&](int n) { return Point{num(q.getArrayItem(k + 2 * n)), num(q.getArrayItem(k + 2 * n + 1))}; };
            areas.push_back({at(0), at(1), at(3), at(2)});
        }
        if (areas.empty() && r.isArray() && r.getArrayNItems() == 4) {
            double v[4]; for (int k = 0; k < 4; ++k) v[k] = num(r.getArrayItem(k));
            areas.push_back({{v[0], v[1]}, {v[2], v[1]}, {v[2], v[3]}, {v[0], v[3]}});
        }
        bool hit = false;
        for (auto &p : areas) for (auto &z : zones) hit |= area(clip(p, z.core)) > 0.01 || (area(p) < 0.01 && contains(z.box, p[0]));
        if (!hit) continue;
        gone.insert(size_t(i));
        if (a.getKey("/Subtype").isNameAndEquals("/Widget")) widgets.push_back(a);
    }
    if (gone.empty()) return;
    for (auto &w : widgets) removeWidget(pdf, w);
    removeAnnotations(pdf, page, gone);
}

/// Quita los objetos y estados que ya no se usan, y los motivos con los que ya no se pinta nada aunque se sigan eligiendo.
void dropUnused(QPDF &pdf, OH page) {
    Content::dropUnusedObjects(pdf, page);
    auto r = QPDFPageObjectHelper(page).getAttribute("/Resources", false);
    if (!r.isDictionary() || (!hasItems(r.getKey("/Pattern")) && !hasItems(r.getKey("/ExtGState")))) return;
    Content c(pdf, page); std::set<std::string> used, states; auto objects = r.getKey("/XObject");
    if (objects.isDictionary()) for (auto &k : objects.getKeys()) {
        auto x = objects.getKey(k); // sin recursos propios, usa los de aquí
        if (x.isStream() && x.getDict().getKey("/Subtype").isNameAndEquals("/Form") && !x.getDict().hasKey("/Resources")) return;
    }
    struct Pair { std::string fill, stroke; } now; std::vector<Pair> stack; std::vector<std::pair<std::string, Edit>> choices;
    for (auto &o : c.ops) {
        auto &n = o.name; auto chosen = [&] { return !o.args.empty() && o.args.back().isName() ? o.args.back().getName() : std::string(); };
        if (n == "gs") states.insert(chosen());
        else if (n == "q") stack.push_back(now);
        else if (n == "Q") { if (!stack.empty()) { now = stack.back(); stack.pop_back(); } }
        else if (n == "g" || n == "rg" || n == "k" || n == "cs" || n == "sc") now.fill.clear();
        else if (n == "G" || n == "RG" || n == "K" || n == "CS" || n == "SC") now.stroke.clear();
        else if (n == "scn" || n == "SCN") {
            (n == "scn" ? now.fill : now.stroke) = chosen();
            if (!chosen().empty()) choices.push_back({chosen(), {o.start, o.end, ""}});
        }
        // Un objeto agrupado o una máscara de un bit también usan el color vigente.
        else if (n[0] == 'f' || n[0] == 'F' || n[0] == 'B' || n[0] == 'b' || n[0] == 'S' || n[0] == 's' || n[0] == 'T' || n == "Do" || n == "EI" || n == "'" || n == "\"") {
            used.insert(now.fill); used.insert(now.stroke);
        }
    }
    std::vector<Edit> edits;
    auto keep = [&](char const *kind, std::set<std::string> const &names) {
        if (!hasItems(r.getKey(kind))) return;
        auto mine = c.ownResource(kind); for (auto &k : mine.getKeys()) if (!names.count(k)) mine.removeKey(k);
    };
    keep("/Pattern", used); keep("/ExtGState", states);
    for (auto &[name, edit] : choices) if (!used.count(name)) edits.push_back(edit);
    if (!edits.empty()) c.apply(edits, {});
}

/// Borra los objetos sustituidos que solo sigue citando la estructura de accesibilidad o una página que no los dibuja.
void purge(QPDF &pdf, OH page, std::set<QPDFObjGen> const &gone) {
    if (gone.empty()) return;
    for (auto &other : QPDFPageDocumentHelper(pdf).getAllPages()) {
        auto r = other.getAttribute("/Resources", false), x = r.isDictionary() ? r.getKey("/XObject") : OH::newNull();
        if (!x.isDictionary() || other.getObjectHandle().getObjGen() == page.getObjGen()) continue;
        for (auto &k : x.getKeys()) if (gone.count(x.getKey(k).getObjGen())) { Content::dropUnusedObjects(pdf, other.getObjectHandle()); break; }
    }
    std::set<QPDFObjGen> seen; std::vector<OH> pending{pdf.getTrailer()};
    while (!pending.empty()) {
        auto o = pending.back(); pending.pop_back();
        if (o.isIndirect() && !seen.insert(o.getObjGen()).second) continue;
        if (o.isStream()) o = o.getDict();
        if (o.isArray()) { for (auto &x : o.getArrayAsVector()) if (x.isIndirect() || x.isArray() || x.isDictionary()) pending.push_back(x); }
        else if (o.isDictionary()) for (auto &k : o.getKeys()) if (k != "/StructTreeRoot") {
            auto x = o.getKey(k); if (x.isIndirect() || x.isArray() || x.isDictionary()) pending.push_back(x);
        }
    }
    for (auto &id : gone) if (id.isIndirect() && !seen.count(id)) pdf.replaceObject(id, OH::newNull());
}

/// Datos que los programas de diseño guardan para sí: pueden llevar una copia de la página entera.
void dropPrivateData(QPDF &pdf, OH page) {
    page.removeKey("/Metadata"); page.removeKey("/Thumb");
    for (auto o : pdf.getAllObjects()) {
        if (o.isStream()) o = o.getDict();
        if (o.isDictionary() && o.hasKey("/PieceInfo")) o.removeKey("/PieceInfo");
    }
}

/// Quita lo que toca las zonas de una página o de un objeto agrupado. Devuelve si había algo.
bool redactContent(Content &c, Graphics const &start, std::vector<Zone> const &zones, Decoder const &decode, const int *standard, bool &whole, std::set<QPDFObjGen> &gone, int level) {
    Redactor first{c, zones, decode, standard, whole, gone, start, level}; first.run(true);
    // Una imagen escrita dentro del contenido pasa a ser un objeto, para poder cambiar sus píxeles.
    if (first.hasInline) { QPDFPageObjectHelper(c.page).externalizeInlineImages(0, false); c.read(); }
    Redactor r{c, zones, decode, standard, whole, gone, start, level}; r.run(false);
    if (r.edits.empty()) return false;
    c.apply(r.edits, r.marked); dropUnused(c.pdf, c.page);
    return true;
}

void redact(Content &c, std::vector<Zone> const &zones, Decoder const &decode, const int *standard, bool &whole) {
    auto original = c.original; std::set<QPDFObjGen> gone;
    redactContent(c, {}, zones, decode, standard, whole, gone, 0); c.read();

    // El recuadro solo señala el hueco: debajo ya no hay nada.
    std::string boxes = "0 g ";
    for (auto &z : zones) {
        for (size_t i = 0; i < z.box.size(); ++i) boxes += fmt(z.box[i].x) + " " + fmt(z.box[i].y) + (i ? " l " : " m ");
        boxes += "h f ";
    }
    c.append(boxes);
    redactAnnotations(c.pdf, c.page, zones);
    c.original = original; c.dropUnusedResources(true);
    for (auto &p : QPDFPageDocumentHelper(c.pdf).getAllPages()) {
        // Otra página solo importa si comparte los recursos de esta.
        auto mine = p.getObjectHandle().getObjGen() == c.page.getObjGen(); auto x = p.getAttribute("/Resources", false);
        if (mine || (original.isIndirect() && x.isIndirect() && x.getObjGen() == original.getObjGen())) dropUnused(c.pdf, p.getObjectHandle());
    }
    dropPrivateData(c.pdf, c.page);
    purge(c.pdf, c.page, gone);
}
} // namespace

int cq_redact(const uint8_t *p, size_t n, const char *password, int page, const cq_zone *zones, size_t count, const int *standardWidths, cq_decoder decoder,
              int expectedTexts, int expectedImages, int *whole, uint8_t **out, size_t *on, char *err, size_t en) {
    bool unsupported = false;
    int status = guard(err, en, [&] {
        Content c(p, n, page, password);
        if (int(c.shows.size()) != expectedTexts || int(c.images.size()) != expectedImages) { unsupported = true; throw std::runtime_error("PDFium y qpdf no ven los mismos elementos"); }
        std::vector<Zone> all;
        for (size_t i = 0; i < count; ++i) {
            Zone z; for (int k = 0; k < 4; ++k) { z.box.push_back({zones[i].box[2 * k], zones[i].box[2 * k + 1]}); z.core.push_back({zones[i].core[2 * k], zones[i].core[2 * k + 1]}); }
            if (area(z.box) < 1e-3 || area(z.core) < 1e-4) throw std::runtime_error("zona no válida");
            all.push_back(z);
        }
        if (all.empty()) throw std::runtime_error("zona no válida");
        Decoder decode;
        if (decoder) decode = [&](std::string const &pdf, int w, int h, int channels, std::string &pixels) {
            pixels.assign(size_t(w) * size_t(h) * size_t(channels), 0);
            return decoder(reinterpret_cast<const uint8_t *>(pdf.data()), pdf.size(), w, h, channels, reinterpret_cast<uint8_t *>(pixels.data())) == 0;
        };
        bool more = false;
        try { redact(c, all, decode, standardWidths, more); } catch (Unsupported &) { unsupported = true; throw; }
        *whole = more; c.write(out, on);
    });
    return status && unsupported ? 2 : status;
}
