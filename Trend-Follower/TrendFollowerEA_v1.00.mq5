//+------------------------------------------------------------------+
//|                                              TrendFollowerEA.mq5 |
//|  EA educativo: Donchian breakout + filtro EMA/ADX + ATR stop     |
//|  Uso: gráfico H4 (o D1), un EA por símbolo. Probar primero en    |
//|  Strategy Tester y en cuenta DEMO.                               |
//+------------------------------------------------------------------+
#property copyright "Educational"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>

//--- Estrategia
input group "Estrategia"
input int    InpDonchianPeriod = 20;    // Periodo del canal Donchian (ruptura)
input int    InpEmaPeriod      = 200;   // EMA filtro de tendencia
input int    InpAdxPeriod      = 14;    // Periodo ADX
input double InpAdxMin         = 20.0;  // ADX mínimo para operar
input int    InpAtrPeriod      = 14;    // Periodo ATR
input double InpAtrStopMult    = 2.0;   // Stop inicial = ATR x mult
input double InpAtrTrailMult   = 3.0;   // Trailing = ATR x mult

//--- Riesgo
input group "Riesgo"
input double InpRiskPercent    = 1.0;   // % de equity arriesgado por operación
input double InpMaxDrawdownPct = 15.0;  // Pausa nuevas entradas si DD supera este %
input int    InpMaxSpread      = 30;    // Spread máximo en puntos (0 = sin límite)
input ulong  InpMagic          = 20260101; // Magic number

//--- Variables globales
CTrade   trade;
int      hEma, hAdx, hAtr;
datetime lastBarTime = 0;
double   peakEquity  = 0.0;

//+------------------------------------------------------------------+
int OnInit()
  {
   hEma = iMA(_Symbol, _Period, InpEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hAdx = iADX(_Symbol, _Period, InpAdxPeriod);
   hAtr = iATR(_Symbol, _Period, InpAtrPeriod);

   if(hEma == INVALID_HANDLE || hAdx == INVALID_HANDLE || hAtr == INVALID_HANDLE)
     {
      Print("Error creando indicadores");
      return INIT_FAILED;
     }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(20);
   trade.SetTypeFillingBySymbol(_Symbol);

   peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   IndicatorRelease(hEma);
   IndicatorRelease(hAdx);
   IndicatorRelease(hAtr);
  }

//+------------------------------------------------------------------+
//| Detecta vela nueva                                               |
//+------------------------------------------------------------------+
bool IsNewBar()
  {
   datetime t = iTime(_Symbol, _Period, 0);
   if(t != lastBarTime)
     {
      lastBarTime = t;
      return true;
     }
   return false;
  }

//+------------------------------------------------------------------+
//| Lee un valor de un buffer de indicador (shift 1 = vela cerrada)  |
//+------------------------------------------------------------------+
bool GetValue(int handle, int buffer, int shift, double &value)
  {
   double buf[1];
   if(CopyBuffer(handle, buffer, shift, 1, buf) != 1)
      return false;
   value = buf[0];
   return true;
  }

//+------------------------------------------------------------------+
//| Busca la posición de este EA en este símbolo                     |
//+------------------------------------------------------------------+
bool GetPosition(ulong &ticket, ENUM_POSITION_TYPE &type)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == (long)InpMagic)
        {
         ticket = tk;
         type   = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         return true;
        }
     }
   return false;
  }

//+------------------------------------------------------------------+
//| Calcula lotes para arriesgar X% del equity hasta el stop         |
//+------------------------------------------------------------------+
double CalcLots(double stopDistance)
  {
   double equity    = AccountInfoDouble(ACCOUNT_EQUITY);
   double riskMoney = equity * InpRiskPercent / 100.0;

   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0 || tickValue <= 0 || stopDistance <= 0)
      return 0.0;

   double lossPerLot = (stopDistance / tickSize) * tickValue;
   double lots       = riskMoney / lossPerLot;

   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);

   lots = MathFloor(lots / step) * step;   // redondeo hacia abajo
   if(lots < minLot) return 0.0;           // no se puede respetar el riesgo
   if(lots > maxLot) lots = maxLot;

   return NormalizeDouble(lots, 2);
  }

