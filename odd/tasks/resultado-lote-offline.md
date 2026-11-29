# Resultado de lote por sincronización
Backend repo: backend-sigat, branch feature/sprint4-backend-especie-inicio-planificacion. Mobile: movil-frontend-sigat, branch feature/sprint4-tecnico. Delivery: no commit, push or PR. Runners: pytest (backend), flutter test (mobile).

## Specs
S1. "Resultado de la planificación por lote (coordina con Andrés, del equipo Agrónomo)."
S2. El resultado informado sin conexión desde el móvil debe aplicarse en el servidor por sincronización, con la misma idempotencia y reglas que el POST en línea.
S3. "no hagas cosas de mas"; "trabaja solo con frontend" no aplica a este punto: el humano autorizó tocar backend en la rama del Sprint 4.
S4. No tocar el esquema de lectura para especie: pendiente de la respuesta de Yessyth.

## Tasks
- T1 S1,S2: `aplicar_resultado_lote` en backend; hecho; 81 pruebas del módulo y 361 (mod+unit) en verde; sin commit.
- T2 S1,S2: envío del resultado encolado desde móvil; hecho; `PlanningLot.syncId` conserva `plal_sync_id`, el botón guarda sin red y `push` envía la entidad `planificacion_lote`; sin commit aún.

## Log
L1. "OK, entonces no se si podrias tocar la parte del backend tambien para resolver ese punto y la parte del frontend tambien si te refieres a que hay que cambiar ese contrato de /yo/inicio Aunque quiero que tengas en cuenta que la parte del backend entra dentro de la rama feature/sprint4... Creo que es, no de develop directamente... Entonces antes de verificar los controles de calidad y de hacer las pruebas pertinentes me parece que hay que hacer esas cosas que se mencionaban de cubrir en este sprint"
L2. Contrato móvil ya sincronizado con el backend (JSON idéntico). Especie bloqueada: `lectura_trampa` no tiene columna de especie; el humano eligió esperar a Yessyth y no tocar el esquema.
L3. Backend T1 implementado en la rama del Sprint 4 (`feature/sprint4-backend-especie-inicio-planificacion`), no en develop. Nuevo método `lote_por_sync_id` en el repositorio. Sin cambios de esquema. Subagentes sin cuota; trabajo en línea del padre. T2 necesita llevar identidad de planificación a la cola del móvil.
