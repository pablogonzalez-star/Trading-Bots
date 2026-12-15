# Especificación técnica de arquitectura mínima auditable

**Proyecto:** Trend Follower EA  
**Documento:** `TF-V107-especificacion-arquitectura-minima-v0.4.md`  
**Versión documental:** V0.4  
**Fecha:** 2026-12-15  
**Estado:** candidata para auditoría independiente; no aprobada para programación  
**Relación:** nueva versión documental que conserva V0.3 intacta y resuelve normativamente B-01…B-04.  
**Autor:** Manus AI

## 1. Estado y alcance

V0.4 es una especificación, no una implementación. No contiene código MQL5 y no autoriza crear V1.07.

V1.06 permanece congelada. No se modifican sus fuentes, sus ramas de código ni sus commits. No se compila, no se ejecuta Strategy Tester y no se realizan backtests en esta fase.

La primera implementación prevista se limita a MetaTrader 5, cuentas Hedging, un terminal operativo por cuenta, un símbolo por instancia y un Magic Number por estrategia. No se gestiona Netting. El drawdown de protección pertenece a `cuenta + servidor`, no a símbolo, timeframe o Magic.

La restricción de un terminal por cuenta es operativa. Las Global Variables no se comparten entre dos terminales distintos. La arquitectura no promete exclusividad absoluta frente a un segundo terminal.

La estrategia permanece fuera de esta revisión: Donchian 20, EMA 200, ADX 14 con mínimo 20, ATR 14, SL inicial 2 ATR, trailing 3 ATR, riesgo 1 %, drawdown 15 %, spread máximo 30 puntos y Magic 20260101. V0.4 no modifica estos parámetros.

## 2. Principios e invariantes

Cualquier estado no cubierto por estas reglas bloquea nuevas entradas y conduce a reconciliación o `MANUAL_REVIEW`.

**I-01. Broker como fuente de verdad.** El broker determina la existencia y estado de posiciones, órdenes, deals y SL. El journal local conserva intención, evidencia, permisos y estado de recuperación.

**I-02. Autoridad.** Solo una instancia con ownership válido para `cuenta + servidor + símbolo + Magic` puede operar ese ámbito.

**I-03. Pérdida de autoridad.** Una instancia que no puede demostrar ownership válido pierde inmediatamente permisos de entrada, modificación, cierre y cancelación. Puede observar de forma pasiva.

**I-04. Lectura fallida.** Una lectura fallida, incompleta o inconsistente nunca equivale a ausencia de posiciones u órdenes.

**I-05. Persistencia previa.** Ninguna solicitud nueva puede salir sin intención persistida, releída y validada.

**I-06. Envío comprometido.** Antes de cualquier `OrderSend`, la intención debe estar en `SEND_COMMITTED`, persistida y verificada. Este estado significa que el envío puede haber comenzado; no demuestra que haya llegado al broker.

**I-07. No reenvío ambiguo.** `SEND_COMMITTED`, timeout, desconexión, error de transporte, respuesta local no concluyente o contradicción broker-side nunca permiten reenvío automático.

**I-08. Rechazo definitivo.** Solo un rechazo server-side concluyente, sin order, deal ni posición vinculados, con historial disponible y journal final verificado puede pasar a `REJECTED_FINAL`.

**I-09. Parciales.** Toda ejecución parcial se reconcilia y protege. No se cierra solo por ser inferior al volumen solicitado.

**I-10. SL monotónico.** Para BUY nunca se reduce el SL vivo. Para SELL nunca se aumenta el SL vivo.

**I-11. SL desconocido.** Si el SL real no puede leerse o verificarse, no se abren nuevas posiciones y se ejecuta el procedimiento de emergencia.

**I-12. Emergencia.** Una emergencia bloquea nuevas entradas. El `Position Guard` solo protege posiciones individualmente cuando conserva ownership y la acción está autorizada.

**I-13. Drawdown.** Un drawdown normalizado mayor o igual al 15 % activa un latch irreversible por `cuenta + servidor`.

**I-14. Latch antes de persistencia.** El latch se activa primero en memoria. Si persistirlo falla, la cuenta permanece bloqueada y pasa a `MANUAL_REVIEW`.

