//+------------------------------------------------------------------+
//|                                      TrendFollowerEA_v1.07_buy_only.mq5   |
//| Technical reliability update of v1.00; BUY-only experiment.                            |
//| Strategy rules and input defaults intentionally preserved.       |
//| DEMO / Strategy Tester only until independently validated.       |
//+------------------------------------------------------------------+
#property copyright "Educational"
#property version   "1.07"
#property strict

#include <Trade/Trade.mqh>

//--- Strategy: unchanged from v1.00
input group "Estrategia"
input int    InpDonchianPeriod = 20;
input int    InpEmaPeriod      = 200;
input int    InpAdxPeriod      = 14;
input double InpAdxMin         = 20.0;
input int    InpAtrPeriod      = 14;
input double InpAtrStopMult    = 2.0;
input double InpAtrTrailMult   = 3.0;

//--- Risk: unchanged from v1.00
input group "Riesgo"
input double InpRiskPercent    = 1.0;
input double InpMaxDrawdownPct = 15.0;
input int    InpMaxSpread      = 30;
input ulong  InpMagic          = 20260101;


//--- Runtime state
CTrade   trade;
int      hEma = INVALID_HANDLE;
int      hAdx = INVALID_HANDLE;
int      hAtr = INVALID_HANDLE;
datetime lastBarTime = 0;
double   peakEquity = 0.0;
bool     pendingEntryConfirmation = false;
datetime pendingEntryTime = 0;
bool     emergencyLock = false;
bool     pendingLogIssued = false;
ENUM_ORDER_TYPE pendingOrderType = ORDER_TYPE_BUY;
double   pendingRequestedVolume = 0.0;
double   pendingRequestedEntry = 0.0;
double   pendingReportedFillPrice = 0.0;
double   pendingRequestedSL = 0.0;
ulong    pendingOrderTicket = 0;
ulong    pendingDealTicket = 0;
bool     emergencyClosePending = false;
ulong    emergencyCloseTicket = 0;
enum DD_STATE { DD_NORMAL=0, DD_BLOCKED=1, DD_RECOVERED=2 };
DD_STATE drawdownState = DD_NORMAL;
string   peakVariableName = "";
string   accountSafetyKey = "";
string   accountReviewKey = "";
double   accountSafetyPersisted = -1.0;
double   accountReviewPersisted = -1.0;
string   stateVariablePrefix = "";
string   stateReadPrefix = "";
double   runtimeStateGeneration = 0.0;
bool     activePositionSnapshot = false;
bool     runtimeStateCorrupt = false;
bool     runtimeStateLoaded = false;
bool     runtimeStateEvidence = false;
bool     runtimeStateLegacyLoaded = false;
bool     drawdownLatched = false;
bool     manualReviewRequired = false;
bool     manualReviewPersistenceHealthy = true;
datetime externalActivitySince = 0;
datetime activityLastScanTime = 0;
datetime controlStartTime = 0;
bool     externalActivityDetected = false;
bool     peakPersistenceHealthy = true;
string   instanceLeaseKey = "";
double   instanceToken = 0.0;
bool     instanceLeaseOwned = false;
datetime lastLeaseHeartbeat = 0;
ulong    activePositionTicket = 0;
ENUM_POSITION_TYPE activePositionType = POSITION_TYPE_BUY;
double   activePositionVolume = 0.0;
double   activePositionEntry = 0.0;
double   activePositionSL = 0.0;

//--- Durable diagnostic log (observability only; never gates trading)
int      diagnosticHandle = INVALID_HANDLE;
string   diagnosticFileName = "";
bool     diagnosticOpenErrorLogged = false;
bool     diagnosticFinalized = false;

double CurrentDrawdownPct();

//+------------------------------------------------------------------+
//| Durable CSV diagnostics for Strategy Tester and DEMO review.     |
//+------------------------------------------------------------------+
void DiagnosticWrite(const string recordType,
                     const string detail,
                     const double ema=0.0,
                     const double adx=0.0,
                     const double atr=0.0,
                     const bool buy=false,
                     const bool sell=false)
  {
   if(diagnosticHandle == INVALID_HANDLE) return;
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double dd = CurrentDrawdownPct();
   int spread = (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   FileWrite(diagnosticHandle, recordType, TimeToString(TimeCurrent(), TIME_DATE|TIME_SECONDS),
             _Symbol, EnumToString(_Period), DoubleToString(equity, 2),
             DoubleToString(balance, 2), DoubleToString(peakEquity, 2),
             DoubleToString(dd, 6), DoubleToString(InpMaxDrawdownPct, 2),
             IntegerToString((int)drawdownState), drawdownLatched ? "true" : "false",
             IntegerToString(spread), DoubleToString(ema, 8), DoubleToString(adx, 8),
             DoubleToString(atr, 8), buy ? "true" : "false", sell ? "true" : "false", detail);
   FileFlush(diagnosticHandle);
  }

void DiagnosticInit()
  {
   diagnosticFileName = StringFormat("TF107_DIAG_%s_%s_%I64u_%I64d_%I64d_%u.csv",
                                     _Symbol, EnumToString(_Period), InpMagic,
                                     AccountInfoInteger(ACCOUNT_LOGIN),
                                     (long)TimeLocal(), GetTickCount());
   diagnosticHandle = FileOpen(diagnosticFileName, FILE_WRITE|FILE_CSV|FILE_COMMON|
                               FILE_SHARE_READ|FILE_SHARE_WRITE, ';');
   if(diagnosticHandle == INVALID_HANDLE)
     {
      if(!diagnosticOpenErrorLogged)
        {
         PrintFormat("DIAGNOSTIC_LOG_OPEN_FAILED | file=%s | error=%d", diagnosticFileName, GetLastError());
         diagnosticOpenErrorLogged = true;
        }
      return;
     }
   FileWrite(diagnosticHandle, "record_type", "timestamp", "symbol", "timeframe",
             "equity", "balance", "peak", "dd_pct", "dd_limit_pct", "dd_state",
             "dd_latched", "spread_points", "ema", "adx", "atr", "buy", "sell", "detail");
   FileFlush(diagnosticHandle);
   DiagnosticWrite("META", StringFormat("version=1.07;tester=%s;magic=%I64u;donchian=%d;ema_period=%d;adx_period=%d;adx_min=%.2f;atr_period=%d;atr_stop=%.2f;atr_trail=%.2f;risk=%.2f;max_spread=%d;tester_interval=not_exposed_to_EA",
                                      MQLInfoInteger(MQL_TESTER) ? "true" : "false", InpMagic,
                                      InpDonchianPeriod, InpEmaPeriod, InpAdxPeriod, InpAdxMin,
                                      InpAtrPeriod, InpAtrStopMult, InpAtrTrailMult,
                                      InpRiskPercent, InpMaxSpread));
  }

void DiagnosticClose(const int reason)
  {
   if(diagnosticHandle == INVALID_HANDLE || diagnosticFinalized) return;
   DiagnosticWrite("FINAL", StringFormat("reason=OnDeinit;reason_code=%d;file_write_status=ok;drawdown_latched=%s;manual_review=%s;emergency_lock=%s", reason, drawdownLatched ? "true" : "false", manualReviewRequired ? "true" : "false", emergencyLock ? "true" : "false"));
   FileClose(diagnosticHandle);
   diagnosticHandle = INVALID_HANDLE;
   diagnosticFinalized = true;
  }

//+------------------------------------------------------------------+
//| Utility: stable hash for a terminal Global Variable key          |
//+------------------------------------------------------------------+
uint HashString(const string value)
  {
   uint hash = 2166136261;
   for(int i = 0; i < StringLen(value); i++)
     {
      hash ^= (uint)StringGetCharacter(value, i);
      hash *= 16777619;
     }
   return hash;
  }

//+------------------------------------------------------------------+
string BuildPeakVariableName()
  {
   string identity = StringFormat("%I64d|%s|%s",
                                  AccountInfoInteger(ACCOUNT_LOGIN),
                                  AccountInfoString(ACCOUNT_SERVER),
                                  MQLInfoInteger(MQL_TESTER) ? "TESTER" : "TERMINAL");
   // DEMO drawdown is account-wide, not chart-, symbol- or Magic-specific.
   return "TF107_DEMO_ACCOUNT_PEAK_" + StringFormat("%08X", HashString(identity));
  }

string BuildAccountSafetyKey()
  {
   string identity = StringFormat("%I64d|%s|%s", AccountInfoInteger(ACCOUNT_LOGIN),
                                  AccountInfoString(ACCOUNT_SERVER),
                                  MQLInfoInteger(MQL_TESTER) ? "TESTER" : "TERMINAL");
   return "TF107_DEMO_ACCOUNT_SAFETY_" + StringFormat("%08X", HashString(identity));
  }

string BuildAccountReviewKey()
  {
   string identity = StringFormat("%I64d|%s|%s", AccountInfoInteger(ACCOUNT_LOGIN),
                                  AccountInfoString(ACCOUNT_SERVER),
                                  MQLInfoInteger(MQL_TESTER) ? "TESTER" : "TERMINAL");
   return "TF107_DEMO_ACCOUNT_MANUAL_REVIEW_" + StringFormat("%08X", HashString(identity));
  }

bool MarkAccountManualReview(const string reason);

bool LoadAccountSafetyState()
  {
   if(MQLInfoInteger(MQL_TESTER) || accountSafetyKey == "") return true;
   if(GlobalVariableCheck(accountSafetyKey))
     {
      double value = GlobalVariableGet(accountSafetyKey);
      if(!MathIsValidNumber(value) || (value != 0.0 && value != 1.0))
        {
         runtimeStateCorrupt = true;
         MarkAccountManualReview("account_safety_state_corrupt");
         Print("ACCOUNT_SAFETY_STATE_CORRUPT | manual review required");
         return false;
        }
      accountSafetyPersisted = value;
      if(value > 0.5)
        {
         drawdownLatched = true;
         drawdownState = DD_BLOCKED;
         emergencyLock = true;
         Print("ACCOUNT_SAFETY_LATCH_RECOVERED | entries blocked");
        }
     }
   if(accountReviewKey != "" && GlobalVariableCheck(accountReviewKey))
     {
      double review = GlobalVariableGet(accountReviewKey);
      if(!MathIsValidNumber(review) || (review != 0.0 && review != 1.0))
        {
         runtimeStateCorrupt = true;
         MarkAccountManualReview("account_review_state_corrupt");
         return false;
        }
      accountReviewPersisted = review;
      if(review > 0.5)
        {
         manualReviewRequired = true;
         emergencyLock = true;
         Print("ACCOUNT_MANUAL_REVIEW_RECOVERED | entries blocked");
        }
     }
   return true;
  }

bool PersistAccountSafetyState()
  {
   if(MQLInfoInteger(MQL_TESTER) || accountSafetyKey == "") return true;
   double value = drawdownLatched ? 1.0 : 0.0;
   bool verified = (accountSafetyPersisted == value && GlobalVariableCheck(accountSafetyKey));
   if(!verified)
     {
      bool written = GlobalVariableSet(accountSafetyKey, value);
      GlobalVariablesFlush();
      verified = written && GlobalVariableCheck(accountSafetyKey) &&
                 GlobalVariableGet(accountSafetyKey) == value;
      if(verified) accountSafetyPersisted = value;
     }
   bool reviewValue = manualReviewRequired ? 1.0 : 0.0;
   bool reviewWritten = (accountReviewKey == "" ||
                         (accountReviewPersisted == reviewValue && GlobalVariableCheck(accountReviewKey)) ||
                         GlobalVariableSet(accountReviewKey, reviewValue));
   if(reviewWritten && accountReviewKey != "")
     {
      GlobalVariablesFlush();
      reviewWritten = GlobalVariableCheck(accountReviewKey) &&
                      GlobalVariableGet(accountReviewKey) == reviewValue;
      if(reviewWritten) accountReviewPersisted = reviewValue;
     }
   return verified && reviewWritten;
  }

bool MarkAccountManualReview(const string reason)
  {
   manualReviewRequired = true;
   manualReviewPersistenceHealthy = false;
   drawdownLatched = true;
   drawdownState = DD_BLOCKED;
   emergencyLock = true;
   bool safetyVerified = true;
   bool reviewVerified = true;
   if(accountSafetyKey != "")
     {
      bool written = GlobalVariableSet(accountSafetyKey, 1.0);
      GlobalVariablesFlush();
      safetyVerified = written && GlobalVariableCheck(accountSafetyKey) &&
                       GlobalVariableGet(accountSafetyKey) == 1.0;
      if(safetyVerified) accountSafetyPersisted = 1.0;
     }
   else safetyVerified = false;
   if(accountReviewKey != "")
     {
      bool written = GlobalVariableSet(accountReviewKey, 1.0);
      GlobalVariablesFlush();
      reviewVerified = written && GlobalVariableCheck(accountReviewKey) &&
                       GlobalVariableGet(accountReviewKey) == 1.0;
      if(reviewVerified) accountReviewPersisted = 1.0;
     }
   else reviewVerified = false;
   manualReviewPersistenceHealthy = safetyVerified && reviewVerified;
   PrintFormat("ACCOUNT_MANUAL_REVIEW_LATCHED | reason=%s | persisted=%s",
               reason, manualReviewPersistenceHealthy ? "true" : "false");
   if(!manualReviewPersistenceHealthy)
      Print("ACCOUNT_MANUAL_REVIEW_PERSISTENCE_UNVERIFIED | fail-closed; no trading permitted");
   return manualReviewPersistenceHealthy;
  }

//+------------------------------------------------------------------+
double NormalizePriceToTick(const double price)
  {
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0.0) return 0.0;
   double normalized = MathRound(price / tickSize) * tickSize;
   return NormalizeDouble(normalized, _Digits);
  }

