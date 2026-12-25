# Repisa

Organizador de los iconos de la barra de menús. Si una app cambia el texto de su único icono, conserva su ficha y su balda. Repisa abre un panel de cristal bajo su icono (o con **⌥⌘B**, que se puede cambiar) donde los iconos de las apps están agrupados en "baldas" que tú defines. Al pulsar uno se abre su menú real y la repisa se queda abierta debajo.

- **Grupos:** se clasifican solos la primera vez (Monitores, Comunicación, Productividad, Nube, Seguridad, Música, Mis apps, Otras). Después se pueden renombrar (doble clic en el título), cambiar de icono y de color, ordenar por nombre, subir, bajar o borrar. Al borrar un grupo, sus iconos pasan a «Otras» (o a otro grupo, si se borra ese) y «Deshacer» lo recupera entero. Un grupo renombrado conserva su color y sigue recibiendo los iconos nuevos de su clase.
- **Plegar.** La flecha de cada cabecera pliega el grupo y deja a la vista sus iconos en miniatura. Desde los ajustes del panel se pliegan o despliegan todos. La búsqueda también mira dentro de los plegados.
- **Ordenar.** Arrastra un icono hacia la mitad izquierda o derecha de otro. La línea de inserción marca dónde quedará y el contorno señala la balda de destino. También puedes soltarlo en una balda vacía o crear una nueva.
- **Buscar y abrir.** Pulsa ⌥⌘B y escribe. La búsqueda no distingue tildes ni mayúsculas, admite varias palabras y también encuentra por el nombre del grupo. El primer resultado queda seleccionado, ↑ y ↓ cambian de fila, ← y → de icono (mientras se escribe, ← y → mueven el cursor del texto) e Intro abre su menú. La zona de resultados conserva su altura durante la búsqueda. En «Añadir» el buscador cuenta los candidatos encontrados. Escape vuelve desde «Añadir» o «Gestionar» y cierra el panel desde la vista principal.
- **Quitar y deshacer.** El menú contextual de cada icono permite quitarlo de su balda. «Deshacer» (o ⌘Z), durante 8 segundos, lo devuelve a la misma posición. También puedes recuperarlo más adelante con ＋.
- **Atajo.** Ajustes del panel → «Cambiar atajo…» y pulsa la combinación nueva: al menos dos modificadores con otra tecla, o una tecla de función.
- **Más en el menú contextual.** «Mostrar en el Finder» y «Salir de…» actúan sobre la app del icono. Una app cerrada se ve atenuada. Si una app se abre o se cierra con el panel abierto, la lista se actualiza sola.
- **Sin nombres.** Con «Mostrar nombres» desactivado caben seis iconos por fila en vez de cuatro.
- **Añadir a un grupo (＋ en la cabecera de cada grupo):** buscador con todas las apps abiertas, sin procesos auxiliares (Helper, Agent…).
  - **Con icono:** cada icono por separado (por ejemplo CPU, RAM y GPU de Stats), con su estado («en la barra», «en la repisa» o «sin icono ahora»). Si ya está en otro grupo, el botón pasa a «Mover aquí».
  - **Sin icono ahora:** apps que no muestran icono en este momento, como Esquinas con el icono desactivado. Al añadirlas quedan en el grupo como la app, y Repisa la reabre para que vuelva a mostrar su icono. En cuanto aparece, la entrada se sustituye por el icono real.
  - **Al pulsar en el panel un icono que ahora no existe:** Repisa reabre la app; si aparece su icono, lo despliega y abre su menú. Si la app no tiene icono, se abre la app.
