#pragma once
// Borra los píxeles de una zona de una imagen. El resto queda igual.
#include "matrix.hpp"
#include <csetjmp>
#include <cstdio>
#include <functional>
#include <jpeglib.h>

namespace {
/// Algo que no se puede quitar sin afectar a lo demás: mejor no cambiar nada que dejarlo dentro.
struct Unsupported : std::runtime_error { using std::runtime_error::runtime_error; };

struct Point { double x, y; };
/// Polígono convexo.
using Polygon = std::vector<Point>;

Point mapped(M const &m, Point p) { return {m.a * p.x + m.c * p.y + m.e, m.b * p.x + m.d * p.y + m.f}; }
Polygon mapped(M const &m, Polygon p) { for (auto &q : p) q = mapped(m, q); return p; }
double signedArea(Polygon const &p) {
    double s = 0;
    for (size_t i = 0; i < p.size(); ++i) { auto &a = p[i], &b = p[(i + 1) % p.size()]; s += a.x * b.y - b.x * a.y; }
    return s / 2;
}
double area(Polygon const &p) { return std::fabs(signedArea(p)); }
/// Distancia de un punto a cada lado del polígono, positiva hacia dentro.
double depth(Polygon const &zone, size_t side, double sign, Point p) {
    auto &a = zone[side], &b = zone[(side + 1) % zone.size()];
    double dx = b.x - a.x, dy = b.y - a.y, length = std::hypot(dx, dy);
    return length < 1e-9 ? 1e9 : sign * (dx * (p.y - a.y) - dy * (p.x - a.x)) / length;
}
/// Parte de un polígono convexo que está dentro de otro.
Polygon clip(Polygon p, Polygon const &zone) {
    double sign = signedArea(zone) < 0 ? -1 : 1;
    for (size_t side = 0; side < zone.size() && !p.empty(); ++side) {
        Polygon out;
        for (size_t i = 0; i < p.size(); ++i) {
            auto a = p[i], b = p[(i + 1) % p.size()]; double da = depth(zone, side, sign, a), db = depth(zone, side, sign, b);
            if (da >= 0) out.push_back(a);
            if ((da >= 0) != (db >= 0)) { double t = da / (da - db); out.push_back({a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t}); }
        }
        p = out;
    }
    return p;
}
bool contains(Polygon const &zone, Point p, double margin = 0.01) {
    double sign = signedArea(zone) < 0 ? -1 : 1;
    for (size_t side = 0; side < zone.size(); ++side) if (depth(zone, side, sign, p) < -margin) return false;
    return true;
}
bool contains(Polygon const &zone, Polygon const &p) { return std::all_of(p.begin(), p.end(), [&](Point q) { return contains(zone, q); }); }

/// Columnas que hay que borrar en cada fila.
struct Region {
    int w, h; std::vector<std::vector<std::pair<int, int>>> rows; bool empty = true;

