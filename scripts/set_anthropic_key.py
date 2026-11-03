"""Store the Anthropic API key in the org's External Credential principal.

Uses the Connect REST API (named-credentials/credential) through the
Salesforce CLI, so no Setup UI clicks are needed and the key never touches
source control, the command line or a temp file.

    export ANTHROPIC_API_KEY=...        # or --keychain-item NAME on macOS
    python scripts/set_anthropic_key.py --org my-dev-org
"""
import argparse
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(__file__))
from sf_auth import API_VERSION, rest  # noqa: E402

EXTERNAL_CREDENTIAL = "Anthropic"
PRINCIPAL = "AnthropicKey"
PATH = f"/services/data/{API_VERSION}/named-credentials/credential"


def read_key(keychain_item):
    if keychain_item:
        return subprocess.run(
            ["security", "find-generic-password", "-s", keychain_item, "-w"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
    key = os.environ.get("ANTHROPIC_API_KEY", "").strip()
    if not key:
        raise SystemExit("Set ANTHROPIC_API_KEY or pass --keychain-item")
    return key


def payload(key):
    return {
        "externalCredential": EXTERNAL_CREDENTIAL,
        "principalName": PRINCIPAL,
        "principalType": "NamedPrincipal",
        "authenticationProtocol": "Custom",
        "credentials": {"ApiKey": {"value": key, "encrypted": True}},
    }


def store(alias, key, call=rest):
    body = payload(key)
    status, resp = call(alias, PATH, "POST", body)
    if status >= 400 and "already" in str(resp).lower():
        status, resp = call(alias, PATH, "PUT", body)
    if status >= 400 or status == 0:
        raise SystemExit(f"Failed to store key: HTTP {status} {str(resp)[:300]}")
    return status


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--org", required=True, help="sf CLI org alias")
    ap.add_argument("--keychain-item", help="macOS Keychain item holding the key")
    args = ap.parse_args()
    status = store(args.org, read_key(args.keychain_item))
    print(f"Stored the Anthropic key in External Credential '{EXTERNAL_CREDENTIAL}', principal '{PRINCIPAL}' (HTTP {status}).")


if __name__ == "__main__":
    main()
