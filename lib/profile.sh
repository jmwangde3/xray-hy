#!/usr/bin/env bash
# New-host defaults. Native Hy2 has its own registry, separate from Xray rollback.
HY_BIN="$XHY_APP_DIR/hysteria"
HY_VERSION=2.14.0

profile_text() {
    if [[ "${XHY_LANG_EFFECTIVE:-zh}" == en ]]; then builtin printf '%s' "$2"
    else builtin printf '%s' "$1"; fi
}

native_binary() (
    local arch sha tmp
    arch="$(warp_arch)" || return 1
    case "$arch" in
        amd64) sha=fc25edff9948708cb00a4ff01f3bccde677660aca050133bb1ad46c6860362d2 ;;
        arm64) sha=e7c52241299fe85aba11e9d36e85d8d88ddbb5799ac0e33d272219d20e313bab ;;
        *) return 1 ;;
    esac
    if [[ -x "$HY_BIN" && "$(sha256_file "$HY_BIN")" == "$sha" ]]; then return 0; fi
    disk_need 30 "Hysteria $HY_VERSION" || return 1
    tmp="$(mktemp "$HY_BIN.XXXXXX")" || return 1
    trap 'rm -f "$tmp"' EXIT
    info "Hysteria $HY_VERSION ($arch)"
    fetch "https://github.com/HyNetworks/hysteria/releases/download/app/v$HY_VERSION/hysteria-linux-$arch" "$tmp" || return 1
    [[ "$(sha256_file "$tmp")" == "$sha" ]] || { err "Hysteria SHA-256 mismatch"; return 1; }
    chmod 0755 "$tmp" && mv -f "$tmp" "$HY_BIN"
)

native_yaml() {
    local port="$1" cert="$2" key="$3" auth="$4" upstream="${5:-}" user="${6:-}" password="${7:-}"
    cat <<EOF
listen: :$port
tls:
  cert: "$cert"
  key: "$key"
auth:
  type: password
  password: "$auth"
quic:
  initStreamReceiveWindow: 8388608
  maxStreamReceiveWindow: 8388608
  initConnReceiveWindow: 20971520
  maxConnReceiveWindow: 20971520
  maxIdleTimeout: 120s
  keepAlivePeriod: 10s
  disablePathMTUDiscovery: false
  bbrProfile: standard
ignoreClientBandwidth: true
EOF
    [[ -n "$upstream" ]] || return 0
    cat <<EOF
outbounds:
  - name: residential
    type: socks5
    socks5:
      addr: "$(json_escape "$upstream")"
      username: "$(json_escape "$user")"
      password: "$(json_escape "$password")"
acl:
  rules:
    - outbound: direct
      match: dst.port == 53
    - outbound: residential
EOF
}

native_ready() { svc_active "xhy-hy2-$1" && port_busy "$1" udp; }

native_start() (
    umask 077
    local p="$1" host="$2" svc="xhy-hy2-$1" dir="$XHY_ETC/native" sni=www.bing.com
    local envf="$dir/native_$p.env" cfg="$dir/$p.yaml" crt key pin64 pinhex auth pair i
    local XHY_CERTS="$dir"
    shift 2
    if [[ -f "$envf" ]] && native_ready "$p"; then return 0; fi
    if port_busy "$p" udp || node_exists hy2 "$p" ||
       [[ ! -f "$envf" && -e "$(proxy_unit_path "$svc")" ]]; then
        err "UDP/$p or $svc already in use"
        return 1
    fi
    native_binary || return 1
    if [[ ! -f "$envf" ]]; then
        [[ "$p" == 8443 || ( "$p" == 8444 && -n "${1:-}" ) ]] || return 1
        mkdir -p "$dir" && chmod 0700 "$dir" || return 1
        pair="$(hy2_gen_cert "$p" "$sni")" || return 1
        read -r crt key pin64 pinhex <<<"$pair"
        auth="$(rand_hex 24)" || return 1
        [[ "$pinhex" =~ ^[a-f0-9]{64}$ && -s "$key" && -n "$auth" ]] || return 1
        native_yaml "$p" "$crt" "$key" "$auth" "$@" | atomic_write "$cfg" 0600 || return 1
        node_save "$envf" MODE=native "PORT=$p" PUBLIC=1 PROTO=udp SECURITY=tls \
            "NODE_HOST=$host" "SNI=$sni" "AUTH=$auth" "CERT_FILE=$crt" "KEY_FILE=$key" \
            "PIN_HEX=$pinhex" "CREATED=$(date -Is)" || return 1
    fi
    [[ -s "$cfg" ]] || return 1
    proxy_install "$svc" "$HY_BIN" "server -c $cfg" || return 1
    if svc_restart "$svc"; then
        for i in 1 2 3 4 5; do
            sleep 1
            native_ready "$p" && return 0
        done
    fi
    proxy_remove "$svc"
    return 1
)

native_del() {
    local p="$1" dir="$XHY_ETC/native"
    [[ "$p" == 8443 || "$p" == 8444 ]] && [[ -f "$dir/native_$p.env" ]] || return 1
    confirm "$(profile_text "删除原生 Hy2 UDP/$p 及其凭证？" "Delete native Hy2 UDP/$p and credentials?")" n || return 0
    proxy_remove "xhy-hy2-$p" || return 1
    rm -f "$dir/native_$p.env" "$dir/$p.yaml" "$dir/hy2_$p.crt" "$dir/hy2_$p.key" || return 1
    profile_firewall
}

profile_firewall() {
    local mode
    mode="$(state_get FIREWALL_MODE off)"
    [[ "$mode" == off ]] || firewall_apply "$mode" --quiet
}

