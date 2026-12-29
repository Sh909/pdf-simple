// Texto de arriba abajo: cambiar una columna, añadirla o moverla. Cada letra se coloca con su propia matriz.
#include "codes.hpp"
#include "font.hpp"
#include "matrix.hpp"

namespace {
std::string tm(M m) {
    std::string s; for (double v : {m.a, m.b, m.c, m.d, m.e, m.f}) s += OH::newReal(v, 7).unparse() + " ";
    return s + "Tm ";
}

/// Dónde está cada texto: la matriz con la que se dibuja, la de su línea y la que deja al acabar.
struct Step { M text, line, after, ctm; double stretch = 1; bool isKnown = true; };

std::vector<Step> follow(Content &c) {
    struct Now { M ctm; double stretch = 1, leading = 0, size = 0; std::string font; } g;
    std::vector<Now> stack; std::vector<Step> steps; M text, line; bool isKnown = true;
    auto fonts = c.resources().getKey("/Font");
    for (size_t i = 0, next = 0; i < c.ops.size(); ++i) {
        auto &o = c.ops[i]; auto &n = o.name; auto &a = o.args;
        auto move = [&](double x, double y) { line = mul({1, 0, 0, 1, x, y}, line); text = line; isKnown = true; };
        if (n == "q") stack.push_back(g);
        else if (n == "Q") { if (!stack.empty()) { g = stack.back(); stack.pop_back(); } }
        else if (n == "cm" && a.size() == 6) g.ctm = mul({num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5])}, g.ctm);
        else if (n == "BT") { text = line = M(); isKnown = true; }
        else if (n == "Tf" && a.size() == 2 && a[0].isName()) { g.font = a[0].getName(); g.size = num(a[1]); }
        else if (n == "Tz" && a.size() == 1) g.stretch = num(a[0]) / 100;
        else if (n == "TL" && a.size() == 1) g.leading = num(a[0]);
        else if (n == "Td" && a.size() == 2) move(num(a[0]), num(a[1]));
        else if (n == "TD" && a.size() == 2) { g.leading = -num(a[1]); move(num(a[0]), num(a[1])); }
        else if (n == "T*") move(0, -g.leading);
        else if (n == "Tm" && a.size() == 6) { text = line = {num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5])}; isKnown = true; }
        else if (n == "Tj" || n == "TJ" || n == "'" || n == "\"") {
            if (n == "'" || n == "\"") move(0, -g.leading);
            bool isShow = next < c.shows.size() && c.shows[next].op == i, down = writesDown(fonts.isDictionary() ? fonts.getKey(g.font) : OH::newNull());
            Step step; step.text = text; step.line = line; step.ctm = g.ctm; step.stretch = g.stretch; step.isKnown = isKnown;
            double length = 0;
            if (isShow) { try { length = c.advance(c.shows[next]) / 1000 * g.size; } catch (std::exception &) { isKnown = false; } }
            else for (auto &x : Content::pieces(o)) if (x.isNumber()) length -= num(x) / 1000 * g.size;
            text = mul(down ? M{1, 0, 0, 1, 0, length} : M{1, 0, 0, 1, length * g.stretch, 0}, text);
            step.after = text;
            if (isShow) { steps.push_back(step); ++next; }
        }
    }
    if (steps.size() != c.shows.size()) throw std::runtime_error("texto no válido");
    return steps;
}

/// Deja el punto de escritura donde lo dejaba el texto, para que lo siguiente no se mueva.
std::string restore(Content &c, size_t index, Step const &step) {
    auto &sh = c.shows[index]; std::string s = tm(step.line);
    if (!c.nextIsRelative(sh.op)) return s;
    if (!step.isKnown || sh.st.size == 0) throw std::runtime_error("texto que no se puede medir");
    c.advance(sh); // lanza si no se puede medir
    auto rest = mul(step.after, inverse(step.line)); bool down = c.metrics(sh.st.font).vertical;
    double along = down ? rest.f : rest.e / step.stretch, across = down ? rest.e : rest.f;
    if (std::fabs(across) > 1e-3 * std::fabs(sh.st.size)) throw std::runtime_error("línea que cambia de dirección");
    if (std::fabs(along) > 1e-5) s += "[" + fmt(-along / sh.st.size * 1000) + "] TJ ";
    return s;
}