//+------------------------------------------------------------------+
int VolumeDigits(const double step)
  {
   for(int digits = 0; digits <= 8; digits++)
      if(MathAbs(step - NormalizeDouble(step, digits)) < 1e-10)
         return digits;
   return 8;
  }

//+------------------------------------------------------------------+
bool IsAcceptedRetcode(const uint retcode)
  {
   return (retcode == TRADE_RETCODE_DONE ||
           retcode == TRADE_RETCODE_DONE_PARTIAL ||
           retcode == TRADE_RETCODE_PLACED ||
           retcode == TRADE_RETCODE_NO_CHANGES);
  }

//+------------------------------------------------------------------+
void LogTradeResult(const string action, const bool localResult)
  {
   PrintFormat("%s | local=%s | retcode=%u | %s | order=%I64u | deal=%I64u | price=%.*f | volume=%.8f",
               action,
               localResult ? "true" : "false",
               trade.ResultRetcode(),
               trade.ResultRetcodeDescription(),
               trade.ResultOrder(),
               trade.ResultDeal(),
               _Digits,
               trade.ResultPrice(),
               trade.ResultVolume());
  }


string StateKey(const string suffix)
  {
   return (stateReadPrefix == "" ? stateVariablePrefix : stateReadPrefix) + suffix;
  }

bool SetStateValue(const string suffix, const double value)
  {
   datetime modified = GlobalVariableSet(StateKey(suffix), value);
   return modified > 0;
  }

bool SaveTicket(const string key, const ulong value)
  {
   uint low = (uint)(value & 0xFFFFFFFF);
   uint high = (uint)(value >> 32);
   return SetStateValue(key + "_LO", (double)low) &&
          SetStateValue(key + "_HI", (double)high);
  }

// Global Variables are doubles; split tickets into two exact 32-bit parts.
bool LoadTicket(const string key, ulong &value)
  {
   if(!GlobalVariableCheck(StateKey(key + "_LO")) ||
      !GlobalVariableCheck(StateKey(key + "_HI"))) return false;
   ulong low = (ulong)GlobalVariableGet(StateKey(key + "_LO"));
   ulong high = (ulong)GlobalVariableGet(StateKey(key + "_HI"));
   value = ((ulong)high << 32) | low;
   return true;
  }

bool StateValueMatches(const string suffix, const double expected)
  {
   if(!GlobalVariableCheck(StateKey(suffix))) return false;
   double actual = GlobalVariableGet(StateKey(suffix));
   return MathAbs(actual - expected) <= 1e-9;
  }

bool VerifyRuntimeStatePublication()
  {
   if(!StateValueMatches("VERSION", 1.0) || !StateValueMatches("COMMIT", 1.0) ||
      !StateValueMatches("GEN", runtimeStateGeneration) ||
      !StateValueMatches("PENDING", pendingEntryConfirmation ? 1.0 : 0.0) ||
      !StateValueMatches("EMERGENCY", emergencyLock ? 1.0 : 0.0) ||
      !StateValueMatches("DDLATCH", drawdownLatched ? 1.0 : 0.0) ||
      !StateValueMatches("BASELINE", (double)controlStartTime) ||
      !StateValueMatches("ACTTIME", (double)externalActivitySince) ||
      !StateValueMatches("TIME", (double)pendingEntryTime) ||
      !StateValueMatches("TYPE", (double)pendingOrderType) ||
      !StateValueMatches("VOLUME", pendingRequestedVolume) ||
      !StateValueMatches("ENTRY", pendingRequestedEntry) ||
      !StateValueMatches("FILL", pendingReportedFillPrice) ||
      !StateValueMatches("SL", pendingRequestedSL) ||
      !StateValueMatches("ACTIVE", activePositionSnapshot ? 1.0 : 0.0) ||
      !StateValueMatches("CLOSE", emergencyClosePending ? 1.0 : 0.0) ||
      !StateValueMatches("ACTYPE", (double)activePositionType) ||
      !StateValueMatches("ACVOL", activePositionVolume) ||
      !StateValueMatches("ACENTRY", activePositionEntry) ||
      !StateValueMatches("ACSL", activePositionSL)) return false;
   ulong value = 0;
   if(!LoadTicket("ORDER", value) || value != pendingOrderTicket) return false;
   if(!LoadTicket("DEAL", value) || value != pendingDealTicket) return false;
   if(!LoadTicket("ACTICKET", value) || value != activePositionTicket) return false;
   if(!LoadTicket("CLOSETICKET", value) || value != emergencyCloseTicket) return false;
   return true;
  }

bool IsRuntimeStatePublicationValid(const string prefix)
  {
   string previousReadPrefix = stateReadPrefix;
   stateReadPrefix = prefix;
   bool valid = VerifyRuntimeStatePublication();
   stateReadPrefix = previousReadPrefix;
   return valid;
  }

bool ValidStateNumber(const string prefix, const string suffix, const double minimum=0.0)
  {
   if(!GlobalVariableCheck(prefix + suffix)) return false;
   double value = GlobalVariableGet(prefix + suffix);
   return MathIsValidNumber(value) && value >= minimum;
  }

bool ValidStateInteger(const string prefix, const string suffix, const double minimum, const double maximum)
  {
   if(!GlobalVariableCheck(prefix + suffix)) return false;
   double value = GlobalVariableGet(prefix + suffix);
   return MathIsValidNumber(value) && value >= minimum && value <= maximum &&
          MathAbs(value - MathRound(value)) <= 1e-9;
  }

bool StateTicketIsZero(const string prefix, const string key)
  {
   return GlobalVariableGet(prefix + key + "_LO") == 0.0 &&
          GlobalVariableGet(prefix + key + "_HI") == 0.0;
  }

bool TicketsEqual(const string prefix, const string first, const string second);

bool HasCommittedRuntimeState(const string prefix, const bool requireGeneration=true,
                              const bool allowLegacyMigration=false)
  {
   string required[27] = {"VERSION", "COMMIT", "PENDING", "EMERGENCY", "DDLATCH", "BASELINE",
                          "ACTTIME", "TIME", "TYPE", "VOLUME", "ENTRY", "FILL", "SL",
                          "ACTIVE", "ACTYPE", "ACVOL", "ACENTRY", "ACSL",
                          "ORDER_LO", "ORDER_HI", "DEAL_LO", "DEAL_HI",
                          "ACTICKET_LO", "ACTICKET_HI", "", "", ""};
   int requiredCount = 24;
   if(!allowLegacyMigration)
     {
      required[24] = "CLOSE";
      required[25] = "CLOSETICKET_LO";
      required[26] = "CLOSETICKET_HI";
      requiredCount = 27;
     }
   for(int i = 0; i < requiredCount; i++)
      if(!GlobalVariableCheck(prefix + required[i])) return false;
   if(GlobalVariableGet(prefix + "VERSION") != 1.0 || GlobalVariableGet(prefix + "COMMIT") != 1.0) return false;
   if(requireGeneration && !ValidStateNumber(prefix, "GEN")) return false;
   if(!allowLegacyMigration && !GlobalVariableCheck(prefix + "GEN")) return false;
   if(GlobalVariableCheck(prefix + "GEN") && !ValidStateNumber(prefix, "GEN")) return false;
   if(GlobalVariableCheck(prefix + "GEN") && !ValidStateInteger(prefix, "GEN", 0.0, 9007199254740991.0)) return false;
   if(!ValidStateInteger(prefix, "PENDING", 0.0, 1.0) ||
      !ValidStateInteger(prefix, "EMERGENCY", 0.0, 1.0) ||
      !ValidStateInteger(prefix, "DDLATCH", 0.0, 1.0) ||
      !ValidStateInteger(prefix, "ACTIVE", 0.0, 1.0)) return false;
   if(!allowLegacyMigration && !ValidStateInteger(prefix, "CLOSE", 0.0, 1.0)) return false;
   if(!ValidStateInteger(prefix, "BASELINE", 1.0, 4102444800.0) ||
      !ValidStateInteger(prefix, "ACTTIME", 0.0, 4102444800.0) ||
      !ValidStateInteger(prefix, "TIME", 0.0, 4102444800.0)) return false;
   if(!ValidStateInteger(prefix, "TYPE", 0.0, 1.0) ||
      !ValidStateNumber(prefix, "VOLUME") || !ValidStateNumber(prefix, "ENTRY") ||
      !ValidStateNumber(prefix, "FILL") || !ValidStateNumber(prefix, "SL") ||
      !ValidStateInteger(prefix, "ACTYPE", 0.0, 1.0) ||
      !ValidStateNumber(prefix, "ACVOL") || !ValidStateNumber(prefix, "ACENTRY") ||
      !ValidStateNumber(prefix, "ACSL")) return false;
   string ticketParts[8] = {"ORDER_LO", "ORDER_HI", "DEAL_LO", "DEAL_HI",
                            "ACTICKET_LO", "ACTICKET_HI", "", ""};
   int ticketPartsCount = 6;
   if(!allowLegacyMigration)
     {
      ticketParts[6] = "CLOSETICKET_LO";
      ticketParts[7] = "CLOSETICKET_HI";
      ticketPartsCount = 8;
     }
   for(int i = 0; i < ticketPartsCount; i++)
      if(!ValidStateInteger(prefix, ticketParts[i], 0.0, 4294967295.0)) return false;
   bool pending = (GlobalVariableGet(prefix + "PENDING") > 0.5);
   if(pending)
     {
      if(GlobalVariableGet(prefix + "TIME") < GlobalVariableGet(prefix + "BASELINE") ||
         GlobalVariableGet(prefix + "VOLUME") <= 0.0 ||
         GlobalVariableGet(prefix + "ENTRY") <= 0.0 ||
         GlobalVariableGet(prefix + "SL") <= 0.0) return false;
     }
   else if(GlobalVariableGet(prefix + "TIME") != 0.0 ||
           GlobalVariableGet(prefix + "VOLUME") != 0.0 ||
           GlobalVariableGet(prefix + "ENTRY") != 0.0 ||
           GlobalVariableGet(prefix + "FILL") != 0.0 ||
           GlobalVariableGet(prefix + "SL") != 0.0 ||
           !StateTicketIsZero(prefix, "ORDER") || !StateTicketIsZero(prefix, "DEAL")) return false;
   bool active = (GlobalVariableGet(prefix + "ACTIVE") > 0.5);
   if(active)
     {
      if(StateTicketIsZero(prefix, "ACTICKET") ||
         GlobalVariableGet(prefix + "ACVOL") <= 0.0 ||
         GlobalVariableGet(prefix + "ACENTRY") <= 0.0 ||
         GlobalVariableGet(prefix + "ACSL") <= 0.0) return false;
     }
   else if(GlobalVariableGet(prefix + "ACVOL") != 0.0 ||
           GlobalVariableGet(prefix + "ACENTRY") != 0.0 ||
           GlobalVariableGet(prefix + "ACSL") != 0.0 ||
           !StateTicketIsZero(prefix, "ACTICKET")) return false;
   bool closePending = (!allowLegacyMigration && GlobalVariableGet(prefix + "CLOSE") > 0.5);
   if(!allowLegacyMigration)
     {
      if(closePending && StateTicketIsZero(prefix, "CLOSETICKET")) return false;
      if(!closePending && !StateTicketIsZero(prefix, "CLOSETICKET")) return false;
      if(closePending && (!active || StateTicketIsZero(prefix, "ACTICKET") ||
                          !TicketsEqual(prefix, "CLOSETICKET", "ACTICKET"))) return false;
     }
   return true;
  }

bool TicketsEqual(const string prefix, const string first, const string second)
  {
   return GlobalVariableGet(prefix + first + "_LO") == GlobalVariableGet(prefix + second + "_LO") &&
          GlobalVariableGet(prefix + first + "_HI") == GlobalVariableGet(prefix + second + "_HI");
  }

