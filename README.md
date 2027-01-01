<p align="center"><img src="docs/icono.png" width="128" alt="Icono de PDF Simple"></p>

<h1 align="center">PDF Simple</h1>

<p align="center">Editor de PDF nativo para Mac, iPhone y iPad: cambia el texto y las imágenes de verdad, sin subir nada a internet.<br>
<em>Native macOS, iPhone and iPad PDF editor that really edits text and images, fully offline. <a href="#english">English summary</a></em></p>

![PDF Simple con una línea de texto seleccionada](docs/captura.png)

## Qué hace

- **Texto:** editar, mover, borrar y añadir líneas; cambiar fuente, tamaño, color, negrita y cursiva.
- **Imágenes:** añadir, mover, cambiar de tamaño, reemplazar y borrar (PNG y JPEG).
- **Páginas:** reordenar, girar y borrar, una o varias a la vez.
- **Archivos:** unir varios PDF, extraer páginas y dividir un PDF en varios.
- **Crear un PDF con fotos,** una por página, sin el lugar donde se hicieron.
- **Anotar:** resaltar, subrayar y tachar texto, y poner notas que otros programas también leen.
- **Duplicar** textos, imágenes, formas, sellos y notas con ⌘D.
- **Contenido agrupado:** cambia, mueve o borra un texto o una imagen de un grupo directamente, o desagrúpalo entero.
- **Texto vertical japonés:** edita, mueve, busca y añade columnas. También puedes escribir en japonés, chino y coreano.
- **Dibujar** flechas, líneas, rectángulos, óvalos y trazos a mano, y poner **sellos** como «Aprobado» o con tu texto y la fecha.
- **Censurar** texto o zonas: lo que hay debajo del recuadro negro se elimina del archivo, no solo se tapa.
- **Rellenar formularios:** escribir en los campos, marcar casillas y elegir opciones.
- **Reducir** el tamaño de la copia y **protegerla** con contraseña (AES de 256 bits).
- **Firmar** con tu firma manuscrita, dibujada o sacada de una foto.
- **Reconocer el texto** de los escaneados (OCR) para buscarlo, copiarlo y resaltarlo, sin conexión. El texto vertical necesita macOS 26 o iOS 26.
- **Leer** sin editar: una o dos páginas, también de derecha a izquierda, con índice y enlaces.
- **Imprimir** el PDF entero o las páginas que elijas, con sus marcas y campos rellenos.
- **Buscar** texto en todo el documento, sin distinguir mayúsculas ni acentos.
- **Deshacer y rehacer** todos los cambios, y uso con teclado.
- **Recuperar los cambios** sin guardar si la app se cierra de golpe.
- PDF con contraseña, y avisos para los firmados y los escaneados.
- **19 idiomas:** español, inglés, portugués, italiano, francés, alemán, griego, neerlandés, danés, noruego, sueco, finés, polaco, checo, rumano, japonés, coreano, chino tradicional y vietnamita. Usa el de tu dispositivo (si no está, inglés) o el que elijas en la app.

## En qué se diferencia

- **El original nunca se modifica.** Siempre se guarda una copia.
- **Edita el contenido real del PDF.** No tapa el texto con rectángulos blancos ni convierte la página en una imagen.
- **Lo borrado desaparece.** El texto eliminado no se puede extraer de la copia.
- **Todo ocurre en tu dispositivo.** Sin conexión, cuentas ni telemetría. [Política de privacidad](docs/privacidad.md).

## Instalación

