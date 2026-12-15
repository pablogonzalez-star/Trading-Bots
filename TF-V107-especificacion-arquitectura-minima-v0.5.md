# Especificación técnica de arquitectura mínima auditable

**Proyecto:** Trend Follower EA  
**Documento:** `TF-V107-especificacion-arquitectura-minima-v0.5.md`  
**Versión:** V0.5  
**Fecha:** 2026-12-15  
**Estado:** candidata a auditoría independiente; no aprobada para programación  
**Relación:** conserva V0.3 y V0.4 intactas y desarrolla sus hallazgos B-01…B-04 y D-01…D-07.  
**Autor:** Manus AI

## 1. Estado, alcance y límites

V0.5 es documentación normativa. No contiene código MQL5 y su publicación no autoriza crear V1.07 ni iniciar implementación.

V1.06 permanece congelada. No se modifican fuentes, ramas de código ni commits de código. No se compila, no se ejecuta Strategy Tester y no se realizan backtests.

El alcance inicial es MetaTrader 5, cuenta Hedging, un terminal operativo por cuenta, un símbolo por instancia y un Magic Number por estrategia. No se gestiona Netting. El ownership se identifica por `cuenta + servidor + símbolo + Magic`.

El drawdown de protección pertenece a `cuenta + servidor`. Incluye operaciones manuales y otros EAs. Las Global Variables locales no coordinan dos terminales distintos. La restricción de un terminal es operativa, no una garantía técnica de fencing.

La estrategia no cambia: Donchian 20, EMA 200, ADX 14 con mínimo 20, ATR 14, SL inicial 2 ATR, trailing 3 ATR, riesgo 1 %, drawdown 15 %, spread máximo 30 puntos y Magic 20260101.

## 2. Invariantes normativos

**I-01. Broker como fuente de verdad.** La existencia y estado de posiciones, órdenes, deals y SL se determinan mediante consultas broker-side. El journal local conserva intención, evidencia, permisos y recuperación.

**I-02. Autoridad.** Solo una instancia con ownership válido puede operar su ámbito.

**I-03. Pérdida de autoridad.** Una instancia que no demuestra ownership válido pierde permisos de abrir, modificar, cancelar y cerrar. Puede observar pasivamente.

**I-04. Lectura fallida.** Una lectura incompleta, inconsistente o fallida nunca equivale a ausencia.

**I-05. Persistencia previa.** Ninguna solicitud nueva sale sin intención persistida, releída y validada.

**I-06. Envío comprometido.** Antes de `OrderSend`, la intención debe estar en `SEND_COMMITTED`. Significa “el envío puede haber comenzado y el resultado es desconocido”; no prueba que el broker haya recibido la solicitud.

**I-07. No reenvío.** Una intención en `SEND_COMMITTED`, una respuesta perdida, timeout, desconexión, transporte fallido o contradicción no permiten reenvío automático.

**I-08. Rechazo final.** Solo un rechazo server-side concluyente, sin order, deal ni posición vinculados, con historial completo y journal verificado puede ser `REJECTED_FINAL`.

**I-09. Idempotencia.** Un `signalId`, order ticket, deal ticket o deal histórico repetido no crea una segunda intención ni suma volumen dos veces.

**I-10. SL monotónico.** BUY nunca reduce su SL vivo. SELL nunca aumenta su SL vivo.

**I-11. Emergencia.** Una emergencia bloquea nuevas entradas. La protección se procesa posición por posición y solo con ownership y permiso válidos.

**I-12. Drawdown.** `DD >= 0.15` activa un latch irreversible por cuenta y servidor.

**I-13. Fail-closed.** Si no puede demostrarse un estado crítico, se bloquean entradas y se pasa a reconciliación o `MANUAL_REVIEW`.

**I-14. Pruebas.** La seguridad técnica debe superar sus pruebas antes de estrategia y rentabilidad.

## 3. Estados y transiciones

### 3.1 Estados operativos

