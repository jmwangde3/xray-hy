#!/usr/bin/env bash
# xray-hy / common helpers. Sourced by the entrypoint, never executed directly.

XHY_VERSION="${XHY_VERSION:-2.0.0}"
# 单文件发布时由 build.sh 写入真实构建号；仓库内运行就是 dev。
XHY_BUILD="${XHY_BUILD:-dev}"

# 单文件发布后，"脚本目录"只有两种含义：
#   已安装 -> 单文件本体直装到 /usr/local/bin/xhy（不再嵌套 /usr/local/lib/xray-hy + 软链）
#   仓库内 -> 仓库根（xhy 是开发入口，直接 source lib/）
# 数据目录（内嵌 conf/targets.tsv 落盘、tunnel-run 辅助脚本）仍在 /usr/local/lib/xray-hy，
# 与脚本本体解耦：用户敲的命令路径变浅，但数据落盘位置不变。
# 测试会显式给出 XHY_SCRIPT_DIR，因此这里全部用「已存在就不覆盖」的写法。
XHY_SCRIPT_DIR="${XHY_SCRIPT_DIR:-${XHY_APP_DIR:-/usr/local/lib/xray-hy}}"
XHY_APP_DIR="${XHY_APP_DIR:-$XHY_SCRIPT_DIR}"
XHY_SELF="${XHY_SELF:-/usr/local/bin/xhy}"
XHY_HOME="${XHY_HOME:-$XHY_APP_DIR}"
# 单文件发布物地址。prelude（单文件本体内）会给出同名变量；库层也留默认值，
# 这样 test/ 与仓库入口直接 source lib/ 时不会在 set -u 下炸掉。
XHY_INSTALL_URL="${XHY_INSTALL_URL:-https://github.com/jmwangde3/xray-hy/releases/latest/download/install.sh}"

# 命令入口自愈：旧版本把 /usr/local/bin/xhy 留成软链（指向已失效的本体或旧仓库）。
# 直装成文件前必须先摘掉软链，否则 install -m / mv 会顺着软链写进旧本体。
reconcile_bin() {
    local bindir="${XHY_BINDIR:-/usr/local/bin}"
    local target="$bindir/xhy"
    if [[ -L "$target" ]]; then
        local cur; cur="$(readlink "$target" 2>/dev/null || true)"
        info "命令入口是旧软链（$target -> $cur），改为直接安装单文件"
        rm -f "$target" || true
    fi
}

# 迁移清理：单文件改用 /usr/local/bin/xhy 后，旧位置 /usr/local/lib/xray-hy/xhy
# 成为孤儿。只删这份遗留脚本本体（数据目录里的 conf/、tunnel-run 不动）。
_cleanup_legacy_self() {
    local legacy="${XHY_LEGACY_SELF:-/usr/local/lib/xray-hy/xhy}"
    local self; self="$(readlink -f "$XHY_SELF" 2>/dev/null || printf '%s' "$XHY_SELF")"
    [[ "$legacy" == "$self" ]] && return 0
    [[ -e "$legacy" ]] || return 0
    [[ "$(head -c 256 "$legacy" 2>/dev/null || true)" == *"xray-hy"* ]] || return 0
    rm -f "$legacy" || true
}
XHY_ETC="${XHY_ETC:-/etc/xray-hy}"
XHY_CONFDIR="$XHY_ETC/confs"
XHY_NODES="$XHY_ETC/nodes"
XHY_STATE="$XHY_ETC/state.env"
XHY_BACKUP="$XHY_ETC/backups"
XHY_SNAPSHOTS="$XHY_ETC/snapshots"
XHY_CERTS="$XHY_ETC/certs"
XHY_LOGDIR="${XHY_LOGDIR:-/var/log/xray-hy}"

XRAY_BIN="${XRAY_BIN:-/usr/local/bin/xray}"
XRAY_ASSET="${XRAY_ASSET:-/usr/local/share/xray}"
CF_BIN="${CF_BIN:-/usr/local/bin/cloudflared}"