- **Datos en vivo.** Mientras el panel está abierto, las fichas Mini de CPU, GPU y RAM de Stats muestran porcentajes incluso con la barra recogida. Con Grabación de pantalla, Repisa muestra el dibujo original de los indicadores visibles. Cuando falta el dibujo de uno de esos tres medidores, Repisa lee su uso directamente de macOS cada segundo. La ayuda de la ficha identifica esas mediciones. Para ver el dibujo original de los demás indicadores ocultos, activa «Desplegar los ocultos para verlos en vivo». Un reloj identifica la última lectura disponible.
- **Monitores externos en macOS 27.** Al conectar un monitor, Repisa retira sus separadores de la barra compartida por las pantallas. El panel se abre bajo el icono de Repisa en la pantalla donde lo pulsas. Con ⌥⌘B se abre en la pantalla del puntero. «Visibilidad de las apps…» abre Ajustes del Sistema → Barra de menús. Allí la visibilidad se guarda por aplicación y se aplica a todas las pantallas. Para conservar un solo widget de una app como Stats, selecciona los widgets en los ajustes de esa app. Las fichas guardadas siguen en sus baldas y los medidores Mini de CPU, GPU y RAM tienen lectura propia. Al volver al portátil solo, Repisa recupera la preferencia de ocultación con el separador.
- **Gestionar iconos con el separador** (botón del pie del panel, o clic derecho en un icono): lista con buscador de todas las apps con icono en la barra, también las que ahora no se ven. Cada fila tiene un selector **Barra | Repisa**, y al cambiarlo Repisa mueve el icono por ti al otro lado de la línea ┃, simulando un ⌘ + arrastrar (el cursor salta un instante y vuelve a su sitio). Si mandas algo a la repisa, la ocultación se activa sola.
- **Ocultar en la barra con el separador:** los iconos a la izquierda de la línea ┃ se ocultan. También se pueden colocar a mano con ⌘ + arrastrar. Siguen accesibles desde el panel, con su estado en la ayuda al pasar el puntero. Repisa intenta abrir el menú por Accesibilidad. Si macOS ha retirado ese icono y la aplicación necesita su posición en la barra, la despliega temporalmente. Bisagra puede mostrar su menú directamente desde la ficha, incluso con la barra recogida.

Atajos sobre el icono de Repisa:
- **Clic:** alterna entre abrir y cerrar el panel.
- **⌥-clic:** alterna el panel en el modo compacto. Con el separador, muestra u oculta un momento los iconos ocultos.
- **Clic derecho:** menú rápido.

## Compilar e instalar

```sh
./build.sh install
```

Solo necesita las Command Line Tools. No se usan las macros de SwiftUI (`@State`) porque no vienen en las Command Line Tools; el estado de la interfaz vive en `Store`. Requiere macOS 14 o posterior. En macOS 26 o posterior el panel usa Liquid Glass.

Permisos: **Accesibilidad** (imprescindible) y **Grabación de pantalla** (para los datos en vivo).

Accesibilidad (Ajustes del Sistema → Privacidad y seguridad → Accesibilidad → Repisa), para leer los iconos de la barra y abrir sus menús. Se firma con el certificado local «SnapAnswer Local Signing» para que el permiso se conserve al recompilar.

`./build.sh check` pasa las pruebas del modelo (baldas, búsqueda, deshacer, selección y atajo) sin tocar la app ni sus preferencias.

## Cómo funciona (y los límites de macOS 27)