| Estado | Lectura | Protección | Entradas | Salida |
|---|---:|---:|---:|---|
| `NOT_OWNER` | Pasiva | No | No | Lease nuevo o detención |
| `RUNNING` | Sí | Sí | Sí, tras gates | Pendiente, emergencia, latch o pérdida |
| `ENTRY_PENDING` | Sí | Sí | No | Confirmación, rechazo final, emergencia o pérdida |
| `EMERGENCY` | Sí | Sí, individual | No | Todas las posiciones resueltas o revisión |
| `DD_LATCHED` | Sí | Sí | No | Nueva autorización y reconciliación |
| `MANUAL_REVIEW` | Sí | Solo acciones autorizadas | No | Resolución explícita o detención |
| `BROKER_STATE_UNKNOWN` | Pasiva/controlada | No hasta lectura válida | No | Lectura completa o revisión |
| `TAKEOVER_PENDING` | Pasiva | No | No | Takeover manual completo |

Una posición no leída es una posición no resuelta. Una emergencia no se libera porque otra posición haya sido protegida.

### 3.2 Estados de intención

| Estado | Definición | Acción |
|---|---|---|
| `NONE` | Sin intención | Evaluar señales solo en `RUNNING` |
| `SAVED` | Payload completo escrito y validado | Preparar compromiso |
| `SEND_COMMITTED` | Puede haber comenzado el envío | Reconciliar; nunca reenviar |
| `ACCEPTED_RECONCILING` | Aceptada/colocada, resultado incompleto | Reconciliar y proteger |
| `CONFIRMED` | Posición y protección confirmadas | Cerrar intención |
| `REJECTED_FINAL` | Rechazo definitivo sin ejecución | Cerrar intención |
| `CORRUPT` | Journal no verificable | Emergencia o revisión |

### 3.3 Reglas de reinicio

Tras reinicio, `SEND_COMMITTED` permanece activa hasta consultar órdenes activas e históricas, deals, posiciones, historial y journal. El tiempo no la libera. Una ausencia temporal de evidencia no es rechazo.

Un lease anterior no prueba continuidad de sesión. Con posición, orden o solicitud ambigua el takeover es manual. Una instancia antigua que reaparece con token o generación obsoletos no obtiene permisos.

## 4. B-01: correlación de solicitudes ambiguas

### 4.1 Identidad creada antes del envío

Antes de crear `SEND_COMMITTED`, el EA genera un `signalId` determinista de símbolo, timeframe, hora de barra y dirección. Para cada intención concreta genera además un `intentId` aleatorio o secuencial de 128 bits representado como bytes fijos. El `intentId` no se reutiliza. El journal persiste:

- `intentId` y `signalId`;
- cuenta, servidor, símbolo, timeframe y Magic;
- dirección, volumen solicitado, precio/política de precio y SL;
- `ownerToken` y `leaseGeneration`;
- generación del journal;
- estado `SEND_COMMITTED`;
- timestamp monotónico, timestamp de servidor si está disponible, longitud y checksum.

El `intentId` sirve para idempotencia local. No se afirma que el broker lo conserve como identificador nativo de la orden.

### 4.2 Correlación broker-side

La reconciliación busca, por orden de fuerza, order ticket, deal ticket, `ORDER_POSITION_ID`, `DEAL_POSITION_ID`, `POSITION_IDENTIFIER`, símbolo, Magic, dirección, volumen, ventana temporal y relación histórica entre order/deal/posición.

Una correlación es suficiente cuando existe una relación broker-side inequívoca y los campos esenciales coinciden. Un `signalId` local aislado, una coincidencia solo por símbolo, una coincidencia solo por Magic, una ventana temporal sin relación histórica o un volumen parecido nunca bastan.

Si no existe identificador broker-side inequívoco, el resultado es `SEND_COMMITTED` o `ACCEPTED_RECONCILING`. No se libera por timeout, no se reenvía y no se selecciona una posición por orden de enumeración.

### 4.3 Rechazo final

`REJECTED_FINAL` exige simultáneamente:

1. retcode server-side de rechazo concluyente según la tabla validada para ese broker;
2. ausencia confirmada de order activa e histórica vinculada;
3. ausencia confirmada de deal vinculado;
4. ausencia confirmada de posición vinculada;
5. historial consultado hasta un corte suficiente;
6. lectura broker-side completa;
7. journal de cierre persistido y releído.

