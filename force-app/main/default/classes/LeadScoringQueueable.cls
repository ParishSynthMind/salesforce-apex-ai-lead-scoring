/**
 * Scores leads with Claude in the background. Callouts are not allowed from
 * a trigger, so the trigger only enqueues this job.
 *
 * Governor limits: one job scores at most `chunkSize` leads (default 10) and
 * stops early if it is close to the 120 second cumulative callout limit or
 * the 100 callout limit. Whatever is left is passed to a chained job, so a
 * 200 lead data load becomes a short chain of jobs rather than 200 jobs.
 */
public with sharing class LeadScoringQueueable implements Queueable, Database.AllowsCallouts {
    // Stop starting new callouts once this much callout time has been used.
    @TestVisible
    static final Integer CALLOUT_BUDGET_MS = 90000;

    @TestVisible
    static List<Id> lastChainedIds;

    private final List<Id> leadIds;

    public LeadScoringQueueable(List<Id> leadIds) {
        this.leadIds = leadIds;
    }

    public void execute(QueueableContext ctx) {
        LeadScoringConfig cfg = LeadScoringConfig.load();
        if (!cfg.enabled || leadIds == null || leadIds.isEmpty()) {
            return;
        }

        List<Id> batch = new List<Id>();
        List<Id> rest = new List<Id>();
        for (Integer i = 0; i < leadIds.size(); i++) {
            if (i < cfg.chunkSize) {
                batch.add(leadIds[i]);
            } else {
                rest.add(leadIds[i]);
            }
        }

        Map<Id, Lead> leads = new Map<Id, Lead>([
            SELECT Id, Company, Title, Industry, NumberOfEmployees, AnnualRevenue,
                   LeadSource, Country, Description, AI_Scored_At__c
            FROM Lead
            WHERE Id IN :batch AND IsConverted = false
        ]);

        ClaudeLeadScorer scorer = new ClaudeLeadScorer(cfg);
        List<Lead> updates = new List<Lead>();
        Long started = System.currentTimeMillis();
        for (Id leadId : batch) {
            Lead l = leads.get(leadId);
            if (l == null || l.AI_Scored_At__c != null) {
                continue; // deleted, converted or already scored
            }
            Boolean outOfBudget = Limits.getCallouts() >= Limits.getLimitCallouts()
                || System.currentTimeMillis() - started > CALLOUT_BUDGET_MS;
            if (outOfBudget) {
                rest.add(leadId);
                continue;
            }
            updates.add(apply(leadId, scorer.score(l)));
        }

        if (!updates.isEmpty()) {
            // Partial success: one bad row must not lose the other scores.
            Database.SaveResult[] results = Database.update(updates, false);
            for (Integer i = 0; i < results.size(); i++) {
                if (!results[i].isSuccess()) {
                    System.debug(LoggingLevel.ERROR, 'AI score not saved for ' + updates[i].Id + ': ' + results[i].getErrors());
                }
            }
        }

        if (!rest.isEmpty()) {
            lastChainedIds = rest;
            // Apex tests cannot chain Queueables, so the chain is recorded instead.
            if (!Test.isRunningTest()) {
                System.enqueueJob(new LeadScoringQueueable(rest));
            }
        }
    }

    @TestVisible
    static Lead apply(Id leadId, ClaudeLeadScorer.Result r) {
        Lead l = new Lead(Id = leadId);
        l.AI_Score__c = r.score;
        l.AI_Rating__c = r.rating;
        l.AI_Summary__c = r.summary;
        l.AI_Next_Step__c = r.nextStep;
        l.AI_Needs_Review__c = r.needsReview;
        l.AI_Review_Reason__c = r.reviewReason;
        l.AI_Scored_At__c = System.now();
        return l;
    }
}
