# netsim-tools

Build **greenfield** and **brownfield** NSO netsim labs on a *running* NSO, so you can test
service packages (create / dry-run / commit / re-deploy / un-deploy / check-sync) against
devices that look like what you'd actually see.

```
netsim-tools/
├── netsim-creator.sh          # the tool
├── netsim-inventory.xlsx      # planning workbook: netsims, NEDs, configs, groups, service tests
├── xlsx_to_csv.py             # export the "Netsims" sheet -> inventory CSV for the script
├── build_workbook.py          # regenerates netsim-inventory.xlsx
├── inventory/netsims.csv      # example inventory (7 devices, every scenario/format)
├── configs/
│   ├── greenfield/            # day-0 configs (always pushed through NSO)
│   ├── brownfield/            # seeds in CLI, NSO-model XML and NSO-model JSON
│   └── device-native/         # device NETCONF XML, Junos "set" format
└── tests/                     # offline tests with mocked ncs-netsim / ncs_cli / curl
```

## Requirements

* NSO installed and running; `source $NCS_DIR/ncsrc` (gives `ncs-netsim`, `ncs_cli`, `ncs_load`, `netconf-console`)
* The NED packages you create netsims from must also be **loaded in NSO** (`packages reload`), otherwise
  the `ned-id` written by `ncs-xml-init` won't resolve.
* `xmllint` (libxml2-utils) for XML configs, `jq` for JSON configs and RESTCONF mode, `curl` for RESTCONF.

## Lifecycle per device

```
create ─► start ─► [brownfield + target=device: seed config ON the netsim]
       ─► register (ncs-xml-init) ─► unlock + authgroup ─► device-groups
       ─► ssh fetch-host-keys ─► connect ─► sync-from
       ─► [greenfield day-0 or target=nso: load config in NSO ─► commit dry-run native ─► commit]
       ─► check-sync ─► compare-config ─► CSV report
```

| Scenario | Config? | What happens |
|---|---|---|
| greenfield | none | Device has only netsim default config; onboarded and synced. |
| greenfield | yes | Onboarded, then config is pushed **through NSO** as day-0 (target is ignored). |
| brownfield | `--target device` (default) | Config is written to the netsim **before NSO knows about it** (CLI via `ncs-netsim cli-c`, XML via NETCONF `edit-config`), then NSO discovers it with `sync-from`. This is the real brownfield path. |
| brownfield | `--target nso` | Onboarded first, then config loaded into NSO and committed (pushed). |

## Config formats

All config files are templates: `{{DEVICE}}`, `{{INDEX}}` (trailing number of the name), `{{PREFIX}}`, `{{NED}}`.
Format is detected from the extension, or forced with `--format`.

| Format | Ext | Accepted shapes | target device | target nso |
|---|---|---|---|---|
| `json` | .json | `{"tailf-ncs:devices":…}`, `{"tailf-ncs:config":…}` (RESTCONF GET), or bare device config | falls back to nso | ✅ |
| `xml` | .xml | NSO `<config xmlns=".../config/1.0">` (= `show running-config … \| display xml`), `<devices>`, `<config xmlns=".../ns/ncs">`, or device-native NETCONF `<config xmlns="urn:ietf:params:xml:ns:netconf:base:1.0">` | ✅ edit-config | ✅ |
| `cli` | .cli .cfg .txt | C-style lines (IOS/XR/NX). Applied under `devices device X config` in NSO | ✅ cli-c | ✅ (`--nso-api cli`) |
| `cli-j` | .set .junos | Junos `set …` | ✅ | ❌ |

The easiest way to get realistic seeds: build one device by hand, then
`./netsim-creator.sh export --devices pe0 --export-format xml` and replace the
device-specific values with placeholders.

## Quick start

