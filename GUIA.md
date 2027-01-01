# Guía para crear PDF Simple

## 1. Cómo se usa la app

1. **Inicio.** Una ventana vacía invita a arrastrar un PDF o a pulsar "Abrir PDF".
2. **Edición.** Miniaturas a la izquierda, página en el centro y barra de herramientas arriba.
3. **Guardar copia.** El usuario elige una carpeta y la app guarda allí el PDF editado.

| Acción | Cómo |
|---|---|
| Abrir | Cmd+O o arrastrar |
| Crear un PDF con fotos | Cmd+N, el botón de la pantalla vacía o arrastrar las fotos a ella |
| Leer | ⌃⌘L o el botón del libro; ← y → pasan la hoja y ⌃⌘D enseña dos páginas |
| Borrar página | Seleccionar la miniatura y pulsar Supr o "Borrar página" |
| Reordenar páginas | Arrastrar la miniatura, o ⌥⌘↑ y ⌥⌘↓ |
| Girar página | ⌘L y ⌘R, el botón de la barra o el menú de la miniatura |
| Añadir texto | ⌃⌘T o el botón de la barra; después, clic donde se quiera escribir |
| Añadir imagen | ⌃⌘I, el botón de la barra o arrastrar un PNG o JPEG a la ventana |
| Mover texto | Arrastrar la línea, o seleccionarla y usar las flechas (Mayús: 10 puntos) |
| Cambiar el formato | Seleccionar la línea y usar la barra: fuente, tamaño, color, ⌘B y ⌘I |
| Seleccionar texto o imagen | Clic |
| Editar texto | Doble clic; Intro confirma y Esc cancela |
| Censurar texto o una zona | Menú Anotar (⌃⌘R y ⌃⌘Z) y arrastrar; Esc para terminar |
| Borrar texto o imagen | Seleccionar y pulsar Supr |
| Mover o redimensionar imagen | Arrastrar la imagen o sus esquinas; Mayús permite deformarla y Esc cancela |
| Reemplazar imagen | Botón "Reemplazar" |
| Deshacer / rehacer | Cmd+Z / Mayús+Cmd+Z |
| Recorrer textos e imágenes | Tab y Mayús+Tab; las flechas mueven la imagen seleccionada (con Mayús, 10 puntos) |
| Guardar copia | Cmd+S |

Supr actúa sobre el panel que tiene el foco: la miniatura o el elemento seleccionado, nunca ambos.

## 2. Decisión principal: el motor PDF

Apple incluye PDFKit, que muestra PDF, borra páginas y añade anotaciones, pero **no edita el texto ni las imágenes que ya hay en una página**. Por eso se combinan dos bibliotecas: PDFium, el motor PDF de Chrome, muestra las páginas y localiza cada elemento; qpdf hace los cambios.

- Binarios de PDFium: https://github.com/bblanchon/pdfium-binaries
- Versión fijada: `chromium/8230`, archivo `pdfium-mac-univ.tgz` (Apple Silicon e Intel, macOS 13 o posterior)
- SHA-256: `e22a14f8bc8e4f735d1884f003d080da5bb61a1af7d23b6a899f9951a6a8dec0`

- qpdf: https://github.com/qpdf/qpdf (licencia Apache 2.0, probado con la versión 12.4.4)

La app debe incluir las licencias de ambas bibliotecas.

## 3. Límites que conviene conocer

- **El texto de un PDF no tiene párrafos.** Son fragmentos con posición fija. La app los agrupa por líneas, y al alargar una línea el resto no se recoloca. Si el PDF recorta el texto con un marco, lo que sobresale no se ve.
- **Las fuentes suelen venir recortadas**: solo traen las letras usadas en el documento. Al escribir una letra nueva puede hacer falta otra fuente (apartado 5).
- **Un PDF escaneado es una imagen.** Su texto no se puede editar sin OCR, que queda fuera de esta versión.
- **Editar un PDF firmado invalida la firma.** La app debe avisarlo.
- **No es una herramienta de censura certificada.** Quita lo que toca la zona en esa página (fase 20), pero la misma información puede estar en otras páginas, los marcadores, el título, los archivos adjuntos u otras partes del archivo.

## 4. Arquitectura

```
Vistas SwiftUI / AppKit  →  EditorModel (@MainActor)  →  PDFEngine (@PDFActor)  →  PDFium (ver) y qpdf (editar)
```

- **`PDFEngine`** abre, renderiza, enumera elementos, edita y guarda. Es la única capa que conoce PDFium y qpdf.
- **`EditorModel`** guarda la página actual, la selección, el zoom y si hay cambios pendientes.
- **La vista de página** es una `NSView` que dibuja la imagen renderizada y, encima, la selección, los tiradores y el campo de texto.

API orientativa del motor:

```swift
@globalActor actor PDFActor { static let shared = PDFActor() }

struct PageElement: Identifiable, Sendable {
    enum Kind: Sendable { case text(String), image }
    let id: UUID
    let kind: Kind
    let bounds: CGRect      // en puntos de la página
    let isEditable: Bool
}

@PDFActor final class PDFEngine {
    init(data: Data, password: String?) throws
    var pageCount: Int { get }
    func render(page: Int, scale: CGFloat) throws -> CGImage
    func elements(page: Int) throws -> [PageElement]
    func deletePage(_ page: Int) throws
    func setText(_ text: String, element: UUID, page: Int) throws
    func deleteElement(_ id: UUID, page: Int) throws
    func setImageFrame(_ rect: CGRect, element: UUID, page: Int) throws
    func replaceImage(with image: CGImage, element: UUID, page: Int) throws
    func undo() throws
    func redo() throws
    func serialized() throws -> Data
}
```

## 5. Cómo se resuelve cada operación

PDFium muestra la página y localiza los elementos. **qpdf hace todos los cambios**, modificando solo la instrucción afectada. No uses `FPDFPage_GenerateContent`: estropea páginas reales (ver fase 0).

El documento abierto es un `Data`. Cada edición produce un `Data` nuevo, que PDFium vuelve a abrir para mostrarlo.

