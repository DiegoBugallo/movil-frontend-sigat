# Base cifrada y pruebas Sprint 4
Branch: feature/sprint4-tecnico; delivery: no push; runner: Flutter.

## Specs
S1. "Pasar el guardado de la app a SQLite cifrado: cola, paquete y datos para usar sin conexión."
S2. "Pruebas de aceptación: 8 trampas en modo avión, cierre forzado sin perder datos, reenvío sin duplicar, registro tardío, MTD igual al manual y trampa fuera de lote."
S3. "Contrato y calidad en verde."
S4. "no hagas cosas de mas"; "trabaja solo con frontend"; "no quiero que hagas ningun commit, ni push ni pull request".

## Tasks
- T1 S1,S4: integrada y verificada por el padre en este checkout; suite completa 211 pruebas en verde, 31 pruebas clave en verde, formato y análisis sin errores; sin commit.
- T2 S2,S3,S4: pruebas de aceptación en dispositivo y contrato contra servidor; bloqueado por falta de dispositivo, backend con especie y verificación independiente; sin commit.

## Log
L1. OK, entonces yo creo que como me queda pocos creditos podrias usar un modelo que no gaste tantos creditos que se podria usar para hacer esta tarea de la base de datos cifrada y las pruebas, por favor?
L2. Stash contiene prototipo anterior (6c038c2) pero no debe aplicarse completo: cola y repositorio cambiaron con la fusión. Conservar stash y cambios preexistentes, incluidos odd/tasks/integracion-sprint4.md. Revisión native previa bloqueada; no manipular su autoridad. Sin commit/push/PR.
L3. Integración cifrada aplicada al árbol por el escritor: cola, paquete, cachés, catálogo y fecha de sync; pruebas locales 211 en verde, formato y análisis limpios. El verificador independiente falló por cuota sin emitir veredicto; no se reintenta sin que el humano confirme disponibilidad y lo pida. S2 no se cubre con pruebas de host: no hay 8 trampas en modo avión ni cierre forzado reales, ni MTD por especie en backend. S3 queda parcial: 110 avisos informativos de análisis y contrato móvil desactualizado en /yo/inicio.
L4. Verificación del padre: la primera ejecución falló al cargar porque .dart_tool no tenía resuelto sqlite3 ("Database isn't a type"); tras flutter pub get, 31 pruebas clave y la suite completa (211) pasaron con exit 0. Sigue siendo verificación del mismo agente, no revisión independiente: el verificador falló por cuota sin veredicto. Formato y análisis reportados por el escritor.
