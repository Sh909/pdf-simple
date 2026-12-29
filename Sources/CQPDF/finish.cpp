// Copia final: la reduce de tamaño y cambia su contraseña.
#include "rewrite.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <map>
#include <qpdf/Pl_Buffer.hh>
#include <qpdf/Pl_DCT.hh>
#include <qpdf/QPDFAcroFormDocumentHelper.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <set>
#include <stdexcept>
#include <vector>
#include <zlib.h>

namespace {
using Matrix = std::array<double, 6>;
using Bytes = std::vector<unsigned char>;
double num(OH o) { return o.isNumber() ? o.getNumericValue() : 0; }

/// Aplica primero `a` y después `b`.
Matrix times(Matrix const &a, Matrix const &b) {
    return {a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3],
            a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5]};
}
Matrix matrix(OH o) {
    Matrix m{1, 0, 0, 1, 0, 0};
    if (o.isArray() && o.getArrayNItems() == 6) for (int i = 0; i < 6; ++i) m[i] = num(o.getArrayItem(i));
    return m;
}

/// Tamaño máximo, en puntos, al que se ve cada imagen en todo el documento.
struct Usage {
    struct Size { double w = 0, h = 0; };
    std::map<QPDFObjGen, Size> shown;
    /// Usadas donde no se sabe a qué tamaño se ven: no se tocan.
    std::set<QPDFObjGen> unknown;
    std::set<QPDFObjGen> seen;

    struct Reader : OH::ParserCallbacks {
        Usage &usage; OH objects; Matrix now; int depth; std::vector<Matrix> stack; std::vector<OH> args;
        Reader(Usage &u, OH resources, Matrix const &m, int depth) : usage(u), objects(resources.isDictionary() ? resources.getKey("/XObject") : OH::newNull()), now(m), depth(depth) {}
        void handleObject(OH o) override {
            if (!o.isOperator()) { args.push_back(o); return; }
            auto name = o.getOperatorValue();
            if (name == "q") stack.push_back(now);
            else if (name == "Q") { if (!stack.empty()) { now = stack.back(); stack.pop_back(); } }
            else if (name == "cm" && args.size() == 6) { Matrix m; for (int i = 0; i < 6; ++i) m[i] = num(args[i]); now = times(m, now); }
            else if (name == "Do" && args.size() == 1 && args[0].isName() && objects.isDictionary()) usage.draw(objects.getKey(args[0].getName()), now, depth);
            args.clear();
        }
        void handleEOF() override {}
    };

    void draw(OH x, Matrix const &m, int depth) {
        if (!x.isStream()) return;
        auto d = x.getDict();
        if (d.getKey("/Subtype").isNameAndEquals("/Image")) {
            auto &s = shown[x.getObjGen()];
            s.w = std::max(s.w, std::hypot(m[0], m[1])); s.h = std::max(s.h, std::hypot(m[2], m[3]));
        } else if (d.getKey("/Subtype").isNameAndEquals("/Form")) {
            auto r = d.getKey("/Resources");
            if (depth > 8) { exclude(x); return; }
            elsewhere(r);
            Reader reader(*this, r, times(matrix(d.getKey("/Matrix")), m), depth + 1);
            x.parseAsContents(&reader);
        }
    }
    /// Imágenes de un objeto que no se sabe a qué tamaño se dibuja.
    void exclude(OH x) {
        if (!x.isStream()) return;
        if (x.getDict().getKey("/Subtype").isNameAndEquals("/Image")) { unknown.insert(x.getObjGen()); return; }
        if (!seen.insert(x.getObjGen()).second) return;
        excludeAll(x.getDict().getKey("/Resources"));
    }
    void excludeAll(OH resources) {
        if (!resources.isDictionary()) return;
        auto objects = resources.getKey("/XObject");
        if (objects.isDictionary()) for (auto &k : objects.getKeys()) exclude(objects.getKey(k));
        elsewhere(resources);
    }
    /// Motivos, máscaras y letras dibujadas, que pueden contener imágenes.
    void elsewhere(OH resources) {
        if (!resources.isDictionary()) return;
        auto each = [&](char const *key, auto run) {
            auto d = resources.getKey(key);
            if (d.isDictionary()) for (auto &k : d.getKeys()) { auto x = d.getKey(k); if (x.isDictionary() || x.isStream()) run(x); }
        };
        each("/Pattern", [&](OH x) { exclude(x); });
        each("/ExtGState", [&](OH x) { if (x.isDictionary() && x.getKey("/SMask").isDictionary()) exclude(x.getKey("/SMask").getKey("/G")); });
        each("/Font", [&](OH x) {
            if (x.isDictionary() && x.getKey("/Subtype").isNameAndEquals("/Type3") && (!x.isIndirect() || seen.insert(x.getObjGen()).second)) excludeAll(x.getKey("/Resources"));
        });
    }