```bash
source $NCS_DIR/ncsrc
cd netsim-tools

# 3 empty IOS devices, onboard + sync, put them in two device-groups
./netsim-creator.sh run --ned cisco-ios-cli-3.8 --count 3 --prefix ios --groups PE,ALL

# 2 brownfield XR devices seeded on the device, then discovered by NSO
./netsim-creator.sh run --ned cisco-iosxr-cli-3.5 --count 2 --prefix xr \
    --scenario brownfield --config configs/brownfield/iosxr-base.cli --groups CORE

# remote NSO over RESTCONF, NSO-model JSON, preview only (commit dry-run, no commit)
./netsim-creator.sh --nso-api restconf --nso-url http://nso-host:8080 --netsim-address 10.0.0.5 \
    run --ned cisco-ios-cli-3.8 --count 2 --prefix pe --scenario brownfield --target nso \
    --config configs/brownfield/ios-base.json --preview

# --count 0 is valid (handy when the count is a pipeline parameter)
./netsim-creator.sh run --ned cisco-ios-cli-3.8 --count 0 --prefix none
```

`--dry-run` prints every action without touching netsim or NSO. `--preview` does everything
except committing config in NSO (you get the native dry-run output in `netsim-work/dryrun/`).

## Inventory mode (driven by the Excel sheet)

1. Fill in the **Netsims** sheet of `netsim-inventory.xlsx` (one row per device).
2. Export it: `python3 xlsx_to_csv.py netsim-inventory.xlsx inventory/my-lab.csv`
   (or *File → Save As → CSV* on the Netsims sheet).
3. Run it: `./netsim-creator.sh inventory --file inventory/my-lab.csv`
4. Load the results back: `python3 xlsx_to_csv.py netsim-inventory.xlsx --status netsim-work/reports/status-latest.csv`
   (or paste the CSV into the **Status** sheet). Netsims columns J–N and the Summary update from it.

CSV columns (first 8 are read; config paths are relative to the CSV; groups separated by `;`):

```
device_name,ned_package,scenario,config_file,config_format,load_target,device_groups,authgroup,notes
```

## Day-2 commands

```bash
./netsim-creator.sh status --all                                   # liveness, ports, check-sync -> CSV
./netsim-creator.sh sync --prefix ios --action compare-config      # sync-from|sync-to|check-sync|compare-config
./netsim-creator.sh load --devices ios0 --config x.cli             # change device out-of-band (creates drift)
./netsim-creator.sh load --devices ios0 --config x.xml --target nso --preview
./netsim-creator.sh export --devices ios0 --export-format json     # reuse as a seed
./netsim-creator.sh onboard --devices ios0,ios1 --groups LAB       # re-onboard existing netsims
./netsim-creator.sh delete --all --nso --netsims                   # tear down
```

Loading on the device with `load --target device` is also a quick way to **simulate drift** for
testing `check-sync` / `compare-config` / service `re-deploy` behaviour.

## Global options

| Option | Default | Notes |
|---|---|---|
| `--netsim-dir` | `./netsim` | netsim network directory |
| `--work-dir` | `./netsim-work` | rendered configs, dry-runs, diffs, reports, logs, per-device state |
| `--nso-api` | `cli` | `cli` = `ncs_cli`/`ncs_load` on this host; `restconf` = curl (NSO can be remote) |
| `--nso-url / --nso-user / --nso-pass` | `http://localhost:8080` / admin / admin | RESTCONF |
| `--netsim-address` | `127.0.0.1` | address NSO uses to reach the netsims (set when NSO is on another host) |
| `--authgroup` | `default` | per-device override in the inventory |
| `--nso-rundir` | | where to look for NED packages (`$NSO_RUNDIR/packages`, `$NCS_DIR/packages/neds`, `./packages`) |

## Tests

```bash
bash tests/run-mock-tests.sh     # 32 offline checks, no NSO needed
```

The mocks cover the script's control flow and the payloads it generates. They do not replace a run
against a real NSO; NED-specific XML/JSON paths in `configs/` are examples to adjust to your NED versions.
