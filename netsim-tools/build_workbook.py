#!/usr/bin/env python3
"""Generate netsim-inventory.xlsx - the planning workbook for netsim-creator.sh.

    python3 build_workbook.py [output.xlsx]

The "Netsims" sheet's first 9 columns are exactly the inventory CSV the script reads
(export with xlsx_to_csv.py).
"""
import csv
import os
import sys

from openpyxl import Workbook
from openpyxl.comments import Comment
from openpyxl.formatting.rule import CellIsRule, FormulaRule
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter
from openpyxl.worksheet.datavalidation import DataValidation
from openpyxl.worksheet.table import Table, TableStyleInfo

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "netsim-inventory.xlsx")

FONT = "Arial"
F_BODY = Font(name=FONT, size=10)
F_HEAD = Font(name=FONT, size=10, bold=True, color="FFFFFF")
F_TITLE = Font(name=FONT, size=14, bold=True, color="1F3864")
F_H2 = Font(name=FONT, size=11, bold=True, color="1F3864")
F_NOTE = Font(name=FONT, size=9, italic=True, color="595959")
F_CODE = Font(name="Consolas", size=9)
FILL_HEAD = PatternFill("solid", fgColor="1F3864")
FILL_INPUT = PatternFill("solid", fgColor="FFF9DB")    # cells you edit
FILL_AUTO = PatternFill("solid", fgColor="E8EEF7")     # filled by script / formulas
THIN = Side(style="thin", color="BFBFBF")
BORDER = Border(left=THIN, right=THIN, top=THIN, bottom=THIN)
WRAP = Alignment(wrap_text=True, vertical="top")

wb = Workbook()


def header(ws, row, cols, widths=None):
    for i, name in enumerate(cols, 1):
        c = ws.cell(row=row, column=i, value=name)
        c.font, c.fill, c.border = F_HEAD, FILL_HEAD, BORDER
        c.alignment = Alignment(wrap_text=True, vertical="center")
    if widths:
        for i, w in enumerate(widths, 1):
            ws.column_dimensions[get_column_letter(i)].width = w
    ws.freeze_panes = ws.cell(row=row + 1, column=1)


def body(ws, r1, r2, c1, c2, fill=None, font=F_BODY):
    for r in range(r1, r2 + 1):
        for c in range(c1, c2 + 1):
            cell = ws.cell(row=r, column=c)
            cell.font, cell.border = font, BORDER
            cell.alignment = Alignment(vertical="top", wrap_text=cell.alignment.wrap_text)
            if fill:
                cell.fill = fill


def add_table(ws, name, ref):
    t = Table(displayName=name, ref=ref)
    t.tableStyleInfo = TableStyleInfo(name="TableStyleLight1", showRowStripes=True)
    ws.add_table(t)


def dv_list(ws, values, rng, prompt=None):
    dv = DataValidation(type="list", formula1='"' + ",".join(values) + '"', allow_blank=True)
    if prompt:
        dv.promptTitle, dv.prompt, dv.showInputMessage = "Allowed", prompt, True
    ws.add_data_validation(dv)
    dv.add(rng)


MAXR = 500  # rows prepared with validation / formulas

