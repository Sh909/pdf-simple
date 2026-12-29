#pragma once
// Fuentes nuevas incrustadas en el PDF.
#include "cqpdf.h"
#include <cstdio>
#include <qpdf/QPDF.hh>
#include <string>
#include <vector>
using OH = QPDFObjectHandle;

namespace {
std::string hexString(std::string const &s) {
    static const char *d = "0123456789abcdef"; std::string o = "<";
    for (uint8_t c : s) { o += d[c >> 4]; o += d[c & 15]; } return o + ">";
}

OH realArray(std::vector<int> const &v) { auto a = OH::newArray(); for (int x : v) a.appendItem(OH::newInteger(x)); return a; }

/// Crea en el PDF la fuente, con códigos de dos bytes que son el número de cada glifo.
OH makeFont(QPDF &pdf, cq_new_font const &f) {
    auto file = pdf.newStream(std::string(reinterpret_cast<const char *>(f.data), f.size));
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
    cidFont.replaceKey("/BaseFont", name); cidFont.replaceKey("/W", w); cidFont.replaceKey("/FontDescriptor", pdf.makeIndirectObject(desc));
    auto font = OH::parse("<< /Type /Font /Subtype /Type0 /Encoding /Identity-H >>");
    font.replaceKey("/BaseFont", name);
    font.replaceKey("/DescendantFonts", OH::newArray(std::vector<OH>{pdf.makeIndirectObject(cidFont)}));
    font.replaceKey("/ToUnicode", pdf.newStream(
        "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n"
        "/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <ffff>\nendcodespacerange\n" + map +
        "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"));
    return pdf.makeIndirectObject(font);
}

/// La misma fuente, para escribir de arriba abajo.
OH writingDown(QPDF &pdf, OH font) {
    auto v = font.shallowCopy(); v.replaceKey("/Encoding", OH::newName("/Identity-V"));
    return pdf.makeIndirectObject(v);
}
} // namespace
