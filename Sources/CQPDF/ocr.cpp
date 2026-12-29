// Texto reconocido en páginas escaneadas: invisible, encima de la imagen.
#include "content.hpp"
#include "font.hpp"
#include "rewrite.hpp"

int cq_add_hidden_text(const uint8_t *p, size_t n, const char *password, const cq_word *words, size_t count, const cq_new_font *f, uint16_t glyph,
                       uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) {
        auto font = makeFont(pdf, *f);
        // Cualquier letra, de cualquier idioma, usa el mismo dibujo, que no se ve: basta una fuente mínima.
        std::string map(2, 0);
        for (size_t i = 0; i < f->count; ++i) { map += char(glyph >> 8); map += char(glyph & 255); }
        font.getKey("/DescendantFonts").getArrayItem(0).replaceKey("/CIDToGIDMap", pdf.newStream(map));
        auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
        for (size_t i = 0; i < count;) {
            int page = words[i].page;
            if (page < 0 || size_t(page) >= pages.size()) throw std::runtime_error("página inexistente");
            Content c(pdf, pages[size_t(page)].getObjectHandle());
            auto fonts = c.ownResource("/Font"); std::string key;
            for (int k = 1; fonts.hasKey(key = "/PSF" + std::to_string(k)); ++k) {}
            fonts.replaceKey(key, font);
            std::string s = "BT 3 Tr ";
            for (; i < count && words[i].page == page; ++i) {
                auto &w = words[i]; std::string codes;
                for (size_t k = 0; k < w.length; ++k) { codes += char(w.codes[k] >> 8); codes += char(w.codes[k] & 255); }
                s += key + " " + fmt(w.size) + " Tf " + fmt(w.stretch) + " Tz ";
                for (double v : w.matrix) s += fmt(v) + " ";
                s += "Tm " + hexString(codes) + " Tj\n";
            }
            c.append(s + "ET ");
        }
    }, out, on, err, en);
}