# Two upstream boundaries pull in opposite directions:
#   >= v26.9.8    REALITY server requires X25519MLKEM768 in the ClientHello.
#                 sing-box / mihomo uTLS cannot send it, so those clients fail
#                 with "reality verification failed" (SagerNet/sing-box#4520).
#   >= v26.10.31  Xray disables MPTCP by default (XTLS#7291 / CVE-2026-98432,
#                 CVSS 9.8): Go 1.24+ otherwise exposes a remotely root-able
#                 MPTCP listener.
# We pin v26.3.27 by default for client compatibility and mitigate the MPTCP
# exposure at the kernel level with net.mptcp.enabled=0 (hardening.sh).
XHY_PINNED_VERSION="v26.3.27"
XHY_PQ_BREAK_VERSION="v26.9.8"
XHY_MPTCP_FIXED_VERSION="v26.10.31"
XHY_RELEASE_DL="https://github.com/XTLS/Xray-core/releases/download"
XHY_RELEASE_API="https://api.github.com/repos/XTLS/Xray-core/releases"
XHY_CF_DL="https://github.com/cloudflare/cloudflared/releases/latest/download"

if [[ -t 1 ]]; then
    C_RESET=$'\033[0m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'; C_DIM=$'\033[2m'
else
    C_RESET=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_DIM=""
fi

