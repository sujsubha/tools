#!/usr/bin/env bash
# =============================================================================
# netsim-creator.sh - build greenfield / brownfield NSO netsim labs
#
# Creates 0..N ConfD netsim devices from NED packages, optionally seeds them
# with configuration (JSON, XML/NETCONF, or CLI), and walks every device
# through the NSO onboarding lifecycle against a *running* NSO:
#
#   create -> start -> [brownfield: load config on device]
#          -> register -> unlock -> device-groups -> fetch-host-keys
#          -> connect -> sync-from -> [load config via NSO + commit]
#          -> check-sync / compare-config -> report
#
# NSO can be driven locally (ncs_cli / ncs_load) or remotely (RESTCONF).
# Run "netsim-creator.sh help" for usage.
# =============================================================================
set -Eeuo pipefail

VERSION="1.0.0"
SCRIPT_NAME="$(basename "$0")"

# ----------------------------------------------------------------------------
# Defaults (override with flags or environment variables)
# ----------------------------------------------------------------------------
NETSIM_DIR="${NETSIM_DIR:-./netsim}"
WORK_DIR="${WORK_DIR:-./netsim-work}"
NSO_API="${NSO_API:-cli}"                       # cli | restconf
NSO_URL="${NSO_URL:-http://localhost:8080}"
NSO_USER="${NSO_USER:-admin}"
NSO_PASS="${NSO_PASS:-admin}"
NSO_RUNDIR="${NSO_RUNDIR:-}"
NETSIM_ADDRESS="${NETSIM_ADDRESS:-127.0.0.1}"   # address NSO uses to reach netsims
NETSIM_USER="${NETSIM_USER:-admin}"
NETSIM_PASS="${NETSIM_PASS:-admin}"
AUTHGROUP="${AUTHGROUP:-default}"
INSECURE=false
DRY_RUN=false
PREVIEW=false          # NSO commit dry-run only, never commit
VERBOSE=false
ASSUME_YES=false

# command options
CMD=""
NED_PKG=""
COUNT=""
PREFIX=""
SCENARIO="greenfield"  # greenfield | brownfield
CONFIG_FILE=""
CONFIG_FORMAT="auto"   # auto | json | xml | cli | cli-j
LOAD_TARGET="device"   # device | nso   (brownfield only)
DEVICE_GROUPS=""       # comma or ';' separated
DEVICES=""             # comma separated
SELECT_ALL=false
SYNC_ACTION="check-sync"
EXPORT_FORMAT="xml"
INVENTORY_FILE=""
SKIP_CREATE=false
NO_ONBOARD=false
DELETE_NSO=false
DELETE_NETSIMS=false

# runtime
RC_CODE=""
RC_BODY=""
FAILED_DEVICES=()
OK_DEVICES=()
EXIT_CODE=0