**I-15. Autorización.** Solo una autorización manual ligada a cuenta, servidor, generación, época y objetivo correctos puede reanudar una fase bloqueada. Un token cuyo consumo sea incierto queda inutilizable.

**I-16. Señales.** Un bloqueo solo por spread puede reevaluarse dentro de la barra. Un `signalId` impide duplicar la intención.

**I-17. Pruebas.** La seguridad técnica precede a estrategia y rentabilidad. Ningún resultado financiero compensa un fallo de ownership, persistencia, ambigüedad, SL o emergencia.

## 3. Estados, transiciones y permisos

### 3.1 Estados operativos

| Estado | Lectura broker | Protección | Nuevas entradas | Salida |
|---|---:|---:|---:|---|
| `NOT_OWNER` | Pasiva | No | No | Ownership adquirido o detención |
| `RUNNING` | Sí | Sí | Sí, tras gates | Pendiente, emergencia, latch o pérdida de lease |
| `ENTRY_PENDING` | Sí | Sí | No | Confirmación, rechazo final, emergencia o pérdida de lease |
| `EMERGENCY` | Sí | Sí, por posición y permiso | No | Todas las posiciones resueltas o revisión manual |
| `DD_LATCHED` | Sí | Sí | No | Nueva autorización válida y reconciliación |
| `MANUAL_REVIEW` | Sí | Solo acciones autorizadas | No | Resolución explícita o detención |
| `BROKER_STATE_UNKNOWN` | Controlada y pasiva | No hasta lectura válida | No | Lectura completa o revisión manual |
| `TAKEOVER_PENDING` | Sí, pasiva | No | No | Takeover manual completo |

Una posición no leída es una posición no resuelta. Una emergencia solo puede salir cuando existe un resultado individual para cada posición candidata o cuando todas las excepciones están documentadas y el estado pasa a `MANUAL_REVIEW`.

### 3.2 Estados de intención

| Estado | Significado | Acción |
|---|---|---|
| `NONE` | Sin intención pendiente | Evaluar señal solo en `RUNNING` |
| `SAVED` | Intención completa escrita y validada | Preparar compromiso de envío |
| `SEND_COMMITTED` | El envío puede haber comenzado; resultado desconocido | Reconciliar; nunca reenviar automáticamente |
| `ACCEPTED_RECONCILING` | Solicitud aceptada o colocada, estado final pendiente | Reconciliar y proteger parciales |
| `CONFIRMED` | Posición y protección confirmadas | Persistir cierre y pasar a `NONE` |
| `REJECTED_FINAL` | Rechazo definitivo sin evidencia de ejecución | Persistir cierre y pasar a `NONE` |
| `CORRUPT` | Journal no verificable | Emergencia o revisión manual |

### 3.3 Permisos de `MANUAL_REVIEW`

| Acción | Ownership válido | Sin ownership |
|---|---:|---:|
| Leer posiciones, órdenes, deals y SL | Sí | Sí, pasiva |
| Reconciliar | Sí | Sí, pasiva |
| Mejorar SL conocido | Sí y causa autorizada | No |
| Restaurar SL menos protector | No | No |
| Reintentar protección | Sí, máximo establecido | No |
| Abrir entrada | No | No |
| Cancelar orden | Autorización específica | No |
| Cerrar posición | Autorización específica | No |
| Transferir ownership | No automático | Solo procedimiento manual |

## 4. B-01: protocolo de envío comprometido

### 4.1 Payload previo a `OrderSend`

Antes de enviar, el payload persistido debe contener schema, generación, cuenta, servidor, símbolo, timeframe, Magic, `signalId`, dirección, volumen solicitado, precio o política de precio, SL propuesto, desviación, token y generación de ownership, estado anterior, estado `SEND_COMMITTED`, timestamp monotónico y de servidor si está disponible, longitud y checksum.

El EA construye el payload completo en memoria, escribe todos sus campos, comprueba cada retorno, relee todos los campos y recalcula el checksum. Solo entonces puede llamar a `OrderSend`.

### 4.2 Puerta única de envío

