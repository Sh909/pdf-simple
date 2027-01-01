# PDF Simple

App nativa de macOS, iPhone y iPad para editar PDF: abrir, borrar, girar y reordenar páginas, añadir, editar o borrar texto e imágenes, y guardar una copia en la carpeta que elija el usuario.

Plan por fases y detalles técnicos: `GUIA.md`. Prompt de arranque: `PROMPT.md`.

## Reglas que no se rompen

1. **El archivo original nunca se modifica.** Se carga en memoria y solo se escriben copias, sin sobrescribir archivos existentes.
2. **Editar es editar de verdad.** Se cambia el objeto dentro del PDF. No se tapa el contenido con rectángulos blancos ni anotaciones, y no se convierte la página en imagen.
3. **Borrar es borrar de verdad.** El texto eliminado no debe poder extraerse de la copia guardada.
4. **Todo es local.** Sin red, telemetría ni cuentas.

## Stack

- Swift 6, SwiftUI, con AppKit (Mac) o UIKit (iPhone y iPad) donde haga falta. macOS 14 e iOS 17 o posteriores.
- PDFium para mostrar páginas y localizar elementos. Binario fijado en `chromium/8230`.
- qpdf para todos los cambios, desde un módulo C++ con interfaz C (`Sources/CQPDF`). Versión 12.4.4 compilada por `build-qpdf.sh`, estática y sin OpenSSL.
- PDFKit solo en los tests, como verificador independiente. No puede editar el contenido existente de una página.
- Swift Package Manager, sin `xcodebuild` ni `.xcodeproj`. La app de Mac se compila con las Command Line Tools. La de iOS usa el SDK de Xcode con `DEVELOPER_DIR`, sin cambiar `xcode-select`.

## Estructura

```
Package.swift
Sources/CPDFium/      Cabeceras de PDFium y module.modulemap
Sources/CQPDF/        Edición quirúrgica con qpdf
Sources/PDFEngine/    Motor: única capa que importa CPDFium y CQPDF
Sources/PDFSimple/    App: modelo y vistas comunes
  Mac/  iOS/          Interfaz de cada plataforma, dentro de #if os(…)
Sources/Phase0/       Prueba técnica; su código pasará a PDFEngine
Tests/
Resources/            Info.plist, icono, fuentes, traducciones (Localization), privacidad y permisos de la App Store
AppStore/             Guía para publicar, 25 fichas (19 idiomas y 6 variantes de país) y notas para la revisión
Vendor/               PDFium y qpdf; lo generan los scripts, no se edita
scripts/              Descarga, compilación, tests y empaquetado
```

## Comandos

```
scripts/fetch-pdfium.sh   # descarga PDFium y comprueba su SHA-256
scripts/build-qpdf.sh     # compila qpdf desde el código fuente (necesita cmake)
swift build
swift test
scripts/test-parallel.sh  # los mismos tests en 6 procesos, más rápido (PDF_SAMPLES y PDF_FORMS: carpetas con PDF y formularios reales)
scripts/test-ios.sh       # los tests en un simulador de iPhone y otro de iPad (FILTRO=TouchTests: solo algunos)
swift scripts/make-icon.swift  # vuelve a dibujar Resources/AppIcon.icns
scripts/make-app.sh       # genera build/PDF Simple.app
scripts/make-appstore.sh  # prepara los paquetes de la App Store, «mac» o «ios»; no sube nada (AppStore/GUIA.md)
scripts/make-ios-app.sh   # genera la app de iPhone y iPad en build/ios (simulador, o «dispositivo [perfil]»)
```

## Reglas de PDFium

- No es seguro entre hilos, ni siquiera con documentos distintos. Todas las llamadas pasan por un único `@globalActor` llamado `PDFActor`.
- Los punteros `FPDF_*` no salen de `PDFEngine`. La interfaz usa tipos de valor `Sendable`.
- **No edites con PDFium.** `FPDFPage_GenerateContent` reescribe toda la página y la estropea en PDF reales.
- El origen de coordenadas del PDF está abajo a la izquierda, y la página puede estar rotada. Convierte con `FPDF_DeviceToPage` y `FPDF_PageToDevice`.
- Una página puede declarar un tamaño disparatado, y `Int32(…)` cierra la app si no cabe: usa `precision(for:)` y el límite de `render`.

## Reglas de edición con qpdf