log()   { printf '%s\n' "$*"; }
info()  { printf '%s[*]%s %s\n' "$C_BLUE" "$C_RESET" "$*"; }
ok()    { printf '%s[ok]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn()  { printf '%s[!]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
err()   { printf '%s[x]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
die()   { err "$*"; exit 1; }
debug() { [[ "${XHY_DEBUG:-0}" == "1" ]] && printf '%s[dbg]%s %s\n' "$C_DIM" "$C_RESET" "$*" >&2; return 0; }

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# Progress banner. Every slow step must announce itself: a stalled download or
# package install with no output is indistinguishable from a hung script, and
# that is the single most common "the script does nothing" report.
stage() { printf '\n%s==> [%s/%s]%s %s\n' "$C_BLUE" "$1" "$2" "$C_RESET" "$3"; }

need_root() {
    [[ "$(id -u)" -eq 0 ]] || die "需要 root 权限运行，请使用 sudo 或切换到 root。"
}

# Read a single line from stdin with an optional default and 60s timeout.
# read -p 的提示不走 printf 过滤器，必须在这里显式过一遍 xhy_t，否则英文模式下
# 所有交互提问依旧是中文方块。返回值用 builtin printf 输出，避免被过滤器碰。
ask() {
    local prompt="$1" default="${2:-}" reply="" p
    if [[ -n "$default" ]]; then
        p="$prompt [$default]: "
    else
        p="$prompt: "
    fi
    if declare -F xhy_t >/dev/null 2>&1; then p="$(xhy_t "$p")"; fi
    read -r -t 60 -p "$p" reply || reply=""
    builtin printf '%s' "${reply:-$default}"
}

confirm() {
    local prompt="$1" default="${2:-n}" reply
    reply="$(ask "$prompt (y/n)" "$default")"
    [[ "${reply,,}" == "y" || "${reply,,}" == "yes" ]]
}

init_dirs() {
    mkdir -p "$XHY_ETC" "$XHY_CONFDIR" "$XHY_LOGDIR" "$XHY_BACKUP" "$XHY_NODES" "$XHY_SNAPSHOTS" "$XHY_CERTS" || return 1
    chmod 0755 "$XHY_ETC" "$XHY_LOGDIR" 2>/dev/null || true
    chmod 0700 "$XHY_NODES" "$XHY_SNAPSHOTS" "$XHY_CERTS" "$XHY_CONFDIR" "$XHY_BACKUP" 2>/dev/null || true
    [[ -f "$XHY_STATE" ]] || : >"$XHY_STATE" || return 1
    chmod 0600 "$XHY_STATE" 2>/dev/null || true
}

# Serialize every config-mutating command. Without this, two concurrent `xhy`
# invocations can interleave fragment writes and silently lose a node.
# Idea borrowed from 0xdabiaoge/singbox-lite's cross-script shared lock.
XHY_LOCK_MODE=""
acquire_lock() {
    local i
    init_dirs
    if have_cmd flock; then
        exec 9>"$XHY_ETC/.lock"
        for ((i = 0; i < 15; i++)); do
            if flock -n 9 2>/dev/null; then XHY_LOCK_MODE="flock"; return 0; fi
            if (( i == 0 )); then
                info "另一个 xhy 实例正持有配置锁，等待最多 15 秒..."
            fi
            sleep 1
        done
        die "另一个 xhy 实例正在修改配置（锁: $XHY_ETC/.lock）。先确认它已退出：ps w | grep -c '[x]hy'"
    fi
    for ((i = 0; i < 15; i++)); do
        if mkdir "$XHY_ETC/.lock.d" 2>/dev/null; then XHY_LOCK_MODE="dir"; return 0; fi
        if (( i == 0 )); then
            info "另一个 xhy 实例正持有目录锁，等待最多 15 秒..."
        fi
        sleep 1
    done
    die "无法取得配置锁，若确认无其它实例请删除 $XHY_ETC/.lock.d"
}

release_lock() {
    if [[ "${XHY_LOCK_MODE:-}" == "dir" ]]; then
        rmdir "$XHY_ETC/.lock.d" 2>/dev/null || true
    fi
    XHY_LOCK_MODE=""
}

# Atomic write from stdin: printf '%s' "$content" | atomic_write <path> <mode>
atomic_write() {
    local dest="$1" mode="${2:-0644}" tmp
    tmp="$(mktemp "${dest}.tmp.XXXXXX")" || return 1
    if ! cat >"$tmp"; then rm -f "$tmp" || true; return 1; fi
    if ! chmod "$mode" "$tmp" || ! mv -f "$tmp" "$dest"; then
        rm -f "$tmp" || true
        return 1
    fi
    return 0
}

# 根分区剩余 MB。df -Pm 是 POSIX 格式，BusyBox 也支持；-m 直接给 MB，
# 免得自己拿 1K 块换算。取不到时返回 0（调用方按"没空间"处理更安全）。
# 11-07 事故当晚手工装的清理钩子。路径做成变量，测试才能指到临时目录。
# Preserve only managed configuration, excluding locks and historical backups.
# The subshell exit trap also handles die/exit in a callback.
config_transaction() {
    if [[ "${XHY_TX_ACTIVE:-0}" == 1 ]]; then
        # Nested mutations share the outer transaction's restart flag.
        "$@"
    else
        _config_transaction "$@"
    fi
}

_config_transaction() (
    need_root
    init_dirs || return 1
    # 离线测试加速（双闸门：只有测试夹具 + 本机 MSYS/CYGWIN 才生效）。
    # 每次事务都要 mktemp -d + cp -a 8 项 + 两轮 rm -rf，在 Windows 文件系统
    # 上是秒级；relay-test 里几十次调用会把全套回归从秒级拖到 5 分钟以上。
    # 生产与 Linux CI 永不走这条分支；reliability-test.sh 显式关掉它以保留
    # 真实回滚覆盖。跳过快照时也不做回滚 trap —— 没有快照就没有可恢复的东西，
    # 强行执行恢复分支反而会删掉现存配置。
    if [[ "${XHY_TEST_MODE:-0}" == 1 && "${XHY_TX_SKIP_SNAPSHOT:-0}" == 1 ]]; then
        XHY_TX_ACTIVE=1 XHY_TX_RESTARTED=0
        "$@"
        return $?
    fi
    _xhy_tx_files=(confs nodes certs state.env config.json tunnel.token target.env scan-cache.tsv)
    _xhy_tx_dir="$(mktemp -d "$XHY_ETC/.transaction.XXXXXX")" || return 1
    trap 'rm -rf "$_xhy_tx_dir"' EXIT
    for _xhy_tx_file in "${_xhy_tx_files[@]}"; do
        [[ -e "$XHY_ETC/$_xhy_tx_file" ]] || continue
        cp -a "$XHY_ETC/$_xhy_tx_file" "$_xhy_tx_dir/" || return 1
    done
    XHY_TX_ACTIVE=1 XHY_TX_RESTARTED=0
    trap '
        _xhy_tx_rc=$?
        if (( _xhy_tx_rc != 0 )); then
            _xhy_tx_failed=0
            for _xhy_tx_file in "${_xhy_tx_files[@]}"; do
                # Leave an unchanged config file in place, including its inode.
                if [[ "$_xhy_tx_file" == config.json && -f "$_xhy_tx_dir/$_xhy_tx_file" ]] &&
                    cmp -s "$_xhy_tx_dir/$_xhy_tx_file" "$XHY_ETC/$_xhy_tx_file"; then continue; fi
                rm -rf "$XHY_ETC/$_xhy_tx_file" || { _xhy_tx_failed=1; continue; }
                if [[ -e "$_xhy_tx_dir/$_xhy_tx_file" ]]; then
                    mv -f "$_xhy_tx_dir/$_xhy_tx_file" "$XHY_ETC/" || _xhy_tx_failed=1
                fi
            done
            if (( ! _xhy_tx_failed && XHY_TX_RESTARTED )) && [[ -s "$XHY_ETC/config.json" ]]; then
                svc_restart "$SVC_XRAY" || warn "原配置已恢复，但 Xray 重启失败"
            fi
            if (( _xhy_tx_failed )); then
                err "自动回滚未完成，备份保留在 $_xhy_tx_dir"
                exit "$_xhy_tx_rc"
            fi
        fi
        rm -rf "$_xhy_tx_dir"
        exit "$_xhy_tx_rc"
    ' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    "$@"
)

legacy_prune_hook() {
    printf '%s/xhy-backup-prune' "${XHY_PERIODIC_DIR:-/etc/periodic/daily}"
}

disk_free_mb() {
    local p="${1:-$XHY_ETC}" v
    v="$(df -Pm "$p" 2>/dev/null | awk 'NR==2 {print $4; exit}')"
    # 路径不存在 / df 不支持 -m 时都会得到空串；调用方按 0 处理更安全。
    [[ "$v" =~ ^[0-9]+$ ]] || v=0
    printf '%s' "$v"
}

# 单个文件/目录占用的 KB（du -k 是 POSIX，BusyBox 支持）。取不到给 0。
# 为什么不拿 `df` 前后相减算释放量：df 的粒度是 1 MB，删一堆零字节残留文件
# 会显示「释放 0 MB」，看起来像没删掉 —— 这正是 v1.6.2 要修掉的误导。
file_kb() {
    local k
    k="$(du -sk "$1" 2>/dev/null | awk 'NR==1 {print $1+0; exit}' || true)"
    [[ "$k" =~ ^[0-9]+$ ]] || k=0
    printf '%s' "$k"
}

# KB → 人读字符串（小于 1024 给 KB，否则 MB 带一位小数）。纯 shell，不依赖 bc。
human_kb() {
    local k="${1:-0}"
    [[ "$k" =~ ^[0-9]+$ ]] || k=0
    if (( k >= 1024 )); then
        printf '%d.%d MB' $(( k / 1024 )) $(( (k % 1024) * 10 / 1024 ))
    else
        printf '%d KB' "$k"
    fi
}

# 写盘前的空间闸门。need_mb = 这次操作还要占多少，不是「剩多少才好」。
# 与 v1.6.1 的 `if free < 120 then 跳过备份 else 备份` 是完全不同的语义：
# 那种写法在余量为 0 时是「跳过保险，继续写」—— 47.88.102.45 上就是这么把
# /usr/local/bin/xray 写成 11 MB 半截文件的。这里不足就直接返回非零。
disk_need() {
    local need="${1:-0}" what="${2:-当前操作}" have
    have="$(disk_free_mb "$XHY_ETC")"
    (( have >= need )) && return 0
    err "根分区余量 ${have} MB，${what} 至少需要 ${need} MB"
    err "先清理：xhy clean all     然后 df -h / 确认余量"
    return 1
}

# 可重新下载 / 可再生的文件不进备份目录：xray 核心 + geoip 16.5 MB +
# geosite 11.4 MB ≈ 60 MB（Loyalsoldier 默认源实测，v1.14.x），在 427 MB
# 根分区上备份几次就是灾难，而它们一条命令就能重新拉回来。
backup_is_redownloadable() {
    case "$(basename "$1")" in
        xray|xray.new|geoip.dat|geosite.dat|geoip.dat.new|geosite.dat.new) return 0 ;;
        *) return 1 ;;
    esac
}

