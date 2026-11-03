trigger LeadAiScoring on Lead (after insert) {
    LeadScoringTriggerHandler.afterInsert(Trigger.new);
}