**Abrir.** `FPDF_LoadMemDocument64`. El buffer debe seguir vivo mientras el documento esté abierto. Si falta la contraseña, `FPDF_GetLastError` devuelve `FPDF_ERR_PASSWORD`.

**Relacionar lo que se ve con la instrucción.** El texto número N de PDFium es la instrucción de texto no vacía número N del contenido (`Tj`, `TJ`, `'` o `"`). Con las imágenes ocurre igual (`Do` o imagen incrustada). Antes de editar, comprueba que ambos cuentan lo mismo; si no, marca la página como no editable.

**Borrar texto o imagen.** Se elimina la instrucción. Si el texto siguiente dependía de la posición del borrado, se inserta un desplazamiento equivalente. Se quita también el texto oculto (`ActualText`, `Alt`, `E`) de las marcas que lo rodean, y la imagen de los recursos si ya no se usa.

**Editar texto.** El usuario edita la línea completa, pero solo se reescriben los fragmentos que cambian; los siguientes se desplazan. Así, una palabra en negrita dentro de la línea no pierde su estilo. La fuente se elige en este orden:
1. La original, si ya se usa en el documento con todas esas letras. Una fuente recortada puede declarar letras que no trae.
2. La misma fuente instalada en el Mac, si su licencia permite incrustarla.
3. Liberation Sans, Serif o Mono, incluidas en la app: miden lo mismo que Arial, Times New Roman y Courier New.

En los casos 2 y 3 solo cambian de fuente las palabras con letras nuevas, y la app lo avisa. Se incrustan solo las letras necesarias, como Type0 con `ToUnicode`, para que se puedan copiar. Si ninguna fuente tiene la letra (por ejemplo, un emoji), el cambio se rechaza.

Algunos PDF dibujan el mismo texto dos veces en el mismo sitio. Se muestra como una sola línea y se cambian todas las copias; si no, el texto antiguo seguiría debajo.

**Mover o redimensionar imagen.** Muchos PDF recortan la imagen con un marco. Si solo se mueve la imagen, desaparece al salir de él. Por eso se cierran los niveles `q` que tienen recorte, se aplica la transformación, se repiten sus instrucciones de estado, se dibuja la imagen y se restaura el estado. Así el marco se mueve con ella y lo demás no cambia. No se admite el recorte hecho con texto.

**Reemplazar imagen.** Se crea un recurso nuevo y se cambia solo esa instrucción, así que las demás páginas que usan la imagen no cambian. La nueva se centra en el hueco sin deformarse y no hereda el marco ni las transparencias de la anterior. Los JPEG RGB o grises se incrustan sin recomprimir, con su perfil de color y su orientación, pero sin datos como el lugar de la foto. Los PNG se guardan con su transparencia aparte (`SMask`), en 8 bits y con un máximo de 25 millones de píxeles.

**Añadir texto e imágenes.** `Content::append` cierra lo que la página dejó abierto (`q`, `BT`, marcas) y dibuja lo nuevo al final, con el estado gráfico inicial. Solo envuelve el contenido anterior en `q … Q` si hace falta, para que los niveles no se acumulen. Lo añadido es un texto o una imagen normal: se puede seleccionar, editar y borrar como los demás. El texto es de una sola línea, siempre con una fuente incrustada (Arial, Times New Roman o Courier New, o su equivalente Liberation).

**Mover texto y cambiar tamaño o color.** Se hace en el sitio, sin tocar la matriz del texto: un hueco (`TJ`) lo desplaza a lo largo de la línea, la elevación (`Ts`) en perpendicular, y después se restaura todo. Así los textos siguientes no se mueven. El tamaño crece desde el principio de la línea.

**Cambiar fuente, negrita o cursiva.** Hay que reescribir la línea entera con otra fuente incrustada: la misma familia si está instalada o, si no, la Liberation más parecida. Las viñetas y símbolos que la fuente nueva no tiene conservan la suya. PDFium devuelve sin texto lo que no sabe leer: ese fragmento nunca se borra.

**Borrar página.** La app solo guarda la lista de páginas que quedan, así que borrar y deshacer son inmediatos. qpdf las quita al guardar. También elimina lo que podría conservar su contenido: marcadores, campos de formulario, textos de accesibilidad y recursos compartidos. No se puede borrar la última.

**Reordenar páginas.** También es solo un cambio en la lista de páginas, inmediato. Al guardar, qpdf deja el árbol de páginas en un solo nivel con el orden nuevo; antes, cada página recibe lo que heredaba (tamaño, giro y recursos). Los marcadores, los enlaces y la numeración propia del PDF siguen a su página.

**Girar página.** Se suma 90 grados al valor `Rotate` de la página, que puede ser heredado. Su contenido no cambia, así que se puede seguir editando.

**PDF escaneados.** Si una imagen ocupa la página y no hay texto visible, se avisa de que no se puede editar. El texto invisible que suelen llevar encima no se ofrece para editar, porque el cambio no se vería, y se borra al borrar o reemplazar la imagen.

**PDF firmados.** Se avisa al abrir: cualquier cambio invalida la firma en la copia.

**Elementos anidados.** El contenido dentro de objetos de tipo formulario se muestra como no editable, con una explicación.

**Deshacer.** Cada paso es una revisión: documento y lista de páginas. Los documentos se guardan en archivos temporales sin nombre, que macOS borra al cerrar, con un límite de 2 GB en total.

**Edición restringida.** Si el autor la ha restringido, se avisa al abrir y se permite continuar. La copia conserva la restricción.

**Guardar.** Elige la carpeta con `NSOpenPanel` (`canChooseDirectories = true`, `canChooseFiles = false`) y escribe el `Data` actual sin reemplazar archivos existentes. Antes, vuelve a abrirlo y comprueba el número de páginas.

## 6. Fases

### Fase 0. Prueba técnica
Programa de consola mínimo, sin interfaz, que valida las decisiones de esta guía.

- [x] El paquete Swift compila y enlaza con `libpdfium.dylib`.
- [x] `swift test` funciona solo con Command Line Tools.
- [x] En un PDF de prueba se cambia un texto, se borra otro, se borra una imagen y se borra una página.
- [x] Al abrir la copia con PDFKit, los cambios están y el texto borrado no se puede extraer.
- [x] Escribir "ñandú €" con una fuente recortada se ve bien gracias a la fuente alternativa.
- [x] Lo anterior se repite con al menos tres PDF reales de distinto origen.