1. Descarga `PDF-Simple-1.13.6.zip` desde [la última versión](https://github.com/Sh909/pdf-simple/releases/latest) y ábrelo.
2. Arrastra **PDF Simple** a la carpeta Aplicaciones y ábrela.
3. macOS avisará de que no puede verificarla, porque no está notarizada por Apple. Ve a **Ajustes del Sistema › Privacidad y seguridad** y pulsa **Abrir igualmente**. Solo hace falta la primera vez.

Requiere macOS 14 o posterior.

### Compilarla

Necesitas las Command Line Tools con Swift 6 (`xcode-select --install`) y [CMake](https://cmake.org) (`brew install cmake`). No hace falta Xcode.

```sh
git clone https://github.com/Sh909/pdf-simple.git
cd pdf-simple
scripts/make-app.sh
open build
```

El script descarga PDFium, compila qpdf y crea `build/PDF Simple.app` para Apple Silicon e Intel. Solo se ha probado en Apple Silicon con macOS 27.

### En iPhone y iPad

Tiene las mismas funciones, adaptadas al tacto: un toque selecciona, otro sobre lo mismo edita, y lo seleccionado se mueve arrastrándolo. Requiere iOS o iPadOS 17.

No está en la App Store: hay que compilarla con Xcode instalado.

```sh
scripts/make-ios-app.sh                              # para el simulador
scripts/make-ios-app.sh dispositivo mi.mobileprovision   # firmada para tu iPhone o iPad
```

Para instalarla en un dispositivo necesitas un perfil de Apple que lo incluya. Solo se ha probado en el simulador, con iOS 27.

## Límites conocidos

- Se edita por líneas: el párrafo no se recoloca al alargar una.
- El texto de una página escaneada se puede reconocer y buscar, pero no editar: sigue siendo una imagen.
- Al cambiar una parte de un grupo, su contenido queda desagrupado. Algunos grupos con transparencias no se pueden abrir.
- Los subrayados y fondos no se mueven con el texto.
- Al reducir, las imágenes en blanco y negro puro, JPEG 2000 o de paleta se quedan como están.
- La firma es una imagen: no es una firma digital con certificado.
- Las marcas no se mueven con el texto si después lo editas o lo mueves.
- En los formularios, no recalcula los campos con fórmulas (avisa) ni crea campos nuevos.
- La censura actúa sobre la página en la que la aplicas: revisa si el mismo dato está en otras páginas, los marcadores, el título o los archivos adjuntos. No es una herramienta certificada.
- Al imprimir no se dibujan las anotaciones de otros programas que no traen su propio dibujo.

## Cómo funciona

[PDFium](https://pdfium.googlesource.com/pdfium/) muestra las páginas y localiza cada elemento; [qpdf](https://qpdf.org) cambia solo la instrucción afectada y deja igual el resto. La interfaz está hecha con SwiftUI, con AppKit en el Mac y UIKit en iPhone y iPad.

- [GUIA.md](GUIA.md): diseño, decisiones técnicas y resultados de cada fase.
- [CLAUDE.md](CLAUDE.md): reglas del proyecto. Se ha desarrollado con [Claude Code](https://claude.com/claude-code).
- `scripts/test-parallel.sh` ejecuta los tests en el Mac y `scripts/test-ios.sh`, en un simulador de iPhone y otro de iPad.

## English

PDF Simple is a free, native PDF editor for macOS 14+ written in Swift (SwiftUI and AppKit), using PDFium for rendering and qpdf for editing. It edits, moves, adds and deletes real text and images inside the PDF, changes fonts, sizes and colors, reorders, rotates or deletes pages, merges, splits or extracts PDFs, creates PDFs from photos, offers a reading mode with outline, links and two-page or right-to-left layouts, searches text, prints, redacts text and areas by actually removing them, highlights, adds notes, draws arrows, shapes and freehand strokes, adds stamps, duplicates elements, edits and adds vertical Japanese text, places your handwritten signature and recovers unsaved changes after a crash. The original file is never modified, deleted text cannot be recovered from the saved copy, and everything runs locally. The interface follows your device language (English if unsupported) or the one you pick in the app: English, Spanish, Portuguese, Italian, French, German, Greek, Dutch, Danish, Norwegian, Swedish, Finnish, Polish, Czech, Romanian, Japanese or Korean. [Download the latest release](https://github.com/Sh909/pdf-simple/releases/latest); it is not notarized, so the first time allow it in System Settings › Privacy & Security. To build it yourself, install the Command Line Tools and CMake, then run `scripts/make-app.sh`. The iPhone and iPad version (iOS 17+) has the same features and must be built from source with `scripts/make-ios-app.sh`; so far it has only been tested in the simulator.

## Licencia

PDF Simple se publica con la [licencia MIT](LICENSE).

PDFium, qpdf, libjpeg-turbo y las fuentes Liberation conservan sus propias licencias, que se incluyen en la app (menú «Acerca de PDF Simple»).