Todas las rutas que puedan crear una entrada llaman a una única operación lógica `SendGate`. La puerta verifica, en este orden:

1. cuenta Hedging y ámbito correcto;
2. estado `RUNNING`;
3. ownership y generación válidos;
4. latch de drawdown inactivo;
5. broker-state conocido;
6. señal y spread válidos;
7. intención `SAVED` completa;
8. transición persistida y verificada a `SEND_COMMITTED`;
9. lectura final de ownership y latch;
10. una única llamada de envío para esa generación de intención.

Ningún callback, recuperación, reintento, `OnTradeTransaction()`, ruta de emergencia o handler alternativo puede crear una entrada fuera de `SendGate`.

### 4.3 Reinicios y reconciliación

Si el terminal cae antes de persistir `SEND_COMMITTED`, la intención no queda autorizada para envío posterior sin volver a pasar por el flujo normal. Si cae después de persistirlo y antes de `OrderSend`, el estado se trata como potencialmente enviado. Si cae durante o después de `OrderSend`, también se trata como potencialmente enviado.

Al reiniciar, `SEND_COMMITTED` obliga a consultar órdenes activas e históricas, deals, posiciones, historial y journal. Se relacionan símbolo, Magic, dirección, volumen, `ORDER_POSITION_ID`, `DEAL_POSITION_ID`, order ticket, deal ticket y `POSITION_IDENTIFIER`.

Se clasifica como `CONFIRMED` cuando existe evidencia broker-side suficiente de posición y SL válido. Se clasifica como `REJECTED_FINAL` cuando existe rechazo server-side concluyente, no existe order, deal ni posición vinculados, el historial está disponible y el cierre del journal se verifica. Cualquier contradicción o dato incompleto permanece en `SEND_COMMITTED` o `ACCEPTED_RECONCILING`.

Nunca se reenvía automáticamente una intención si no puede demostrarse que la solicitud anterior no llegó al broker. La plataforma no ofrece ejecución exactamente una vez en este escenario; la garantía buscada es no duplicar por reenvío ambiguo.

### 4.4 Pruebas B-01

Deben inyectarse interrupciones justo antes de persistir, después de persistir, entre la lectura final y `OrderSend`, durante la llamada, inmediatamente después, después de ejecución broker-side y antes de registrar la respuesta. También se prueba respuesta local perdida, parcial y rechazo contradictorio.

El criterio de aprobado es que una intención tenga como máximo una solicitud enviada y ninguna segunda orden automática después de reinicio.

## 5. B-02: ownership, lease y mutex

### 5.1 Registro y generaciones

El ownership se identifica por `cuenta + servidor + símbolo + Magic`. El registro activo contiene `ownerToken`, `leaseGeneration`, `leaseUntil`, `heartbeatAt`, estado, identidad completa, versión, longitud y checksum. El registro se publica como payload inmutable por generación.

El puntero activo y el payload no se consideran una sola transacción física. Por eso una lectura acepta el lease solo si lee el puntero, carga el payload, valida checksum y vuelve a leer el puntero con el mismo valor y generación.

### 5.2 Mutex de publicación

El mutex de coordinación se aprovisiona antes de operar. Tiene nombre estable, token de mutex, generación, estado, vencimiento de sesión, longitud y checksum. Se adquiere mediante `GlobalVariableSetOnCondition()` sobre una variable existente.

La adquisición y publicación siguen este orden:

1. Verificar que la variable de mutex y el puntero de ownership existen y tienen formato válido.
2. Adquirir el mutex mediante CAS sobre el valor esperado.
3. Leer y validar el ownership activo.
4. Reservar el slot candidato con token y generación de reserva.
5. Escribir el payload completo de la nueva generación.
6. Releerlo y validar todos los campos y checksum.
7. Publicar el puntero activo mediante CAS, solo si el puntero anterior sigue siendo el esperado.
8. Releer puntero y payload y exigir coincidencia.
9. Publicar heartbeat de la nueva generación.
10. Liberar el mutex mediante CAS.

`GlobalVariableSet()` nunca reinicializa silenciosamente una variable de coordinación que ya contiene ownership válido. Si el mutex, puntero o payload no puede validarse, no se opera.