# 只备份配置类文件。可重下的大件直接跳过并说明省了多少 —— 备份目录的职责是
# 「丢了要重新想一遍」的东西（config.json / nodes / certs / state.env），不是镜像站。
backup_file() {
    local f="$1" base keep="${XHY_BACKUP_KEEP:-2}" n=0
    [[ -f "$f" ]] || return 0
    if backup_is_redownloadable "$f"; then
        info "不备份 $(basename "$f")（可重新下载，省 $(human_kb "$(file_kb "$f")")）"
        return 0
    fi
    mkdir -p "$XHY_BACKUP"
    base="$(basename "$f")"
    cp -a "$f" "$XHY_BACKUP/$base.$(date +%Y%m%d%H%M%S).bak" || return 1
    # 写完就裁：同名只留最新 N 份。备份该在写入时收敛，而不是等 xhy clean 收拾。
    while IFS= read -r old; do
        n=$(( n + 1 ))
        (( n > keep )) && rm -f "$old"
    done < <(ls -1t "$XHY_BACKUP/$base."*.bak 2>/dev/null || true)
    return 0
}

state_get() {
    local key="$1" default="${2:-}" val=""
    if [[ -f "$XHY_STATE" ]]; then
        val="$(grep -m1 "^${key}=" "$XHY_STATE" 2>/dev/null | cut -d= -f2- || true)"
    fi
    printf '%s' "${val:-$default}"
}

