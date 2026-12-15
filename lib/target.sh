#!/usr/bin/env bash
# xray-hy / REALITY camouflage site selection and live validation.

TARGETS_FILE="${XHY_SCRIPT_DIR:-$XHY_HOME}/conf/targets.tsv"

# 单文件发布没有 conf/ 目录：数据内嵌在脚本里，首次用到时落盘。
# 落盘的好处是管理员仍可直接编辑该文件增删候选，行为与仓库内一致。
targets_ensure() {
    [[ -s "$TARGETS_FILE" ]] && return 0
    mkdir -p "$(dirname "$TARGETS_FILE")" 2>/dev/null || return 1
    targets_tsv >"$TARGETS_FILE" || return 1
    chmod 0644 "$TARGETS_FILE" 2>/dev/null || true
}

# 仓库内运行时的占位实现；build.sh 会用 conf/targets.tsv 的内嵌副本覆盖它。
targets_tsv() {
    die "缺少伪装站数据文件 $TARGETS_FILE（仓库内请保留 conf/targets.tsv）"
}

target_rows() {
    # 查询命令在新装前也可直接读内嵌表，不创建运行目录。
    if [[ ! -s "$TARGETS_FILE" ]]; then
        targets_tsv | grep -vE '^[[:space:]]*(#|$)'
        return
    fi
    [[ -r "$TARGETS_FILE" ]] || die "找不到伪装站数据文件: $TARGETS_FILE"
    # Strip any UTF-8 BOM *before* filtering: a BOM keeps the leading "#" from
    # matching the comment filter, and the header line would then be listed as a
    # region by `xhy target` and parsed as a data row.
    tr -d '\357\273\277' <"$TARGETS_FILE" | grep -vE '^[[:space:]]*(#|$)' || true
}

target_list_regions() {
    target_rows | cut -d'|' -f1 | sort -u | tr '\n' ' '
}

# 是不是 IPv4 字面量。用于区分「dest 写源站 IP」和「dest 写域名」。
# 只认 v4：v6 目标在 REALITY 里罕见，且 "2001:db8::1:443" 的端口切分会误判，
# 与其悄悄给出错误结果，不如明确不支持。
is_ip_literal() {
    [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]
}

# 概念说明：target/dest、SNI、serverNames 三个词最容易被混用。
target_help() {
    xhy_t <<'EOF'
  ---- REALITY 名词（这几个词经常被混着说）----
  target / dest  服务端主动去连的「目的地址」，形如 IP:端口 或 域名:端口。
                 REALITY 把未通过认证的探测流量原样转发过去，所以它必须是一个
                 真实存在、长期稳定的 HTTPS 站点 —— 这就是「伪装站」。
  SNI            客户端 TLS 握手时明文声明的域名（ClientHello.server_name）。
                 服务端按 SNI 选证书；REALITY 也拿它判断「像不像正常访问」。
  serverNames    Xray 配置字段，= 允许的 SNI 白名单，一般写一个域名。
                 它必须被 target 的证书覆盖，否则回落握手证书对不上，一眼假。

  优先使用自己管理的 HTTPS 站点。与 REALITY 同机时请使用独立端口，避免回环。
  xhy scan 只复核本机目标和地区名单，不扫描网段。

  ---- TFO 与伪装站 ----
  TFO（TCP Fast Open）是 TCP 层的 0-RTT 特性。Xray 的 tcpFastOpen 实测确实
  生效，但我们只在伪装站也支持时才开（xhy add reality 默认 --tfo auto）：
  目标不支持却开，探测者发一个带 cookiereq 的 SYN 就会看到我们回了
  tfo cookie、真实站点没回，一眼可区分。--tfo on / off 可强制覆盖。
  菜单 1 / 2 的地域名单也可选择「只要 TFO」：逐站实测，不支持的不兜底；
  该选择会保存，之后新建节点继续沿用。大网站不等于支持 TFO，以实测为准。
EOF
}