# ---------------------------------------------------------------- Guide
ws = wb.active
ws.title = "Guide"
ws.column_dimensions["A"].width = 26
ws.column_dimensions["B"].width = 100
ws["A1"] = "NSO netsim lab inventory"
ws["A1"].font = F_TITLE
ws["A2"] = "Companion workbook for netsim-tools/netsim-creator.sh"
ws["A2"].font = F_NOTE
rows = [
    ("Legend", None),
    ("Yellow cells", "Inputs - edit these."),
    ("Blue cells", "Filled by formulas or pasted from the script's status report - don't type here."),
    ("Rows 2-8 of Netsims", "Example lab covering every scenario / format. Replace or delete them."),
    (None, None),
    ("Sheets", None),
    ("Netsims", "One row per netsim device. Columns A-I are the inventory CSV the script reads."),
    ("NEDs", "NED packages used to build netsims; must also be loaded in NSO."),
    ("Configs", "Config files / templates and where they're loaded (device or NSO)."),
    ("Device Groups", "NSO device-groups the devices join; used to target services."),
    ("Service Tests", "Service workflow test matrix run against the lab."),
    ("Lifecycle", "Onboarding steps per scenario with NSO CLI / RESTCONF equivalents."),
    ("Status", "Paste netsim-work/reports/status-latest.csv here after each run."),
    ("Summary", "Counts by scenario, NED, target, group and test result (formulas)."),
    (None, None),
    ("Workflow", None),
    ("1. Plan", "Fill NEDs, Configs, Device Groups, then Netsims (dropdowns enforce valid values)."),
    ("2. Export", "python3 xlsx_to_csv.py netsim-inventory.xlsx inventory/my-lab.csv"),
    ("3. Build lab", "./netsim-creator.sh inventory --file inventory/my-lab.csv   (add --dry-run first to see the plan)"),
    ("4. Record", "Paste netsim-work/reports/status-latest.csv into Status; Netsims columns J-N look it up."),
    ("5. Test services", "Run service workflows against device-groups; record results in Service Tests."),
    ("Bulk alternative", "./netsim-creator.sh run --ned cisco-ios-cli-3.8 --count 10 --prefix pe --scenario brownfield --config configs/brownfield/ios-base.cli --groups PE"),
    (None, None),
    ("Rules", None),
    ("scenario", "greenfield = device starts empty; any config is pushed THROUGH NSO after onboarding (load_target ignored).\n"
                 "brownfield = config exists before NSO onboards the device."),
    ("load_target", "device = write config straight to the netsim, then NSO sync-from (true brownfield).\n"
                    "nso = onboard first, then load config in NSO and commit. JSON + device falls back to nso."),
    ("config_format", "auto (by extension) | json | xml | cli | cli-j. cli-j (Junos set) works only with load_target=device."),
    ("config_file", "Path relative to the CSV file. Templates may use {{DEVICE}} {{INDEX}} {{PREFIX}} {{NED}}."),
    ("device_groups", "Separate several groups with ';' (no commas - it's a CSV)."),
    ("Commas", "Don't use commas inside any cell of Netsims columns A-I."),
]
r = 4
for a, b in rows:
    if a:
        ws.cell(row=r, column=1, value=a).font = F_H2 if b is None else Font(name=FONT, size=10, bold=True)
    if b:
        c = ws.cell(row=r, column=2, value=b)
        c.font, c.alignment = (F_CODE if b.startswith(("./", "python3")) else F_BODY), WRAP
    r += 1
ws["A5"].fill = FILL_INPUT
ws["A6"].fill = FILL_AUTO

# ---------------------------------------------------------------- Netsims
ws = wb.create_sheet("Netsims")
cols = ["device_name", "ned_package", "scenario", "config_file", "config_format", "load_target",
        "device_groups", "authgroup", "notes",
        "netconf_port", "cli_port", "check_sync", "lifecycle", "last_updated"]
header(ws, 1, cols, [14, 22, 13, 44, 13, 12, 16, 11, 34, 12, 10, 12, 12, 18])
with open(os.path.join(HERE, "inventory", "netsims.csv"), newline="") as f:
    example = [row for row in csv.reader(f)][1:]
for i, row in enumerate(example, 2):
    for j, v in enumerate(row[:9], 1):
        ws.cell(row=i, column=j, value=v or None)
last_ex = 1 + len(example)
body(ws, 2, MAXR, 1, 9, FILL_INPUT)
# J-N: lookups into the pasted Status sheet
lookup_cols = {10: 4, 11: 5, 12: 14, 13: 16, 14: 18}  # Status column index per field
for r in range(2, MAXR + 1):
    for c, sc in lookup_cols.items():
        sl = get_column_letter(sc)
        ws.cell(row=r, column=c,
                value=f'=IF($A{r}="","",IFERROR(INDEX(Status!${sl}:${sl},MATCH($A{r},Status!$A:$A,0))&"",""))')
body(ws, 2, MAXR, 10, 14, FILL_AUTO)
dv_list(ws, ["greenfield", "brownfield"], f"C2:C{MAXR}", "greenfield | brownfield")
dv_list(ws, ["auto", "json", "xml", "cli", "cli-j"], f"E2:E{MAXR}", "auto | json | xml | cli | cli-j")
dv_list(ws, ["device", "nso"], f"F2:F{MAXR}", "device | nso")
ned_dv = DataValidation(type="list", formula1=f"=NEDs!$A$2:$A${MAXR}", allow_blank=True)
ws.add_data_validation(ned_dv)
ned_dv.add(f"B2:B{MAXR}")
ws.conditional_formatting.add(f"L2:L{MAXR}", CellIsRule(operator="equal", formula=['"in-sync"'],
                              fill=PatternFill("solid", fgColor="C6EFCE")))
