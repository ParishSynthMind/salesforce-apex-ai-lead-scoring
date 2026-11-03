"""Static checks on the Salesforce source, runnable without an org (used in CI).

1. Every metadata XML file is well formed.
2. Every Apex class and trigger has a matching -meta.xml.
3. Nothing that looks like a secret is committed (Anthropic keys, bearer tokens,
   Salesforce session IDs).
4. Apex never sets the x-api-key header itself and only calls Claude through
   the Named Credential.
5. Every Apex class that does callouts or DML has at least one test class
   mentioning it.
6. The Lead fields the code uses all exist in source and in the permission set.
"""
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "force-app" / "main" / "default"
SECRET_PATTERNS = [
    re.compile(r"sk-ant-[A-Za-z0-9_-]{10,}"),
    re.compile(r"00D[A-Za-z0-9]{12,15}![A-Za-z0-9._]{20,}"),
    re.compile(r"Bearer\s+[A-Za-z0-9._-]{30,}"),
]
REQUIRED_LEAD_FIELDS = [
    "AI_Score__c", "AI_Rating__c", "AI_Summary__c", "AI_Next_Step__c",
    "AI_Needs_Review__c", "AI_Review_Reason__c", "AI_Scored_At__c",
]


def check(root=ROOT):
    src = root / "force-app" / "main" / "default"
    errors = []

    for xml in src.rglob("*.xml"):
        try:
            ET.parse(xml)
        except ET.ParseError as e:
            errors.append(f"bad XML: {xml.relative_to(root)}: {e}")

    for code in list(src.rglob("*.cls")) + list(src.rglob("*.trigger")):
        if not code.with_name(code.name + "-meta.xml").exists():
            errors.append(f"missing meta.xml for {code.name}")

    skip = {".git", ".venv", "node_modules", ".sfdx", ".sf", "media", "__pycache__", ".pytest_cache"}
    for f in root.rglob("*"):
        if not f.is_file() or skip & set(f.relative_to(root).parts):
            continue
        if f.suffix in {".png", ".jpg", ".gif", ".pyc"}:
            continue
        text = f.read_text(encoding="utf-8", errors="ignore")
        for pat in SECRET_PATTERNS:
            if pat.search(text):
                errors.append(f"possible secret in {f.relative_to(root)}")

    classes = {p.stem: p.read_text() for p in src.rglob("*.cls")}
    tests = {n: t for n, t in classes.items() if "@IsTest" in t or "@isTest" in t}
    for name, text in classes.items():
        if name in tests:
            continue
        if re.search(r"setHeader\(\s*'x-api-key'", text, re.I):
            errors.append(f"{name} sets x-api-key in code; the External Credential must do it")
        if "api.anthropic.com" in text:
            errors.append(f"{name} calls api.anthropic.com directly; use callout:Anthropic")
        if not any(re.search(rf"\b{name}\b", t) for t in tests.values()):
            errors.append(f"no test class references {name}")

    fields_dir = src / "objects" / "Lead" / "fields"
    perm = (src / "permissionsets" / "AI_Lead_Scoring.permissionset-meta.xml").read_text()
    for f in REQUIRED_LEAD_FIELDS:
        if not (fields_dir / f"{f}.field-meta.xml").exists():
            errors.append(f"missing Lead field {f}")
        if f"Lead.{f}" not in perm:
            errors.append(f"permission set does not grant Lead.{f}")
    return errors


def main():
    errors = check()
    for e in errors:
        print("FAIL", e)
    print(f"metadata lint: {len(errors)} problem(s)")
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