- Cambia solo la instrucción afectada. El resto del contenido de la página queda igual byte a byte.
- No modifiques recursos ni contenidos compartidos con otras páginas: haz antes una copia para la página.
- Al borrar o sustituir texto, quita también su texto oculto (`ActualText`, `Alt`, `E`).
- Un mismo texto puede estar dibujado varias veces en el mismo sitio: cambia o borra todas las copias (`LineGrouping.separateCopies`).
- Con una fuente incrustada, usa solo letras que ya aparezcan en el documento: puede declarar otras que no contiene.
- Al borrar o reemplazar una imagen, borra también el texto invisible (OCR) que tenga encima.
- Al mover una imagen, mueve también los marcos que la recortan (`Place` y `redraw` en `images.cpp`).
- Para duplicar (`copy.cpp`), `Place` repite el estado gráfico del original. La copia de un texto no puede quedar en la misma línea que otro: se unirían.
- Texto vertical (`VerticalText.swift`, `vertical.cpp`): en una columna, `baseline` es el centro y `start`, la parte de arriba. Con una fuente vertical, los avances son negativos y `TJ` mueve en vertical.
- En una columna, un texto dibujado dos veces (contorno y relleno) llega de PDFium con la segunda copia sin letras: `completeColumns` la une. Sin eso, al borrar quedaría la de debajo.
- El orden de las letras de PDFium cambia si la página está girada: para saber qué sigue a qué, usa el orden de los objetos.
- Los tramos de texto (`Match`, `TextSpan`) son puestos en el orden de lectura, no números de letra de PDFium: tradúcelos con `PageLetters.source`.
- En un documento de derecha a izquierda, PDFium desordena las líneas y cambia corchetes: lee las letras con `PageLetters`, no con `FPDFText_GetUnicode`.
- Al censurar un texto japonés, su lectura pequeña (furigana) se censura con él.
- Lo nuevo se dibuja al final con `Content::append`, nunca pegando instrucciones a mano: la página puede acabar con el estado gráfico cambiado.
- Un fragmento sin texto puede ser un símbolo que PDFium no sabe leer: consérvalo, no lo des por vacío.
- Con `ActualText`, PDFium da el texto alternativo con posiciones inventadas y todo en uno de los objetos de la marca: cuenta entero (`TextFragment.replacement`, `isContinued`), y su sitio real es el de los objetos (`ReplacedText`).
- Una fuente estándar puede no traer `/Widths`: sus anchuras las pone `cq_set_standard_widths` al arrancar PDFium.
- Si PDFium y qpdf no cuentan los mismos elementos, no edites la página.
- El contenido de un grupo (formulario XObject) no se edita dentro: antes se saca a la página con `cq_ungroup` (`ungroup.cpp`). Si puede verse distinto, lanza `CannotOpen`. Compruébalo también con el motor del sistema: mezcla los grupos de otra forma que PDFium.
- Una parte de un grupo se selecciona con el grupo abierto en un documento aparte (`OpenedGroup`), que va en `Selection.group`. Sus números solo valen ahí: cambia lo seleccionado con `edit(selection, …)`, no con `edit(page:)`.
- Para leer (buscar, marcar, censurar) recorre la página con `PageLetters.drawn` o `scan(page:openingGroups: true)`: `FPDFPage_GetObject` se salta los grupos. Los números de esos textos no sirven para editar.
- `ownResource` copia todos los diccionarios de recursos: no guardes el de una clase mientras haces propia otra. Y `copyStream` puede dejar la copia sin datos.
- Las marcas y notas son anotaciones (`annotations.cpp`), con su propio dibujo y sin autor. PDFium y qpdf las numeran por su puesto en `/Annots`; esa lista puede estar compartida entre páginas.
- Las formas y los sellos (`Drawing.swift`) llevan su dibujo y sus coordenadas. Al moverlos cambian las dos cosas: `cq_move_annotation`.
- Lo dibujado espera en `drafts`: antes de guardar o cambiar de tarea, `finishTextEditing` (o `finishDrawing`) lo añade al documento.
- Censurar (`redact.cpp`) es borrar: el recuadro negro solo señala el hueco. Si algo no se puede quitar por separado, lanza `Unsupported` y no cambies nada.
- Una letra censurada deja en `TJ` un hueco de su misma anchura. Los números de letra de PDFium cambian con cada edición: no encadenes dos censuras con los de antes.
- El texto inclinado se censura y se marca con zonas inclinadas (`SlantedRun`): un rectángulo derecho deja letras en los extremos y toca las líneas vecinas. En pantalla, lo mismo: dibuja y toca con `TextShape` (`outline`, `shapes`), no con `bounds`.
- `removeUnreferencedResources` de qpdf conserva una imagen que se llama como una fuente en uso: usa también `Content::dropUnusedObjects`.
- Los campos de formulario (`forms.cpp`) se cambian por nombre: uno puede tener recuadros en varias páginas. Al rellenar, dibuja siempre su aspecto y quita `/XFA`, `/RV` e `/I`.
- PDFium solo dibuja los formularios con `FPDF_FFLDraw`, no con `FPDF_ANNOT`.
- Los nombres de un PDF son bytes, no siempre UTF-8 («Männlich» en Latin-1, fuentes en Shift-JIS): antes de meterlos en JSON, `readable`, o `shownState` si hay que volver al original.
- Para imprimir, `cq_flatten` dibuja las anotaciones en una copia sin protección que solo recibe el sistema: nunca se guarda. Imprime Core Graphics, que no dibuja anotaciones.
- La reducción y la contraseña son la última pasada al guardar (`cq_finish`): nunca se aplican al documento abierto.
- Al proteger, la contraseña va con los acentos unidos (estándar) y separados (PDFKit): sin las dos, algún programa no abre la copia.
- El texto reconocido (`ocr.cpp`) es invisible y pertenece a su imagen: no se ofrece para editar y se borra con ella.
- Las columnas de un escaneado solo las lee `RecognizeDocumentsRequest` (macOS 26 e iOS 26). Su confianza va en otra escala: no uses el mínimo del lector de siempre. Al censurarlas, el recuadro cubre también el sitio de la furigana.
- Vision bloquea su hilo: se llama solo desde la cola de `TextRecognizer`, nunca directamente desde una tarea de Swift.
- Las anotaciones no sirven para tapar ni sustituir contenido.
- Un PDF hecho con fotos (`cq_book_…`, `PhotoBook`) es un documento nuevo (`isNew`): no tiene original, y los avisos no deben hablar de él.
- Las páginas de otro PDF se añaden siempre al final del archivo interno (`cq_append_pages`); dónde se ven lo decide la lista de páginas.
- Con páginas de otro PDF, los nombres de destinos, capas, campos y etiquetas son de su documento: hay que traducirlos (`appendPages`).
- No llames a `getLabelsForPageRange` si el documento no tiene etiquetas: qpdf se cierra.
- Al borrar, revisa también la estructura de accesibilidad y los recursos heredados: pueden conservar el contenido.
- Un elemento de accesibilidad puede no decir su página (`/Pg`): la dicen sus hijos (`Structure` en `pages.cpp`).
- Dos páginas pueden compartir anotaciones: al borrar una página o una nota, no toques las de la otra (`ownAnnotation`).

