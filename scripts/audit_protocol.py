#!/usr/bin/env python3
"""Audit the checked-in projection against the researched descriptor catalog.

Usage: python3 scripts/audit_protocol.py [/path/to/full-descriptors.json]
No network calls. Not part of ordinary app builds.
"""
import json
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
catalog = json.loads((pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "Protocol/upstream-fields.json").read_text())
mapping = json.loads((root / "Protocol/projection-map.json").read_text())
messages = {}


def register(prefix, message):
    name = prefix + "." + message["name"]
    messages[name] = message
    for child in message["nested"]:
        register(name, child)


if isinstance(catalog, dict):
    messages = catalog
else:
    for file in catalog:
        for message in file["messages"]:
            register(file["package"], message)

source = (root / "Protocol/remote_validation.proto").read_text()
checked = 0
errors = []
def check(condition, *detail):
    if not condition:
        errors.append(detail)

for match in re.finditer(r"message\s+(\w+)\s*\{", source):
    local = match[1]
    if local not in mapping:
        continue  # Outer JSPB comes from a different, separately documented bundle.
    original = messages[mapping[local]]
    fields = {field["name"]: field for field in original["fields"]}
    start = match.end()
    end, depth = start, 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    body = source[start:end - 1]
    for field in re.finditer(r"(?:(repeated|optional)\s+)?(map<[^>]+>|[\w.]+)\s+(\w+)\s*=\s*(\d+)\s*;", body):
        label, kind, name, number = field.groups()
        assert name in fields, (local, name, "missing upstream field")
        actual = fields[name]
        check(int(number) == actual["number"], local, name, "number mismatch", number, actual["number"])
        check((label == "repeated" or kind.startswith("map<")) == (actual["label"] == 3), local, name, "cardinality mismatch")
        scalars = {"float": 2, "double": 1, "string": 9, "bytes": 12, "bool": 8, "uint32": 13, "int64": 3, "int32": 5}
        if kind in scalars:
            check(actual["type"] == scalars[kind] or kind == "int32" and actual["type"] == 14, local, name, "wire type mismatch", kind, actual["type"])
        elif kind in mapping:
            check(actual["typeName"].lstrip(".") == mapping[kind], local, name, "message type mismatch", actual["typeName"], mapping[kind])
        elif kind.startswith("map<"):
            entry = messages[actual["typeName"].lstrip(".")]
            key_type, value_type = (item.strip() for item in kind[4:-1].split(","))
            for expected, entry_field in zip([key_type, value_type], sorted(entry["fields"], key=lambda f: f["number"])):
                if expected in scalars:
                    check(entry_field["type"] == scalars[expected], local, name, "map scalar mismatch")
                else:
                    check(entry_field["typeName"].lstrip(".") == mapping[expected], local, name, "map value mismatch")
        # Empty known interaction specs deliberately retain only field presence.
        elif kind != "Empty" and not kind.startswith("map<"):
            raise AssertionError((local, name, "unmapped message type", kind))
        checked += 1
if errors:
    for error in errors:
        print("MISMATCH:", *error)
    sys.exit(1)
print(f"PASS: {checked} projected fields across {len(mapping)} mapped inner messages; numbers, scalar/message types and cardinality match.")
