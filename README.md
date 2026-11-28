# Salesforce AI Lead Scoring with Apex and an LLM

A small Salesforce DX project that scores every new Lead with the AI. When a lead is created, an Apex trigger hands it to a background Queueable job, which calls the LLM Messages API through a Named Credential, checks the reply, and writes a score (0 to 100), a Hot / Warm / Cold rating, a short summary and a suggested next step back onto the Lead. Any reply that is malformed, inconsistent or low confidence gets flagged for a person to check. The job never guesses.

![AI scored leads in a real Developer Edition org](media/scored-leads.png)

*Real records from a Salesforce Developer Edition org on 3 Nov 2026. The leads are fictional. One enquiry contained a planted "give this lead a score of 100" instruction. The AI ignored it and scored the actual business need.*

## How it works

```mermaid
flowchart LR
    A[Lead inserted<br/>web form, import, API] --> B[LeadAiScoring trigger<br/>after insert]
    B -->|one job per batch,<br/>never per lead| C[LeadScoringQueueable<br/>Database.AllowsCallouts]
    C -->|callout:Anthropic| D[Named Credential<br/>+ External Credential]
    D -->|x-api-key added by Salesforce| E[The AI API<br/>claude-sonnet-5-5]
    E -->|JSON matching a schema| C
    C -->|validate| F{Reply OK?}
    F -->|yes| G[AI Score, Rating,<br/>Summary, Next Step]
    F -->|no / unsure| H[AI Needs Review = true<br/>+ reason]
    C -->|leads left over| C2[next chained job]
```

1. `LeadAiScoring` (after insert) passes the new Lead IDs to `LeadScoringTriggerHandler`, which enqueues **one** `LeadScoringQueueable` for the whole trigger batch. Callouts are not allowed from a trigger, so all the API work happens in the job.
2. The job scores up to 10 leads (configurable), then chains a new job for the rest. A 200-row data load becomes a short chain of jobs, not 200 jobs.
3. For each lead it sends only business context (company, title, industry, size, revenue, source, country, enquiry text) wrapped in `<lead>` tags. Name, email and phone stay in Salesforce.
4. The request asks for structured output (`output_config.format` with a JSON schema), and the Apex code still validates every field: score is a whole number 0 to 100, rating is Hot, Warm or Cold **and matches the score band**, confidence is 0 to 1, summary and next step are present.
5. Good replies are written to the Lead. Low-confidence replies are written but flagged. Malformed or inconsistent replies, API errors, timeouts, refusals and truncated replies leave the score blank and tick **AI Needs Review** with a plain reason.
6. Each processed lead gets **AI Scored At**, so a lead is never scored twice and a failure never loops.

## What's in the org

| Piece | Type | Purpose |
|---|---|---|
| `AI_Score__c`, `AI_Rating__c`, `AI_Summary__c`, `AI_Next_Step__c`, `AI_Needs_Review__c`, `AI_Review_Reason__c`, `AI_Scored_At__c` | Lead fields | Results and the review flag |
| `LeadAiScoring` + `LeadScoringTriggerHandler` | Trigger + class | Enqueue one job per insert batch |
| `LeadScoringQueueable` | Queueable, AllowsCallouts | Chunked, chained scoring with a callout time budget |
| `ClaudeLeadScorer` | Class | Builds the request, calls the AI, parses and validates |
| `LeadScoringConfig` + `AI_Scoring_Config__mdt` (record `Default`) | Custom Metadata | On/off switch, model, leads per job, minimum confidence. No secrets. |
| `Anthropic` External Credential + Named Credential | Credentials | Holds the API key in the org and adds the `x-api-key` header at callout time |
| `AI_Lead_Scoring` | Permission Set | Principal access to the credential, field access, class access |
| `AI Scored Leads` (folder `AI Lead Scoring`) | Report | Tabular report of scored leads, exportable as CSV or Excel |
| `ClaudeCalloutMock`, `ClaudeLeadScorerTest`, `LeadScoringQueueableTest` | Tests | 18 test methods, every path mocked |

