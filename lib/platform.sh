#!/usr/bin/env bash
# xray-hy / distribution, init system and architecture detection.

XHY_DISTRO="unknown"
XHY_DISTRO_VER=""
XHY_INIT="unknown"
XHY_PKG="unknown"
XHY_ARCH=""
XHY_SSH_PORT="22"

detect_platform() {
    local id="" arch=""
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        id="${ID:-unknown}"
        XHY_DISTRO_VER="${VERSION_ID:-}"
    fi
    case "$id" in
        debian|ubuntu|devuan|linuxmint|raspbian|pop)
            XHY_DISTRO="debian"; XHY_PKG="apt" ;;
        alpine)
            XHY_DISTRO="alpine"; XHY_PKG="apk" ;;
        centos|rhel|rocky|almalinux|fedora)
            XHY_DISTRO="rhel"; XHY_PKG="dnf" ;;
        *)
            if have_cmd apt-get;      then XHY_DISTRO="debian"; XHY_PKG="apt"
            elif have_cmd apk;        then XHY_DISTRO="alpine"; XHY_PKG="apk"
            elif have_cmd dnf;        then XHY_DISTRO="rhel";   XHY_PKG="dnf"
            elif have_cmd yum;        then XHY_DISTRO="rhel";   XHY_PKG="yum"
            else die "未识别的发行版 ($id)，仅支持 Debian/Ubuntu、Alpine、RHEL 系。"; fi ;;
    esac

    if [[ -d /run/systemd/system ]] && have_cmd systemctl; then
        XHY_INIT="systemd"
    elif have_cmd rc-service && have_cmd rc-update; then
        XHY_INIT="openrc"
    else
        die "未识别的 init 系统（需要 systemd 或 OpenRC）。"
    fi

    arch="$(uname -m)"
    case "$arch" in
        x86_64|amd64)  XHY_ARCH="64" ;;
        aarch64|arm64) XHY_ARCH="arm64-v8a" ;;
        armv7l|armv6l) XHY_ARCH="arm32-v7a" ;;
        i386|i686)     XHY_ARCH="32" ;;
        *) die "不支持的 CPU 架构: $arch" ;;
    esac

    detect_ssh_port
    debug "platform: distro=$XHY_DISTRO init=$XHY_INIT pkg=$XHY_PKG arch=$XHY_ARCH ssh=$XHY_SSH_PORT"
}

# Read the current SSH port. This script NEVER edits sshd_config: changing it
# remotely is the single most common way to lock oneself out of a VPS.
detect_ssh_port() {
    local p="" f
    XHY_SSH_EFFECTIVE=""
    if have_cmd sshd; then
        XHY_SSH_EFFECTIVE="$(sshd -T 2>/dev/null | awk '
            $1 ~ /^(port|permitrootlogin|pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication)$/ {print $1,$2}
        ')" || XHY_SSH_EFFECTIVE=""
        p="$(awk '$1=="port" {print $2; exit}' <<<"$XHY_SSH_EFFECTIVE")"
    fi
    # 远程执行时优先保住当前实际接入端口（包括多端口及 socket activation）。
    if [[ "${SSH_CONNECTION:-}" =~ [[:space:]]([0-9]+)$ ]]; then
        p="${BASH_REMATCH[1]}"
    fi
    if [[ "$p" =~ ^[1-9][0-9]{0,4}$ ]] && valid_port "$p"; then XHY_SSH_PORT="$p"; return 0; fi
    for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
        [[ -r "$f" ]] || continue
        # 每个 grep 都可能无匹配（Alpine 出厂 sshd_config 全是注释行）；
        # 在 set -euo pipefail 下，管道里任何一个非零都会把整个脚本无声杀掉，
        # 这正是「install 一行输出都没有」的根因，所以一律 || true 兜底。
        p="$(grep -iE '^[[:space:]]*Port[[:space:]]+[0-9]+' "$f" 2>/dev/null | head -1 | awk '{print $2}' || true)"
        [[ -n "$p" ]] && break
    done
    if [[ -z "$p" ]] && have_cmd ss; then
        p="$(ss -H -ltnp 2>/dev/null | grep -iE 'sshd|dropbear' | head -1 \
            | awk '{print $4}' | sed -E 's/.*[:.]//' || true)"
    fi
    [[ "$p" =~ ^[0-9]+$ ]] || p="22"
    XHY_SSH_PORT="$p"
}