### 5.3 Mutex abandonado y recuperación

Un vencimiento temporal no demuestra por sí solo que el propietario murió. Para recuperar un mutex deben cumplirse todas estas condiciones:

- el mutex está vencido según un reloj monotónico válido de la sesión;
- no existe heartbeat válido de la misma generación dentro de la ventana;
- el registro de ownership se lee completo y no muestra una renovación posterior;
- el terminal anterior está confirmado como detenido o el operador ejecuta el procedimiento manual de takeover;
- no existe una posición, orden o solicitud ambigua que permita takeover automático.

Si no puede demostrarse la detención del propietario o la lectura es incompleta, el mutex queda bloqueado y se pasa a `MANUAL_REVIEW`. No se sustituye un token solo por el paso del tiempo.

Una instancia que reaparece debe comparar token, generación y puntero actuales. Si ya no coinciden, pierde permisos y no intenta recuperar el ownership antiguo.

### 5.4 Valores candidatos para pruebas, no validados

Para una primera demo se proponen estos valores iniciales:

| Parámetro | Candidato de prueba |
|---|---:|
| Periodo `OnTimer()` | 1 s |
| Renovación objetivo | cada 1 s |
| Lease | 5 s |
| Ventana de heartbeat aceptable | 3 s |
| Duración máxima del handler | 250 ms |
| Lectura posterior obligatoria | antes de cada solicitud |

Estos valores no son parámetros aprobados. Deben medirse en demo con latencia broker-side, pausas del terminal, carga de journal y comportamiento de `OnTimer()`. Si las mediciones no permiten una separación segura, se bloquea la operación.

El reloj monotónico de sesión detecta pausas mediante `GetTickCount64()` si avanza de forma válida. El reloj de pared solo sirve para evidencia. Un salto, desbordamiento, ausencia de avance o reinicio impide demostrar continuidad y conduce a `NOT_OWNER`, `BROKER_STATE_UNKNOWN` o takeover manual según la evidencia.

### 5.5 Dos terminales y limitación de fencing

Dos terminales distintos no comparten Global Variables. El protocolo no puede impedir técnicamente que ambos crean registros locales ni puede hacer fencing atómico frente a una solicitud ya enviada al broker. La política segura es no operar hasta confirmar un solo terminal. Si no puede confirmarse, se bloquean nuevas entradas y se requiere revisión manual.

### 5.6 Pruebas B-02

Se prueban adquisiciones simultáneas, renovación simultánea, interrupciones en cada paso, payload mezclado, checksum incorrecto, CAS fallido, mutex abandonado, terminal detenido, terminal reactivado, dos terminales distintos, reloj no monotónico y reaparición de una instancia antigua.

El criterio de aprobado es que ninguna instancia acepte metadatos mezclados, que una generación perdida bloquee sus permisos y que no se afirme exclusividad absoluta donde MT5 no puede garantizarla.

## 6. B-03: drawdown normalizado y latch

### 6.1 Unidad y línea base

El cálculo usa la equity de la cuenta en la moneda de la cuenta. La línea base se crea al inicializar por primera vez un registro válido. Si no existe una línea base verificable, no se abren entradas.

Sea `F(t)` el flujo neto de capital externo confirmado desde la línea base. Depósitos y créditos de capital son positivos. Retiradas y débitos de capital son negativos. Sea `E(t)` la equity broker-side. La equity normalizada es:

```text
E_norm(t) = E(t) - F(t)
Peak(t) = max(Peak(t-1), E_norm(t))
DD(t) = max(0, (Peak(t) - E_norm(t)) / Peak(t))  si Peak(t) > 0
```

Si `Peak(t) <= 0`, no se permite calcular un porcentaje de riesgo válido y se pasa a `MANUAL_REVIEW`.

Las operaciones manuales y otros EAs forman parte de `E(t)` porque el límite protege la cuenta completa. No son flujos externos. Un ajuste o crédito solo se trata como flujo si el historial broker-side lo identifica inequívocamente.

### 6.2 Identificación y deduplicación de flujos