Si algo falla, hay que decidir la alternativa antes de continuar.

**Primer intento, solo con PDFium (27-12-2026): no superado.**

| PDF real | Al borrar un solo texto, el resto de la página |
|---|---|
| bashref (dvipdfm) | Queda igual |
| bash y article (Ghostscript) | Cambia el espaciado entre letras |
| Licencia de macOS | Desaparecen párrafos y salen cuadros |
| Acknowledgments | La página se ve negra |

La causa está en `FPDFPage_GenerateContent`: reescribe toda la página, no solo el objeto editado.

**Segundo intento, con qpdf (27-12-2026): superado.** Se probaron 11 PDF de macOS, hasta 5 páginas de cada uno: 100 textos borrados, 100 sustituidos y 7 imágenes borradas. El resto de la página quedó idéntico en todos los casos, y el texto borrado no se pudo extraer. En `builtins.pdf` todo el texto está anidado, así que no hubo nada que editar.

Falta probar: PDF de Word, Pages, facturas y páginas web, páginas rotadas y PDF con contraseña.

También se ha confirmado que `FPDFText_SetText` devuelve éxito aunque la fuente recortada no tenga las letras, y dibuja cuadros. No basta con mirar su resultado.

### Fase 1. Base del proyecto
- [x] qpdf se compila desde el código fuente, en versión fijada, para macOS 14 y para Apple Silicon e Intel. Lo hace `build-qpdf.sh`.
- [x] `fetch-pdfium.sh` descarga la versión fijada y falla si el SHA-256 no coincide.
- [x] `make-app.sh` crea el `.app` con `Info.plist`, la biblioteca en `Contents/Frameworks` y firma local (ad hoc).
- [x] La app abre una ventana vacía con doble clic.

**Resultado (27-12-2026): superada.** La app se ha abierto en Apple Silicon con macOS 27. Falta probarla en un Mac Intel y en macOS 14.

### Fase 2. Abrir y ver
- [x] Se abre con botón, Cmd+O y arrastrando.
- [x] Hay miniaturas, navegación y zoom, con nitidez en pantallas Retina.
- [x] Un PDF con contraseña la pide; uno dañado muestra un error claro.
- [x] Un PDF de 200 páginas no bloquea la interfaz, porque las miniaturas se generan al hacer falta.

**Resultado (27-12-2026): superada.** El arrastre desde el Finder se comprobó en la fase 7. El motor se ha medido con cinco libros reales de Word e InDesign, de 94 a 576 páginas, y tres de ellos se han abierto en la app. PDFium carga el más largo en unos 0,03 s.

### Fase 3. Guardar copia y borrar páginas
- [x] Se borra la página seleccionada y no se permite borrar la última.
- [x] La copia va a la carpeta elegida y nunca sobrescribe.
- [x] Un test comprueba que el original no cambia ni un byte.
- [x] Funciona deshacer y rehacer, y se avisa de los cambios sin guardar.

**Resultado (27-12-2026): superada.** Al borrar páginas de cinco libros reales, las páginas conservadas que se compararon salieron idénticas, y generar la copia tardó 0,3 s como máximo.

Pendiente:
- Al cambiar de documento, macOS registra un aviso interno de `NSTableView` («reentrant operation»). No tiene efecto visible, pero una versión futura podría convertirlo en error.

### Fase 4. Seleccionar y borrar elementos
- [x] El resaltado coincide con el contenido, también con zoom y en páginas rotadas.
- [x] Texto e imágenes se borran y no reaparecen al abrir la copia.
- [x] Se revisa también el texto alternativo guardado en la estructura de accesibilidad del documento.

**Resultado (27-12-2026): superada.** En cinco libros reales se borraron 82 líneas y 36 imágenes sin cambiar ningún píxel fuera de ellas. Ninguna de las páginas analizadas (unas 40 por libro) quedó bloqueada. El contenido agrupado (sobre todo fórmulas) se muestra, pero no se edita.

### Fase 5. Editar texto
- [x] El campo de edición aparece sobre la línea con un tamaño parecido.
- [x] Se conservan posición, tamaño y color.
- [x] Los acentos, la ñ y el símbolo € se ven y se pueden copiar en Vista Previa.

**Resultado (27-12-2026): superada.** En cinco libros reales se hicieron 100 cambios de texto, la mitad con letras nuevas (ñ, Ñ, €), sin alterar nada fuera de la franja de la línea. Cada cambio tardó en torno a 1 s como máximo. Las copias se comprobaron con PDFKit, el motor de Vista Previa, no con la propia Vista Previa.

### Fase 6. Editar imágenes
- [x] Se mueven, redimensionan y reemplazan por PNG o JPEG.
- [x] Se conserva la transparencia de los PNG.

**Resultado (27-12-2026): superada.** En cinco libros reales, 45 imágenes se movieron, se redujeron y se reemplazaron (135 cambios) sin alterar nada fuera de los recuadros viejo y nuevo. Cada cambio tardó 1,5 s como máximo.

### Fase 7. Acabado
- [x] Icono, menús en español, modo oscuro y accesibilidad con VoiceOver.
- [x] Avisos para PDF escaneados y firmados.
- [x] Licencias visibles en "Acerca de".

**Resultado (27-12-2026): superada.** La accesibilidad se ha comprobado leyendo lo que la app ofrece a VoiceOver y ejecutando sus acciones; falta escucharla con VoiceOver activado. Los avisos se han probado con PDF generados, no con un escaneo ni una firma reales.

### Fase 8. Organizar páginas
- [x] Reordenar arrastrando las miniaturas, con el teclado y desde el menú.
- [x] Girar una página sin cambiar las demás.
- [x] Deshacer, rehacer y guardar la copia con el orden y el giro nuevos.

**Resultado (28-12-2026): superada.** Se invirtió el orden de cinco libros reales y se giraron varias páginas de cada uno: todas las páginas comparadas salieron idénticas. Guardar el libro invertido tardó 0,7 s como máximo y cada giro, 0,6 s.