double CommittedGeneration(const string prefix)
  {
   if(!HasCommittedRuntimeState(prefix, true) || !GlobalVariableCheck(prefix + "GEN")) return 0.0;
   return GlobalVariableGet(prefix + "GEN");
  }

bool HasAnyRuntimeEvidence(const string prefix)
  {
   string known[] = {"VERSION", "COMMIT", "GEN", "PENDING", "EMERGENCY", "DDLATCH", "BASELINE", "CLOSE",
                     "ACTTIME", "TIME", "TYPE", "VOLUME", "ENTRY", "FILL", "SL", "ACTIVE",
                     "ACTYPE", "ACVOL", "ACENTRY", "ACSL", "ORDER_LO", "ORDER_HI", "DEAL_LO",
                     "DEAL_HI", "ACTICKET_LO", "ACTICKET_HI", "CLOSETICKET_LO", "CLOSETICKET_HI"};
   for(int i = 0; i < ArraySize(known); i++)
      if(GlobalVariableCheck(prefix + known[i])) return true;
   return false;
  }

bool BackupRuntimeState()
  {
   if(MQLInfoInteger(MQL_TESTER) || stateVariablePrefix == "") return true;
   string previousReadPrefix = stateReadPrefix;
   string backupA = stateVariablePrefix + "BACKUP_A_";
   string backupB = stateVariablePrefix + "BACKUP_B_";
   bool aValid = HasCommittedRuntimeState(backupA, true);
   bool bValid = HasCommittedRuntimeState(backupB, true);
   string targetPrefix = (!aValid ? backupA : (!bValid ? backupB :
                         (CommittedGeneration(backupA) <= CommittedGeneration(backupB) ? backupA : backupB)));
   stateReadPrefix = targetPrefix;
   bool ok = SetStateValue("COMMIT", 0.0);
   GlobalVariablesFlush();
   ok = SetStateValue("VERSION", 1.0) && ok;
   ok = SetStateValue("GEN", runtimeStateGeneration) && ok;
   ok = SetStateValue("PENDING", pendingEntryConfirmation ? 1.0 : 0.0) && ok;
   ok = SetStateValue("EMERGENCY", emergencyLock ? 1.0 : 0.0) && ok;
   ok = SetStateValue("DDLATCH", drawdownLatched ? 1.0 : 0.0) && ok;
   ok = SetStateValue("BASELINE", (double)controlStartTime) && ok;
   ok = SetStateValue("ACTTIME", (double)externalActivitySince) && ok;
   ok = SetStateValue("TIME", (double)pendingEntryTime) && ok;
   ok = SaveTicket("ORDER", pendingOrderTicket) && ok;
   ok = SaveTicket("DEAL", pendingDealTicket) && ok;
   ok = SetStateValue("TYPE", (double)pendingOrderType) && ok;
   ok = SetStateValue("VOLUME", pendingRequestedVolume) && ok;
   ok = SetStateValue("ENTRY", pendingRequestedEntry) && ok;
   ok = SetStateValue("FILL", pendingReportedFillPrice) && ok;
   ok = SetStateValue("SL", pendingRequestedSL) && ok;
   ok = SetStateValue("ACTIVE", activePositionSnapshot ? 1.0 : 0.0) && ok;
   ok = SaveTicket("ACTICKET", activePositionTicket) && ok;
   ok = SetStateValue("CLOSE", emergencyClosePending ? 1.0 : 0.0) && ok;
   ok = SaveTicket("CLOSETICKET", emergencyCloseTicket) && ok;
   ok = SetStateValue("ACTYPE", (double)activePositionType) && ok;
   ok = SetStateValue("ACVOL", activePositionVolume) && ok;
   ok = SetStateValue("ACENTRY", activePositionEntry) && ok;
   ok = SetStateValue("ACSL", activePositionSL) && ok;
   ok = ok && SetStateValue("COMMIT", 1.0);
   GlobalVariablesFlush();
   bool verified = ok && VerifyRuntimeStatePublication();
   stateReadPrefix = previousReadPrefix;
   if(!verified) Print("RUNTIME_BACKUP_WRITE_FAILED | previous valid backup slot preserved");
   return verified;
  }

bool SaveRuntimeState()
  {
   if(MQLInfoInteger(MQL_TESTER) || stateVariablePrefix == "") return true;
   if(runtimeStateCorrupt)
     {
      Print("RUNTIME_STATE_CORRUPT | publication refused; preserve evidence for manual review");
      return false;
     }
   if(!PersistAccountSafetyState())
     {
      runtimeStateCorrupt = true;
      MarkAccountManualReview("account_safety_persist_failed");
      return false;
     }
   stateReadPrefix = "";
   runtimeStateGeneration += 1.0;
   if(!BackupRuntimeState())
     {
      runtimeStateCorrupt = true;
      MarkAccountManualReview("backup_write_failed");
      SetStateValue("COMMIT", 0.0);
      GlobalVariablesFlush();
      Print("RUNTIME_BACKUP_WRITE_FAILED | emergency lock enabled; publication refused");
      return false;
     }

   // Publish an incomplete marker before changing any other field.
   bool ok = SetStateValue("COMMIT", 0.0);
   GlobalVariablesFlush();

   ok = SetStateValue("VERSION", 1.0) && ok;
   ok = SetStateValue("GEN", runtimeStateGeneration) && ok;
   ok = SetStateValue("PENDING", pendingEntryConfirmation ? 1.0 : 0.0) && ok;
   ok = SetStateValue("EMERGENCY", emergencyLock ? 1.0 : 0.0) && ok;
   ok = SetStateValue("DDLATCH", drawdownLatched ? 1.0 : 0.0) && ok;
   ok = SetStateValue("BASELINE", (double)controlStartTime) && ok;
   ok = SetStateValue("ACTTIME", (double)externalActivitySince) && ok;
   ok = SetStateValue("TIME", (double)pendingEntryTime) && ok;
   ok = SaveTicket("ORDER", pendingOrderTicket) && ok;
   ok = SaveTicket("DEAL", pendingDealTicket) && ok;
   ok = SetStateValue("TYPE", (double)pendingOrderType) && ok;
   ok = SetStateValue("VOLUME", pendingRequestedVolume) && ok;
   ok = SetStateValue("ENTRY", pendingRequestedEntry) && ok;
   ok = SetStateValue("FILL", pendingReportedFillPrice) && ok;
   ok = SetStateValue("SL", pendingRequestedSL) && ok;
   ok = SetStateValue("ACTIVE", activePositionSnapshot ? 1.0 : 0.0) && ok;
   ok = SaveTicket("ACTICKET", activePositionTicket) && ok;
   ok = SetStateValue("CLOSE", emergencyClosePending ? 1.0 : 0.0) && ok;
   ok = SaveTicket("CLOSETICKET", emergencyCloseTicket) && ok;
   ok = SetStateValue("ACTYPE", (double)activePositionType) && ok;
   ok = SetStateValue("ACVOL", activePositionVolume) && ok;
   ok = SetStateValue("ACENTRY", activePositionEntry) && ok;
   ok = SetStateValue("ACSL", activePositionSL) && ok;

   if(!ok || !SetStateValue("COMMIT", 1.0))
     {
      runtimeStateCorrupt = true;
      MarkAccountManualReview("primary_write_failed");
      SetStateValue("COMMIT", 0.0);
      GlobalVariablesFlush();
      Print("RUNTIME_STATE_WRITE_FAILED | state left uncommitted; emergency lock enabled");
      return false;
     }
   GlobalVariablesFlush();
   if(!VerifyRuntimeStatePublication())
     {
      runtimeStateCorrupt = true;
      MarkAccountManualReview("primary_verify_failed");
      SetStateValue("COMMIT", 0.0);
      GlobalVariablesFlush();
      Print("RUNTIME_STATE_VERIFY_FAILED | commit not verified; emergency lock enabled");
      return false;
     }
   return true;
  }

void LoadRuntimeState()
  {
   if(MQLInfoInteger(MQL_TESTER)) return;
   runtimeStateLoaded = false;
   runtimeStateEvidence = false;
   runtimeStateLegacyLoaded = false;
   stateReadPrefix = "";
   string backupA = stateVariablePrefix + "BACKUP_A_";
   string backupB = stateVariablePrefix + "BACKUP_B_";
   string legacyBackup = stateVariablePrefix + "BACKUP_";
   runtimeStateEvidence = (HasAnyRuntimeEvidence(stateVariablePrefix) ||
                           HasAnyRuntimeEvidence(backupA) || HasAnyRuntimeEvidence(backupB) ||
                           HasAnyRuntimeEvidence(legacyBackup));
   bool candidateFound = false;
   string selectedPrefix = "";
   double selectedGeneration = -1.0;
   if(HasCommittedRuntimeState(stateVariablePrefix, true))
     {
      candidateFound = true;
      selectedGeneration = CommittedGeneration(stateVariablePrefix);
     }
   string candidates[3] = {backupA, backupB, legacyBackup};
   for(int i = 0; i < ArraySize(candidates); i++)
     {
      bool candidateValid = (i < 2 ? HasCommittedRuntimeState(candidates[i], true) :
                             HasCommittedRuntimeState(candidates[i], false, true));
      if(!candidateValid) continue;
      double generation = CommittedGeneration(candidates[i]);
      if(!candidateFound || generation > selectedGeneration)
        {
         candidateFound = true;
         selectedPrefix = candidates[i];
         selectedGeneration = generation;
        }
     }
   if(!candidateFound)
     {
      runtimeStateCorrupt = runtimeStateEvidence;
      emergencyLock = runtimeStateEvidence;
      if(runtimeStateEvidence)
        {
         MarkAccountManualReview("no_complete_runtime_candidate");
         Print("RUNTIME_STATE_CORRUPT | no complete candidate available; manual review required");
        }
      return;
     }
   if(selectedPrefix != "")
     {
      stateReadPrefix = selectedPrefix;
      runtimeStateLegacyLoaded = (selectedPrefix == legacyBackup);
      Print("RUNTIME_STATE_RECOVERED_FROM_BACKUP | newest complete generation selected");
     }
   bool hasVersion = GlobalVariableCheck(StateKey("VERSION"));
   bool hasCommit = GlobalVariableCheck(StateKey("COMMIT"));
   if(!hasVersion && !hasCommit) return;
   if(!hasVersion || !hasCommit || GlobalVariableGet(StateKey("VERSION")) != 1.0 ||
      GlobalVariableGet(StateKey("COMMIT")) != 1.0)
     {
      runtimeStateCorrupt = true;
      emergencyLock = true;
      Print("RUNTIME_STATE_CORRUPT | incomplete or invalid persistent state; emergency lock enabled");
      return;
     }
   if(!GlobalVariableCheck(StateKey("PENDING")))
     {
      runtimeStateCorrupt = true;
      emergencyLock = true;
      Print("RUNTIME_STATE_CORRUPT | mandatory fields missing; emergency lock enabled");
      return;
     }
   if(!GlobalVariableCheck(StateKey("EMERGENCY")) ||
      !GlobalVariableCheck(StateKey("DDLATCH")) ||
      !GlobalVariableCheck(StateKey("ACTTIME")) ||
      !GlobalVariableCheck(StateKey("TIME")) ||
      !GlobalVariableCheck(StateKey("TYPE")) ||
      !GlobalVariableCheck(StateKey("VOLUME")) ||
      !GlobalVariableCheck(StateKey("ENTRY")) ||
      !GlobalVariableCheck(StateKey("FILL")) ||
      !GlobalVariableCheck(StateKey("SL")) ||
      !GlobalVariableCheck(StateKey("ACTIVE")) ||
      !GlobalVariableCheck(StateKey("ACTYPE")) ||
      !GlobalVariableCheck(StateKey("ACVOL")) ||
      !GlobalVariableCheck(StateKey("ACENTRY")) ||
      !GlobalVariableCheck(StateKey("ACSL")))
     {
      runtimeStateCorrupt = true;
      emergencyLock = true;
      Print("RUNTIME_STATE_CORRUPT | complete field set missing; emergency lock enabled");
      return;
     }
   pendingEntryConfirmation = (GlobalVariableGet(StateKey("PENDING")) > 0.5);
   emergencyLock = emergencyLock || (GlobalVariableCheck(StateKey("EMERGENCY")) && GlobalVariableGet(StateKey("EMERGENCY")) > 0.5);
   drawdownLatched = (GlobalVariableGet(StateKey("DDLATCH")) > 0.5);
   controlStartTime = (datetime)GlobalVariableGet(StateKey("BASELINE"));
   externalActivitySince = (datetime)GlobalVariableGet(StateKey("ACTTIME"));
   pendingEntryTime = (datetime)GlobalVariableGet(StateKey("TIME"));
   if(!LoadTicket("ORDER", pendingOrderTicket) || !LoadTicket("DEAL", pendingDealTicket))
     {
      runtimeStateCorrupt = true;
      emergencyLock = true;
      Print("RUNTIME_STATE_CORRUPT | ticket fields missing; emergency lock enabled");
      return;
     }
   pendingOrderType = (ENUM_ORDER_TYPE)(int)GlobalVariableGet(StateKey("TYPE"));
   pendingRequestedVolume = GlobalVariableGet(StateKey("VOLUME"));
   pendingRequestedEntry = GlobalVariableGet(StateKey("ENTRY"));
   pendingReportedFillPrice = GlobalVariableGet(StateKey("FILL"));
   pendingRequestedSL = GlobalVariableGet(StateKey("SL"));
   activePositionSnapshot = (GlobalVariableGet(StateKey("ACTIVE")) > 0.5);
   if(!LoadTicket("ACTICKET", activePositionTicket))
     {
      runtimeStateCorrupt = true;
      emergencyLock = true;
      Print("RUNTIME_STATE_CORRUPT | active position ticket fields missing; emergency lock enabled");
      return;
     }
   activePositionType = (ENUM_POSITION_TYPE)(int)GlobalVariableGet(StateKey("ACTYPE"));
   activePositionVolume = GlobalVariableGet(StateKey("ACVOL"));
   activePositionEntry = GlobalVariableGet(StateKey("ACENTRY"));
   activePositionSL = GlobalVariableGet(StateKey("ACSL"));
   emergencyClosePending = (!runtimeStateLegacyLoaded && GlobalVariableGet(StateKey("CLOSE")) > 0.5);
   if(runtimeStateLegacyLoaded)
     {
      emergencyClosePending = false;
      emergencyCloseTicket = 0;
     }
   else if(!LoadTicket("CLOSETICKET", emergencyCloseTicket))
     {
      runtimeStateCorrupt = true;
      MarkAccountManualReview("close_intent_ticket_missing");
      Print("RUNTIME_STATE_CORRUPT | close intent ticket fields missing; emergency lock enabled");
      return;
     }
   runtimeStateGeneration = GlobalVariableCheck(StateKey("GEN")) ? GlobalVariableGet(StateKey("GEN")) : 0.0;
   runtimeStateLoaded = true;
   PrintFormat("RUNTIME_STATE_RECOVERED | pending=%s | emergency_lock=%s | order=%I64u | deal=%I64u",
               pendingEntryConfirmation ? "true" : "false", emergencyLock ? "true" : "false",
               pendingOrderTicket, pendingDealTicket);
  }

