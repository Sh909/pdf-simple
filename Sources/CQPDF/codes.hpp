#pragma once
// Qué código de una fuente dibuja cada letra.
#include "content.hpp"
#include <chrono>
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
/// Los signos aparte que tiene Unicode para el texto vertical, como «︒», son los normales. La misma lista está en `VerticalText.swift`.
uint32_t plainForm(uint32_t u) {
    static const std::map<uint32_t, uint32_t> forms = {
        {0xFE10, 0xFF0C}, {0xFE11, 0x3001}, {0xFE12, 0x3002}, {0xFE13, 0xFF1A}, {0xFE14, 0xFF1B}, {0xFE15, 0xFF01}, {0xFE16, 0xFF1F}, {0xFE17, 0x3016}, {0xFE18, 0x3017},
        {0xFE19, 0x2026}, {0xFE30, 0x2025}, {0xFE31, 0x2014}, {0xFE35, 0xFF08}, {0xFE36, 0xFF09}, {0xFE37, 0xFF5B}, {0xFE38, 0xFF5D}, {0xFE39, 0x3014}, {0xFE3A, 0x3015},
        {0xFE3B, 0x3010}, {0xFE3C, 0x3011}, {0xFE3D, 0x300A}, {0xFE3E, 0x300B}, {0xFE3F, 0x3008}, {0xFE40, 0x3009}, {0xFE41, 0x300C}, {0xFE42, 0x300D}, {0xFE43, 0x300E},
        {0xFE44, 0x300F}, {0xFE47, 0xFF3B}, {0xFE48, 0xFF3D}};
    auto it = forms.find(u); return it == forms.end() ? u : it->second;
}
uint32_t number(std::string const &s) { uint32_t n = 0; for (uint8_t c : s) n = n << 8 | c; return n; }

/// Lee bfchar y bfrange de un ToUnicode.
/// `byCode`: además, qué letra es cada código. Dos códigos pueden ser la misma letra, con forma horizontal y vertical.
CodeMap readToUnicode(OH stream, CodeMap *byCode = nullptr) {
    CodeMap map;
    auto buffer = stream.getStreamData(); std::string t(reinterpret_cast<char *>(buffer->getBuffer()), buffer->getSize());
    std::vector<std::string> items; int mode = 0; bool array = false;
    auto add = [&](uint32_t code, uint32_t u) { if (u) { map.emplace(u, code); if (byCode) byCode->emplace(code, u); } };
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
    if (font.getKey("/Subtype").isNameAndEquals("/Type0")) {
        // Estas codificaciones japonesas, chinas y coreanas son directamente Unicode.
        auto e = font.getKey("/Encoding"); auto name = e.isName() ? e.getName() : "";
        if (name.rfind("/Uni", 0) == 0 && (name.find("UCS2") != std::string::npos || name.find("UTF16") != std::string::npos))
            for (uint32_t u = 32; u < 0xFFFE; ++u) if (u < 0xD800 || u >= 0xE000) map.emplace_hint(map.end(), u, u);
        return map;
    }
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

/// Windows pone «@» delante del nombre de las fuentes con las letras ya giradas para el texto vertical.
bool hasTurnedLetters(OH font) {
    auto n = font.getKey("/BaseFont"); if (!n.isName()) return false;
    auto s = n.getName(); return s.rfind("/@", 0) == 0 || (s.size() > 8 && s[7] == '+' && s[8] == '@');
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

/// Códigos de `needed` que ya se dibujan con una fuente incrustada: puede declarar letras que no trae.
std::set<uint32_t> usedCodes(Content &c, OH font, bool cid, std::set<uint32_t> const &needed) {
    std::set<uint32_t> used;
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
    return used;
}
} // namespace