state_set() {
    local key="$1" value="$2"
    init_dirs || return 1
    {
        grep -v "^${key}=" "$XHY_STATE" || [[ $? == 1 ]] || return 1
        printf '%s=%s\n' "$key" "$value"
    } | atomic_write "$XHY_STATE" 0600
}

state_del() {
    local key="$1"
    [[ -f "$XHY_STATE" ]] || return 0
    { grep -v "^${key}=" "$XHY_STATE" || [[ $? == 1 ]]; } |
        atomic_write "$XHY_STATE" 0600
}

rand_hex() {
    local n="${1:-8}"
    if [[ -r /dev/urandom ]]; then
        head -c 64 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-"$n"
    else
        openssl rand -hex 32 | cut -c1-"$n"
    fi
}

rand_path() { printf '/%s' "$(rand_hex 16)"; }

uuid_gen() {
    if [[ -x "$XRAY_BIN" ]]; then
        "$XRAY_BIN" uuid 2>/dev/null | tr -d '\r' | head -1
    else
        cat /proc/sys/kernel/random/uuid
    fi
}

url_encode() {
    local s="$1" out="" i c o
    for ((i = 0; i < ${#s}; i++)); do
        c="${s:i:1}"
        case "$c" in
            [a-zA-Z0-9._~-]) out+="$c" ;;
            *) printf -v o '%%%02X' "'$c"; out+="$o" ;;
        esac
    done
    printf '%s' "$out"
}

json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\r/\\r/g' -e 's/\n/\\n/g'
}

valid_port() {
    [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= 65535 ))
}

port_busy() {
    local p="$1" flag=t
    [[ "${2:-tcp}" == udp ]] && flag=u
    # ss -t/-u 不带协议列，netstat 带协议列，两者本地地址都在第 4 列。
    if have_cmd ss; then
        ss -H "-l${flag}n" 2>/dev/null
    elif have_cmd netstat; then
        netstat "-l${flag}n" 2>/dev/null
    else
        return 1
    fi | awk -v p="$p" '$4 ~ ("[:.]" p "$") { busy=1 } END { exit !busy }'
}