bool ClearPendingRuntimeState()
  {
   pendingEntryConfirmation = false;
   pendingEntryTime = 0;
   pendingOrderTicket = 0;
   pendingDealTicket = 0;
   pendingRequestedVolume = 0.0;
   pendingRequestedEntry = 0.0;
   pendingReportedFillPrice = 0.0;
   pendingRequestedSL = 0.0;
   pendingLogIssued = false;
   if(!SaveRuntimeState())
     {
      emergencyLock = true;
      Print("PENDING_STATE_CLEAR_PERSIST_FAILED | manual review required");
      return false;
     }
   return true;
  }

bool SaveActivePositionSnapshot(const ulong ticket)
  {
   if(!PositionSelectByTicket(ticket)) return false;
   activePositionSnapshot = true;
   activePositionTicket = ticket;
   activePositionType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   activePositionVolume = PositionGetDouble(POSITION_VOLUME);
   activePositionEntry = PositionGetDouble(POSITION_PRICE_OPEN);
   activePositionSL = PositionGetDouble(POSITION_SL);
   if(!SaveRuntimeState())
     {
      emergencyLock = true;
      PrintFormat("ACTIVE_POSITION_SNAPSHOT_PERSIST_FAILED | ticket=%I64u | manual review required", ticket);
      return false;
     }
   PrintFormat("ACTIVE_POSITION_SNAPSHOT_SAVED | ticket=%I64u | type=%s | volume=%.8f | entry=%.*f | SL=%.*f",
               ticket, activePositionType == POSITION_TYPE_BUY ? "BUY" : "SELL",
               activePositionVolume, _Digits, activePositionEntry, _Digits, activePositionSL);
   return true;
  }

bool ClearActivePositionSnapshot()
  {
   activePositionSnapshot = false;
   activePositionTicket = 0;
   activePositionVolume = 0.0;
   activePositionEntry = 0.0;
   activePositionSL = 0.0;
   if(!SaveRuntimeState())
     {
      emergencyLock = true;
      Print("ACTIVE_POSITION_SNAPSHOT_CLEAR_PERSIST_FAILED | manual review required");
      return false;
     }
   return true;
  }

bool SetEmergencyLock(const bool locked)
  {
   emergencyLock = locked;
   if(!SaveRuntimeState())
     {
      emergencyLock = true;
      Print("EMERGENCY_LOCK_PERSIST_FAILED | manual review required");
      return false;
     }
   if(locked) Print("EMERGENCY_LOCK_PERSISTED | manual review required");
   return true;
  }

bool ClearEmergencyCloseIntent()
  {
   emergencyClosePending = false;
   emergencyCloseTicket = 0;
   if(!SaveRuntimeState())
     {
      emergencyLock = true;
      Print("EMERGENCY_CLOSE_INTENT_CLEAR_FAILED | manual review required");
      return false;
     }
   return true;
  }

bool BeginEmergencyClose(const ulong ticket, const string reason, const bool lockAccount=true)
  {
   if(!PositionSelectByTicket(ticket)) return true;
   if(emergencyClosePending)
     {
      if(emergencyCloseTicket != ticket)
        {
         emergencyLock = true;
         PrintFormat("EMERGENCY_CLOSE_INTENT_CONFLICT | ticket=%I64u | pending=%I64u", ticket, emergencyCloseTicket);
        }
      else
         PrintFormat("EMERGENCY_CLOSE_RECONCILIATION_PENDING | ticket=%I64u | no resend | reason=%s", ticket, reason);
      return false;
     }
   emergencyClosePending = true;
   emergencyCloseTicket = ticket;
   if(lockAccount) emergencyLock = true;
   if(!SaveRuntimeState())
     {
      PrintFormat("EMERGENCY_CLOSE_INTENT_PERSIST_FAILED | ticket=%I64u | reason=%s", ticket, reason);
      return false;
     }
   bool local = trade.PositionClose(ticket);
   LogTradeResult("EMERGENCY_CLOSE_REQUEST", local);
   if(!local || !IsAcceptedRetcode(trade.ResultRetcode()))
     {
      PrintFormat("EMERGENCY_CLOSE_UNCERTAIN_OR_REJECTED | ticket=%I64u | no resend", ticket);
      return false;
     }
   if(!PositionSelectByTicket(ticket))
     {
      PrintFormat("EMERGENCY_CLOSE_CONFIRMED | ticket=%I64u", ticket);
      return ClearEmergencyCloseIntent();
     }
   PrintFormat("EMERGENCY_CLOSE_STILL_VISIBLE | ticket=%I64u | no resend; manual review required", ticket);
   return false;
  }

bool ExistingStopValid(const ENUM_POSITION_TYPE type, const double sl,
                       const double bid, const double ask)
  {
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick <= 0.0 || sl <= 0.0) return false;
   if(MathAbs(sl / tick - MathRound(sl / tick)) > 1e-6) return false;
   return ((type == POSITION_TYPE_BUY && sl < bid) ||
           (type == POSITION_TYPE_SELL && sl > ask));
  }

bool IsMoreProtectiveSL(const ENUM_POSITION_TYPE type, const double candidate,
                        const double current)
  {
   if(candidate <= 0.0) return false;
   if(current <= 0.0) return true;
   return (type == POSITION_TYPE_BUY ? candidate > current : candidate < current);
  }

bool ValidateRecoveredPosition(const ulong ticket)
  {
   if(!PositionSelectByTicket(ticket)) return false;
   ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   double volume = PositionGetDouble(POSITION_VOLUME);
   double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl = PositionGetDouble(POSITION_SL);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   bool volumeOK = (step > 0.0 && volume >= SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) &&
                    volume <= SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX) &&
                    MathAbs(volume / step - MathRound(volume / step)) <= 1e-6);
   bool identityOK = (PositionGetString(POSITION_SYMBOL) == _Symbol &&
                      (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagic);
   bool priceOK = (openPrice > 0.0 && MathIsValidNumber(openPrice));
   bool snapshotOK = (activePositionSnapshot && ticket == activePositionTicket &&
                      type == activePositionType &&
                      MathAbs(volume - activePositionVolume) <= step * 0.5 &&
                      tick > 0.0 && MathAbs(openPrice - activePositionEntry) <= tick * 0.5);
   bool stopExistingOK = ExistingStopValid(type, sl, bid, ask);
   bool stopNotWorseOK = (activePositionSnapshot && activePositionSL > 0.0 &&
                          (MathAbs(sl - activePositionSL) <= tick * 0.5 ||
                           IsMoreProtectiveSL(type, sl, activePositionSL)));
   PrintFormat("RECOVERED_POSITION_CHECK | ticket=%I64u | identity_ok=%s | snapshot_ok=%s | volume_ok=%s | price_ok=%s | stop_existing_ok=%s | stop_not_worse_ok=%s",
               ticket, identityOK ? "true" : "false", snapshotOK ? "true" : "false", volumeOK ? "true" : "false",
               priceOK ? "true" : "false", stopExistingOK ? "true" : "false",
               stopNotWorseOK ? "true" : "false");
   if(identityOK && snapshotOK && volumeOK && priceOK && stopExistingOK && stopNotWorseOK)
     {
      // If the live SL is more protective, make that the new recovery baseline.
      if(!SaveActivePositionSnapshot(ticket))
        {
         SetEmergencyLock(true);
         return false;
        }
      PrintFormat("RECOVERED_POSITION_VALIDATED | ticket=%I64u", ticket);
      return true;
     }
   if(sl <= 0.0)
     {
      PrintFormat("RECOVERED_UNPROTECTED_POSITION_CLOSE | ticket=%I64u", ticket);
      BeginEmergencyClose(ticket, "recovered_position_without_sl");
     }
   SetEmergencyLock(true);
   return false;
  }

//+------------------------------------------------------------------+
//| Peak equity persistence: tester state is isolated per run.       |
//+------------------------------------------------------------------+
bool LoadPeakEquity()
  {
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(MQLInfoInteger(MQL_TESTER))
     {
      peakEquity = equity;
      PrintFormat("DD_INIT | TESTER isolated run | initial equity=%.2f", equity);
      return true;
     }

   peakVariableName = BuildPeakVariableName();
   bool peakExists = GlobalVariableCheck(peakVariableName);
   // LoadRuntimeState() has already inspected primary and backup candidates.
   // Any recovered state or persistent evidence forbids a new peak baseline.
   bool runtimeEvidence = runtimeStateEvidence || runtimeStateLoaded || runtimeStateCorrupt;
   if(manualReviewRequired)
     {
      peakPersistenceHealthy = false;
      emergencyLock = true;
      Print("DD_PEAK_BLOCKED_MANUAL_REVIEW | no peak initialization permitted");
      return false;
     }
   if(!peakExists && runtimeEvidence)
     {
      peakPersistenceHealthy = false;
      MarkAccountManualReview("peak_missing_with_runtime_state");
      Print("DD_PEAK_MISSING_WITH_RUNTIME_STATE | not reinitialized; manual review required");
      return false;
     }
   if(peakExists)
     {
      peakEquity = GlobalVariableGet(peakVariableName);
      if(peakEquity <= 0.0 || !MathIsValidNumber(peakEquity))
        {
         peakPersistenceHealthy = false;
         MarkAccountManualReview("peak_corrupt");
         Print("DD_PEAK_CORRUPT | not reinitialized; manual review required");
         return false;
        }
      if(peakEquity < equity) peakEquity = equity;
     }
   else
     {
      peakEquity = equity;
      Print("DD_PEAK_INITIALIZED_FIRST_RUN");
     }

   bool written = GlobalVariableSet(peakVariableName, peakEquity);
   GlobalVariablesFlush();
   bool verified = (written && GlobalVariableCheck(peakVariableName) &&
                    MathAbs(GlobalVariableGet(peakVariableName) - peakEquity) <= 1e-9);
   if(!verified)
     {
      peakPersistenceHealthy = false;
      MarkAccountManualReview("peak_persistence_failed");
      Print("DD_PEAK_PERSISTENCE_FAILED | entries blocked; manual review required");
      return false;
     }
   PrintFormat("DD_INIT | persistent key=%s | equity=%.2f | peak=%.2f",
               peakVariableName, equity, peakEquity);
   return true;
  }

