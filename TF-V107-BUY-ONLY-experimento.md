# V1.07 BUY-only — especificación del experimento

## Identidad

- Baseline: `feature/trend-follower-v1.07-demo`, commit base `2ffe3ba2882cf4f66e25fb54c7bc1ca43ec35271`.
- Variante: `experiment/trend-follower-v1.07-buy-only`.
- Fuente: `Trend-Follower/TrendFollowerEA_v1.07_buy_only.mq5`.
- La baseline `TrendFollowerEA_v1.07_demo.mq5` no se modifica.

## Único cambio funcional

El único cambio está en `OnTick()`, en la rama que se ejecuta cuando `!hasPosition && !emergencyLock && !pendingEntryConfirmation`:

- Si `buySignal`, se mantiene `OpenPosition(ORDER_TYPE_BUY, atr)` sin cambios.
- Si `sellSignal`, la variante no llama a `OpenPosition(ORDER_TYPE_SELL, atr)` y registra `BUY_ONLY_SELL_ENTRY_DISABLED`.
- La rama de gestión de una posición existente permanece intacta. Por tanto, una señal contraria puede seguir cerrando una posición existente conforme a la lógica original; BUY-only solo impide nuevas aperturas SELL.
- El latch DD del 15%, SL, trailing, riesgo, spread, indicadores, cierre por señal contraria y reconciliación permanecen intactos.

## Comparación MT5 predefinida

Ejecutar baseline y BUY-only con la misma configuración y datos:

- `EURUSD,H1`, mismo broker/servidor y mismo modelado (`real ticks`).
- Mismos depósitos y moneda.
- Mismos costes observados: spread, comisión, swap y reglas de ejecución.
- Mismo EX5/compilador correspondiente a cada variante y conservar hashes de los binarios.
- Mismas fechas y mismos inputs baseline.
- Una ejecución por variante para cada ventana; no mezclar meses reiniciados como una curva continua.

### IS predefinido

- Ventanas mensuales disponibles de 2020: Q1, abril, mayo y julio–diciembre, manteniendo separadas las ventanas y sus depósitos.
- Ventanas julio–diciembre de 2023, 2024 y 2025.

### OOS predefinido

- Secuencia enero–junio de 2026, ejecutada de forma comparable en ambas variantes. Si se usan seis ejecuciones mensuales encadenadas, deben repetirse exactamente en baseline y BUY-only con el mismo balance inicial de cada mes. No comparar una corrida continua con seis reinicios.

## Métricas y decisión

Registrar por ventana y agregado: balance final, net profit, máximo DD, número de operaciones, expectancy, profit factor, win rate, BUY/SELL, costes y concentración del beneficio en las mejores operaciones.

BUY-only solo avanza si mejora expectancy y profit factor en OOS sin aumentar materialmente el máximo DD, sin depender de una o dos operaciones extremas y sin degradar de forma material la ventana OOS 2026. Si mejora solo IS o empeora OOS, se rechaza y se conserva la baseline.

No se permite optimizar otros parámetros ni probar variantes adicionales después de observar los resultados. No se ha compilado ni ejecutado en MetaEditor/MT5 desde este entorno.
