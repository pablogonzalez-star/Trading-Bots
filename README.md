# Trading-Bots

Repositorio central para desarrollar, probar y documentar Expert Advisors (EAs) para MetaTrader 5.

## Objetivo

Desarrollar sistemas de trading mediante pruebas controladas, priorizando la protección del capital, la estabilidad y la transparencia de los resultados.

Todos los sistemas se probarán inicialmente en cuentas demo. No se utilizará dinero real durante esta fase de desarrollo.

## Proyectos

### 1. Grid EURUSD
Desarrollo y evaluación de un sistema Grid para EURUSD.

### 2. Trend Follower
Sistema de seguimiento de tendencias basado en rupturas Donchian, EMA y ADX.

### 3. Asian Breakout
Sistema de ruptura del rango de la sesión asiática.

## Reglas de desarrollo

1. Cada prueba tendrá una versión de código identificable.
2. Se modificará una característica principal por prueba.
3. Las comparaciones utilizarán los mismos datos y periodos.
4. Se conservarán los informes completos del Strategy Tester.
5. Se realizarán pruebas fuera de muestra.
6. No se aceptará una mejora sin comprobar también el riesgo y la estabilidad.
7. Ninguna versión oficial se modificará sin aprobación del usuario.

## Colaboración

- **ChatGPT:** desarrollo, revisión del código y análisis de resultados.
- **Claude:** segunda revisión crítica y detección de errores.
- **Manus:** análisis adicional y documentación.
- **Usuario:** ejecución de pruebas, supervisión y aprobación de cambios.

## Métricas de evaluación

- Net Profit
- Profit Factor
- Expected Payoff
- Balance Drawdown
- Equity Drawdown
- Número de operaciones
- Win Rate
- Beneficio medio y pérdida media
- Comisiones, spread y swaps
- Resultados fuera de muestra

## Control de versiones

Cada versión y cada prueba deben quedar identificadas. Se conservarán los códigos originales y los resultados para poder comparar y recuperar cualquier versión anterior.