### Fase 9. Añadir texto e imágenes
- [x] Escribir donde se hace clic, eligiendo fuente, tamaño, color, negrita y cursiva.
- [x] Añadir un PNG o JPEG y dejarlo seleccionado para moverlo o cambiar su tamaño.
- [x] No cambia nada fuera de lo añadido, tampoco en páginas giradas o con el estado gráfico sin cerrar.

**Resultado (28-12-2026): superada.** En cinco libros reales se añadieron un texto y una imagen a 44 páginas sin alterar ningún píxel fuera de su zona. Cada cambio tardó entre 2 y 4 s como máximo con todos los tests a la vez.

### Fase 10. Mover texto y cambiar su formato
- [x] Mover una línea con el ratón y con las flechas.
- [x] Cambiar fuente, tamaño, color, negrita y cursiva de una línea existente.
- [x] Los demás textos de la página no se mueven ni cambian de color.

**Resultado (28-12-2026): superada.** En cinco libros reales se hicieron 244 cambios (mover, tamaño y color, negrita) sin alterar nada fuera de la línea; otros 2 se rechazaron porque ninguna fuente tenía sus símbolos. Cada cambio tardó 2,2 s como máximo con todos los tests a la vez.

### Fase 11. Unir, extraer y dividir
- [x] Añadir otros PDF en cualquier posición, con el menú o arrastrándolos a las miniaturas, y unir varios de una vez.
- [x] Extraer páginas a un PDF nuevo y dividir el documento en varios, sin sobrescribir nada.
- [x] Girar, mover, extraer y borrar varias páginas a la vez.
- [x] Las páginas añadidas conservan su aspecto, enlaces, marcadores, campos y capas ocultas.

**Resultado (28-12-2026): superada.** Cinco libros reales se unieron con otro en los dos órdenes: todas las páginas comparadas salieron idénticas. Cada unión tardó 0,8 s como máximo y extraer 5 páginas, 0,3 s.

Límites:
- Las páginas añadidas pierden sus etiquetas de accesibilidad, y los adjuntos del otro PDF no se copian.
- No se añaden PDF cuyo autor ha restringido la edición.

### Fase 12. Buscar
- [x] Buscar en todo el documento sin distinguir mayúsculas ni acentos, también entre líneas y en palabras partidas con guion.
- [x] Resaltar los resultados, pasar de uno a otro y desplazar la página hasta el actual.
- [x] Los resultados se actualizan al editar, mover o borrar páginas.

**Resultado (28-12-2026): superada.** En cinco libros reales se buscaron cuatro palabras y se compararon los resultados con los de PDFKit. PDF Simple encontró los mismos o alguno más, salvo unos pocos en cuatro páginas de un libro. Leer el libro más largo (576 páginas) tarda 1,4 s la primera vez; después cada búsqueda es inmediata.

Límite: si una palabra compuesta se parte justo por su guion al final de la línea, se encuentra escrita sin él.

### Fase 13. Anotar y firmar
- [x] Resaltar, subrayar y tachar texto pasando el ratón o con una línea seleccionada, en cuatro colores.
- [x] Poner, leer, cambiar y quitar notas, también las hechas con otros programas.
- [x] Firmar con un dibujo o una foto de la firma, que se puede mover y cambiar de tamaño.
- [x] Lo que se quita no queda en la copia.

**Resultado (28-12-2026): superada.** En 33 páginas de cinco libros reales se marcó una línea y se puso una nota: la marca no alteró nada fuera de su línea y, al quitar las dos, la página volvió a ser idéntica. Cada marca tardó 2,5 s como máximo con todos los tests a la vez. Las copias se comprobaron con PDFKit.

Decisiones:
- La firma se guarda, si el usuario quiere, en `~/Library/Application Support/PDF Simple/firma.png`, legible solo por él, y se puede olvidar desde el menú.
- Las anotaciones no llevan el nombre del usuario.

Límites:
- Las marcas no siguen al texto si después se edita, se mueve o se borra.
- Las notas se pueden mover desde la fase 24.

### Fase 14. Rellenar formularios
- [x] Escribir en campos de una línea, de varias y de una letra por casilla; marcar casillas y opciones; elegir en desplegables y listas.
- [x] Tab y ⇧Tab pasan de un campo a otro sin perder pulsaciones.
- [x] Un campo repetido cambia en todos los sitios donde aparece.
- [x] El valor anterior no queda en la copia.

**Resultado (28-12-2026): superada.** Se rellenaron 79 campos de tres formularios reales del IRS (W-9, 1040 y W-4 en español, 328 campos en total): PDFKit leyó en las copias los mismos valores. Cada cambio tardó 0,1 s como máximo, y 3,2 s con todos los tests a la vez. En la app se rellenó y guardó el W-9 de verdad.

Decisiones:
- PDFium solo dibuja los formularios con su módulo propio (`FPDF_FFLDraw`). Antes de esta fase, los ya rellenados se veían vacíos.
- El texto se dibuja con una fuente incrustada (Liberation), para que se vea igual en cualquier programa.
- Se quita la copia XFA de los datos: Acrobat la mostraría en lugar de los valores nuevos.

Límites:
- No se ejecuta el JavaScript del documento: ni cálculos ni validaciones. La app avisa si hay cálculos.
- No se rellenan los formularios que solo existen en XFA, ni los campos de contraseña o de firma digital.

### Fase 15. Comprimir y proteger
- [x] Tres niveles: sin tocar las imágenes, a 150 y a 96 puntos por pulgada. El texto y los dibujos no cambian.
- [x] Poner, cambiar o quitar la contraseña de la copia (AES de 256 bits).
- [x] La copia se comprueba antes de guardarla: se abre con la contraseña nueva y no sin ella.

**Resultado (28-12-2026): superada.** Los cinco libros quedaron en el 48–85 % de su tamaño sin tocar las imágenes, en el 23–85 % a 150 ppp y en el 18–85 % a 96 ppp, en 5,2 s como máximo con todos los tests a la vez. En las páginas comparadas, la primera opción se ve idéntica y las otras cambian de media menos de 2,4 niveles sobre 255. En la app, un libro pasó de 20,4 a 3,8 MB con contraseña.

