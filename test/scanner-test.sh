#!/usr/bin/env bash
# 仅模拟 curl 输出。任何真实 DNS 查询或网段扫描都不属于这组测试。
set -uo pipefail
source "$(dirname "$0")/_lib.sh"
load_libs
curl() {
    printf '%s\n' "$*" >>"$TEST_TMP/calls"
    [[ "$status" == fail ]] && return 60
    printf '%s\r\n%s\r\n\r\n0.019800' "$status" "$header"
}
status='HTTP/2 200 '
header='Server: nginx'
chk "non-standard port" 'target_validate origin.test:8443 sni.test && [[ "$TARGET_TLS_MS" == 20 ]]'
args="$(cat "$TEST_TMP/calls")"
chk "direct connection with original SNI" '[[ "$args" == *"--connect-to sni.test:8443:origin.test:8443 "*"https://sni.test:8443/"* ]]'
chk "force TLS1.3, H2 and local trust" '[[ "$args" == *"--tlsv1.3 --tls-max 1.3 --http2"* && "$args" != *"--insecure"* ]]'
chk "address with explicit SNI" 'target_validate 192.0.2.1:443 sni.test'
chk "IP without SNI rejected" '! target_validate 192.0.2.1'
chk "invalid port" '! target_validate site.test:65536'
chk "CIDR rejected" '! target_validate 192.0.2.0/24'
chk "malformed SNI rejected" '! target_validate site.test "bad:443"'
for status in fail "HTTP/2 302" "HTTP/2 404" "HTTP/1.1 200"; do
    chk "reject $status" '! target_validate site.test'
done
status="HTTP/2 200"
for header in 'Location: /en' 'Server: AkamaiGHost' 'Via: edge' 'CF-Ray: id' 'X-Amz-Cf-Id: id' 'x-served-by: edge'; do
    chk "reject $header" '! target_validate site.test'
done
source <(sed '/^main "\$@"$/d' "$REPO/entry/main.sh")
bootstrap_self() { return 10; }
need_root() { return 11; }
detect_platform() { return 12; }
acquire_lock() { return 13; }
header=""
chk "query works before bootstrap" '(set -e; main target check site.test)'
chk "no scan by CIDR" '! cmd_scan 192.0.2.0/24'
chk "no legacy scan command" '! cmd_scan --cidr 192.0.2.0/24'
chk "no query writes" '[[ ! -e "$XHY_ETC" ]]'
mkdir -p "$XHY_NODES"
printf 'MODE=reality\nSECURITY=reality\nTARGET=origin.test:8443\nSNI=sni.test\nPRIVATE_KEY=hidden\n' >"$XHY_NODES/reality_443.env"
printf 'MODE=direct\nSECURITY=none\n' >"$XHY_NODES/direct_80.env"
out="$(main target check 2>&1)" && rc=0 || rc=$?
chk "current nodes only, no secrets" '[[ "$rc" == 0 && "$out" == *"origin.test:8443"* && "$out" != *hidden* && "$out" != *direct* ]]'
status=fail
chk "failed current target sets exit code" '! main target check'
summary