Cada flujo se identifica por ticket o identificador histórico del broker, tipo, hora, importe, moneda y referencia disponible. El journal conserva el conjunto de identificadores ya contabilizados. Un evento repetido no vuelve a modificar `F(t)`.

Si el historial está incompleto, una operación no puede clasificarse, una moneda no coincide o la lectura de equity falla, no se estima. Se bloquean nuevas entradas y se pasa a `MANUAL_REVIEW`. Un flujo recién observado se incorpora antes de actualizar el peak y antes de evaluar la siguiente entrada.

### 6.3 Actualización, persistencia y latch

La equity, flujos, `E_norm`, peak y drawdown se actualizan en cada evaluación válida de cuenta y obligatoriamente antes de cada nueva entrada. El resultado se escribe, se relee y se valida antes de autorizar la entrada. Si el resultado es mayor o igual a 15 %, se activa primero en memoria `DD_LATCHED`, se bloquean entradas y después se persiste.

El latch es único por `cuenta + servidor`, con generación, hora, peak, equity, drawdown, evidencia y checksum. Ninguna instancia puede liberarlo por recuperar equity, recibir un depósito o restaurar un slot antiguo.

Tras reinicio, un latch válido se restaura. Sin latch pero con peak y flujo completos, se recalcula. Sin línea base, peak, historial o lectura completa, se bloquea. La reanudación solo puede ocurrir por autorización manual de nueva época, generación correcta y estado broker-side reconciliado.

### 6.4 Ejemplos

Si el peak normalizado es 10.000 y la equity actual es 8.500 sin flujo externo, el drawdown es 15 %. El latch se activa porque el límite es inclusivo.

Si se depositan 2.000 cuando el peak normalizado es 10.000 y la equity pasa a 12.000, `F=2.000`, `E_norm=10.000`; el depósito no crea un beneficio ficticio. Si después la equity es 8.500, `E_norm=6.500` y el drawdown frente a 10.000 es 35 %.

Si se retiran 1.000 desde un peak normalizado de 10.000 y la equity pasa de 10.000 a 9.000 solo por la retirada, `F=-1.000`, `E_norm=10.000`; la retirada no crea una pérdida ficticia. Una pérdida posterior hasta 8.500 produce `E_norm=9.500`, drawdown 5 %.

Un flujo no clasificable no se usa para maquillar ni calcular el drawdown: bloquea la operativa.

### 6.5 Pruebas B-03

Se prueban exactamente 15 %, superior a 15 %, operaciones manuales y otros EAs, depósitos, retiradas, créditos, débitos, ajustes, flujos duplicados, historial incompleto, reinicio antes y después del latch, pérdida del latch, fallo de persistencia y recuperación de equity.

El criterio de aprobado es que los resultados sean deterministas, que el latch nunca se libere automáticamente y que ningún flujo se contabilice dos veces.

## 7. B-04: Stop Loss y cierre de emergencia

### 7.1 Estados del SL

`SL_CONFIRMADO` significa que el broker ha leído un precio válido para la posición actual. `SL_AUSENTE` significa que el broker confirma que no existe SL. `SL_INVALIDO` significa que existe un valor pero no cumple tick, lado o restricciones broker. `SL_DESCONOCIDO` significa que la lectura no es fiable o no se puede relacionar con la posición.

Un snapshot local nunca convierte por sí solo un SL en confirmado.

### 7.2 Jerarquía de referencias

La prioridad es:

1. SL broker-side actual leído y confirmado.
2. SL broker-side confirmado en una lectura inmediatamente anterior para el mismo `POSITION_IDENTIFIER`.
3. Referencia persistida vinculada a `POSITION_IDENTIFIER`, símbolo, Magic, dirección y generación, si no degrada el valor vivo.
4. Sin referencia válida: no se inventa un nivel.

Para restaurar deben coincidir posición, dirección, símbolo, Magic, identificador estable, generación y referencia. El ticket operativo se actualiza desde el broker y no sustituye a `POSITION_IDENTIFIER`.

### 7.3 Política por situación