Decisiones:
- Se quitan los metadatos por imagen y los datos privados de los programas de diseño (`/Metadata`, `/PieceInfo`): eran hasta 16 MB. El título y el autor del documento se conservan.
- Una imagen solo cambia si así ocupa bastante menos y se sabe a qué tamaño se ve. Se reduce en su propio espacio de color, sin convertirlo.
- PDFKit y Vista Previa separan los acentos de la contraseña, al contrario que el estándar. La copia acepta las dos formas.
- Con la edición restringida por el autor, la protección no se puede cambiar.

Límites:
- No se reducen las imágenes de 1 bit, JPEG 2000, con paleta o en espacio Lab.
- La reducción no se ve antes de guardar.

### Fase 16. Reconocer texto (OCR)
- [x] Leer las páginas escaneadas, elegidas o todas, sin conexión, con progreso y cancelación.
- [x] Buscar, copiar y resaltar el texto reconocido, en su sitio aunque la hoja esté torcida, girada o de lado.
- [x] La página se ve exactamente igual, y al borrar la imagen desaparece también su texto.

**Resultado (28-12-2026): superada.** Con 20 páginas de los cinco libros convertidas en escaneados simulados (200 ppp, torcidas 1° y con ruido) se leyó bien entre el 94 y el 99 % de las palabras de más de tres letras, sin cambiar un solo píxel. En la app, con el modelo ya preparado, cuatro páginas tardaron menos de 2 s. No se ha probado con papel escaneado de verdad.

Decisiones:
- Lee Vision, el motor de macOS: nada sale del Mac. La primera vez, macOS prepara su modelo y puede tardar un minuto.
- El texto va invisible encima de la imagen, palabra a palabra, con una fuente mínima que sirve para cualquier alfabeto.
- Se saltan las páginas que ya tienen su texto.

Límites:
- El texto reconocido no se puede corregir ni editar.
- Las fórmulas no se leen bien. La letra manuscrita no se ha probado.

### Fase 17. iPhone y iPad

- [x] El motor y el modelo son los mismos en las tres plataformas; solo cambia la interfaz.
- [x] Se edita, mueve, añade, marca, firma y rellena con el dedo, y se guarda una copia en la carpeta elegida.
- [x] Los cambios sin guardar se recuperan si el sistema cierra la app en segundo plano.
- [x] Los tests del Mac siguen pasando.
- [ ] Probarla en un iPhone y un iPad de verdad.

**Resultado (28-12-2026): superada en el simulador, sin probar en dispositivos.** En un iPhone 17 y un iPad Air con iOS 27.2 se probó tocando la pantalla: editar y añadir texto, mover una imagen, añadir una foto, resaltar, firmar, rellenar formularios, buscar, girar y reordenar páginas, reconocer un escaneado, dividir, guardar, compartir y recuperar cambios. La copia de un formulario se abrió después con PDFKit en el Mac: llevaba el campo escrito y la marca.

Decisiones:
- Se compila con SwiftPM y el SDK de Xcode, sin `.xcodeproj`. `make-ios-app.sh` monta la app.
- Un toque selecciona y otro sobre lo mismo edita. Un dedo solo arrastra lo ya seleccionado; si no, desplaza la página.
- El campo de texto vive fuera del zoom y acerca la página si la letra es muy pequeña.
- La página entera se dibuja con 8 millones de píxeles como máximo; al ampliar, la parte visible se dibuja aparte.
- Las fotos HEIC se convierten a JPEG antes de añadirlas.
- Al pasar a segundo plano, lo no guardado se deja en la carpeta privada de la app. Se borra al guardar o descartar.
- Los tests se ejecutan también en iOS: `test-ios.sh` monta una app mínima que los carga en un simulador. Los de `TouchTests` llaman a las mismas funciones que los gestos, sobre la pantalla real de la app; no simulan el dedo.

Límites:
- Un documento cada vez, también en el iPad.
- Sin probar: Apple Pencil, teclado físico, VoiceOver, iCloud Drive y versiones anteriores a iOS 27.

### Fase 18: idiomas
- [x] Los 15 idiomas de Studiario: español, inglés, portugués, italiano, francés, alemán, griego, neerlandés, danés, noruego, polaco, checo, rumano, japonés y coreano.
- [x] La app usa el idioma principal del dispositivo y, si no está, inglés.
- [x] Se puede elegir otro idioma dentro de la app (`LanguageMenu`): cambia al momento y se recuerda.
- [x] Un test comprueba que cada texto del código está en todos los idiomas, con los mismos huecos.
- [ ] Revisión de las traducciones por hablantes nativos.

Decisiones:
- La clave es el texto en español. Las traducciones son archivos `.strings`, que se copian tal cual: no hace falta Xcode.
- El sistema pasaría al segundo idioma del usuario si el primero no está. `Language.alignSystem` lo evita, también en los menús y paneles de Apple, sin guardar nada en las preferencias.
- También se traducen los nombres de las copias («- editado», «- edited»).
- El idioma elegido se guarda en `AppleLanguages`, la misma preferencia que usa la pantalla de Ajustes del sistema: las dos coinciden.
- Los menús y paneles de Apple (Copiar, Pegar, elegir archivos) no cambian hasta volver a abrir la app.
- iOS no deja leer los idiomas del dispositivo mientras la app tiene uno elegido: `choose` quita primero el elegido.

### Fase 19. Imprimir, sueco y finés
- [x] Imprimir el documento entero (⌘P) o las páginas seleccionadas; el panel del sistema deja elegir un intervalo.
- [x] Salen las marcas y los campos rellenos, y el texto se imprime como texto, no como imagen.
- [x] Funciona con PDF protegidos, y respeta los que su autor no permite imprimir.
- [x] La app está también en sueco y finés: 17 idiomas.
- [x] Y en chino tradicional y vietnamita: 19. Quien tenga el dispositivo en chino simplificado la ve en inglés.
- [ ] Imprimir en papel, con una impresora de verdad.

Decisiones:
- PDFium no crea trabajos de impresión y Core Graphics no dibuja anotaciones: qpdf las integra antes en una copia en memoria (`cq_flatten`).
- La página se centra en la hoja. Se reduce si no cabe en la zona imprimible, pero no se amplía; las apaisadas se giran.
- En el Mac el papel empieza en la orientación de la primera página. En iPhone y iPad lo decide el sistema.

