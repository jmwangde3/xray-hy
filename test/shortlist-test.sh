#!/usr/bin/env bash
set -uo pipefail
source "$(dirname "$0")/_lib.sh"
load_libs
init_dirs
TARGETS_FILE="$TEST_TMP/sites"
cat >"$TARGETS_FILE" <<'EOF'
auto|XX|generic|fallback.test:443|fallback.test
jp|JP|dead|dead.test:443|dead.test
jp|JP|a|a.test:443|a.test
jp|JP|b|b.test:8443|b.test
jp|JP|dup|b.test:8443|b.test
jp|JP|c|c.test|c.test
jp|JP|d|d.test:443|d.test
hk|HK|hk|hk.test:443|hk.test
other|XX|other|world.test:443|world.test
EOF
public_country() { printf JP; }
target_validate() {
    printf '%s\n' "$1" >>"$TEST_TMP/probes"
    case "$2" in
        dead.test) return 1 ;;
        a.test) TARGET_TLS_MS=113 ;;
        b.test) TARGET_TLS_MS=9 ;;
        c.test|d.test) TARGET_TLS_MS=21 ;;
        *) TARGET_TLS_MS=1 ;;
    esac
}
tfo_probe_ready() { return 0; }
target_tfo_detect() { [[ "$1" == a.test ]]; }
chk "fastest validated local site" '[[ "$(pick_target)" == "b.test:8443 b.test b" ]]'
chk "only distinct regional sites" '[[ "$(wc -l <"$TEST_TMP/probes")" -eq 5 ]] && ! grep -Eq "world|fallback|hk" "$TEST_TMP/probes"'
out="$(scanner_pick 0 list 2>&1)"
chk "shortlist top three" '[[ "$out" == *"1) 9 ms"*"2) 21 ms"*"3) 21 ms"* && "$out" != *a.test* ]]'
chk "tie keeps table order" '[[ "$(scanner_pick 0 choose <<<2)" == "c.test:443 c.test c" ]]'
chk "cancel does not pick" '! scanner_pick 0 choose <<<""'
chk "no out-of-range selection" '! scanner_pick 0 choose <<<4'
chk "TFO filtering before ranking" '[[ "$(scanner_pick 1)" == "a.test:443 a.test a" ]]'
state_set TARGET_REGION hk
chk "explicit region" '[[ "$(pick_target)" == "hk.test:443 hk.test hk" ]]'
chk "no TFO fallback" '! scanner_pick 1'
state_set TARGET_REGION auto
public_country() { printf ZZ; }
chk "no generic fallback" '! pick_target'
public_country() { :; }
chk "unknown country" '! pick_target'
printf 'MODE=reality\nSECURITY=reality\nTARGET=origin.test:8443\nSNI=own.test\n' >"$XHY_NODES/reality_443.env"
chk "auto can revalidate local target without geolocation" '[[ "$(scanner_pick)" == "origin.test:8443 own.test current" ]]'
chk "explicit region excludes local targets" '[[ "$(scanner_pick 0 first hk)" == "hk.test:443 hk.test hk" ]]'
state_set TARGET_CUSTOM dead.test:443
chk "reject invalid pinned site" '! pick_target'
state_set TARGET_CUSTOM 192.0.2.10:8443
state_set TARGET_SNI own.test
chk "validate pinned site without geo" '[[ "$(pick_target)" == "192.0.2.10:8443 own.test custom" ]]'
summary
