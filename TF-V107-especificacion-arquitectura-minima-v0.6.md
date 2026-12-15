# Especificación focalizada de cierre documental

**Proyecto:** Trend Follower EA  
**Documento:** `TF-V107-especificacion-arquitectura-minima-v0.6.md`  
**Versión:** V0.6  
**Fecha:** 2026-12-15  
**Estado:** candidata a auditoría independiente; no aprobada para programación  
**Base:** V0.5, commit `7f1f1f6`  
**Históricos conservados:** V0.3, V0.4 y V0.5 permanecen intactas.

## 1. Propósito y límites

V0.6 corrige los vacíos documentales señalados en la auditoría de V0.5. No es código ni una autorización de implementación. No modifica V1.06, no crea V1.07, no compila y no ejecuta pruebas.

La arquitectura sigue limitada a MT5, Hedging, un terminal operativo por cuenta, un símbolo por instancia y un Magic por estrategia. El broker continúa siendo la fuente de verdad. Cuando MT5 o el broker no permiten demostrar una condición, la respuesta es bloquear entradas y requerir `MANUAL_REVIEW`.

V0.6 no promete ejecución exactly-once, fencing broker-side, completitud universal del historial, durabilidad física absoluta ni protección garantizada cuando el broker rechaza toda modificación.

## 2. B-01: correlación, completitud y alcance del bloqueo

### 2.1 Identidad previa

Antes de cualquier envío se crean y persisten:

- `intentId` único de longitud fija, no reutilizable;
- `signalId` de símbolo, timeframe, barra y dirección;
- cuenta, servidor, símbolo, timeframe y Magic;
- dirección, volumen, política de precio y SL;
- `ownerToken` y `leaseGeneration`;
- generación de journal, estado `SEND_COMMITTED`, timestamps, longitud y checksum.

`intentId` es una identidad local. No se presenta como identificador nativo del broker.

### 2.2 Estados de bloqueo

| Situación | Estado de intención | Alcance del bloqueo |
|---|---|---|
| Spread bloqueado sin envío | `SAVED` o ausencia de intención | Solo el `signalId`; puede reevaluarse en la misma barra |
| Envío comprometido con correlación posible | `SEND_COMMITTED` | Todo el ámbito `símbolo + Magic` de la instancia |
| Envío comprometido sin correlación | `SEND_COMMITTED` | Todo el ámbito `símbolo + Magic`; no se crea otra entrada |
| Evidencia de conflicto entre operaciones | `MANUAL_REVIEW` | Símbolo + Magic y cualquier posición afectada |
| Lectura de cuenta incompleta | `BROKER_STATE_UNKNOWN` | Cuenta para nuevas entradas |
| Drawdown latch | `DD_LATCHED` | Cuenta + servidor |

Cuando una intención no puede correlacionarse, se bloquea como mínimo todo el ámbito `símbolo + Magic` porque una segunda entrada puede aumentar la exposición que no puede medirse. No se bloquea automáticamente toda la cuenta salvo `BROKER_STATE_UNKNOWN`, `DD_LATCHED` o una decisión manual de emergencia.

La intención no se libera por tiempo. Solo se resuelve por correlación broker-side inequívoca, rechazo final verificable o decisión manual documentada con reconciliación completa.

### 2.3 Tabla de correlación

| Evidencia | Clasificación |
|---|---|
| Order ticket relacionado con el intent journal y campos esenciales coincidentes | Confirmable si la orden histórica está disponible |
| Deal relacionado mediante `DEAL_ORDER` y `DEAL_POSITION_ID`, con volumen y dirección coincidentes | Confirmación de ejecución, sujeta a posición actual |
| `POSITION_IDENTIFIER` relacionado con deal/order y campos esenciales coincidentes | Confirmación de posición |
| Solo símbolo, Magic, dirección, volumen o ventana temporal | Insuficiente; ambiguo |
| Retcode local `false`, timeout o desconexión | Ambiguo |
| Rechazo server-side pero existe deal, order o posición | Contradicción; ambiguo |
| Retcode definitivo, sin order/deal/posición, historial completo y journal verificado | `REJECTED_FINAL` |