# ----------------------------------------------------------------------------
# Logging helpers
# ----------------------------------------------------------------------------
if [[ -t 2 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_BLU=$'\e[34m'; C_DIM=$'\e[2m'; C_RST=$'\e[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_DIM=""; C_RST=""
fi
ts()    { date '+%Y-%m-%d %H:%M:%S'; }
stamp() { date '+%Y%m%d-%H%M%S'; }
log()   { printf '%s %s\n' "${C_DIM}$(ts)${C_RST}" "$*" >&2; }
info()  { log "${C_BLU}INFO${C_RST}  $*"; }
ok()    { log "${C_GRN}OK${C_RST}    $*"; }
warn()  { log "${C_YEL}WARN${C_RST}  $*"; }
err()   { log "${C_RED}ERROR${C_RST} $*"; }
die()   { err "$*"; exit 1; }
debug() { $VERBOSE && log "${C_DIM}DEBUG $*${C_RST}" || true; }
dry()   { $DRY_RUN; }
trim()  { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"; printf '%s' "$s"; }

trap 'err "failed at line $LINENO: $BASH_COMMAND"' ERR

# Run a command, or just print it in --dry-run mode.
run() {
  if dry; then log "${C_YEL}+${C_RST} $*"; return 0; fi
  debug "exec: $*"
  "$@"
}

need_cmd() {
  dry && return 0
  command -v "$1" >/dev/null 2>&1 || die "required command '$1' not found in PATH${2:+ ($2)}"
}

# ----------------------------------------------------------------------------
# Usage
# ----------------------------------------------------------------------------
usage() {
  cat <<EOF
$SCRIPT_NAME v$VERSION - create NSO netsim labs (greenfield / brownfield) and onboard them

USAGE
  $SCRIPT_NAME [global options] <command> [command options]

COMMANDS
  run         End-to-end: create N netsims -> (seed config) -> onboard -> sync -> verify
  inventory   End-to-end for every row of an inventory CSV (exported from the Excel sheet)
  create      Create and start N netsims (N may be 0)
  onboard     Register in NSO, unlock, add to groups, fetch-host-keys, connect, sync-from
  load        Load a config file into device(s): on the netsim (--target device) or via NSO
  sync        Run sync-from | sync-to | check-sync | compare-config
  status      Netsim liveness + ports + NSO sync status; writes a CSV report
  export      Export device config from NSO (xml|json|cli) to reuse as a brownfield seed
  delete      Remove devices from NSO (--nso) and/or delete the netsim network (--netsims)
  list        List netsim devices in --netsim-dir
  help        Show this help

GLOBAL OPTIONS
  --netsim-dir DIR       Netsim network directory              (default: $NETSIM_DIR)
  --work-dir DIR         Rendered configs, reports, logs       (default: $WORK_DIR)
  --nso-api cli|restconf How to talk to NSO                    (default: $NSO_API)
                           cli      = ncs_cli/ncs_load on this host
                           restconf = curl to --nso-url (NSO may be remote)
  --nso-url URL          RESTCONF base URL                     (default: $NSO_URL)
  --nso-user USER        NSO user                              (default: $NSO_USER)
  --nso-pass PASS        NSO password (restconf)               (env NSO_PASS)
  --nso-rundir DIR       NSO running dir (used to find NED packages)
  --netsim-address IP    Address NSO uses to reach the netsims (default: $NETSIM_ADDRESS)
  --netsim-user/--netsim-pass   Netsim device credentials      (default: admin/admin)
  --authgroup NAME       NSO authgroup for the devices         (default: $AUTHGROUP)
  --insecure             curl -k for HTTPS RESTCONF
  --dry-run              Print every action, change nothing
  --preview              Run NSO 'commit dry-run outformat native' only; never commit config
  -y, --yes              Do not ask for confirmation (delete)
  -v, --verbose          Debug logging

COMMAND OPTIONS
  --ned PKG              NED package name or path (must contain netsim/)
  --count N              Number of netsims to create (0..n)
  --prefix P             Device name prefix -> P0, P1, ... (also selects devices)
  --scenario S           greenfield | brownfield               (default: greenfield)
  --config FILE          Config file / template ({{DEVICE}} {{INDEX}} {{PREFIX}} {{NED}})
  --format F             auto | json | xml | cli | cli-j       (default: auto by extension)
  --target T             device | nso  (where brownfield config is loaded, default: device)
  --groups G1,G2         NSO device-groups to add devices to
  --devices d1,d2        Explicit device selection
  --all                  Select all netsim devices in --netsim-dir
  --action A             sync: sync-from | sync-to | check-sync | compare-config
  --export-format F      export: xml | json | cli              (default: xml)
  --file CSV             inventory: inventory CSV
  --skip-create          inventory/run: netsims already exist, only onboard/load
  --no-onboard           inventory/run: only create (and seed brownfield config)
  --nso / --netsims      delete: what to delete

SCENARIOS
  greenfield  Devices start with only the netsim default config. They are onboarded and
              synced. If --config is given it is pushed as day-0 config THROUGH NSO.
  brownfield  Config already exists on the device before NSO knows about it.
              --target device (default): config is written to the netsim directly
                (CLI via ncs-netsim cli-c, XML via NETCONF edit-config), then NSO onboards
                and does sync-from - the real brownfield discovery path.
              --target nso: config is loaded into NSO and committed (pushed) after onboarding.
              JSON has no device-native loader, so JSON + target device falls back to nso.

CONFIG FORMATS (auto-detected by extension: .json .xml .cli/.cfg/.txt .junos/.set)
  json   NSO model JSON - full {"tailf-ncs:devices":...}, {"tailf-ncs:config":...}
         (RESTCONF GET of device config) or bare device config.
  xml    NSO model XML - <config xmlns="http://tail-f.com/ns/config/1.0">..., <devices>...,
         <config xmlns="http://tail-f.com/ns/ncs"> or device-native NETCONF
         <config xmlns="urn:ietf:params:xml:ns:netconf:base:1.0">...
  cli    C-style CLI (IOS/XR/NX style). Lines are applied under 'devices device X config'
         in NSO, or directly in the netsim CLI for target device.
  cli-j  J-style (Junos 'set ...') - device target only.

EXAMPLES
  # 3 greenfield IOS devices, onboard + sync
  $SCRIPT_NAME run --ned cisco-ios-cli-3.8 --count 3 --prefix ios

  # 2 brownfield XR devices seeded on the device from a CLI template, then discovered by NSO
  $SCRIPT_NAME run --ned cisco-iosxr-cli-3.5 --count 2 --prefix xr \\
      --scenario brownfield --config configs/brownfield/iosxr-base.cli --groups CORE

  # Brownfield via NSO model JSON over RESTCONF to a remote NSO, preview only
  $SCRIPT_NAME --nso-api restconf --nso-url http://nso:8080 --netsim-address 10.0.0.5 \\
      run --ned cisco-ios-cli-3.8 --count 2 --prefix pe --scenario brownfield \\
      --target nso --config configs/brownfield/ios-base.json --preview

  # Whole lab from the inventory CSV exported from netsim-inventory.xlsx
  $SCRIPT_NAME inventory --file inventory/netsims.csv

  # Status report and config export for reuse as a brownfield seed
  $SCRIPT_NAME status --all
  $SCRIPT_NAME export --devices ios0 --export-format json
EOF
}

# ----------------------------------------------------------------------------
# Argument parsing (global and command options may appear in any order)
# ----------------------------------------------------------------------------
parse_args() {
  [[ $# -eq 0 ]] && { usage; exit 0; }
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --netsim-dir)     NETSIM_DIR="$2"; shift 2 ;;
      --work-dir)       WORK_DIR="$2"; shift 2 ;;
      --nso-api)        NSO_API="$2"; shift 2 ;;
      --nso-url)        NSO_URL="${2%/}"; shift 2 ;;
      --nso-user)       NSO_USER="$2"; shift 2 ;;
      --nso-pass)       NSO_PASS="$2"; shift 2 ;;
      --nso-rundir)     NSO_RUNDIR="$2"; shift 2 ;;
      --netsim-address) NETSIM_ADDRESS="$2"; shift 2 ;;
      --netsim-user)    NETSIM_USER="$2"; shift 2 ;;
      --netsim-pass)    NETSIM_PASS="$2"; shift 2 ;;
      --authgroup)      AUTHGROUP="$2"; shift 2 ;;
      --insecure)       INSECURE=true; shift ;;
      --dry-run)        DRY_RUN=true; shift ;;
      --preview)        PREVIEW=true; shift ;;
      -y|--yes)         ASSUME_YES=true; shift ;;
      -v|--verbose)     VERBOSE=true; shift ;;
      --ned)            NED_PKG="$2"; shift 2 ;;
      --count)          COUNT="$2"; shift 2 ;;
      --prefix)         PREFIX="$2"; shift 2 ;;
      --scenario)       SCENARIO="$2"; shift 2 ;;
      --config)         CONFIG_FILE="$2"; shift 2 ;;
      --format)         CONFIG_FORMAT="$2"; shift 2 ;;
      --target)         LOAD_TARGET="$2"; shift 2 ;;
      --groups)         DEVICE_GROUPS="$2"; shift 2 ;;
      --devices)        DEVICES="$2"; shift 2 ;;
      --all)            SELECT_ALL=true; shift ;;
      --action)         SYNC_ACTION="$2"; shift 2 ;;
      --export-format)  EXPORT_FORMAT="$2"; shift 2 ;;
      --file)           INVENTORY_FILE="$2"; shift 2 ;;
      --skip-create)    SKIP_CREATE=true; shift ;;
      --no-onboard)     NO_ONBOARD=true; shift ;;
      --nso)            DELETE_NSO=true; shift ;;
      --netsims)        DELETE_NETSIMS=true; shift ;;
      -h|--help|help)   usage; exit 0 ;;
      --version)        echo "$VERSION"; exit 0 ;;
      -*)               die "unknown option: $1 (see '$SCRIPT_NAME help')" ;;
      *)
        if [[ -z "$CMD" ]]; then CMD="$1"; shift
        else die "unexpected argument: $1"; fi ;;
    esac
  done
  [[ -n "$CMD" ]] || die "no command given (see '$SCRIPT_NAME help')"

  case "$NSO_API" in cli|restconf) ;; *) die "--nso-api must be cli or restconf" ;; esac
  case "$SCENARIO" in greenfield|brownfield) ;; *) die "--scenario must be greenfield or brownfield" ;; esac
  case "$LOAD_TARGET" in device|nso) ;; *) die "--target must be device or nso" ;; esac
  case "$CONFIG_FORMAT" in auto|json|xml|cli|cli-j) ;; *) die "--format must be auto|json|xml|cli|cli-j" ;; esac
  if [[ -n "$COUNT" && ! "$COUNT" =~ ^[0-9]+$ ]]; then die "--count must be a non-negative integer"; fi
}

