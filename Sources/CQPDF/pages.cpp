#include "rewrite.hpp"
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <map>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFAcroFormDocumentHelper.hh>
#include <qpdf/QPDFOutlineDocumentHelper.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFPageLabelDocumentHelper.hh>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <set>
#include <stdexcept>
#include <vector>
using Ids = std::set<QPDFObjGen>;

namespace {
bool in(Ids const &ids, OH o) { return o.isIndirect() && ids.count(o.getObjGen()) > 0; }

/// Quita los marcadores que llevan a páginas borradas. Devuelve cuántos quedan en este nivel; `changed`, si falta alguno en él o más abajo.
size_t pruneOutlines(std::vector<QPDFOutlineObjectHelper> items, OH parent, Ids const &gone, bool &changed) {
    std::vector<OH> kept;
    long long total = 0;
    bool below = false;
    for (auto &item : items) {
        auto o = item.getObjectHandle();
        bool dead = in(gone, item.getDestPage());
        size_t kids = pruneOutlines(item.getKids(), o, gone, below);
        if (dead && kids == 0) continue;
        if (dead) { o.removeKey("/Dest"); o.removeKey("/A"); }
        if (o.getKey("/Count").isInteger()) total += std::max(0LL, o.getKey("/Count").getIntValue());
        kept.push_back(o);
    }
    if (kept.size() == items.size() && !below) return kept.size();
    changed = true;
    if (kept.empty()) { for (auto k : {"/First", "/Last", "/Count"}) parent.removeKey(k); return 0; }
    for (size_t i = 0; i < kept.size(); ++i) {
        if (i) kept[i].replaceKey("/Prev", kept[i - 1]); else kept[i].removeKey("/Prev");
        if (i + 1 < kept.size()) kept[i].replaceKey("/Next", kept[i + 1]); else kept[i].removeKey("/Next");
    }
    parent.replaceKey("/First", kept.front());
    parent.replaceKey("/Last", kept.back());
    // Cuántos se ven al abrirlo, también los de más abajo.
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

/// Borra los textos de accesibilidad que describen algo de una página borrada.
class Structure {
    struct Pages { bool gone = false, kept = false; };
    Ids const &gone, &annotations;
    std::map<QPDFObjGen, Pages> known;

public:
    Structure(Ids const &gone, Ids const &annotations) : gone(gone), annotations(annotations) {}

    /// Un elemento puede no decir su página: la dicen sus hijos. Su texto sustituye al de todos ellos.
    Pages clean(OH o, int depth = 0) {
        Pages found;
        if (!o.isDictionary() || depth > 200) return found;
        if (o.isIndirect()) {
            auto [at, isNew] = known.insert({o.getObjGen(), found});
            if (!isNew) return at->second;
        }
        auto page = o.getKey("/Pg");
        if (in(gone, page) || in(annotations, o.getKey("/Obj"))) found.gone = true;
        else if (page.isDictionary()) found.kept = true;
        auto visit = [&](OH kid) { auto one = clean(kid, depth + 1); found.gone |= one.gone; found.kept |= one.kept; };
        auto k = o.getKey("/K");
        if (k.isDictionary()) visit(k);
        if (k.isArray()) for (auto &x : k.getArrayAsVector()) visit(x);
        if (found.gone) for (auto key : {"/ActualText", "/Alt", "/E"}) o.removeKey(key);
        // El título de un apartado que sigue en otras páginas se conserva, salvo que sea de la borrada.
        if (found.gone && (!found.kept || in(gone, page))) o.removeKey("/T");
        if (o.isIndirect()) known[o.getObjGen()] = found;
        return found;
    }
};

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

    // Dos páginas pueden compartir anotaciones: las que usa una que se queda no se tocan.
    for (int i : keep) {
        auto list = pages[size_t(i)].getObjectHandle().getKey("/Annots");
        if (list.isArray()) for (auto &a : list.getArrayAsVector()) if (a.isIndirect()) annotations.erase(a.getObjGen());
    }

    QPDFOutlineDocumentHelper outlines(pdf);
    bool changed = false;
    if (outlines.hasOutlines()) pruneOutlines(outlines.getTopLevelOutlines(), root.getKey("/Outlines"), gone, changed);
    auto open = root.getKey("/OpenAction");
    auto target = open.isDictionary() ? open.getKey("/D") : open;
    if (target.isArray() && target.getArrayNItems() > 0 && in(gone, target.getArrayItem(0))) root.removeKey("/OpenAction");
    auto form = root.getKey("/AcroForm");
    if (form.isDictionary() && form.getKey("/Fields").isArray())
        form.replaceKey("/Fields", pruneFields(form.getKey("/Fields"), annotations));
    if (root.hasKey("/StructTreeRoot")) {
        Structure structure(gone, annotations);
        structure.clean(root.getKey("/StructTreeRoot"));
        // También los que no cuelgan del árbol. Solo elementos: otros diccionarios usan esas claves para otra cosa.
        for (auto &o : pdf.getAllObjects()) if (o.isDictionary() && (o.getKey("/Type").isNameAndEquals("/StructElem") || (o.hasKey("/S") && o.hasKey("/P") && o.hasKey("/K")) || in(gone, o.getKey("/Pg")))) structure.clean(o);
    }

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

/// Cambia un destino con nombre por la página a la que lleva: los nombres son del documento y no viajan con las páginas.
void resolveDestination(OH holder, QPDFOutlineDocumentHelper &names) {
    if (!holder.isDictionary()) return;
    auto fix = [&](OH o, char const *key) {
        auto d = o.getKey(key);
        if (!d.isName() && !d.isString()) return;
        auto found = names.resolveNamedDest(d);
        if (found.isDictionary()) found = found.getKey("/D");
        if (found.isArray()) o.replaceKey(key, found.shallowCopy()); else o.removeKey(key);
    };
    fix(holder, "/Dest");
    auto action = holder.getKey("/A");
    if (action.isDictionary() && action.getKey("/S").isNameAndEquals("/GoTo")) fix(action, "/D");
}

void prepareOutlines(std::vector<QPDFOutlineObjectHelper> items, QPDFOutlineDocumentHelper &names) {
    for (auto &item : items) {
        auto o = item.getObjectHandle();
        o.removeKey("/SE"); // arrastraría la estructura de accesibilidad del otro documento
        resolveDestination(o, names);
        prepareOutlines(item.getKids(), names);
    }
}

/// Pone los marcadores del otro documento detrás de los que ya hay.
void appendOutlines(QPDF &pdf, QPDF &other, QPDFOutlineDocumentHelper &names) {
    if (!names.hasOutlines()) return;
    prepareOutlines(names.getTopLevelOutlines(), names);
    auto source = other.getRoot().getKey("/Outlines");
    if (!source.isIndirect()) source = other.makeIndirectObject(source);
    auto added = pdf.copyForeignObject(source), root = pdf.getRoot(), mine = root.getKey("/Outlines");
    if (!mine.isDictionary() || !mine.getKey("/Last").isDictionary()) { root.replaceKey("/Outlines", added); return; }
    if (!mine.isIndirect()) { mine = pdf.makeIndirectObject(mine); root.replaceKey("/Outlines", mine); }
    auto first = added.getKey("/First"), last = mine.getKey("/Last");
    std::set<QPDFObjGen> seen;
    for (auto o = first; o.isDictionary() && seen.insert(o.getObjGen()).second; o = o.getKey("/Next")) o.replaceKey("/Parent", mine);
    last.replaceKey("/Next", first);
    first.replaceKey("/Prev", last);
    mine.replaceKey("/Last", added.getKey("/Last"));
    auto count = [](OH o) { return o.getKey("/Count").isInteger() ? std::max(0LL, o.getKey("/Count").getIntValue()) : 0LL; };
    mine.replaceKey("/Count", OH::newInteger(count(mine) + count(added)));
}

/// Conserva qué capas del otro documento estaban ocultas: sin esto se verían.
void appendLayers(QPDF &pdf, QPDF &other) {
    auto source = other.getRoot().getKey("/OCProperties");
    if (!source.isDictionary() || !source.getKey("/OCGs").isArray()) return;
    auto root = pdf.getRoot();
    if (!root.getKey("/OCProperties").isDictionary()) {
        auto properties = OH::newDictionary(); properties.replaceKey("/D", OH::newDictionary());
        root.replaceKey("/OCProperties", properties);
    }
    auto mine = root.getKey("/OCProperties");
    if (!mine.getKey("/D").isDictionary()) mine.replaceKey("/D", OH::newDictionary());
    auto state = mine.getKey("/D"), theirs = source.getKey("/D");
    auto list = [](OH in, char const *key) {
        if (!in.getKey(key).isArray()) in.replaceKey(key, OH::newArray());
        return in.getKey(key);
    };
    auto ids = [&](char const *key) {
        Ids out;
        auto a = theirs.isDictionary() ? theirs.getKey(key) : OH::newNull();
        if (a.isArray()) for (auto &x : a.getArrayAsVector()) out.insert(x.getObjGen());
        return out;
    };
    auto on = ids("/ON"), off = ids("/OFF");
    bool hidden = theirs.isDictionary() && theirs.getKey("/BaseState").isNameAndEquals("/OFF");
    for (auto &layer : source.getKey("/OCGs").getArrayAsVector()) {
        if (!layer.isIndirect() || !layer.isDictionary()) continue;
        auto copy = pdf.copyForeignObject(layer);
        list(mine, "/OCGs").appendItem(copy);
        bool isOff = off.count(layer.getObjGen()) > 0 || (hidden && on.count(layer.getObjGen()) == 0);
        list(state, isOff ? "/OFF" : "/ON").appendItem(copy);
    }
}

/// Añade al final todas las páginas de otro documento, con sus enlaces, formularios, marcadores y capas.
void appendPages(QPDF &pdf, QPDF &other) {
    QPDFPageDocumentHelper helper(pdf), source(other);
    other.pushInheritedAttributesToPage();
    auto pages = source.getAllPages();
    if (pages.empty()) throw std::runtime_error("el otro documento no tiene páginas");
    auto first = (long long)helper.getAllPages().size();

    QPDFOutlineDocumentHelper names(other);
    for (auto &page : pages) {
        auto o = page.getObjectHandle();
        // Estos números señalan la estructura de accesibilidad de su documento; aquí señalarían otra cosa.
        o.removeKey("/StructParents");
        auto annotations = o.getKey("/Annots");
        if (annotations.isArray()) for (auto &a : annotations.getArrayAsVector()) {
            if (!a.isDictionary()) continue;
            a.removeKey("/StructParent");
            resolveDestination(a, names);
        }
    }

    QPDFPageLabelDocumentHelper labels(pdf), otherLabels(other);
    std::vector<OH> list;
    bool labelled = labels.hasPageLabels() || otherLabels.hasPageLabels();
    if (labelled) {
        // qpdf falla si se le piden las etiquetas de un documento que no tiene: sus páginas se numeran desde el 1.
        auto collect = [&](QPDFPageLabelDocumentHelper &from, long long count, long long start) {
            if (from.hasPageLabels()) { from.getLabelsForPageRange(0, count - 1, start, list); return; }
            list.push_back(OH::newInteger(start));
            list.push_back(OH::parse("<</S/D/St 1>>"));
        };
        collect(labels, first, 0);
        collect(otherLabels, (long long)pages.size(), first);
    }

    QPDFAcroFormDocumentHelper forms(pdf), otherForms(other);
    std::vector<OH> added;
    for (auto &page : pages) {
        helper.addPage(page, false);
        added.push_back(pdf.getAllPages().back());
    }
    // Con todas las páginas ya copiadas, y cambiando el nombre de los campos que se repitan.
    if (otherForms.hasAcroForm())
        for (size_t i = 0; i < pages.size(); ++i) forms.fixCopiedAnnotations(added[i], pages[i].getObjectHandle(), otherForms);
    appendOutlines(pdf, other, names);
    appendLayers(pdf, other);
    if (labelled) {
        auto tree = OH::newDictionary(); tree.replaceKey("/Nums", OH::newArray(list));
        pdf.getRoot().replaceKey("/PageLabels", tree);
    }
}

} // namespace

int cq_keep_pages(const uint8_t *p, size_t n, const char *password, const int *list, size_t count,
                  uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { keepPages(pdf, std::vector<int>(list, list + count)); }, out, on, err, en);
}

int cq_rotate_pages(const uint8_t *p, size_t n, const char *password, const int *list, size_t count, int degrees,
                    uint8_t **out, size_t *on, char *err, size_t en) {
    return rewrite(p, n, password, [&](QPDF &pdf) { for (size_t i = 0; i < count; ++i) rotatePage(pdf, list[i], degrees); }, out, on, err, en);
}

int cq_append_pages(const uint8_t *p, size_t n, const char *password, const uint8_t *q, size_t m, const char *otherPassword,
                    uint8_t **out, size_t *on, char *err, size_t en) {
    QPDF other; // sus datos se leen al escribir el resultado: tiene que seguir abierto
    other.setSuppressWarnings(true);
    return rewrite(p, n, password, [&](QPDF &pdf) {
        other.processMemoryFile("other", reinterpret_cast<const char *>(q), m, otherPassword);
        appendPages(pdf, other);
    }, out, on, err, en, [&](QPDFWriter &w) { w.setMinimumPDFVersion(other.getVersionAsPDFVersion()); });
}