//+------------------------------------------------------------------+
void UpdatePeakEquity()
  {
   if(!peakPersistenceHealthy) return;
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(equity <= 0.0 || !MathIsValidNumber(equity)) return;

   if(equity > peakEquity)
     {
      double candidate = equity;
      if(!MQLInfoInteger(MQL_TESTER) && peakVariableName != "")
        {
         bool written = GlobalVariableSet(peakVariableName, candidate);
         GlobalVariablesFlush();
         bool verified = (written && GlobalVariableCheck(peakVariableName) &&
                          MathAbs(GlobalVariableGet(peakVariableName) - candidate) <= 1e-9);
         if(!verified)
           {
            peakPersistenceHealthy = false;
            MarkAccountManualReview("peak_update_persistence_failed");
            Print("DD_PEAK_UPDATE_FAILED | entries blocked; manual review required");
            return;
           }
        }
      peakEquity = candidate;
     }
  }

//+------------------------------------------------------------------+
void UpdateDrawdownState()
  {
   double ddPct = CurrentDrawdownPct();
   if(ddPct >= InpMaxDrawdownPct && !drawdownLatched)
     {
      drawdownLatched = true;
      drawdownState = DD_BLOCKED;
      DiagnosticWrite("DD_TRANSITION", StringFormat("previous_state=NORMAL;new_state=BLOCKED_LATCHED;cause=EQUITY_DRAWDOWN;limit=%.4f", InpMaxDrawdownPct));
      PrintFormat("DRAWDOWN_TRANSITION | state=BLOCKED_LATCHED | dd=%.4f%% | limit=%.4f%%", ddPct, InpMaxDrawdownPct);
      if(!SaveRuntimeState())
        {
         emergencyLock = true;
         Print("DRAWDOWN_LATCH_PERSIST_FAILED | emergency lock remains active; manual review required");
        }
     }
   if(drawdownLatched)
     {
      drawdownState = DD_BLOCKED;
      PrintFormat("DRAWDOWN_LATCHED | dd=%.4f%% | limit=%.4f%% | manual review required", ddPct, InpMaxDrawdownPct);
     }
  }

double CurrentDrawdownPct()
  {
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(peakEquity <= 0.0) return 0.0;
   return MathMax(0.0, (peakEquity - equity) / peakEquity * 100.0);
  }

//+------------------------------------------------------------------+
//| Count positions owned by this EA on this symbol.                 |
//+------------------------------------------------------------------+
int GetOwnedPositions(ulong &ticket, ENUM_POSITION_TYPE &type)
  {
   int count = 0;
   ticket = 0;
   type = (ENUM_POSITION_TYPE)-1;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagic)
        {
         count++;
         if(count == 1)
           {
            ticket = tk;
            type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
           }
        }
     }
   return count;
  }

//+------------------------------------------------------------------+
bool HasForeignPositionOnSymbol()
  {
   // In netting mode, a symbol position can be shared/merged. Do not
   // interfere with a position that is not identified as ours.
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) ==
      ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      return false;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic)
         return true;
     }
   return false;
  }

//+------------------------------------------------------------------+
bool GetValue(const int handle, const int buffer, const int shift, double &value)
  {
   if(handle == INVALID_HANDLE || BarsCalculated(handle) <= shift)
      return false;

   double data[1];
   ResetLastError();
   if(CopyBuffer(handle, buffer, shift, 1, data) != 1)
     {
      PrintFormat("INDICATOR_DATA_NOT_READY | handle=%d buffer=%d shift=%d error=%d",
                  handle, buffer, shift, GetLastError());
      return false;
     }

   if(!MathIsValidNumber(data[0]) || data[0] == EMPTY_VALUE)
      return false;

   value = data[0];
   return true;
  }

//+------------------------------------------------------------------+
bool TradingEnvironmentAllowed()
  {
   if(!TerminalInfoInteger(TERMINAL_CONNECTED)) return false;
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)) return false;
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED)) return false;

   long mode = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE);
   if(mode == SYMBOL_TRADE_MODE_DISABLED || mode == SYMBOL_TRADE_MODE_CLOSEONLY)
      return false;
   return true;
  }

//+------------------------------------------------------------------+
bool TradingAllowed()
  {
   UpdatePeakEquity();

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double ddPct = CurrentDrawdownPct();
   double ddMoney = MathMax(0.0, peakEquity - equity);

   Comment("TrendFollower v1.07 DEMO | Equity: ", DoubleToString(equity, 2),
           " | Peak: ", DoubleToString(peakEquity, 2),
           " | DD: ", DoubleToString(ddPct, 2), "%");

   UpdateDrawdownState();
   if(manualReviewRequired)
     {
      Print("ENTRY_BLOCKED_ACCOUNT_MANUAL_REVIEW");
      DiagnosticWrite("ENTRY_GATE", "blocked=ACCOUNT_MANUAL_REVIEW");
      return false;
     }
   if(!peakPersistenceHealthy)
     {
      Print("ENTRY_BLOCKED_PEAK_PERSISTENCE_UNHEALTHY");
      DiagnosticWrite("ENTRY_GATE", "blocked=PEAK_PERSISTENCE_UNHEALTHY");
      return false;
     }
   if(drawdownLatched || drawdownState == DD_BLOCKED)
     {
      DiagnosticWrite("ENTRY_GATE", "blocked=DRAWDOWN_LATCHED");
      return false;
     }

   if(!TradingEnvironmentAllowed())
     {
      Print("ENTRY_BLOCKED_TRADING_ENVIRONMENT");
      DiagnosticWrite("ENTRY_GATE", "blocked=TRADING_ENVIRONMENT");
      return false;
     }

   if(InpMaxSpread > 0)
     {
      long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
      if(spread > InpMaxSpread)
        {
         PrintFormat("ENTRY_BLOCKED_SPREAD | spread=%d points | max=%d",
                     (int)spread, InpMaxSpread);
         DiagnosticWrite("ENTRY_GATE", StringFormat("blocked=SPREAD;spread=%d;max=%d", (int)spread, InpMaxSpread));
         return false;
        }
     }
   DiagnosticWrite("ENTRY_GATE", "allowed=true");
   return true;
  }

//+------------------------------------------------------------------+
//| Validate the live position against the accepted entry request.   |
//+------------------------------------------------------------------+
bool ValidateConfirmedPosition(const ulong ticket)
  {
   if(!PositionSelectByTicket(ticket)) return false;
   ENUM_POSITION_TYPE actualType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   ENUM_POSITION_TYPE expectedType = (pendingOrderType == ORDER_TYPE_BUY ? POSITION_TYPE_BUY : POSITION_TYPE_SELL);
   double actualVolume = PositionGetDouble(POSITION_VOLUME);
   double actualPrice = PositionGetDouble(POSITION_PRICE_OPEN);
   double actualSL = PositionGetDouble(POSITION_SL);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   bool sideOK = (actualType == expectedType);
   bool volumeOK = (step > 0.0 && actualVolume >= SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) &&
                    actualVolume <= pendingRequestedVolume + step * 0.5 &&
                    MathAbs(actualVolume / step - MathRound(actualVolume / step)) <= 1e-6);
   double referencePrice = (pendingReportedFillPrice > 0.0 ? pendingReportedFillPrice : pendingRequestedEntry);
   double maxPriceDeviation = (pendingReportedFillPrice > 0.0 ? tick * 2.0 : 20.0 * _Point + (double)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) * _Point);
   bool priceOK = (actualPrice > 0.0 && MathIsValidNumber(actualPrice) && referencePrice > 0.0 &&
                   MathAbs(actualPrice - referencePrice) <= maxPriceDeviation);
   bool liveStopValid = ExistingStopValid(actualType, actualSL, bid, ask);
   bool stopOK = liveStopValid &&
                 (MathAbs(actualSL - pendingRequestedSL) <= tick * 0.5 ||
                  IsMoreProtectiveSL(actualType, actualSL, pendingRequestedSL));

   PrintFormat("ENTRY_CONFIRM_CHECK | ticket=%I64u | side_ok=%s | volume_ok=%s | price_ok=%s | sl_ok=%s | actual_volume=%.8f | requested_volume=%.8f | open=%.*f | requested_entry=%.*f | SL=%.*f | requested_SL=%.*f",
               ticket, sideOK ? "true" : "false", volumeOK ? "true" : "false",
               priceOK ? "true" : "false", stopOK ? "true" : "false",
               actualVolume, pendingRequestedVolume, _Digits, actualPrice,
               _Digits, pendingRequestedEntry, _Digits, actualSL, _Digits, pendingRequestedSL);

   if(!sideOK || !volumeOK || !priceOK)
      {
      PrintFormat("ENTRY_CONFIRMATION_FATAL_MISMATCH | ticket=%I64u | attempting emergency close", ticket);
      BeginEmergencyClose(ticket, "entry_confirmation_mismatch");
      SetEmergencyLock(true);
      return false;
     }

   if(!stopOK)
     {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(ValidateStop(pendingOrderType, pendingRequestedSL, bid, ask))
        {
         double tp = PositionGetDouble(POSITION_TP);
         bool modifyLocal = trade.PositionModify(ticket, pendingRequestedSL, tp);
         LogTradeResult("EMERGENCY_SL_RESTORE_REQUEST", modifyLocal);
         if(modifyLocal && IsAcceptedRetcode(trade.ResultRetcode()) && PositionSelectByTicket(ticket))
           {
            double restoredSL = PositionGetDouble(POSITION_SL);
            stopOK = (tick > 0.0 && restoredSL > 0.0 && MathAbs(restoredSL - pendingRequestedSL) <= tick * 0.5);
           }
        }
     }

   if(!stopOK)
     {
      PrintFormat("UNPROTECTED_POSITION_EMERGENCY_CLOSE | ticket=%I64u", ticket);
      BeginEmergencyClose(ticket, "unprotected_position");
      if(!PositionSelectByTicket(ticket)) ClearActivePositionSnapshot();
      else PrintFormat("CRITICAL_POSITION_STILL_OPEN_WITHOUT_CONFIRMED_SL | ticket=%I64u | emergency lock enabled", ticket);
      SetEmergencyLock(true);
      return false;
     }

   if(!SaveActivePositionSnapshot(ticket))
     {
      SetEmergencyLock(true);
      return false;
     }
   if(!ClearPendingRuntimeState())
     {
      SetEmergencyLock(true);
      return false;
     }
   PrintFormat("ENTRY_CONFIRMATION_FULLY_VALIDATED | ticket=%I64u", ticket);
   return true;
  }

//+------------------------------------------------------------------+
//| Reconcile an accepted request; never resend an uncertain order.  |
//+------------------------------------------------------------------+
void ManageEmergencyPosition()
  {
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   if(emergencyClosePending)
     {
      if(!PositionSelectByTicket(emergencyCloseTicket))
         ClearEmergencyCloseIntent();
      else
         PrintFormat("EMERGENCY_CLOSE_RECONCILIATION_WAIT | ticket=%I64u | no resend", emergencyCloseTicket);
      return;
     }

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double currentSL = PositionGetDouble(POSITION_SL);
      bool currentSLValid = ExistingStopValid(type, currentSL, bid, ask);
      bool snapshotMismatch = (activePositionSnapshot && activePositionSL > 0.0 &&
                               MathAbs(currentSL - activePositionSL) > SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE) * 0.5);

      // Never replace a live SL with an older, less protective snapshot.
      if(snapshotMismatch && currentSLValid && !IsMoreProtectiveSL(type, activePositionSL, currentSL))
        {
         SetEmergencyLock(true);
         PrintFormat("EMERGENCY_SNAPSHOT_NOT_PROTECTIVE | ticket=%I64u | live SL retained; manual review required", ticket);
         continue;
        }

      ENUM_ORDER_TYPE orderType = (type == POSITION_TYPE_BUY ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
      if((!currentSLValid || snapshotMismatch) && activePositionSnapshot && activePositionSL > 0.0 &&
         IsMoreProtectiveSL(type, activePositionSL, currentSL) &&
         ValidateStop(orderType, activePositionSL, bid, ask))
        {
         bool modifyLocal = trade.PositionModify(ticket, activePositionSL, PositionGetDouble(POSITION_TP));
         LogTradeResult("EMERGENCY_RECOVERY_SL_RESTORE", modifyLocal);
         if(modifyLocal && IsAcceptedRetcode(trade.ResultRetcode()) && PositionSelectByTicket(ticket))
           {
            double restoredSL = PositionGetDouble(POSITION_SL);
            double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
            if(tick > 0.0 && MathAbs(restoredSL - activePositionSL) <= tick * 0.5)
              {
               if(!SaveActivePositionSnapshot(ticket))
                 {
                  SetEmergencyLock(true);
                  PrintFormat("EMERGENCY_RECOVERY_SNAPSHOT_FAILED | ticket=%I64u", ticket);
                 }
               else
                 {
                  continue;
                 }
              }
           }

         // A valid live SL is preferable to closing, but an unconfirmed
         // restoration must never be treated as normal operation.
         if(snapshotMismatch && currentSLValid)
           {
            SetEmergencyLock(true);
            PrintFormat("EMERGENCY_RECOVERY_UNCONFIRMED | ticket=%I64u | live SL retained; manual review required", ticket);
            continue;
           }
        }

      if(currentSLValid) continue;

      PrintFormat("EMERGENCY_POSITION_CLOSE_REQUEST | ticket=%I64u | sl=%.*f", ticket, _Digits, currentSL);
      BeginEmergencyClose(ticket, "emergency_position_without_valid_sl");
     }
  }