public_ip() {
    local ip=""
    ip="$(curl -fsS -m 8 -4 https://api.ipify.org 2>/dev/null || true)"
    [[ -z "$ip" ]] && ip="$(curl -fsS -m 8 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p' | head -1 || true)"
    printf '%s' "${ip:-$(hostname -I 2>/dev/null | awk '{print $1}')}"
}

# IPv6 出口。结果缓存在 XHY_IP6_CACHE（含空值）：无 v6 的机器上每次调用都要
# 等一次完整超时，而 link/check 会多次调用。无 v6 路由时 curl -6 立即报
# "Network unreachable"，所以首次探测在有路由的机器上也是快的。
public_ip6() {
    if [[ -n "${XHY_IP6_CACHE+x}" ]]; then printf '%s' "$XHY_IP6_CACHE"; return 0; fi
    local ip=""
    ip="$(curl -fsS -m 5 -6 https://api64.ipify.org 2>/dev/null || true)"
    [[ -z "$ip" ]] && ip="$(curl -fsS -m 5 -6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p' | head -1 || true)"
    XHY_IP6_CACHE="$ip"
    printf '%s' "$ip"
}

public_country() {
    local cc=""
    cc="$(curl -fsS -m 8 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | sed -n 's/^loc=//p' | head -1 || true)"
    [[ -z "$cc" ]] && cc="$(curl -fsS -m 8 "https://ipapi.co/country" 2>/dev/null | tr -d '\r\n' | head -c 2 || true)"
    printf '%s' "${cc^^}"
}

# Fetch with retries. Never pipes remote content into a shell.
# --speed-time/--speed-limit turn a stalled connection into a fast failure:
# without them a blackholed route just sits there for the full timeout and the
# caller looks hung. Exit codes are translated so the report is actionable.
fetch() {
    local url="$1" dest="$2" rc=0
    debug "fetch $url"
    curl -fL --retry 2 --retry-delay 2 --connect-timeout 10 \
        --speed-time 30 --speed-limit 1024 -m 300 -sS "$url" -o "$dest" || rc=$?
    if (( rc != 0 )); then
        err "下载失败 (curl 退出码 $rc): $url"
        case "$rc" in
            6)      err "  6  = 域名解析失败 → 检查 /etc/resolv.conf、DNS、IPv6" ;;
            7)      err "  7  = 连不上主机 → 出网被拦 / 端口被封 / 只解析到不可用地址" ;;
            28)     err "  28 = 超时或速度过低 → 线路不通；先 curl -I <url> 验证" ;;
            22)     err "  22 = HTTP 4xx/5xx → 版本号或路径不存在（404），或私有仓库未授权" ;;
            35|60)  err "  $rc = TLS 握手/证书问题 → 装 ca-certificates、校准时间" ;;
        esac
        return "$rc"
    fi
    return 0
}

sha256_file() {
    if have_cmd sha256sum; then
        sha256sum "$1" | awk '{print $1}'
    elif have_cmd openssl; then
        openssl dgst -sha256 "$1" | awk '{print $NF}'
    else
        die "缺少 sha256sum / openssl，无法校验下载内容"
    fi
}

# Force-verified download of an Xray release archive.
# Xray publishes <asset>.dgst files containing the SHA-256 of each archive.
verify_release_digest() {
    local dgst="$1" archive="$2" expected actual
    expected="$(grep -Eio 'SHA2?-?256[^A-Za-z0-9]*=?[[:space:]]*[0-9a-fA-F]{64}' "$dgst" 2>/dev/null \
        | grep -Eio '[0-9a-fA-F]{64}' | head -1 | tr 'A-F' 'a-f' || true)"
    [[ -n "$expected" ]] || { err "无法从 .dgst 解析 SHA-256，拒绝继续。"; return 1; }
    actual="$(sha256_file "$archive" | tr 'A-F' 'a-f')"
    if [[ "$expected" != "$actual" ]]; then
        err "SHA-256 校验失败：期望 $expected，实际 $actual"
        return 1
    fi
    ok "SHA-256 校验通过 (${actual:0:16}...)"
}