ws.conditional_formatting.add(f"L2:L{MAXR}", FormulaRule(formula=['AND(L2<>"",L2<>"in-sync")'],
                              fill=PatternFill("solid", fgColor="FFC7CE")))
ws.conditional_formatting.add(f"A2:A{MAXR}", FormulaRule(formula=['AND(A2<>"",COUNTIF($A$2:$A$500,A2)>1)'],
                              fill=PatternFill("solid", fgColor="FFC7CE")))
ws["A1"].comment = Comment("Unique NSO device name. Duplicates turn red.", "netsim-tools")
ws["D1"].comment = Comment("Path relative to the exported CSV. Empty = no config.", "netsim-tools")
ws["J1"].comment = Comment("J-N are looked up from the Status sheet after you paste a report.", "netsim-tools")
ws.auto_filter.ref = f"A1:N{MAXR}"

# ---------------------------------------------------------------- NEDs
ws = wb.create_sheet("NEDs")
header(ws, 1, ["ned_package", "ned_id", "ned_type", "vendor / OS", "netsim_cli", "loaded_in_nso",
               "devices_in_lab", "notes"], [24, 26, 11, 20, 11, 13, 14, 44])
neds = [
    ("cisco-ios-cli-3.8", "cisco-ios-cli-3.8", "cli", "Cisco IOS", "cli-c", "yes", "Example NED shipped in $NCS_DIR/packages/neds"),
    ("cisco-iosxr-cli-3.5", "cisco-iosxr-cli-3.5", "cli", "Cisco IOS XR", "cli-c", "yes", "Example NED"),
    ("cisco-nx-cli-3.0", "cisco-nx-cli-3.0", "cli", "Cisco NX-OS", "cli-c", "no", "Example NED"),
    ("juniper-junos-nc-3.0", "juniper-junos-nc-3.0", "netconf", "Juniper Junos", "cli (J)", "yes", "NETCONF NED; device-native XML works as-is"),
]
for i, n in enumerate(neds, 2):
    for j, v in enumerate(n[:6], 1):
        ws.cell(row=i, column=j, value=v)
    ws.cell(row=i, column=8, value=n[6])
for r in range(2, 101):
    ws.cell(row=r, column=7, value=f'=IF(A{r}="","",COUNTIF(Netsims!$B$2:$B${MAXR},A{r}))')
body(ws, 2, 100, 1, 8, FILL_INPUT)
body(ws, 2, 100, 7, 7, FILL_AUTO)
dv_list(ws, ["cli", "netconf", "generic", "snmp"], "C2:C100")
dv_list(ws, ["yes", "no"], "F2:F100")
ws.conditional_formatting.add("F2:F100", FormulaRule(formula=['AND(F2="no",G2>0)'],
                              fill=PatternFill("solid", fgColor="FFC7CE")))
ws["F1"].comment = Comment("Turns red if devices use a NED not loaded in NSO - onboarding would fail.", "netsim-tools")

# ---------------------------------------------------------------- Configs
ws = wb.create_sheet("Configs")
header(ws, 1, ["config_file", "config_format", "for_scenario", "load_target", "ned_package",
               "placeholders", "source", "description", "used_by_devices"],
       [44, 13, 13, 12, 22, 22, 22, 44, 15])
configs = [
    ("../configs/greenfield/ios-day0.cli", "cli", "greenfield", "nso", "cisco-ios-cli-3.8", "DEVICE INDEX", "hand-written", "Day-0: domain, NTP, Loopback0"),
    ("../configs/brownfield/ios-base.cli", "cli", "brownfield", "device", "cisco-ios-cli-3.8", "DEVICE INDEX", "hand-written", "Loopback0, Gi0/1, NTP"),
    ("../configs/brownfield/ios-base.xml", "xml", "brownfield", "device", "cisco-ios-cli-3.8", "DEVICE INDEX", "show running-config | display xml", "NSO-model XML; edit-config on device"),
    ("../configs/brownfield/ios-base.json", "json", "brownfield", "nso", "cisco-ios-cli-3.8", "DEVICE INDEX", "RESTCONF / display json", "NSO-model JSON via NSO"),
    ("../configs/brownfield/iosxr-base.cli", "cli", "brownfield", "device", "cisco-iosxr-cli-3.5", "DEVICE INDEX", "hand-written", "Loopback0 + core link"),
    ("../configs/device-native/junos-netconf.xml", "xml", "brownfield", "device", "juniper-junos-nc-3.0", "DEVICE INDEX", "device NETCONF", "host-name + lo0"),
    ("../configs/device-native/junos-base.set", "cli-j", "brownfield", "device", "juniper-junos-nc-3.0", "DEVICE INDEX", "hand-written", "Junos set commands"),
]
for i, c in enumerate(configs, 2):
    for j, v in enumerate(c, 1):
        ws.cell(row=i, column=j, value=v)