Si no existe identificador broker-side suficiente, la clasificación definitiva es inalcanzable. No se usa una similitud estadística para liberar la intención.

### 2.4 Completitud del historial

`HISTORY_COMPLETE` solo puede afirmarse si el perfil del broker y símbolo proporciona un criterio verificable de corte, por ejemplo un watermark broker-side o un marcador histórico monotónico cuya semántica haya sido documentada y reproducida en demo.

Una lectura repetida estable de la misma consulta no es por sí sola un watermark. Un contador local `cutId` tampoco lo es. La ausencia de nuevos resultados durante un intervalo tampoco certifica que no existan eventos tardíos.

El procedimiento es:

1. Registrar `cutRequestId` y hora de consulta.
2. Leer equity/estado actual y el límite histórico anunciado por el broker.
3. Consultar órdenes, deals y movimientos de balance hasta ese límite.
4. Repetir el límite y la consulta.
5. Aceptar `HISTORY_COMPLETE` solo si el perfil del broker define que el límite es un watermark y ambos límites coinciden.
6. Si el broker no ofrece esa propiedad, marcar `HISTORY_COMPLETENESS_UNKNOWN`.

En `HISTORY_COMPLETENESS_UNKNOWN`, una orden ambigua no puede ser `REJECTED_FINAL`. La intención permanece bloqueada y se requiere reconciliación o decisión humana.

### 2.5 Eventos tardíos

Si aparece un order, deal o movimiento después de un corte aceptado, el corte se invalida para la intención afectada. Se recalculan correlación, volumen, posiciones y drawdown desde la última generación verificable.

Un evento tardío nunca libera un latch existente ni convierte una intención ambigua en rechazo por conveniencia. Si el recálculo empeora el drawdown, se activa o conserva el latch. Si lo mejora, el latch previamente activado permanece. Una entrada que ya se permitió antes del evento tardío no se puede deshacer; se registra un incidente y se bloquean nuevas entradas hasta revisión.

### 2.6 Pruebas B-01

Cada caso especifica estado inicial, fallo, evidencia capturada y resultado esperado:

- dos órdenes similares con mismo símbolo, Magic, dirección y volumen;
- respuesta perdida antes y después de la ejecución;
- parcial con historial retrasado;
- order aceptada sin deal visible;
- deal visible sin historial completo;
- watermark estable y watermark ausente;
- evento tardío después de `REJECTED_FINAL` candidato;
- reinicio en cada frontera entre persistencia, envío y reconciliación.

El aprobado exige que ningún caso sin watermark válido alcance `REJECTED_FINAL` y que no exista reenvío automático.

## 3. B-02: exclusión cooperativa y fencing real

### 3.1 Qué garantiza el token

`ownerToken` y `leaseGeneration` invalidan permisos cooperativos de una instancia que vuelve a leer el estado local después de perder ownership. No son un mecanismo que el broker valide. Una instancia antigua puede quedar suspendida después de una comprobación válida y emitir una solicitud al reanudarse.

Por tanto, V0.6 elimina cualquier afirmación de que una generación “impide” broker-side una solicitud tardía. Solo reduce operaciones cooperativas y documenta la limitación.

### 3.2 Adquisición y renovación

Cada instancia observa y persiste:

- estado del mutex;
- token y generación del mutex;
- puntero de ownership;
- payload de ownership y checksum;
- heartbeat monotónico y de pared;
- causa de cada transición;
- evidencia de lectura broker-side.

La adquisición es: aprovisionar variables inexistentes fuera de la operación, adquirir mutex mediante CAS, releer mutex, leer ownership, reservar generación candidata, escribir payload inmutable, releer y validar checksum, publicar puntero mediante CAS contra la generación padre, releer puntero/payload, escribir heartbeat y liberar mutex.

La renovación repite mutex, lectura del puntero, comprobación token/generación, escritura de generación de heartbeat, validación, CAS del puntero, lectura posterior y liberación. Un fallo en cualquier paso revoca permisos.

### 3.3 Expiración y takeover manual

El vencimiento del lease solo marca `TAKEOVER_CANDIDATE`. No entrega ownership.

