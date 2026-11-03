"""Call the Salesforce REST API through the Salesforce CLI (`sf api request rest`).

The CLI signs every request with the org session it already holds, so this
code never sees, prints or stores an access token. Request bodies go in on
stdin, so a secret in a body never lands on the command line or on disk.
"""
import json
import os
import re
import subprocess

API_VERSION = "v62.0"
HEADER = re.compile(r"^[A-Za-z0-9-]+: ")


class SalesforceError(RuntimeError):
    pass


def sf_binary():
    return os.environ.get("SF_BIN", "sf")


def rest(alias, path, method="GET", body=None, runner=subprocess.run):
    """Make one REST call. Returns (status, parsed_json_or_text)."""
    cmd = [sf_binary(), "api", "request", "rest", path, "-o", alias, "-X", method, "--include"]
    if body is not None:
        cmd += ["-b", "-"]
    out = runner(
        cmd,
        input=None if body is None else json.dumps(body),
        capture_output=True, text=True, check=False,
    )
    if out.returncode != 0 and not out.stdout:
        raise SalesforceError((out.stderr or "sf command failed").strip()[:300])
    return parse_included(out.stdout)


def parse_included(raw):
    """Split `--include` output: a status line, `name: value` header lines,
    an optional blank line, then the body."""
    lines = raw.replace("\r\n", "\n").split("\n")
    parts = lines[0].split() if lines else []
    status = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 0
    i = 1
    while i < len(lines) and HEADER.match(lines[i]):
        i += 1
    body = "\n".join(lines[i:]).strip()
    try:
        return status, json.loads(body) if body else None
    except ValueError:
        return status, body