# ----------------------------------------------------------------------------
# Work dir / state
# ----------------------------------------------------------------------------
init_workdir() {
  mkdir -p "$WORK_DIR"/{rendered,register,dryrun,reports,exports,state,logs,diffs}
  LOG_FILE="$WORK_DIR/logs/${CMD}-$(stamp).log"
  # mirror stderr (all logging) into the log file
  exec 2> >(tee -a "$LOG_FILE" >&2)
  debug "log file: $LOG_FILE"
}

state_set() {  # dev key value
  local f="$WORK_DIR/state/$1.env" k="$2" v="$3"
  touch "$f"
  grep -v "^${k}=" "$f" > "$f.tmp" || true
  printf '%s=%s\n' "$k" "$v" >> "$f.tmp"
  mv "$f.tmp" "$f"
}
state_get() {  # dev key
  local f="$WORK_DIR/state/$1.env"
  [[ -f "$f" ]] && sed -n "s/^$2=//p" "$f" | tail -1 || true
}
mark_step() {  # dev step result
  state_set "$1" "$2" "$3"
  state_set "$1" last_step "$2"
  state_set "$1" updated "$(ts)"
}

# ----------------------------------------------------------------------------
# Netsim helpers
# ----------------------------------------------------------------------------
netsim() { ncs-netsim --dir "$NETSIM_DIR" "$@"; }

resolve_ned_pkg() {
  local p="$1" d
  if [[ -d "$p/netsim" ]]; then (cd "$p" && pwd); return 0; fi
  for d in "${NSO_RUNDIR:+$NSO_RUNDIR/packages}" "${NCS_DIR:+$NCS_DIR/packages/neds}" \
           "${NCS_DIR:+$NCS_DIR/packages}" "./packages"; do
    [[ -n "$d" && -d "$d/$p/netsim" ]] && { (cd "$d/$p" && pwd); return 0; }
  done
  if dry; then echo "$p"; return 0; fi
  die "NED package '$p' not found (or has no netsim/ dir). Pass a path or set --nso-rundir / NCS_DIR."
}

netsim_list_raw() { [[ -d "$NETSIM_DIR" ]] || return 0; netsim list 2>/dev/null || true; }
netsim_names()    { netsim_list_raw | sed -n 's/^name=\([^ ]*\).*/\1/p'; }
netsim_exists()   { grep -qx -- "$1" <<< "$(netsim_names)"; }
netsim_port() {   # dev kind(netconf|cli|snmp|ipc)
  local raw; raw="$(netsim_list_raw)"
  { grep -- "^name=$1 " <<< "$raw" || true; } | sed -n "s/.* $2=\([0-9]*\).*/\1/p" | sed -n 1p
}

netsim_start_dev() {
  local dev="$1"
  if dry; then run ncs-netsim --dir "$NETSIM_DIR" start "$dev"; return 0; fi
  if grep -q OK <<< "$(netsim is-alive "$dev" 2>/dev/null || true)"; then
    debug "$dev already running"; return 0
  fi
  netsim start "$dev" >/dev/null
}

# Create N devices PREFIX0..PREFIX(N-1) from one NED. Prints created names on stdout.
create_bulk() {
  local pkg="$1" count="$2" prefix="$3" pkgpath i
  if [[ "$count" -eq 0 ]]; then
    info "count=0 for prefix '$prefix': nothing to create"
    return 0
  fi
  need_cmd ncs-netsim "source \$NCS_DIR/ncsrc"
  pkgpath="$(resolve_ned_pkg "$pkg")"
  if grep -Eq "^${prefix}[0-9]+$" <<< "$(netsim_names)"; then
    die "netsims with prefix '$prefix' already exist in $NETSIM_DIR - pick another prefix or use --skip-create"
  fi
  if [[ -d "$NETSIM_DIR" ]] && ! dry; then
    info "adding $count x $pkg as ${prefix}0..${prefix}$((count-1)) to $NETSIM_DIR"
    run ncs-netsim --dir "$NETSIM_DIR" add-to-network "$pkgpath" "$count" "$prefix" >&2
  else
    info "creating network $NETSIM_DIR with $count x $pkg as ${prefix}0..${prefix}$((count-1))"
    run ncs-netsim --dir "$NETSIM_DIR" create-network "$pkgpath" "$count" "$prefix" >&2
  fi
  for ((i = 0; i < count; i++)); do
    netsim_start_dev "${prefix}${i}" >&2
    mark_step "${prefix}${i}" created ok
    state_set "${prefix}${i}" ned "$pkg"
    echo "${prefix}${i}"
  done
}

# Create a single named device (inventory mode).
create_one() {
  local pkg="$1" name="$2" pkgpath
  need_cmd ncs-netsim "source \$NCS_DIR/ncsrc"
  if netsim_exists "$name"; then
    info "$name already exists - skipping create"
  else
    pkgpath="$(resolve_ned_pkg "$pkg")"
    if [[ -d "$NETSIM_DIR" ]] && ! dry; then
      run ncs-netsim --dir "$NETSIM_DIR" add-device "$pkgpath" "$name" >&2
    else
      run ncs-netsim --dir "$NETSIM_DIR" create-device "$pkgpath" "$name" >&2
    fi
    mark_step "$name" created ok
  fi
  state_set "$name" ned "$pkg"
  netsim_start_dev "$name"
}

# ----------------------------------------------------------------------------
# Config rendering / format detection / normalisation
# ----------------------------------------------------------------------------
detect_format() {
  local f="$1"
  case "${f,,}" in
    *.json) echo json ;;
    *.xml)  echo xml ;;
    *.junos|*.set) echo cli-j ;;
    *.cli|*.cfg|*.conf|*.txt|*.ios) echo cli ;;
    *)
      local h; h="$(head -c 200 "$f")"
      if grep -q '^[[:space:]]*[{[]' <<< "$h"; then echo json
      elif grep -q '^[[:space:]]*<' <<< "$h"; then echo xml
      else echo cli; fi ;;
  esac
}

# Substitute template placeholders. Prints the rendered file path.
render_config() {
  local src="$1" dev="$2" index prefix ned out
  [[ -f "$src" ]] || die "config file not found: $src"
  index="$(sed -n 's/.*[^0-9]\([0-9][0-9]*\)$/\1/p' <<< "$dev")"; index="${index:-0}"
  prefix="${dev%"$index"}"
  ned="$(state_get "$dev" ned)"
  out="$WORK_DIR/rendered/${dev}.$(basename "$src")"
  sed -e "s|{{DEVICE}}|$dev|g" -e "s|{{INDEX}}|$index|g" \
      -e "s|{{PREFIX}}|$prefix|g" -e "s|{{NED}}|$ned|g" "$src" > "$out"
  echo "$out"
}