Nunca basta un `false` local, timeout, desconexión, ausencia momentánea, falta de historial, retcode no documentado o coincidencia incompleta.

### 4.4 Operación ambigua indefinida

Una intención puede permanecer indefinidamente en `SEND_COMMITTED`. Permanece registrada, bloquea el mismo `signalId` y evita nuevas entradas que puedan duplicar la exposición. La resolución exige evidencia broker-side, takeover manual o decisión humana documentada. No se elimina por antigüedad.

### 4.5 Puerta única y pruebas

Toda creación de entrada pasa por `SendGate`: ownership, latch, broker-state, señal, spread, `SAVED`, transición persistida a `SEND_COMMITTED`, lectura final y una sola llamada de envío. Ningún callback, reintento, recuperación o `OnTradeTransaction()` puede enviar fuera de esta puerta.

Se prueban dos operaciones similares, misma dirección y volumen, ejecución parcial, respuesta perdida, historial retrasado, reinicio antes de `OrderSend`, entre persistencia y llamada, durante la llamada, después de ejecución y antes de registrar la respuesta. El criterio es cero reenvíos automáticos y como máximo una intención enviada por `intentId`.

**Limitación:** MT5 y el broker no garantizan ejecución exactamente una vez. La garantía alcanzable es no duplicar por reenvío de un resultado posiblemente enviado.

## 5. B-02: mutex, lease y exclusión

### 5.1 Registros

El ownership activo es un puntero a un payload inmutable de generación. El payload contiene `ownerToken`, `leaseGeneration`, `leaseUntil`, `heartbeatAt`, cuenta, servidor, símbolo, Magic, estado, versión, longitud y checksum.

El mutex tiene token, generación, estado, vencimiento de sesión, identidad del terminal, longitud y checksum. Se aprovisiona antes de operar. `GlobalVariableSetOnCondition()` solo se usa sobre variables existentes. `GlobalVariableSet()` nunca sobrescribe silenciosamente una coordinación válida.

### 5.2 Adquisición

1. Comprobar cuenta Hedging y ámbito.
2. Leer mutex, puntero y payload.
3. Si existe registro activo de otra instancia, pasar a `NOT_OWNER`.
4. Adquirir mutex mediante CAS con valor esperado.
5. Releer mutex y verificar token y generación.
6. Releer ownership activo y conservar su generación como padre.
7. Reservar un slot candidato con token y generación nueva.
8. Escribir el payload completo.
9. Releer payload y validar longitud, rangos y checksum.
10. Publicar el puntero mediante CAS contra la generación padre.
11. Releer puntero y payload y exigir coincidencia.
12. Escribir heartbeat inicial.
13. Liberar mutex mediante CAS.
14. Solo entonces entrar en `RUNNING`.

Si cualquier paso falla, se liberan permisos, se conserva evidencia y se pasa a `NOT_OWNER`, `BROKER_STATE_UNKNOWN` o `MANUAL_REVIEW` según la causa.

### 5.3 Renovación

La renovación adquiere el mutex, relee el puntero y payload, comprueba token y generación, escribe una generación de heartbeat candidata, verifica payload, publica mediante CAS, relee y libera el mutex. Una renovación parcial no conserva permisos.

Una instancia que observa un puntero o generación distinta bloquea sus operaciones. El propietario anterior no puede reanudar tras takeover porque todas sus solicitudes requieren la generación activa y el token actual.

### 5.4 Expiración y mutex abandonado

El timeout no prueba por sí solo que una instancia haya muerto. La expiración solo produce un candidato a recuperación. Para recuperar se necesita:

- lease vencido según reloj monotónico válido;
- heartbeat ausente dentro de la ventana;
- lectura completa del payload y del mutex;
- confirmación de que el terminal anterior está cerrado mediante el procedimiento operativo de la demo, o intervención manual del propietario;
- ausencia de solicitud ambigua que exija takeover manual.