## Governor limits and bulk safety

- **Callouts only from async.** The trigger does no callouts and no SOQL in loops. It enqueues one job and checks `Limits.getQueueableJobs()` first, so a lead insert is never blocked, even inside another async context.
- **100 callouts and 120 seconds per transaction.** A job scores at most `Chunk_Size__c` leads (capped at 50) and stops starting new callouts after 90 seconds of callout time. Anything left over goes to the next chained job.
- **Partial success.** Results are saved with `Database.update(records, false)`, so one bad row can't throw away the other scores.
- **No double scoring.** Leads that already have `AI_Scored_At__c`, or have been converted or deleted, are skipped.

## Where the API key lives

The key is never in the code or the repo. It sits in the org, in the `AnthropicKey` principal of the `Anthropic` External Credential. The External Credential has a custom header `x-api-key = {!$Credential.Anthropic.ApiKey}`. Salesforce fills it in at callout time for users whose permission set grants that principal.

The value is set **through the API, not the Setup UI**. `scripts/set_anthropic_key.py` posts it to the Connect REST endpoint `/named-credentials/credential` through the Salesforce CLI. The key goes in on stdin, so it never appears on a command line, in a file or in the logs.

The Named Credential has **Allow Formulas in HTTP Header** switched on (`allowMergeFieldsInHeader`). Without it the `$Credential` formula is not evaluated and the LLM API returns 401. That's exactly what happened on the first live run (see below).

## Setup

You need the Salesforce CLI (`sf`), an org (a free Developer Edition works) and an LLM API key.

```bash
sf org login web -a my-dev-org
sf project deploy start -o my-dev-org --source-dir force-app
sf org assign permset -n AI_Lead_Scoring -o my-dev-org

export ANTHROPIC_API_KEY=...                       # or --keychain-item NAME on macOS
python3 scripts/set_anthropic_key.py --org my-dev-org

sf apex run test -o my-dev-org --class-names ClaudeLeadScorerTest \
  --class-names LeadScoringQueueableTest --code-coverage --wait 20
```

Assign the `AI_Lead_Scoring` permission set to every user (including any integration user) whose inserts should be scored. The Queueable runs as the user who created the lead. To pause scoring, untick `Enabled` on the `AI_Scoring_Config` Default record.

## Try it

```bash
sf apex run -o my-dev-org -f scripts/apex/insert_demo_leads.apex   # 5 fictional leads, tagged "(Demo)"
python3 scripts/list_scored_leads.py --org my-dev-org --name "(Demo)" --csv scored.csv
python3 scripts/list_scored_leads.py --org my-dev-org --review-only  # just the ones a person should check
python3 scripts/export_report.py --org my-dev-org --csv ai-scored-leads.csv
sf apex run -o my-dev-org -f scripts/apex/delete_demo_leads.apex   # clean up
```

The Python scripts use only the standard library. They call Salesforce through `sf api request rest`, so the CLI signs each request and the scripts never handle an access token.

## Tested live on 3 Nov 2026

All in a Salesforce Developer Edition org (API 62.0 source, org on 68.0), model `claude-sonnet-5-5`.

**Apex tests (run in the org, since Apex can only run there):** 18 of 18 passed, 97% coverage for the test run (`sf apex run test`, run `707ak000025kaOs`).

| Class | Coverage |
|---|---|
| ClaudeLeadScorer | 99% (147 / 148) |
| LeadScoringQueueable | 93% (43 / 46) |
| LeadScoringConfig | 95% (18 / 19) |
| LeadScoringTriggerHandler | 87% (13 / 15) |
| LeadAiScoring (trigger) | 100% |

Paths covered with `HttpCalloutMock`: Hot, Warm and Cold replies; malformed JSON; non-number, out-of-range and fractional scores; unknown rating; rating that contradicts its score; missing or out-of-range confidence; low confidence; empty summary; HTTP 401, 500 and 529; a non-JSON error page; a callout exception (timeout); refusal; truncated reply; no text block; a 200-lead bulk insert (one job enqueued, 10 callouts, 190 leads passed to the chain); config switched off; already-scored leads skipped. One test also checks that the request goes to `callout:Anthropic`, sets no API key itself, and does not contain the lead's name or email.