| Situación | Acción |
|---|---|
| SL válido confirmado | No degradar; solo mejorar si la política lo permite |
| SL inválido con referencia válida | Un intento de restauración monotónica tras lectura nueva |
| SL ausente con referencia válida | Un intento de restauración monotónica tras lectura nueva |
| SL ausente sin referencia | `MANUAL_REVIEW`; no calcular por defecto |
| SL desconocido | No actuar sobre una suposición; releer y pasar a emergencia/revisión |
| Primer rechazo | Registrar, releer posición y retcode |
| Segundo intento | Solo si la posición sigue abierta, ownership es válido, la cotización y restricciones fueron releídas y el nuevo nivel sigue siendo monotónico |
| Segundo rechazo | No más modificaciones automáticas; alerta y `MANUAL_REVIEW` |

Se permite como máximo un intento inicial y un segundo intento condicionado. Un resultado local falso, timeout o aceptación sin lectura posterior no confirma protección. Para BUY, `SL_nuevo >= SL_vivo`; para SELL, `SL_nuevo <= SL_vivo`.

### 7.4 Posición sin SL y sin referencia

La posición pasa a `EMERGENCY` y después a `MANUAL_REVIEW` si no existe una política de cálculo previamente aprobada. Se bloquean nuevas entradas. No se modifica por heurística de símbolo, Magic o proximidad temporal. No se declara protegida.

El riesgo residual se acepta explícitamente: la posición puede permanecer abierta sin protección hasta intervención manual porque modificar una posición sin propiedad o nivel demostrable podría causar daño mayor.

### 7.5 Cierre de emergencia

El cierre solo se permite con autorización específica de la política de demo, ownership válido y lectura broker-side completa. Es una operación independiente. Timeout, desconexión, rechazo o cierre parcial dejan el estado ambiguo y no permiten reenvío automático.

Un cierre parcial se reconcilia por deals, volumen restante y `POSITION_IDENTIFIER`. Si el broker rechaza el cierre, se registra el retcode, se bloquean nuevas entradas y se alerta al operador. El cierre no se usa como sustituto automático de una política de SL no aprobada.

### 7.6 Alertas y pruebas B-04

Una alerta debe incluir cuenta, servidor, símbolo, Magic, `POSITION_IDENTIFIER`, ticket, lado, volumen, SL observado, referencia usada, retcode, número de intentos, hora y acción requerida.

Se prueban BUY y SELL con SL válido, inválido, ausente, desconocido y sin referencia; stops level, freeze level, cotización cambiante, rechazo, desconexión, reinicio, discrepancia entre snapshot y broker, cierre parcial, cierre ambiguo y rechazo persistente.

## 8. Órdenes, parciales e identificadores

La relación utiliza `signalId`, order ticket, deal ticket, `POSITION_IDENTIFIER`, `POSITION_TICKET`, `ORDER_POSITION_ID` y `DEAL_POSITION_ID`. `POSITION_IDENTIFIER` es la identidad principal durante la vida de la posición; el ticket operativo se refresca desde el broker.

`OnTradeTransaction()` solo registra observaciones y marca reconciliación. Puede llegar fuera de orden y perder eventos por cola limitada. La decisión final consulta el estado actual del broker e historial.

Los deals se procesan de forma idempotente. Un deal repetido no suma volumen dos veces. Una ejecución parcial se protege individualmente. Varias posiciones para una intención conducen a emergencia y registro de cada identificador, no a elegir una por enumeración.

## 9. Persistencia y recuperación

Se mantienen dos slots con schema, generation, estado operativo, estado de intención, signalId, latch, emergencia, ownership observado, tickets, identificadores, volúmenes, lado, precios, SL, timestamps, longitud y checksum. Los identificadores de 64 bits se representan mediante dos mitades de 32 bits o bytes de longitud fija.

La escritura lee y valida ambos slots, elige el destino, adquiere el mutex, invalida el marcador destino, verifica la invalidación, construye el payload, incrementa generación, escribe todos los campos, relee y valida checksum, publica marcador, llama a `GlobalVariablesFlush()` y vuelve a leer todo.

Si un slot se corrompe, se usa el otro solo para datos operativos. Los estados `DD_LATCHED`, `EMERGENCY`, `MANUAL_REVIEW`, `SEND_COMMITTED` y autorizaciones consumidas o inciertas son monotónicos. Un slot antiguo no puede liberarlos.

