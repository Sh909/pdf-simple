// Sustituye parte de una línea de texto, con la fuente original o con una nueva.
#include "content.hpp"
#include <chrono>
#include <cmath>
#include <map>

namespace {
using CodeMap = std::map<uint32_t, uint32_t>; // Unicode → código en la fuente

struct NeedsFont : std::runtime_error { using std::runtime_error::runtime_error; };

/// Un único carácter Unicode a partir de UTF-16BE; 0 si son varios (ligaduras).
uint32_t single(std::string const &s) {
    auto u = [&](size_t i) { return uint32_t(uint8_t(s[i])) << 8 | uint8_t(s[i + 1]); };
    if (s.size() == 2) return u(0);
    if (s.size() == 4 && u(0) >= 0xD800 && u(0) < 0xDC00 && u(2) >= 0xDC00) return 0x10000 + ((u(0) - 0xD800) << 10) + (u(2) - 0xDC00);
    return 0;
}
uint32_t number(std::string const &s) { uint32_t n = 0; for (uint8_t c : s) n = n << 8 | c; return n; }

/// Lee bfchar y bfrange de un ToUnicode.
CodeMap readToUnicode(OH stream) {
    CodeMap map;
    auto buffer = stream.getStreamData(); std::string t(reinterpret_cast<char *>(buffer->getBuffer()), buffer->getSize());
    std::vector<std::string> items; int mode = 0; bool array = false;
    auto add = [&](uint32_t code, uint32_t u) { if (u) map.emplace(u, code); };
    std::vector<std::string> list;
    for (size_t i = 0; i < t.size();) {
        char c = t[i];
        if (c == '<' && i + 1 < t.size() && t[i + 1] != '<') {
            auto end = t.find('>', i); if (end == std::string::npos) break;
            std::string hex, raw; for (size_t k = i + 1; k < end; ++k) if (isxdigit(uint8_t(t[k]))) hex += t[k];
            if (hex.size() % 2) hex += '0';
            for (size_t k = 0; k < hex.size(); k += 2) raw += char(std::stoi(hex.substr(k, 2), nullptr, 16));
            i = end + 1;
            if (!mode) continue;
            if (array) { list.push_back(raw); continue; }
            items.push_back(raw);
            if (mode == 1 && items.size() == 2) { add(number(items[0]), single(items[1])); items.clear(); }
            if (mode == 2 && items.size() == 3) {
                uint32_t a = number(items[0]), b = number(items[1]), u = single(items[2]);
                if (u) for (uint32_t k = a; k <= b && k - a < 65536; ++k) add(k, u + (k - a));
                items.clear();
            }
        } else if (mode == 2 && c == '[') { array = true; list.clear(); ++i; }
        else if (mode == 2 && c == ']') {
            if (array && items.size() == 2) for (size_t k = 0; k < list.size(); ++k) add(number(items[0]) + uint32_t(k), single(list[k]));
            array = false; items.clear(); ++i;
        } else if (isalpha(uint8_t(c))) {
            size_t e = i; while (e < t.size() && isalnum(uint8_t(t[e]))) ++e;
            auto w = t.substr(i, e - i); i = e;
            if (w == "beginbfchar") mode = 1; else if (w == "beginbfrange") mode = 2;
            else if (w == "endbfchar" || w == "endbfrange") mode = 0;
            else continue;
            items.clear(); array = false;
        } else ++i;
    }
    return map;
}

uint32_t winAnsi(int c) {
    static const uint16_t high[32] = {0x20AC, 0, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0, 0x17D, 0,
        0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0, 0x17E, 0x178};
    return c < 32 ? 0 : c < 128 ? uint32_t(c) : c < 160 ? high[c - 128] : uint32_t(c);
}

/// Nombres de glifo habituales en /Differences.
uint32_t glyphName(std::string n) {
    if (!n.empty() && n[0] == '/') n.erase(0, 1);
    if (n.size() == 1) return uint8_t(n[0]);
    if (n.size() == 7 && n.rfind("uni", 0) == 0) return uint32_t(strtoul(n.c_str() + 3, nullptr, 16));
    static const std::map<std::string, uint32_t> names = {
        {"space", 32}, {"exclam", 33}, {"quotedbl", 34}, {"numbersign", 35}, {"dollar", 36}, {"percent", 37}, {"ampersand", 38},
        {"quotesingle", 39}, {"parenleft", 40}, {"parenright", 41}, {"asterisk", 42}, {"plus", 43}, {"comma", 44}, {"hyphen", 45},
        {"period", 46}, {"slash", 47}, {"zero", 48}, {"one", 49}, {"two", 50}, {"three", 51}, {"four", 52}, {"five", 53}, {"six", 54},
        {"seven", 55}, {"eight", 56}, {"nine", 57}, {"colon", 58}, {"semicolon", 59}, {"less", 60}, {"equal", 61}, {"greater", 62},
        {"question", 63}, {"at", 64}, {"bracketleft", 91}, {"backslash", 92}, {"bracketright", 93}, {"underscore", 95}, {"braceleft", 123},
        {"bar", 124}, {"braceright", 125}, {"exclamdown", 0xA1}, {"questiondown", 0xBF}, {"degree", 0xB0}, {"ordfeminine", 0xAA},
        {"ordmasculine", 0xBA}, {"guillemotleft", 0xAB}, {"guillemotright", 0xBB}, {"periodcentered", 0xB7}, {"Euro", 0x20AC},
        {"endash", 0x2013}, {"emdash", 0x2014}, {"quoteleft", 0x2018}, {"quoteright", 0x2019}, {"quotedblleft", 0x201C},
        {"quotedblright", 0x201D}, {"bullet", 0x2022}, {"ellipsis", 0x2026}, {"multiply", 0xD7}, {"divide", 0xF7}, {"plusminus", 0xB1},
        {"aacute", 0xE1}, {"eacute", 0xE9}, {"iacute", 0xED}, {"oacute", 0xF3}, {"uacute", 0xFA}, {"udieresis", 0xFC}, {"ntilde", 0xF1},
        {"Aacute", 0xC1}, {"Eacute", 0xC9}, {"Iacute", 0xCD}, {"Oacute", 0xD3}, {"Uacute", 0xDA}, {"Udieresis", 0xDC}, {"Ntilde", 0xD1},
        {"agrave", 0xE0}, {"egrave", 0xE8}, {"igrave", 0xEC}, {"ograve", 0xF2}, {"ugrave", 0xF9}, {"acircumflex", 0xE2},
        {"ecircumflex", 0xEA}, {"icircumflex", 0xEE}, {"ocircumflex", 0xF4}, {"ucircumflex", 0xFB}, {"adieresis", 0xE4},
        {"edieresis", 0xEB}, {"idieresis", 0xEF}, {"odieresis", 0xF6}, {"ccedilla", 0xE7}, {"Ccedilla", 0xC7}, {"atilde", 0xE3}, {"otilde", 0xF5}};
    auto it = names.find(n); return it == names.end() ? 0 : it->second;
}

CodeMap codesFor(OH font) {
    if (font.getKey("/ToUnicode").isStream()) { auto m = readToUnicode(font.getKey("/ToUnicode")); if (!m.empty()) return m; }
    CodeMap map;
    if (font.getKey("/Subtype").isNameAndEquals("/Type0")) return map;
    auto e = font.getKey("/Encoding");
    auto base = e.isDictionary() ? e.getKey("/BaseEncoding") : e;
    std::vector<uint32_t> table(256);
    for (int c = 32; c < 256; ++c) table[size_t(c)] = base.isNameAndEquals("/WinAnsiEncoding") ? winAnsi(c) : base.isName() && c < 127 ? uint32_t(c) : 0;
    if (e.isDictionary() && e.getKey("/Differences").isArray()) {
        int c = 0;
        for (auto &x : e.getKey("/Differences").getArrayAsVector()) {
            if (x.isInteger()) c = x.getIntValueAsInt();
            else if (x.isName()) { if (c >= 0 && c < 256) table[size_t(c)] = glyphName(x.getName()); ++c; }
        }
    }
    for (int c = 0; c < 256; ++c) if (table[size_t(c)]) map.emplace(table[size_t(c)], uint32_t(c));
    return map;
}

bool isEmbedded(OH font) {
    auto d = font.getKey("/Subtype").isNameAndEquals("/Type0") ? font.getKey("/DescendantFonts").getArrayItem(0) : font;
    if (d.getKey("/Subtype").isNameAndEquals("/Type3")) return true;
    auto f = d.getKey("/FontDescriptor");
    return f.isDictionary() && (f.hasKey("/FontFile") || f.hasKey("/FontFile2") || f.hasKey("/FontFile3"));
}

/// Añade a `used` los códigos que una página dibuja con esa fuente.
void collectUsed(OH page, QPDFObjGen font, bool cid, std::set<uint32_t> &used) {
    auto fonts = QPDFPageObjectHelper(page).getAttribute("/Resources", false).getKey("/Font");
    if (!fonts.isDictionary()) return;
    std::set<std::string> names;
    for (auto &k : fonts.getKeys()) if (fonts.getKey(k).getObjGen() == font) names.insert(k);
    if (names.empty()) return;
    Collector c; page.parsePageContents(&c);
    bool on = false; std::vector<bool> stack;
    for (auto &o : c.ops) {
        if (o.name == "q") stack.push_back(on);
        else if (o.name == "Q") { if (!stack.empty()) { on = stack.back(); stack.pop_back(); } }
        else if (o.name == "Tf" && !o.args.empty() && o.args[0].isName()) on = names.count(o.args[0].getName()) > 0;
        else if (on && (o.name == "Tj" || o.name == "TJ" || o.name == "'" || o.name == "\""))
            for (auto &x : Content::pieces(o)) if (x.isString()) {
                auto s = x.getStringValue();
                for (size_t i = 0; i + (cid ? 1 : 0) < s.size(); i += cid ? 2 : 1)
                    used.insert(cid ? uint32_t(uint8_t(s[i])) << 8 | uint8_t(s[i + 1]) : uint8_t(s[i]));
            }
    }
}

std::string hexString(std::string const &s) {
    static const char *d = "0123456789abcdef"; std::string o = "<";
    for (uint8_t c : s) { o += d[c >> 4]; o += d[c & 15]; } return o + ">";
}

struct Piece { std::string ops; double advance = 0; }; // avance en milésimas del tamaño

OH realArray(std::vector<int> const &v) { auto a = OH::newArray(); for (int x : v) a.appendItem(OH::newInteger(x)); return a; }

/// Incrusta la fuente en el PDF y devuelve su nombre en la página.
std::string embed(Content &c, cq_new_font const &f) {
    std::string key;
    auto file = c.pdf.newStream(std::string(reinterpret_cast<const char *>(f.data), f.size));
    file.getDict().replaceKey("/Length1", OH::newInteger((long long)f.size));
    auto name = OH::newName(std::string("/PDFSIM+") + f.name);
    auto desc = OH::parse("<< /Type /FontDescriptor >>");
    desc.replaceKey("/FontName", name); desc.replaceKey("/Flags", OH::newInteger(f.flags));
    desc.replaceKey("/FontBBox", realArray({f.bbox[0], f.bbox[1], f.bbox[2], f.bbox[3]}));
    desc.replaceKey("/ItalicAngle", OH::newInteger(f.italicAngle)); desc.replaceKey("/Ascent", OH::newInteger(f.ascent));
    desc.replaceKey("/Descent", OH::newInteger(f.descent)); desc.replaceKey("/CapHeight", OH::newInteger(f.capHeight));
    desc.replaceKey("/StemV", OH::newInteger(f.stemV)); desc.replaceKey("/FontFile2", file);
    auto cidFont = OH::parse("<< /Type /Font /Subtype /CIDFontType2 /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /CIDToGIDMap /Identity /DW 1000 >>");
    auto w = OH::newArray(); std::string map;
    char line[64];
    for (size_t i = 0; i < f.count; ++i) {
        w.appendItem(OH::newInteger(f.glyphs[i])); w.appendItem(realArray({f.widths[i]}));
        uint32_t u = f.unicodes[i];
        if (u < 0x10000) snprintf(line, sizeof line, "1 beginbfchar\n<%04x> <%04x>\nendbfchar\n", f.glyphs[i], u);
        else snprintf(line, sizeof line, "1 beginbfchar\n<%04x> <%04x%04x>\nendbfchar\n", f.glyphs[i], 0xD800 + ((u - 0x10000) >> 10), 0xDC00 + ((u - 0x10000) & 0x3FF));
        map += line;
    }
    cidFont.replaceKey("/BaseFont", name); cidFont.replaceKey("/W", w); cidFont.replaceKey("/FontDescriptor", c.pdf.makeIndirectObject(desc));
    auto font = OH::parse("<< /Type /Font /Subtype /Type0 /Encoding /Identity-H >>");
    font.replaceKey("/BaseFont", name);
    font.replaceKey("/DescendantFonts", OH::newArray(std::vector<OH>{c.pdf.makeIndirectObject(cidFont)}));
    font.replaceKey("/ToUnicode", c.pdf.newStream(
        "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n"
        "/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <ffff>\nendcodespacerange\n" + map +
        "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"));
    auto fonts = c.ownResource("/Font");
    for (int i = 1; fonts.hasKey(key = "/PSF" + std::to_string(i)); ++i) {}
    fonts.replaceKey(key, c.pdf.makeIndirectObject(font));
    return key;
}

/// El texto con una fuente nueva.
Piece withNew(Content &c, Show &sh, std::vector<uint32_t> const &text, cq_new_font const &f, std::string &key) {
    std::map<uint32_t, size_t> index; for (size_t i = 0; i < f.count; ++i) index[f.unicodes[i]] = i;
    if (key.empty()) key = embed(c, f);

    Piece p; std::string out;
    double word = 1000 * sh.st.tw / sh.st.size;
    for (auto u : text) {
        auto i = index.at(u); std::string code{char(f.glyphs[i] >> 8), char(f.glyphs[i] & 255)};
        out += hexString(code); p.advance += f.widths[i] + 1000 * sh.st.tc / sh.st.size;
        // Tw no se aplica a fuentes de dos bytes: se reproduce a mano.
        if (u == 32 && word != 0) { out += " " + fmt(-word) + " "; p.advance += word; }
    }
    p.ops = key + " " + fmt(sh.st.size) + " Tf [" + out + "] TJ " + OH::newName(sh.st.font).unparse() + " " + fmt(sh.st.size) + " Tf";
    return p;
}
/// El texto con la fuente original. Las palabras con letras que esa fuente no tiene usan `fallback`;
/// si no se indica, falla con NeedsFont.
Piece withOriginal(Content &c, Show &sh, std::vector<uint32_t> const &text, cq_new_font const *fallback, std::string &key) {
    if (fallback && fallback->whole) return withNew(c, sh, text, *fallback, key);
    auto font = c.resources().getKey("/Font").getKey(sh.st.font);
    if (!font.isDictionary()) {
        if (!fallback) throw NeedsFont("fuente desconocida");
        return withNew(c, sh, text, *fallback, key);
    }
    auto codes = codesFor(font); bool cid = font.getKey("/Subtype").isNameAndEquals("/Type0");
    std::set<uint32_t> needed, used;
    for (auto u : text) {
        auto it = codes.find(u);
        if (it != codes.end()) needed.insert(it->second);
        else if (u != 32 && !fallback) throw NeedsFont("letra sin código");
    }
    if (isEmbedded(font)) {
        // Una fuente recortada puede declarar letras que no trae: solo valen las que ya se usan.
        auto missing = [&] { return std::any_of(needed.begin(), needed.end(), [&](uint32_t k) { return !used.count(k); }); };
        auto id = font.getObjGen();
        collectUsed(c.page, id, cid, used);
        if (missing() && font.isIndirect()) {
            auto pages = QPDFPageDocumentHelper(c.pdf).getAllPages();
            long here = 0, n = long(pages.size());
            for (long i = 0; i < n; ++i) if (pages[size_t(i)].getObjectHandle().getObjGen() == c.page.getObjGen()) here = i;
            auto limit = std::chrono::steady_clock::now() + std::chrono::milliseconds(1200);
            for (long d = 1; d < n && missing() && std::chrono::steady_clock::now() < limit; ++d)
                for (long i : {here - d, here + d}) if (i >= 0 && i < n) collectUsed(pages[size_t(i)].getObjectHandle(), id, cid, used);
        }
    } else for (auto k : needed) used.insert(k);
    auto available = [&](uint32_t u) { auto it = codes.find(u); return u == 32 || (it != codes.end() && used.count(it->second)); };
    if (!std::all_of(text.begin(), text.end(), available)) {
        if (!fallback) throw NeedsFont("letra no incluida");
        // Cambia de fuente por palabras enteras: el resto de la línea conserva la suya.
        Piece all; std::vector<uint32_t> part; bool partIsNew = false;
        auto close = [&] {
            if (part.empty()) return;
            auto p = partIsNew ? withNew(c, sh, part, *fallback, key) : withOriginal(c, sh, part, nullptr, key);
            all.ops += (all.ops.empty() ? "" : " ") + p.ops; all.advance += p.advance; part.clear();
        };
        for (size_t i = 0; i < text.size();) {
            size_t end = i; while (end < text.size() && (text[end] == 32) == (text[i] == 32)) ++end;
            bool isNew = !std::all_of(text.begin() + long(i), text.begin() + long(end), available);
            if (isNew != partIsNew) { close(); partIsNew = isNew; }
            part.insert(part.end(), text.begin() + long(i), text.begin() + long(end)); i = end;
        }
        close(); return all;
    }
    auto m = c.metrics(sh.st.font);
    Piece p; std::string run, out;
    auto flush = [&] { if (!run.empty()) out += hexString(run); run.clear(); };
    for (auto u : text) {
        auto it = codes.find(u);
        if (it == codes.end() || !used.count(it->second)) { flush(); out += " -278 "; p.advance += 278; continue; } // espacio como hueco
        uint32_t k = it->second;
        if (cid) run += char(k >> 8);
        run += char(k & 255);
        p.advance += m.width(k) + 1000 * (sh.st.tc + (!cid && k == 32 ? sh.st.tw : 0)) / sh.st.size;
    }
    flush(); p.ops = "[" + out + "] TJ"; return p;
}

} // namespace

