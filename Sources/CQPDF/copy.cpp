// Duplicar textos e imágenes: se dibujan otra vez, encima de todo, con los mismos recursos.
#include "place.hpp"

namespace {
void check(Content &c, int texts, int images) {
    if (int(c.shows.size()) != texts || int(c.images.size()) != images) throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
}
} // namespace

int cq_copy_text(const uint8_t *p, size_t n, const char *password, int page, const int *indexes, const double *matrices, size_t count,
                 int expectedTexts, int expectedImages, uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password); check(c, expectedTexts, expectedImages);
        if (!count) throw std::runtime_error("texto no válido");
        std::string s;
        for (size_t i = 0; i < count; ++i) {
            auto &sh = c.shows.at(size_t(indexes[i])); auto &o = c.ops[sh.op]; const double *m = matrices + i * 6;
            Place place(c, sh.op, true);
            s += "q ";
            for (auto &level : place.levels) s += level.ops;
            auto at = mul(M{m[0], m[1], m[2], m[3], m[4], m[5]}, inverse(place.levels.back().ctm));
            if (o.name == "\"") s += o.args[0].unparse() + " Tw " + o.args[1].unparse() + " Tc ";
            // La matriz ya incluye la anchura de las letras y la elevación.
            s += "100 Tz 0 Ts BT ";
            for (double v : {at.a, at.b, at.c, at.d, at.e, at.f}) s += OH::newReal(v, 7).unparse() + " ";
            s += "Tm " + o.args.back().unparseBinary() + (o.name == "TJ" ? " TJ" : " Tj") + " ET Q ";
        }
        c.append(s); c.write(out, on);
    });
}

int cq_copy_image(const uint8_t *p, size_t n, const char *password, int page, int index, const double *m, int expectedTexts, int expectedImages,
                  uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password); check(c, expectedTexts, expectedImages);
        auto &im = c.images.at(size_t(index)); Place place(c, im.first);
        std::string s = cm({m[0], m[1], m[2], m[3], m[4], m[5]});
        // Los marcos que la recortan van con ella.
        for (auto &level : place.levels) {
            if (level.textClip) throw std::runtime_error("imagen recortada con texto");
            s += level.ops;
        }
        c.append(s + c.data.substr(c.ops[im.first].start, c.ops[im.last].end - c.ops[im.first].start) + " "); c.write(out, on);
    });
}