XMLNS_CFG="http://tail-f.com/ns/config/1.0"
XMLNS_NCS="http://tail-f.com/ns/ncs"
XMLNS_NC="urn:ietf:params:xml:ns:netconf:base:1.0"

xml_root() { xmllint --xpath "concat(local-name(/*),'|',namespace-uri(/*))" "$1" 2>/dev/null; }
xml_children() { xmllint --xpath '/*/node()' "$1" 2>/dev/null || true; }

# Normalise any supported XML/JSON shape into the full NSO-root form for one device:
#   XML : <config xmlns=config/1.0><devices><device><name>DEV</name><config>..</config></device></devices></config>
#   JSON: {"tailf-ncs:devices":{"device":[{"name":"DEV","config":{..}}]}}
# Prints path of the normalised file.
normalize_config() {
  local file="$1" fmt="$2" dev="$3" out root
  case "$fmt" in
    xml)
      need_cmd xmllint "libxml2-utils"
      out="${file%.xml}.nso.xml"
      xmllint --noout "$file" || die "invalid XML: $file"
      root="$(xml_root "$file")"
      debug "xml root of $file: $root"
      case "$root" in
        "config|$XMLNS_CFG") cp "$file" "$out" ;;
        "devices|$XMLNS_NCS")
          { echo "<config xmlns=\"$XMLNS_CFG\">"; cat "$file"; echo "</config>"; } > "$out" ;;
        "config|$XMLNS_NCS"|"config|$XMLNS_NC"|"data|"*)
          { echo "<config xmlns=\"$XMLNS_CFG\"><devices xmlns=\"$XMLNS_NCS\"><device><name>$dev</name><config>"
            xml_children "$file"
            echo "</config></device></devices></config>"; } > "$out" ;;
        *)  # a bare device-config subtree, e.g. <interface xmlns="urn:ios">...
          { echo "<config xmlns=\"$XMLNS_CFG\"><devices xmlns=\"$XMLNS_NCS\"><device><name>$dev</name><config>"
            sed '1{/^<?xml/d}' "$file"
            echo "</config></device></devices></config>"; } > "$out" ;;
      esac
      xmllint --noout "$out" || die "normalised XML is invalid: $out" ;;
    json)
      need_cmd jq
      out="${file%.json}.nso.json"
      jq --arg dev "$dev" '
        if has("tailf-ncs:devices") then .
        elif has("ietf-restconf:data") and (.["ietf-restconf:data"] | has("tailf-ncs:devices"))
             then .["ietf-restconf:data"]
        elif has("tailf-ncs:config") then {"tailf-ncs:devices":{"device":[{"name":$dev,"config":.["tailf-ncs:config"]}]}}
        elif has("tailf-ncs:device") then {"tailf-ncs:devices":{"device":.["tailf-ncs:device"]}}
        else {"tailf-ncs:devices":{"device":[{"name":$dev,"config":.}]}} end' "$file" > "$out" \
        || die "invalid JSON: $file" ;;
    *) die "normalize_config: unsupported format $fmt" ;;
  esac
  echo "$out"
}

# ----------------------------------------------------------------------------
# NSO access layer
# ----------------------------------------------------------------------------
nso_cli() {  # commands on stdin -> ncs_cli -C ; prints output
  local input; input="$(cat)"
  if dry; then sed 's/^/    [ncs_cli] /' <<< "$input" >&2; echo "result dry-run"; return 0; fi
  debug "ncs_cli <<< $(tr '\n' ';' <<< "$input")"
  ncs_cli -C -u "$NSO_USER" <<< "$input" 2>&1
}

# rc METHOD PATH [BODY_FILE] [CONTENT_TYPE] [ACCEPT] -> sets RC_CODE / RC_BODY, returns 0 on 2xx
rc() {
  local method="$1" path="$2" body="${3:-}" ctype="${4:-application/yang-data+json}"
  local accept="${5:-application/yang-data+json}" url out
  url="$NSO_URL/restconf/data/$path"
  local args=(-sS -u "$NSO_USER:$NSO_PASS" -X "$method" -H "Accept: $accept" -w $'\n%{http_code}')
  $INSECURE && args+=(-k)
  [[ -n "$body" ]] && args+=(-H "Content-Type: $ctype" --data-binary "@$body")
  if dry; then
    log "${C_YEL}+${C_RST} curl -X $method $url${body:+ --data-binary @$body}"
    RC_CODE=200; RC_BODY='{"tailf-ncs:output":{"result":"dry-run"}}'; return 0
  fi
  out="$(curl "${args[@]}" "$url")" || { RC_CODE=000; RC_BODY="curl failed"; return 1; }
  RC_CODE="${out##*$'\n'}"
  RC_BODY="${out%$'\n'*}"
  debug "HTTP $RC_CODE $method $path"
  [[ "$RC_CODE" =~ ^2 ]]
}

nso_preflight() {
  if [[ "$NSO_API" == cli ]]; then
    need_cmd ncs_cli "source \$NCS_DIR/ncsrc"
    need_cmd ncs_load
  else
    need_cmd curl; need_cmd jq
    dry && return 0
    rc GET "tailf-ncs:devices/global-settings" || die "RESTCONF not reachable at $NSO_URL (HTTP $RC_CODE): $RC_BODY"
  fi
}