    explicit Usage(QPDF &pdf) {
        for (auto &helper : QPDFPageDocumentHelper(pdf).getAllPages()) {
            auto page = helper.getObjectHandle(), resources = helper.getAttribute("/Resources", false);
            double unit = page.getKey("/UserUnit").isNumber() ? num(page.getKey("/UserUnit")) : 1;
            elsewhere(resources);
            Reader reader(*this, resources, {unit, 0, 0, unit, 0, 0}, 0);
            helper.parseContents(&reader);
            auto annots = page.getKey("/Annots");
            if (annots.isArray()) for (auto &a : annots.getArrayAsVector()) {
                auto ap = a.isDictionary() ? a.getKey("/AP") : OH::newNull();
                if (ap.isDictionary()) for (auto &k : ap.getKeys()) {
                    auto x = ap.getKey(k);
                    exclude(x);
                    if (x.isDictionary()) for (auto &state : x.getKeys()) exclude(x.getKey(state));
                }
            }
        }
    }
};

/// Media de los puntos que caen en cada punto nuevo, canal a canal: no depende del espacio de color.
Bytes shrink(unsigned char const *in, int w, int h, int n, int tw, int th) {
    struct Span { int first; std::vector<float> weights; };
    auto spans = [](int from, int to) {
        std::vector<Span> all(to); double k = double(from) / to;
        for (int i = 0; i < to; ++i) {
            double a = i * k, b = std::min<double>(from, a + k);
            all[i].first = int(a);
            for (int p = int(a); p < from && p < b; ++p) all[i].weights.push_back(float((std::min<double>(b, p + 1) - std::max<double>(a, p)) / k));
        }
        return all;
    };
    auto columns = spans(w, tw), rows = spans(h, th);
    Bytes out(size_t(tw) * th * n); std::vector<float> sum(size_t(w) * n);
    for (int y = 0; y < th; ++y) {
        std::fill(sum.begin(), sum.end(), 0.f);
        for (size_t r = 0; r < rows[y].weights.size(); ++r) {
            auto line = in + (size_t(rows[y].first) + r) * w * n; float k = rows[y].weights[r];
            for (size_t i = 0; i < sum.size(); ++i) sum[i] += k * line[i];
        }
        auto to = out.data() + size_t(y) * tw * n;
        for (int x = 0; x < tw; ++x) for (int c = 0; c < n; ++c) {
            float v = 0; auto &s = columns[x];
            for (size_t p = 0; p < s.weights.size(); ++p) v += s.weights[p] * sum[(s.first + p) * n + c];
            to[size_t(x) * n + c] = (unsigned char)std::clamp(std::lround(v), 0l, 255l);
        }
    }
    return out;
}

std::string deflate(Bytes const &in) {
    uLongf size = compressBound(in.size()); std::string out(size, 0);
    if (compress2(reinterpret_cast<Bytef *>(out.data()), &size, in.data(), in.size(), 9) != Z_OK) throw std::runtime_error("zlib");
    out.resize(size); return out;
}