bool EnsurePendingPositionProtection(const ulong ticket)
  {
   if(!PositionSelectByTicket(ticket)) return false;
   ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   ENUM_ORDER_TYPE orderType = (type == POSITION_TYPE_BUY ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
   double liveSL = PositionGetDouble(POSITION_SL);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(ExistingStopValid(type, liveSL, bid, ask)) return true;
   if(ValidateStop(orderType, pendingRequestedSL, bid, ask))
     {
      bool modified = trade.PositionModify(ticket, pendingRequestedSL, PositionGetDouble(POSITION_TP));
      LogTradeResult("PARTIAL_POSITION_SL_RESTORE", modified);
      if(modified && IsAcceptedRetcode(trade.ResultRetcode()) && PositionSelectByTicket(ticket) &&
         ExistingStopValid(type, PositionGetDouble(POSITION_SL), bid, ask)) return true;
     }
   BeginEmergencyClose(ticket, "partial_position_without_confirmed_sl");
   return false;
  }

void ReconcilePendingEntry()
  {
   ulong ticket = 0;
   ENUM_POSITION_TYPE type;
   int count = GetOwnedPositions(ticket, type);
   bool activeOrderFound = false;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong orderTicket = OrderGetTicket(i);
      if(orderTicket == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) == _Symbol && (ulong)OrderGetInteger(ORDER_MAGIC) == InpMagic)
        { activeOrderFound = true; break; }
     }
   if(count == 1 && activeOrderFound)
     {
      if(!EnsurePendingPositionProtection(ticket)) return;
      if(pendingEntryTime > 0 && (TimeCurrent() - pendingEntryTime) >= 30)
         SetEmergencyLock(true);
      if(!pendingLogIssued) Print("PENDING_ENTRY_POSITION_WITH_ACTIVE_ORDER | waiting for complete execution; no resend");
      pendingLogIssued = true;
      return;
     }
   if(count == 1)
     {
      ValidateConfirmedPosition(ticket);
      return;
     }
   if(count > 1)
     {
      SetEmergencyLock(true);
      PrintFormat("PENDING_ENTRY_MULTIPLE_POSITIONS | count=%d | emergency lock enabled", count);
      return;
     }

   int timeoutSeconds = 30;
   activeOrderFound = false;
   for(int j = OrdersTotal() - 1; j >= 0; j--)
     {
      ulong orderTicket = OrderGetTicket(j);
      if(orderTicket == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) == _Symbol && (ulong)OrderGetInteger(ORDER_MAGIC) == InpMagic)
         activeOrderFound = true;
     }
   if(activeOrderFound)
     {
      if(pendingEntryTime > 0 && (TimeCurrent() - pendingEntryTime) >= timeoutSeconds)
        {
         SetEmergencyLock(true);
         if(!pendingLogIssued)
            PrintFormat("PENDING_ACTIVE_ORDER_TIMEOUT | seconds=%d | active order remains; no cancel or resend; manual reconciliation required", timeoutSeconds);
         pendingLogIssued = true;
        }
      else if(!pendingLogIssued)
        {
         Print("PENDING_ENTRY_ACTIVE_ORDER | waiting for terminal state; no resend");
         pendingLogIssued = true;
        }
      return;
     }

   if(pendingEntryTime == 0 || (TimeCurrent() - pendingEntryTime) < timeoutSeconds) return;

   if(!HistorySelect(pendingEntryTime - 120, TimeCurrent() + 60))
     {
      SetEmergencyLock(true);
      Print("PENDING_RECONCILIATION_HISTORY_UNAVAILABLE | manual review required");
      return;
     }

   bool readComplete = true;
   double matchedDealVolume = 0.0;
   int deals = HistoryDealsTotal();
   for(int k=0; k<deals; k++)
     {
      ulong dealTicket = HistoryDealGetTicket(k);
      if(dealTicket == 0) { readComplete = false; break; }
      ulong dealOrder = (ulong)HistoryDealGetInteger(dealTicket, DEAL_ORDER);
      if(pendingOrderTicket > 0 && dealOrder == pendingOrderTicket)
         matchedDealVolume += HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
     }
   bool orderKnown = (pendingOrderTicket > 0 && HistoryOrderSelect(pendingOrderTicket));
   ENUM_ORDER_STATE orderState = ORDER_STATE_STARTED;
   if(orderKnown) orderState = (ENUM_ORDER_STATE)HistoryOrderGetInteger(pendingOrderTicket, ORDER_STATE);
   bool terminalRejected = (orderKnown &&
      (orderState == ORDER_STATE_CANCELED || orderState == ORDER_STATE_REJECTED ||
       orderState == ORDER_STATE_EXPIRED));
   if(readComplete && orderKnown && terminalRejected && matchedDealVolume <= 0.0)
     {
      PrintFormat("PENDING_ENTRY_RECONCILED_REJECTED | order=%I64u | state=%d | no deals; no automatic resend",
                  pendingOrderTicket, orderState);
      ClearPendingRuntimeState();
      return;
     }

   // A filled/partial order or any non-terminal evidence needs position/deal
   // reconciliation. A ticket alone is never enough to clear the intent.
   SetEmergencyLock(true);
   if(!pendingLogIssued)
     {
      PrintFormat("PENDING_ENTRY_UNRESOLVED_AFTER_TIMEOUT | seconds=%d | order=%I64u | deal=%I64u | emergency lock enabled; manual reconciliation required",
                  timeoutSeconds, pendingOrderTicket, pendingDealTicket);
      pendingLogIssued = true;
     }
  }

//+------------------------------------------------------------------+
//| Validate stop direction and broker distance constraints.         |
//+------------------------------------------------------------------+
bool ValidateStop(const ENUM_ORDER_TYPE orderType, const double sl,
                  const double bid, const double ask)
  {
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(point <= 0.0 || tickSize <= 0.0 || sl <= 0.0) return false;

   long stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double minDistance = (double)MathMax(stopsLevel, freezeLevel) * point;

   if(MathAbs(sl / tickSize - MathRound(sl / tickSize)) > 1e-6)
     {
      PrintFormat("STOP_REJECTED_TICK_ALIGNMENT | sl=%.*f tick=%.10f",
                  _Digits, sl, tickSize);
      return false;
     }

   if(orderType == ORDER_TYPE_BUY)
     {
      if(sl >= bid || (bid - sl) < minDistance)
        {
         PrintFormat("STOP_REJECTED_BUY | SL=%.*f Bid=%.*f min_distance=%.*f",
                     _Digits, sl, _Digits, bid, _Digits, minDistance);
         return false;
        }
     }
   else if(orderType == ORDER_TYPE_SELL)
     {
      if(sl <= ask || (sl - ask) < minDistance)
        {
         PrintFormat("STOP_REJECTED_SELL | SL=%.*f Ask=%.*f min_distance=%.*f",
                     _Digits, sl, _Digits, ask, _Digits, minDistance);
         return false;
        }
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Calculate lots using broker profit calculation at normalized SL. |
//+------------------------------------------------------------------+
double CalcLots(const ENUM_ORDER_TYPE orderType, const double entry,
                const double sl, double &riskMoney, double &riskPerLot)
  {
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   riskMoney = equity * InpRiskPercent / 100.0;
   riskPerLot = 0.0;

   double profit = 0.0;
   if(!OrderCalcProfit(orderType, _Symbol, 1.0, entry, sl, profit))
     {
      PrintFormat("LOT_CALC_FAILED_ORDERCALCPROFIT | error=%d", GetLastError());
      return 0.0;
     }

   riskPerLot = MathAbs(profit);
   if(riskPerLot <= 0.0 || riskMoney <= 0.0) return 0.0;

   double rawLots = riskMoney / riskPerLot;
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0.0 || minLot <= 0.0 || maxLot < minLot) return 0.0;

   double lots = MathFloor((rawLots + 1e-12) / step) * step;
   lots = NormalizeDouble(lots, VolumeDigits(step));

   if(lots < minLot)
     {
      PrintFormat("ENTRY_REJECTED_VOLUME_RISK_EXCEEDED | raw_lots=%.8f | min_lot=%.8f | risk_budget=%.2f | min_lot_risk=%.2f",
                  rawLots, minLot, riskMoney, riskPerLot * minLot);
      return 0.0;
     }

   if(lots > maxLot)
      lots = MathFloor(maxLot / step) * step;

   lots = NormalizeDouble(lots, VolumeDigits(step));

   double margin = 0.0;
   double marketPrice = (orderType == ORDER_TYPE_BUY ?
                         SymbolInfoDouble(_Symbol, SYMBOL_ASK) :
                         SymbolInfoDouble(_Symbol, SYMBOL_BID));
   if(!OrderCalcMargin(orderType, _Symbol, lots, marketPrice, margin))
     {
      PrintFormat("ENTRY_REJECTED_MARGIN_CALC_FAILED | error=%d", GetLastError());
      return 0.0;
     }
   if(margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
     {
      PrintFormat("ENTRY_REJECTED_INSUFFICIENT_MARGIN | required=%.2f | free=%.2f",
                  margin, AccountInfoDouble(ACCOUNT_MARGIN_FREE));
      return 0.0;
     }

   PrintFormat("RISK_CALC | equity=%.2f | risk_budget=%.2f | entry=%.*f | SL=%.*f | risk_per_lot=%.2f | lots=%.8f | estimated_risk=%.2f",
               equity, riskMoney, _Digits, entry, _Digits, sl,
               riskPerLot, lots, riskPerLot * lots);
   return lots;
  }

//+------------------------------------------------------------------+
//| Trailing logic unchanged: evaluated once per completed bar.      |
//+------------------------------------------------------------------+
void ManageTrailing(const ulong ticket, const ENUM_POSITION_TYPE type,
                    const double atr)
  {
   if(!PositionSelectByTicket(ticket)) return;

   double close1 = iClose(_Symbol, _Period, 1);
   double currentSL = PositionGetDouble(POSITION_SL);
   double tp = PositionGetDouble(POSITION_TP);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   if(close1 <= 0.0 || atr <= 0.0 || bid <= 0.0 || ask <= 0.0) return;

   double newSL = 0.0;
   ENUM_ORDER_TYPE orderType;
   if(type == POSITION_TYPE_BUY)
     {
      newSL = NormalizePriceToTick(close1 - InpAtrTrailMult * atr);
      orderType = ORDER_TYPE_BUY;
      if(newSL <= currentSL) return;
     }
   else
     {
      newSL = NormalizePriceToTick(close1 + InpAtrTrailMult * atr);
      orderType = ORDER_TYPE_SELL;
      if(currentSL != 0.0 && newSL >= currentSL) return;
     }

   if(!ValidateStop(orderType, newSL, bid, ask)) return;

   bool local = trade.PositionModify(ticket, newSL, tp);
   LogTradeResult("TRAILING_MODIFY_REQUEST", local);
   if(!local || !IsAcceptedRetcode(trade.ResultRetcode()))
     {
      Print("TRAILING_MODIFY_REJECTED");
      return;
     }
   if(!PositionSelectByTicket(ticket))
     {
      PrintFormat("TRAILING_MODIFY_POSITION_NOT_FOUND | ticket=%I64u", ticket);
      return;
     }
   double confirmedSL = PositionGetDouble(POSITION_SL);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0.0 || MathAbs(confirmedSL - newSL) > tickSize * 0.5)
      PrintFormat("TRAILING_MODIFY_NOT_CONFIRMED | ticket=%I64u | requested_SL=%.*f | current_SL=%.*f",
                  ticket, _Digits, newSL, _Digits, confirmedSL);
   else
     {
      PrintFormat("TRAILING_MODIFY_CONFIRMED | ticket=%I64u | SL=%.*f",
                  ticket, _Digits, confirmedSL);
      SaveActivePositionSnapshot(ticket);
     }
  }

//+------------------------------------------------------------------+
bool OpenPosition(const ENUM_ORDER_TYPE orderType, const double atr)
  {
   if(!peakPersistenceHealthy)
     {
      Print("ENTRY_BLOCKED_PEAK_PERSISTENCE_UNHEALTHY");
      return false;
     }
   if(!TradingAllowed()) return false;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0 || atr <= 0.0) return false;

   double entry = NormalizePriceToTick(orderType == ORDER_TYPE_BUY ? ask : bid);
   if(entry <= 0.0) return false;
   double distance = InpAtrStopMult * atr;
   double sl = (orderType == ORDER_TYPE_BUY ?
                NormalizePriceToTick(entry - distance) :
                NormalizePriceToTick(entry + distance));

   if(!ValidateStop(orderType, sl, bid, ask))
     {
      Print("ENTRY_REJECTED_INVALID_INITIAL_STOP");
      return false;
     }

   double riskMoney = 0.0, riskPerLot = 0.0;
   double lots = CalcLots(orderType, entry, sl, riskMoney, riskPerLot);
   if(lots <= 0.0) return false;

   PrintFormat("ORDER_REQUEST_SENT | side=%s | lots=%.8f | estimated_entry=%.*f | SL=%.*f",
               orderType == ORDER_TYPE_BUY ? "BUY" : "SELL",
               lots, _Digits, entry, _Digits, sl);

   pendingOrderType = orderType;
   pendingRequestedVolume = lots;
   pendingRequestedEntry = entry;
   pendingReportedFillPrice = 0.0;
   pendingRequestedSL = sl;
   pendingOrderTicket = 0;
   pendingDealTicket = 0;
   pendingEntryTime = TimeCurrent();
   pendingEntryConfirmation = true;
   pendingLogIssued = false;
   if(!SaveRuntimeState())
     {
      Print("ENTRY_BLOCKED_STATE_PERSISTENCE | intent was not durably published; no order sent");
      SetEmergencyLock(true);
      return false;
     }

   bool local = false;
   if(orderType == ORDER_TYPE_BUY)
      local = trade.Buy(lots, _Symbol, 0.0, sl, 0.0, "TrendFollower BUY");
   else
      local = trade.Sell(lots, _Symbol, 0.0, sl, 0.0, "TrendFollower SELL");

   LogTradeResult("ORDER_RESULT", local);

   if(!local || !IsAcceptedRetcode(trade.ResultRetcode()))
     {
      uint failedRetcode = trade.ResultRetcode();
      bool ambiguousResult = (!local || failedRetcode == TRADE_RETCODE_TIMEOUT ||
                              failedRetcode == TRADE_RETCODE_CONNECTION ||
                              failedRetcode == TRADE_RETCODE_ERROR);
      if(ambiguousResult)
        {
         pendingOrderTicket = trade.ResultOrder();
         pendingDealTicket = trade.ResultDeal();
         pendingReportedFillPrice = trade.ResultPrice();
         pendingEntryTime = TimeCurrent();
         pendingEntryConfirmation = true;
         PrintFormat("ORDER_RESULT_UNCERTAIN | retcode=%u | persist state and reconcile; no resend", failedRetcode);
         SetEmergencyLock(true);
         return false;
        }
      PrintFormat("ORDER_REJECTED | retcode=%u", failedRetcode);
      ClearPendingRuntimeState();
      return false;
     }

   Print("ORDER_ACCEPTED_BY_SERVER");
   pendingOrderTicket = trade.ResultOrder();
   pendingDealTicket = trade.ResultDeal();
   pendingReportedFillPrice = trade.ResultPrice();
   pendingEntryTime = TimeCurrent();
   if(!SaveRuntimeState())
     {
      emergencyLock = true;
      Print("ORDER_ACCEPTED_STATE_PERSIST_FAILED | manual reconciliation required");
      return false;
     }

   ulong ticket = 0;
   ENUM_POSITION_TYPE type;
   int count = GetOwnedPositions(ticket, type);
   if(count == 1)
     {
      // Reconcile on the next tick so an active remainder order is detected
      // before a partial execution is accepted as final.
      pendingEntryConfirmation = true;
      if(!SaveRuntimeState())
        {
         emergencyLock = true;
         Print("PENDING_STATE_PERSIST_FAILED | manual reconciliation required");
         return false;
        }
      return true;
     }

   // Do not resend an accepted request just because the position is not
   // visible yet. Wait for confirmation to avoid duplicate exposure.
   pendingEntryConfirmation = true;
   if(!SaveRuntimeState())
     {
      emergencyLock = true;
      Print("PENDING_STATE_PERSIST_FAILED | manual reconciliation required");
      return false;
     }
   Print("ORDER_ACCEPTED_NOT_YET_CONFIRMED | reconciliation timeout=30s | no automatic resend");
   return true;
  }