profile_endpoint() {
    local hp
    hp="$(relay_split_upstream "$1")" && relay_valid_host "${hp% *}" &&
        [[ "${hp##* }" =~ ^[1-9][0-9]{0,4}$ ]] && valid_port "${hp##* }"
}

profile_secret() {
    local secret=""
    IFS= read -rs -p "$1: " secret || return 1
    printf '\n' >&2
    builtin printf '%s' "$secret"
}

profile_residential() {
    local host="$1" addr user password=""
    if [[ -f "$XHY_ETC/native/native_8444.env" ]]; then
        native_start 8444 "$host"
        return
    fi
    addr="$(ask "$(profile_text '住宅 SOCKS5 主机:端口（回车跳过）' 'Residential SOCKS5 HOST:PORT (Enter to skip)')")"
    [[ -n "$addr" ]] || return 2
    profile_endpoint "$addr" || { err "Invalid SOCKS5 endpoint"; return 1; }
    user="$(ask "$(profile_text '用户名（无认证留空）' 'Username (blank for no auth)')")"
    if [[ -n "$user" ]]; then
        password="$(profile_secret "$(profile_text 'SOCKS5 密码' 'SOCKS5 password')")" || return 1
        [[ -n "$password" ]] || return 1
    fi
    native_start 8444 "$host" "$addr" "$user" "$password"
}

profile_relay() {
    local addr uuid
    [[ ! -e "$XHY_NODES/relay.env" ]] || return 3
    addr="$(ask "$(profile_text 'TikTok 明文中继，限可信链路。落地 IP:端口（回车跳过）' 'TikTok relay over trusted plaintext link. IP:PORT (Enter to skip)')")"
    [[ -n "$addr" ]] || return 2
    profile_endpoint "$addr" || { err "Invalid relay endpoint"; return 1; }
    uuid="$(profile_secret "$(profile_text '落地端 UUID' 'Relay UUID')")" || return 1
    [[ "$uuid" =~ ^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$ ]] || { err "Invalid UUID"; return 1; }
    relay_entry --to "$addr" --uuid "$uuid" --categories tiktok --no-domains \
        --no-geoip-us --fallback on --fallback-tag block --tfo on >/dev/null || return 1
}

profile_warp() {
    if [[ -e "$XHY_NODES/warp.env" ]]; then
        warp_env_load || return 3
        if ! warp_proxy_up; then
            [[ -s "$(warp_conf_path)" ]] && warp_service_install && warp_service_restart || return 1
        fi
        [[ -n "$(warp_egress_ip "$WARP_PORT")" ]] || return 1
        if ! grep -Fq "\"tag\":\"$WARP_TAG\"" "$XHY_ETC/config.json"; then
            warp_reapply_render || return 1
        fi
        return 3
    fi
    if [[ ! -d "$WARP_DIR" ]] && { warp_svc_installed || [[ -e "$WARP_BIN" ]]; }; then
        warn "Existing wireproxy / WARP service"
        return 3
    fi
    local reply
    IFS= read -r -p "$(profile_text '启用 WARP 并同意 Cloudflare 服务条款（wgcf --accept-tos）？' 'Enable WARP and accept Cloudflare terms (wgcf --accept-tos)?') [Y/n] " reply || return 2
    case "${reply,,}" in ""|y|yes) ;; *) return 2 ;; esac
    mkdir -p "$WARP_DIR" || return 1
    warp_cmd_on || return 1
}

profile_reality() {
    if node_exists reality 443; then
        svc_active "$SVC_XRAY" && port_busy 443 || return 1
        return 3
    fi
    if port_busy 443; then err "TCP/443 already in use"; return 1; fi
    node_add reality 443 --host "$1" --tfo off >/dev/null || return 1
    local i
    for i in 1 2 3 4 5; do
        if svc_active "$SVC_XRAY" && port_busy 443; then return 0; fi
        sleep 1
    done
    return 1
}

# Collect outcomes without leaking node links or upstream credentials.
profile_step() {
    local label="$1" status=0
    shift
    info "$label"
    ( "$@" ) || status=$?
    case "$status" in
        0) label+="  $(profile_text '已就绪' 'ready')" ;;
        2) label+="  $(profile_text '已跳过' 'skipped')" ;;
        3) label+="  $(profile_text '保留原配置' 'kept existing configuration')" ;;
        *) label+="  $(profile_text '失败' 'failed')"; failed=1 ;;
    esac
    results+=("$label")
}

cmd_profile() (
    set +x
    umask 077
    local host failed=0
    local -a results=()
    [[ -n "$(state_get INSTALLED '')" ]] || { err "Run xhy install first"; return 1; }
    host="$(ask "$(profile_text '客户端连接地址（公网 IP 或域名）' 'Public server IP or hostname')" "$(public_ip || true)")"
    relay_valid_host "$host" || { err "Invalid server address"; return 1; }
    profile_step "REALITY TCP/443" profile_reality "$host"
    profile_step "Hy2 UDP/8443" native_start 8443 "$host"
    profile_step "Hy2 UDP/8444 (SOCKS5)" profile_residential "$host"
    profile_step "WARP (x.ai, grok.com)" profile_warp
    profile_step "TikTok relay" profile_relay
    profile_firewall || { err "xhy firewall"; failed=1; }
    printf '\n%s\n' "$(profile_text '安装结果' 'Installation results')"
    printf '  %s\n' "${results[@]}"
    warp_say info '用 xhy link 查看链接，xhy profile 补装。请另行检查云安全组及上游连通性。' \
        'Use xhy link for links or xhy profile to retry. Check cloud firewall and upstream connectivity separately.'
    return "$failed"
)
