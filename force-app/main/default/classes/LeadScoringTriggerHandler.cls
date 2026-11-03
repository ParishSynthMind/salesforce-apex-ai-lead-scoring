/**
 * After insert: collect the new leads and enqueue ONE background job for the
 * whole trigger batch (up to 200 records), never one job per lead.
 */
public with sharing class LeadScoringTriggerHandler {
    @TestVisible
    static Integer jobsEnqueued = 0;

    public static void afterInsert(List<Lead> newLeads) {
        LeadScoringConfig cfg = LeadScoringConfig.load();
        if (!cfg.enabled) {
            return;
        }
        List<Id> ids = new List<Id>();
        for (Lead l : newLeads) {
            if (!l.IsConverted && l.AI_Scored_At__c == null) {
                ids.add(l.Id);
            }
        }
        if (ids.isEmpty()) {
            return;
        }
        if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            // No room for another job in this transaction. Never block the insert;
            // the leads stay unscored and show up in the "not yet scored" view.
            System.debug(LoggingLevel.WARN, 'Queueable limit reached; ' + ids.size() + ' leads left unscored');
            return;
        }
        System.enqueueJob(new LeadScoringQueueable(ids));
        jobsEnqueued++;
    }
}
