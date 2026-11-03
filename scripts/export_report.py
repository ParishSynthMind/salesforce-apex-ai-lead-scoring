"""Run the "AI Scored Leads" Salesforce report and save it as CSV.

    python scripts/export_report.py --org my-dev-org --csv ai-scored-leads.csv

Uses the Reports and Dashboards REST API, so the export matches exactly
what a sales manager sees in the Salesforce report.
"""
import argparse
import csv
import os
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(__file__))
from sf_auth import API_VERSION, SalesforceError, rest  # noqa: E402

REPORT_NAME = "AI_Scored_Leads"


def find_report_id(alias, call=rest):
    soql = f"SELECT Id FROM Report WHERE DeveloperName = '{REPORT_NAME}' LIMIT 1"
    status, data = call(alias, f"/services/data/{API_VERSION}/query?q={urllib.parse.quote(soql)}")
    if status != 200 or not data or not data.get("records"):
        raise SalesforceError(f"Report {REPORT_NAME} not found. Deploy force-app first.")
    return data["records"][0]["Id"]


def run_report(alias, report_id, call=rest):
    status, data = call(alias, f"/services/data/{API_VERSION}/analytics/reports/{report_id}?includeDetails=true")
    if status != 200 or not isinstance(data, dict):
        raise SalesforceError(f"Report run failed: HTTP {status} {str(data)[:300]}")
    return data


def to_rows(report):
    """Flatten a tabular report result into (headers, rows) using display labels."""
    meta = report["reportMetadata"]
    columns = meta["detailColumns"]
    info = report["reportExtendedMetadata"]["detailColumnInfo"]
    headers = [info[c]["label"] for c in columns]
    rows = []
    for row in report["factMap"]["T!T"]["rows"]:
        rows.append([cell.get("label") for cell in row["dataCells"]])
    return headers, rows


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--org", required=True)
    ap.add_argument("--csv", default="ai-scored-leads.csv")
    args = ap.parse_args(argv)
    report_id = find_report_id(args.org)
    headers, rows = to_rows(run_report(args.org, report_id))
    with open(args.csv, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(headers)
        w.writerows(rows)
    print(f"Report {report_id}: {len(rows)} rows written to {args.csv}")


if __name__ == "__main__":
    main()