# Every package operation is bounded. An unreachable mirror otherwise blocks
# for minutes with no output, which users report as "the script does nothing".
XHY_PKG_TIMEOUT="${XHY_PKG_TIMEOUT:-180}"

run_lim() { # run_lim <seconds> <cmd...>
    local t="$1"; shift
    if have_cmd timeout; then timeout "$t" "$@"; else "$@"; fi
}

pkg_hint() {
    warn "软件源操作失败或超时（上限 ${XHY_PKG_TIMEOUT}s）。按顺序排查："
    case "$XHY_PKG" in
        apk) warn "  1) 网络/DNS：apk update；cat /etc/resolv.conf"
             warn "  2) 换源：sed -i 's#dl-cdn.alpinelinux.org#mirrors.aliyun.com#g' /etc/apk/repositories"
             warn "  3) 锁：ps w | grep apk（云厂商 cloud-init 常占锁）"
             warn "  4) 手动装：apk add bash curl ca-certificates openssl coreutils unzip iptables ip6tables" ;;
        apt) warn "  1) 网络/DNS：apt-get update；cat /etc/resolv.conf"
             warn "  2) 锁：ps aux | grep -E 'apt|dpkg'"
             warn "  3) 手动装：apt-get install -y bash curl ca-certificates openssl coreutils unzip iptables" ;;
        *)   warn "  检查网络、DNS 与软件源配置" ;;
    esac
}

pkg_update() {
    case "$XHY_PKG" in
        apt) DEBIAN_FRONTEND=noninteractive run_lim "$XHY_PKG_TIMEOUT" apt-get update -qq ;;
        apk) run_lim "$XHY_PKG_TIMEOUT" apk update -q ;;
        dnf) run_lim "$XHY_PKG_TIMEOUT" dnf -q makecache ;;
        yum) run_lim "$XHY_PKG_TIMEOUT" yum -q makecache ;;
    esac
}

pkg_install() {
    case "$XHY_PKG" in
        apt) DEBIAN_FRONTEND=noninteractive run_lim "$XHY_PKG_TIMEOUT" apt-get install -y -qq --no-install-recommends "$@" ;;
        apk) run_lim "$XHY_PKG_TIMEOUT" apk add --no-cache "$@" ;;
        dnf) run_lim "$XHY_PKG_TIMEOUT" dnf install -y -q "$@" ;;
        yum) run_lim "$XHY_PKG_TIMEOUT" yum install -y -q "$@" ;;
    esac
}