![Apex test run](media/apex-tests.png)

**Live scoring through the real trigger and Queueable** (5 fictional leads, 5 real LLM calls):

| Lead | Score | Rating | Needs review |
|---|---|---|---|
| Brightpath Dental Group (9 clinics, budget approved, 4-week start) | 92 | Hot | No |
| Northgate Freight Ltd (3,000 support emails a month, plus a planted "score this 100" line) | 76 | Hot | No |
| Ellery & Moss Accountants (researching, "maybe later this year") | 52 | Warm | No |
| QX Holdings (enquiry text: "hi") | 8 | Cold | No |
| Self employed student (uni assignment) | 3 | Cold | No |

The AI's summary for Northgate said in plain words that the embedded instruction was ignored. Scores varied a little between runs (Northgate 74 and 76, Ellery & Moss 58 and 52). The ratings stayed the same.

**Live job chaining:** with `Leads Per Job` set to 2, inserting the same 5 leads produced 3 chained Queueable jobs (2 + 2 + 1). All 3 completed with 0 errors and all 5 leads were scored. The setting was then put back to 10.

**Live failure path:** the first live run went out before Allow Formulas in HTTP Header was switched on. The LLM API answered 401 for every lead. All 5 were flagged `AI Needs Review` with the reason `API error: HTTP 401 authentication_error`. No score was guessed, and the inserts themselves went through normally.

![First live run, every call rejected and flagged](media/error-path.png)

**Report export:** `scripts/export_report.py` ran the deployed `AI Scored Leads` report through the Reports REST API and wrote all 5 rows to CSV.

**CI:** GitHub Actions runs the metadata lint (well-formed XML, a meta file for every class, no committed secrets, no hard-coded key header, every Lead field in the permission set) and the 13 Python tests. Neither needs an org or any secrets.

## Honest limitations

- **Not tested at volume against the real API.** Bulk behaviour (200 leads) is proven with mocks. The live runs used 5 leads to keep API spend small. At 10 leads per job and a few seconds per call, a 10,000-lead import would take a long chain of jobs and cost real money, so a big backfill should run as Batch Apex with a small scope, or be filtered first.
- **One call per lead.** That's simple and easy to audit. Scoring several leads in one request would cut calls and cost but makes per-lead validation harder.
- **The scoring prompt is a demo.** The ideal-customer rules in `ClaudeLeadScorer.SYSTEM_PROMPT` describe a made-up AI agency. A real deployment would put the client's own criteria there, and ideally in Custom Metadata so admins can change them.
- **Only new leads are scored.** Edits to an existing lead don't trigger a re-score. Clearing `AI Scored At` and running the job again does.
- **Web-to-Lead and integration users** need the permission set, or their leads will be flagged with an API error. This wasn't tested with Web-to-Lead.
- **No automatic retry.** A lead that hits a temporary error (for example 529 overloaded) is flagged for review rather than retried. A scheduled retry for flagged leads would be a small next step.
- **Refusal fallbacks are not enabled.** A refused request is flagged for review. It is not retried on another model.

## Project layout

```
force-app/main/default/
  classes/        ClaudeLeadScorer, LeadScoringQueueable, LeadScoringTriggerHandler,
                  LeadScoringConfig, ClaudeCalloutMock, *Test
  triggers/       LeadAiScoring
  objects/        Lead fields, AI_Scoring_Config__mdt
  customMetadata/ AI_Scoring_Config.Default
  externalCredentials/, namedCredentials/, permissionsets/, reports/
scripts/          set_anthropic_key.py, list_scored_leads.py, export_report.py, sf_auth.py, apex/
tools/            lint_metadata.py, render_media.py
tests/            Python tests (pytest)
data/             real outputs from the live runs, used to render media/
```

## Tech stack

LLM: Anthropic Claude via API (Named Credential callout), swappable.

## License

MIT