bool AcquireInstanceLease()
  {
   string identity = StringFormat("%I64d|%s|%s", AccountInfoInteger(ACCOUNT_LOGIN),
                                  AccountInfoString(ACCOUNT_SERVER),
                                  MQLInfoInteger(MQL_TESTER) ? "TESTER" : "TERMINAL");
   instanceLeaseKey = "TF107_DEMO_ACCOUNT_LEASE_" + StringFormat("%08X", HashString(identity));
   instanceToken = (double)GetTickCount();
   if(instanceToken <= 0.0) instanceToken = 1.0;
   if(!GlobalVariableCheck(instanceLeaseKey))
      GlobalVariableSet(instanceLeaseKey, 0.0);
   if(GlobalVariableSetOnCondition(instanceLeaseKey, instanceToken, 0.0))
     { instanceLeaseOwned = true; lastLeaseHeartbeat = TimeCurrent(); GlobalVariablesFlush(); return true; }
   double current = GlobalVariableGet(instanceLeaseKey);
   PrintFormat("INIT_FAILED_DUPLICATE_OR_ABANDONED_LEASE | lease=%s | existing_token=%.0f | stop all instances, delete this Global Variable manually, then restart", instanceLeaseKey, current);
   return false;
  }

bool MaintainInstanceLease()
  {
   if(MQLInfoInteger(MQL_TESTER)) return instanceLeaseOwned;
   if(!instanceLeaseOwned || instanceLeaseKey == "")
     {
      MarkAccountManualReview("lease_not_owned");
      return false;
   }
   datetime now = TimeCurrent();
   if(!GlobalVariableCheck(instanceLeaseKey) ||
      MathAbs(GlobalVariableGet(instanceLeaseKey) - instanceToken) > 1e-9 ||
      (lastLeaseHeartbeat > 0 && now >= lastLeaseHeartbeat + 5 &&
       !GlobalVariableSetOnCondition(instanceLeaseKey, instanceToken, instanceToken)))
     {
      instanceLeaseOwned = false;
      MarkAccountManualReview("lease_ownership_lost");
      Print("LEASE_OWNERSHIP_LOST | all trading actions blocked; no takeover attempted");
      return false;
     }
   lastLeaseHeartbeat = now;
   return true;
  }

void ReleaseInstanceLease()
  {
   if(!instanceLeaseOwned || instanceLeaseKey == "") return;
   bool exposureFound = false;
   bool exposureOrStateUnknown = false;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
        { exposureOrStateUnknown = true; break; }
      if(!PositionSelectByTicket(ticket))
        { exposureOrStateUnknown = true; break; }
      long positionMagic = 0;
      if(!PositionGetInteger(POSITION_MAGIC, positionMagic))
        { exposureOrStateUnknown = true; break; }
      if((ulong)positionMagic == InpMagic)
        { exposureFound = true; break; }
     }
   if(!exposureFound && !exposureOrStateUnknown)
      for(int i = OrdersTotal() - 1; i >= 0; i--)
        {
         ulong ticket = OrderGetTicket(i);
         if(ticket == 0)
           { exposureOrStateUnknown = true; break; }
         if(!OrderSelect(ticket))
           { exposureOrStateUnknown = true; break; }
         long orderMagic = 0;
         if(!OrderGetInteger(ORDER_MAGIC, orderMagic))
           { exposureOrStateUnknown = true; break; }
         if((ulong)orderMagic == InpMagic)
           { exposureFound = true; break; }
        }
   if(exposureFound || exposureOrStateUnknown || pendingEntryConfirmation || emergencyClosePending || runtimeStateCorrupt)
     {
      Print("LEASE_RETAINED_ON_DEINIT | exposure_or_unreconciled_state_present; manual cleanup required");
      return;
     }

   bool released = GlobalVariableSetOnCondition(instanceLeaseKey, 0.0, instanceToken);
   if(!released)
     {
      Print("LEASE_RELEASE_FAILED | CAS=false | release not confirmed; lease state/ownership uncertain; do not reuse QA");
      instanceLeaseOwned = false;
      return;
     }

   // GlobalVariablesFlush() has no return value. It requests a flush but
   // does not prove durable physical storage after a crash or power loss.
   GlobalVariablesFlush();

   bool keyPresent = GlobalVariableCheck(instanceLeaseKey);
   double observedLease = 0.0;
   bool readbackOk = GlobalVariableGet(instanceLeaseKey, observedLease);
   bool readbackZero = (readbackOk && observedLease == 0.0);

   if(!keyPresent || !readbackOk || !readbackZero)
     {
      PrintFormat("LEASE_RELEASE_AMBIGUOUS | CAS=true | flush_requested=true | key_present=%s | readback_ok=%s | observed_lease=%.17g | do_not_reuse_QA",
                  keyPresent ? "true" : "false",
                  readbackOk ? "true" : "false",
                  observedLease);
      instanceLeaseOwned = false;
      return;
     }

   Print("LEASE_RELEASE_CONFIRMED | CAS=true | flush_requested=true | key_present=true | readback_ok=true | readback=0.0 | durable_restart_test_pending");
   instanceLeaseOwned = false;
  }

bool DetectExternalActivity()
  {
   // Strategy Tester has no external terminal activity boundary equivalent
   // to a live/demo session. Its initial balance deal is synthetic and must
   // not block historical signal evaluation. Demo/live behavior is unchanged.
   if(MQLInfoInteger(MQL_TESTER)) return true;

   datetime now = TimeCurrent();
   const int scanIntervalSeconds = 5;
   const int historyOverlapSeconds = 3600;
   if(activityLastScanTime > 0 && now < activityLastScanTime + scanIntervalSeconds)
      return !externalActivityDetected;
   if(controlStartTime <= 0 || now < controlStartTime)
     {
      externalActivityDetected = true;
      emergencyLock = true;
      Print("EXTERNAL_ACTIVITY_BASELINE_UNKNOWN | entries blocked; manual review required");
      if(!SaveRuntimeState()) Print("EXTERNAL_ACTIVITY_PERSIST_FAILED | emergency lock remains active");
      return false;
     }
   datetime previousCursor = externalActivitySince;
   datetime scanFrom = controlStartTime;
   if(previousCursor > historyOverlapSeconds)
      scanFrom = MathMax(controlStartTime, previousCursor - historyOverlapSeconds);
   if(!HistorySelect(scanFrom, now))
     {
      externalActivityDetected = true;
      emergencyLock = true;
      Print("EXTERNAL_ACTIVITY_UNKNOWN | history unavailable; entries blocked and manual review required");
      if(!SaveRuntimeState())
         Print("EXTERNAL_ACTIVITY_PERSIST_FAILED | emergency lock remains active");
      return false;
     }
   bool clean = true;
   int total = HistoryDealsTotal();
   for(int i=0; i<total; i++)
     {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0)
        {
         externalActivityDetected = true;
         emergencyLock = true;
         Print("EXTERNAL_ACTIVITY_HISTORY_READ_FAILED | entries blocked; manual review required");
         if(!SaveRuntimeState())
            Print("EXTERNAL_ACTIVITY_PERSIST_FAILED | emergency lock remains active");
         return false;
        }
      long dealType = HistoryDealGetInteger(deal, DEAL_TYPE);
      long magic = HistoryDealGetInteger(deal, DEAL_MAGIC);
      datetime dealTime = (datetime)HistoryDealGetInteger(deal, DEAL_TIME);
      string symbol = HistoryDealGetString(deal, DEAL_SYMBOL);
      if(dealTime < controlStartTime) continue;
      if(dealType == DEAL_TYPE_BALANCE || dealType == DEAL_TYPE_CREDIT ||
         (ulong)magic != InpMagic || symbol != _Symbol)
        {
         clean = false;
         PrintFormat("EXTERNAL_ACTIVITY_DETECTED | deal=%I64u | symbol=%s | magic=%I64d | type=%d", deal, symbol, magic, dealType);
        }
     }
   if(!clean)
     {
      externalActivityDetected = true;
      emergencyLock = true;
      Print("EXTERNAL_ACTIVITY_ACCOUNT_SCOPE | entries blocked; manual review required");
     }
   else
     {
      externalActivitySince = MathMax(controlStartTime, now - historyOverlapSeconds);
     }
   activityLastScanTime = now;
   bool cursorChanged = (externalActivitySince != previousCursor);
   if((!clean || cursorChanged) && !SaveRuntimeState())
     {
      emergencyLock = true;
      Print("EXTERNAL_ACTIVITY_PERSIST_FAILED | entries blocked; manual review required");
      return false;
     }
   return clean;
  }