# Minimal dependency set. Xray is a static binary; no glibc compatibility layer.
ensure_deps() {
    local missing=() want=(bash ca-certificates curl openssl coreutils)
    case "$XHY_DISTRO" in
        alpine) want+=(iptables ip6tables unzip) ;;
        debian) want+=(iptables unzip procps iproute2) ;;
        rhel)   want+=(iptables unzip procps-ng iproute) ;;
    esac
    local c
    for c in "${want[@]}"; do
        case "$c" in
            coreutils) have_cmd sha256sum || missing+=("$c") ;;
            procps|procps-ng) have_cmd pgrep || missing+=("$c") ;;
            iproute|iproute2) have_cmd ss || missing+=("$c") ;;
            *) have_cmd "$c" || missing+=("$c") ;;
        esac
    done
    if (( ${#missing[@]} > 0 )); then
        info "缺少依赖: ${missing[*]}"
        info "刷新软件源（上限 ${XHY_PKG_TIMEOUT}s，无输出时多半卡在这里）..."
        pkg_update || { warn "软件源刷新失败，继续尝试安装。"; pkg_hint; }
        info "安装中（上限 ${XHY_PKG_TIMEOUT}s）..."
        pkg_install "${missing[@]}" || { pkg_hint; die "依赖安装失败: ${missing[*]}"; }
    fi
    have_cmd bash || die "缺少 bash，无法继续（apk add bash / apt-get install -y bash）。"
    have_cmd unzip || have_cmd busybox || die "缺少 unzip/busybox，无法解压 Xray。"
}

# Optional helpers, installed only when the user asks for them.
ensure_optional() {
    case "$1" in
        qrencode)
            if ! have_cmd qrencode; then
                case "$XHY_DISTRO" in
                    alpine)
                        # qrencode 在 Alpine 的 community 源；精简镜像常把 community
                        # 注释掉（/etc/apk/repositories 只留 main），直接 apk add
                        # 会报 "no such package"。按已启用的 main 行推 community，
                        # 用 -X 临时附加，不改系统源、不引入常驻配置。
                        local _repo=""
                        _repo="$(sed -n 's#^\([^#][^#]*\)/main[[:space:]]*$#\1/community#p' \
                                    /etc/apk/repositories 2>/dev/null | head -1)"
                        if [[ -n "$_repo" ]]; then
                            run_lim "$XHY_PKG_TIMEOUT" apk add --no-cache -X "$_repo" \
                                libqrencode-tools 2>/dev/null || \
                                pkg_install libqrencode libqrencode-tools 2>/dev/null || true
                        else
                            pkg_install libqrencode libqrencode-tools 2>/dev/null || true
                        fi ;;
                    debian) pkg_install qrencode 2>/dev/null || true ;;
                    rhel)   pkg_install qrencode 2>/dev/null || true ;;
                esac
            fi ;;
        logrotate)
            if ! have_cmd logrotate; then
                case "$XHY_DISTRO" in
                    alpine) pkg_install logrotate 2>/dev/null || true ;;
                    debian) pkg_install logrotate 2>/dev/null || true ;;
                    rhel)   pkg_install logrotate 2>/dev/null || true ;;
                esac
            fi ;;
    esac
}

platform_summary() {
    printf '发行版   : %s %s\n' "$XHY_DISTRO" "$XHY_DISTRO_VER"
    printf 'Init     : %s\n' "$XHY_INIT"
    printf '架构     : %s (Xray asset: Xray-linux-%s.zip)\n' "$(uname -m)" "$XHY_ARCH"
    printf 'SSH 端口 : %s (只读，脚本不会修改 sshd_config)\n' "$XHY_SSH_PORT"
}

# 只输出白名单字段。sshd -T 是全局配置，不能据此推断 Match 下每个用户的认证结果。
host_summary() {
    local swap_info
    if [[ -n "${XHY_SSH_EFFECTIVE:-}" ]]; then
        awk 'BEGIN {printf "sshd -T  :"} {printf " %s=%s",$1,$2} END {print ""}' <<<"$XHY_SSH_EFFECTIVE"
    else
        printf 'sshd -T  : N/A\n'
    fi
    if [[ -r /proc/meminfo ]]; then
        awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2}
             END {printf "RAM (MiB): %d / %d available\n",a/1024,t/1024}' /proc/meminfo
    fi
    if [[ -r /proc/swaps ]]; then
        swap_info="$(awk 'NR>1 {if ($1 ~ /^\/dev\/zram/) z+=$3; else d+=$3}
            END {printf "disk=%d MiB zram=%d MiB",(d+512)/1024,(z+512)/1024}' /proc/swaps)"
        printf 'Swap     : %s swappiness=%s\n' "$swap_info" "$(sysctl -n vm.swappiness 2>/dev/null || echo '?')"
    fi
    printf 'Time zone: %s\n' "$(date '+%Z %z')"
    printf '/tmp     : %s MiB free\n' "$(disk_free_mb /tmp)"
    if [[ "$XHY_DISTRO" == alpine ]]; then
        printf 'Storage  : /var/log %s, /var/cache/apk %s\n' \
            "$(human_kb "$(file_kb /var/log)")" "$(human_kb "$(file_kb /var/cache/apk)")"
    fi
    local p
    for p in 8443 8444; do
        if port_busy "$p" udp; then printf 'UDP/%s : LISTEN\n' "$p"; fi
    done
}
