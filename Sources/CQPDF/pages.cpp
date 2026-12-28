#include "cqpdf.h"
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <qpdf/Buffer.hh>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFOutlineDocumentHelper.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFPageLabelDocumentHelper.hh>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <qpdf/QPDFWriter.hh>
#include <set>
#include <stdexcept>
#include <vector>
using OH = QPDFObjectHandle;
using Ids = std::set<QPDFObjGen>;

namespace {
bool in(Ids const &ids, OH o) { return o.isIndirect() && ids.count(o.getObjGen()) > 0; }

/// Quita los marcadores que llevan a páginas borradas. Devuelve cuántos quedan en este nivel.
size_t pruneOutlines(std::vector<QPDFOutlineObjectHelper> items, OH parent, Ids const &gone) {
    std::vector<OH> kept;
    long long total = 0;
    for (auto &item : items) {
        auto o = item.getObjectHandle();
        bool dead = in(gone, item.getDestPage());
        size_t kids = pruneOutlines(item.getKids(), o, gone);
        if (dead && kids == 0) continue;
        if (dead) { o.removeKey("/Dest"); o.removeKey("/A"); }
        if (o.getKey("/Count").isInteger()) total += std::max(0LL, o.getKey("/Count").getIntValue());
        kept.push_back(o);
    }
    if (kept.size() == items.size()) return kept.size();
    if (kept.empty()) { for (auto k : {"/First", "/Last", "/Count"}) parent.removeKey(k); return 0; }
    for (size_t i = 0; i < kept.size(); ++i) {
        if (i) kept[i].replaceKey("/Prev", kept[i - 1]); else kept[i].removeKey("/Prev");
        if (i + 1 < kept.size()) kept[i].replaceKey("/Next", kept[i + 1]); else kept[i].removeKey("/Next");
    }
    parent.replaceKey("/First", kept.front());
    parent.replaceKey("/Last", kept.back());
    total += (long long)kept.size();
    bool closed = parent.getKey("/Count").isInteger() && parent.getKey("/Count").getIntValue() < 0;
    parent.replaceKey("/Count", OH::newInteger(closed ? -total : total));
    return kept.size();
}

/// Quita de un formulario los campos que estaban en páginas borradas.
OH pruneFields(OH fields, Ids const &widgets, int depth = 0) {
    auto out = OH::newArray();
    for (auto &f : fields.getArrayAsVector()) {
        if (in(widgets, f)) continue;
        if (f.isDictionary() && f.getKey("/Kids").isArray() && depth < 50) {
            auto kids = pruneFields(f.getKey("/Kids"), widgets, depth + 1);
            if (kids.getArrayNItems() == 0) continue;
            f.replaceKey("/Kids", kids);
        }
        out.appendItem(f);
    }
    return out;
}

/// Borra los textos alternativos de los elementos de accesibilidad de páginas borradas.
void cleanStructure(OH o, Ids const &gone, int depth = 0) {
    if (!o.isDictionary() || depth > 50) return;
    if (in(gone, o.getKey("/Pg")))
        for (auto k : {"/ActualText", "/Alt", "/E", "/T"}) o.removeKey(k);
    // Los hijos indirectos se visitan por su cuenta.
    auto k = o.getKey("/K");
    if (k.isDictionary() && !k.isIndirect()) cleanStructure(k, gone, depth + 1);
    if (k.isArray()) for (auto &x : k.getArrayAsVector()) if (!x.isIndirect()) cleanStructure(x, gone, depth + 1);
}

/// Diccionarios de recursos que una página puede compartir con otras.
Ids sharedResources(QPDFPageObjectHelper &page) {
    Ids ids;
    auto r = page.getAttribute("/Resources", false);
    if (r.isIndirect()) ids.insert(r.getObjGen());
    if (r.isDictionary()) for (auto &k : r.getKeys()) if (r.getKey(k).isIndirect()) ids.insert(r.getKey(k).getObjGen());
    return ids;
}

/// Pone las páginas en el orden indicado. Son los mismos objetos: marcadores y enlaces siguen llevando a ellas.
void reorder(QPDF &pdf, std::vector<OH> const &order) {
    // El árbol de páginas pasa a tener un solo nivel, así que cada una se lleva lo que heredaba.
    pdf.pushInheritedAttributesToPage();
    auto top = pdf.getRoot().getKey("/Pages");
    auto kids = OH::newArray();
    for (auto page : order) { page.replaceKey("/Parent", top); kids.appendItem(page); }
    top.replaceKey("/Kids", kids);
    top.replaceKey("/Count", OH::newInteger((long long)order.size()));
    pdf.updateAllPagesCache();
}

void keepPages(QPDF &pdf, std::vector<int> const &wanted) {
    QPDFPageDocumentHelper helper(pdf);
    auto pages = helper.getAllPages();
    std::set<int> keep(wanted.begin(), wanted.end());
    if (keep.empty() || *keep.begin() < 0 || size_t(*keep.rbegin()) >= pages.size() || keep.size() != wanted.size())
        throw std::runtime_error("lista de páginas no válida");
    bool sorted = std::is_sorted(wanted.begin(), wanted.end());
    if (sorted && keep.size() == pages.size()) return;

    auto root = pdf.getRoot();
    QPDFPageLabelDocumentHelper labels(pdf);
    if (labels.hasPageLabels()) {
        std::vector<OH> list; long long position = 0;
        for (int i : wanted) labels.getLabelsForPageRange(i, i, position++, list);
        auto tree = OH::newDictionary(); tree.replaceKey("/Nums", OH::newArray(list));
        root.replaceKey("/PageLabels", tree);
    }

    Ids gone, annotations, resources;
    for (size_t i = 0; i < pages.size(); ++i) {
        if (keep.count(int(i))) continue;
        auto o = pages[i].getObjectHandle();
        gone.insert(o.getObjGen());
        resources.merge(sharedResources(pages[i]));
        auto list = o.getKey("/Annots");
        if (list.isArray()) for (auto &a : list.getArrayAsVector()) if (a.isIndirect()) annotations.insert(a.getObjGen());
    }

    QPDFOutlineDocumentHelper outlines(pdf);
    if (outlines.hasOutlines()) pruneOutlines(outlines.getTopLevelOutlines(), root.getKey("/Outlines"), gone);
    auto open = root.getKey("/OpenAction");
    auto target = open.isDictionary() ? open.getKey("/D") : open;
    if (target.isArray() && target.getArrayNItems() > 0 && in(gone, target.getArrayItem(0))) root.removeKey("/OpenAction");
    auto form = root.getKey("/AcroForm");
    if (form.isDictionary() && form.getKey("/Fields").isArray())
        form.replaceKey("/Fields", pruneFields(form.getKey("/Fields"), annotations));
    if (root.hasKey("/StructTreeRoot")) for (auto &o : pdf.getAllObjects()) cleanStructure(o, gone);

    for (size_t i = 0; i < pages.size(); ++i) if (!keep.count(int(i))) helper.removePage(pages[i]);
    // Si comparten recursos, las imágenes de las páginas borradas seguirían en el archivo.
    for (int i : keep) {
        auto ids = sharedResources(pages[i]);
        if (std::any_of(ids.begin(), ids.end(), [&](auto &id) { return resources.count(id) > 0; }))
            pages[i].removeUnreferencedResources();
    }
    // Cualquier referencia que quede (enlaces, etiquetas) apunta a nada.
    for (auto &id : gone) pdf.replaceObject(id, OH::newNull());
    for (auto &id : annotations) pdf.replaceObject(id, OH::newNull());
    if (sorted) return;
    std::vector<OH> order;
    for (int i : wanted) order.push_back(pages[size_t(i)].getObjectHandle());
    reorder(pdf, order);
}

/// Gira la página sumando a su giro actual, que puede ser heredado. No toca su contenido.
void rotatePage(QPDF &pdf, int index, int degrees) {
    auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
    if (index < 0 || size_t(index) >= pages.size() || degrees % 90 != 0) throw std::runtime_error("giro no válido");
    auto page = pages[size_t(index)].getObjectHandle();
    auto current = pages[size_t(index)].getAttribute("/Rotate", false);
    long long angle = current.isInteger() ? current.getIntValue() : 0;
    page.replaceKey("/Rotate", OH::newInteger((((angle / 90 * 90 + degrees) % 360) + 360) % 360));
    page.removeKey("/Thumb"); // la miniatura incrustada seguiría sin girar
}

/// Abre el PDF, le aplica un cambio y devuelve el resultado con la protección original.
int rewrite(const uint8_t *p, size_t n, const char *password, std::function<void(QPDF &)> const &change,
            uint8_t **out, size_t *on, char *err, size_t en) {
    try {
        QPDF pdf;
        pdf.setSuppressWarnings(true);
        pdf.processMemoryFile("in", reinterpret_cast<const char *>(p), n, password);
        change(pdf);
        QPDFWriter w(pdf); w.setOutputMemory(); w.write();
        auto b = w.getBufferSharedPointer();
        *out = static_cast<uint8_t *>(malloc(b->getSize()));
        if (!*out) throw std::bad_alloc();
        *on = b->getSize(); memcpy(*out, b->getBuffer(), *on);
        return 0;
    } catch (std::exception &e) {
        if (en) { strncpy(err, e.what(), en - 1); err[en - 1] = 0; }
        return 1;
    }
}
} // namespace

int cq_keep_pages(const uint8_t *p, size_t n, const char *password, const int *list, size_t count,
                  uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { keepPages(pdf, std::vector<int>(list, list + count)); }, out, on, err, en);
}

int cq_rotate_page(const uint8_t *p, size_t n, const char *password, int page, int degrees,
                   uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { rotatePage(pdf, page, degrees); }, out, on, err, en);
}