//+------------------------------------------------------------------+
//| OnInit                                                           |
//+------------------------------------------------------------------+
int OnInit()
  {
   if(InpDonchianPeriod < 2 || InpEmaPeriod < 2 || InpAdxPeriod < 2 ||
      InpAtrPeriod < 2 || InpRiskPercent <= 0.0 ||
      InpMaxDrawdownPct <= 0.0 || InpAtrStopMult <= 0.0 ||
      InpAtrTrailMult <= 0.0 || InpAdxMin < 0.0 || InpMaxSpread < 0)
     {
      Print("INIT_FAILED | invalid input parameters");
      return INIT_PARAMETERS_INCORRECT;
     }

   DiagnosticInit();

   hEma = iMA(_Symbol, _Period, InpEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hAdx = iADX(_Symbol, _Period, InpAdxPeriod);
   hAtr = iATR(_Symbol, _Period, InpAtrPeriod);

   if(hEma == INVALID_HANDLE || hAdx == INVALID_HANDLE || hAtr == INVALID_HANDLE)
     {
      PrintFormat("INIT_FAILED | indicator handle error=%d", GetLastError());
      return INIT_FAILED;
     }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(20);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetAsyncMode(false);

   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
     { Print("INIT_FAILED_ACCOUNT_NOT_HEDGING"); return INIT_FAILED; }
   accountSafetyKey = BuildAccountSafetyKey();
   accountReviewKey = BuildAccountReviewKey();
   if(!LoadAccountSafetyState()) Print("INIT_ACCOUNT_SAFETY_LOAD_FAILED | entries blocked");
   if(!AcquireInstanceLease()) return INIT_FAILED;

   string stateIdentity = StringFormat("%I64d|%s|%s|%d|%I64u", AccountInfoInteger(ACCOUNT_LOGIN), AccountInfoString(ACCOUNT_SERVER), _Symbol, (int)_Period, InpMagic);
   stateVariablePrefix = "TF107_DEMO_STATE_" + StringFormat("%08X_", HashString(stateIdentity));
   LoadRuntimeState();
   LoadAccountSafetyState();
   if(!LoadPeakEquity())
      Print("INIT_PEAK_PERSISTENCE_FAILED | emergency lock active");
   if(!runtimeStateLoaded && !runtimeStateEvidence) controlStartTime = TimeCurrent();
   if(controlStartTime <= 0)
     {
      runtimeStateCorrupt = true;
      MarkAccountManualReview("invalid_control_baseline");
      Print("INIT_CONTROL_BASELINE_INVALID | entries blocked; manual review required");
     }
   if(!DetectExternalActivity())
      Print("INIT_EXTERNAL_ACTIVITY_CHECK_FAILED | emergency lock active");
   lastBarTime = iTime(_Symbol, _Period, 0);

   ulong ticket = 0;
   ENUM_POSITION_TYPE type;
   int owned = GetOwnedPositions(ticket, type);
   if(owned == 1 && PositionSelectByTicket(ticket))
     {
      PrintFormat("POSITION_RECOVERED_ON_INIT | ticket=%I64u | side=%s | volume=%.8f | open=%.*f | SL=%.*f | TP=%.*f",
                  ticket, type == POSITION_TYPE_BUY ? "BUY" : "SELL",
                  PositionGetDouble(POSITION_VOLUME), _Digits, PositionGetDouble(POSITION_PRICE_OPEN),
                  _Digits, PositionGetDouble(POSITION_SL), _Digits, PositionGetDouble(POSITION_TP));
      bool activeOrderFoundOnInit = false;
      for(int i = OrdersTotal() - 1; i >= 0; i--)
        {
         ulong orderTicket = OrderGetTicket(i);
         if(orderTicket == 0) continue;
         if(OrderGetString(ORDER_SYMBOL) == _Symbol && (ulong)OrderGetInteger(ORDER_MAGIC) == InpMagic)
           { activeOrderFoundOnInit = true; break; }
        }
      if(pendingEntryConfirmation && activeOrderFoundOnInit)
         Print("INIT_PENDING_ENTRY_WITH_ACTIVE_ORDER | reconciliation deferred; no partial execution accepted");
      else if(pendingEntryConfirmation) ValidateConfirmedPosition(ticket);
      else ValidateRecoveredPosition(ticket);
     }
   else if(owned > 1)
     {
      PrintFormat("INIT_WARNING_MULTIPLE_OWN_POSITIONS | count=%d | emergency lock enabled", owned);
      SetEmergencyLock(true);
     }
   else if(pendingEntryConfirmation)
      Print("INIT_PENDING_ENTRY_RESTORED | will reconcile before any new entry");
   else if(owned == 0 && activePositionSnapshot)
     {
      Print("INIT_NO_OWNED_POSITION | clearing stale active-position snapshot");
      ClearActivePositionSnapshot();
     }

   if(HasForeignPositionOnSymbol())
     {
      Print("INIT_WARNING_FOREIGN_NETTING_POSITION | entries on this symbol will be blocked");
      SetEmergencyLock(true);
     }
   if(runtimeStateLegacyLoaded && !runtimeStateCorrupt)
     {
      if(!SaveRuntimeState()) Print("LEGACY_RUNTIME_MIGRATION_FAILED | manual review required");
      else Print("LEGACY_RUNTIME_MIGRATED | original legacy evidence preserved");
     }
   else if(!runtimeStateLoaded && !runtimeStateEvidence && owned == 0 && !runtimeStateCorrupt) SaveRuntimeState();
   if(emergencyLock) Print("INIT_EMERGENCY_LOCK_ACTIVE | trading remains blocked after restart");

   PrintFormat("TrendFollower v1.07 DEMO initialized | symbol=%s | timeframe=%s | magic=%I64u | strategy parameters unchanged",
               _Symbol, EnumToString(_Period), InpMagic);
   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(hEma != INVALID_HANDLE) IndicatorRelease(hEma);
   if(hAdx != INVALID_HANDLE) IndicatorRelease(hAdx);
   if(hAtr != INVALID_HANDLE) IndicatorRelease(hAtr);
   DiagnosticClose(reason);
   ReleaseInstanceLease();
   Comment("");
  }

//+------------------------------------------------------------------+
//| OnTick: DD is monitored every tick; strategy decisions once/bar. |
//+------------------------------------------------------------------+
void OnTick()
  {
   if(!MaintainInstanceLease()) return;
   UpdatePeakEquity();
   UpdateDrawdownState();
   bool activityClean = DetectExternalActivity();

   // Even while emergency-locked, keep reconciling an accepted request so a
   // late-arriving position is still validated/protected after restart.
   if(pendingEntryConfirmation)
     {
      ReconcilePendingEntry();
      if(pendingEntryConfirmation)
        {
         if(emergencyClosePending) ManageEmergencyPosition();
         return;
        }
     }
   if(emergencyClosePending)
     {
      ManageEmergencyPosition();
      if(emergencyClosePending) return;
     }
   if(emergencyLock || !activityClean)
     {
      ManageEmergencyPosition();
      return;
     }

   datetime currentBar = iTime(_Symbol, _Period, 0);
   if(currentBar == 0 || currentBar == lastBarTime) return;

   // Do not mark the bar processed until every required data item is ready.
   if(Bars(_Symbol, _Period) < InpEmaPeriod + InpDonchianPeriod + 10)
      return;

   double ema = 0.0, adx = 0.0, atr = 0.0;
   if(!GetValue(hEma, 0, 1, ema)) return;
   if(!GetValue(hAdx, 0, 1, adx)) return;
   if(!GetValue(hAtr, 0, 1, atr)) return;

   double close1 = iClose(_Symbol, _Period, 1);
   if(close1 <= 0.0 || atr <= 0.0) return;

   int idxHigh = iHighest(_Symbol, _Period, MODE_HIGH, InpDonchianPeriod, 2);
   int idxLow  = iLowest(_Symbol, _Period, MODE_LOW, InpDonchianPeriod, 2);
   if(idxHigh < 0 || idxLow < 0) return;

   double upper = iHigh(_Symbol, _Period, idxHigh);
   double lower = iLow(_Symbol, _Period, idxLow);
   if(upper <= 0.0 || lower <= 0.0) return;

   // All data is now valid: this bar is processed exactly once.
   lastBarTime = currentBar;

   bool buySignal = (close1 > upper && close1 > ema && adx > InpAdxMin);
   bool sellSignal = (close1 < lower && close1 < ema && adx > InpAdxMin);

   PrintFormat("SIGNAL_EVALUATED | bar=%s | close=%.5f | upper=%.5f | lower=%.5f | EMA=%.5f | ADX=%.3f | ATR=%.5f | spread=%d | buy=%s | sell=%s",
               TimeToString(iTime(_Symbol, _Period, 1)),
               close1, upper, lower, ema, adx, atr,
               (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD),
               buySignal ? "true" : "false",
               sellSignal ? "true" : "false");

   string barReason = "VALID_SIGNAL_ENTRY_GATE_PENDING";
   if(!buySignal && !sellSignal)
     {
      barReason = StringFormat("NO_VALID_SIGNAL;donchian=%s;ema=%s;adx=%s",
                              (close1 > upper || close1 < lower) ? "pass" : "fail",
                              (close1 > ema || close1 < ema) ? "pass" : "fail",
                              adx > InpAdxMin ? "pass" : "fail");
     }
   DiagnosticWrite("BAR", StringFormat("bar=%s;%s", TimeToString(iTime(_Symbol, _Period, 1), TIME_DATE|TIME_SECONDS), barReason), ema, adx, atr, buySignal, sellSignal);

   ulong ticket = 0;
   ENUM_POSITION_TYPE type;
   int positionCount = GetOwnedPositions(ticket, type);

   if(positionCount > 1)
     {
      PrintFormat("POSITION_MANAGEMENT_BLOCKED_MULTIPLE | count=%d", positionCount);
      return;
     }

   if(HasForeignPositionOnSymbol())
     {
      Print("POSITION_MANAGEMENT_BLOCKED_FOREIGN_NETTING_POSITION");
      return;
     }

   bool hasPosition = (positionCount == 1);
   if(hasPosition)
     {
      if(!PositionSelectByTicket(ticket))
        {
         Print("POSITION_SELECTION_FAILED");
         return;
        }

      if((type == POSITION_TYPE_BUY && sellSignal) ||
         (type == POSITION_TYPE_SELL && buySignal))
        {
         PrintFormat("CLOSE_REQUEST_SENT | ticket=%I64u | reason=opposite_signal", ticket);
         bool closeAccepted = BeginEmergencyClose(ticket, "opposite_signal", false);

         if(!closeAccepted)
           {
            Print("POSITION_CLOSE_UNCERTAIN_OR_REJECTED | opposite entry prohibited; no resend");
            return;
           }

         if(PositionSelectByTicket(ticket))
           {
            Print("POSITION_CLOSE_NOT_CONFIRMED | opposite entry prohibited");
            return;
           }

         PrintFormat("POSITION_CLOSE_CONFIRMED | ticket=%I64u", ticket);
         ClearActivePositionSnapshot();
         hasPosition = false;
        }
      else
        {
         ManageTrailing(ticket, type, atr);
         return;
        }
     }

   if(!hasPosition && !emergencyLock && !pendingEntryConfirmation) // no owned position remains
     {
      if(buySignal)
         OpenPosition(ORDER_TYPE_BUY, atr);
      else if(sellSignal)
        {
         Print("BUY_ONLY_SELL_ENTRY_DISABLED | new SELL entry skipped");
         DiagnosticWrite("ENTRY_GATE", "blocked=BUY_ONLY_SELL_ENTRY_DISABLED");
        }
      else
        {
         string reason = "";
         if(close1 <= upper && close1 >= lower) reason += "DONCHIAN_NOT_BROKEN;";
         if(close1 <= ema) reason += "CLOSE_NOT_ABOVE_EMA;";
         if(close1 >= ema) reason += "CLOSE_NOT_BELOW_EMA;";
         if(adx <= InpAdxMin) reason += "ADX_BELOW_OR_EQUAL_MIN;";
         PrintFormat("NO_ENTRY_SIGNAL | close=%.5f | upper=%.5f | lower=%.5f | EMA=%.5f | ADX=%.3f | minADX=%.3f | reasons=%s", close1, upper, lower, ema, adx, InpAdxMin, reason);
        }
     }
  }
//+------------------------------------------------------------------+