for r in range(2, 101):
    ws.cell(row=r, column=9, value=f'=IF(A{r}="","",COUNTIF(Netsims!$D$2:$D${MAXR},A{r}))')
body(ws, 2, 100, 1, 9, FILL_INPUT)
body(ws, 2, 100, 9, 9, FILL_AUTO)
dv_list(ws, ["auto", "json", "xml", "cli", "cli-j"], "B2:B100")
dv_list(ws, ["greenfield", "brownfield", "both"], "C2:C100")
dv_list(ws, ["device", "nso"], "D2:D100")
ws["A1"].comment = Comment("Use the exact same path string as Netsims!D so used_by_devices counts match.", "netsim-tools")

# ---------------------------------------------------------------- Device Groups
ws = wb.create_sheet("Device Groups")
header(ws, 1, ["device_group", "purpose", "services_targeting", "member_count", "notes"], [18, 40, 30, 14, 40])
groups = [("ALL", "Every lab device", "health-check, compliance"),
          ("PE", "Provider-edge routers", "l3vpn, qos"),
          ("CORE", "Core / P routers", "isis, mpls-te"),
          ("CE", "Customer-edge devices", "l3vpn (CE side)")]
for i, g in enumerate(groups, 2):
    for j, v in enumerate(g, 1):
        ws.cell(row=i, column=j, value=v)
for r in range(2, 101):
    ws.cell(row=r, column=4, value=(f'=IF(A{r}="","",SUMPRODUCT(--ISNUMBER(SEARCH(";"&A{r}&";",'
                                    f'";"&Netsims!$G$2:$G${MAXR}&";"))))'))
body(ws, 2, 100, 1, 5, FILL_INPUT)
body(ws, 2, 100, 4, 4, FILL_AUTO)
ws["D1"].comment = Comment("Exact-match count of devices listing this group in Netsims!G (';'-separated).", "netsim-tools")

# ---------------------------------------------------------------- Service Tests
ws = wb.create_sheet("Service Tests")
st_cols = ["test_id", "service", "service_package", "target (devices/group)", "scenario", "action",
           "payload_file", "expected", "dry_run_native", "commit", "check_sync_after",
           "re_deploy", "un_deploy", "result", "tested_on", "notes"]
header(ws, 1, st_cols, [9, 16, 18, 20, 12, 14, 30, 30, 14, 10, 15, 11, 11, 10, 12, 30])
tests = [
    ("ST-001", "l3vpn", "l3vpn-1.0", "PE", "greenfield", "create", "payloads/l3vpn-acme.xml",
     "VRF + BGP config pushed to all PE devices", "", "", "", "", "", "", None, "Example row"),
    ("ST-002", "l3vpn", "l3vpn-1.0", "pe2,pe3", "brownfield", "create", "payloads/l3vpn-acme.xml",
     "Merges with existing loopbacks; no unexpected deletes in dry-run", "", "", "", "", "", "", None, ""),
    ("ST-003", "l3vpn", "l3vpn-1.0", "pe2", "brownfield", "re-deploy after drift",
     "configs/brownfield/ios-base.cli (load --target device)", "Drift detected by check-sync; re-deploy restores intent",
     "", "", "", "", "", "", None, "Use 'load --target device' to create drift"),
]
for i, t in enumerate(tests, 2):
    for j, v in enumerate(t, 1):
        ws.cell(row=i, column=j, value=v)
body(ws, 2, MAXR, 1, len(st_cols), FILL_INPUT)
for r in range(2, MAXR + 1):
    ws.cell(row=r, column=15).number_format = "yyyy-mm-dd"
dv_list(ws, ["greenfield", "brownfield", "mixed"], f"E2:E{MAXR}")
dv_list(ws, ["create", "modify", "delete", "re-deploy", "re-deploy after drift", "un-deploy", "check-sync"], f"F2:F{MAXR}")
for col in "IJKLMN":
    dv_list(ws, ["pass", "fail", "n/a", "blocked"], f"{col}2:{col}{MAXR}")