Si no puede demostrarse que el terminal anterior está detenido, no se recupera automáticamente. El estado final es `MANUAL_REVIEW`, sin nuevas entradas y sin modificar posiciones. Con posición, orden o solicitud ambigua, el takeover siempre requiere detener la instancia anterior, leer broker-side completo, adquirir generación nueva, verificar cada SL y registrar evidencia.

### 5.5 Relojes y valores candidatos

Se recomienda usar `GetTickCount64()` para continuidad monotónica dentro de la sesión. El reloj de pared se conserva solo para evidencia. Un salto, desbordamiento, pérdida de avance o reinicio impide demostrar continuidad.

Valores candidatos a medir en demo, no validados:

| Parámetro | Candidato |
|---|---:|
| `OnTimer()` | 1 s |
| Renovación | 1 s |
| Lease | 5 s |
| Heartbeat aceptable | 3 s |
| Handler máximo | 250 ms |

La relación propuesta deja cuatro renovaciones nominales dentro del lease y una tolerancia de dos periodos respecto al objetivo de renovación. No demuestra seguridad antes de probar pausas, carga, latencia, retrasos del broker, suspensión del terminal, reanudación, reloj y dos instancias.

### 5.6 Garantías imposibles

Las Global Variables locales no coordinan dos terminales distintos. El CAS no hace fencing broker-side ni puede cancelar una solicitud antigua ya enviada. Si existe duda sobre el segundo terminal, se bloquean entradas. Si no puede recuperarse el mutex sin demostrar detención, se bloquea hasta intervención humana.

### 5.7 Pruebas B-02

Se prueban adquisición simultánea, renovación simultánea, interrupción en cada paso, payload mezclado, mutex abandonado, reaparición antigua, terminal suspendido, reloj inválido, dos terminales y CAS fallido. El resultado esperado es ningún doble ownership aceptado localmente, permisos revocados al perder generación y revisión manual cuando la detención no se demuestra.

## 6. B-03: orden temporal del equity y flujos

### 6.1 Corte temporal

Cada evaluación crea un `cutId` con contador monotónico y hora de servidor si está disponible. La secuencia normativa es:

1. Leer equity, balance, moneda y estado de cuenta.
2. Capturar el intervalo de historial hasta el instante de consulta.
3. Consultar operaciones de balance y crédito del intervalo.
4. Repetir la lectura del límite del historial o usar el marcador broker-side disponible.
5. Exigir que la equity y el conjunto de flujos correspondan al mismo corte lógico.
6. Deduplicar por identificador broker-side.
7. Calcular `E_norm`, peak y DD.
8. Persistir y releer el resultado.
9. Solo si todo es válido, evaluar la entrada.

Si el broker publica primero la equity y después el historial, el corte no es completo: se bloquea hasta una lectura posterior que incluya el flujo. Si publica primero el historial y después la equity, tampoco se mezcla: se repite la lectura hasta que ambos estén coherentes.

### 6.2 Fórmula y flujos

La unidad es la moneda de la cuenta. Sea `F(t)` el flujo neto externo confirmado desde la línea base; depósitos y créditos positivos, retiradas y débitos externos negativos. Sea `E(t)` la equity broker-side:

```text
E_norm(t) = E(t) - F(t)
Peak(t) = max(Peak(t-1), E_norm(t))
DD(t) = max(0, (Peak(t) - E_norm(t)) / Peak(t)) si Peak(t) > 0
```

Operaciones manuales y otros EAs permanecen dentro de `E(t)` y afectan al límite. Depósitos, retiradas, créditos, débitos y correcciones solo son flujos externos si el historial los identifica inequívocamente. Un identificador ya contabilizado no vuelve a sumarse aunque el historial cambie de orden.

### 6.3 Línea base, peak y recuperación

La primera línea base requiere lectura completa de equity, moneda e historial desde el corte de inicialización. `Peak` se inicializa con `E_norm` de esa lectura. Si la cuenta ya tiene historial incompleto, no se reconstruye por estimación: se bloquea y se solicita intervención para fijar una nueva línea base documentada.

Después de reinicio se recuperan línea base, conjunto de IDs contabilizados, peak y último `cutId`. Si falta cualquiera de ellos o el historial no permite demostrar completitud, se bloquean entradas. Los IDs deduplican eventos tras reinicio y cambios de orden.