    /// `zones`, en el cuadrado unidad de la imagen, con el origen abajo. Se borra todo píxel que toquen.
    Region(int w, int h, std::vector<Polygon> const &zones) : w(w), h(h), rows(size_t(h)) {
        Polygon all{{0, 0}, {double(w), 0}, {double(w), double(h)}, {0, double(h)}};
        for (auto zone : zones) {
            for (auto &p : zone) p = {p.x * w, (1 - p.y) * h};
            zone = clip(zone, all);
            if (area(zone) < 1e-6) continue;
            auto [low, high] = std::minmax_element(zone.begin(), zone.end(), [](auto &a, auto &b) { return a.y < b.y; });
            for (int y = std::max(0, int(std::floor(low->y + 1e-3))), end = std::min(h, int(std::ceil(high->y - 1e-3))); y < end; ++y) {
                auto band = clip(zone, {{0, double(y)}, {double(w), double(y)}, {double(w), y + 1.0}, {0, y + 1.0}});
                if (band.empty()) continue;
                auto [left, right] = std::minmax_element(band.begin(), band.end(), [](auto &a, auto &b) { return a.x < b.x; });
                int from = std::max(0, int(std::floor(left->x + 1e-3))), to = std::min(w, int(std::ceil(right->x - 1e-3)));
                if (from < to) { rows[size_t(y)].push_back({from, to}); empty = false; }
            }
        }
    }
    bool touches(int x0, int y0, int x1, int y1) const {
        for (int y = std::max(0, y0); y < std::min(h, y1); ++y) for (auto &[a, b] : rows[size_t(y)]) if (a < x1 && x0 < b) return true;
        return false;
    }
    /// Pone a cero los bits de la zona, en filas que ocupan un número entero de bytes.
    void blank(std::string &data, int bits) const {
        size_t row = (size_t(w) * size_t(bits) + 7) / 8;
        data.resize(row * size_t(h), 0);
        for (size_t y = 0; y < size_t(h); ++y) for (auto &[a, b] : rows[y]) {
            size_t from = size_t(a) * size_t(bits), to = size_t(b) * size_t(bits); auto line = reinterpret_cast<uint8_t *>(data.data()) + y * row;
            for (; from < to && from % 8; ++from) line[from / 8] &= uint8_t(~(0x80 >> from % 8));
            for (; from + 8 <= to; from += 8) line[from / 8] = 0;
            for (; from < to; ++from) line[from / 8] &= uint8_t(~(0x80 >> from % 8));
        }
    }
};

// MARK: JPEG

struct JpegError { jpeg_error_mgr manager; jmp_buf jump; };
void jpegFailed(j_common_ptr c) { longjmp(reinterpret_cast<JpegError *>(c->err)->jump, 1); }
void jpegQuiet(j_common_ptr) {}
jpeg_error_mgr *handler(JpegError &e) {
    auto m = jpeg_std_error(&e.manager); m->error_exit = jpegFailed; m->output_message = jpegQuiet; return m;
}
/// Escribe en memoria; `out` lo libera quien llama.
struct JpegOutput { unsigned char *data = nullptr; unsigned long size = 0; ~JpegOutput() { free(data); } };

/// Píxeles en el espacio de color propio del archivo, sin suavizar el color al ampliarlo: así volver a comprimirlos es exacto.
bool readJpeg(std::string const &in, std::string &pixels, int &w, int &h, int &n) {
    jpeg_decompress_struct d; JpegError e; d.err = handler(e);
    if (setjmp(e.jump)) { jpeg_destroy_decompress(&d); return false; }
    jpeg_create_decompress(&d);
    jpeg_mem_src(&d, reinterpret_cast<const unsigned char *>(in.data()), in.size());
    jpeg_read_header(&d, TRUE);
    d.out_color_space = d.jpeg_color_space; d.do_fancy_upsampling = FALSE; d.dct_method = JDCT_ISLOW;
    jpeg_start_decompress(&d);
    w = int(d.output_width); h = int(d.output_height); n = d.output_components;
    if (size_t(w) * size_t(h) > 400'000'000) { jpeg_destroy_decompress(&d); return false; }
    pixels.resize(size_t(w) * size_t(h) * size_t(n));
    while (d.output_scanline < d.output_height) {
        JSAMPROW line = reinterpret_cast<JSAMPROW>(pixels.data()) + size_t(d.output_scanline) * size_t(w) * size_t(n);
        jpeg_read_scanlines(&d, &line, 1);
    }
    jpeg_finish_decompress(&d); jpeg_destroy_decompress(&d);
    return true;
}
/// Comprime los píxeles con las mismas tablas y el mismo muestreo que `like`.
bool writeJpeg(std::string const &like, std::string &pixels, int w, int n, JpegOutput &out) {
    jpeg_decompress_struct d; jpeg_compress_struct c; JpegError e; d.err = handler(e); c.err = &e.manager;
    jpeg_create_decompress(&d); jpeg_create_compress(&c);
    if (setjmp(e.jump)) { jpeg_destroy_compress(&c); jpeg_destroy_decompress(&d); return false; }
    jpeg_mem_src(&d, reinterpret_cast<const unsigned char *>(like.data()), like.size());
    jpeg_read_header(&d, TRUE);
    jpeg_read_coefficients(&d); // las tablas pueden venir después de la cabecera
    jpeg_copy_critical_parameters(&d, &c);
    c.dct_method = JDCT_ISLOW;
    jpeg_mem_dest(&c, &out.data, &out.size);
    jpeg_start_compress(&c, TRUE);
    while (c.next_scanline < c.image_height) {
        JSAMPROW line = reinterpret_cast<JSAMPROW>(pixels.data()) + size_t(c.next_scanline) * size_t(w) * size_t(n);
        jpeg_write_scanlines(&c, &line, 1);
    }
    jpeg_finish_compress(&c); jpeg_destroy_compress(&c); jpeg_destroy_decompress(&d);
    return true;
}
/// Copia de `in` con los bloques que toca la zona tomados de `blanked`. Los demás no pierden calidad.
bool mixJpeg(std::string const &in, JpegOutput const &blanked, Region const &region, JpegOutput &out) {
    jpeg_decompress_struct a, b; jpeg_compress_struct c; JpegError e; a.err = handler(e); b.err = c.err = &e.manager;
    jpeg_create_decompress(&a); jpeg_create_decompress(&b); jpeg_create_compress(&c);
    auto close = [&] { jpeg_destroy_compress(&c); jpeg_destroy_decompress(&b); jpeg_destroy_decompress(&a); };
    if (setjmp(e.jump)) { close(); return false; }
    jpeg_mem_src(&a, reinterpret_cast<const unsigned char *>(in.data()), in.size()); jpeg_read_header(&a, TRUE);
    jpeg_mem_src(&b, blanked.data, blanked.size); jpeg_read_header(&b, TRUE);
    auto to = jpeg_read_coefficients(&a), from = jpeg_read_coefficients(&b);
    if (a.num_components != b.num_components) { close(); return false; }
    for (int i = 0; i < a.num_components; ++i) {
        auto &p = a.comp_info[i], &q = b.comp_info[i];
        if (p.width_in_blocks != q.width_in_blocks || p.height_in_blocks != q.height_in_blocks) { close(); return false; }
        int bw = 8 * a.max_h_samp_factor / p.h_samp_factor, bh = 8 * a.max_v_samp_factor / p.v_samp_factor;
        // También los bloques de relleno que completan la última fila y columna.
        JDIMENSION columns = (p.width_in_blocks + JDIMENSION(p.h_samp_factor) - 1) / JDIMENSION(p.h_samp_factor) * JDIMENSION(p.h_samp_factor);
        JDIMENSION rows = (p.height_in_blocks + JDIMENSION(p.v_samp_factor) - 1) / JDIMENSION(p.v_samp_factor) * JDIMENSION(p.v_samp_factor);
        for (JDIMENSION y = 0; y < rows; ++y) {
            auto target = a.mem->access_virt_barray(reinterpret_cast<j_common_ptr>(&a), to[i], y, 1, TRUE);
            auto source = b.mem->access_virt_barray(reinterpret_cast<j_common_ptr>(&b), from[i], y, 1, FALSE);
            int y0 = int(std::min(y, p.height_in_blocks - 1)) * bh;
            for (JDIMENSION x = 0; x < columns; ++x) {
                int x0 = int(std::min(x, p.width_in_blocks - 1)) * bw;
                if (region.touches(x0, y0, x0 + bw, y0 + bh)) memcpy(target[0][x], source[0][x], sizeof(JBLOCK));
            }
        }
    }
    jpeg_copy_critical_parameters(&a, &c);
    c.optimize_coding = TRUE; c.write_Adobe_marker = a.saw_Adobe_marker;
    jpeg_mem_dest(&c, &out.data, &out.size);
    jpeg_write_coefficients(&c, to);
    jpeg_finish_compress(&c); jpeg_finish_decompress(&a); jpeg_finish_decompress(&b); close();
    return true;
}
/// JPEG nuevo a partir de píxeles de gris o de color.
bool newJpeg(std::string &pixels, int w, int h, int n, JpegOutput &out) {
    jpeg_compress_struct c; JpegError e; c.err = handler(e);
    jpeg_create_compress(&c);
    if (setjmp(e.jump)) { jpeg_destroy_compress(&c); return false; }
    jpeg_mem_dest(&c, &out.data, &out.size);
    c.image_width = JDIMENSION(w); c.image_height = JDIMENSION(h); c.input_components = n; c.in_color_space = n == 1 ? JCS_GRAYSCALE : JCS_RGB;
    jpeg_set_defaults(&c); jpeg_set_quality(&c, 92, TRUE); c.optimize_coding = TRUE;
    c.comp_info[0].h_samp_factor = c.comp_info[0].v_samp_factor = 1; // color sin reducir
    jpeg_start_compress(&c, TRUE);
    while (c.next_scanline < c.image_height) {
        JSAMPROW line = reinterpret_cast<JSAMPROW>(pixels.data()) + size_t(c.next_scanline) * size_t(w) * size_t(n);
        jpeg_write_scanlines(&c, &line, 1);
    }
    jpeg_finish_compress(&c); jpeg_destroy_compress(&c);
    return true;
}
/// El JPEG sin lo que había en la zona; vacío si no es de un tipo que se sepa tratar bloque a bloque.
std::string blankJpeg(std::string const &in, std::vector<Polygon> const &zones, int width, int height) {
    std::string pixels; int w = 0, h = 0, n = 0;
    if (!readJpeg(in, pixels, w, h, n) || w != width || h != height) return "";
    Region region(w, h, zones);
    region.blank(pixels, 8 * n);
    // En los archivos de luz y color, el cero del color está en 128.
    if (n >= 3) {
        jpeg_decompress_struct d; JpegError e; d.err = handler(e); jpeg_create_decompress(&d);
        if (setjmp(e.jump)) { jpeg_destroy_decompress(&d); return ""; }
        jpeg_mem_src(&d, reinterpret_cast<const unsigned char *>(in.data()), in.size()); jpeg_read_header(&d, TRUE);
        bool split = d.jpeg_color_space == JCS_YCbCr || d.jpeg_color_space == JCS_YCCK;
        jpeg_destroy_decompress(&d);
        if (split) for (size_t y = 0; y < size_t(h); ++y) for (auto &[a, b] : region.rows[y]) for (int x = a; x < b; ++x)
            for (int k = 1; k < 3; ++k) pixels[(y * size_t(w) + size_t(x)) * size_t(n) + size_t(k)] = char(128);
    }
    JpegOutput blanked, out;
    if (!writeJpeg(in, pixels, w, n, blanked) || !mixJpeg(in, blanked, region, out)) return "";
    return {reinterpret_cast<char *>(out.data), out.size};
}

// MARK: Imágenes de un PDF

int integer(OH d, char const *key, int other = 0) { auto o = d.getKey(key); return o.isInteger() ? o.getIntValueAsInt() : other; }

/// Dibuja una imagen que qpdf no sabe leer: recibe un PDF con solo ella, a un punto por píxel.
using Decoder = std::function<bool(std::string const &pdf, int w, int h, int channels, std::string &pixels)>;

std::string alone(QPDF &pdf, OH image, int w, int h) {
    QPDF one; one.emptyPDF(); one.setSuppressWarnings(true);
    auto copy = pdf.newStream(image.getRawStreamData()); auto d = image.getDict().shallowCopy();
    for (auto k : {"/SMask", "/Mask", "/OC", "/Alternates", "/OPI", "/Metadata", "/PieceInfo", "/Length"}) d.removeKey(k);
    // El suavizado mezclaría la zona con lo de alrededor.
    d.replaceKey("/Interpolate", OH::newBool(false));
    copy.replaceDict(d);
    // Solo se pueden copiar a otro documento objetos numerados.
    auto mine = one.copyForeignObject(copy);
    auto resources = OH::newDictionary(), objects = OH::newDictionary();
    objects.replaceKey("/I", mine); resources.replaceKey("/XObject", objects);
    auto page = OH::newDictionary();
    page.replaceKey("/Type", OH::newName("/Page")); page.replaceKey("/Resources", resources);
    page.replaceKey("/MediaBox", OH::parse("[0 0 " + std::to_string(w) + " " + std::to_string(h) + "]"));
    page.replaceKey("/Contents", one.newStream("0 g " + std::to_string(w) + " 0 0 " + std::to_string(h) + " 0 0 cm /I Do"));
    QPDFPageDocumentHelper(one).addPage(QPDFPageObjectHelper(one.makeIndirectObject(page)), false);
    QPDFWriter writer(one); writer.setOutputMemory(); writer.write();
    auto b = writer.getBufferSharedPointer();
    return {reinterpret_cast<char *>(b->getBuffer()), b->getSize()};
}

/// Copia de la imagen sin los píxeles de las zonas, que van en su cuadrado unidad.
OH blankImage(QPDF &pdf, OH image, std::vector<Polygon> const &zones, Decoder const &decode, bool isMask = false) {
    auto old = image.getDict(); int w = integer(old, "/Width"), h = integer(old, "/Height");
    if (w < 1 || h < 1 || size_t(w) * size_t(h) > 400'000'000) throw Unsupported("tamaño de imagen no válido");
    bool stencil = old.getKey("/ImageMask").isBool() && old.getKey("/ImageMask").getBoolValue();
    int bits = stencil ? 1 : integer(old, "/BitsPerComponent", 8);
    auto d = old.shallowCopy();
    for (auto k : {"/Filter", "/DecodeParms", "/Length", "/Alternates", "/OPI", "/Metadata", "/PieceInfo", "/StructParent"}) d.removeKey(k);

    auto filter = old.getKey("/Filter"); std::string data;
    if (filter.isArray() && filter.getArrayNItems() == 1) filter = filter.getArrayItem(0);
    auto text = [](std::shared_ptr<Buffer> b) { return std::string(reinterpret_cast<char *>(b->getBuffer()), b->getSize()); };
    if (filter.isNameAndEquals("/DCTDecode")) data = blankJpeg(text(image.getRawStreamData()), zones, w, h);
    if (!data.empty()) d.replaceKey("/Filter", OH::newName("/DCTDecode"));
    else {
        Region region(w, h, zones); bool read = false;
        try { data = text(image.getStreamData(qpdf_dl_all)); read = true; } catch (std::exception &) {}
        if (read) {
            // Bits por píxel: los que caben en cada fila, sin depender del espacio de color.
            size_t row = data.size() / size_t(h), least = 0; int n = 0;
            for (int k = 1; k <= 32; ++k) { size_t need = (size_t(w) * size_t(k) * size_t(bits) + 7) / 8; if (need <= row) { n = k; least = need; } }
            auto space = old.getKey("/ColorSpace");
            if (stencil) n = 1;
            else if (space.isName()) n = space.getName() == "/DeviceGray" || space.getName() == "/G" ? 1 : space.getName() == "/DeviceRGB" ? 3 : space.getName() == "/DeviceCMYK" ? 4 : n;
            else if (space.isArray() && space.getArrayNItems() > 1 && space.getArrayItem(0).isName()) {
                auto s = space.getArrayItem(0).getName(), x = std::string(); auto o = space.getArrayItem(1);
                if (s == "/Indexed" || s == "/Separation" || s == "/CalGray") n = 1;
                else if (s == "/CalRGB" || s == "/Lab") n = 3;
                else if (s == "/ICCBased" && o.isStream()) n = integer(o.getDict(), "/N", n);
                else if (s == "/DeviceN" && o.isArray()) n = o.getArrayNItems();
            }
            least = (size_t(w) * size_t(n) * size_t(bits) + 7) / 8;
            if (n < 1 || least == 0) throw Unsupported("imagen dañada");
            region.blank(data, n * bits);
        } else {
            if (old.getKey("/Mask").isArray() || integer(old, "/SMaskInData") != 0) throw Unsupported("transparencia de la imagen no admitida");
            auto space = old.getKey("/ColorSpace");
            bool gray = stencil || isMask || space.isNameAndEquals("/DeviceGray")
                || (space.isArray() && space.getArrayNItems() > 1 && (space.getArrayItem(0).isNameAndEquals("/CalGray")
                    || (space.getArrayItem(0).isNameAndEquals("/ICCBased") && space.getArrayItem(1).isStream() && integer(space.getArrayItem(1).getDict(), "/N") == 1)));
            std::string pixels; int n = gray ? 1 : 3;
            if (!decode || !decode(alone(pdf, image, w, h), w, h, n, pixels) || pixels.size() != size_t(w) * size_t(h) * size_t(n))
                throw Unsupported("formato de imagen no admitido");
            // Lo dibujado ya tiene aplicados los valores y colores de la imagen.
            d.removeKey("/Decode");
            if (gray && (stencil || bits == 1)) {
                size_t row = (size_t(w) + 7) / 8; data.assign(row * size_t(h), 0);
                for (size_t y = 0; y < size_t(h); ++y) for (size_t x = 0; x < size_t(w); ++x)
                    if (uint8_t(pixels[y * size_t(w) + x]) >= 128) data[y * row + x / 8] = char(uint8_t(data[y * row + x / 8]) | 0x80 >> x % 8);
                region.blank(data, 1); bits = 1;
            } else {
                region.blank(pixels, 8 * n); bits = 8; JpegOutput out;
                if (!isMask && newJpeg(pixels, w, h, n, out)) {
                    data.assign(reinterpret_cast<char *>(out.data), out.size); d.replaceKey("/Filter", OH::newName("/DCTDecode"));
                } else data = pixels;
            }
            if (!stencil) { d.replaceKey("/ColorSpace", OH::newName(gray ? "/DeviceGray" : "/DeviceRGB")); d.replaceKey("/BitsPerComponent", OH::newInteger(bits)); }
        }
    }
    // Las máscaras también dibujan la forma de lo que había.
    if (!isMask) for (auto k : {"/SMask", "/Mask"}) if (old.getKey(k).isStream()) d.replaceKey(k, blankImage(pdf, old.getKey(k), zones, decode, true));
    auto result = pdf.newStream(data);
    for (auto &k : d.getKeys()) if (k != "/Length") result.getDict().replaceKey(k, d.getKey(k));
    return result;
}
} // namespace