# 一次直连同时检查实际目标、SNI 证书、TLS 版本和 H2，避免两个请求命中不同主机。
# 返回成功时 TARGET_TLS_MS 供地区名单排序。响应头只能提示 CDN，不能证明是源站。
target_validate() {
    local target="$1" host="${1%%:*}" port=443 sni="${2:-${1%%:*}}" hdr elapsed
    TARGET_TLS_MS=""
    [[ "$target" == *:* ]] && port="${target#*:}"
    if [[ ! "$host" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ || ! "$port" =~ ^[1-9][0-9]{0,4}$ ]] || ! valid_port "$port"; then
        warn "Invalid target: $target"; return 1
    fi
    if [[ ! "$sni" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || is_ip_literal "$sni"; then
        warn "Invalid SNI: $sni"; return 1
    fi
    if ! hdr="$(curl -q --noproxy '*' -sSI --tlsv1.3 --tls-max 1.3 --http2 \
            --connect-timeout 4 -m 8 --connect-to "$sni:$port:$host:$port" \
            -w '%{time_appconnect}' "https://$sni:$port/" 2>/dev/null)"; then
        warn "$target ($sni): TLS 1.3 / HTTPS failed"; return 1
    fi
    elapsed="${hdr##*$'\n'}"
    hdr="${hdr//$'\r'/}"
    if ! grep -qE '^HTTP/2 2[0-9]{2}( |$)' <<<"$hdr" || grep -qi '^location:' <<<"$hdr"; then
        warn "$target ($sni): HTTP/2 2xx required, no redirects"; return 1
    fi
    if grep -qiE '^(cf-ray|cf-cache-status|x-cache|via|x-amz-cf-id|x-akamai[^:]*|akamai-grn|x-served-by):|^server:.*(cloudflare|akamai|cloudfront|fastly)' <<<"$hdr"; then
        warn "$target ($sni): CDN header"; return 1
    fi
    [[ "$elapsed" =~ ^[0-9]+[.][0-9]+$ ]] || return 1
    TARGET_TLS_MS="$(LC_ALL=C awk -v t="$elapsed" 'BEGIN {printf "%.0f", t*1000}')"
    ok "$target ($sni): TLS 1.3 / H2 / 2xx / ${TARGET_TLS_MS} ms"
}

# 只读取校验所需字段，避免将私钥、密码带到调试输出。
current_targets() {
    local f
    while IFS= read -r f; do
        awk -F= '
            $1=="SECURITY" {sec=$2}
            $1=="TARGET" {target=$2}
            $1=="SNI" {sni=$2}
            END {
                gsub(/"/,"",sec); gsub(/"/,"",target); gsub(/"/,"",sni)
                if (sec=="reality") print target, sni, "current"
            }' "$f"
    done < <(node_env_files)
}

target_check_current() {
    local tgt sni label count=0 rc=0
    while read -r tgt sni label; do
        count=$((count+1))
        if [[ "$label" != current ]] || ! target_validate "$tgt" "$sni"; then rc=1; fi
    done < <(current_targets)
    (( count )) || { warn "No REALITY nodes"; return 1; }
    return "$rc"
}

target_region() { state_get TARGET_REGION "auto"; }

# 固定站点优先，失效时停止，避免静默改变客户端 SNI。
pick_target() {
    local require="${1:-$(state_get TARGET_REQUIRE_TFO 0)}" tgt sni
    tgt="$(state_get TARGET_CUSTOM '')"
    if [[ -n "$tgt" ]]; then
        [[ "$tgt" == *:* ]] || tgt="$tgt:443"
        sni="$(state_get TARGET_SNI '')"
        sni="${sni:-${tgt%%:*}}"
        target_validate "$tgt" "$sni" >&2 || return 1
        printf '%s %s custom\n' "$tgt" "$sni"
        return 0
    fi
    scanner_pick "$require"
}

# 菜单 1 / 2 共用的地域选站流程。TFO 选择随结果保存，之后新建节点仍沿用，
# 避免菜单里选中了 TFO 站，真正建节点时却又按质量选到别的站。
target_region_pick_flow() {
    local require=0 picked="" region="${1:-$(target_region)}"
    if confirm "是否只选支持 TFO 的伪装站？（不强制则按质量选）" "n"; then
        require=1
    fi
    if picked="$(scanner_pick "$require" first "$region")"; then
        state_set TARGET_REQUIRE_TFO "$require"
        printf '%s\n' "$picked"
        return 0
    fi
    if (( require == 1 )) && confirm "改为不强制 TFO、按质量重选？" "y"; then
        if picked="$(scanner_pick 0 first "$region")"; then
            state_set TARGET_REQUIRE_TFO 0
            printf '%s\n' "$picked"
            return 0
        fi
    fi
    return 1
}

target_show() {
    local t s
    t="$(state_get TARGET_CUSTOM '')"
    s="$(state_get TARGET_SNI '')"
    printf '地区     : %s (可选: %s)\n' "$(target_region)" "$(target_list_regions)"
    if [[ -n "$t" ]]; then
        printf '自定义   : %s  SNI=%s\n' "$t" "${s:-${t%%:*}}"
    else
        printf '自定义   : 未设置（使用地区自动匹配）\n'
        if [[ "$(state_get TARGET_REQUIRE_TFO 0)" == "1" ]]; then
            printf 'TFO 筛选 : 仅支持被动 TFO\n'
        else
            printf 'TFO 筛选 : 不强制（按质量选）\n'
        fi
    fi
}

# 「指定地区」不该让人背地区代码：列出序号 / 地区 / 国家 / 候选数 / 首个候选。
target_region_table() {
    target_rows | awk -F'|' '
        NF >= 4 && $1 != "" && $1 != "auto" {
            n[$1]++
            if (!($1 in first)) { first[$1] = $4; cc[$1] = $2 }
        }
        END { for (r in n) printf "%s|%s|%d|%s\n", r, cc[r], n[r], first[r] }
    ' | sort
}

# 仅在用户选定编号后才提供保存、替换选项。
target_scan_flow() {
    local require="${1:-0}" sp st ss
    sp="$(scanner_pick "$require" choose)" || return 1
    read -r st ss _ <<<"$sp"
    if confirm "固定为当前 target（新建节点直接使用）？" "n"; then
        state_set TARGET_CUSTOM "$st"; state_set TARGET_SNI "$ss"; state_set TARGET_REQUIRE_TFO 0
        ok "已固定 target=$st SNI=$ss"
    fi
    node_retarget_menu "$st" "$ss"
}

target_menu() {
    targets_ensure || return 1
    while true; do
        printf '\n'
        target_show
        xhy_t <<'EOF'
  1) 按地区自动匹配（按 VPS 出口国家）
  2) 指定地区（列出现有地区与候选数）
  3) 手动指定 target / SNI
  4) 清除自定义设置
  5) 校验指定域名或 IP+SNI
  6) 名词说明（target / dest / SNI / serverNames）
  7) 同地区候选（按握手耗时列出前 3 个，可选替换节点）
  0) 返回