Límites:
- No se imprimen las anotaciones de otros programas que no traen su propio dibujo.

### Fase 20. Censurar
- [x] Censurar letras pasando el ratón o el dedo, o la línea seleccionada, y censurar una zona dibujando un recuadro.
- [x] Lo que hay en la zona desaparece del archivo: letras (también invisibles, repetidas y su texto alternativo), píxeles de las imágenes y de sus máscaras, trazados, notas, enlaces y campos.
- [x] Lo de fuera se ve igual, y el texto de la misma línea no se mueve.
- [x] Funciona con páginas giradas, objetos agrupados, transparencias, PDF protegidos y escaneados con su texto reconocido.
- [x] Si algo no se puede quitar por separado, no se cambia nada y se explica.

Decisiones:
- Se aplica al soltar, y se puede deshacer. El recuadro negro se dibuja al final, cuando debajo ya no queda nada.
- qpdf calcula dónde cae cada letra (`redact.cpp`) y quita solo las que tocan la zona, con un hueco de la misma anchura. Después, PDFium comprueba que en la zona no queda texto legible; si queda, no se acepta el cambio.
- En un JPEG solo se cambian los bloques que toca la zona: el resto no pierde calidad. Los formatos que qpdf no lee (fax, JBIG2, JPEG 2000) los abre Core Graphics.
- Un trazado que cruza la zona se corta en su borde; en un relleno, el corte va en línea recta por dentro de la zona.
- Un objeto agrupado se censura en una copia que solo usa esa página.

Límites:
- La anchura del hueco no cambia, y puede dar una pista de cuánto medía lo borrado.
- Una letra que asoma de la zona se va entera, y una nota o un enlace que la toque, también.
- Si la fuente no dice cuánto miden sus letras (algunas japonesas sin incrustar), se quita el fragmento entero y se avisa.
- No se aceptan zonas que cortan un relleno hecho con otra imagen o con letras.
- La fuente incrustada conserva el dibujo de las letras que usaba el texto borrado, sin su orden.
- JBIG2 no se ha probado: no había ningún archivo de muestra.

### Fase 21. Crear un PDF con fotos
- [x] Elegir varias fotos y obtener un PDF con una por página: en el Mac, desde el menú Archivo (⌘N), la pantalla vacía o soltándolas en ella; en iPhone y iPad, desde Fotos o Archivos.
- [x] Página A4, Carta o del tamaño de cada foto. En papel, cada página se pone vertical o apaisada como su foto.
- [x] Las fotos salen derechas, enteras y sin deformar. Se admiten HEIC, JPEG, PNG, TIFF y los demás formatos que lee el sistema.
- [x] El lugar, la cámara y los comentarios de las fotos no pasan al PDF.
- [x] Si una foto no se puede leer, se crea el PDF con las demás y se dice cuál falta. Se puede cancelar.
- [ ] Probarlo en un iPhone de verdad, con fotos que haya que bajar de iCloud.

Decisiones:
- Un JPEG entra sin volver a comprimirse. HEIC y los formatos que un PDF no admite pasan a JPEG o, si tienen transparencia, a PNG.
- Las fotos se leen de una en una y se guardan ya comprimidas (`cq_book_add`). El PDF se escribe en un solo bloque, sin copias intermedias: con 100 fotos de 12 megapíxeles (324 MB), el pico de memoria bajó de 2,2 a 1,2 GB.
- El resultado es un documento nuevo sin guardar (`OpenDocument.isNew`): se guarda como «Fotos.pdf», sin el añadido «editado», y se puede editar como cualquier otro.
- Orden: el de los toques si vienen de Fotos y el del nombre si son archivos. Después se cambia en las miniaturas.

Límites:
- De un TIFF con varias páginas solo entra la primera.
- Las fotos no se pueden añadir como páginas a un PDF ya abierto, ni se corrige la perspectiva de un documento fotografiado.

### Fase 22. Leer
- [x] Modo lectura (⌃⌘L, el botón del libro): los enlaces funcionan y no se puede cambiar nada por error.
- [x] Dos páginas a la vez (⌃⌘D), con la portada sola o emparejada. Se recuerda para la próxima vez.
- [x] Encuadernación a la derecha: se activa sola si el PDF lo indica, y se puede cambiar. Las flechas y el dedo pasan la hoja hacia el lado correcto.
- [x] Índice del PDF junto a las miniaturas, también al editar.
- [x] Enlaces a otras páginas, a direcciones web, de correo y de teléfono, y direcciones escritas en el texto. «Volver a la página…» regresa al punto de partida.
- [ ] Probarlo con un libro japonés de verdad.

Decisiones:
- Leer y editar son modos distintos: un clic no puede significar a la vez «seguir el enlace» y «seleccionar la línea». Elegir una herramienta o seleccionar algo vuelve a la edición.
- El lector (`Reader.swift`) es común y no conoce la edición; cada plataforma solo pone el desplazamiento y el zoom (`ReaderCanvas`).
- Antes de abrir una dirección se enseña entera y se pregunta. La app no se conecta: la abre el navegador. Los enlaces que ejecutan programas, abren archivos o contienen JavaScript no se ofrecen.
- Índice y enlaces guardan la página por su posición en el archivo: siguen siendo válidos al reordenar, y los de páginas borradas se desactivan.

Límites:
- Los enlaces llevan a la página, no al punto exacto dentro de ella.
- El modo lectura no rellena formularios, no abre notas ni selecciona texto.
- En los PDF marcados «de derecha a izquierda», PDFium lee las palabras de una línea en orden inverso. Buscar una frase con espacios en ellos puede fallar.
- En iPhone y iPad, con mucho zoom, la página se ve con menos detalle que al editar.