# Run a device action. Prints the 'result' value (or 'error').
nso_action() {  # dev action(connect|sync-from|sync-to|check-sync|compare-config|ssh/fetch-host-keys)
  local dev="$1" act="$2" out res
  if [[ "$NSO_API" == cli ]]; then
    out="$(echo "devices device $dev ${act//\// }" | nso_cli)" || true
    if [[ "$act" == compare-config ]]; then
      if grep -qiE '^ *(error|Error:)' <<< "$out"; then echo error
      elif grep -qE '^[+-]|diff' <<< "$out"; then printf '%s\n' "$out" > "$WORK_DIR/diffs/$dev.diff"; echo diff
      else echo no-diff; fi
      return 0
    fi
    res="$(sed -n 's/^ *result \(.*\)$/\1/p' <<< "$out" | head -1)"
    [[ -z "$res" ]] && { debug "$dev $act: $out"; res="error"; }
    [[ "$res" == error ]] && state_set "$dev" last_error "$(tr '\n' ' ' <<< "$out" | cut -c1-200)"
    echo "$res"
  else
    if rc POST "tailf-ncs:devices/device=$dev/$act"; then
      if [[ "$act" == compare-config ]]; then
        if dry || ! jq -e '.["tailf-ncs:output"].diff' <<< "$RC_BODY" >/dev/null 2>&1; then echo no-diff
        else jq -r '.["tailf-ncs:output"].diff' <<< "$RC_BODY" > "$WORK_DIR/diffs/$dev.diff"; echo diff; fi
        return 0
      fi
      res="$(jq -r '.["tailf-ncs:output"].result // empty | tostring' <<< "$RC_BODY" 2>/dev/null)"
      echo "${res:-ok}"
    else
      state_set "$dev" last_error "HTTP $RC_CODE $(tr '\n' ' ' <<< "$RC_BODY" | cut -c1-200)"
      echo error
    fi
  fi
}

# Register a netsim device in NSO using the device entry generated by ncs-netsim.
nso_register() {
  local dev="$1" xml="$WORK_DIR/register/$dev.xml"
  if dry; then
    log "${C_YEL}+${C_RST} ncs-netsim --dir $NETSIM_DIR ncs-xml-init $dev > $xml"
  else
    netsim ncs-xml-init "$dev" > "$xml" || die "ncs-xml-init failed for $dev"
    [[ -s "$xml" ]] || die "ncs-xml-init produced no output for $dev"
    # point NSO at the netsim host and the chosen authgroup
    sed -i -e "s#<address>127\.0\.0\.1</address>#<address>$NETSIM_ADDRESS</address>#" \
           -e "s#<authgroup>default</authgroup>#<authgroup>$AUTHGROUP</authgroup>#" "$xml"
  fi
  if [[ "$NSO_API" == cli ]]; then
    run ncs_load -l -m "$xml"
  else
    local body="$WORK_DIR/register/$dev.rc.xml"
    dry || xmllint --xpath "/*[local-name()='config']/*" "$xml" > "$body"
    dry || grep -q "<devices" "$body" || die "unexpected ncs-xml-init output in $xml"
    rc PATCH "tailf-ncs:devices" "$body" "application/yang-data+xml" \
      || { err "register $dev: HTTP $RC_CODE $RC_BODY"; return 1; }
  fi
}

nso_set_device_admin() {  # dev  -> unlock + authgroup
  local dev="$1"
  if [[ "$NSO_API" == cli ]]; then
    local out
    out="$(nso_cli <<EOF
config
devices device $dev authgroup $AUTHGROUP
devices device $dev state admin-state unlocked
commit
end
EOF
)"
    grep -qiE 'aborted|error' <<< "$out" && { err "unlock $dev: $out"; return 1; }
  else
    local body="$WORK_DIR/register/$dev.unlock.json"
    printf '{"tailf-ncs:device":[{"name":"%s","authgroup":"%s","state":{"admin-state":"unlocked"}}]}\n' \
      "$dev" "$AUTHGROUP" > "$body"
    rc PATCH "tailf-ncs:devices/device=$dev" "$body" || { err "unlock $dev: HTTP $RC_CODE $RC_BODY"; return 1; }
  fi
  return 0
}

nso_add_groups() {  # dev "g1,g2"
  local dev="$1" groups="${2//;/,}" g
  [[ -z "$groups" ]] && return 0
  IFS=',' read -ra arr <<< "$groups"
  for g in "${arr[@]}"; do
    g="$(trim "$g")"; [[ -z "$g" ]] && continue
    if [[ "$NSO_API" == cli ]]; then
      printf 'config\ndevices device-group %s device-name %s\ncommit\nend\n' "$g" "$dev" | nso_cli >/dev/null
    else
      local body="$WORK_DIR/register/$dev.group.$g.json"
      printf '{"tailf-ncs:devices":{"device-group":[{"name":"%s","device-name":["%s"]}]}}\n' "$g" "$dev" > "$body"
      rc PATCH "tailf-ncs:devices" "$body" || { err "group $g for $dev: HTTP $RC_CODE $RC_BODY"; return 1; }
    fi
    debug "$dev added to device-group $g"
  done
}

nso_delete_device() {
  local dev="$1"
  if [[ "$NSO_API" == cli ]]; then
    printf 'config\nno devices device %s\ncommit\nend\n' "$dev" | nso_cli >/dev/null
  else
    rc DELETE "tailf-ncs:devices/device=$dev" || [[ "$RC_CODE" == 404 ]] || { err "delete $dev: HTTP $RC_CODE"; return 1; }
  fi
}

# Load a config file into NSO for one device; dry-run (native) first, then commit unless --preview.
nso_load_config() {  # dev file fmt
  local dev="$1" file="$2" fmt="$3" norm out dr="$WORK_DIR/dryrun/${dev}-$(stamp)"
  case "$fmt" in
    cli)
      [[ "$NSO_API" == cli ]] || die "CLI-format config needs --nso-api cli (or use xml/json with restconf)"
      local body
      if grep -qE '^[[:space:]]*devices[[:space:]]+device[[:space:]]' "$file"; then
        body="$(cat "$file")"
      else
        body="devices device $dev config
$(cat "$file")
top"
      fi
      out="$(nso_cli <<EOF
config
$body
commit dry-run outformat native
$(if $PREVIEW; then echo abort; else printf 'commit\nend'; fi)
EOF
)"
      printf '%s\n' "$out" > "$dr.native.txt"
      ;;
    cli-j) die "cli-j (Junos set) format can only be loaded with --target device" ;;
    xml|json)
      norm="$(normalize_config "$file" "$fmt" "$dev")"
      if [[ "$NSO_API" == cli ]]; then
        out="$(nso_cli <<EOF
config
load merge $(realpath "$norm" 2>/dev/null || echo "$norm")
commit dry-run outformat native
$(if $PREVIEW; then echo abort; else printf 'commit\nend'; fi)
EOF
)"
        printf '%s\n' "$out" > "$dr.native.txt"
      else
        local body="$norm" ctype="application/yang-data+json"
        if [[ "$fmt" == xml ]]; then
          body="${norm%.xml}.rc.xml"; ctype="application/yang-data+xml"
          xmllint --xpath "/*[local-name()='config']/*" "$norm" > "$body"
        fi
        if rc PATCH "tailf-ncs:devices?dry-run=native" "$body" "$ctype"; then
          printf '%s\n' "$RC_BODY" > "$dr.native.txt"
        else
          err "dry-run for $dev failed: HTTP $RC_CODE $RC_BODY"; return 1
        fi
        if ! $PREVIEW; then
          rc PATCH "tailf-ncs:devices" "$body" "$ctype" || { err "commit for $dev failed: HTTP $RC_CODE $RC_BODY"; return 1; }
        fi
        out="$RC_BODY"
      fi
      ;;
    *) die "unsupported config format: $fmt" ;;
  esac
  if grep -qiE 'Aborted:|^Error|syntax error|commit failed|out of sync' <<< "$out"; then
    err "loading config for $dev via NSO failed:"; printf '%s\n' "$out" | tail -20 >&2
    state_set "$dev" last_error "nso-load: $(tr '\n' ' ' <<< "$out" | cut -c1-200)"
    return 1
  fi
  info "$dev: native dry-run saved to $dr.native.txt"
  $PREVIEW && warn "$dev: --preview set, config NOT committed"
  return 0
}