El takeover exige un registro manual con operador, fecha, cuenta, servidor, terminales revisados, posición/orden encontrada, última generación observada y confirmación de que todas las instancias anteriores están detenidas. La nueva instancia no puede operar durante esa revisión.

Si el operador no puede demostrar que el terminal anterior está detenido, el estado final es `MANUAL_REVIEW` y el takeover queda prohibido. Con posición, orden o solicitud ambigua, incluso una expiración clara exige lectura broker-side completa, adquisición de generación nueva, revisión individual de SL y evidencia antes de `RUNNING`.

Una instancia antigua que reaparece compara puntero, token y generación actuales. Si difieren, queda en `NOT_OWNER` y no puede reparar, cancelar, cerrar ni abrir. Esta comprobación es cooperativa; no bloquea una solicitud que ya estuviera en tránsito.

### 3.4 Valores candidatos y estrés

Los valores `OnTimer=1 s`, renovación=1 s, lease=5 s, heartbeat=3 s y handler máximo=250 ms son solo candidatos. La relación deja nominalmente cuatro periodos de renovación dentro del lease, pero no demuestra seguridad.

La prueba de estrés debe medir jitter de `OnTimer`, pausas de terminal, latencia broker-side, duración de journal, carga de dos instancias, reloj adelantado/atrasado, suspensión y reanudación. Si el peor caso no cabe en la relación elegida, se bloquea o se rediseña el parámetro. El valor no se declara válido por ser intuitivo.

### 3.5 Dos terminales y solicitudes en tránsito

Dos terminales no comparten Global Variables. El protocolo no puede demostrar que el segundo terminal no existe mediante un dato universal de MT5. La checklist operativa puede confirmar configuración y sesiones visibles, pero no convierte esa comprobación en fencing.

Si hay dos terminales, si no se puede verificar el cierre del anterior o si puede existir una solicitud en tránsito, no hay takeover automático. Se bloquea hasta intervención humana. No se intenta cancelar una solicitud antigua suponiendo que el broker conoce la generación local.

### 3.6 Pruebas B-02

Se prueban carreras de adquisición/renovación, interrupción después de cada paso, mutex abandonado, reaparición antigua, suspensión durante la comprobación previa al envío, dos terminales, CAS fallido, puntero incoherente, checksum corrupto y reloj no monotónico.

El resultado esperado es una sola instancia cooperativamente autorizada, permisos revocados al detectar generación distinta y bloqueo manual cuando la plataforma no permite demostrar exclusión.

## 4. B-03: watermark, flujos y eventos tardíos

### 4.1 Modelo y corte

La unidad es la moneda de la cuenta. La fórmula es:

```text
E_norm(t) = E(t) - F(t)
Peak(t) = max(Peak(t-1), E_norm(t))
DD(t) = max(0, (Peak(t) - E_norm(t)) / Peak(t)) si Peak(t) > 0
```

`F` contiene depósitos/créditos positivos y retiradas/débitos externos negativos identificados por ticket, tipo, hora, importe y moneda. Operaciones manuales y otros EAs permanecen en `E(t)`. Cada ID se registra una sola vez.

El cálculo solo puede autorizar una entrada si existe watermark broker-side validado. El orden es leer watermark inicial, equity, historial hasta watermark, watermark final, deduplicar, calcular, persistir y releer. Si el watermark cambia, el corte es incompleto.

Si el broker no ofrece watermark fiable, `HISTORY_COMPLETENESS_UNKNOWN` es permanente para esa operación y bloquea nuevas entradas hasta revisión. No se acepta una falsa estabilidad por repetición.

### 4.2 Línea base y peak

La línea base se crea solo con equity, moneda, historial y watermark completos. El peak inicial es `E_norm` de ese corte. Si falta cualquier componente, no se inicializa por estimación.

Tras reinicio se recuperan baseline, peak, conjunto de IDs y watermark. Si falta cualquiera, se bloquea. Un evento tardío invalida la evaluación desde el último corte afectado, pero nunca borra un latch histórico.

### 4.3 Latch y correcciones tardías

`DD >= 0.15` activa primero el latch en memoria y luego lo persiste como registro compartido de cuenta + servidor. El latch es monotónico. Un evento tardío que reduzca DD no lo libera. Un evento tardío que aumente DD lo conserva o activa. La cuenta no reanuda por recalcular un peak más favorable.

