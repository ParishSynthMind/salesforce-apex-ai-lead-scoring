import csv
import json
import os
import sys

import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
sys.path.insert(0, os.path.join(ROOT, "tools"))

import export_report  # noqa: E402
import lint_metadata  # noqa: E402
import list_scored_leads as lsl  # noqa: E402
import set_anthropic_key  # noqa: E402
import sf_auth  # noqa: E402

LEADS = [
    {"attributes": {}, "Id": "00Q1", "Name": "Maya Rahman (Demo)", "Company": "Brightpath Dental Group",
     "AI_Score__c": 92.0, "AI_Rating__c": "Hot", "AI_Needs_Review__c": False, "AI_Review_Reason__c": None,
     "AI_Next_Step__c": "Call within 24 hours", "AI_Summary__c": "Strong fit.", "AI_Scored_At__c": "2026-11-03T15:02:00.000+0000"},
    {"attributes": {}, "Id": "00Q2", "Name": "Sam Quinn (Demo)", "Company": "QX Holdings",
     "AI_Score__c": None, "AI_Rating__c": None, "AI_Needs_Review__c": True,
     "AI_Review_Reason__c": "API error: HTTP 401 authentication_error",
     "AI_Next_Step__c": None, "AI_Summary__c": None, "AI_Scored_At__c": "2026-11-03T15:02:00.000+0000"},
]


class FakeRunner:
    def __init__(self, stdout, returncode=0, stderr=""):
        self.stdout, self.returncode, self.stderr = stdout, returncode, stderr
        self.calls = []

    def __call__(self, cmd, **kw):
        self.calls.append((cmd, kw))
        return self


def test_parse_included_with_and_without_blank_line():
    raw = 'HTTP/1.1 200 \ncontent-type: application/json\nsforce-limit-info: api-usage=1/15000\n{"a": 1}'
    assert sf_auth.parse_included(raw) == (200, {"a": 1})
    raw2 = 'HTTP/1.1 201 Created\r\ndate: x\r\n\r\n'
    assert sf_auth.parse_included(raw2) == (201, None)
    assert sf_auth.parse_included('HTTP/1.1 400 \nx-a: b\n[{"errorCode":"X"}]')[1][0]["errorCode"] == "X"


def test_rest_sends_body_on_stdin_never_on_command_line():
    runner = FakeRunner('HTTP/1.1 201 \ncontent-type: application/json\n')
    status, _ = sf_auth.rest("dev", "/x", "POST", {"secret": "s3cr3t"}, runner=runner)
    cmd, kw = runner.calls[0]
    assert status == 201
    assert "s3cr3t" not in " ".join(cmd)
    assert json.loads(kw["input"]) == {"secret": "s3cr3t"}
    assert cmd[cmd.index("-b") + 1] == "-"


def test_rest_raises_when_cli_fails():
    with pytest.raises(sf_auth.SalesforceError):
        sf_auth.rest("dev", "/x", runner=FakeRunner("", returncode=1, stderr="No authorization found"))


def test_soql_filters_and_escaping():
    q = lsl.build_soql(review_only=True, name_filter="O'Brien", limit=50)
    assert "AI_Needs_Review__c = true" in q
    assert "LastName LIKE '%O\\'Brien%'" in q
    assert q.endswith("LIMIT 50")
    assert "AI_Scored_At__c != null" in lsl.build_soql()


def test_fetch_follows_pagination_and_strips_attributes():
    pages = [
        (200, {"records": [dict(LEADS[0])], "nextRecordsUrl": "/next"}),
        (200, {"records": [dict(LEADS[1])]}),
    ]
    seen = []

    def call(alias, path, *a):
        seen.append(path)
        return pages[len(seen) - 1]

    rows = lsl.fetch("dev", "SELECT Id FROM Lead", call=call)
    assert len(rows) == 2 and "attributes" not in rows[0]
    assert seen[1] == "/next"


def test_fetch_raises_on_error():
    with pytest.raises(sf_auth.SalesforceError):
        lsl.fetch("dev", "x", call=lambda *a: (400, [{"errorCode": "MALFORMED_QUERY"}]))


def test_summary_table_and_csv(tmp_path):
    rows = [dict(r) for r in LEADS]
    assert lsl.summarise(rows) == {"Hot": 1, "Warm": 0, "Cold": 0, "Needs review": 1}
    table = lsl.render_table(rows)
    assert "Brightpath Dental Group" in table and "92" in table
    assert "API error: HTTP 401" in table  # review rows show the reason, not a next step
    out = tmp_path / "leads.csv"
    lsl.write_csv(rows, out)
    data = list(csv.DictReader(open(out)))
    assert data[0]["AI_Rating__c"] == "Hot" and data[1]["AI_Needs_Review__c"] == "True"


def test_set_key_payload_and_update_fallback():
    p = set_anthropic_key.payload("k")
    assert p["externalCredential"] == "Anthropic" and p["principalName"] == "AnthropicKey"
    assert p["credentials"]["ApiKey"] == {"value": "k", "encrypted": True}
    calls = []

    def call(alias, path, method, body):
        calls.append(method)
        return (400, [{"message": "Credential already exists"}]) if method == "POST" else (200, None)

    assert set_anthropic_key.store("dev", "k", call=call) == 200
    assert calls == ["POST", "PUT"]
    with pytest.raises(SystemExit):
        set_anthropic_key.store("dev", "k", call=lambda *a: (403, [{"errorCode": "INSUFFICIENT_ACCESS"}]))


def test_set_key_needs_a_key(monkeypatch):
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    with pytest.raises(SystemExit):
        set_anthropic_key.read_key(None)


def test_report_flattening():
    report = {
        "reportMetadata": {"detailColumns": ["COMPANY", "Lead.AI_Score__c"]},
        "reportExtendedMetadata": {"detailColumnInfo": {
            "COMPANY": {"label": "Company / Account"}, "Lead.AI_Score__c": {"label": "AI Score"}}},
        "factMap": {"T!T": {"rows": [{"dataCells": [{"label": "Brightpath Dental Group"}, {"label": "92"}]}]}},
    }
    assert export_report.to_rows(report) == (["Company / Account", "AI Score"], [["Brightpath Dental Group", "92"]])


def test_report_lookup_errors_when_missing():
    with pytest.raises(sf_auth.SalesforceError):
        export_report.find_report_id("dev", call=lambda *a: (200, {"records": []}))


def test_metadata_lint_passes_on_repo():
    assert lint_metadata.check() == []


def test_metadata_lint_catches_a_planted_key(tmp_path):
    import shutil
    shutil.copytree(os.path.join(ROOT, "force-app"), tmp_path / "force-app")
    bad = tmp_path / "force-app" / "main" / "default" / "classes" / "ClaudeLeadScorer.cls"
    fake_key = "-".join(["sk", "ant", "api03", "A" * 20])  # built at run time so the repo itself stays clean
    bad.write_text(bad.read_text() + f"\n// req.setHeader('x-api-key', '{fake_key}');\n")
    errors = lint_metadata.check(tmp_path)
    assert any("possible secret" in e for e in errors)
    assert any("sets x-api-key" in e for e in errors)