## Particularidades de SwiftUI aquí

- Usa `@ViewState` en lugar de `@State`: en el SDK 27, `@State` es una macro que solo funciona con Xcode.
- No sustituyas el delegado de la ventana: SwiftUI deja de abrir archivos. Para interceptar el cierre, usa `WindowGuard`.
- La app del Mac de GitHub no está en un sandbox; la de la App Store (`make-appstore.sh`), sí: lo nuevo tiene que funcionar en las dos. Sus archivos van en `Application Support/PDF Simple`, nunca en `Application Support` a secas.
- Los cambios sin guardar se copian solos (`RecoveryKeeper`): al cerrar la app con todo resuelto hay que llamar a `endRecovery`. En los tests, usa `startRecovery(in:)` con una carpeta temporal.
- La página se dibuja a mano: cada elemento necesita su `ElementAccessibility` para existir en VoiceOver. Al cambiar la lista (abrir o cerrar un grupo), `speak` dice dónde sigue; nunca mientras se escribe.
- El campo de una línea inclinada se gira con ella (`WritingLine`). En el Mac, actívalo recto y gíralo después: si no, AppKit tapa las líneas vecinas.
- Las ventanas auxiliares son `NSPanel`: Cmd+W en una ventana normal pregunta por el documento.
- Pasa a cada vista el documento y sus páginas juntos. Si una vista lee uno del modelo y recibe el otro, puede mezclar dos PDF y cerrar la app.
- `onMove` puede avisar solo de la página arrastrada aunque haya varias seleccionadas: usa `targets(at:)`.
- Leer (`isReading`) y editar son modos distintos: poner una herramienta o una selección sale de la lectura. Para pasar de página usa `turnPage`, no `goToPage(±1)`: puede haber dos a la vista.
- La letra elegida se recuerda solo si la app llama a `rememberStyle(in:)`; los tests usan sus propias preferencias.
- Un enlace externo pasa siempre por `linkToOpen`, que enseña la dirección y pregunta. `LinkTarget` solo admite http, https, mailto y tel.
- El campo de búsqueda convive con los menús: ⌘Z actúa sobre él si tiene el cursor (`isTyping`).
- El idioma lo lleva `LanguageSettings`: el elegido en la app, el principal del dispositivo o inglés. Usa `L`, no `Text("…")` a secas.
- La app tiene un nombre en cada idioma («PDF Ease» en inglés): en pantalla, `L("PDF Simple")`. Las carpetas, el ejecutable y el `.app` se llaman siempre `PDF Simple`: en el Mac, el Finder solo traduce el nombre si coinciden.
- Del chino solo está el tradicional (`zh-Hant`): el simplificado se ve en inglés. Para reconocer texto cuenta la escritura, no solo el idioma (`TextRecognizer.languages`).
- El idioma puede cambiar con la app abierta: no guardes un texto de `L` en un `static let` ni fuera de una vista sin rehacerlo al cambiar.
- Una orden puede llegar con otro cambio en marcha: antes de guardar, aplicar lo escrito o cerrar, espera con `finishChange()`. Para saber si se puede cerrar, `isUnresolved`.
- Un diálogo borra su petición al cerrarse, antes de ejecutar tareas del botón: pasa los datos al botón.