std::string jpeg(Bytes const &in, int w, int h, int n, int quality, bool adobe) {
    Pl_Buffer b("jpeg");
    auto config = Pl_DCT::make_compress_config([&](jpeg_compress_struct *c) {
        jpeg_set_quality(c, quality, TRUE);
        c->optimize_coding = TRUE;
        if (n == 4) c->write_Adobe_marker = adobe ? TRUE : FALSE;
    });
    Pl_DCT p("jpeg", &b, w, h, n, n == 1 ? JCS_GRAYSCALE : n == 3 ? JCS_RGB : JCS_CMYK, config.get());
    p.write(in.data(), in.size()); p.finish();
    return b.getString();
}

/// Canales por punto; 0 si no es un caso que se sepa tratar.
int channels(OH space) {
    if (space.isName()) { auto s = space.getName(); return s == "/DeviceGray" ? 1 : s == "/DeviceRGB" ? 3 : s == "/DeviceCMYK" ? 4 : 0; }
    if (!space.isArray() || space.getArrayNItems() < 2 || !space.getArrayItem(0).isName()) return 0;
    auto s = space.getArrayItem(0).getName(); auto x = space.getArrayItem(1);
    if (s == "/CalGray" || s == "/Separation") return 1;
    if (s == "/CalRGB") return 3;
    if (s == "/ICCBased") return x.isStream() && x.getDict().getKey("/N").isInteger() ? x.getDict().getKey("/N").getIntValueAsInt() : 0;
    if (s == "/DeviceN") return x.isArray() ? x.getArrayNItems() : 0;
    return 0; // Indexed y Lab: mezclar sus valores cambia los colores
}

/// Filtro del flujo si es uno solo; vacío si hay varios.
std::string filter(OH d) {
    auto f = d.getKey("/Filter");
    if (f.isArray() && f.getArrayNItems() == 1) f = f.getArrayItem(0);
    return f.isName() ? f.getName() : f.isNull() ? "/None" : "";
}

/// Baja la resolución de una imagen si sobra para el tamaño al que se ve, y solo si así ocupa bastante menos.
void reduce(OH image, Usage::Size shown, double dpi, int quality, bool isMask) {
    auto d = image.getDict(), space = d.getKey("/ColorSpace"), parms = d.getKey("/DecodeParms");
    auto f = filter(d);
    if (f != "/DCTDecode" && f != "/FlateDecode" && f != "/LZWDecode" && f != "/None") return;
    if (parms.isArray() && parms.getArrayNItems() == 1) parms = parms.getArrayItem(0);
    if (parms.isDictionary() && parms.hasKey("/ColorTransform")) return;
    if (!d.getKey("/BitsPerComponent").isInteger() || d.getKey("/BitsPerComponent").getIntValueAsInt() != 8 || d.getKey("/Mask").isArray() || d.hasKey("/Matte") ||
        (d.getKey("/SMask").isStream() && d.getKey("/SMask").getDict().hasKey("/Matte"))) return;
    int w = d.getKey("/Width").isInteger() ? d.getKey("/Width").getIntValueAsInt() : 0, h = d.getKey("/Height").isInteger() ? d.getKey("/Height").getIntValueAsInt() : 0;
    int n = channels(space);
    if (w < 16 || h < 16 || n < 1 || n > 4 || size_t(w) * h > 200'000'000) return;
    double k = std::min(1.0, std::max(shown.w / 72 * dpi / w, shown.h / 72 * dpi / h));
    // Por poca diferencia no compensa perder nitidez.
    if (k > 0.8) k = 1;
    if (k == 1 && isMask) return;
    int tw = std::max(1, int(std::lround(w * k))), th = std::max(1, int(std::lround(h * k)));
    auto old = image.getRawStreamData(); bool wasJpeg = f == "/DCTDecode";
    auto pixels = image.getStreamData(qpdf_dl_all);
    if (pixels->getSize() < size_t(w) * h * n || pixels->getSize() > size_t(w) * h * n + 2) return;
    auto in = pixels->getBuffer();
    Bytes small = k < 1 ? shrink(in, w, h, n, tw, th) : Bytes(in, in + size_t(w) * h * n);
    std::string best, kind = "/DCTDecode";
    if (n != 2 && !isMask) {
        std::string head(reinterpret_cast<char *>(old->getBuffer()), std::min<size_t>(old->getSize(), 65536));
        best = jpeg(small, tw, th, n, quality, wasJpeg && head.find("Adobe") != std::string::npos);
    }
    if (!wasJpeg) {
        // Un gráfico queda más limpio sin JPEG, y a menudo ocupa parecido.
        auto plain = deflate(small);
        if (best.empty() || plain.size() < best.size() * 3 / 2) { best = plain; kind = "/FlateDecode"; }
    }
    double limit = k < 1 ? 0.9 : wasJpeg ? 0.7 : 0.5;
    if (best.empty() || best.size() > old->getSize() * limit) return;
    image.replaceStreamData(best, OH::newName(kind), OH::newNull());
    d.replaceKey("/Width", OH::newInteger(tw)); d.replaceKey("/Height", OH::newInteger(th));
    d.removeKey("/Alternates");
}