Si ambos slots son inválidos o han desaparecido, no se abren entradas, se consulta el broker, las posiciones pasan a emergencia y sin exposición se requiere registro inicial verificado. Las Global Variables que no se acceden durante cuatro semanas pueden desaparecer. `GlobalVariablesFlush()` no garantiza durabilidad física.

## 10. Evidencia

Cada transición conserva versión, commit/blob de referencia, cuenta, servidor, símbolo, timeframe, Magic, token, generación, estado anterior/nuevo, signalId, retcodes, order/deal/position identifiers, volumen, precios, SL, slot, checksum, lecturas posteriores, relojes y resultado esperado/observado.

La evidencia local debe ser recuperable, íntegra y suficiente para reconstruir el incidente. Un fallo físico puede destruirla; por eso la arquitectura no afirma durabilidad absoluta.

## 11. Matriz de trazabilidad B-01…B-04

| Requisito | Regla V0.4 | Evidencia | Prueba pendiente | Limitación |
|---|---|---|---|---|
| B-01 | `SEND_COMMITTED` antes de `OrderSend`, puerta única y no reenvío | Payload, checksum, signalId, consultas broker-side | Fronteras de interrupción y reinicio | No hay exactly-once broker-side |
| B-02 | Payload de lease inmutable, mutex, CAS, doble lectura y takeover conservador | Token, generación, puntero, heartbeat, checksum | Carreras, mutex abandonado, reloj y dos terminales | No hay fencing absoluto |
| B-03 | Equity normalizada, flujos deduplicados, peak y latch compartido | Flujos, equity, peak, fórmula, generación de latch | Casos numéricos, reinicios y persistencia | Clasificación broker puede fallar |
| B-04 | Matriz de SL, máximo de dos intentos, revisión y cierre ambiguo | SL vivo, referencia, retcode, intento, lectura posterior | BUY/SELL, rechazos, freeze, cierre parcial | Broker puede rechazar toda protección |

Ningún punto se declara cerrado por esta tabla. El estado documental no sustituye las pruebas.

## 12. Trazabilidad D-01…D-07

| Defecto | Estado en V0.4 | Cobertura | Evidencia o prueba pendiente | Residual |
|---|---|---|---|---|
| D-01 Lease/OnTimer | Cubierto documentalmente; no probado | Secciones 5.3–5.4 | Medición de valores candidatos en demo | Reinicio rompe continuidad |
| D-02 Dos slots | Cubierto documentalmente; no probado | Sección 9 | Inyección en cada paso | Sin atomicidad física |
| D-03 Retcodes | Cubierto documentalmente; no probado | Secciones 4.3 y 8 | Tabla broker-side por resultado | Eventos fuera de orden |
| D-04 Parciales | Cubierto documentalmente; no probado | Sección 8 | Deals, tickets, historial incompleto | Posición no atribuible |
| D-05 Evidencia | Cubierto documentalmente; no probado | Sección 10 | Corrupción, truncado, recuperación | Fallo físico |
| D-06 Pruebas | Cubierto como método; no ejecutado | Sección 13 | Casos con versión, blob y resultado | Demo y broker condicionan resultados |
| D-07 Nonce | Cubierto documentalmente; no probado | Sección 14 | Replay, pérdida total y nueva época | Requiere marca fuera de slots o bloqueo |

## 13. Plan de pruebas y criterios de aceptación

### 13.1 Modelo determinista

Debe probar estados, transiciones, generaciones, checksums, idempotencia de deals, latch, `signalId`, fórmula de drawdown y permisos. Cada caso incluye estado inicial, entrada, fallo, estado esperado y evidencia.

### 13.2 Integración de terminal

Debe probar Global Variables, aprovisionamiento, mutex, `OnTimer()`, pausas, reinicios, dos instancias y pérdida de slots. El Strategy Tester no sustituye estas pruebas.

### 13.3 Demo con broker

Debe probar retcodes, parciales, desconexión, historial, SL rechazado, stops level, freeze level, cierre parcial y recuperación manual. Se conserva cuenta, servidor, símbolo, timeframe, parámetros, diario y resultado.