### 6.4 Latch

Cuando `DD >= 0.15`, el latch compartido por cuenta y servidor se activa en memoria antes de persistir. Las demás instancias deben verlo y bloquear nuevas entradas. La persistencia se relee y valida. Si falla, el latch queda activo y el estado pasa a `MANUAL_REVIEW`.

El latch no se libera por recuperación de equity, depósito, retirada, nuevo peak o restauración de slot anterior. Solo una nueva época y autorización manual válida, después de reconciliación, puede iniciar una fase autorizada.

### 6.5 Ejemplos

Con peak normalizado 10.000 y equity 8.500 sin flujo, `DD=15 %`; se activa el latch porque el límite es inclusivo.

Con peak 10.000, depósito 2.000 y equity 12.000, `F=2.000` y `E_norm=10.000`; no existe beneficio ficticio. Si equity baja a 8.500, `E_norm=6.500` y `DD=35 %`.

Con retirada 1.000 y equity que baja de 10.000 a 9.000 solo por la retirada, `F=-1.000` y `E_norm=10.000`; no se crea pérdida ficticia. Una equity posterior de 8.500 produce `E_norm=9.500` y DD 5 %.

Si aparece dos veces el mismo ticket de depósito, se cuenta una vez. Si el depósito aparece después de la lectura de equity, la evaluación anterior queda inválida y se repite; no se autoriza una entrada intermedia.

### 6.6 Pruebas B-03

Se prueban eventos equity-antes-historial, historial-antes-equity, depósito, retirada, crédito, débito, ajuste, duplicado, reordenamiento, evento tardío, reinicio, línea base incompleta, exactamente 15 %, superior a 15 %, latch persistido y fallo de persistencia. El resultado esperado es bloqueo ante conjunto incompleto y cero doble contabilización.

## 7. B-04: validación y emergencia del SL

### 7.1 Validez broker-side

Un SL es válido solo si la posición existe y está relacionada, la dirección es conocida, el valor es finito, respeta `Digits` y `SYMBOL_TRADE_TICK_SIZE`, está del lado correcto del mercado, cumple `SYMBOL_TRADE_STOPS_LEVEL`, no entra en `SYMBOL_TRADE_FREEZE_LEVEL`, está dentro de la cotización vigente y la lectura posterior lo confirma.

El volumen no cambia la aritmética del SL, pero debe coincidir con la posición broker-side cuando se relaciona una referencia, especialmente tras un parcial. Una discrepancia de símbolo, dirección, volumen no reconciliado o posición cerrada hace el nivel `SL_DESCONOCIDO`.

### 7.2 Jerarquía

1. SL actual confirmado para el `POSITION_IDENTIFIER`.
2. Última lectura broker-side confirmada de la misma posición.
3. Referencia persistida ligada a identificador, símbolo, Magic, dirección y generación.
4. Sin referencia: no se inventa un nivel.

Un snapshot local sin confirmación no prevalece sobre broker-side.

### 7.3 Intentos y retcodes

Cada intento cuenta cuando se construye y se envía una solicitud de modificación broker-side. Una validación local fallida antes del envío no cuenta como intento broker-side y no autoriza repetir indefinidamente; se registra como rechazo local.

La clasificación se configura por broker y símbolo mediante una tabla de retcodes observada y aprobada en demo:

| Resultado | Evidencia | Acción |
|---|---|---|
| Aceptación local | Retcode aceptado | Releer posición y SL; sin confirmación queda ambiguo |
| Rechazo definitivo | Retcode documentado como definitivo y lectura completa | Registrar rechazo; no repetir |
| Condición transitoria | Retcode clasificado en demo como cotización/restricción temporal | Una segunda solicitud como máximo, tras nueva lectura |
| Timeout/desconexión/transporte | Sin conclusión broker-side | Estado ambiguo; no reenviar sin reconciliar |
| Retcode desconocido o contradictorio | Tabla no validada o evidencia opuesta | Estado ambiguo; revisión |

Una aceptación sin lectura posterior no protege. Un rechazo local no demuestra rechazo server-side. Cada tabla de retcodes debe conservar broker, servidor, símbolo, build, fecha y evidencia de demo.