# ----------------------------------------------------------------------------
# Device-side (netsim) config loading - true brownfield seed
# ----------------------------------------------------------------------------
netconf_rpc() {  # dev rpc-file  (file holds the rpc operation without <rpc>)
  local dev="$1" rpc="$2" port
  port="$(netsim_port "$dev" netconf)"
  [[ -n "$port" ]] || { dry && port="<netconf-port>"; } || die "cannot find NETCONF port for $dev"
  run netconf-console --host 127.0.0.1 --port "$port" -u "$NETSIM_USER" -p "$NETSIM_PASS" --rpc="$rpc"
}

device_load_config() {  # dev file fmt ; returns 2 if format not loadable on device
  local dev="$1" file="$2" fmt="$3" out
  case "$fmt" in
    cli)
      need_cmd ncs-netsim
      if dry; then log "${C_YEL}+${C_RST} ncs-netsim cli-c $dev < (config; $file; commit; end)"; return 0; fi
      out="$( { echo config; grep -vE '^[[:space:]]*(config|configure|conf t|commit|end)[[:space:]]*$' "$file"; echo commit; echo end; } \
              | netsim cli-c "$dev" 2>&1 )" || true ;;
    cli-j)
      if dry; then log "${C_YEL}+${C_RST} ncs-netsim cli $dev < (configure; $file; commit; exit)"; return 0; fi
      out="$( { echo configure; grep -vE '^[[:space:]]*(configure|commit|exit)[[:space:]]*$' "$file"; echo commit; echo exit; echo exit; } \
              | netsim cli "$dev" 2>&1 )" || true ;;
    xml)
      need_cmd netconf-console "source \$NCS_DIR/ncsrc"
      local norm cfg rpc="$WORK_DIR/rendered/$dev.edit-config.xml"
      norm="$(normalize_config "$file" xml "$dev")"
      cfg="$(xmllint --xpath "//*[local-name()='device']/*[local-name()='config']/node()" "$norm")"
      printf '<edit-config xmlns="%s"><target><running/></target><config>%s</config></edit-config>\n' "$XMLNS_NC" "$cfg" > "$rpc"
      out="$(netconf_rpc "$dev" "$rpc" 2>&1)" || true
      if grep -q 'rpc-error' <<< "$out" && grep -qiE 'running|operation-not-supported|access' <<< "$out"; then
        debug "$dev: running not writable, retrying via candidate"
        sed -i 's#<running/>#<candidate/>#' "$rpc"
        out="$(netconf_rpc "$dev" "$rpc" 2>&1)" || true
        local commit="$WORK_DIR/rendered/$dev.commit.xml"
        printf '<commit xmlns="%s"/>\n' "$XMLNS_NC" > "$commit"
        out+="$(netconf_rpc "$dev" "$commit" 2>&1)" || true
      fi ;;
    json)
      return 2 ;;
    *) die "unsupported config format: $fmt" ;;
  esac
  if grep -qiE 'rpc-error|Aborted|syntax error|^Error|unknown command' <<< "$out"; then
    err "loading config on netsim $dev failed:"; printf '%s\n' "$out" | tail -20 >&2
    state_set "$dev" last_error "device-load: $(tr '\n' ' ' <<< "$out" | cut -c1-200)"
    return 1
  fi
  return 0
}

# ----------------------------------------------------------------------------
# Lifecycle
# ----------------------------------------------------------------------------
step() {  # dev step-name expected-regex command...
  local dev="$1" name="$2" expect="$3"; shift 3
  local res
  res="$("$@")" || res="error"
  res="${res##*$'\n'}"
  if [[ "$res" =~ $expect ]] || dry; then
    ok "$dev: $name -> ${res:-ok}"; mark_step "$dev" "$name" "${res:-ok}"; return 0
  fi
  err "$dev: $name -> $res $(state_get "$dev" last_error)"; mark_step "$dev" "$name" "$res"; return 1
}

onboard_device() {  # dev groups
  local dev="$1" groups="${2:-}"
  info "$dev: onboarding into NSO ($NSO_API)"
  nso_register "$dev"            && mark_step "$dev" registered ok  || { mark_step "$dev" registered error; return 1; }
  nso_set_device_admin "$dev"    && mark_step "$dev" unlocked ok    || { mark_step "$dev" unlocked error; return 1; }
  if [[ -n "$groups" ]]; then
    if nso_add_groups "$dev" "$groups"; then mark_step "$dev" groups "$groups"
    else mark_step "$dev" groups error; warn "$dev: device-group assignment failed, continuing"; fi
  fi
  step "$dev" fetch-host-keys '^(updated|unchanged|true|ok)$' nso_action "$dev" ssh/fetch-host-keys || return 1
  step "$dev" connect         '^(true|ok)$'                   nso_action "$dev" connect            || return 1
  step "$dev" sync-from       '^(true|ok)$'                   nso_action "$dev" sync-from          || return 1
}

verify_device() {
  local dev="$1"
  step "$dev" check-sync '^in-sync$' nso_action "$dev" check-sync || return 1
  local cmp; cmp="$(nso_action "$dev" compare-config)"
  mark_step "$dev" compare-config "$cmp"
  [[ "$cmp" == diff ]] && warn "$dev: compare-config shows differences ($WORK_DIR/diffs/$dev.diff)"
  return 0
}

# Full per-device flow after the netsim exists and is running.
provision_device() {  # dev scenario config fmt target groups
  local dev="$1" scenario="$2" cfg="$3" fmt="$4" target="$5" groups="$6"
  local rendered=""
  state_set "$dev" scenario "$scenario"
  if [[ -n "$cfg" ]]; then
    rendered="$(render_config "$cfg" "$dev")"
    [[ "$fmt" == auto || -z "$fmt" ]] && fmt="$(detect_format "$rendered")"
    state_set "$dev" config "$cfg"; state_set "$dev" config_format "$fmt"
  fi
  [[ "$scenario" == greenfield ]] && target="nso"

  # 1) brownfield seed directly on the device, before NSO knows about it
  if [[ -n "$rendered" && "$scenario" == brownfield && "$target" == device ]]; then
    info "$dev: seeding brownfield config on netsim ($fmt)"
    local rcd=0; device_load_config "$dev" "$rendered" "$fmt" || rcd=$?
    case $rcd in
      0) mark_step "$dev" device-config loaded ;;
      2) warn "$dev: $fmt cannot be loaded natively on a netsim - loading via NSO instead"; target="nso" ;;
      *) mark_step "$dev" device-config error; return 1 ;;
    esac
  fi
  state_set "$dev" load_target "${rendered:+$target}"

  $NO_ONBOARD && { info "$dev: --no-onboard, stopping after create/seed"; return 0; }

  # 2) onboarding lifecycle
  onboard_device "$dev" "$groups" || return 1

  # 3) day-0 / brownfield-via-NSO config push
  if [[ -n "$rendered" && "$target" == nso ]]; then
    info "$dev: loading config via NSO ($fmt)"
    nso_load_config "$dev" "$rendered" "$fmt" && mark_step "$dev" nso-config "$($PREVIEW && echo previewed || echo committed)" \
      || { mark_step "$dev" nso-config error; return 1; }
  fi

  # 4) verify
  verify_device "$dev"
}