- **AXPress y menús:** si el icono abre un menú, la app queda ocupada mostrándolo y AX responde «no se pudo completar». Eso cuenta como éxito, porque simular además un clic lo volvería a cerrar.
- **Volver a ocultar tras abrir un icono oculto:** se considera que el menú sigue abierto si la app tiene una ventana de menú o flotante, o un panel pegado bajo la barra. Se ignoran las ventanas de nivel muy alto o diminutas, como las esquinas de Esquinas.
- **Lectura:** cada app expone sus iconos como `AXMenuBarItem` en su `AXExtrasMenuBar`, con posición, una descripción (`AXHelp`/`AXTitle`) y la acción `AXPress`. El escaneo recorre todas las apps en paralelo (~0,3 s) y solo se hace al abrir el panel.
- **Iconos del sistema** (reloj, batería, Centro de control…): en macOS 27 son contenedores de `MenuBarAgent` sin acciones, así que no se gestionan y siempre están visibles.
- **Imágenes en vivo:** macOS 27 dibuja toda la barra en una sola ventana del sistema, así que no se puede capturar cada icono por separado. `LiveMirror` captura una vez por segundo solo la franja de la barra (ScreenCaptureKit, excluyendo las ventanas de Repisa) y recorta cada icono con su posición de accesibilidad. Los iconos se alinean desde la derecha igual en todas las pantallas, así que, si uno cae detrás del notch o no cabe, se recorta de la pantalla más ancha. Si un recorte sale vacío (icono oculto o tapado), se muestra el icono de la app.
- **Ocultación con separadores** (portátil sin monitor externo o versiones anteriores a macOS 27): cada pantalla reparte su barra por separado, así que en un monitor de 2560 px hace falta mucho más empuje (~1.600 pt) que en el portátil para echar los iconos ocultos. macOS descarta cualquier elemento que pase de la mitad del ancho de cada pantalla (en el portátil, a partir de unos 850 pt), así que ningún elemento solo puede empujar tanto. Por eso el orden en la barra es `[ocultos] [empujador 2] [empujador 1] ┃ [icono de Repisa] [visibles]`:
  - Al ocultar, el separador y los dos empujadores (en blanco) crecen hasta ~790 pt cada uno, ~2.370 pt en total. Los iconos a su izquierda van al menú « nativo en todas las pantallas. El icono de Repisa nunca cambia de tamaño, así que se ve también en la barra del portátil.
  - Mientras ocupan el hueco están desactivados: pulsar el espacio vacío de la barra no hace nada. Pero macOS 27 dibuja una cápsula de resalte al pulsar cualquier elemento de la barra, y eso no se puede desactivar desde la app (probado con el botón desactivado, oculto, sin acción y con una vista propia). Por eso, en los monitores, pulsar ese hueco muestra una barra resaltada larga. En el portátil no se ven, porque no caben y macOS los manda al «.
  - Con la barra desplegada, los empujadores se quitan (`isVisible = false`): aunque midan 1 pt, macOS añade su margen (~30 pt de hueco). Al volver a ponerlos, macOS los recuerda en su sitio.
  - **Animación:** el ancho cambia poco a poco (~0,35 s, con suavizado). En los monitores, macOS desliza los iconos. En el portátil, donde salen del «, van apareciendo y desplazándose a medida que se libera espacio. Los cambios que necesitan posiciones estables (escaneos, mover o abrir un icono oculto) se hacen sin animación.
  - **Posición de los separadores:** macOS recuerda su orden. Al abrir y cerrar fichas, Repisa solo cambia su anchura y visibilidad. La orden de diagnóstico `arrange` permite realinearlos explícitamente.
  - **Portátil con notch.** Si en todas las pantallas el espacio a la derecha del notch es menor o igual que el ancho de un espaciador, Repisa conserva el ancho máximo al recoger la barra. El espaciador entero queda fuera y el indicador del micrófono tiene sitio junto a los iconos visibles. Cambiar de app o encender el micrófono conserva ese ancho.
  - **Ajuste a los menús:** con todo a ~790 pt, en un monitor de 2560 pt solo cabe uno de los elementos en blanco; el siguiente se va al « y macOS dibuja la flecha « (y el indicador del micrófono) donde acaba el último que cabe, en mitad de la barra (detrás de la isla de Vorssaint, por ejemplo). Por eso, al ocultar, al cambiar de app activa y al cambiar de pantallas, Repisa mide el hueco entre los menús y el último elemento que cabe, y ajusta el ancho de los que no caben para llenarlo dejando 24 pt (macOS exige ≥ ~15 pt tras los menús y un icono necesita ≥ ~41, así que no cabe nada: ni la flecha « ni un icono oculto). Mientras alguna app usa el micrófono (Core Audio avisa: `MicMonitor`), se dejan 130 pt: su cápsula naranja se dibuja pegada a la izquierda de lo último que cabe y, si no tiene sitio, empuja el separador al « y aparece en medio junto a la flecha. Con sitio queda junto a los menús; en algunas pantallas macOS le añade la flecha al lado, y eso no se puede evitar. En macOS 27 cada pantalla muestra los menús de su propia app (la de la ventana de delante en esa pantalla), así que se usan los más largos de las pantallas anchas. AX da las posiciones de la barra de la pantalla de la app activa: si está en una más estrecha (el portátil), no se ve qué cabe en las anchas. Por eso Repisa guarda los anchos que funcionaron (entre sesiones, por configuración de pantallas), los reaplica al ocultar y, sin poder medir, los corrige por cálculo según cuánto hayan cambiado los menús y los iconos visibles. Con iconos ocultos, la flecha « de macOS sigue existiendo; con este ajuste aparece pegada a los menús (junto al micrófono, si está en uso), no en medio. Un elemento más ancho que la mitad de una pantalla no se manda al «: macOS lo quita de esa barra y el resto se recoloca como si no existiera.
  - Las flechas « que aparecen a veces son el menú de desbordamiento del propio macOS, no de Repisa; ninguna app puede quitarlo.
