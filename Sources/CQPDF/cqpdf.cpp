#include "content.hpp"


int cq_count(const uint8_t *p, size_t n, int page, int *t, int *i, char *err, size_t en) {
    return guard(err, en, [&] { Content c(p, n, page); *t = int(c.shows.size()); *i = int(c.images.size()); });
}

int cq_edit_text(const uint8_t *p, size_t n, int page, int index, const char *text, const cq_font *font,
                 uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page);
        if (index < 0 || size_t(index) >= c.shows.size()) throw std::runtime_error("texto inexistente");
        auto sh = c.shows[index]; auto &o = c.ops[sh.op];
        std::string s;
        double added = 0;
        if (text) {
            if (sh.st.font.empty()) throw std::runtime_error("fuente desconocida");
            auto name = c.addFont(*font); std::string t(text);
            for (uint8_t ch : t) if (ch >= 32) added += font->widths[ch - 32];
            s += "0 Tc 0 Tw " + name + " " + fmt(sh.st.size) + " Tf " + OH::newString(t).unparseBinary() + " Tj " +
                 OH::newName(sh.st.font).unparse() + " " + fmt(sh.st.size) + " Tf " + fmt(sh.st.tc) + " Tc " + fmt(sh.st.tw) + " Tw ";
        }
        c.apply({{o.start, o.end, c.removal(sh, added, s)}}, {sh.marks.begin(), sh.marks.end()}); c.write(out, on);
    });
}

int cq_delete_image(const uint8_t *p, size_t n, int page, int index, uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page);
        if (index < 0 || size_t(index) >= c.images.size()) throw std::runtime_error("imagen inexistente");
        auto im = c.images[index];
        c.apply({{c.ops[im.first].start, c.ops[im.last].end, ""}}, {im.marks.begin(), im.marks.end()});
        c.dropUnusedResources(true); c.write(out, on);
    });
}
int cq_count_range(const uint8_t *p, size_t n, const char *password, int first, int count, int *texts, int *images,
                   char *err, size_t en) {
    return guard(err, en, [&] { for (int i = 0; i < count; ++i) { Content c(p, n, first + i, password); texts[i] = int(c.shows.size()); images[i] = int(c.images.size()); } });
}

int cq_delete(const uint8_t *p, size_t n, const char *password, int page, const int *texts, size_t textCount,
              const int *images, size_t imageCount, int expectedTexts, int expectedImages,
              uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password);
        if (int(c.shows.size()) != expectedTexts || int(c.images.size()) != expectedImages)
            throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
        std::vector<Edit> edits; std::set<size_t> marks;
        for (size_t i = 0; i < textCount; ++i) {
            auto &sh = c.shows.at(size_t(texts[i])); auto &o = c.ops[sh.op];
            edits.push_back({o.start, o.end, c.removal(sh)}); marks.insert(sh.marks.begin(), sh.marks.end());
        }
        for (size_t i = 0; i < imageCount; ++i) {
            auto &im = c.images.at(size_t(images[i]));
            edits.push_back({c.ops[im.first].start, c.ops[im.last].end, ""}); marks.insert(im.marks.begin(), im.marks.end());
        }
        c.apply(edits, marks); c.dropUnusedResources(imageCount > 0); c.write(out, on);
    });
}

const int *cqStandardWidths = nullptr;
void cq_set_standard_widths(const int *widths) { cqStandardWidths = widths; }
void cq_free(uint8_t *p) { free(p); }
