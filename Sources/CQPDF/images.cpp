// Mover, redimensionar y reemplazar imágenes.
#include "content.hpp"
#include <cmath>
#include <map>

namespace {
/// Matriz del PDF. `mul(x, y)` aplica primero x y después y.
struct M { double a = 1, b = 0, c = 0, d = 1, e = 0, f = 0; };
M mul(M x, M y) {
    return {x.a * y.a + x.b * y.c, x.a * y.b + x.b * y.d, x.c * y.a + x.d * y.c, x.c * y.b + x.d * y.d,
            x.e * y.a + x.f * y.c + y.e, x.e * y.b + x.f * y.d + y.f};
}
M inverse(M m) {
    double k = m.a * m.d - m.b * m.c;
    if (!std::isfinite(k) || std::fabs(k) < 1e-12) throw std::runtime_error("transformación no válida");
    return {m.d / k, -m.b / k, -m.c / k, m.a / k, (m.c * m.f - m.d * m.e) / k, (m.b * m.e - m.a * m.f) / k};
}
std::string cm(M m) {
    std::string s; for (double v : {m.a, m.b, m.c, m.d, m.e, m.f}) s += OH::newReal(v, 7).unparse() + " ";
    return s + "cm ";
}

/// Un nivel de `q`: las instrucciones que cambian el estado gráfico, para poder repetirlas.
struct Level { std::string ops; M ctm; bool clip = false, textClip = false; double textMode = 0; };

struct Place {
    std::vector<Level> levels; bool canWrap = true; size_t depthAtEnd = 0;

    Place(Content &c, Image const &im) {
        static const std::set<std::string> state{"w", "J", "j", "M", "d", "ri", "i", "gs", "CS", "cs", "SC", "SCN", "sc", "scn", "G", "g", "RG", "rg",
                                                 "K", "k", "Tc", "Tw", "Tz", "TL", "Tf", "Tr", "Ts"},
            path{"m", "l", "c", "v", "y", "h", "re", "W", "W*"}, paint{"S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n"};
        levels.emplace_back(); std::string pending; bool clips = false, inText = false; long depth = 0;
        for (size_t i = 0; i < c.ops.size(); ++i) {
            auto &o = c.ops[i]; auto &n = o.name;
            if (n == "q") ++depth;
            if (n == "Q" && --depth < 0) { canWrap = false; depth = 0; }
            if (i >= im.first) continue;
            auto &top = levels.back(); auto raw = [&] { return c.data.substr(o.start, o.end - o.start) + "\n"; };
            if (n == "q") { Level next; next.ctm = top.ctm; next.textMode = top.textMode; levels.push_back(next); }
            else if (n == "Q") { if (levels.size() > 1) levels.pop_back(); }
            else if (n == "cm" && o.args.size() == 6) {
                M m{num(o.args[0]), num(o.args[1]), num(o.args[2]), num(o.args[3]), num(o.args[4]), num(o.args[5])};
                top.ctm = mul(m, top.ctm); top.ops += raw();
            } else if (path.count(n)) { pending += raw(); clips |= n[0] == 'W'; }
            else if (paint.count(n)) {
                if (clips) { top.ops += pending + "n\n"; top.clip = true; }
                pending.clear(); clips = false;
            } else if (n == "BT") inText = true;
            else if (n == "ET") inText = false;
            else if (n == "Tj" || n == "TJ" || n == "'" || n == "\"") {
                if (n == "\"" && o.args.size() == 3) top.ops += o.args[0].unparse() + " Tw " + o.args[1].unparse() + " Tc\n";
                if (top.textMode >= 4) top.textClip = true;
            } else if (n == "TD" && o.args.size() == 2) top.ops += fmt(-num(o.args[1])) + " TL\n";
            else if (state.count(n)) { top.ops += raw(); if (n == "Tr" && o.args.size() == 1) top.textMode = num(o.args[0]); }
        }
        depthAtEnd = size_t(depth);
        if (inText || !pending.empty()) throw std::runtime_error("imagen dentro de otro objeto");
    }
    size_t firstClip() const { size_t i = 0; while (i < levels.size() && !levels[i].clip && !levels[i].textClip) ++i; return i; }
};

/// Sale de los niveles desde `first`, dibuja y vuelve a dejar el estado como estaba.
/// `drawing` recibe la matriz vigente al salir y las instrucciones para volver a entrar.
template <class F> void redraw(Content &c, Image const &im, Place const &place, size_t first, std::set<size_t> const &marks, F drawing) {
    size_t count = place.levels.size();
    // El primer nivel es la propia página: para salir de él hay que envolver todo su contenido.
    if (first == 0 && !place.canWrap) first = 1;
    size_t leaving = count - first; std::string again;
    for (size_t i = first; i < count; ++i) {
        if (place.levels[i].textClip) throw std::runtime_error("imagen recortada con texto");
        again += "q " + place.levels[i].ops;
    }
    M base = first == 0 ? M() : place.levels[first - 1].ctm;
    auto body = times("Q ", leaving) + "q " + drawing(base, again, leaving) + "Q " + again;
    std::vector<Edit> edits{{c.ops[im.first].start, c.ops[im.last].end, body}};
    if (first == 0) {
        edits.push_back({0, 0, "q"});
        edits.push_back({c.data.size(), c.data.size(), "\n" + times("Q ", place.depthAtEnd + 1)});
    }
    c.apply(edits, marks);
}

Image &find(Content &c, int index, int texts, int images) {
    if (int(c.shows.size()) != texts || int(c.images.size()) != images) throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
    if (index < 0 || index >= images) throw std::runtime_error("imagen inexistente");
    return c.images[size_t(index)];
}
OH bytes(Content &c, const uint8_t *p, size_t n) { return c.pdf.newStream(std::string(reinterpret_cast<const char *>(p), n)); }

/// Guarda la imagen entre los recursos de la página y devuelve su nombre.
std::string addImage(Content &c, cq_new_image const &image) {
    auto header = [&](OH stream, int components) {
        auto d = stream.getDict();
        d.replaceKey("/Type", OH::newName("/XObject")); d.replaceKey("/Subtype", OH::newName("/Image"));
        d.replaceKey("/Width", OH::newInteger(image.width)); d.replaceKey("/Height", OH::newInteger(image.height));
        d.replaceKey("/BitsPerComponent", OH::newInteger(8));
        d.replaceKey("/ColorSpace", OH::newName(components == 1 ? "/DeviceGray" : "/DeviceRGB"));
    };
    auto x = bytes(c, image.data, image.size); header(x, image.components);
    if (image.jpeg) x.getDict().replaceKey("/Filter", OH::newName("/DCTDecode"));
    if (image.iccSize) {
        auto icc = bytes(c, image.icc, image.iccSize); icc.getDict().replaceKey("/N", OH::newInteger(image.components));
        icc.getDict().replaceKey("/Alternate", x.getDict().getKey("/ColorSpace"));
        x.getDict().replaceKey("/ColorSpace", OH::newArray(std::vector<OH>{OH::newName("/ICCBased"), icc}));
    }
    if (image.alphaSize) {
        auto mask = bytes(c, image.alpha, image.alphaSize); header(mask, 1); x.getDict().replaceKey("/SMask", mask);
    }
    auto all = c.ownResource("/XObject"); std::string name;
    for (int i = 1; all.hasKey(name = "/PSI" + std::to_string(i)); ++i) {}
    all.replaceKey(name, x);
    return name;
}
} // namespace

