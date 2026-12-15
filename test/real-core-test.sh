#!/usr/bin/env bash
# Real Xray parser/key/certificate coverage, no services or iptables touched.
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
source test/_lib.sh
load_libs
need_root() { :; }
svc_restart() { :; }
target_validate() { :; }
target_tfo_detect() { return 1; }
bbr_ensure() { :; }
port_busy() { return 1; }
public_ip() { printf '192.0.2.1'; }
relay_fw_chain() { printf XHY-IN; }
relay_fw_add() { :; }
relay_fw_del() { :; }
confirm() { return 0; }
export XHY_RELAY_NO_TCP=1 XHY_SOCKOPT_AVAIL_CC=cubic
init_dirs
if [[ -n "${XRAY_TEST_BIN:-}" && -n "${XRAY_TEST_ASSET:-}" ]]; then
    XRAY_BIN="$XRAY_TEST_BIN"
    XRAY_ASSET="$XRAY_TEST_ASSET"
else
    export XHY_ARCH=64
    xray_install "${XHY_TEST_CORE_VERSION:-$XHY_PINNED_VERSION}"
fi
smoke() {
    if ! "$@" >"$TEST_TMP/core-case.log" 2>&1; then
        printf 'Real Xray case failed: %s\n' "$1" >&2
        cat "$TEST_TMP/core-case.log" >&2
        return 1
    fi
}
"$XRAY_BIN" version
smoke node_add direct 18080 --host 192.0.2.1
smoke node_add reality 18443 --host 192.0.2.1 --target www.microsoft.com:443 --sni www.microsoft.com
smoke node_add hy2 18444 --host 192.0.2.1
smoke relay_entry --to 10.0.0.2:14430 --categories openai --domains 'regexp:^(.+\.)?example\.com$'
xray_config_test
# A newer core rejects plaintext VLESS to a public IP. Verify that rejection
# rolls back the route and never substitutes the default outbound.
if [[ "${XHY_TEST_CORE_VERSION:-}" == v26.10.31 ]]; then
    cp "$XHY_ETC/config.json" "$TEST_TMP/valid-config.json"
    cp "$XHY_NODES/relay.env" "$TEST_TMP/valid-relay.env"
    if relay_entry --to 192.0.2.2:14430 --categories openai >"$TEST_TMP/rejected.log" 2>&1; then
        printf 'Unexpected acceptance of public plaintext relay\n' >&2
        exit 1
    fi
    grep -Fq 'vless without TLS or other encryption is prohibited' "$TEST_TMP/rejected.log"
    cmp "$TEST_TMP/valid-config.json" "$XHY_ETC/config.json"
    cmp "$TEST_TMP/valid-relay.env" "$XHY_NODES/relay.env"
fi

smoke relay_land --allow 192.0.2.2 --port 14430 --ip 192.0.2.1
smoke backup_create --out "$TEST_TMP/smoke.tgz"
smoke backup_restore "$TEST_TMP/smoke.tgz"
[[ "$(node_count)" == 3 ]]
[[ "$(stat -c %a "$XHY_CONFDIR")" == 700 ]]
[[ "$(stat -c %a "$XHY_CONFDIR/reality_18443.json")" == 600 ]]
[[ "$(stat -c %a "$XHY_CONFDIR/relay_in_14430.json")" == 600 ]]
grep -q 'in-relay-14430' "$XHY_ETC/config.json"
xray_config_test
printf 'Real Xray validation passed\n'

# One loopback-only native Hy2 handshake per distro. Use ephemeral test credentials.
if [[ -z "${XHY_TEST_CORE_VERSION:-}" && -z "${XRAY_TEST_BIN:-}" ]]; then
    (
        umask 077
        HY_BIN="$TEST_TMP/hysteria"
        native_binary
        read -r crt key _ pin <<<"$(hy2_gen_cert 18445 www.bing.com)"
        auth="$(rand_hex 24)"
        native_yaml 18445 "$crt" "$key" "$auth" | sed '1s/listen: :/listen: 127.0.0.1:/' >"$TEST_TMP/main.yaml"
        native_yaml 18446 "$crt" "$key" "$auth" 127.0.0.1:1080 test 'x"\y' |
            sed '1s/listen: :/listen: 127.0.0.1:/' >"$TEST_TMP/res.yaml"
        node_save "$TEST_TMP/client.env" MODE=native PORT=18445 NODE_HOST=127.0.0.1 \
            SNI=www.bing.com "AUTH=$auth" "PIN_HEX=$pin"
        printf 'server: "%s"\n' "$(link_uri "$TEST_TMP/client.env")" >"$TEST_TMP/client.yaml"
        "$PY" -m http.server 18081 --bind 127.0.0.1 >"$TEST_TMP/http.log" 2>&1 &
        http_pid=$!
        "$HY_BIN" server --disable-update-check -c "$TEST_TMP/main.yaml" >"$TEST_TMP/main.log" 2>&1 &
        main_pid=$!
        "$HY_BIN" server --disable-update-check -c "$TEST_TMP/res.yaml" >"$TEST_TMP/res.log" 2>&1 &
        res_pid=$!
        trap 'kill "$main_pid" "$res_pid" "$http_pid" 2>/dev/null || true' EXIT
        sleep 1
        kill -0 "$main_pid" "$res_pid" "$http_pid"
        timeout 12 "$HY_BIN" ping --disable-update-check -c "$TEST_TMP/client.yaml" 127.0.0.1:18081
        sed "s/$pin/$(rand_hex 32)/" "$TEST_TMP/client.yaml" >"$TEST_TMP/wrong.yaml"
        if timeout 12 "$HY_BIN" ping --disable-update-check -c "$TEST_TMP/wrong.yaml" 127.0.0.1:18081 >"$TEST_TMP/pin.log" 2>&1; then
            echo 'Invalid certificate pin accepted' >&2
            exit 1
        fi
        grep -qi 'no certificate matches the pinned hash' "$TEST_TMP/pin.log"
        echo 'Native Hy2 direct handshake, pin rejection and residential startup passed'
    )
fi
