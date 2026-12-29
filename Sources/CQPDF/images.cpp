// Mover, redimensionar y reemplazar imágenes.
#include "matrix.hpp"
#include <cmath>
#include <map>
#include <qpdf/Pl_Flate.hh>

namespace {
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

/// Píxeles comprimidos sin pérdida.
OH packed(Content &c, const uint8_t *p, size_t n) {
    Pl_Buffer all("comprimido"); Pl_Flate flate("flate", &all, Pl_Flate::a_deflate);
    flate.write(p, n); flate.finish();
    auto x = c.pdf.newStream(all.getString()); x.getDict().replaceKey("/Filter", OH::newName("/FlateDecode"));
    return x;
}

/// Guarda la imagen entre los recursos de la página y devuelve su nombre.
std::string addImage(Content &c, cq_new_image const &image) {
    auto header = [&](OH stream, int components) {
        auto d = stream.getDict();
        d.replaceKey("/Type", OH::newName("/XObject")); d.replaceKey("/Subtype", OH::newName("/Image"));
        d.replaceKey("/Width", OH::newInteger(image.width)); d.replaceKey("/Height", OH::newInteger(image.height));
        d.replaceKey("/BitsPerComponent", OH::newInteger(8));
        d.replaceKey("/ColorSpace", OH::newName(components == 1 ? "/DeviceGray" : "/DeviceRGB"));
    };
    auto x = image.jpeg ? bytes(c, image.data, image.size) : packed(c, image.data, image.size); header(x, image.components);
    if (image.jpeg) x.getDict().replaceKey("/Filter", OH::newName("/DCTDecode"));
    if (image.iccSize) {
        auto icc = bytes(c, image.icc, image.iccSize); icc.getDict().replaceKey("/N", OH::newInteger(image.components));
        icc.getDict().replaceKey("/Alternate", x.getDict().getKey("/ColorSpace"));
        x.getDict().replaceKey("/ColorSpace", OH::newArray(std::vector<OH>{OH::newName("/ICCBased"), icc}));
    }
    if (image.alphaSize) {
        auto mask = packed(c, image.alpha, image.alphaSize); header(mask, 1); x.getDict().replaceKey("/SMask", mask);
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

namespace {
/// Recoge el PDF en un único bloque: con muchas fotos, cada copia de más son cientos de megas.
class Sink : public Pipeline {
    uint8_t *data = nullptr; size_t size = 0, capacity = 0;
public:
    explicit Sink(size_t expected) : Pipeline("salida", nullptr) { grow(expected); }
    ~Sink() override { free(data); }
    void grow(size_t to) {
        auto more = static_cast<uint8_t *>(realloc(data, to));
        if (!more) throw std::bad_alloc();
        data = more; capacity = to;
    }
    void write(unsigned char const *p, size_t n) override {
        if (size + n > capacity) grow(size + n + capacity / 4);
        memcpy(data + size, p, n); size += n;
    }
    void finish() override {}
    uint8_t *take(size_t *n) { *n = size; auto all = data; data = nullptr; size = capacity = 0; return all; }
};
} // namespace

struct cq_book { std::unique_ptr<QPDF> pdf = std::make_unique<QPDF>(); size_t expected = 1 << 16; };


cq_book *cq_book_new(void) {
    try { auto book = std::make_unique<cq_book>(); book->pdf->emptyPDF(); return book.release(); } catch (std::exception &) { return nullptr; }
}

int cq_book_add(cq_book *book, const cq_new_image *image, const double *m, double width, double height, char *err, size_t en) {
    return guard(err, en, [&] {
        if (!book->pdf) throw std::runtime_error("PDF ya terminado");
        auto &pdf = *book->pdf;
        auto page = pdf.makeIndirectObject(OH::parse("<< /Type /Page /Resources << >> >>"));
        page.replaceKey("/MediaBox", OH::newArray(std::vector<OH>{OH::newInteger(0), OH::newInteger(0), OH::newReal(width, 3), OH::newReal(height, 3)}));
        page.replaceKey("/Contents", pdf.newStream(""));
        Content c(pdf, page);
        c.append(cm({m[0], m[1], m[2], m[3], m[4], m[5]}) + addImage(c, *image) + " Do ");
        QPDFPageDocumentHelper(pdf).addPage(page, false);
        book->expected += image->jpeg ? image->size + image->iccSize + 4096 : 0;
    });
}

int cq_book_write(cq_book *book, uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        if (!book->pdf) throw std::runtime_error("PDF ya terminado");
        Sink sink(book->expected);
        { QPDFWriter w(*book->pdf); w.setOutputPipeline(&sink); w.write(); }
        // Las fotos ya están en el resultado.
        book->pdf.reset();
        *out = sink.take(on);
    });
}

void cq_book_free(cq_book *book) { delete book; }
