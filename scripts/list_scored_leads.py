"""List leads scored by Claude and export them to CSV.

    python scripts/list_scored_leads.py --org my-dev-org
    python scripts/list_scored_leads.py --org my-dev-org --review-only --csv review.csv

Talks to Salesforce through the `sf` CLI (see sf_auth.py), so it needs no
credentials of its own.
"""
import argparse
import csv
import os
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(__file__))
from sf_auth import API_VERSION, SalesforceError, rest  # noqa: E402

FIELDS = [
    "Id", "Name", "Company", "AI_Score__c", "AI_Rating__c", "AI_Needs_Review__c",
    "AI_Review_Reason__c", "AI_Next_Step__c", "AI_Summary__c", "AI_Scored_At__c",
]


def build_soql(review_only=False, name_filter=None, limit=200):
    where = ["AI_Scored_At__c != null"]
    if review_only:
        where.append("AI_Needs_Review__c = true")
    if name_filter:
        safe = name_filter.replace("\\", "\\\\").replace("'", "\\'")
        where.append(f"LastName LIKE '%{safe}%'")
    return (
        f"SELECT {', '.join(FIELDS)} FROM Lead WHERE {' AND '.join(where)} "
        f"ORDER BY AI_Needs_Review__c DESC, AI_Score__c DESC NULLS LAST LIMIT {int(limit)}"
    )


def fetch(alias, soql, call=rest):
    path = f"/services/data/{API_VERSION}/query?q={urllib.parse.quote(soql)}"
    records = []
    while path:
        status, data = call(alias, path)
        if status != 200 or not isinstance(data, dict):
            raise SalesforceError(f"Query failed: HTTP {status} {str(data)[:300]}")
        records.extend(data.get("records", []))
        path = data.get("nextRecordsUrl")
    for r in records:
        r.pop("attributes", None)
    return records


def summarise(records):
    counts = {"Hot": 0, "Warm": 0, "Cold": 0, "Needs review": 0}
    for r in records:
        if r.get("AI_Needs_Review__c"):
            counts["Needs review"] += 1
        if r.get("AI_Rating__c") in counts:
            counts[r["AI_Rating__c"]] += 1
    return counts


def render_table(records, width=60):
    head = f"{'Company':<28} {'Score':>5} {'Rating':<6} {'Review':<6}  Next step / reason"
    lines = [head, "-" * len(head)]
    for r in records:
        score = "" if r.get("AI_Score__c") is None else str(int(r["AI_Score__c"]))
        note = r.get("AI_Review_Reason__c") if r.get("AI_Needs_Review__c") else r.get("AI_Next_Step__c")
        note = (note or "")[:width]
        lines.append(
            f"{(r.get('Company') or '')[:28]:<28} {score:>5} {(r.get('AI_Rating__c') or '-'):<6} "
            f"{'YES' if r.get('AI_Needs_Review__c') else 'no':<6}  {note}"
        )
    return "\n".join(lines)


def write_csv(records, path):
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS, extrasaction="ignore")
        w.writeheader()
        for r in records:
            w.writerow(r)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--org", required=True, help="sf CLI org alias")
    ap.add_argument("--review-only", action="store_true", help="only leads flagged for review")
    ap.add_argument("--name", help="filter by last name (e.g. '(Demo)')")
    ap.add_argument("--csv", help="also write the rows to this CSV file")
    ap.add_argument("--limit", type=int, default=200)
    args = ap.parse_args(argv)

    records = fetch(args.org, build_soql(args.review_only, args.name, args.limit))
    print(render_table(records))
    c = summarise(records)
    print(f"\n{len(records)} scored leads: {c['Hot']} Hot, {c['Warm']} Warm, {c['Cold']} Cold, {c['Needs review']} need review")
    if args.csv:
        write_csv(records, args.csv)
        print(f"Wrote {args.csv}")


if __name__ == "__main__":
    main()
