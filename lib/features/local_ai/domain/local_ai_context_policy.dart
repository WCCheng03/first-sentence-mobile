class LocalAiContextPolicy {
  static const int maxTotalChars = 12000;
  static const int maxHistoryMessages = 16;
  static const int shortTermTokenBudget = 1500;
  static const int maxCurrentInputChars = 4000;
  static const int summaryTriggerMessages = 16;
  static const int summaryTriggerChars = 8000;
  static const int summaryTriggerTokenBudget = 2000;
  static const int summaryMaxChars = 200;
  static const int keepRecentMessages = 12;
  static const int summaryBatchMaxMessages = 4;
  static const int stateReserveChars = 800;
}
