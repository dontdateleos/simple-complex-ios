#!/usr/bin/env python3
"""Works out the iCloud (CloudKit) schema from Shared/Models.swift and adds it to an exported one.

    schema.py missing <exported.ckdb>            lists what the app needs that the export doesn't have
    schema.py merge   <exported.ckdb> <out>      writes the export plus what's missing

It only ever adds: record types and fields already in the export are kept as they are.
"""
import re, sys, pathlib

MODELS = pathlib.Path(__file__).resolve().parent.parent / "Shared" / "Models.swift"
# How Core Data stores each Swift type in iCloud (Apple: "Reading CloudKit Records for Core Data").
KINDS = {"UUID": "STRING", "String": "STRING", "Int": "INT64", "Bool": "INT64", "Date": "TIMESTAMP", "Double": "DOUBLE"}


def wanted():
    """{record type: {field: type}} for every @Model class."""
    out = {}
    for name, body in re.findall(r"@Model\s+final class (\w+) \{\n(.*?)\n\}", MODELS.read_text(), re.S):
        fields = {"CD_entityName": "STRING", "CD_moveReceipt": "BYTES", "CD_moveReceipt_ckAsset": "ASSET"}
        # Stored properties only: indented once, and not opening a computed body.
        for prop, kind, rest in re.findall(r"^    var (\w+): (\w+)\??([^\n]*)$", body, re.M):
            if rest.rstrip().endswith("{") or "{ " in rest:
                continue
            if kind not in KINDS:
                sys.exit(f"{name}.{prop}: don't know how {kind} is stored in iCloud")
            fields[f"CD_{prop}"] = KINDS[kind]
            if kind == "String":
                fields[f"CD_{prop}_ckAsset"] = "ASSET"  # long text moves here
        out[f"CD_{name}"] = fields
    return out


def types(text):
    """{record type: (its fields, where its body ends)} in an exported schema."""
    out = {}
    for m in re.finditer(r'RECORD TYPE\s+"?(\w+)"?\s*\((.*?)\n\s*\);', text, re.S):
        fields = {f: k for f, k in re.findall(r'^\s*"?(\w+)"?\s+([A-Z][A-Z0-9<>]*)', m.group(2), re.M) if f != "GRANT"}
        out[m.group(1)] = (fields, m.start(2))
    return out


def index(kind):
    return {"STRING": " QUERYABLE SEARCHABLE SORTABLE", "INT64": " QUERYABLE SORTABLE", "TIMESTAMP": " QUERYABLE SORTABLE",
            "DOUBLE": " QUERYABLE SORTABLE"}.get(kind, "")


def missing(text):
    have = types(text)
    out = {}
    for t, fields in wanted().items():
        gone = {f: k for f, k in fields.items() if f not in have.get(t, ({}, 0))[0]}
        if gone:
            out[t] = gone
    return out


def merge(text):
    have, need = types(text), missing(text)
    # Fields for types already there go at the top of their body; work from the end so the positions hold.
    for t in sorted((t for t in need if t in have), key=lambda t: -have[t][1]):
        at = have[t][1]
        text = text[:at] + "".join(f"\n        {f} {k}{index(k)}," for f, k in sorted(need[t].items())) + text[at:]
    for t in (t for t in need if t not in have):
        rows = ['"___recordID" REFERENCE QUERYABLE'] + [f"{f} {k}{index(k)}" for f, k in sorted(need[t].items())]
        rows += ['GRANT WRITE TO "_creator"', 'GRANT CREATE TO "_icloud"', 'GRANT READ TO "_world"']
        text = text.rstrip() + f"\n\n    RECORD TYPE {t} (\n        " + ",\n        ".join(rows) + "\n    );\n"
    return text


if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] not in ("missing", "merge") or (sys.argv[1] == "merge" and len(sys.argv) < 4):
        sys.exit(__doc__)
    text = pathlib.Path(sys.argv[2]).read_text()
    if not re.search(r"DEFINE\s+SCHEMA", text):
        sys.exit("That doesn't look like an exported schema.")
    if sys.argv[1] == "missing":
        gone = missing(text)
        for t, fields in gone.items():
            print(f"{t}: {', '.join(sorted(fields))}")
        print("Nothing missing." if not gone else f"{sum(map(len, gone.values()))} fields missing.")
    else:
        pathlib.Path(sys.argv[3]).write_text(merge(text))
