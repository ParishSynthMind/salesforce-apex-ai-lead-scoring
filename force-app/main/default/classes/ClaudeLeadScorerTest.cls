@IsTest
private class ClaudeLeadScorerTest {
    static HttpResponse res(Integer status, String body) {
        HttpResponse r = new HttpResponse();
        r.setStatusCode(status);
        r.setBody(body);
        return r;
    }

    static ClaudeLeadScorer.Result parse(String jsonText) {
        return ClaudeLeadScorer.parseResponse(res(200, ClaudeCalloutMock.envelope(jsonText, 'end_turn')), 0.6);
    }

    static String reply(Object score, Object rating, Object confidence) {
        return JSON.serialize(new Map<String, Object>{
            'score' => score, 'rating' => rating, 'summary' => 'Why.', 'next_step' => 'Call them.', 'confidence' => confidence
        });
    }

    @IsTest
    static void hotReplyIsAccepted() {
        ClaudeLeadScorer.Result r = parse(reply(88, 'Hot', 0.9));
        Assert.areEqual(88, r.score);
        Assert.areEqual('Hot', r.rating);
        Assert.areEqual('Call them.', r.nextStep);
        Assert.isFalse(r.needsReview);
        Assert.areEqual('claude-sonnet-5-5', r.modelUsed);
    }

    @IsTest
    static void coldAndWarmBands() {
        Assert.areEqual('Cold', parse(reply(12, 'Cold', 0.8)).rating);
        Assert.areEqual('Warm', parse(reply(55, 'Warm', 0.8)).rating);
        Assert.areEqual('Hot', ClaudeLeadScorer.bandFor(70));
        Assert.areEqual('Warm', ClaudeLeadScorer.bandFor(69));
        Assert.areEqual('Warm', ClaudeLeadScorer.bandFor(40));
        Assert.areEqual('Cold', ClaudeLeadScorer.bandFor(39));
    }

    @IsTest
    static void malformedJsonIsFlaggedNotGuessed() {
        ClaudeLeadScorer.Result r = parse('Sure! Here is the score: {score: 80');
        Assert.isTrue(r.needsReview);
        Assert.isNull(r.score);
        Assert.isNull(r.rating);
        Assert.isTrue(r.reviewReason.startsWith('Malformed AI reply'));
    }

    @IsTest
    static void badValuesAreFlagged() {
        Assert.isTrue(parse(reply('eighty', 'Hot', 0.9)).needsReview);
        Assert.isTrue(parse(reply(140, 'Hot', 0.9)).needsReview);
        Assert.isTrue(parse(reply(72.5, 'Hot', 0.9)).needsReview);
        Assert.isTrue(parse(reply(80, 'Lukewarm', 0.9)).needsReview);
        Assert.isTrue(parse(reply(80, 'Hot', 3)).needsReview);
        Assert.isTrue(parse(reply(80, 'Hot', null)).needsReview);
        ClaudeLeadScorer.Result mismatch = parse(reply(20, 'Hot', 0.9));
        Assert.isTrue(mismatch.needsReview);
        Assert.isNull(mismatch.score, 'inconsistent replies are not written');
        Assert.isTrue(parse(JSON.serialize(new Map<String, Object>{
            'score' => 80, 'rating' => 'Hot', 'summary' => '', 'next_step' => 'x', 'confidence' => 0.9
        })).needsReview);
    }

    @IsTest
    static void lowConfidenceIsWrittenButFlagged() {
        ClaudeLeadScorer.Result r = parse(reply(45, 'Warm', 0.3));
        Assert.areEqual(45, r.score);
        Assert.isTrue(r.needsReview);
        Assert.isTrue(r.reviewReason.contains('Low confidence'));
    }

    @IsTest
    static void apiErrorsAreFlagged() {
        ClaudeLeadScorer.Result r = ClaudeLeadScorer.parseResponse(
            res(529, '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}'), 0.6);
        Assert.isTrue(r.needsReview);
        Assert.areEqual('API error: HTTP 529 overloaded_error', r.reviewReason);
        Assert.isTrue(ClaudeLeadScorer.parseResponse(res(401, 'not json'), 0.6).reviewReason.startsWith('API error: HTTP 401'));
        Assert.isTrue(ClaudeLeadScorer.parseResponse(res(200, '<html>'), 0.6).needsReview);
        Assert.isTrue(ClaudeLeadScorer.parseResponse(null, 0.6).needsReview);
    }

    @IsTest
    static void refusalTruncationAndEmptyRepliesAreFlagged() {
        Assert.isTrue(ClaudeLeadScorer.parseResponse(res(200, ClaudeCalloutMock.envelope('', 'refusal')), 0.6).reviewReason.contains('declined'));
        Assert.isTrue(ClaudeLeadScorer.parseResponse(res(200, ClaudeCalloutMock.envelope('{"score":', 'max_tokens')), 0.6).reviewReason.contains('cut off'));
        Assert.isTrue(ClaudeLeadScorer.parseResponse(res(200, '{"stop_reason":"end_turn","content":[]}'), 0.6).reviewReason.contains('no text'));
    }

    @IsTest
    static void requestUsesNamedCredentialAndSendsNoContactDetails() {
        Lead l = new Lead(LastName = 'Okafor', FirstName = 'Ada', Email = 'ada@example.com', Phone = '+44 20 0000 0000',
            Company = 'Brightpath Dental Group', Title = 'Operations Director', Industry = 'Healthcare',
            NumberOfEmployees = 85, Description = 'We want a chatbot for bookings.');
        ClaudeCalloutMock mock = ClaudeCalloutMock.scored(81, 'Hot', 0.85);
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        ClaudeLeadScorer.Result r = new ClaudeLeadScorer(LeadScoringConfig.load()).score(l);
        Test.stopTest();
        Assert.areEqual(81, r.score);
        Assert.areEqual('callout:Anthropic/v1/messages', mock.lastRequest.getEndpoint());
        Assert.areEqual('2023-06-01', mock.lastRequest.getHeader('anthropic-version'));
        Assert.isNull(mock.lastRequest.getHeader('x-api-key'), 'the key is added by the External Credential, not by code');
        String body = mock.lastRequest.getBody();
        Assert.isTrue(body.contains('Brightpath Dental Group'));
        Assert.isTrue(body.contains('json_schema'));
        Assert.isFalse(body.contains('ada@example.com'));
        Assert.isFalse(body.contains('Okafor'));
        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(body);
        Assert.areEqual('claude-sonnet-5-5', parsed.get('model'));
    }

    @IsTest
    static void calloutExceptionIsFlagged() {
        ClaudeCalloutMock mock = ClaudeCalloutMock.scored(81, 'Hot', 0.85);
        mock.throwError = true;
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        ClaudeLeadScorer.Result r = new ClaudeLeadScorer(LeadScoringConfig.load()).score(new Lead(Company = 'X'));
        Test.stopTest();
        Assert.isTrue(r.needsReview);
        Assert.isTrue(r.reviewReason.startsWith('Callout failed'));
    }

    @IsTest
    static void configFallsBackToSafeDefaults() {
        LeadScoringConfig.testOverride = new AI_Scoring_Config__mdt(
            Enabled__c = true, Model__c = null, Chunk_Size__c = 500, Min_Confidence__c = 0.75);
        LeadScoringConfig cfg = LeadScoringConfig.load();
        Assert.areEqual('claude-sonnet-5-5', cfg.model);
        Assert.areEqual(50, cfg.chunkSize, 'capped well under the 100 callout limit');
        Assert.areEqual(0.75, cfg.minConfidence);
    }
}
