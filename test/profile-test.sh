#!/usr/bin/env bash
# Exercise actual install prompts, node rendering and certs in a private sandbox.
set -uo pipefail
source "$(dirname "$0")/_lib.sh"
export XHY_APP_DIR="$TEST_TMP/bin" XHY_WARP_BIN="$TEST_TMP/bin/wireproxy" XHY_WARP_DIR="$TEST_TMP/warp"
export XHY_BINDIR="$TEST_TMP/bin" XHY_SELF="$TEST_TMP/bin/xhy" XHY_SKIP_SNAPSHOT=1 XHY_RELAY_NO_TCP=1 XHY_SOCKOPT_AVAIL_CC=cubic
load_libs
source <(sed '/^main "\$@"$/d' "$REPO/entry/main.sh")
stub_system
XHY_BOOTSTRAPPED=1
install_self() { return 1; }
create_symlink() { return 1; }
fetch() { return 1; }
make_stub_xray
XHY_LANG_EFFECTIVE=en
detect_platform() { XHY_INIT=openrc; }
platform_summary() { :; }
ensure_deps() { :; }
install_xray_service() { :; }
xray_install() { [[ "$1" == v26.7.28 ]]; }
public_ip() { echo 192.0.2.1; }
public_ip6() { :; }
pick_target() { echo 'test.example:443 test.example test'; }
native_binary() { :; }
proxy_unit_path() { printf '%s/%s' "$TEST_TMP" "$1"; }
svc_restart() { : >"$TEST_TMP/$1.running"; }
svc_active() { [[ "$1" == "$SVC_XRAY" || -e "$TEST_TMP/$1.running" ]]; }
port_busy() { [[ ( "$1" == 443 && -f "$XHY_NODES/reality_443.env" ) || -e "$TEST_TMP/xhy-hy2-$1.running" ]]; }
warp_cmd_on() { : >"$TEST_TMP/warp-on"; }
sleep() { :; }
log="$TEST_TMP/results"
# A real empty line and EOF must both leave WARP disabled.
printf '\n\n\n\n\n\n\n' | cmd_install >"$log" || chk 'first install' false
chk 'reality + native, no extra Xray inbound' 'node_exists reality 443 && [[ "$(node_count)" == 2 && "$(node_env_files | wc -l)" -eq 1 ]]'
chk 'default selection' '[[ "$(state_get BBR_ENABLED)" == on && "$(state_get FIREWALL_MODE)" == safe && ! -e "$TEST_TMP/warp-on" && ! -e "$XHY_WARP_DIR" ]]'
chk 'skips are explicit' '[[ "$(grep -c skipped "$log")" == 3 ]] && ! grep -q "://" "$log"'
dir="$XHY_ETC/native"
envf="$dir/native_8443.env"
chk 'main QUIC and password only' 'grep -q "maxIdleTimeout: 120s" "$dir/8443.yaml" && grep -q "type: password" "$dir/8443.yaml" && ! grep -Eq "trafficStats|outbounds|rtm30" "$dir/8443.yaml"'
chk 'OpenRC unit' 'grep -q "supervisor=.*supervise-daemon" "$TEST_TMP/xhy-hy2-8443"'
chk 'systemd unit' 'XHY_INIT=systemd proxy_unit test /test/bin "server -c /test/config" | grep -qx "ExecStart=/test/bin server -c /test/config"'
chk 'pinned link' 'link_uri "$envf" | grep -Eq "pinSHA256=[a-f0-9]{64}&sni=www.bing.com"'
chk 'config exports' '_clash_node "$envf" | grep -q fingerprint && _singbox_node "$envf" | "$PY" -c "import json,sys; assert any(v.get(\"certificate\") for v in [json.load(sys.stdin)[\"tls\"]])"'
chk 'registration and firewall' '[[ "$(firewall_udp_ports)" == 8443 ]] && port_used_by_node 8443'
cp "$envf" "$TEST_TMP/orig"
printf '\nproxy.test:1080\nname\np"ass\\word\nn\n192.0.2.8:14430\n00000000-0000-4000-b000-000000000001\n' | cmd_profile >"$log" || chk 'add upstreams' false
chk 'upstreams never printed' '! grep -Eq "pass|p.*ass.*word|00000000-|://" "$log"'
chk 'SOCKS5 route and DNS exception' 'grep -q "dst.port == 53" "$dir/8444.yaml" && grep -q "addr: .*proxy.test:1080" "$dir/8444.yaml" && [[ "$(firewall_udp_ports | wc -l)" -eq 2 ]]'
chk 'TikTok fail closed' 'relay_entry_active && [[ "$RELAY_CATEGORIES" == tiktok && "$RELAY_FALLBACK_TAG" == block && "$RELAY_DOMAINS" == "" ]]'
chk 'preserves credentials' 'cmp "$envf" "$TEST_TMP/orig" && [[ "$(node_count)" == 3 ]]'
chk 'repeat install stays base' '(cmd_profile() { return 17; }; cmd_install)'
chk 'external port untouched' '(port_busy() { return 0; }; ! native_start 8450 host && [[ ! -f "$dir/native_8450.env" ]])'
chk 'no implicit WARP consent on EOF' 'profile_warp </dev/null; [[ $? == 2 ]]'
chk 'explicit opt-in still works' 'profile_warp <<<"y" && [[ -e "$TEST_TMP/warp-on" ]]'
summary
