# Publicar PDF Simple en la App Store

La app está preparada, pero no hay nada subido. Aquí está lo que falta, en orden. Las pantallas de Apple cambian: si algo no coincide, manda lo que diga App Store Connect.

## Qué hay preparado

| Qué | Dónde |
|---|---|
| Paquetes de Mac (`.pkg`) y de iPhone y iPad (`.ipa`) | `scripts/make-appstore.sh`, en `build/appstore` |
| Sandbox del Mac: solo archivos elegidos e impresión | `Resources/AppStore.entitlements` |
| Manifiesto de privacidad | `Resources/PrivacyInfo.xcprivacy` |
| Política de privacidad, enlazada desde la app | `docs/privacidad.md` |
| Política de privacidad en la web, en 19 idiomas, enlazada desde la ficha | `https://sh909.github.io/pdf-simple/privacy.html`; textos en `tools/pdf-privacy` del repositorio de la web |
| 25 fichas: los 19 idiomas de la app y las variantes de Brasil, México, Canadá (inglés y francés), Reino Unido y Australia (también para Nueva Zelanda) | `AppStore/metadata` |
| Notas para la revisión | `AppStore/notas-revision.txt` |
| Capturas de las 25 fichas, 8 por dispositivo (las de Canadá en inglés son las de Estados Unidos) | `build/appstore/capturas` (fuera de git) |

## 1. Decisiones

- **Identificador.** `com.angelf.pdfsimple`, el mismo en Mac, iPhone y iPad: así es una sola compra. No se puede cambiar una vez publicada. Lo pone `make-appstore.sh`; la app de GitHub conserva `local.pdfsimple.app`.
  - Por eso la app de la tienda no comparte firma guardada ni preferencias con la de GitHub, y las dos pueden convivir.
- **Nombre.** El de la ficha es más largo que el de la app («PDF Simple: Editar y Firmar»), para que aparezca al buscar «editar PDF». «Simple» se adapta a cada idioma («PDF Ease», «PDF Leicht», «シンプルPDF»…). Es el mismo nombre que se ve en el dispositivo (`InfoPlist.strings` y `L("PDF Simple")`): si cambias uno, cambia los dos. Si está ocupado, solo se sabe al crear la ficha: cambia lo que va detrás de los dos puntos.
- **Precio** y países.
- **Nombre del vendedor.** Con una cuenta individual, la tienda enseña tu nombre legal.

## 2. Cuenta y certificados

1. Inscríbete en el [Apple Developer Program](https://developer.apple.com/programs/) (de pago, anual). El perfil actual del iPhone no sirve para la tienda.
2. En [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources), crea:
   - el identificador de la app, sin servicios extra;
   - los certificados **Apple Distribution** y **Mac Installer Distribution**;
   - dos perfiles **App Store Connect**: uno de iOS y otro de Mac.
3. En App Store Connect, acepta los contratos. Para vender en la Unión Europea hay que declarar si eres comerciante; si lo eres, la tienda enseña tus datos de contacto.

## 3. Ficha en App Store Connect

1. Publica antes la política de privacidad: `docs/privacidad.md` debe estar en la rama `main` de GitHub y las direcciones de `metadata/*/privacy_url.txt` deben abrirse. Cuando la app esté en la tienda, pon `PDF_PUBLISHED = True` en `tools/build.py` de la web y ejecútalo.
2. Crea la app con las plataformas iOS y macOS. Categoría: Productividad.
3. Copia los textos de `AppStore/metadata`. Una carpeta por idioma, con los nombres de fastlane.
   - Si los cambias: nombre y subtítulo, 30 caracteres; texto promocional, 170; palabras clave, 100 bytes (una letra griega ocupa 2; una japonesa o coreana, 3).
   - En las palabras clave, comas sin espacios y nada que ya esté en el nombre o el subtítulo. Solo funciones que la app tiene: no escanea con la cámara, no convierte a Word y no firma con certificado.
4. Sube las capturas. En la pantalla de iPhone de 6,9 pulgadas, `iphone-*.jpg`; en la de iPad de 13, `ipad-*.jpg`; en Mac, `mac-*.jpg`. El número de cada archivo es su orden en la ficha.
5. **Privacidad de la app:** «No se recopilan datos».
6. **Clasificación por edades:** responde que no a todo. La app no tiene contenido propio, navegador ni chat.
7. Pega `AppStore/notas-revision.txt` en las notas para la revisión.

## 4. Cifrado

App Store Connect preguntará por el cifrado con cada paquete. **La declaración es tuya**; estos son los datos:

- La app protege y abre PDF con contraseña con AES y otros algoritmos estándar, incluidos en qpdf y PDFium. No usa los de Apple ni ninguno propio, y no cifra comunicaciones.
- Corresponde a «algoritmos de cifrado estándar en lugar de, o además de, los del sistema de Apple».
- Con esa respuesta, Apple puede pedir la declaración francesa de cifrado para vender en Francia. Si no la tienes, puedes quitar Francia de los países al principio.
- Por eso `Info.plist` no lleva `ITSAppUsesNonExemptEncryption`. Cuando Apple te confirme la respuesta, puedes añadirla para que no vuelva a preguntar.

Más información: [cumplimiento de exportación](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/).

## 5. Crear y subir los paquetes

```sh
scripts/make-appstore.sh mac  mac.provisionprofile
scripts/make-appstore.sh ios  ios.mobileprovision
```

Sin perfil hacen un ensayo: todo menos la firma de distribución. Sube los dos paquetes con [Transporter](https://apps.apple.com/app/transporter/id1450874784), que los comprueba antes de enviarlos. Cada subida necesita un `CFBundleVersion` mayor que la anterior, en los dos `Info.plist`.

**Con Xcode, sin crear perfiles a mano.** No uses Product > Archive: al ser un paquete de Swift, solo archiva el ejecutable suelto, y Xcode no deja validarlo. Este script crea el archivo completo:

```sh
scripts/make-appstore.sh ios archivo
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -exportArchive \
  -archivePath build/appstore/ios/*.xcarchive -exportPath build/appstore/ios/subida \
  -exportOptionsPlist AppStore/subir.plist
```

La segunda orden **sube la compilación a App Store Connect**, pero no la envía a revisión. Usa la cuenta abierta en Xcode, que pone la firma de distribución y el perfil. Termina con «Upload succeeded». Para el Mac, cambia `ios` por `mac`. Después, espera a que Apple la procese y elígela en la ficha de cada plataforma.

El identificador debe coincidir con el de la ficha. Si hay varios certificados «Apple Development» en el llavero, indica cuál usar con `IDENTIDAD="nombre completo"` delante del script.

También se puede subir con el Organizador: `open build/appstore/ios/*.xcarchive` y **Distribute App**. No cambies el nombre del archivo ni lo reutilices: Xcode recuerda por la ruta si es de Mac o de iOS, y si los confunde pide `embedded.mobileprovision` a la app de Mac o rechaza la firma de la de iPhone. Si ocurre, cierra Xcode y vuelve a abrirlo.

Guarda las carpetas `.dSYM` de `build/appstore`: sirven para leer los informes de cierres de esa versión.

## 6. Antes de enviar a revisión

- [ ] Probar los dos paquetes con TestFlight, en un Mac, un iPhone y un iPad de verdad.
- [ ] Abrir, editar, censurar, guardar, imprimir y reconocer texto.
- [ ] Abrir el enlace de la política de privacidad desde «Acerca de».
- [ ] Que alguien que hable cada idioma lea su ficha, o publicar primero los que puedas revisar.
- [ ] Elegir publicación manual, para decidir el día.