int cq_move_image(const uint8_t *p, size_t n, const char *password, int page, int index, const double *m, int expectedTexts, int expectedImages,
                  uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password); auto im = find(c, index, expectedTexts, expectedImages);
        Place place(c, im); M move{m[0], m[1], m[2], m[3], m[4], m[5]};
        auto draw = c.data.substr(c.ops[im.first].start, c.ops[im.last].end - c.ops[im.first].start) + " ";
        // Los marcos que recortan la imagen se mueven con ella.
        redraw(c, im, place, place.firstClip(), {}, [&](M base, std::string const &again, size_t leaving) {
            return cm(mul(mul(base, move), inverse(base))) + again + draw + times("Q ", leaving);
        });
        c.write(out, on);
    });
}

int cq_replace_image(const uint8_t *p, size_t n, const char *password, int page, int index, const double *m, const cq_new_image *image,
                     int expectedTexts, int expectedImages, uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password); auto im = find(c, index, expectedTexts, expectedImages);
        Place place(c, im); M where{m[0], m[1], m[2], m[3], m[4], m[5]};
        auto name = addImage(c, *image);
        // El texto alternativo describía la imagen anterior: se quita. Tampoco hereda sus marcos ni sus transparencias.
        redraw(c, im, place, 0, {im.marks.begin(), im.marks.end()}, [&](M base, std::string const &, size_t) {
            return cm(mul(where, inverse(base))) + name + " Do ";
        });
        c.dropUnusedResources(true); c.write(out, on);
    });
}

int cq_add_image(const uint8_t *p, size_t n, const char *password, int page, const double *m, const cq_new_image *image,
                 int expectedTexts, int expectedImages, uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password);
        if (int(c.shows.size()) != expectedTexts || int(c.images.size()) != expectedImages) throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
        c.append(cm({m[0], m[1], m[2], m[3], m[4], m[5]}) + addImage(c, *image) + " Do ");
        c.write(out, on);
    });
}