int cq_replace_text(const uint8_t *p, size_t n, const char *password, int page, const cq_fragment *line, size_t count, size_t replaced,
                    const uint32_t *text, size_t length, const cq_new_font *font, int expectedTexts, int expectedImages,
                    uint8_t **out, size_t *on, char *err, size_t en) {
    int status = 0;
    int failed = guard(err, en, [&] {
        Content c(p, n, page, password);
        if (int(c.shows.size()) != expectedTexts || int(c.images.size()) != expectedImages)
            throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
        if (!replaced || replaced > count) throw std::runtime_error("fragmentos no válidos");
        std::vector<uint32_t> value(text, text + length);
        std::vector<Edit> edits; std::set<size_t> marks;
        auto advanceOr = [&](cq_fragment const &f) { // final del fragmento sobre la línea
            auto &sh = c.shows.at(size_t(f.index));
            try { return f.origin + c.advance(sh) / 1000 * sh.st.size * f.scale; } catch (std::exception &) { return f.end; }
        };
        auto &first = line[0]; auto &sh = c.shows.at(size_t(first.index));
        if (sh.st.size == 0 || first.scale == 0) throw std::runtime_error("tamaño de letra no válido");
        std::string key; // la fuente nueva se incrusta una sola vez
        auto write = [&](Show &s) {
            if (value.empty()) return Piece();
            if (s.st.size == 0) throw std::runtime_error("tamaño de letra no válido");
            try { return withOriginal(c, s, value, font, key); }
            catch (NeedsFont &) { status = 2; throw; }
        };
        Piece piece = write(sh);
        double shift = first.origin + piece.advance / 1000 * sh.st.size * first.scale - advanceOr(line[replaced - 1]);
        for (size_t i = 0; i < count; ++i) {
            auto &s = c.shows.at(size_t(line[i].index)); auto &o = c.ops[s.op];
            if (line[i].role != cq_shift) {
                Piece own = i == 0 ? piece : line[i].role == cq_write ? write(s) : Piece();
                edits.push_back({o.start, o.end, c.removal(s, own.advance, own.ops.empty() ? "" : own.ops + " ")});
                marks.insert(s.marks.begin(), s.marks.end());
            } else if (std::fabs(shift) > 0.01 && s.st.size != 0 && line[i].scale != 0) {
                // El resto de la línea se desplaza sin tocar su contenido.
                double k = shift / line[i].scale / s.st.size * 1000;
                std::string before = "[" + fmt(-k) + "] TJ ", after = " [" + fmt(k) + "] TJ", body = c.data.substr(o.start, o.end - o.start);
                if (o.name == "'") body = "T* " + before + o.args[0].unparseBinary() + " Tj";
                else if (o.name == "\"") body = o.args[0].unparse() + " Tw " + o.args[1].unparse() + " Tc T* " + before + o.args[2].unparseBinary() + " Tj";
                else body = before + body;
                edits.push_back({o.start, o.end, body + after});
            }
        }
        c.apply(edits, marks); c.dropUnusedResources(false); c.write(out, on);
    });
    return failed ? (status ? status : 1) : 0;
}

