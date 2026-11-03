@IsTest
private class LeadScoringQueueableTest {
    static void useConfig(Boolean enabled, Integer chunkSize) {
        LeadScoringConfig.testOverride = new AI_Scoring_Config__mdt(
            Enabled__c = enabled, Model__c = 'claude-sonnet-5-5',
            Chunk_Size__c = chunkSize, Min_Confidence__c = 0.6);
    }

    static Lead newLead(String company) {
        return new Lead(LastName = 'Test', Company = company, Title = 'Head of Operations',
            Industry = 'Technology', NumberOfEmployees = 120, LeadSource = 'Web',
            Description = 'Looking for help automating our support inbox.');
    }

    static Lead reload(Id leadId) {
        return [SELECT AI_Score__c, AI_Rating__c, AI_Summary__c, AI_Next_Step__c,
                       AI_Needs_Review__c, AI_Review_Reason__c, AI_Scored_At__c
                FROM Lead WHERE Id = :leadId];
    }

    @IsTest
    static void hotLeadIsScoredByTriggerAndJob() {
        useConfig(true, 10);
        Test.setMock(HttpCalloutMock.class, ClaudeCalloutMock.scored(86, 'Hot', 0.9));
        Lead l = newLead('Northwind Clinics');
        Test.startTest();
        insert l;
        Assert.areEqual(1, LeadScoringTriggerHandler.jobsEnqueued);
        Test.stopTest();
        Lead after = reload(l.Id);
        Assert.areEqual(86, after.AI_Score__c);
        Assert.areEqual('Hot', after.AI_Rating__c);
        Assert.areEqual('Test next step.', after.AI_Next_Step__c);
        Assert.isFalse(after.AI_Needs_Review__c);
        Assert.isNotNull(after.AI_Scored_At__c);
    }

    @IsTest
    static void coldLeadIsScored() {
        useConfig(true, 10);
        Test.setMock(HttpCalloutMock.class, ClaudeCalloutMock.scored(14, 'Cold', 0.85));
        Lead l = newLead('Student project');
        Test.startTest();
        insert l;
        Test.stopTest();
        Lead after = reload(l.Id);
        Assert.areEqual('Cold', after.AI_Rating__c);
        Assert.areEqual(14, after.AI_Score__c);
        Assert.isFalse(after.AI_Needs_Review__c);
    }

    @IsTest
    static void malformedReplyFlagsLeadForReview() {
        useConfig(true, 10);
        Test.setMock(HttpCalloutMock.class, ClaudeCalloutMock.reply('I think this lead is pretty hot!'));
        Lead l = newLead('Contoso Legal');
        Test.startTest();
        insert l;
        Test.stopTest();
        Lead after = reload(l.Id);
        Assert.isTrue(after.AI_Needs_Review__c);
        Assert.isNull(after.AI_Score__c);
        Assert.isNull(after.AI_Rating__c);
        Assert.isTrue(after.AI_Review_Reason__c.startsWith('Malformed AI reply'));
        Assert.isNotNull(after.AI_Scored_At__c, 'processed, so it is not retried in a loop');
    }

    @IsTest
    static void apiErrorFlagsLeadForReview() {
        useConfig(true, 10);
        Test.setMock(HttpCalloutMock.class, new ClaudeCalloutMock(500,
            '{"type":"error","error":{"type":"api_error","message":"Internal server error"}}'));
        Lead l = newLead('Fabrikam Logistics');
        Test.startTest();
        insert l;
        Test.stopTest();
        Lead after = reload(l.Id);
        Assert.isTrue(after.AI_Needs_Review__c);
        Assert.areEqual('API error: HTTP 500 api_error', after.AI_Review_Reason__c);
        Assert.isNull(after.AI_Score__c);
    }

    @IsTest
    static void bulkInsertOf200EnqueuesOneJobAndChainsTheRest() {
        useConfig(true, 10);
        ClaudeCalloutMock mock = ClaudeCalloutMock.scored(75, 'Hot', 0.8);
        Test.setMock(HttpCalloutMock.class, mock);
        List<Lead> leads = new List<Lead>();
        for (Integer i = 0; i < 200; i++) {
            Lead l = newLead('Bulk Test Co ' + i);
            l.LastName = 'Bulk' + i;
            leads.add(l);
        }
        Test.startTest();
        insert leads;
        Assert.areEqual(1, LeadScoringTriggerHandler.jobsEnqueued, 'one job for 200 leads, not 200 jobs');
        Assert.areEqual(1, Limits.getQueueableJobs());
        Test.stopTest();
        Assert.areEqual(10, mock.calls, 'one job makes at most chunkSize callouts');
        Assert.areEqual(10, [SELECT COUNT() FROM Lead WHERE AI_Scored_At__c != null]);
        Assert.areEqual(190, [SELECT COUNT() FROM Lead WHERE AI_Scored_At__c = null]);
        Assert.areEqual(190, LeadScoringQueueable.lastChainedIds.size(), 'the rest goes to the next job in the chain');
        Assert.areEqual(leads[10].Id, LeadScoringQueueable.lastChainedIds[0]);
    }

    @IsTest
    static void disabledConfigDoesNothing() {
        useConfig(false, 10);
        Test.setMock(HttpCalloutMock.class, ClaudeCalloutMock.scored(90, 'Hot', 0.9));
        Lead l = newLead('Disabled Co');
        Test.startTest();
        insert l;
        Test.stopTest();
        Assert.areEqual(0, LeadScoringTriggerHandler.jobsEnqueued);
        Assert.isNull(reload(l.Id).AI_Scored_At__c);
    }

    @IsTest
    static void alreadyScoredLeadsAreSkipped() {
        useConfig(false, 10);
        Lead l = newLead('Scored Earlier Ltd');
        insert l;
        l.AI_Scored_At__c = System.now().addDays(-1);
        l.AI_Score__c = 33;
        update l;
        useConfig(true, 10);
        ClaudeCalloutMock mock = ClaudeCalloutMock.scored(90, 'Hot', 0.9);
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        System.enqueueJob(new LeadScoringQueueable(new List<Id>{ l.Id }));
        Test.stopTest();
        Assert.areEqual(0, mock.calls);
        Assert.areEqual(33, reload(l.Id).AI_Score__c);
    }

    @IsTest
    static void emptyJobIsANoOp() {
        useConfig(true, 10);
        Test.startTest();
        System.enqueueJob(new LeadScoringQueueable(new List<Id>()));
        Test.stopTest();
        Assert.isNull(LeadScoringQueueable.lastChainedIds);
    }
}