/// Quita datos que los programas de diseño guardan para sí. Los del documento (título, autor…) se quedan.
void clean(OH o, int depth = 0) {
    if (o.isStream()) o = o.getDict();
    if (o.isArray() && depth < 8) { for (auto &x : o.getArrayAsVector()) if (!x.isIndirect()) clean(x, depth + 1); return; }
    if (!o.isDictionary()) return;
    o.removeKey("/PieceInfo");
    if (o.getKey("/Type").isNameAndEquals("/Page")) o.removeKey("/Thumb");
    if (!o.getKey("/Type").isNameAndEquals("/Catalog")) o.removeKey("/Metadata");
    if (depth < 8) for (auto &k : o.getKeys()) { auto x = o.getKey(k); if (!x.isIndirect()) clean(x, depth + 1); }
}
} // namespace

int cq_finish(const uint8_t *p, size_t n, const char *password, int reduceSize, double dpi, int quality, int protection, const char *newPassword, const char *ownerPassword,
              uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) {
        if (!reduceSize) return;
        for (auto &o : pdf.getAllObjects()) clean(o);
        if (dpi <= 0) return;
        Usage usage(pdf);
        std::map<QPDFObjGen, Usage::Size> masks;
        for (auto &[id, size] : usage.shown) {
            auto mask = pdf.getObject(id).getDict().getKey("/SMask");
            if (mask.isStream()) {
                auto &s = masks[mask.getObjGen()]; s.w = std::max(s.w, size.w); s.h = std::max(s.h, size.h);
                if (usage.unknown.count(id)) usage.unknown.insert(mask.getObjGen());
            }
        }
        auto run = [&](std::map<QPDFObjGen, Usage::Size> const &all, bool isMask) {
            for (auto &[id, size] : all) if (!usage.unknown.count(id) && (isMask ? !usage.shown.count(id) : !masks.count(id))) {
                // Una imagen dañada o rara se queda como está.
                try { reduce(pdf.getObject(id), size, dpi, quality, isMask); } catch (std::exception &) {}
            }
        };
        run(usage.shown, false);
        run(masks, true);
    }, out, on, err, en, [&](QPDFWriter &w) {
        if (reduceSize) { w.setObjectStreamMode(qpdf_o_generate); w.setCompressStreams(true); }
        if (protection == cq_unprotect) w.setPreserveEncryption(false);
        // AES de 256 bits, con todos los permisos para quien sepa la contraseña.
        if (protection == cq_protect) w.setR6EncryptionParameters(newPassword, ownerPassword, true, true, true, true, true, true, qpdf_r3p_full, true);
    });
}

int cq_flatten(const uint8_t *p, size_t n, const char *password, uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [](QPDF &pdf) {
        QPDFAcroFormDocumentHelper(pdf).generateAppearancesIfNeeded();
        QPDFPageDocumentHelper(pdf).flattenAnnotations(an_print);
    }, out, on, err, en, [](QPDFWriter &w) { w.setPreserveEncryption(false); });
}