/// El dibujo de un texto, sin su salto de línea.
std::string drawing(Content &c, Show &sh) {
    auto &o = c.ops[sh.op];
    if (o.name == "Tj" || o.name == "TJ") return c.data.substr(o.start, o.end - o.start) + " ";
    return (o.name == "\"" ? o.args[0].unparse() + " Tw " + o.args[1].unparse() + " Tc " : "") + o.args.back().unparseBinary() + " Tj ";
}

std::string transformed(Content &c, size_t index, Step const &step, M change, const double *color) {
    auto &sh = c.shows[index]; std::string s = tm(mul(mul(step.text, mul(step.ctm, change)), inverse(step.ctm)));
    if (color) { for (int k = 0; k < 3; ++k) s += fmt(color[k]) + " "; s += "rg "; }
    s += drawing(c, sh);
    if (color) s += sh.st.fill + " ";
    return s + restore(c, index, step);
}

/// Estas letras tienen otra forma en vertical.
bool changesShape(uint32_t u) {
    static const std::set<uint32_t> all{0x3001, 0x3002, 0x30FC, 0x301C, 0x2014, 0x2015, 0x2025, 0x2026, 0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3063, 0x3083, 0x3085,
        0x3087, 0x308E, 0x3095, 0x3096, 0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30C3, 0x30E3, 0x30E5, 0x30E7, 0x30EE, 0x30F5, 0x30F6, 0x30FB};
    return all.count(u) || (u >= 0x3008 && u <= 0x301F) || (u >= 0xFF00 && u <= 0xFFEF);
}

/// Escribe una columna: cada tramo con la fuente original o, si le faltan letras, con la nueva.
struct Writer {
    Content &c; cq_column place; M ctm; cq_new_font const *font; std::string original; std::vector<int> column;
    std::string across, down; // la fuente nueva, tumbada y vertical
    double length = 0;

    std::string embed(bool vertical) {
        auto &key = vertical ? down : across;
        if (!key.empty()) return key;
        auto fonts = c.ownResource("/Font"); auto &other = vertical ? across : down;
        auto base = other.empty() ? makeFont(c.pdf, *font) : fonts.getKey(other);
        auto made = vertical ? writingDown(c.pdf, base) : base;
        if (!vertical && !other.empty()) { made = base.shallowCopy(); made.replaceKey("/Encoding", OH::newName("/Identity-H")); made = c.pdf.makeIndirectObject(made); }
        for (int i = 1; fonts.hasKey(key = "/PSF" + std::to_string(i)); ++i) {}
        fonts.replaceKey(key, made);
        return key;
    }

    /// `right`: hacia la derecha de una letra derecha. (across, along) en tamaños de letra, desde el principio del tramo.
    std::string at(bool lying, double x, double along) {
        double e = place.em, dx = place.downX, dy = place.downY, rx = -dy, ry = dx;
        double px = place.x + dx * (length + along * e) + rx * x * e, py = place.y + dy * (length + along * e) + ry * x * e;
        M m = lying ? M{dx * e, dy * e, rx * e, ry * e, px, py} : M{rx * e, ry * e, -dx * e, -dy * e, px, py};
        return tm(mul(m, inverse(ctm)));
    }
    static std::string code(uint32_t k, bool cid) { std::string s; if (cid) s += char(k >> 8); return s + char(k & 255); }

    bool isTurned() { auto all = c.resources().getKey("/Font"); return all.isDictionary() && !original.empty() && hasTurnedLetters(all.getKey(original)); }

    /// Los códigos de un tramo en la fuente original. Falso si le falta alguna letra.
    bool find(std::vector<uint32_t> const &text, bool upright, std::vector<uint32_t> &codes, Content::Metrics const *&m) {
        auto all = c.resources().getKey("/Font"); auto f = all.isDictionary() && !original.empty() ? all.getKey(original) : OH::newNull();
        if (!f.isDictionary() || (font && font->whole)) return false;
        try { m = &c.metrics(original); } catch (std::exception &) { return false; }
        if (m->vertical && !upright) return false;
        auto known = codesFor(f); CodeMap seen;
        if (upright && !m->vertical && f.getKey("/ToUnicode").isStream()) {
            CodeMap byCode; readToUnicode(f.getKey("/ToUnicode"), &byCode);
            for (int i : column) {
                auto &sh = c.shows.at(size_t(i)); if (sh.st.font != original) continue;
                for (auto &x : Content::pieces(c.ops[sh.op])) if (x.isString()) {
                    auto s = x.getStringValue(); size_t step = m->cid ? 2 : 1;
                    for (size_t k = 0; k + step <= s.size(); k += step) {
                        uint32_t n = uint8_t(s[k]); if (m->cid) n = n << 8 | uint8_t(s[k + 1]);
                        if (byCode.count(n)) seen.emplace(plainForm(byCode[n]), n);
                    }
                }
            }
        }
        std::set<uint32_t> needed;
        for (auto u : text) {
            auto a = seen.find(u), b = known.find(u);
            if (a != seen.end()) { codes.push_back(a->second); continue; }
            if (b == known.end() || (upright && !m->vertical && !hasTurnedLetters(f) && changesShape(u))) return false;
            codes.push_back(b->second); needed.insert(b->second);
        }
        if (needed.empty() || !isEmbedded(f)) return true;
        auto used = usedCodes(c, f, m->cid, needed);
        return std::all_of(needed.begin(), needed.end(), [&](uint32_t k) { return used.count(k); });
    }