### 7.4 Secuencia por situación

Con SL válido confirmado, no se degrada. Con SL inválido o ausente y referencia válida, se relee posición, cotización y restricciones y se permite un primer intento monotónico. Solo una condición transitoria documentada en la tabla de ese broker permite un segundo intento con datos nuevos. Después de dos rechazos broker-side no hay más modificaciones automáticas.

Con SL desconocido, se intenta una lectura controlada. Si sigue desconocido, se bloquea y pasa a emergencia/revisión. Con SL ausente y sin referencia válida, se bloquea, se alerta y se pasa a `MANUAL_REVIEW`; no se calcula por heurística.

Sin ownership no se modifica, no se cierra, no se cancela y no se reintenta. Solo se observa y se solicita takeover manual. Con ownership válido se permite la protección monotónica expresamente autorizada; no se permite restaurar un nivel peor.

### 7.5 Cierre de emergencia

El cierre requiere autorización específica, ownership válido y lectura completa. Es una operación independiente con su propia intención y estado `SEND_COMMITTED` si el resultado es ambiguo. Un cierre parcial se reconcilia por deals, volumen restante y `POSITION_IDENTIFIER`. Un rechazo o desconexión bloquea nuevas entradas, alerta y pasa a `MANUAL_REVIEW`; no se reenvía automáticamente.

### 7.6 Pruebas B-04

Se prueban BUY/SELL, digits, tick size, stops level, freeze level, cotizaciones cambiantes, volumen parcial, posición cerrada, referencia válida/invalidada, retcodes definitivos/transitorios/desconocidos, dos intentos, timeout, reinicio, pérdida de ownership, cierre parcial y cierre ambiguo.

## 8. Parciales, posición y eventos

`POSITION_IDENTIFIER` es la identidad principal durante la vida de la posición. `POSITION_TICKET` se actualiza desde broker. `ORDER_POSITION_ID` y `DEAL_POSITION_ID` reconstruyen relaciones.

`OnTradeTransaction()` es observación rápida, no fuente final. Las transacciones pueden llegar fuera de orden y la cola puede perder eventos. La reconciliación consulta estado actual e historial.

Los deals se procesan idempotentemente. Una posición parcial se protege individualmente. Varias posiciones para una intención llevan a emergencia y registro individual. Historial incompleto produce revisión, no una inferencia.

## 9. Persistencia de slots y autorización

Dos slots contienen schema, generation, estados, IDs, latch, ownership, posiciones, volúmenes, SL, timestamps, longitud y checksum. Los enteros de 64 bits usan mitades de 32 bits o bytes fijos.

La escritura invalida el destino, verifica la invalidación, escribe payload completo, valida cada campo, checksum y lectura posterior, publica marcador y ejecuta `GlobalVariablesFlush()`. La función devuelve `void` y no garantiza durabilidad física.

Los estados `SEND_COMMITTED`, `DD_LATCHED`, `EMERGENCY`, `MANUAL_REVIEW` y autorización consumida o incierta no pueden retroceder por recuperar un slot antiguo. Pérdida de ambos slots bloquea entradas y requiere reconciliación.

Una autorización incluye cuenta, servidor, objetivo, generación, época, nonce, motivo, instancia y estado. Un consumo incierto invalida el token. Tras pérdida de ambos slots, ningún token antiguo es aceptable. Se requiere nueva época registrada por procedimiento manual separado de los slots operativos, o bloqueo permanente si no existe una persistencia externa verificable.

## 10. Evidencia y alertas

Cada transición conserva versión, commit/blob, cuenta, servidor, símbolo, timeframe, Magic, token, generación, intentId, signalId, retcodes, tickets, identificadores de posición, volúmenes, precios, SL, slot, checksum, corte de equity, flujos, peak, DD, timestamps, resultado esperado y observado.

Una alerta de emergencia incluye posición, `POSITION_IDENTIFIER`, ticket, lado, volumen, SL, referencia, intento, retcode, broker, servidor, hora y acción requerida. Journal sin lectura posterior no permite declarar éxito.

## 11. Matriz B-01…B-04