//+------------------------------------------------------------------+
//| Filtros de riesgo para abrir operaciones                         |
//+------------------------------------------------------------------+
bool TradingAllowed()
  {
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(equity > peakEquity) peakEquity = equity;

   double ddPct = (peakEquity - equity) / peakEquity * 100.0;
   if(ddPct >= InpMaxDrawdownPct)
     {
      Comment("EA en pausa: drawdown ", DoubleToString(ddPct, 1), "%");
      return false;
     }
   Comment("");

   if(InpMaxSpread > 0)
     {
      long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
      if(spread > InpMaxSpread) return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Trailing stop basado en ATR (solo se mueve a favor)             |
//+------------------------------------------------------------------+
void ManageTrailing(ulong ticket, ENUM_POSITION_TYPE type, double atr)
  {
   if(!PositionSelectByTicket(ticket)) return;

   double close1    = iClose(_Symbol, _Period, 1);
   double currentSL = PositionGetDouble(POSITION_SL);
   double tp        = PositionGetDouble(POSITION_TP);
   double point     = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minDist   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;

   if(type == POSITION_TYPE_BUY)
     {
      double newSL = NormalizeDouble(close1 - InpAtrTrailMult * atr, _Digits);
      double bid   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(newSL > currentSL && newSL < bid - minDist)
         trade.PositionModify(ticket, newSL, tp);
     }
   else
     {
      double newSL = NormalizeDouble(close1 + InpAtrTrailMult * atr, _Digits);
      double ask   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if((currentSL == 0.0 || newSL < currentSL) && newSL > ask + minDist)
         trade.PositionModify(ticket, newSL, tp);
     }
  }

//+------------------------------------------------------------------+
//| Abre operaciones                                                 |
//+------------------------------------------------------------------+
void OpenBuy(double atr)
  {
   double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double dist = InpAtrStopMult * atr;
   double sl   = NormalizeDouble(ask - dist, _Digits);
   double lots = CalcLots(dist);
   if(lots <= 0.0) { Print("Lotes = 0, no se abre BUY"); return; }
   trade.Buy(lots, _Symbol, ask, sl, 0.0, "TrendFollower BUY");
  }

void OpenSell(double atr)
  {
   double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double dist = InpAtrStopMult * atr;
   double sl   = NormalizeDouble(bid + dist, _Digits);
   double lots = CalcLots(dist);
   if(lots <= 0.0) { Print("Lotes = 0, no se abre SELL"); return; }
   trade.Sell(lots, _Symbol, bid, sl, 0.0, "TrendFollower SELL");
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   // Solo actuamos una vez por vela, con datos de la vela cerrada
   if(!IsNewBar()) return;

   // Mínimo de barras necesarias
   if(Bars(_Symbol, _Period) < InpEmaPeriod + InpDonchianPeriod + 10) return;

   double ema, adx, atr;
   if(!GetValue(hEma, 0, 1, ema)) return;
   if(!GetValue(hAdx, 0, 1, adx)) return;   // buffer 0 = ADX principal
   if(!GetValue(hAtr, 0, 1, atr)) return;

   double close1 = iClose(_Symbol, _Period, 1);

   // Canal Donchian: máximo/mínimo de N velas ANTERIORES a la vela de señal
   int idxHigh = iHighest(_Symbol, _Period, MODE_HIGH, InpDonchianPeriod, 2);
   int idxLow  = iLowest(_Symbol, _Period, MODE_LOW,  InpDonchianPeriod, 2);
   if(idxHigh < 0 || idxLow < 0) return;
   double upper = iHigh(_Symbol, _Period, idxHigh);
   double lower = iLow(_Symbol, _Period, idxLow);

   bool buySignal  = (close1 > upper && close1 > ema && adx > InpAdxMin);
   bool sellSignal = (close1 < lower && close1 < ema && adx > InpAdxMin);

   // Gestión de la posición abierta
   ulong ticket;
   ENUM_POSITION_TYPE type;
   bool hasPos = GetPosition(ticket, type);

   if(hasPos)
     {
      // Señal contraria: cerrar (y posiblemente invertir)
      if((type == POSITION_TYPE_BUY && sellSignal) ||
         (type == POSITION_TYPE_SELL && buySignal))
        {
         trade.PositionClose(ticket);
         hasPos = false;
        }
      else
        {
         ManageTrailing(ticket, type, atr);
         return;
        }
     }

   // Nuevas entradas
   if(!hasPos && TradingAllowed())
     {
      if(buySignal)       OpenBuy(atr);
      else if(sellSignal) OpenSell(atr);
     }
  }
//+------------------------------------------------------------------+