#!/usr/bin/env bash
# Offline smoke tests: runs netsim-creator.sh against mocked ncs-netsim / ncs_cli /
# ncs_load / netconf-console / curl. No NSO installation needed.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../netsim-creator.sh"
SANDBOX="$(mktemp -d)"
export MOCK_STATE="$SANDBOX/mock"; mkdir -p "$MOCK_STATE"
export PATH="$HERE/mocks:$PATH"
cd "$SANDBOX"
for p in cisco-ios-cli-3.8 cisco-iosxr-cli-3.5 juniper-junos-nc-3.0; do mkdir -p "packages/$p/netsim"; done

pass=0; fail=0
t() {  # name expected-exit cmd...
  local name="$1" want="$2"; shift 2
  "$@" > "$SANDBOX/out.txt" 2>&1; local got=$?
  if [[ $got -eq $want ]]; then echo "PASS  $name"; pass=$((pass+1))
  else echo "FAIL  $name (exit $got, want $want)"; tail -15 "$SANDBOX/out.txt"; fail=$((fail+1)); fi
}
has() {  # name file pattern
  if grep -q -- "$3" "$2" 2>/dev/null; then echo "PASS  $1"; pass=$((pass+1))
  else echo "FAIL  $1 (no '$3' in $(basename "$2"))"; fail=$((fail+1)); fi
}

t "help"                          0 "$SCRIPT" help
t "count 0 is a no-op"            0 "$SCRIPT" run --ned cisco-ios-cli-3.8 --count 0 --prefix z
t "greenfield x3 (cli api)"       0 "$SCRIPT" run --ned cisco-ios-cli-3.8 --count 3 --prefix ios --groups PE,ALL
has "registered via ncs_load"     "$MOCK_STATE/calls.log" "ncs_load -l -m"
has "device-group added"          "$MOCK_STATE/ncs_cli.log" "device-group PE device-name ios2"
has "sync-from issued"            "$MOCK_STATE/ncs_cli.log" "devices device ios1 sync-from"
t "duplicate prefix rejected"     1 "$SCRIPT" run --ned cisco-ios-cli-3.8 --count 1 --prefix ios

t "brownfield cli on device"      0 "$SCRIPT" run --ned cisco-iosxr-cli-3.5 --count 2 --prefix xr --scenario brownfield \
                                     --config "$HERE/../configs/brownfield/iosxr-base.cli"
has "seed sent to netsim cli-c"   "$MOCK_STATE/device-cli.log" "ipv4 address 10.254.0.1 255.255.255.255"

t "brownfield xml on device"      0 "$SCRIPT" run --ned cisco-ios-cli-3.8 --count 1 --prefix bx --scenario brownfield \
                                     --config "$HERE/../configs/brownfield/ios-base.xml"
has "edit-config to netsim"       "$MOCK_STATE/netconf.log" "<edit-config"
has "templated device name"       "$MOCK_STATE/netconf.log" "bx0 router-id"

t "brownfield json falls back"    0 "$SCRIPT" run --ned cisco-ios-cli-3.8 --count 1 --prefix bj --scenario brownfield \
                                     --config "$HERE/../configs/brownfield/ios-base.json"
has "json loaded via NSO"         "$MOCK_STATE/ncs_cli.log" "load merge"

t "greenfield day0 via NSO"       0 "$SCRIPT" run --ned cisco-ios-cli-3.8 --count 1 --prefix gd \
                                     --config "$HERE/../configs/greenfield/ios-day0.cli"
has "day0 under device config"    "$MOCK_STATE/ncs_cli.log" "devices device gd0 config"

MOCK_COMMIT_FAIL=1 t "commit failure reported" 1 "$SCRIPT" load --devices ios0 --target nso \
                                     --config "$HERE/../configs/greenfield/ios-day0.cli"
MOCK_OUT_OF_SYNC=1 t "out-of-sync reported"    1 "$SCRIPT" sync --prefix ios --action check-sync

t "restconf brownfield nso json"  0 "$SCRIPT" --nso-api restconf --nso-url http://nso:8080 --netsim-address 10.9.9.9 \
                                     run --ned cisco-ios-cli-3.8 --count 2 --prefix rc --scenario brownfield --target nso \
                                     --config "$HERE/../configs/brownfield/ios-base.json" --groups RC
has "restconf register patch"     "$MOCK_STATE/curl.log" "PATCH http://nso:8080/restconf/data/tailf-ncs:devices"
has "netsim address rewritten"    "$MOCK_STATE/curl.log" "<address>10.9.9.9</address>"
has "native dry-run first"        "$MOCK_STATE/curl.log" "dry-run=native"

t "restconf xml device-native"    0 "$SCRIPT" --nso-api restconf run --ned juniper-junos-nc-3.0 --count 1 --prefix jx \
                                     --scenario brownfield --target nso --config "$HERE/../configs/device-native/junos-netconf.xml"
has "netconf payload rewrapped"   "$MOCK_STATE/curl.log" "<name>jx0</name><config>"

rm -rf netsim; : > "$MOCK_STATE/netsim.db"
t "inventory end-to-end"          0 "$SCRIPT" inventory --file "$HERE/../inventory/netsims.csv"
has "inventory report written"    netsim-work/reports/status-latest.csv "pe3,cisco-ios-cli-3.8,brownfield"

t "status"                        0 "$SCRIPT" status --all
t "export json"                   0 "$SCRIPT" export --devices pe0 --export-format json
t "export cli"                    0 "$SCRIPT" export --devices pe0 --export-format cli
has "cli export de-wrapped"       netsim-work/exports/pe0.cli "^interface Loopback0"
t "dry-run changes nothing"       0 "$SCRIPT" --dry-run run --ned cisco-ios-cli-3.8 --count 2 --prefix dr
t "delete"                        0 "$SCRIPT" -y delete --all --nso --netsims

echo; echo "$pass passed, $fail failed  (sandbox: $SANDBOX)"
[[ $fail -eq 0 ]]
