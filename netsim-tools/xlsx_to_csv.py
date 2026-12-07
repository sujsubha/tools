#!/usr/bin/env python3
"""Bridge between netsim-inventory.xlsx and netsim-creator.sh.

Export the Netsims sheet to the inventory CSV the script reads:
    python3 xlsx_to_csv.py netsim-inventory.xlsx inventory/my-lab.csv

Import a status report produced by the script into the Status sheet (in place):
    python3 xlsx_to_csv.py netsim-inventory.xlsx --status netsim-work/reports/status-latest.csv

Needs openpyxl (pip install openpyxl).
"""
import csv
import sys

from openpyxl import load_workbook

COLS = ["device_name", "ned_package", "scenario", "config_file", "config_format",
        "load_target", "device_groups", "authgroup", "notes"]


def export(xlsx, out):
    ws = load_workbook(xlsx, data_only=True)["Netsims"]
    head = [str(c.value).strip() if c.value else "" for c in ws[1]][:len(COLS)]
    if head != COLS:
        sys.exit(f"Netsims header mismatch:\n  got  {head}\n  want {COLS}")
    rows, problems = [], []
    for r in ws.iter_rows(min_row=2, max_col=len(COLS), values_only=True):
        vals = ["" if v is None else str(v).strip() for v in r]
        if not vals[0]:
            continue
        if any("," in v for v in vals):
            problems.append(f"{vals[0]}: commas are not allowed (use ';' in device_groups)")
        if vals[2] and vals[2] not in ("greenfield", "brownfield"):
            problems.append(f"{vals[0]}: scenario '{vals[2]}' is not greenfield/brownfield")
        if not vals[1]:
            problems.append(f"{vals[0]}: ned_package is empty")
        rows.append(vals)
    names = [r[0] for r in rows]
    problems += [f"{n}: duplicate device_name" for n in sorted({n for n in names if names.count(n) > 1})]
    if problems:
        sys.exit("Fix these in the Netsims sheet:\n  " + "\n  ".join(problems))
    with open(out, "w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(COLS)
        w.writerows(rows)
    print(f"wrote {len(rows)} device(s) to {out}")


def import_status(xlsx, report):
    wb = load_workbook(xlsx)
    ws = wb["Status"]
    with open(report, newline="") as f:
        data = list(csv.reader(f))
    if not data:
        sys.exit("empty report")
    header = [c.value for c in ws[1]]
    idx = [data[0].index(h) if h in data[0] else None for h in header]
    for row in ws.iter_rows(min_row=2, max_row=ws.max_row):
        for c in row:
            c.value = None
    for i, rec in enumerate(data[1:], 2):
        for j, k in enumerate(idx, 1):
            if k is not None and k < len(rec):
                v = rec[k]
                ws.cell(row=i, column=j, value=int(v) if v.isdigit() else (v or None))
    wb.save(xlsx)
    print(f"imported {len(data) - 1} row(s) into Status of {xlsx}")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[2] == "--status":
        import_status(sys.argv[1], sys.argv[3])
    elif len(sys.argv) == 3:
        export(sys.argv[1], sys.argv[2])
    else:
        sys.exit(__doc__)