### 13.4 Inyección de fallos

Debe poder interrumpir cada paso de persistencia, adquisición, publicación, renovación, `SEND_COMMITTED`, llamada al broker y reconciliación. Un caso aprobado exige resultado esperado, observado y evidencia broker-side.

La seguridad técnica debe aprobarse antes de señales, rendimiento, drawdown estratégico, profit factor o rentabilidad.

## 14. Decisiones abiertas

Estas decisiones siguen abiertas y requieren aprobación humana antes del código:

1. **Valores de lease y timer.** Candidatos: `OnTimer=1 s`, renovación cada `1 s`, lease `5 s`, heartbeat aceptable `3 s`, handler máximo `250 ms`. Deben medirse en demo. Riesgo: bloquear por parámetros demasiado estrictos o dejar una ventana demasiado grande.
2. **Reloj y pausas.** Se recomienda `GetTickCount64()` para monotonicidad de sesión y reloj de pared solo para evidencia. Falta aprobar tolerancia ante pausas y saltos.
3. **Mutex abandonado.** Se recomienda no recuperar solo por timeout; hace falta aprobar el procedimiento manual para confirmar terminal detenido.
4. **Payload y checksum.** Falta elegir serialización canónica, endianess, checksum y formato final de identificadores.
5. **SL sin referencia.** Se recomienda `MANUAL_REVIEW` sin cálculo automático. Cualquier fórmula de emergencia requiere una política de riesgo aprobada.
6. **Cierre de emergencia.** Se recomienda no automático por defecto. Falta aprobar qué autorización de demo puede solicitarlo.
7. **Nueva época de autorización.** Falta decidir el medio persistente fuera de los slots o aceptar bloqueo permanente tras pérdida total.
8. **Inyección de fallos.** Falta elegir herramienta y procedimiento. Debe cubrir modelo, terminal y demo.
9. **Segundo terminal.** Falta aprobar checklist de comprobación y qué evidencia será suficiente.
10. **Flujos externos.** La fórmula está definida, pero debe confirmarse que el historial del broker clasifica créditos, débitos y ajustes de la cuenta objetivo.

Una propuesta no es una aprobación. Ninguna decisión abierta autoriza programación.

## 15. Limitaciones técnicas

V0.4 no puede garantizar exclusividad absoluta frente a dos terminales distintos, fencing atómico entre validación y solicitud ya enviada, atomicidad de varias Global Variables, durabilidad absoluta ante fallo físico, conservación de Global Variables tras cuatro semanas, aceptación broker-side de SL o cierre durante desconexión, autenticación criptográfica de autorización local, conclusión por timeout de una orden no ejecutada, orden completo de `OnTradeTransaction()` ni protección cuando ownership se pierde y no existe takeover autorizado.

La respuesta segura ante estas limitaciones es bloquear nuevas entradas, conservar evidencia, reconciliar con broker y requerir `MANUAL_REVIEW`.

## 16. Changelog V0.3 → V0.4

- B-01: se añade `SEND_COMMITTED`, payload previo, puerta única, estados tras reinicio y prohibición de reenvío.
- B-02: se añade registro de lease inmutable por generación, mutex, doble lectura, recuperación conservadora y valores candidatos de prueba.
- B-03: se añade fórmula de equity normalizada, línea base, deduplicación de flujos, ejemplos, actualización y latch compartido.
- B-04: se añade definición de estados de SL, jerarquía de referencias, máximo de dos intentos, alertas, revisión y cierre ambiguo.
- D-01…D-07: se añade estado individual, cobertura, evidencia pendiente y limitación residual.
- Se añade matriz de trazabilidad B-01…B-04, decisiones abiertas y plan de pruebas.

V0.3 se conserva sin modificaciones como histórico.

## 17. Estado de aprobación

V0.4 es una especificación documental candidata a auditoría independiente. No está aprobada para programación, demo ni uso real. La publicación no demuestra que sus mecanismos funcionen.

V1.06 continúa congelada. No se crea V1.07. No se modifica código, no se compila y no se ejecutan Strategy Tester ni backtests.