int cq_add_text(const uint8_t *p, size_t n, const char *password, int page, const double *m, double size, const double *color,
                const uint32_t *text, size_t length, const cq_new_font *font, int expectedTexts, int expectedImages,
                uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password);
        if (int(c.shows.size()) != expectedTexts || int(c.images.size()) != expectedImages) throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
        if (!length || size <= 0) throw std::runtime_error("texto no válido");
        std::map<uint32_t, uint16_t> glyphs; for (size_t i = 0; i < font->count; ++i) glyphs[font->unicodes[i]] = font->glyphs[i];
        std::string codes, s;
        for (size_t i = 0; i < length; ++i) { auto g = glyphs.at(text[i]); codes += char(g >> 8); codes += char(g & 255); }
        for (int i = 0; i < 3; ++i) s += fmt(color[i]) + " ";
        s += "rg BT " + embed(c, *font) + " " + fmt(size) + " Tf ";
        for (int i = 0; i < 6; ++i) s += fmt(m[i]) + " ";
        c.append(s + "Tm " + hexString(codes) + " Tj ET ");
        c.write(out, on);
    });
}

int cq_restyle_text(const uint8_t *p, size_t n, const char *password, int page, const cq_move *moves, size_t count, double scale, const double *color,
                    int expectedTexts, int expectedImages, uint8_t **out, size_t *on, char *err, size_t en) {
    return guard(err, en, [&] {
        Content c(p, n, page, password);
        if (int(c.shows.size()) != expectedTexts || int(c.images.size()) != expectedImages) throw std::runtime_error("PDFium y qpdf no ven los mismos elementos");
        if (!count || !(scale > 0)) throw std::runtime_error("cambio no válido");
        std::vector<Edit> edits;
        for (size_t i = 0; i < count; ++i) {
            auto &sh = c.shows.at(size_t(moves[i].index)); auto &o = c.ops[sh.op]; auto &st = sh.st;
            if (st.size == 0) throw std::runtime_error("tamaño de letra no válido");
            double dx = moves[i].dx / st.size * 1000, dy = moves[i].dy;
            auto font = [&](double k) { return OH::newName(st.font).unparse() + " " + fmt(st.size * k) + " Tf " + fmt(st.tc * k) + " Tc " + fmt(st.tw * k) + " Tw "; };
            std::string s, draw = c.data.substr(o.start, o.end - o.start);
            if (o.name == "'") { s = "T* "; draw = o.args[0].unparseBinary() + " Tj"; }
            if (o.name == "\"") { s = o.args[0].unparse() + " Tw " + o.args[1].unparse() + " Tc T* "; draw = o.args[2].unparseBinary() + " Tj"; }
            // A lo largo de la línea se mueve con un hueco; en vertical, con la elevación. Así no cambia la matriz de los demás textos.
            if (std::fabs(dx) > 1e-4) s += "[" + fmt(-dx) + "] TJ ";
            if (scale != 1) s += font(scale);
            if (std::fabs(dy) > 1e-5) s += fmt(st.rise + dy) + " Ts ";
            if (color) { for (int k = 0; k < 3; ++k) s += fmt(color[k]) + " "; s += "rg "; }
            s += draw + " ";
            if (color) s += st.fill + " ";
            if (std::fabs(dy) > 1e-5) s += fmt(st.rise) + " Ts ";
            if (scale != 1) s += font(1);
            if (c.nextIsRelative(sh.op)) {
                double back = dx + (scale != 1 ? (scale - 1) * c.advance(sh) : 0);
                if (std::fabs(back) > 1e-4) s += "[" + fmt(back) + "] TJ";
            }
            edits.push_back({o.start, o.end, s});
        }
        c.apply(edits, {}); c.write(out, on);
    });
}