    std::string write(const uint32_t *text, const uint8_t *kinds, size_t count) {
        std::string s; std::map<uint32_t, size_t> index;
        if (font) for (size_t i = 0; i < font->count; ++i) index[font->unicodes[i]] = i;
        double pitch = place.pitch / place.em; bool isPlain = true; // sin espaciado puesto por la columna
        for (size_t i = 0; i < count;) {
            size_t end = i; while (end < count && kinds[end] == kinds[i]) ++end;
            std::vector<uint32_t> part(text + i, text + end), codes; int kind = kinds[i]; i = end;
            if (kind == cq_gap) {
                // Entre dos letras japonesas, un hueco más pequeño no se vería como un espacio.
                size_t start = end - part.size(); bool isWide = start > 0 && end < count && kinds[start - 1] == cq_upright && kinds[end] == cq_upright;
                length += (isWide ? 0.7 : 0.33) * place.em * double(part.size()); continue;
            }
            Content::Metrics const *m = nullptr; bool own = find(part, kind == cq_upright, codes, m), cid = true; std::string key = original;
            std::vector<double> widths;
            if (own) { cid = m->cid; for (auto k : codes) widths.push_back((m->vertical ? 1000 : m->width(k)) / 1000); }
            else {
                if (!font) throw NeedsFont("letra no incluida");
                codes.clear(); key = embed(kind == cq_upright);
                for (auto u : part) { auto k = index.at(u); codes.push_back(font->glyphs[k]); widths.push_back(font->widths[k] / 1000.0); }
            }
            std::string all; double wide = 0;
            for (size_t k = 0; k < codes.size(); ++k) { all += code(codes[k], cid); wide += widths[k]; }
            s += (own ? OH::newName(key).unparse() : key) + " 1 Tf ";
            if (kind == cq_upright && (!own || m->vertical)) {
                // En vertical, un espaciado negativo separa las letras.
                double space = 0; if (own) { double total = 0; for (auto k : codes) total -= m->width(k) / 1000; space = total / double(codes.size()) - pitch; } else space = 1 - pitch;
                if (std::fabs(space) > 0.002) { s += fmt(space) + " Tc "; isPlain = false; }
                s += at(false, 0, 0) + hexString(all) + " Tj ";
                if (!isPlain) { s += "0 Tc "; isPlain = true; }
                length += pitch * place.em * double(codes.size());
            } else if (kind == cq_upright && isTurned()) {
                for (auto k : codes) { s += at(true, -0.38, 0) + hexString(code(k, cid)) + " Tj "; length += pitch * place.em; }
            } else if (kind == cq_upright || kind == cq_stacked) {
                for (size_t k = 0; k < codes.size(); ++k) { s += at(false, -widths[k] / 2, 0.88) + hexString(code(codes[k], cid)) + " Tj "; length += pitch * place.em; }
            } else if (kind == cq_sideways) {
                s += at(true, -0.35, 0) + hexString(all) + " Tj "; length += wide * place.em;
            } else {
                // Varias cifras en el hueco de una letra: si no caben, se estrechan.
                double fit = std::min(1.0, 1 / std::max(wide, 0.01));
                if (fit < 1) s += fmt(100 * fit) + " Tz ";
                s += at(false, -wide * fit / 2, 0.88) + hexString(all) + " Tj "; length += pitch * place.em;
                if (fit < 1) s += "100 Tz ";
            }
        }
        return s;
    }
};

