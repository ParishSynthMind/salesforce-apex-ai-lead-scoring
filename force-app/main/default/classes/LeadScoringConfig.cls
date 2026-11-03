/**
 * Reads the AI_Scoring_Config__mdt "Default" record, with safe fallbacks.
 * No secrets live here: the Anthropic key is held by the External Credential.
 */
public with sharing class LeadScoringConfig {
    public static final String DEFAULT_MODEL = 'claude-sonnet-5-5';

    @TestVisible
    private static AI_Scoring_Config__mdt testOverride;

    public Boolean enabled = true;
    public String model = DEFAULT_MODEL;
    public Integer chunkSize = 10;
    public Decimal minConfidence = 0.6;

    public static LeadScoringConfig load() {
        LeadScoringConfig cfg = new LeadScoringConfig();
        AI_Scoring_Config__mdt rec = testOverride != null
            ? testOverride
            : AI_Scoring_Config__mdt.getInstance('Default');
        if (rec == null) {
            return cfg;
        }
        cfg.enabled = rec.Enabled__c;
        if (String.isNotBlank(rec.Model__c)) {
            cfg.model = rec.Model__c;
        }
        if (rec.Chunk_Size__c != null && rec.Chunk_Size__c >= 1) {
            // One job can make at most 100 callouts; keep well under that.
            cfg.chunkSize = Math.min(rec.Chunk_Size__c.intValue(), 50);
        }
        if (rec.Min_Confidence__c != null) {
            cfg.minConfidence = rec.Min_Confidence__c;
        }
        return cfg;
    }
}
