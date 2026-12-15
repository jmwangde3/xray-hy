#!/usr/bin/env bash
# 只复核本机目标和地区列表。伪装站不承载正常代理流量，握手耗时只作同类比较。
# 不把 TFO 能力纳入打分。显式要求 TFO 时才过滤。
region_candidates() {
    local region cc=""
    region="${1:-$(target_region)}"
    if [[ "$region" == auto ]]; then
        current_targets
        cc="$(public_country)"
        [[ "$cc" =~ ^[A-Z]{2}$ && "$cc" != XX ]] || return 1
    fi
    target_rows | awk -F'|' -v r="$region" -v c="$cc" '
        $1 != "auto" && (r == "auto" ? toupper($2)==c : $1==r) && $4 != "" {
            if ($4 !~ /:/) $4=$4 ":443"
            if (!$5) { $5=$4; sub(/:.*/, "", $5) }
            print $4, $5, $3
        }'
}

# stdout 只写可解析的数据。显示和选择均不修改节点、偏好和缓存。
scanner_rank() {
    local require="${1:-0}" tgt sni label TARGET_TLS_MS=0
    if [[ "$require" == 1 ]] && ! tfo_probe_ready; then
        warn "本机不具备被动 TFO 探测能力：$(tfo_probe_blocker)"
        return 1
    fi
    while read -r tgt sni label; do
        [[ -n "$tgt" ]] || continue
        target_validate "$tgt" "$sni" >/dev/null || continue
        if [[ "$require" == 1 ]] && ! target_tfo_detect "${tgt%%:*}" "${tgt##*:}" "$sni"; then
            continue
        fi
        printf '%s %s %s %s\n' "$TARGET_TLS_MS" "$tgt" "$sni" "$label"
    done < <(region_candidates "${2:-}" | awk 'NF>=3 && !seen[$1 SUBSEP $2]++') | LC_ALL=C sort -snk1,1 | sed -n '1,3p'
}

scanner_pick() {
    local require="${1:-0}" action="${2:-first}" row ms tgt sni label pick=1
    local -a rows=()
    mapfile -t rows < <(scanner_rank "$require" "${3:-}")
    if (( ${#rows[@]} == 0 )); then
        if [[ "$require" == 1 ]]; then warn "地域名单里没有通过校验且支持被动 TFO 的站点。"; fi
        warn "没有可用候选，请用 xhy target 指定地区或自有站点"
        return 1
    fi
    if [[ "$action" != first ]]; then
        local i=0
        for row in "${rows[@]}"; do
            read -r ms tgt sni label <<<"$row"
            i=$((i+1))
            printf '%d) %s ms  target=%s  SNI=%s  (%s)\n' "$i" "$ms" "$tgt" "$sni" "$label"
        done >&2
        [[ "$action" == list ]] && return 0
        pick="$(ask '选择编号（回车取消）' '')"
        [[ "$pick" =~ ^[1-3]$ ]] && (( pick <= ${#rows[@]} )) || return 1
    fi
    read -r ms tgt sni label <<<"${rows[pick-1]}"
    printf '%s %s %s\n' "$tgt" "$sni" "$label"
}