void check(Content &c, int texts, int images) {
    if (int(c.shows.size()) != texts || int(c.images.size()) != images) throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
}
void check(cq_column const &p) {
    if (!(p.em > 0) || !(p.pitch > 0) || std::fabs(p.downX * p.downX + p.downY * p.downY - 1) > 1e-3) throw std::runtime_error("columna no válida");
}
} // namespace

int cq_transform_text(const uint8_t *p, size_t n, const char *password, int page, const int *indexes, size_t count, const double *m, const double *color,
                      int expectedTexts, int expectedImages, uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password); check(c, expectedTexts, expectedImages);
        if (!count) throw std::runtime_error("cambio no válido");
        auto steps = follow(c); std::vector<Edit> edits;
        for (size_t i = 0; i < count; ++i) {
            auto k = size_t(indexes[i]); auto &o = c.ops[c.shows.at(k).op];
            if (!steps[k].isKnown) throw std::runtime_error("texto que no se puede medir");
            edits.push_back({o.start, o.end, transformed(c, k, steps[k], {m[0], m[1], m[2], m[3], m[4], m[5]}, color)});
        }
        c.apply(edits, {}); c.write(out, on);
    });
}

int cq_write_column(const uint8_t *p, size_t n, const char *password, int page, cq_column place, const cq_cell *cells, size_t count,
                    const int *column, size_t columnCount, const uint32_t *text, const uint8_t *kinds, size_t length, const cq_new_font *font,
                    int expectedTexts, int expectedImages, uint8_t **out, size_t *on, char *err, size_t en) {
    int status = 0;
    int failed = guard(err, en, [&] {
        Content c(p, n, page, password); check(c, expectedTexts, expectedImages); check(place);
        auto steps = follow(c); std::vector<Edit> edits; std::set<size_t> marks; double delta = 0; bool isWritten = false;
        // Lo escrito dice cuánto se desplaza lo demás.
        for (int pass = 0; pass < 2; ++pass) for (size_t i = 0; i < count; ++i) {
            auto k = size_t(cells[i].index); auto &sh = c.shows.at(k); auto &o = c.ops[sh.op]; auto &step = steps[k];
            if ((cells[i].role == cq_write) != (pass == 0)) continue;
            if (cells[i].role == cq_write) {
                if (isWritten || sh.st.size == 0 || sh.st.font.empty()) throw std::runtime_error("fragmentos no válidos");
                Writer w{c, place, step.ctm, font, sh.st.font, std::vector<int>(column, column + columnCount), "", ""};
                std::string s; isWritten = true;
                try { s = w.write(text, kinds, length); } catch (NeedsFont &) { status = 2; throw; }
                delta = w.length - place.length;
                // El tamaño va en la matriz; lo demás vuelve a quedar como estaba.
                s = "0 Tc 0 Tw 0 Ts 100 Tz " + s + OH::newName(sh.st.font).unparse() + " " + fmt(sh.st.size) + " Tf " + fmt(sh.st.tc) + " Tc " + fmt(sh.st.tw) + " Tw " +
                    fmt(sh.st.rise) + " Ts " + fmt(step.stretch * 100) + " Tz " + restore(c, k, step);
                edits.push_back({o.start, o.end, s}); marks.insert(sh.marks.begin(), sh.marks.end());
            } else if (cells[i].role == cq_remove) {
                edits.push_back({o.start, o.end, c.removal(sh)}); marks.insert(sh.marks.begin(), sh.marks.end());
            } else if (std::fabs(delta) > 0.01) {
                if (!step.isKnown) throw std::runtime_error("texto que no se puede medir");
                edits.push_back({o.start, o.end, transformed(c, k, step, {1, 0, 0, 1, place.downX * delta, place.downY * delta}, nullptr)});
            }
        }
        if (!isWritten) throw std::runtime_error("fragmentos no válidos");
        c.apply(edits, marks); c.dropUnusedResources(false); c.write(out, on);
    });
    return failed ? (status ? status : 1) : 0;
}

int cq_add_column(const uint8_t *p, size_t n, const char *password, int page, cq_column place, const double *color,
                  const uint32_t *text, const uint8_t *kinds, size_t length, const cq_new_font *font, int expectedTexts, int expectedImages,
                  uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password); check(c, expectedTexts, expectedImages); check(place);
        if (!length || !font) throw std::runtime_error("texto no válido");
        Writer w{c, place, M(), font, "", {}, "", ""}; std::string s;
        for (int i = 0; i < 3; ++i) s += fmt(color[i]) + " ";
        c.append(s + "rg BT " + w.write(text, kinds, length) + "ET "); c.write(out, on);
    });
}