ws.conditional_formatting.add(f"I2:N{MAXR}", CellIsRule(operator="equal", formula=['"pass"'],
                              fill=PatternFill("solid", fgColor="C6EFCE")))
ws.conditional_formatting.add(f"I2:N{MAXR}", CellIsRule(operator="equal", formula=['"fail"'],
                              fill=PatternFill("solid", fgColor="FFC7CE")))
ws.auto_filter.ref = f"A1:P{MAXR}"

# ---------------------------------------------------------------- Lifecycle
ws = wb.create_sheet("Lifecycle")
header(ws, 1, ["#", "step", "greenfield", "brownfield (target=device)", "brownfield (target=nso)",
               "NSO CLI (ncs_cli -C)", "RESTCONF", "script"], [4, 22, 11, 14, 14, 48, 56, 34])
steps = [
    ("create netsim", "Y", "Y", "Y", "ncs-netsim create-network <ned> <n> <prefix>  |  add-device <ned> <name>", "-", "create / run / inventory"),
    ("start netsim", "Y", "Y", "Y", "ncs-netsim start <dev>", "-", "automatic"),
    ("seed config on device", "-", "Y", "-", "ncs-netsim cli-c <dev>   or   netconf-console --rpc=edit-config.xml", "-", "load --target device"),
    ("register device", "Y", "Y", "Y", "ncs-netsim ncs-xml-init <dev> > d.xml ; ncs_load -l -m d.xml", "PATCH /restconf/data/tailf-ncs:devices (XML)", "onboard"),
    ("unlock + authgroup", "Y", "Y", "Y", "devices device <dev> state admin-state unlocked ; authgroup <ag>", "PATCH .../devices/device=<dev>", "onboard"),
    ("add to device-groups", "opt", "opt", "opt", "devices device-group <g> device-name <dev>", "PATCH .../tailf-ncs:devices {device-group}", "--groups"),
    ("fetch host keys", "Y", "Y", "Y", "devices device <dev> ssh fetch-host-keys", "POST .../device=<dev>/ssh/fetch-host-keys", "onboard"),
    ("connect", "Y", "Y", "Y", "devices device <dev> connect", "POST .../device=<dev>/connect", "onboard"),
    ("sync-from", "Y", "Y", "Y", "devices device <dev> sync-from", "POST .../device=<dev>/sync-from", "onboard / sync --action sync-from"),
    ("load config in NSO", "if config", "-", "Y", "load merge <file> | devices device <dev> config ...", "PATCH .../tailf-ncs:devices?dry-run=native", "load --target nso"),
    ("commit dry-run native", "if config", "-", "Y", "commit dry-run outformat native", "?dry-run=native", "always before commit"),
    ("commit", "if config", "-", "Y", "commit", "PATCH .../tailf-ncs:devices", "skipped with --preview"),
    ("check-sync", "Y", "Y", "Y", "devices device <dev> check-sync", "POST .../device=<dev>/check-sync", "sync --action check-sync"),
    ("compare-config", "Y", "Y", "Y", "devices device <dev> compare-config", "POST .../device=<dev>/compare-config", "sync --action compare-config"),
    ("report", "Y", "Y", "Y", "-", "-", "netsim-work/reports/status-latest.csv"),
]
for i, s in enumerate(steps, 2):
    ws.cell(row=i, column=1, value=i - 1)
    for j, v in enumerate(s, 2):
        c = ws.cell(row=i, column=j, value=v)
body(ws, 2, 1 + len(steps), 1, 8)
for r in range(2, 2 + len(steps)):
    for c in (6, 7):
        ws.cell(row=r, column=c).font = F_CODE
        ws.cell(row=r, column=c).alignment = WRAP

# ---------------------------------------------------------------- Status
ws = wb.create_sheet("Status")
status_cols = ["device_name", "ned_package", "scenario", "netconf_port", "cli_port", "config_file", "config_format",
               "load_target", "registered", "fetch_host_keys", "connect", "sync_from", "nso_config", "check_sync",
               "compare_config", "lifecycle", "last_error", "updated"]
header(ws, 1, status_cols, [14, 20, 12, 12, 9, 34, 12, 11, 11, 14, 9, 10, 11, 11, 14, 11, 40, 18])
body(ws, 2, MAXR, 1, len(status_cols), FILL_AUTO)
ws["A1"].comment = Comment("Paste netsim-work/reports/status-latest.csv here (replace all rows from A2). "
                           "Column order matches the script's report.", "netsim-tools")