track() {  # dev rc
  if [[ "$2" -eq 0 ]]; then OK_DEVICES+=("$1"); mark_step "$1" lifecycle complete
  else FAILED_DEVICES+=("$1"); mark_step "$1" lifecycle failed; fi
}

summary() {
  echo >&2
  info "summary: ${#OK_DEVICES[@]} ok, ${#FAILED_DEVICES[@]} failed"
  [[ ${#OK_DEVICES[@]} -gt 0 ]] && ok "ok:     ${OK_DEVICES[*]}"
  [[ ${#FAILED_DEVICES[@]} -gt 0 ]] && err "failed: ${FAILED_DEVICES[*]}"
  write_report "${OK_DEVICES[@]}" "${FAILED_DEVICES[@]}"
  [[ ${#FAILED_DEVICES[@]} -eq 0 ]] || EXIT_CODE=1
  return 0
}

# ----------------------------------------------------------------------------
# Device selection
# ----------------------------------------------------------------------------
select_devices() {
  local d
  if [[ -n "$DEVICES" ]]; then tr ',' '\n' <<< "$DEVICES" | sed '/^$/d'
  elif [[ -n "$PREFIX" ]]; then
    if dry && [[ -n "$COUNT" ]]; then for ((d = 0; d < COUNT; d++)); do echo "$PREFIX$d"; done
    else netsim_names | grep -E "^${PREFIX}[0-9]+$" || true; fi
  elif $SELECT_ALL; then netsim_names
  else die "select devices with --devices, --prefix or --all"; fi
}

# ----------------------------------------------------------------------------
# Reports
# ----------------------------------------------------------------------------
write_report() {
  local f="$WORK_DIR/reports/status-$(stamp).csv" dev
  [[ $# -eq 0 ]] && return 0
  echo "device_name,ned_package,scenario,netconf_port,cli_port,config_file,config_format,load_target,registered,fetch_host_keys,connect,sync_from,nso_config,check_sync,compare_config,lifecycle,last_error,updated" > "$f"
  for dev in "$@"; do
    printf '%s\n' "$(echo "$dev,$(state_get "$dev" ned),$(state_get "$dev" scenario),$(netsim_port "$dev" netconf),$(netsim_port "$dev" cli),$(state_get "$dev" config),$(state_get "$dev" config_format),$(state_get "$dev" load_target),$(state_get "$dev" registered),$(state_get "$dev" fetch-host-keys),$(state_get "$dev" connect),$(state_get "$dev" sync-from),$(state_get "$dev" nso-config),$(state_get "$dev" check-sync),$(state_get "$dev" compare-config),$(state_get "$dev" lifecycle),\"$(state_get "$dev" last_error | tr -d '",')\",$(state_get "$dev" updated)")" >> "$f"
  done
  info "report: $f  (paste into the 'Status' sheet of netsim-inventory.xlsx)"
  cp "$f" "$WORK_DIR/reports/status-latest.csv"
}

# ----------------------------------------------------------------------------
# Commands
# ----------------------------------------------------------------------------
cmd_create() {
  [[ -n "$NED_PKG" && -n "$COUNT" && -n "$PREFIX" ]] || die "create needs --ned, --count and --prefix"
  local devs; devs="$(create_bulk "$NED_PKG" "$COUNT" "$PREFIX")"
  [[ -n "$devs" ]] && ok "created: $(tr '\n' ' ' <<< "$devs")"
  return 0
}

cmd_run() {
  [[ -n "$PREFIX" && -n "$COUNT" ]] || die "run needs --count and --prefix (and --ned unless --skip-create)"
  [[ -n "$CONFIG_FILE" && ! -f "$CONFIG_FILE" ]] && die "config not found: $CONFIG_FILE"
  if [[ "$SCENARIO" == brownfield && -z "$CONFIG_FILE" ]]; then
    warn "brownfield without --config: devices keep their netsim default config"
  fi
  local devs dev
  if $SKIP_CREATE; then
    devs="$(select_devices)"
  else
    [[ -n "$NED_PKG" ]] || die "run needs --ned"
    devs="$(create_bulk "$NED_PKG" "$COUNT" "$PREFIX")"
  fi
  [[ -z "$devs" ]] && { info "no devices to process"; return 0; }
  $NO_ONBOARD || nso_preflight
  for dev in $devs; do
    local r=0; provision_device "$dev" "$SCENARIO" "$CONFIG_FILE" "$CONFIG_FORMAT" "$LOAD_TARGET" "$DEVICE_GROUPS" || r=$?
    track "$dev" "$r"
  done
  summary
}

cmd_inventory() {
  [[ -f "$INVENTORY_FILE" ]] || die "inventory needs --file <csv>"
  local base; base="$(cd "$(dirname "$INVENTORY_FILE")" && pwd)"
  $NO_ONBOARD || nso_preflight
  local line n=0 header=""
  local name pkg scenario cfg fmt target groups ag _rest
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ -z "${line//[[:space:],]/}" || "$line" =~ ^[[:space:]]*# ]] && continue
    if [[ -z "$header" ]]; then header="$line"; [[ "$line" == device_name* ]] && continue; fi
    IFS=',' read -r name pkg scenario cfg fmt target groups ag _rest <<< "$line"
    name="$(trim "$name")"; pkg="$(trim "$pkg")"; scenario="$(trim "$scenario")"
    cfg="$(trim "$cfg")"; fmt="$(trim "$fmt")"; target="$(trim "$target")"
    groups="$(trim "$groups")"; ag="$(trim "$ag")"
    [[ -z "$name" ]] && continue
    [[ -z "$scenario" ]] && scenario=greenfield
    [[ -z "$fmt" ]] && fmt=auto
    [[ -z "$target" ]] && target=device
    if [[ -n "$cfg" && "$cfg" != /* ]]; then cfg="$base/$cfg"; fi
    n=$((n + 1))
    echo >&2; info "[$n] $name  ned=$pkg scenario=$scenario config=${cfg:-none} target=$target groups=${groups:-none}"
    local saved_ag="$AUTHGROUP"; [[ -n "$ag" ]] && AUTHGROUP="$ag"
    local r=0
    if ! $SKIP_CREATE; then
      [[ -n "$pkg" ]] || { err "$name: ned_package is empty"; track "$name" 1; AUTHGROUP="$saved_ag"; continue; }
      create_one "$pkg" "$name" || r=$?
    fi
    [[ $r -eq 0 ]] && { provision_device "$name" "$scenario" "$cfg" "$fmt" "$target" "$groups" || r=$?; }
    track "$name" "$r"
    AUTHGROUP="$saved_ag"
  done < "$INVENTORY_FILE"
  [[ $n -eq 0 ]] && info "inventory has 0 devices"
  summary
}

cmd_onboard() {
  nso_preflight
  local dev
  for dev in $(select_devices); do
    local r=0; onboard_device "$dev" "$DEVICE_GROUPS" && verify_device "$dev" || r=$?
    track "$dev" "$r"
  done
  summary
}

cmd_load() {
  [[ -f "$CONFIG_FILE" ]] || die "load needs --config <file>"
  [[ "$LOAD_TARGET" == nso ]] && nso_preflight
  local dev
  for dev in $(select_devices); do
    local rendered fmt="$CONFIG_FORMAT" r=0
    rendered="$(render_config "$CONFIG_FILE" "$dev")"
    [[ "$fmt" == auto ]] && fmt="$(detect_format "$rendered")"
    if [[ "$LOAD_TARGET" == device ]]; then
      device_load_config "$dev" "$rendered" "$fmt" || r=$?
      if [[ $r -eq 2 ]]; then die "$fmt cannot be loaded on a netsim directly; use --target nso"; fi
      [[ $r -eq 0 ]] && { ok "$dev: config loaded on device - NSO is now out of sync, run 'sync --action sync-from'"; mark_step "$dev" device-config loaded; }
    else
      nso_load_config "$dev" "$rendered" "$fmt" || r=$?
      [[ $r -eq 0 ]] && mark_step "$dev" nso-config "$($PREVIEW && echo previewed || echo committed)"
    fi
    track "$dev" "$r"
  done
  summary
}

cmd_sync() {
  case "$SYNC_ACTION" in sync-from|sync-to|check-sync|compare-config) ;; *) die "--action must be sync-from|sync-to|check-sync|compare-config" ;; esac
  nso_preflight
  local dev expect='^(true|ok|in-sync|no-diff)$'
  for dev in $(select_devices); do
    local r=0; step "$dev" "$SYNC_ACTION" "$expect" nso_action "$dev" "$SYNC_ACTION" || r=$?
    track "$dev" "$r"
  done
  summary
}

cmd_status() {
  local devs dev alive sync f="$WORK_DIR/reports/status-$(stamp).csv"
  devs="$(select_devices)"
  [[ -z "$devs" ]] && { info "no devices"; return 0; }
  local have_nso=true
  if [[ "$NSO_API" == cli ]] && ! command -v ncs_cli >/dev/null 2>&1 && ! dry; then have_nso=false; warn "ncs_cli not found - skipping NSO status"; fi
  echo "device_name,ned_package,netsim_alive,netconf_port,cli_port,nso_check_sync,last_step,lifecycle,updated" > "$f"
  for dev in $devs; do
    alive="unknown"
    if ! dry && [[ -d "$NETSIM_DIR" ]]; then
      if grep -q OK <<< "$(netsim is-alive "$dev" 2>/dev/null || true)"; then alive=up; else alive=down; fi
    fi
    sync="-"; $have_nso && sync="$(nso_action "$dev" check-sync)"
    [[ "$sync" != "-" ]] && mark_step "$dev" check-sync "$sync"
    echo "$dev,$(state_get "$dev" ned),$alive,$(netsim_port "$dev" netconf),$(netsim_port "$dev" cli),$sync,$(state_get "$dev" last_step),$(state_get "$dev" lifecycle),$(state_get "$dev" updated)" >> "$f"
  done
  cp "$f" "$WORK_DIR/reports/status-latest.csv"
  if command -v column >/dev/null; then column -s, -t < "$f"; else cat "$f"; fi
  info "report: $f"
}

cmd_export() {
  case "$EXPORT_FORMAT" in xml|json|cli) ;; *) die "--export-format must be xml|json|cli" ;; esac
  nso_preflight
  local dev out ext="$EXPORT_FORMAT"
  for dev in $(select_devices); do
    out="$WORK_DIR/exports/$dev.$ext"
    if [[ "$NSO_API" == cli ]]; then
      case "$EXPORT_FORMAT" in
        xml)  echo "show running-config devices device $dev config | display xml"  | nso_cli > "$out" ;;
        json) echo "show running-config devices device $dev config | display json" | nso_cli > "$out" ;;
        cli)  echo "show running-config devices device $dev config" | nso_cli \
                | sed -e '/^devices device /d' -e '/^ config$/d' -e '/^ !$/d' -e '/^!$/d' -e 's/^  //' > "$out" ;;
      esac
    else
      [[ "$EXPORT_FORMAT" == cli ]] && die "cli export needs --nso-api cli"
      local accept="application/yang-data+$EXPORT_FORMAT"
      rc GET "tailf-ncs:devices/device=$dev/config" "" "" "$accept" || { err "$dev: HTTP $RC_CODE"; continue; }
      printf '%s\n' "$RC_BODY" > "$out"
    fi
    ok "$dev -> $out  (use as --config with {{DEVICE}} templating for brownfield seeds)"
  done
}

cmd_delete() {
  $DELETE_NSO || $DELETE_NETSIMS || die "delete needs --nso and/or --netsims"
  if ! $ASSUME_YES && ! dry; then
    local what=""; $DELETE_NSO && what+="NSO device entries "; $DELETE_NETSIMS && what+="netsim network $NETSIM_DIR"
    read -r -p "Delete ${what}? [y/N] " a
    [[ "$a" =~ ^[Yy] ]] || die "aborted"
  fi
  if $DELETE_NSO; then
    nso_preflight
    local dev
    for dev in $(select_devices); do nso_delete_device "$dev" && ok "$dev removed from NSO"; done
  fi
  if $DELETE_NETSIMS; then
    [[ -d "$NETSIM_DIR" ]] || dry || { warn "$NETSIM_DIR does not exist"; return 0; }
    run ncs-netsim --dir "$NETSIM_DIR" stop || true
    run ncs-netsim --dir "$NETSIM_DIR" delete-network
    ok "netsim network $NETSIM_DIR deleted"
  fi
}

cmd_list() {
  need_cmd ncs-netsim
  [[ -d "$NETSIM_DIR" ]] || { info "no netsim network at $NETSIM_DIR"; return 0; }
  netsim list
}

# ----------------------------------------------------------------------------
main() {
  parse_args "$@"
  [[ "$CMD" == help ]] && { usage; exit 0; }
  init_workdir
  info "$SCRIPT_NAME v$VERSION  cmd=$CMD  nso-api=$NSO_API  netsim-dir=$NETSIM_DIR$($DRY_RUN && echo '  [DRY-RUN]')$($PREVIEW && echo '  [PREVIEW]')"
  local fn
  case "$CMD" in
    run|inventory|create|onboard|load|sync|status|export|delete|list) fn="cmd_$CMD" ;;
    *) die "unknown command: $CMD (see '$SCRIPT_NAME help')" ;;
  esac
  "$fn"
  exit "$EXIT_CODE"
}

main "$@"