### 4.4 Ejemplos

Con peak 10.000 y equity 8.500, DD es 15 % y se activa el latch.

Con depósito 2.000, equity 12.000 y peak anterior 10.000, `E_norm=10.000`; el depósito no aumenta el peak. Si después equity es 8.500, `E_norm=6.500` y DD es 35 %.

Si una retirada de 1.000 lleva equity a 9.000, `E_norm` sigue siendo 10.000. Una equity posterior de 8.500 da `E_norm=9.500` y DD 5 %.

Si el depósito aparece después de autorizar una entrada sin watermark completo, la autorización se considera inválida para el corte; se registra incidente, se bloquean nuevas entradas y se recalcula cuando exista watermark.

### 4.5 Pruebas B-03

Se prueban watermark estable, watermark ausente, equity antes de historial, historial antes de equity, evento tardío, duplicado, reordenado, reinicio, baseline incompleta, exactamente 15 %, superior, latch persistido y pérdida de persistencia. El aprobado exige bloqueo sin watermark y latch que nunca retrocede.

## 5. B-04: validación exacta y emergencia del SL

### 5.1 Precio de referencia y tick

Para una BUY, el SL debe estar por debajo del `Bid` vigente y separado al menos por `max(stopsLevel, freezeLevel)` puntos cuando el broker lo exija. Para una SELL, debe estar por encima del `Ask` vigente con la misma distancia mínima.

La distancia en precio es `nivelMinimoPuntos * _Point` y se compara además con las reglas del símbolo. El valor se alinea a `SYMBOL_TRADE_TICK_SIZE`, no solo a `Digits`.

Para BUY, un candidato se redondea hacia abajo al tick cuando se necesita conservar la condición de estar por debajo del límite. Para SELL, se redondea hacia arriba. Después del redondeo se vuelve a comprobar lado, distancia y monotonicidad. Si el ajuste hace el nivel inválido o menos protector, se rechaza.

Si Bid/Ask cambia entre validación y llamada de modificación, se repite la validación local sin contar un intento broker-side mientras no se haya llamado al broker. Si el cambio se descubre después de la llamada, el intento ya cuenta y el resultado se reconcilia.

### 5.2 Punto de no retorno y volumen

Una validación local no cuenta como intento. El instante en que se invoca la solicitud broker-side es el punto de no retorno y cuenta como intento, aunque la respuesta local no llegue.

Justo antes de llamar se releen `POSITION_IDENTIFIER`, ticket, símbolo, dirección, volumen y SL. Si volumen, identificador o estado cambiaron, se descarta el payload y se construye uno nuevo sin enviar el anterior. Si cambian durante la llamada, el resultado es ambiguo y se reconcilia por deals/posición; no se aplica una modificación basada en el volumen antiguo.

### 5.3 Plantilla de retcodes

No existe una clasificación universal. Antes de permitir un segundo intento se debe completar esta plantilla por broker, servidor, símbolo y build:

| Campo | Requisito |
|---|---|
| Código y texto | Valor exacto observado |
| Solicitud | BUY/SELL, posición, volumen, SL anterior/nuevo |
| Estado previo | Lectura broker-side completa |
| Resultado | Modificado, rechazado, sin respuesta o contradictorio |
| Evidencia | Journal, respuesta, lectura posterior, historial |
| Clasificación | Definitivo, transitorio o ambiguo |
| Reintento | Prohibido o permitido una vez |
| Fecha/build | Entorno reproducible |

Un retcode no clasificado en esta tabla nunca permite un segundo intento. Timeout, desconexión, transporte o respuesta contradictoria son ambiguos. El segundo intento solo es posible con clasificación transitoria validada y nueva lectura de posición, cotización y restricciones.

### 5.4 Secuencia de emergencia

Con SL válido y confirmado no se degrada. Con SL inválido o ausente y referencia válida, se relee posición y broker, se valida nivel y se envía como máximo un primer intento. Solo una condición transitoria clasificada permite un segundo intento. Dos rechazos broker-side terminan la modificación automática.