## Particularidades de iPhone y iPad

- `Platform`, `OptionPicker`, `sheetBody` y las órdenes `choose…` existen en `Mac/` y en `iOS/` con el mismo nombre: si cambias una, cambia la otra.
- Los archivos elegidos necesitan permiso: lee con `FileAccess.read` y escribe dentro de `withChosenFolder`.
- Los selectores se abren con `Chooser`, que espera a que se cierre el menú o la hoja anterior.
- Un aviso no aparece desde debajo de una hoja: cada pantalla lleva su `ModelAlerts`.
- Las hojas usan `sheetBody` (opaca y ajustada a su contenido) y terminan en `SheetActions`. Las barras sobre la página llevan `floatingBar`: sin borde ni sombra no se ven sobre papel blanco.
- Product > Archive de Xcode solo archiva el ejecutable suelto: el archivo que se puede validar lo crea `make-appstore.sh ios archivo`, con el identificador de la tienda (`com.angelf.pdfsimple`).
- SwiftPM anota mal la versión del SDK; `make-ios-app.sh` la corrige con `vtool` o iOS usa el diseño antiguo.
- Los tests son los mismos en Mac e iOS: lo propio de una plataforma va dentro de `#if os(…)`. Los táctiles (`TouchTests`) van en serie, dentro de `TouchInterface`.
- No ejecutes a la vez los tests del Mac y los del simulador: con el equipo saturado fallan las esperas de la interfaz.

## Convenciones

- Todo texto que se ve va en español dentro de `L("…")`; ese texto es la clave. Tradúcelo en los 18 `Resources/Localization/*.lproj/Localizable.strings`: `LanguageTests` falla si falta o sobra alguno. Identificadores del código en inglés.
- No compongas frases uniendo trozos traducidos ni metas nombres con género o caso en un hueco: escribe frases enteras.
- Si la app empieza a usar datos, permisos o red, actualiza `PrivacyInfo.xcprivacy`, `AppStore.entitlements`, `docs/privacidad.md` y la política de la web (`tools/pdf-privacy` en `Sh909.github.io`, 19 idiomas).
- Traduce según el sitio donde sale el texto y con el término que use Apple en ese idioma (`.loctable` de AppKit, PDFKit y Vista Previa). Ojo con lo ambiguo: «marcar» no es «mostrar», y en japonés y coreano «3 páginas» no puede leerse «página 3».
- En polaco, checo y rumano, los números van fuera de la frase («Usuń strony (5)») para no depender del plural.
- Sin `try!` ni desempaquetados forzados fuera de los tests.
- Cada operación de edición tiene un test que guarda, vuelve a abrir la copia y comprueba el resultado.
- Una fase está terminada cuando se cumplen sus criterios de `GUIA.md`, no cuando compila.