ws.conditional_formatting.add(f"N2:N{MAXR}", CellIsRule(operator="equal", formula=['"in-sync"'],
                              fill=PatternFill("solid", fgColor="C6EFCE")))
ws.conditional_formatting.add(f"P2:P{MAXR}", CellIsRule(operator="equal", formula=['"failed"'],
                              fill=PatternFill("solid", fgColor="FFC7CE")))

# ---------------------------------------------------------------- Summary
ws = wb.create_sheet("Summary")
ws.column_dimensions["A"].width = 34
ws.column_dimensions["B"].width = 12
ws.column_dimensions["D"].width = 26
ws.column_dimensions["E"].width = 12
ws["A1"] = "Lab summary"
ws["A1"].font = F_TITLE
N = f"Netsims!$A$2:$A${MAXR}"
metrics = [
    ("Devices", None),
    ("Total netsims", f'=COUNTA({N})'),
    ("Greenfield", f'=COUNTIF(Netsims!$C$2:$C${MAXR},"greenfield")'),
    ("Brownfield", f'=COUNTIF(Netsims!$C$2:$C${MAXR},"brownfield")'),
    ("With a config file", f'=SUMPRODUCT(({N}<>"")*(Netsims!$D$2:$D${MAXR}<>""))'),
    ("Config loaded on device", f'=SUMPRODUCT(({N}<>"")*(Netsims!$D$2:$D${MAXR}<>"")*(Netsims!$C$2:$C${MAXR}="brownfield")*(Netsims!$F$2:$F${MAXR}="device"))'),
    ("Config loaded via NSO", f'=B7-B8'),
    ("Distinct NEDs used", f'=COUNTIF(NEDs!$G$2:$G$100,">0")'),
    (None, None),
    ("Last run (from Status)", None),
    ("Devices in report", f'=COUNTA(Status!$A$2:$A${MAXR})'),
    ("Lifecycle complete", f'=COUNTIF(Status!$P$2:$P${MAXR},"complete")'),
    ("Lifecycle failed", f'=COUNTIF(Status!$P$2:$P${MAXR},"failed")'),
    ("In sync", f'=COUNTIF(Status!$N$2:$N${MAXR},"in-sync")'),
    ("Success rate", f'=IF(B13=0,"-",B14/B13)'),
    (None, None),
    ("Service tests", None),
    ("Tests defined", f'=COUNTA(\'Service Tests\'!$A$2:$A${MAXR})'),
    ("Passed", f'=COUNTIF(\'Service Tests\'!$N$2:$N${MAXR},"pass")'),
    ("Failed", f'=COUNTIF(\'Service Tests\'!$N$2:$N${MAXR},"fail")'),
    ("Not run yet", f'=B20-COUNTA(\'Service Tests\'!$N$2:$N${MAXR})'),
]
r = 3
for label, formula in metrics:
    if label and formula is None:
        ws.cell(row=r, column=1, value=label).font = F_H2
    elif label:
        ws.cell(row=r, column=1, value=label).font = F_BODY
        c = ws.cell(row=r, column=2, value=formula)
        c.font, c.fill, c.border = F_BODY, FILL_AUTO, BORDER
    r += 1
ws["B17"].number_format = "0%"
# by NED / group
ws["D3"] = "Devices per NED"
ws["D3"].font = F_H2
for i in range(10):
    rr = 4 + i
    ws.cell(row=rr, column=4, value=f'=IF(NEDs!A{2 + i}="","",NEDs!A{2 + i})').font = F_BODY
    ws.cell(row=rr, column=5, value=f'=IF(D{rr}="","",NEDs!G{2 + i})').font = F_BODY
ws["D16"] = "Devices per group"
ws["D16"].font = F_H2
for i in range(8):
    rr = 17 + i
    ws.cell(row=rr, column=4, value=f'=IF(\'Device Groups\'!A{2 + i}="","",\'Device Groups\'!A{2 + i})').font = F_BODY
    ws.cell(row=rr, column=5, value=f'=IF(D{rr}="","",\'Device Groups\'!D{2 + i})').font = F_BODY

wb.move_sheet("Summary", offset=-(len(wb.sheetnames) - 2))
wb.save(OUT)
print(f"wrote {OUT}")