EOF
        case "$(ask '选择' '0')" in
            1) if picked="$(target_region_pick_flow auto)"; then
                   state_del TARGET_CUSTOM; state_del TARGET_SNI; state_set TARGET_REGION auto
                   info "已设为自动匹配"
                   read -r pt ps pl <<<"$picked"
                   ok "当前 target: $pt SNI=$ps（来源 $pl）"
               fi ;;
            2) local -a regs=()
               local line idx=0 sel r c n t picked pt ps pl
               mapfile -t regs < <(target_region_table)
               if (( ${#regs[@]} == 0 )); then
                   err "伪装站数据文件里没有候选：$TARGETS_FILE"
                   continue
               fi
               printf '\n  %-3s %-8s %-6s %-6s %s\n' "#" "地区" "国家" "候选" "首个候选"
               printf '  %s\n' "----------------------------------------------------------------------"
               for line in "${regs[@]}"; do
                   idx=$((idx + 1))
                   IFS='|' read -r r c n t <<<"$line"
                   printf '  %-3s %-8s %-6s %-6s %s\n' "$idx" "$r" "${c:--}" "$n" "${t:--}"
               done
               printf '\n'
               sel="$(ask '选择地区编号（也可直接输入地区代码，回车取消）' '')"
               [[ -n "$sel" ]] || continue
               if [[ "$sel" =~ ^[0-9]+$ ]]; then
                   if (( sel < 1 || sel > ${#regs[@]} )); then
                       err "编号超出范围（1-${#regs[@]}）"; continue
                   fi
                   IFS='|' read -r r c n t <<<"${regs[$((sel - 1))]}"
               else
                   line="$(target_region_table | grep -m1 -F "${sel}|" || true)"
                   if [[ -z "$line" ]]; then
                       err "没有这个地区：$sel（可用：$(target_list_regions)）"; continue
                   fi
                   IFS='|' read -r r c n t <<<"$line"
               fi
               if picked="$(target_region_pick_flow "$r")"; then
                   state_del TARGET_CUSTOM; state_del TARGET_SNI; state_set TARGET_REGION "$r"
                   ok "地区已设为 $r（国家 ${c:--}，$n 个候选）"
                   read -r pt ps pl <<<"$picked"
                   ok "当前 target: $pt SNI=$ps（来源 $pl）"
                   if confirm "固定下来（新建节点直接用）？" "y"; then
                       state_set TARGET_CUSTOM "$pt"; state_set TARGET_SNI "$ps"
                       ok "已固定 target=$pt SNI=$ps"
                   fi
               fi ;;
            3) local h s
               xhy_t <<'EOF'
  输入格式（三种都行）：
    www.example.com                     域名，dest 与 SNI 相同
    1.2.3.4:443,sni=www.example.com     源站 IP + 域名 SNI（目标在 CDN 后时用这个）
    www.example.com:8443                非 443 端口
EOF
               h="$(ask 'target（输入 6 可看详细说明）')"
               [[ -n "$h" ]] || continue
               s="${h#*,sni=}"; [[ "$s" == "$h" ]] && s=""
               h="${h%%,*}"
               [[ "$h" == *:* ]] || h="${h}:443"
               if is_ip_literal "${h%%:*}" && [[ -z "$s" ]]; then
                   err "target 是 IP 时必须加 ,sni=域名（dest 用 IP、SNI 用域名，两者不能省）"
                   continue
               fi
               s="${s:-${h%%:*}}"
               target_validate "$h" "$s" || continue
               state_set TARGET_CUSTOM "$h"; state_set TARGET_SNI "$s"; state_set TARGET_REQUIRE_TFO 0
               ok "已固定 target=$h SNI=$s"
               node_retarget_menu "$h" "$s" ;;
            4) state_del TARGET_CUSTOM; state_del TARGET_SNI; state_del TARGET_REQUIRE_TFO; state_set TARGET_REGION auto; ok "已清除" ;;
            5) local v vs
               xhy_t <<'EOF'
  格式同选项 3：域名 / 域名:端口 / IP:端口,sni=域名
EOF
               v="$(ask '要校验的 target')"
               [[ -n "$v" ]] || continue
               vs="${v#*,sni=}"; [[ "$vs" == "$v" ]] && vs=""
               v="${v%%,*}"
               [[ "$v" == *:* ]] || v="${v}:443"
               if is_ip_literal "${v%%:*}" && [[ -z "$vs" ]]; then
                   err "校验 IP 时必须给 ,sni=域名"; continue
               fi
               vs="${vs:-${v%%:*}}"
               target_validate "$v" "$vs" && ok "校验通过" || warn "校验未完全通过（见上面每条原因）" ;;
            6) target_help; ask '按回车继续' '' ;;
            7) local req=0
               if confirm "是否只选支持 TFO 的伪装站？（不强制则按质量选）" "n"; then req=1; fi
               target_scan_flow "$req" || continue ;;
            0) return 0 ;;
        esac
    done
}

limit_fallback_json() {
    # Mitigation for the upstream REALITY warning: unauthenticated traffic is
    # forwarded to the target. Rate-limit that fallback path.
    # 这是配置片段，不是给人看的文本：保持 cat，别走语言过滤器。
    cat <<'EOF'
        "limitFallbackUpload":   { "afterBytes": 0, "bytesPerSec": 65536, "burstBytesPerSec": 131072 },
        "limitFallbackDownload": { "afterBytes": 0, "bytesPerSec": 65536, "burstBytesPerSec": 131072 },
EOF
}