Con SL desconocido se relee una vez de forma controlada. Si continúa desconocido, `MANUAL_REVIEW`. Con SL ausente sin referencia, `MANUAL_REVIEW` inmediato, entradas bloqueadas y sin cálculo heurístico.

Sin ownership no se modifica ni se cierra. Se alerta y se exige takeover. Con ownership válido se permiten solo acciones monotónicas expresamente autorizadas.

El cierre de emergencia necesita autorización específica. Su envío tiene intención propia, correlación, máximo de una solicitud ambigua sin reenvío y reconciliación de parciales. Un rechazo o desconexión produce alerta, `MANUAL_REVIEW` y acción humana inmediata; no se afirma que la posición esté protegida.

### 5.5 Riesgo residual y alerta humana

Una posición sin SL o sin ownership puede quedar abierta sin protección. Es un riesgo residual explícito de la política fail-closed. La alerta debe identificar cuenta, servidor, símbolo, Magic, `POSITION_IDENTIFIER`, ticket, volumen, lado, último SL, motivo, retcode, intento, hora y acción requerida.

La acción humana inmediata es detener entradas, confirmar terminales, revisar la posición directamente en MT5, decidir una modificación o cierre conforme a la política de demo y registrar el resultado. La existencia del estado `EMERGENCY` no significa que la posición esté protegida.

## 6. Matrices de trazabilidad

### 6.1 B-01…B-04

| Punto | Estado documental | Regla | Evidencia | Prueba | Limitación |
|---|---|---|---|---|---|
| B-01 | Resuelto documentalmente; pendiente de prueba | Watermark obligatorio; bloqueo por ámbito; no `REJECTED_FINAL` sin completitud | `intentId`, watermark, consultas y checksum | Similares, parciales, tardíos y reinicios | Sin exactly-once |
| B-02 | Limitación técnica documentada; decisión de takeover pendiente | Token solo cooperativo; sin takeover si detención no demostrable | Mutex, token, generación y acta manual | Suspensión, reaparición y dos terminales | Sin fencing broker-side |
| B-03 | Limitación técnica documentada; watermark pendiente de broker | Sin watermark, bloqueo; latch no retrocede | Cut, watermark, flujo, peak y latch | Orden temporal y tardíos | Broker puede no ofrecer watermark |
| B-04 | Resuelto documentalmente; retcodes pendiente por broker/prueba | Precio exacto, tabla por broker, dos intentos | Cotización, tick, posición, retcode y lectura posterior | BUY/SELL y volumen concurrente | Broker puede rechazar toda protección |

### 6.2 D-01…D-07

| Defecto | Estado exacto | Evidencia pendiente | Limitación |
|---|---|---|---|
| D-01 | Documentado; pendiente de prueba y aprobación de valores | Estrés `OnTimer`, pausas, latencia | Reinicio rompe continuidad |
| D-02 | Documentado; pendiente de inyección | Fallo en cada escritura/readback | Sin atomicidad física |
| D-03 | Parcial; pendiente de tabla por broker | Retcodes reproducidos por entorno | No universalidad |
| D-04 | Parcial; pendiente de pruebas de operaciones similares e historial tardío | Deals, IDs y cortes | Atribución puede ser imposible |
| D-05 | Documentado; pendiente de prueba | Corrupción, recuperación, pérdida | Fallo físico |
| D-06 | Documentado como método; no ejecutado | Casos con observados | Tester no basta |
| D-07 | Abierto; persistencia de nueva época pendiente | Replay tras pérdida total | Puede requerir bloqueo permanente |

## 7. Matriz de decisiones