### Fase 23. Recuperar los cambios en el Mac
- [x] Si la app se cierra de golpe, al volver a abrirla aparece el documento con los cambios, pendiente de guardar.
- [x] Al guardar, descartar o deshacerlo todo, la copia de recuperación se borra.
- [x] Un PDF protegido sigue protegido en esa copia. Si no se escribe la contraseña, se vuelve a ofrecer la próxima vez.
- [x] Un PDF hecho con fotos se recupera como documento nuevo.
- [x] Si lo recuperado no se puede abrir, o la app se cierra dos veces al intentarlo, se aparta en «Cambios sin abrir» y se enseña en el Finder.

Decisiones:
- iOS avisa antes de cerrar la app; el Mac, no. Por eso aquí se copia mientras se trabaja: 2 segundos después de un cambio, sin volver a empezar la espera con el siguiente. Si copiar tarda, se espera cinco veces ese tiempo, con un máximo de 60 segundos.
- La copia está en `~/Library/Application Support/PDF Simple/Recuperación`, solo para el usuario. El original no se toca.
- Un bloqueo (`flock`) impide que otra copia de la app abierta a la vez tome esos cambios por perdidos. El sistema lo suelta aunque la app se cierre de golpe.

**Resultado (29-12-2026).** Con la app real se cerró el proceso con `kill -9`: los cambios preparados en la carpeta se conservaron, una segunda app abierta no los tocó y, tras dos cierres al abrirlos, se apartaron. El recorrido completo, editar, cerrar y recuperar, se comprueba en los tests. Preparar la copia de un libro de 36 MB tarda unos 30 ms.

Límites:
- Se pueden perder los últimos segundos, y lo que se esté escribiendo en una línea sin confirmar.
- No se recupera el historial de deshacer.
- Si se abren dos copias de la app a la vez, solo la primera guarda sus cambios.

### Fase 24. Flechas, formas, dibujo y sellos
- [x] Flecha, línea, rectángulo, óvalo y dibujo a mano (⌃⌘A), en cinco colores y tres grosores. En el Mac, con Mayúsculas salen rectos o proporcionados.
- [x] Sellos con texto habitual o propio, con la fecha de hoy si se quiere, en todos los idiomas de la app.
- [x] Mover, ampliar, reducir y quitar formas y sellos. Las notas y los cuadros de texto hechos con otro programa se pueden mover.
- [x] Se ven igual en PDFium y en PDFKit, también en páginas giradas.

Decisiones:
- Son anotaciones estándar (`Line`, `Square`, `Circle`, `Ink`, `Stamp`) con su propio dibujo, así que otros programas las muestran y las pueden quitar. No llevan autor.
- Al moverlas cambian el recuadro y también sus coordenadas (`moveAnnotation`): hay programas que las vuelven a dibujar con ellas.
- Las letras de un sello son contornos, no texto con fuente: se ven en cualquier idioma y su texto queda en `/Contents`. Un emoji no tiene contorno y se rechaza.
- Lo dibujado se ve al momento (`drafts`) y se añade al documento en orden. Los trazos a mano seguidos, con menos de 0,9 s entre ellos, forman un solo dibujo.
- PDFium no sabe leer `/IT`: una flecha se distingue de una línea por `/Subj`.

Límites:
- El color y el grosor no se cambian después: hay que quitar la forma y dibujarla de nuevo.
- Las formas no se rellenan, y al ampliarlas mantienen la proporción.
- En iPhone y iPad, un trazo muy corto se entiende como un toque y sale un punto.
- Una anotación bloqueada por otro programa no se mueve.

### Fase 25. Duplicar elementos y recordar la letra
- [x] Duplicar textos, imágenes, formas, sellos y notas (⌘D, la barra de selección y VoiceOver). La copia queda seleccionada, un poco desplazada.
- [x] La copia de un texto conserva su fuente incrustada, tamaño, color y espaciado, con cualquier giro.
- [x] La última letra elegida al añadir texto se recuerda en otros documentos y al volver a abrir la app. Un botón vuelve a seguir la letra del texto cercano.

Decisiones:
- El elemento se dibuja otra vez al final de la página, con el estado gráfico que tenía (`Place`, `copy.cpp`) y los mismos recursos: una imagen no se guarda dos veces.
- Un texto copiado no hereda los recortes, para que se vea entero; una imagen sí, porque los marcos forman parte de ella.
- Si la copia de un texto cae en la misma línea que otro, se unirían al editar: se prueba en otro sitio cercano.
- La copia de una nota no lleva su nombre ni sus respuestas.
- Al borrar la copia de un escaneo se conserva el texto reconocido, que es del original.

Límites:
- Las marcas sobre el texto (resaltar, subrayar, tachar) no se duplican, ni el contenido agrupado.
- Duplica dentro de la misma página.
- La copia de una imagen no lleva el texto reconocido que tenga encima.

### Fase 26. Texto vertical japonés
- [x] Reconocer columnas y leerlas de derecha a izquierda, tanto con fuentes verticales como letra a letra, con palabras tumbadas y números derechos dentro.
- [x] Editar, mover, duplicar, borrar, cambiar de tamaño, color y negrita una columna, también en páginas giradas.
- [x] Añadir texto vertical. Se ofrece si el dispositivo o la app usan japonés, chino o coreano, o junto a un texto vertical.
- [x] Escribir en japonés, chino y coreano, también en horizontal y en formularios. Antes la app rechazaba esas letras.
- [x] Buscar una frase aunque siga en otra columna, y marcar o censurar por columnas.
- [x] Probarlo con documentos de verdad: un libro de Sōseki de Aozora Bunko (19 páginas) y una muestra de LaTeX (14). Corregido lo que enseñaron.
- [x] Al censurar una palabra, quitar también su lectura pequeña (furigana).
- [x] Probarlo con documentos de InDesign (tres boletines municipales) y con páginas escaneadas en vertical. Corregido lo que enseñaron.
- [x] Reconocer el texto vertical de los escaneados, desde macOS 26 e iOS 26.