- **Depuración:** `local.repisa.debug` (notificación distribuida) acepta `expand`, `collapse`, `arrange`, `recreate` o `separador,icono` (anchos en pt) para probar los límites de macOS.
- **Mover iconos:** en macOS 27 la barra ignora el ⌘ + arrastrar sintético (el del usuario sí funciona). Repisa lo intenta y, si el icono no cambia de lado, mantiene la barra desplegada, pide hacerlo a mano y lo da por hecho en cuanto el icono cruza ┃. El intento automático se hace con un ⌘ + arrastrar sintético, siempre en la barra de la pantalla más ancha, donde caben todos. AX puede dar posiciones de otra pantalla, y los iconos se alinean desde la derecha igual en todas. Durante el arrastre, los clics fuera del panel no lo cierran.
- **Menú « de macOS 27:** si un icono no cabe en la barra de alguna pantalla (normalmente la del portátil, por el notch), macOS lo manda a su menú «. Desde ahí no se expone a otras apps: no se puede mover ni abrir desde fuera. Guardar otros iconos en la repisa le hace sitio.
- **Iconos nuevos con la barra llena:** macOS puede colocarlos directamente en el «. En ese caso, ⌥⌘B abre el panel igualmente.

## Consumo

| Situación | CPU | Memoria |
|---|---|---|
| Panel cerrado, sin ocultar iconos | ~0 % | ~20 MB |
| Panel cerrado, ocultando iconos | ~0 % | ~45 MB (memoria gráfica que el sistema reserva para el separador ancho en cada pantalla) |
| Panel abierto, con datos en vivo | ~1,5 % | ~45 MB |

No hay temporizadores ni sondeo con el panel cerrado. Al cerrarlo se liberan la ventana y la interfaz. Se conserva en memoria la última lectura de los indicadores para identificar los datos anteriores al volver a abrir. Los iconos de las apps se guardan reducidos a 80 px y sin su margen transparente, para que todos midan lo mismo y se apoyen en la balda.

## Iconos en vivo: cómo se limpian

Cada recorte trae el fondo de la barra, que es translúcido y deja ver el fondo de pantalla. `LiveMirror.extractGlyph` modela ese fondo por píxel, interpolando los cuatro bordes del recorte, calcula la opacidad de cada píxel por su distancia al fondo y recupera su color original. Si el icono es monocromo (texto, gráficos) se marca como plantilla y se dibuja con el color del tema, así que encaja en modo claro y oscuro. Si es de color, conserva sus colores. Se captura preferentemente desde una pantalla Retina en la que el icono se vea entero, para que salga nítido.

## Diagnóstico

```sh
log stream --level debug --predicate 'subsystem == "local.repisa"'
```
