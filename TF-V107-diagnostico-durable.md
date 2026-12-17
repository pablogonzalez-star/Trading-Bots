# V1.07 DEMO — diagnóstico durable del Strategy Tester

Este cambio añade un CSV de observabilidad independiente del Journal. No cambia la estrategia, los parámetros, el límite de drawdown ni las reglas de trading.

## Archivo y ubicación

El EA abre un nombre único con el patrón:

`TF107_DIAG_<symbol>_<timeframe>_<magic>_<login>_<local_time>_<tick_count>.csv`

Se abre con `FILE_COMMON`, por lo que MetaTrader 5 lo guarda en la carpeta común de archivos (`Terminal\Common\Files`). En una instalación estándar, esa carpeta se puede localizar desde **Archivo → Abrir carpeta de datos** del terminal y subiendo hasta `Common\Files`. En Strategy Tester, el agente puede mostrar también una carpeta local propia; el log registra el nombre exacto, pero la recuperación debe comprobarse en la carpeta común del terminal/agente utilizado.

El archivo no sobrescribe ejecuciones anteriores: incorpora tiempo local y `GetTickCount()` en el nombre.

## Registros

El CSV contiene:

- `META`: identidad del EA, tester/terminal, Magic y parámetros de estrategia/riesgo.
- `BAR`: una fila por barra procesada, con equity, balance, peak, DD, estado, spread, indicadores, señales y motivo resumido.
- `DD_TRANSITION`: una sola fila cuando el DD activa el latch de 15%.
- `ENTRY_GATE`: autorización o puerta que bloquea una entrada (`DRAWDOWN_LATCHED`, persistencia, entorno, spread o revisión manual).
- `FINAL`: balance/equity, peak, DD, flags y código de desinicialización.

Cada fila hace `FileFlush()`. El cierre se ejecuta desde `OnDeinit()`.

## Fallo del logger

Si `FileOpen()` falla, el EA imprime una sola línea `DIAGNOSTIC_LOG_OPEN_FAILED` y continúa. Todas las funciones del logger son no bloqueantes para la operativa: un fallo de apertura no activa un bloqueo, no rechaza órdenes y no modifica el flujo de trading. Este commit no se ha compilado ni ejecutado en MT5/MetaEditor desde este entorno.

## Límites conocidos

El EA no expone mediante una API MQL5 estándar el intervalo solicitado del Strategy Tester; por eso el registro `META` marca `tester_interval=not_exposed_to_EA`. El intervalo debe conservarse junto con la configuración o el Journal de la corrida. El CSV registra razones de señal y puertas de seguridad; los detalles completos de ejecución y confirmación continúan en el Journal.