Decisiones:
- Una letra es de una columna si su fuente escribe hacia abajo o si está justo debajo de la anterior en el orden del dibujo (`PageLetters`). Una tabla, con más separación, no cuenta.
- Cada trozo se coloca con su matriz (`vertical.cpp`), porque los huecos de `TJ` solo se mueven en el sentido de la escritura. Después se deja el punto de escritura donde estaba.
- Las fuentes del sistema para estos idiomas no se pueden recortar como las TrueType: `OutlineFont` hace una nueva con los contornos de las letras usadas. Se respeta el permiso de incrustación del fabricante.
- Las comas, corchetes y rayas usan su forma vertical. Una o dos cifras van derechas en el hueco de una letra; las palabras latinas, tumbadas.
- Entre letras japonesas o chinas, un hueco no es un espacio.
- Una fuente con «@» en el nombre trae las letras ya giradas: su línea, aunque esté tumbada, es una columna.
- En una página con columnas, el orden de lectura es el de `PageLetters.order`, no el de PDFium: sirve para buscar, copiar, marcar y censurar. Las lecturas pequeñas van al final.
- Si el documento se lee de derecha a izquierda, PDFium invierte los trozos de cada línea y cambia algunos corchetes por su pareja. `PageLetters` lo deshace.
- Un título puede estar dibujado dos veces, contorno y relleno, y PDFium da la segunda copia sin letras. `completeColumns` la une a su columna para que se cambie o se borre con ella.
- Al comprobar una edición, los demás textos pueden variar 0,05 puntos: los programas redondean sus medidas.
- El lector de texto de siempre no ve las columnas. Las lee `RecognizeDocumentsRequest`, cuya confianza va en otra escala: una línea perfecta puede quedarse en 0,13.
- Al censurar una columna de un escaneado, el recuadro cubre media letra más a la derecha, porque ahí está la lectura pequeña y es parte de la imagen.

Límites:
- Al editar una columna se escribe en un campo horizontal.
- Una frase larga no pasa a la columna siguiente: la columna crece hacia abajo.
- Las lecturas pequeñas al lado (furigana) son columnas aparte y no se mueven con su texto.
- Si una columna crece hasta tocar la de debajo, en una página a dos alturas, el cambio se rechaza.
- Antes de macOS 26 e iOS 26, las columnas de un escaneado no se reconocen.
- En libros antiguos (probado con uno de 1893) el reconocimiento se equivoca mucho.
- En un escaneado en horizontal, la lectura pequeña que va encima no se censura con su palabra: hay que censurar la zona.

### Fase 27. Contenido agrupado
- [x] Desagrupar: sacar a la página lo que hay dentro de un grupo (formulario XObject), para editarlo como lo demás.
- [x] Que la página se vea igual, con PDFium y con el motor del sistema.
- [x] Que lo borrado después no quede en el archivo, tampoco dentro del grupo original.
- [x] Conservar la estructura de accesibilidad.
- [x] Buscar, copiar, marcar y censurar el texto de un grupo sin desagruparlo, también en páginas con columnas japonesas.
- [x] Cambiar un texto de un grupo sin desagruparlo antes: con doble clic y con el lápiz de la barra de búsqueda.
- [x] Seleccionar una parte de un grupo con otro clic o toque, para moverla, borrarla, duplicarla, darle formato o reemplazarla.
- [x] Recorrer las partes de un grupo con VoiceOver o con el teclado: activarlo (o Intro) lo abre y Escape vuelve al grupo entero.
- [x] Probarlo con documentos de verdad: un boletín de InDesign con cada página en un grupo (16 páginas), otros dos boletines y cinco libros.

Decisiones:
- Se hace a petición, con un botón, y se puede deshacer. Un documento que solo se lee no cambia.
- Se abren también los grupos de dentro, pero solo si tienen texto o imágenes. Los dibujos siguen agrupados.
- Los recursos conservan su nombre si está libre. Un motivo se copia con la matriz del grupo incluida, porque se coloca según quien lo usa.
- Un grupo que usan otras páginas se abre solo en la elegida.
- Un grupo con mezclas (`/BM`) sobre otro contenido no se abre: PDFium y Vista Previa no lo dibujan igual. Un fondo blanco no cuenta como contenido.
- Para leer, `PageLetters.drawn` recorre también lo que hay en los grupos, con su matriz. Para editar solo cuenta lo de la página.
- Antes de aceptar el cambio se comparan los dos dibujos de la página.
- Al seleccionar una parte, el grupo se abre en un documento aparte. El del usuario no cambia hasta el primer cambio, que sale de ese otro: es un solo paso de Deshacer, y seleccionar o cancelar no deja rastro.
- Marcar y censurar una línea de un grupo no lo desagrupa.
- Mientras se recorren sus partes, los dibujos que siguen agrupados no se ofrecen: no hay nada que hacer con ellos por separado.
- El recorrido se ha comprobado leyendo lo que la app ofrece a VoiceOver y ejecutando sus acciones; falta escucharlo con VoiceOver activado.

Límites:
- Un grupo con transparencia propia, o que se mezcla con lo de debajo, no se puede desagrupar.
- No se puede volver a agrupar, salvo con Deshacer. Después de cambiar una parte, el contenido queda desagrupado.
- En una página muy cargada, abrir el grupo tarda unos segundos la primera vez.

### Fuera del plan
Quedan fuera la firma a distancia, la sincronización y la inteligencia artificial en la nube, porque necesitan red.

## 7. PDF de prueba

Los tests generan sus propios PDF. Para la prueba manual, reúne copias de:

- un documento exportado desde Word y otro desde Pages;
- una página web impresa a PDF;
- una factura con logotipo;
- un documento escaneado;
- un PDF con páginas rotadas;
- un PDF con contraseña.

No añadas al repositorio documentos con datos personales.

## 8. Comprobación final

1. Abrir la factura, cambiar una línea, borrar otra, reemplazar el logotipo y borrar una página.
2. Deshacer todo y rehacerlo.
3. Guardar la copia en otra carpeta y abrirla en Vista Previa y en Chrome.
4. Buscar el texto borrado en la copia: no debe aparecer.
5. Comprobar que el original sigue intacto.

## 9. Distribución

En iPhone y iPad hace falta un perfil de Apple para instalarla, y una cuenta de pago de Apple Developer para TestFlight o la App Store. Los pasos están en `AppStore/GUIA.md`.

La firma local basta para usar la app en tu Mac. Para que otras personas la abran sin avisos de seguridad hacen falta una cuenta de Apple Developer, firma Developer ID (también de `libpdfium.dylib`) y notarización. Queda fuera de esta versión.
