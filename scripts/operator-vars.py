#!/usr/bin/env python3
"""The machine-managed variables of terraform/permanent, in operator.auto.tfvars.json (gitignored).

  operator-vars.py init               create the file (edge off, no operator CIDRs) if it does not exist
  operator-vars.py show               print the file
  operator-vars.py get KEY            print one value as JSON
  operator-vars.py set-edge true|false
  operator-vars.py add-cidr CIDR      add an operator CIDR; never removes one

amonsul up/down and allow-current-ip.sh change these values through this script only: no sed on
Terraform files. Terraform loads *.auto.tfvars.json by itself.
"""

from __future__ import annotations

import ipaddress
import json
import sys
from pathlib import Path

PERMANENT = Path(__file__).resolve().parent.parent / "terraform" / "permanent"
JSON_FILE = PERMANENT / "operator.auto.tfvars.json"
KEYS = ("edge_enabled", "public_ui_cidrs")


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: {message}")


def load() -> dict:
    if not JSON_FILE.exists():
        fail(f"{JSON_FILE} does not exist; run: scripts/operator-vars.py init")
    data = json.loads(JSON_FILE.read_text(encoding="utf-8"))
    unknown = set(data) - set(KEYS)
    if unknown:
        fail(f"unexpected keys in {JSON_FILE.name}: {sorted(unknown)}")
    return data


def save(data: dict) -> None:
    tmp = JSON_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    tmp.replace(JSON_FILE)


def init() -> None:
    if JSON_FILE.exists():
        return
    save({"edge_enabled": False, "public_ui_cidrs": []})
    print(f"Created {JSON_FILE.name} (edge off, no operator CIDRs).")


def main(argv: list[str]) -> None:
    if not argv:
        fail(__doc__.strip().splitlines()[2].strip())
    command, args = argv[0], argv[1:]
    if command == "init":
        init()
    elif command == "show":
        print(json.dumps(load(), indent=2, sort_keys=True))
    elif command == "get" and len(args) == 1 and args[0] in KEYS:
        print(json.dumps(load()[args[0]]))
    elif command == "set-edge" and args in (["true"], ["false"]):
        data = load()
        data["edge_enabled"] = args[0] == "true"
        save(data)
        print(f"edge_enabled = {args[0]}")
    elif command == "add-cidr" and len(args) == 1:
        cidr = str(ipaddress.ip_network(args[0]))
        data = load()
        if cidr in data["public_ui_cidrs"]:
            print(f"{cidr} is already allowed. Nothing to do.")
            return
        data["public_ui_cidrs"].append(cidr)
        save(data)
        print(f"Added {cidr}; public_ui_cidrs = {data['public_ui_cidrs']}")
    else:
        fail(f"unknown command: {' '.join(argv)}")


if __name__ == "__main__":
    main(sys.argv[1:])