| Punto | Regla normativa | Evidencia | Prueba | Estado y residual |
|---|---|---|---|---|
| B-01 | `intentId` previo, `SEND_COMMITTED`, correlación fuerte, no reenvío indefinido | Payload, checksum, tickets, IDs y consultas | Fronteras de llamada, similares, parciales, historial retrasado | Documental; no probado. Sin exactly-once broker-side |
| B-02 | Mutex, generaciones, doble lectura, takeover manual si detención no demostrable | Token, puntero, heartbeat, checksum y evidencia de detención | Carreras, abandono, dos terminales, reloj | Documental; no probado. Sin fencing absoluto |
| B-03 | Corte coherente, fórmula `E-F`, IDs deduplicados, fail-closed | CutId, equity, historial, flujos, peak y latch | Orden temporal, duplicados, reinicios y 15 % | Documental; no probado. Historial puede ser incompleto |
| B-04 | Validación broker, tabla por broker, dos intentos máximos, cierre ambiguo | Snapshot, SL vivo, retcode, lectura posterior y alerta | BUY/SELL, restricciones, rechazo, pérdida y cierre | Documental; no probado. Broker puede rechazar protección |

Ningún punto se declara cerrado hasta completar las pruebas y una auditoría posterior.

## 12. Trazabilidad D-01…D-07

| Defecto | Estado | Cobertura V0.5 | Pendiente | Limitación |
|---|---|---|---|---|
| D-01 Lease/OnTimer | Cubierto documentalmente; pendiente de prueba | Sección 5 | Estrés, pausas, latencia y valores candidatos | Reinicio rompe continuidad |
| D-02 Slots | Cubierto documentalmente; pendiente de prueba | Sección 9 | Fallo en cada escritura, checksum y readback | No hay atomicidad física |
| D-03 Retcodes | Cubierto documentalmente; pendiente de tabla por broker | Sección 7.3 | Demo por broker/símbolo/build | Retcode puede no ser universal |
| D-04 Parciales | Cubierto documentalmente; pendiente de prueba | Sección 8 | Deals, tickets, historial retrasado | Posición no atribuible |
| D-05 Evidencia | Cubierto documentalmente; pendiente de prueba | Sección 10 | Corrupción, recuperación y alertas | Fallo físico puede destruir evidencia |
| D-06 Pruebas | Método definido; no ejecutado | Sección 13 | Casos con resultados observados | Strategy Tester no basta |
| D-07 Nonce | Cubierto documentalmente; decisión de persistencia abierta | Sección 9 | Replay y pérdida total | Puede requerir bloqueo permanente |

## 13. Pruebas y criterios

Cada caso debe conservar versión, commit, blob, cuenta, servidor, símbolo, timeframe, parámetros, estado inicial, fallo o acción, resultado esperado, resultado observado, journal, evidencia broker-side y criterio aprobado/suspendido.

El modelo determinista prueba estados, generaciones, checksums, idempotencia, fórmula y latch. La integración de terminal prueba Global Variables, mutex, `OnTimer()`, reinicios y dos instancias. La demo prueba broker, retcodes, parciales, desconexiones, historial y SL. La inyección interrumpe cada frontera.

Un caso de seguridad se aprueba solo cuando el resultado observado coincide con el esperado, la evidencia es recuperable y no existe contradicción broker-side. Ninguna prueba de rentabilidad compensa un fallo técnico.

## 14. Decisiones abiertas y responsables