| Decisión | Alternativas | Propuesta exacta | Responsable | Riesgo de no decidir | Criterio de aprobación |
|---|---|---|---|---|---|
| Watermark | Broker fiable / doble lectura / bloqueo | Aceptar solo watermark documentado; si no, bloquear | Propietario con datos broker | Rechazo falso o DD inconsistente | Evidencia broker-side y prueba de eventos tardíos |
| Alcance B-01 | Solo señal / símbolo+Magic / cuenta | Símbolo+Magic para ambigüedad; cuenta solo para estado global | Propietario | Duplicación o bloqueo excesivo | Casos similares sin doble exposición |
| Fencing | CAS local / takeover manual / servicio externo | Mantener CAS cooperativo y takeover manual; no garantía absoluta | Propietario | Doble terminal o solicitud tardía | Prueba de suspensión y reaparición |
| Mutex | Timeout automático / confirmación manual / bloqueo permanente | Sin recuperación automática si no se demuestra detención | Propietario | Doble ownership o indisponibilidad | Checklist y takeover reproducible |
| Retcodes | Universal / tabla por broker / no reintento | Tabla por broker; desconocido nunca reintenta | Propietario con demo | Reintento inseguro | Código, escenario y lectura posterior |
| SL sin referencia | Cálculo / cierre / revisión | Revisión y alerta; sin heurística | Propietario | Posición sin protección | Acción humana registrada |
| Nueva época nonce | Slot / persistencia separada / bloqueo | Persistencia separada; si no, bloqueo permanente | Propietario | Replay tras pérdida | Prueba de pérdida total |
| Valores timer | Fijos / medidos / bloqueo | Candidatos 1/1/5/3/250 ms, no validados | Propietario con demo | Falso takeover | Estrés con margen |

Una propuesta no es una aprobación. Mientras no se decida, se aplica fail-closed.

## 8. Escenarios extremos y estados finales

**Historial sin watermark:** `HISTORY_COMPLETENESS_UNKNOWN`, entradas bloqueadas, intención conservada, revisión manual.

**Evento tardío tras corte:** invalidar corte afectado, recalcular, conservar latch, bloquear nuevas entradas.

**Instancia antigua tras takeover:** `NOT_OWNER`, sin acción; cualquier solicitud en tránsito queda como limitación broker-side.

**Mutex vencido sin prueba de detención:** `MANUAL_REVIEW`, sin takeover automático.

**Volumen cambia antes de modificación:** descartar payload, releer y construir uno nuevo; no enviar el antiguo.

**Volumen cambia durante llamada:** intento ambiguo, reconciliar; no repetir automáticamente.

**Retcode desconocido:** modificación ambigua, sin segundo intento, alerta y revisión.

**SL ausente sin referencia:** `MANUAL_REVIEW`, entradas bloqueadas, alerta humana, posición potencialmente sin protección.

**Pérdida de ambos slots:** no recuperar tokens ni latch favorable; reconciliar, crear nueva época externa o permanecer bloqueado.

## 9. Garantías no ofrecibles

No se puede garantizar fencing broker-side, exclusividad entre dos terminales, watermark universal de historial, ejecución exactly-once, atomicidad de varias Global Variables, durabilidad física absoluta, orden completo de eventos, aceptación de SL o cierre durante toda condición broker, autenticación criptográfica de una autorización local ni protección si se pierde ownership y no existe takeover autorizado.

Estas limitaciones no se convierten en supuestos. El estado seguro es bloqueo, evidencia, reconciliación y revisión.

## 10. Changelog V0.5 → V0.6

- B-01: se define `HISTORY_COMPLETE`, watermark obligatorio, alcance exacto del bloqueo y tabla de correlación.
- B-02: se corrige la afirmación de fencing, se formaliza takeover manual y se prohíbe recuperación automática sin prueba de detención.
- B-03: se define el criterio de corte, la ausencia de watermark, eventos tardíos, recálculo y latch monotónico.
- B-04: se fijan Bid/Ask, stops/freeze, tick size, redondeo, punto de no retorno, volumen concurrente, plantilla de retcodes y alerta humana.
- D-01…D-07: se distinguen estados documentales, pendientes de prueba, limitaciones y decisiones.
- Se añaden alternativas, responsable, riesgo y criterio de aprobación para cada decisión abierta.

## 11. Estado de aprobación

V0.6 es candidata a auditoría independiente. B-01 y B-04 quedan cerrados solo documentalmente y pendientes de pruebas; B-02 y B-03 conservan limitaciones técnicas y decisiones de takeover/watermark pendientes. Ningún bloqueante se considera validado.

V0.6 no está aprobada para programación, demo ni uso real. V1.06 permanece congelada. No se crea V1.07. No se modifica código, no se compila y no se ejecutan Strategy Tester ni backtests.