| Decisión | Recomendación | Responsable | Riesgo de no decidir | Prueba de cierre |
|---|---|---|---|---|
| Valores de lease/timer | Probar 1 s / 1 s / 5 s / 3 s / 250 ms | Propietario con datos de demo | Falso takeover o ventana excesiva | Estrés y pausas |
| Mutex abandonado | No recuperar solo por timeout; takeover manual | Propietario | Doble ownership o bloqueo prolongado | Dos terminales y reaparición |
| Reloj | Monotónico de sesión; pared solo evidencia | Propietario | Lease falso tras salto | Reloj inválido y reboot |
| Payload/checksum | Serialización canónica y checksum aprobado | Propietario | Mezcla/corrupción silenciosa | Corrupción y bit flip |
| Retcodes | Tabla por broker, servidor, símbolo y build | Propietario con cuenta demo | Reintento inseguro | Retcodes reales documentados |
| SL sin referencia | `MANUAL_REVIEW`, sin cálculo automático | Propietario | Posición abierta sin protección | BUY/SELL sin referencia |
| Cierre de emergencia | Solo autorización demo específica | Propietario | Cierre ambiguo o no permitido | Parcial/rechazo/desconexión |
| Nueva época nonce | Persistencia fuera de slots o bloqueo permanente | Propietario | Replay tras pérdida total | Pérdida de ambos slots |
| Fault injection | Herramienta determinista para cada frontera | Propietario | Cobertura ilusoria | Matriz completa |
| Segundo terminal | Checklist operativo y bloqueo ante duda | Propietario | Doble operación no coordinada | Dos terminales |
| Flujos externos | Confirmar clasificación del broker | Propietario con broker | DD maquillado o bloqueo falso | Historial retrasado y duplicado |

Ninguna recomendación de esta tabla es una aprobación. Hasta que el propietario decida, se usa fail-closed.

## 15. Escenarios extremos y estado final

**Terminal detenido durante `OrderSend`:** `SEND_COMMITTED`; reconciliación; sin reenvío.

**Mutex vencido sin prueba de terminal detenido:** `MANUAL_REVIEW`; sin takeover automático.

**Instancia antigua reaparece después de takeover:** token/generación no coinciden; `NOT_OWNER`; no opera.

**Equity actualizada antes del historial:** corte incompleto; entradas bloqueadas; repetir lectura.

**Historial actualizado antes de equity:** corte incompleto; no mezclar; repetir lectura.

**Posición sin SL ni referencia:** `EMERGENCY`/`MANUAL_REVIEW`; sin entrada ni modificación heurística.

**Broker rechaza dos modificaciones:** alerta, `MANUAL_REVIEW`, sin tercer intento automático.

**Dos terminales distintos:** no se afirma exclusividad; bloqueo hasta comprobación manual.

**Pérdida de ambos slots:** no se recuperan permisos ni tokens; reconciliación y nueva época o bloqueo permanente.

## 16. Garantías no ofrecibles

La plataforma no permite garantizar exclusividad absoluta entre dos terminales, fencing atómico entre validación y solicitud ya enviada, atomicidad de varias Global Variables, durabilidad física absoluta, permanencia de Global Variables tras cuatro semanas, aceptación de SL o cierre durante toda desconexión o restricción broker, autenticación criptográfica de una Global Variable manual, conclusión por timeout de una orden no ejecutada, entrega completa y ordenada de `OnTradeTransaction()`, ni protección cuando no existe instancia autorizada y el broker rechaza toda modificación.

La respuesta segura es bloquear entradas, conservar evidencia, reconciliar y requerir intervención manual.

## 17. Changelog V0.4 → V0.5

- B-01: se añade `intentId`, correlación inequívoca, criterios de `REJECTED_FINAL` y tratamiento indefinido de ambigüedad.
- B-02: se detalla adquisición, renovación, expiración, mutex abandonado, takeover, reaparición, relojes y procedimiento fail-closed.
- B-03: se fija corte temporal, orden de lecturas, completitud, deduplicación, eventos tardíos y recuperación de línea base/peak.
- B-04: se definen validaciones de nivel, tabla de resultados por broker, conteo de intentos, permisos sin ownership y cierre ambiguo.
- D-01…D-07: se clasifican individualmente como cubiertos documentalmente, pendientes de prueba, pendientes de decisión o limitación.
- Se añaden matriz de requisitos, responsables de decisiones, escenarios extremos y garantías no ofrecibles.

V0.3 y V0.4 permanecen intactas como históricos.

## 18. Estado de aprobación

V0.5 es candidata a auditoría independiente. No está aprobada para programación, demo ni uso real. La documentación no demuestra que los mecanismos funcionen.

V1.06 continúa congelada. No se crea V1.07. No se modifica código, no se compila y no se ejecutan Strategy Tester ni backtests.
