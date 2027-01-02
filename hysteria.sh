#!/bin/bash

# ==========================================================
# Hysteria 2 & VLESS-REALITY 极速轻量稳定版部署与管理脚本
# (全系 Debian / Ubuntu / CentOS 7-9 / Rocky / Alma 兼容)
# Hy2 官方核心 : https://github.com/HyNetworks/hysteria
# Xray 官方核心: https://github.com/XTLS/Xray-core
# 脚本源码     : https://github.com/stepanouyang/hy2
# 自定义源     : https://ouy.cc.cd
# ==========================================================

export LANG=en_US.UTF-8
export DEBIAN_FRONTEND=noninteractive

SCRIPT_VERSION="4.0.1"
SCRIPT_REPO="stepanouyang/hy2"
SCRIPT_BRANCH="main"
SCRIPT_FILE="hysteria.sh"
SCRIPT_CUSTOM_URL="https://ouy.cc.cd"
SCRIPT_RAW_URL="https://raw.githubusercontent.com/${SCRIPT_REPO}/${SCRIPT_BRANCH}/${SCRIPT_FILE}"

SELF_PATH="/root/hysteria.sh"
BIN_PATH="/usr/local/bin/hysteria"
CONF_DIR="/etc/hysteria"
CONF_FILE="${CONF_DIR}/config.yaml"
META_FILE="${CONF_DIR}/meta.env"
ACME_DIR="${CONF_DIR}/acme"
CLIENT_DIR="/root/hy"
SERVICE_USER="hysteria"
SERVICE_FILE="/etc/systemd/system/hysteria-server.service"
AUTO_UPDATE_SERVICE="/etc/systemd/system/hysteria-update.service"
AUTO_UPDATE_TIMER="/etc/systemd/system/hysteria-update.timer"
SCRIPT_UPDATE_SERVICE="/etc/systemd/system/hysteria-script-update.service"
SCRIPT_UPDATE_TIMER="/etc/systemd/system/hysteria-script-update.timer"
WARP_BIN="/usr/local/bin/wireproxy"
WARP_CONF="${CONF_DIR}/warp.conf"
WARP_RULES_FILE="${CONF_DIR}/warp_rules.list"
ISP_RULES_FILE="${CONF_DIR}/isp_rules.list"
WARP_SERVICE="/etc/systemd/system/hysteria-warp.service"
WARP_SOCKS_PORT="40000"
SYSCTL_FILE="/etc/sysctl.d/99-hysteria.conf"
XRAY_BIN="/usr/local/bin/xray"
XRAY_CONF_DIR="/etc/xray-reality"
XRAY_CONF_FILE="${XRAY_CONF_DIR}/config.json"
XRAY_META_FILE="${XRAY_CONF_DIR}/meta.env"
XRAY_SERVICE_USER="xray"
XRAY_SERVICE_FILE="/etc/systemd/system/xray-reality.service"

RED="\033[31m"
GREEN="\033[32m"
YELLOW="\033[33m"
CYAN="\033[36m"
PLAIN="\033[0m"

red()    { echo -e "${RED}\033[01m$1${PLAIN}"; }
green()  { echo -e "${GREEN}\033[01m$1${PLAIN}"; }
yellow() { echo -e "${YELLOW}\033[01m$1${PLAIN}"; }
cyan()   { echo -e "${CYAN}\033[01m$1${PLAIN}"; }

if [[ $EUID -ne 0 ]]; then
    red "错误: 请使用 root 用户运行此脚本！"
    exit 1
fi

# -------------------- 基础工具函数 --------------------

pause() {
    echo ""
    read -rp "按回车键继续..." _ </dev/tty
}

detect_system() {
    if command -v apt-get >/dev/null 2>&1; then
        PKG_MGR="apt"
    elif command -v dnf >/dev/null 2>&1; then
        PKG_MGR="dnf"
    elif command -v yum >/dev/null 2>&1; then
        PKG_MGR="yum"
    else
        red "不支持当前操作系统 (未检测到 apt/dnf/yum)！"
        exit 1
    fi

    if ! command -v systemctl >/dev/null 2>&1; then
        red "错误: 当前系统不支持 systemd，无法托管 Hysteria 2 服务！"
        exit 1
    fi
}

get_systemd_version() {
    local v=""
    v=$(systemctl --version 2>/dev/null | awk 'NR==1{print $2}' | tr -cd '0-9')
    echo "$v"
}

version_gt() {
    local v1="${1#v}" v2="${2#v}"
    [[ -z "$v1" || -z "$v2" ]] && return 1
    [[ "$v1" == "$v2" ]] && return 1
    local IFS='.'
    local -a a1 a2
    read -ra a1 <<< "$v1"
    read -ra a2 <<< "$v2"
    local i n1 n2 max="${#a1[@]}"
    (( ${#a2[@]} > max )) && max="${#a2[@]}"
    for (( i = 0; i < max; i++ )); do
        n1="${a1[i]:-0}"; n1="${n1%%[^0-9]*}"; [[ -z "$n1" ]] && n1=0
        n2="${a2[i]:-0}"; n2="${n2%%[^0-9]*}"; [[ -z "$n2" ]] && n2=0
        if (( 10#$n1 > 10#$n2 )); then return 0; fi
        if (( 10#$n1 < 10#$n2 )); then return 1; fi
    done
    return 1
}

fix_selinux_contexts() {
    command -v getenforce >/dev/null 2>&1 || return 0
    local mode=""
    mode=$(getenforce 2>/dev/null || true)
    [[ "${mode,,}" == "disabled" || -z "$mode" ]] && return 0

    if command -v restorecon >/dev/null 2>&1; then
        restorecon -RF "$BIN_PATH" "$WARP_BIN" "$XRAY_BIN" "$CONF_DIR" "$XRAY_CONF_DIR" "$SERVICE_FILE" "$WARP_SERVICE" "$XRAY_SERVICE_FILE" \
            "$AUTO_UPDATE_SERVICE" "$AUTO_UPDATE_TIMER" \
            "$SCRIPT_UPDATE_SERVICE" "$SCRIPT_UPDATE_TIMER" >/dev/null 2>&1 || true
    elif command -v chcon >/dev/null 2>&1; then
        [[ -f "$BIN_PATH" ]] && chcon -t bin_t "$BIN_PATH" >/dev/null 2>&1 || true
        [[ -f "$WARP_BIN" ]] && chcon -t bin_t "$WARP_BIN" >/dev/null 2>&1 || true
        [[ -f "$XRAY_BIN" ]] && chcon -t bin_t "$XRAY_BIN" >/dev/null 2>&1 || true
        [[ -f "$SERVICE_FILE" ]] && chcon -t systemd_unit_file_t "$SERVICE_FILE" >/dev/null 2>&1 || true
        [[ -f "$WARP_SERVICE" ]] && chcon -t systemd_unit_file_t "$WARP_SERVICE" >/dev/null 2>&1 || true
        [[ -f "$XRAY_SERVICE_FILE" ]] && chcon -t systemd_unit_file_t "$XRAY_SERVICE_FILE" >/dev/null 2>&1 || true
        [[ -f "$AUTO_UPDATE_SERVICE" ]] && chcon -t systemd_unit_file_t "$AUTO_UPDATE_SERVICE" >/dev/null 2>&1 || true
        [[ -f "$AUTO_UPDATE_TIMER" ]] && chcon -t systemd_unit_file_t "$AUTO_UPDATE_TIMER" >/dev/null 2>&1 || true
        [[ -f "$SCRIPT_UPDATE_SERVICE" ]] && chcon -t systemd_unit_file_t "$SCRIPT_UPDATE_SERVICE" >/dev/null 2>&1 || true
        [[ -f "$SCRIPT_UPDATE_TIMER" ]] && chcon -t systemd_unit_file_t "$SCRIPT_UPDATE_TIMER" >/dev/null 2>&1 || true
    fi
}

PKG_UPDATED=0
pkg_update() {
    [[ $PKG_UPDATED -eq 1 ]] && return 0
    case "$PKG_MGR" in
        apt) apt-get update -qq || true ;;
        dnf) dnf makecache -q >/dev/null 2>&1 || true ;;
        yum) yum makecache -q >/dev/null 2>&1 || true ;;
    esac
    PKG_UPDATED=1
}

pkg_install() {
    pkg_update
    case "$PKG_MGR" in
        apt) apt-get install -y -qq "$@" >/dev/null 2>&1 ;;
        dnf) dnf install -y -q "$@" >/dev/null 2>&1 ;;
        yum) yum install -y -q "$@" >/dev/null 2>&1 ;;
    esac
}

ensure_base_deps() {
    local missing=()
    local cmd
    for cmd in curl openssl ss ip; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        yellow "正在按需安装缺失的基础组件 (${missing[*]})..."
        case "$PKG_MGR" in
            apt) pkg_install curl openssl iproute2 ca-certificates ;;
            dnf|yum) pkg_install curl openssl iproute ca-certificates ;;
        esac
    fi
}

persist_self_script() {
    local current_real=""
    current_real=$(readlink -f "$0" 2>/dev/null || true)

    if [[ "$0" != "bash" && "$0" != "-bash" && -f "$0" && ! -p "$0" ]]; then
        if [[ "$current_real" != "$SELF_PATH" ]]; then
            cp -f "$0" "$SELF_PATH" 2>/dev/null || true
            sed -i 's/\r$//' "$SELF_PATH" 2>/dev/null || true
        fi
    else
        local need_fetch=0
        if [[ ! -f "$SELF_PATH" ]]; then
            need_fetch=1
        else
            local disk_ver=""
            disk_ver=$(grep -m1 '^SCRIPT_VERSION=' "$SELF_PATH" 2>/dev/null | cut -d'"' -f2)
            [[ "$disk_ver" != "$SCRIPT_VERSION" ]] && need_fetch=1
        fi

        if [[ $need_fetch -eq 1 ]] && command -v curl >/dev/null 2>&1; then
            local tmp_self="/tmp/hy2.self.$$"
            local ts
            ts=$(date +%s)
            if curl -fsSL -H "Cache-Control: no-cache" --connect-timeout 6 -m 15 "${SCRIPT_CUSTOM_URL}?t=${ts}" -o "$tmp_self" 2>/dev/null \
                || curl -fsSL -H "Cache-Control: no-cache" --connect-timeout 6 -m 15 "${SCRIPT_RAW_URL}?t=${ts}" -o "$tmp_self" 2>/dev/null; then
                sed -i 's/\r$//' "$tmp_self" 2>/dev/null || true
                if head -n 1 "$tmp_self" | grep -q '^#!/bin/bash' && bash -n "$tmp_self" 2>/dev/null; then
                    mv -f "$tmp_self" "$SELF_PATH"
                else
                    rm -f "$tmp_self"
                fi
            else
                rm -f "$tmp_self"
            fi
        fi
    fi

    if [[ -f "$SELF_PATH" ]]; then
        chmod +x "$SELF_PATH"
        ln -sf "$SELF_PATH" /usr/local/bin/hy2 2>/dev/null || true
        return 0
    fi
    return 1
}

urlencode() {
    local LC_ALL=C
    local raw="$1"
    local length="${#raw}"
    local i c out=""
    for (( i = 0; i < length; i++ )); do
        c="${raw:i:1}"
        case "$c" in
            [a-zA-Z0-9.~_-]) out+="$c" ;;
            *) printf -v c '%%%02X' "'$c"; out+="$c" ;;
        esac
    done
    printf '%s' "$out"
}

yaml_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

mask_secret() {
    local s="$1"
    local len="${#s}"
    if (( len <= 8 )); then
        printf '****'
    else
        printf '%s****%s' "${s:0:4}" "${s: -4}"
    fi
}

sanitize_domain() {
    local d="$1"
    d="${d#https://}"
    d="${d#http://}"
    d="${d%%/*}"
    d="${d%%:*}"
    d="${d// /}"
    printf '%s' "${d,,}"
}

is_valid_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 ))
}

has_hopping_backend() {
    command -v nft >/dev/null 2>&1 || command -v iptables >/dev/null 2>&1
}

get_hopping_backend_name() {
    if command -v nft >/dev/null 2>&1; then
        echo "nftables (nft)"
    elif command -v iptables >/dev/null 2>&1; then
        echo "iptables"
    else
        echo "缺失 (需 nft 或 iptables)"
    fi
}

# 兼容 CentOS 7 (iproute2-ss130716，无 -H 选项) 与新版 iproute2
is_udp_port_in_use() {
    local p="$1"
    local ignore_port="${2:-}"
    local list
    if [[ -n "$ignore_port" && "$p" == "$ignore_port" ]]; then
        return 1
    fi
    list=$(ss -ulnp 2>/dev/null)
    awk -v port="$p" '
        NR == 1 && ($1 == "State" || $1 == "Netid") { next }
        {
            addr = ($1 == "udp" || $1 == "tcp" ? $5 : $4)
            n = split(addr, a, ":")
            if (a[n] == port) found = 1
        }
        END { exit !found }
    ' <<< "$list"
}

find_udp_conflict_in_range() {
    local start_p="$1"
    local end_p="$2"
    local ignore_port="${3:-}"
    local list
    list=$(ss -ulnp 2>/dev/null)
    awk -v s="$start_p" -v e="$end_p" -v ig="$ignore_port" '
        NR == 1 && ($1 == "State" || $1 == "Netid") { next }
        {
            addr = ($1 == "udp" || $1 == "tcp" ? $5 : $4)
            n = split(addr, a, ":")
            if (a[n] ~ /^[0-9]+$/) {
                p = a[n] + 0
                if (p >= s && p <= e && (ig == "" || p != ig + 0)) {
                    print p
                    exit
                }
            }
        }
    ' <<< "$list"
}

is_tcp_port_in_use() {
    local p="$1"
    local list
    list=$(ss -tlnp 2>/dev/null)
    awk -v port="$p" '
        NR == 1 && ($1 == "State" || $1 == "Netid") { next }
        {
            addr = ($1 == "udp" || $1 == "tcp" ? $5 : $4)
            n = split(addr, a, ":")
            if (a[n] == port) found = 1
        }
        END { exit !found }
    ' <<< "$list"
}

is_udp_port_listening() {
    local p="$1"
    local list
    list=$(ss -ulnp 2>/dev/null)
    awk -v port="$p" '
        NR == 1 && ($1 == "State" || $1 == "Netid") { next }
        {
            addr = ($1 == "udp" || $1 == "tcp" ? $5 : $4)
            n = split(addr, a, ":")
            if (a[n] == port) found = 1
        }
        END { exit !found }
    ' <<< "$list"
}

pick_random_free_port() {
    local ignore_port="${1:-}"
    local min_p="${2:-10000}"
    local max_p="${3:-55000}"
    local attempt p
    for (( attempt = 0; attempt < 30; attempt++ )); do
        p=$(shuf -i "${min_p}-${max_p}" -n 1)
        [[ "$p" == "$ignore_port" ]] && continue
        if ! is_udp_port_in_use "$p"; then
            echo "$p"
            return 0
        fi
    done
    shuf -i "${min_p}-${max_p}" -n 1
}

get_cert_sha256_hex() {
    local cert_file="$1"
    [[ -s "$cert_file" ]] || return 1
    local fp=""
    fp=$(openssl x509 -noout -fingerprint -sha256 -in "$cert_file" 2>/dev/null \
        | sed -E 's/^.*=//; s/://g' \
        | tr '[:upper:]' '[:lower:]' \
        | tr -d ' \r\n')
    if [[ "$fp" =~ ^[0-9a-f]{64}$ ]]; then
        printf '%s' "$fp"
        return 0
    fi
    return 1
}

# 并发 + 本地协议栈预检 + 会话级缓存公网 IP 探测
IPS_CACHED=0
IPV4=""
IPV6=""

get_public_ips() {
    local force_refresh="${1:-0}"
    if [[ $IPS_CACHED -eq 1 && "$force_refresh" != "1" ]]; then
        return 0
    fi

    IPV4=""
    IPV6=""

    local has_v4=1 has_v6=0
    if command -v ip >/dev/null 2>&1; then
        if ! ip -4 addr show scope global 2>/dev/null | grep -q 'inet '; then
            has_v4=0
        fi
        if ip -6 addr show scope global 2>/dev/null | grep -q 'inet6 '; then
            has_v6=1
        fi
    else
        has_v6=1
    fi

    local f4="/tmp/hy2_ip4.$$"
    local f6="/tmp/hy2_ip6.$$"
    local pid4="" pid6=""

    if [[ $has_v4 -eq 1 ]]; then
        (
            local v4=""
            v4=$(curl -fsS4m3 https://api.ipify.org 2>/dev/null || true)
            [[ -z "$v4" ]] && v4=$(curl -fsS4m3 https://api.ip.sb/ip 2>/dev/null || true)
            printf '%s' "$v4" > "$f4"
        ) &
        pid4=$!
    fi

    if [[ $has_v6 -eq 1 ]]; then
        (
            local v6=""
            v6=$(curl -fsS6m3 https://api64.ipify.org 2>/dev/null || true)
            [[ -z "$v6" ]] && v6=$(curl -fsS6m3 https://api.ip.sb/ip 2>/dev/null || true)
            printf '%s' "$v6" > "$f6"
        ) &
        pid6=$!
    fi

    [[ -n "$pid4" ]] && wait "$pid4" 2>/dev/null || true
    [[ -n "$pid6" ]] && wait "$pid6" 2>/dev/null || true

    if [[ -f "$f4" ]]; then
        IPV4=$(tr -d ' \r\n' < "$f4")
        rm -f "$f4"
    fi
    if [[ -f "$f6" ]]; then
        IPV6=$(tr -d ' \r\n' < "$f6")
        rm -f "$f6"
    fi

    [[ "$IPV4" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || IPV4=""
    [[ "$IPV6" =~ ^[0-9a-fA-F:]+$ && "$IPV6" == *:* ]] || IPV6=""
    IPS_CACHED=1
}

resolve_domain_ips() {
    local domain="$1"
    local raw="" ips=""
    if command -v getent >/dev/null 2>&1; then
        raw=$(getent ahosts "$domain" 2>/dev/null)
        if [[ -n "$raw" ]]; then
            ips=$(awk '!seen[$1]++ {printf "%s ", $1}' <<< "$raw")
        fi
    fi
    if [[ -z "$ips" ]] && command -v dig >/dev/null 2>&1; then
        local d4 d6
        d4=$(dig @1.1.1.1 +time=2 +short A "$domain" 2>/dev/null)
        d6=$(dig @1.1.1.1 +time=2 +short AAAA "$domain" 2>/dev/null)
        ips="${d4} ${d6}"
    fi
    printf '%s' "$ips"
}

# 严格对齐官方文档的内核网络调优 (仅提升 rmem_max/wmem_max + 支持时自动开 BBR)
optimize_network_kernel() {
    local bbr_block=""
    if [[ -r /proc/sys/net/ipv4/tcp_available_congestion_control ]]; then
        if ! grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
            modprobe tcp_bbr >/dev/null 2>&1 || true
        fi
        if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
            bbr_block="net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr"
        fi
    fi

    cat > "$SYSCTL_FILE" << EOF
net.core.rmem_max=16777216
net.core.wmem_max=16777216
${bbr_block}
EOF
    sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
}

# -------------------- 专用低权限服务用户 --------------------

ensure_service_user() {
    if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
        local nologin_shell="/usr/sbin/nologin"
        [[ -x "$nologin_shell" ]] || nologin_shell="/sbin/nologin"
        [[ -x "$nologin_shell" ]] || nologin_shell="/bin/false"

        if command -v useradd >/dev/null 2>&1; then
            useradd -r -s "$nologin_shell" -M -d "$CONF_DIR" "$SERVICE_USER" 2>/dev/null || true
        elif command -v adduser >/dev/null 2>&1; then
            adduser -S -D -H -s "$nologin_shell" "$SERVICE_USER" 2>/dev/null || true
        fi
    fi
}

fix_conf_permissions() {
    mkdir -p "$CONF_DIR" "$ACME_DIR"
    if id -u "$SERVICE_USER" >/dev/null 2>&1; then
        chown -R "${SERVICE_USER}:${SERVICE_USER}" "$CONF_DIR" 2>/dev/null || true
    fi
    chmod 750 "$CONF_DIR" "$ACME_DIR" 2>/dev/null || true
    [[ -f "$CONF_FILE" ]] && chmod 640 "$CONF_FILE" 2>/dev/null || true
    [[ -f "$WARP_RULES_FILE" ]] && chmod 640 "$WARP_RULES_FILE" 2>/dev/null || true
    [[ -f "$ISP_RULES_FILE" ]] && chmod 640 "$ISP_RULES_FILE" 2>/dev/null || true
    if [[ -f "$META_FILE" ]]; then
        chown root:root "$META_FILE" 2>/dev/null || true
        chmod 600 "$META_FILE" 2>/dev/null || true
    fi
    if [[ -f "$WARP_CONF" ]]; then
        chown root:root "$WARP_CONF" 2>/dev/null || true
        chmod 600 "$WARP_CONF" 2>/dev/null || true
    fi
    [[ -f "${CONF_DIR}/private.key" ]] && chmod 600 "${CONF_DIR}/private.key" 2>/dev/null || true
    [[ -f "${CONF_DIR}/cert.crt" ]] && chmod 644 "${CONF_DIR}/cert.crt" 2>/dev/null || true
    [[ -f "${CONF_DIR}/custom.key" ]] && chmod 600 "${CONF_DIR}/custom.key" 2>/dev/null || true
    [[ -f "${CONF_DIR}/custom.crt" ]] && chmod 644 "${CONF_DIR}/custom.crt" 2>/dev/null || true
    fix_selinux_contexts
}

# -------------------- 版本与状态查询 --------------------

get_local_core_version() {
    if [[ -x "$BIN_PATH" ]]; then
        local out v=""
        out=$("$BIN_PATH" version 2>/dev/null)
        v=$(awk '/^Version:/{print $2; exit}' <<< "$out")
        if [[ -z "$v" ]]; then
            local matches
            matches=$(grep -Eo 'v[0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*' <<< "$out")
            IFS= read -r v <<< "$matches"
        fi
        echo "$v"
    fi
}

get_latest_core_version() {
    local eff_url tag="" ver=""
    eff_url=$(curl -fsSLI --connect-timeout 6 -m 10 -o /dev/null -w '%{url_effective}' "https://github.com/HyNetworks/hysteria/releases/latest" 2>/dev/null || true)
    if [[ "$eff_url" == *"/releases/tag/"* ]]; then
        tag="${eff_url##*/releases/tag/}"
        tag="${tag%%\?*}"
        tag="${tag%%#*}"
        tag="${tag//%2F//}"
        tag="${tag//%2f//}"
    fi
    if [[ -z "$tag" ]]; then
        local json line
        json=$(curl -fsSL --connect-timeout 6 -m 12 "https://api.github.com/repos/HyNetworks/hysteria/releases/latest" 2>/dev/null || true)
        line=$(grep -m1 '"tag_name"' <<< "$json" || true)
        tag=$(sed -E 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/' <<< "$line")
    fi
    ver="${tag#app/}"
    if [[ "$ver" =~ ^v[0-9]+\.[0-9]+\.[0-9]+ ]]; then
        echo "$ver"
    fi
}

get_service_status_text() {
    if [[ ! -x "$BIN_PATH" ]]; then
        echo -e "${YELLOW}未安装${PLAIN}"
    elif systemctl is-active --quiet hysteria-server.service 2>/dev/null; then
        echo -e "${GREEN}运行中${PLAIN}"
    else
        echo -e "${RED}已停止${PLAIN}"
    fi
}

get_auto_update_status_text() {
    if systemctl is-enabled --quiet hysteria-update.timer 2>/dev/null; then
        if grep -Fq 'OnCalendar=*-*-* ' "$AUTO_UPDATE_TIMER" 2>/dev/null; then
            echo -e "${GREEN}已开启 (每日 04:00 同步官方)${PLAIN}"
        elif grep -Fq 'OnCalendar=Sun ' "$AUTO_UPDATE_TIMER" 2>/dev/null; then
            echo -e "${GREEN}已开启 (每周日 04:00 同步官方)${PLAIN}"
        else
            echo -e "${GREEN}已开启 (定时同步官方)${PLAIN}"
        fi
    else
        echo -e "${YELLOW}未开启${PLAIN}"
    fi
}

get_script_auto_update_status_text() {
    if systemctl is-enabled --quiet hysteria-script-update.timer 2>/dev/null; then
        if grep -Fq 'OnCalendar=*-*-* ' "$SCRIPT_UPDATE_TIMER" 2>/dev/null; then
            echo -e "${GREEN}已开启 (每日 04:30 自动升级)${PLAIN}"
        elif grep -Fq 'OnCalendar=Sun ' "$SCRIPT_UPDATE_TIMER" 2>/dev/null; then
            echo -e "${GREEN}已开启 (每周日 04:30 自动升级)${PLAIN}"
        else
            echo -e "${GREEN}已开启 (定时自动升级)${PLAIN}"
        fi
    else
        echo -e "${YELLOW}未开启${PLAIN}"
    fi
}

# -------------------- 防火墙管理 (UFW / Firewalld / iptables / nftables) --------------------

save_firewall() {
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 && return 0
    elif [[ -d /etc/sysconfig ]] && command -v iptables-save >/dev/null 2>&1; then
        iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
        if command -v ip6tables-save >/dev/null 2>&1; then
            ip6tables-save > /etc/sysconfig/ip6tables 2>/dev/null || true
        fi
        return 0
    fi
    return 1
}

cleanup_legacy_nat_rules() {
    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        "$tool" -t nat -D PREROUTING -j HY2_PREROUTING 2>/dev/null || true
        "$tool" -t nat -F HY2_PREROUTING 2>/dev/null || true
        "$tool" -t nat -X HY2_PREROUTING 2>/dev/null || true
    done
}

close_firewall_spec() {
    local old_port="$1"
    local old_hop_end="${2:-}"
    [[ -z "$old_port" ]] && return 0

    local ufw_spec="${old_port}/udp"
    local fwd_spec="${old_port}/udp"
    if [[ -n "$old_hop_end" ]] && is_valid_port "$old_port" && is_valid_port "$old_hop_end" && (( old_hop_end > old_port )); then
        ufw_spec="${old_port}:${old_hop_end}/udp"
        fwd_spec="${old_port}-${old_hop_end}/udp"
    fi

    if command -v ufw >/dev/null 2>&1; then
        local ufw_st
        ufw_st=$(ufw status 2>/dev/null)
        if grep -q "Status: active" <<< "$ufw_st"; then
            ufw delete allow "$ufw_spec" >/dev/null 2>&1 || true
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-port="$fwd_spec" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi
}

close_tcp_firewall_port() {
    local old_tcp_port="${1:-}"
    is_valid_port "$old_tcp_port" || return 0
    if command -v ufw >/dev/null 2>&1; then
        local ufw_st
        ufw_st=$(ufw status 2>/dev/null)
        if grep -q "Status: active" <<< "$ufw_st"; then
            ufw delete allow "${old_tcp_port}/tcp" >/dev/null 2>&1 || true
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-port="${old_tcp_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    else
        local tool
        for tool in iptables ip6tables; do
            command -v "$tool" >/dev/null 2>&1 || continue
            if "$tool" -L HY2_INPUT >/dev/null 2>&1; then
                "$tool" -D HY2_INPUT -p tcp --dport "$old_tcp_port" -j ACCEPT 2>/dev/null || true
            fi
        done
    fi
}

apply_tcp_firewall_port() {
    local tcp_port="${1:-}"
    local old_tcp_port="${2:-}"
    is_valid_port "$tcp_port" || return 0
    if [[ -n "$old_tcp_port" && "$old_tcp_port" != "$tcp_port" ]]; then
        close_tcp_firewall_port "$old_tcp_port"
    fi

    local handled=0
    if command -v ufw >/dev/null 2>&1; then
        local ufw_st
        ufw_st=$(ufw status 2>/dev/null)
        if grep -q "Status: active" <<< "$ufw_st"; then
            ufw allow "${tcp_port}/tcp" >/dev/null 2>&1 || true
            handled=1
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${tcp_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
        handled=1
    fi

    if [[ $handled -eq 0 ]]; then
        local tool need_save=0
        for tool in iptables ip6tables; do
            command -v "$tool" >/dev/null 2>&1 || continue
            if iptables_has_input_restrictions "$tool" || "$tool" -L HY2_INPUT >/dev/null 2>&1; then
                "$tool" -N HY2_INPUT 2>/dev/null || true
                if ! "$tool" -C INPUT -j HY2_INPUT 2>/dev/null; then
                    "$tool" -I INPUT 1 -j HY2_INPUT 2>/dev/null || true
                fi
                if ! "$tool" -C HY2_INPUT -p tcp --dport "$tcp_port" -j ACCEPT 2>/dev/null; then
                    "$tool" -A HY2_INPUT -p tcp --dport "$tcp_port" -j ACCEPT 2>/dev/null || true
                fi
                need_save=1
            fi
        done
        if [[ $need_save -eq 1 ]] && ! save_firewall; then
            yellow "注意: 已通过 iptables 放行 TCP ${tcp_port}，但未检测到持久化组件；VPS 重启后规则可能丢失。"
        elif [[ $need_save -eq 0 ]] && nftables_has_standalone_input_drop; then
            yellow "注意: 检测到独立 nftables 入站丢弃策略，请确认已在 nftables 中放行 TCP ${tcp_port}。"
        fi
    fi
}

clean_all_firewall_rules() {
    local old_port="${1:-}"
    local old_hop_end="${2:-}"
    cleanup_legacy_nat_rules

    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        "$tool" -D INPUT -j HY2_INPUT 2>/dev/null || true
        "$tool" -F HY2_INPUT 2>/dev/null || true
        "$tool" -X HY2_INPUT 2>/dev/null || true
    done

    close_firewall_spec "$old_port" "$old_hop_end"
    save_firewall || true
}

iptables_has_input_restrictions() {
    local tool="$1"
    local rules
    rules=$("$tool" -S INPUT 2>/dev/null) || return 1
    if grep -Eq '^-P INPUT (DROP|REJECT)' <<< "$rules"; then
        return 0
    fi
    if grep -Eq -- '-j (DROP|REJECT)' <<< "$rules"; then
        return 0
    fi
    return 1
}

nftables_has_standalone_input_drop() {
    command -v nft >/dev/null 2>&1 || return 1
    local rules
    rules=$(nft list ruleset 2>/dev/null) || return 1
    grep -Eq 'hook input.*policy drop' <<< "$rules"
}

apply_firewall_rules() {
    local port="$HY_PORT"
    local hop_enable="${HY_HOP_ENABLE:-0}"
    local hop_end="${HY_HOP_END:-}"
    local cert_mode="$HY_CERT_MODE"
    local acme_type="${HY_ACME_TYPE:-auto}"
    local old_port="${1:-}"
    local old_hop_end="${2:-}"

    cleanup_legacy_nat_rules

    local cur_end=""
    local ufw_spec="${port}/udp"
    local fwd_spec="${port}/udp"
    local ipt_spec="${port}"
    local display_udp="UDP ${port}"

    if [[ "$hop_enable" == "1" ]] && is_valid_port "$hop_end" && (( hop_end > port )); then
        cur_end="$hop_end"
        ufw_spec="${port}:${hop_end}/udp"
        fwd_spec="${port}-${hop_end}/udp"
        ipt_spec="${port}:${hop_end}"
        display_udp="UDP ${port}-${hop_end}"
    fi

    if [[ -n "$old_port" && ( "$old_port" != "$port" || "$old_hop_end" != "$cur_end" ) ]]; then
        close_firewall_spec "$old_port" "$old_hop_end"
    fi

    local need_acme_tcp=0
    if [[ "$cert_mode" == "acme" && "$acme_type" != "dns" ]]; then
        need_acme_tcp=1
    fi

    local handled_by_frontend=0

    # 1. 优先对接高级防火墙前端 (UFW / Firewalld)
    if command -v ufw >/dev/null 2>&1; then
        local ufw_st
        ufw_st=$(ufw status 2>/dev/null)
        if grep -q "Status: active" <<< "$ufw_st"; then
            ufw allow "$ufw_spec" >/dev/null 2>&1 || true
            if [[ $need_acme_tcp -eq 1 ]]; then
                ufw allow 80/tcp >/dev/null 2>&1 || true
                ufw allow 443/tcp >/dev/null 2>&1 || true
            fi
            handled_by_frontend=1
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="$fwd_spec" >/dev/null 2>&1 || true
        if [[ $need_acme_tcp -eq 1 ]]; then
            firewall-cmd --permanent --add-service=http >/dev/null 2>&1 || true
            firewall-cmd --permanent --add-service=https >/dev/null 2>&1 || true
        fi
        firewall-cmd --reload >/dev/null 2>&1 || true
        handled_by_frontend=1
    fi

    # 2. 仅当存在拦截策略或已有 HY2_INPUT 链时操作原生 iptables
    if [[ $handled_by_frontend -eq 0 ]]; then
        local keep_xr_tcp=""
        if [[ -x "$XRAY_BIN" && -f "$XRAY_META_FILE" ]]; then
            keep_xr_tcp=$(awk -F= '/^XR_PORT=/{gsub(/['\''"]/, "", $2); print $2; exit}' "$XRAY_META_FILE" 2>/dev/null || true)
            is_valid_port "$keep_xr_tcp" || keep_xr_tcp=""
        fi
        local tool need_save=0
        for tool in iptables ip6tables; do
            command -v "$tool" >/dev/null 2>&1 || continue
            if iptables_has_input_restrictions "$tool" || "$tool" -L HY2_INPUT >/dev/null 2>&1; then
                "$tool" -N HY2_INPUT 2>/dev/null || true
                if ! "$tool" -C INPUT -j HY2_INPUT 2>/dev/null; then
                    "$tool" -I INPUT 1 -j HY2_INPUT 2>/dev/null || true
                fi
                "$tool" -F HY2_INPUT 2>/dev/null || true
                "$tool" -A HY2_INPUT -p udp --dport "$ipt_spec" -j ACCEPT 2>/dev/null || true
                if [[ $need_acme_tcp -eq 1 ]]; then
                    "$tool" -A HY2_INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || true
                    "$tool" -A HY2_INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || true
                fi
                if [[ -n "$keep_xr_tcp" && ( $need_acme_tcp -eq 0 || ( "$keep_xr_tcp" != "80" && "$keep_xr_tcp" != "443" ) ) ]]; then
                    "$tool" -A HY2_INPUT -p tcp --dport "$keep_xr_tcp" -j ACCEPT 2>/dev/null || true
                fi
                need_save=1
            fi
        done

        if [[ $need_save -eq 1 ]]; then
            if ! save_firewall; then
                yellow "注意: 已通过 iptables 放行 ${display_udp}，但未检测到持久化组件；VPS 重启后规则可能丢失，建议启用 firewalld / UFW 或安装 iptables-persistent。"
            fi
        elif nftables_has_standalone_input_drop; then
            yellow "注意: 检测到系统启用了独立 nftables 入站丢弃策略，请确认已在 nftables 中放行 ${display_udp}$([[ $need_acme_tcp -eq 1 ]] && echo " 及 TCP 80/443")。"
        fi
    fi
}

# -------------------- 核心安装、AVX 检测、SHA-256 校验与 systemd 兼容 --------------------

write_systemd_service() {
    ensure_service_user
    mkdir -p "$CONF_DIR" "$ACME_DIR"

    local sd_ver=""
    sd_ver=$(get_systemd_version)
    local legacy_sd=0
    if [[ "$sd_ver" =~ ^[0-9]+$ ]] && (( sd_ver < 229 )); then
        legacy_sd=1
    fi

    # 判断当前配置是否需要底层特权能力 (端口 <1024、ACME HTTP/TLS、原生端口跳跃)
    local need_priv=0
    if [[ "${HY_HOP_ENABLE:-0}" == "1" ]]; then
        need_priv=1
    elif [[ -n "${HY_PORT:-}" ]] && is_valid_port "$HY_PORT" && (( HY_PORT < 1024 )); then
        need_priv=1
    elif [[ "${HY_CERT_MODE:-}" == "acme" && "${HY_ACME_TYPE:-auto}" != "dns" ]]; then
        need_priv=1
    fi

    local run_user_lines=""
    local cap_lines=""
    local nnp_line="NoNewPrivileges=true"

    if [[ $legacy_sd -eq 1 ]]; then
        # CentOS 7 (systemd 219 / 内核 3.10) 不支持 AmbientCapabilities
        if [[ $need_priv -eq 1 ]]; then
            run_user_lines=""
            cap_lines=""
            nnp_line=""
            yellow "兼容提示: 检测到旧版 systemd (${sd_ver})，当前配置需要特权端口或端口跳跃，已自动切换为 root 运行服务。"
        else
            if id -u "$SERVICE_USER" >/dev/null 2>&1; then
                run_user_lines="User=${SERVICE_USER}
Group=${SERVICE_USER}"
            fi
            cap_lines=""
        fi
    else
        # 现代 systemd (>= 229): 严格按需授予最小权限
        if id -u "$SERVICE_USER" >/dev/null 2>&1; then
            run_user_lines="User=${SERVICE_USER}
Group=${SERVICE_USER}"
        fi
        local caps="CAP_NET_BIND_SERVICE"
        [[ "${HY_HOP_ENABLE:-0}" == "1" ]] && caps="CAP_NET_BIND_SERVICE CAP_NET_ADMIN"
        cap_lines="CapabilityBoundingSet=${caps}
AmbientCapabilities=${caps}"
    fi

    # 虚拟机/物理机适当提高调度优先级，容器环境自动跳过防止权限报错
    local nice_line=""
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        if ! systemd-detect-virt -c >/dev/null 2>&1; then
            nice_line="Nice=-5"
        fi
    fi

    rm -f /lib/systemd/system/hysteria-server.service \
          /lib/systemd/system/hysteria-server@.service \
          /etc/systemd/system/hysteria-server@.service

    {
        echo "[Unit]"
        echo "Description=Hysteria 2 Server Service"
        echo "After=network-online.target"
        echo "Wants=network-online.target"
        echo ""
        echo "[Service]"
        echo "Type=simple"
        [[ -n "$run_user_lines" ]] && echo "$run_user_lines"
        echo "ExecStart=${BIN_PATH} server -c ${CONF_FILE}"
        echo "WorkingDirectory=${CONF_DIR}"
        echo "Environment=HYSTERIA_LOG_LEVEL=info"
        echo "Environment=HYSTERIA_ACME_DIR=${ACME_DIR}"
        [[ -n "$cap_lines" ]] && echo "$cap_lines"
        [[ -n "$nnp_line" ]] && echo "$nnp_line"
        echo "LimitNOFILE=1048576"
        [[ -n "$nice_line" ]] && echo "$nice_line"
        echo "Restart=on-failure"
        echo "RestartSec=3s"
        echo ""
        echo "[Install]"
        echo "WantedBy=multi-user.target"
    } > "$SERVICE_FILE"

    fix_conf_permissions
    systemctl daemon-reload
}

extract_expected_sha256() {
    local hashes_file="$1"
    local target_name="$2"
    awk -v target="$target_name" '
        {
            f = $2
            sub(/^\*/, "", f)
            sub(/^.*\//, "", f)
            if (f == target) {
                print tolower($1)
                exit
            }
        }
    ' "$hashes_file"
}

verify_binary_sha256() {
    local bin_file="$1"
    local hashes_file="$2"
    local target_name="$3"

    if [[ ! -s "$hashes_file" ]] || ! command -v sha256sum >/dev/null 2>&1; then
        return 2
    fi

    local expected actual
    expected=$(extract_expected_sha256 "$hashes_file" "$target_name")
    [[ -z "$expected" ]] && return 2

    actual=$(sha256sum "$bin_file" | awk '{print tolower($1)}')
    if [[ "$actual" == "$expected" ]]; then
        return 0
    fi
    return 1
}

install_or_upgrade_core() {
    local strict_sha="${1:-0}"
    local arch target_bins=()
    arch=$(uname -m)
    case "$arch" in
        x86_64|amd64)
            if grep -qw avx /proc/cpuinfo 2>/dev/null; then
                target_bins=("hysteria-linux-amd64-avx" "hysteria-linux-amd64")
            else
                target_bins=("hysteria-linux-amd64")
            fi
            ;;
        aarch64|arm64) target_bins=("hysteria-linux-arm64") ;;
        armv7l)        target_bins=("hysteria-linux-arm") ;;
        s390x)         target_bins=("hysteria-linux-s390x") ;;
        *)
            red "错误: 官方未提供针对架构 (${arch}) 的预编译核心！"
            return 1
            ;;
    esac

    local tmp_bin="/tmp/hysteria.new.$$"
    local tmp_hash="/tmp/hysteria.hashes.$$"
    rm -f "$tmp_bin" "$tmp_hash"

    # 拉取官方 SHA-256 校验清单
    local hash_urls=(
        "https://download.hysteria.network/app/latest/hashes.txt"
        "https://github.com/HyNetworks/hysteria/releases/latest/download/hashes.txt"
    )
    local hurl
    for hurl in "${hash_urls[@]}"; do
        if curl -fsSL --connect-timeout 6 -m 12 -o "$tmp_hash" "$hurl" 2>/dev/null && [[ -s "$tmp_hash" ]]; then
            break
        fi
        rm -f "$tmp_hash"
    done

    if [[ "$strict_sha" == "1" && ! -s "$tmp_hash" ]]; then
        red "自动同步中止: 无法拉取官方 hashes.txt 校验清单，为保障安全已放弃无人值守覆盖。"
        rm -f "$tmp_hash"
        return 1
    fi

    local base_urls=(
        "https://download.hysteria.network/app/latest"
        "https://github.com/HyNetworks/hysteria/releases/latest/download"
    )

    local ok=0 verified_sha=0 installed_bin="" bin_name base url sha_rc
    for bin_name in "${target_bins[@]}"; do
        for base in "${base_urls[@]}"; do
            url="${base}/${bin_name}"
            green "正在下载官方核心 (${bin_name}):"
            rm -f "$tmp_bin"
            if curl -fL# --connect-timeout 8 -m 120 -o "$tmp_bin" "$url"; then
                chmod +x "$tmp_bin"

                verify_binary_sha256 "$tmp_bin" "$tmp_hash" "$bin_name"
                sha_rc=$?
                if [[ $sha_rc -eq 1 ]]; then
                    red "SHA-256 校验不匹配，疑似文件损坏或被篡改，切换通道重试！"
                    rm -f "$tmp_bin"
                    continue
                elif [[ $sha_rc -eq 2 && "$strict_sha" == "1" ]]; then
                    red "自动同步中止: 无法校验 ${bin_name} 的 SHA-256 指纹，切换通道重试！"
                    rm -f "$tmp_bin"
                    continue
                elif [[ $sha_rc -eq 0 ]]; then
                    verified_sha=1
                fi

                if "$tmp_bin" version >/dev/null 2>&1; then
                    installed_bin="$bin_name"
                    ok=1
                    break 2
                fi
            fi
            yellow "当前通道下载失败，自动切换下一个通道..."
        done
    done

    rm -f "$tmp_hash"

    if [[ $ok -ne 1 ]]; then
        rm -f "$tmp_bin"
        if [[ "$strict_sha" == "1" ]]; then
            red "自动同步下载或校验未通过，保持当前内核不变。"
            return 1
        fi
        yellow "直连通道均受阻，尝试调用官方安装脚本 (https://get.hy2.sh/)..."
        ensure_service_user
        if HYSTERIA_USER="$SERVICE_USER" bash <(curl -fsSL https://get.hy2.sh/); then
            if [[ -x "$BIN_PATH" ]] && "$BIN_PATH" version >/dev/null 2>&1; then
                installed_bin="get.hy2.sh"
                ok=1
            fi
        fi
    else
        mv -f "$tmp_bin" "$BIN_PATH"
        chmod 755 "$BIN_PATH"
        fix_selinux_contexts
    fi

    if [[ $ok -ne 1 ]]; then
        red "所有官方下载源均不可达，请检查 VPS 网络或 DNS！"
        return 1
    fi

    write_systemd_service
    local ver sha_note="已跳过"
    ver=$(get_local_core_version)
    [[ $verified_sha -eq 1 ]] && sha_note="SHA-256 校验通过"
    green "Hysteria 2 官方核心就绪！版本: ${ver:-unknown} (${installed_bin} / ${sha_note})"
    return 0
}

# -------------------- 元数据持久化与全量配置重建 --------------------

load_meta() {
    if [[ -f "$META_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$META_FILE"
        HY_OBFS_ENABLE="${HY_OBFS_ENABLE:-0}"
        HY_OBFS_PWD="${HY_OBFS_PWD:-}"
        HY_ACME_CA="${HY_ACME_CA:-letsencrypt}"
        HY_ACME_TYPE="${HY_ACME_TYPE:-auto}"
        HY_CF_API_TOKEN="${HY_CF_API_TOKEN:-}"
        HY_SELF_HAS_SAN="${HY_SELF_HAS_SAN:-1}"
        HY_PIN_SHA256="${HY_PIN_SHA256:-}"
        HY_HOP_ENABLE="${HY_HOP_ENABLE:-0}"
        HY_HOP_END="${HY_HOP_END:-}"
        HY_IPV4="${HY_IPV4:-}"
        HY_IPV6="${HY_IPV6:-}"
        HY_WARP_MODE="${HY_WARP_MODE:-off}"
        HY_WARP_SOCKS_ADDR="${HY_WARP_SOCKS_ADDR:-127.0.0.1:40000}"
        HY_WARP_SOCKS_PORT="${HY_WARP_SOCKS_PORT:-40000}"
        HY_WARP_ENDPOINT="${HY_WARP_ENDPOINT:-}"
        HY_WARP_CUSTOM_DOMAINS="${HY_WARP_CUSTOM_DOMAINS:-}"
        HY_ISP_MODE="${HY_ISP_MODE:-off}"
        HY_ISP_PROTO="${HY_ISP_PROTO:-socks5}"
        HY_ISP_HOST="${HY_ISP_HOST:-}"
        HY_ISP_PORT="${HY_ISP_PORT:-}"
        HY_ISP_USER="${HY_ISP_USER:-}"
        HY_ISP_PASS="${HY_ISP_PASS:-}"
        return 0
    fi
    return 1
}

save_meta() {
    mkdir -p "$CONF_DIR"
    if [[ "${HY_HOP_ENABLE:-0}" != "1" ]]; then
        HY_HOP_ENABLE="0"
        HY_HOP_END=""
    fi
    if [[ "$HY_CERT_MODE" != "acme" || "${HY_ACME_TYPE:-auto}" != "dns" ]]; then
        HY_CF_API_TOKEN=""
    fi

    cat > "$META_FILE" << EOF
HY_CERT_MODE=$(printf '%q' "$HY_CERT_MODE")
HY_DOMAIN=$(printf '%q' "$HY_DOMAIN")
HY_ACME_EMAIL=$(printf '%q' "$HY_ACME_EMAIL")
HY_ACME_CA=$(printf '%q' "${HY_ACME_CA:-letsencrypt}")
HY_ACME_TYPE=$(printf '%q' "${HY_ACME_TYPE:-auto}")
HY_CF_API_TOKEN=$(printf '%q' "${HY_CF_API_TOKEN:-}")
HY_CERT_PATH=$(printf '%q' "$HY_CERT_PATH")
HY_KEY_PATH=$(printf '%q' "$HY_KEY_PATH")
HY_SELF_HAS_SAN=$(printf '%q' "${HY_SELF_HAS_SAN:-1}")
HY_PIN_SHA256=$(printf '%q' "${HY_PIN_SHA256:-}")
HY_PORT=$(printf '%q' "$HY_PORT")
HY_HOP_ENABLE=$(printf '%q' "${HY_HOP_ENABLE:-0}")
HY_HOP_END=$(printf '%q' "${HY_HOP_END:-}")
HY_AUTH_PWD=$(printf '%q' "$HY_AUTH_PWD")
HY_MASQ_SITE=$(printf '%q' "$HY_MASQ_SITE")
HY_OBFS_ENABLE=$(printf '%q' "${HY_OBFS_ENABLE:-0}")
HY_OBFS_PWD=$(printf '%q' "${HY_OBFS_PWD:-}")
HY_IPV4=$(printf '%q' "${HY_IPV4:-}")
HY_IPV6=$(printf '%q' "${HY_IPV6:-}")
HY_WARP_MODE=$(printf '%q' "${HY_WARP_MODE:-off}")
HY_WARP_SOCKS_ADDR=$(printf '%q' "${HY_WARP_SOCKS_ADDR:-127.0.0.1:40000}")
HY_WARP_SOCKS_PORT=$(printf '%q' "${HY_WARP_SOCKS_PORT:-40000}")
HY_WARP_ENDPOINT=$(printf '%q' "${HY_WARP_ENDPOINT:-}")
HY_WARP_CUSTOM_DOMAINS=$(printf '%q' "${HY_WARP_CUSTOM_DOMAINS:-}")
HY_ISP_MODE=$(printf '%q' "${HY_ISP_MODE:-off}")
HY_ISP_PROTO=$(printf '%q' "${HY_ISP_PROTO:-socks5}")
HY_ISP_HOST=$(printf '%q' "${HY_ISP_HOST:-}")
HY_ISP_PORT=$(printf '%q' "${HY_ISP_PORT:-}")
HY_ISP_USER=$(printf '%q' "${HY_ISP_USER:-}")
HY_ISP_PASS=$(printf '%q' "${HY_ISP_PASS:-}")
EOF
    chmod 600 "$META_FILE"
}

rebuild_configs() {
    local old_port="${1:-}"
    local old_hop_end="${2:-}"
    HY_OBFS_ENABLE="${HY_OBFS_ENABLE:-0}"
    HY_OBFS_PWD="${HY_OBFS_PWD:-}"
    HY_ACME_CA="${HY_ACME_CA:-letsencrypt}"
    HY_ACME_TYPE="${HY_ACME_TYPE:-auto}"
    HY_CF_API_TOKEN="${HY_CF_API_TOKEN:-}"
    HY_SELF_HAS_SAN="${HY_SELF_HAS_SAN:-1}"
    HY_HOP_ENABLE="${HY_HOP_ENABLE:-0}"
    HY_HOP_END="${HY_HOP_END:-}"

    if [[ "$HY_CERT_MODE" == "selfsigned" ]]; then
        if [[ -s "${HY_CERT_PATH:-}" ]]; then
            HY_PIN_SHA256=$(get_cert_sha256_hex "$HY_CERT_PATH" || true)
            if openssl x509 -in "$HY_CERT_PATH" -noout -text 2>/dev/null | grep -Fq "DNS:${HY_DOMAIN}"; then
                HY_SELF_HAS_SAN="1"
            else
                HY_SELF_HAS_SAN="0"
            fi
        fi
    else
        HY_PIN_SHA256=""
    fi

    local hop_active=0
    if [[ "$HY_HOP_ENABLE" == "1" ]] && is_valid_port "$HY_PORT" && is_valid_port "$HY_HOP_END" && (( HY_HOP_END > HY_PORT )); then
        hop_active=1
    else
        HY_HOP_ENABLE="0"
        HY_HOP_END=""
    fi

    get_public_ips 0
    if [[ -n "$IPV4" ]]; then
        HY_IPV4="$IPV4"
    elif [[ -n "${HY_IPV4:-}" ]]; then
        IPV4="$HY_IPV4"
        yellow "提示: 实时公网 IPv4 探测未响应，已沿用缓存 IPv4 (${IPV4})。"
    fi

    if [[ -n "$IPV6" ]]; then
        HY_IPV6="$IPV6"
    elif [[ -n "${HY_IPV6:-}" ]]; then
        IPV6="$HY_IPV6"
        yellow "提示: 实时公网 IPv6 探测未响应，已沿用缓存 IPv6 (${IPV6})。"
    fi

    save_meta

    local esc_pwd esc_domain esc_masq esc_obfs
    esc_pwd=$(yaml_escape "$HY_AUTH_PWD")
    esc_domain=$(yaml_escape "$HY_DOMAIN")
    esc_masq=$(yaml_escape "$HY_MASQ_SITE")
    esc_obfs=$(yaml_escape "$HY_OBFS_PWD")

    # 1. 生成服务端 /etc/hysteria/config.yaml
    mkdir -p "$CONF_DIR"
    {
        if [[ $hop_active -eq 1 ]]; then
            echo "listen: :${HY_PORT}-${HY_HOP_END}"
        else
            echo "listen: :${HY_PORT}"
        fi
        echo ""
        if [[ "$HY_CERT_MODE" == "acme" ]]; then
            echo "acme:"
            echo "  domains:"
            echo "    - \"${esc_domain}\""
            echo "  email: \"$(yaml_escape "$HY_ACME_EMAIL")\""
            echo "  ca: \"$(yaml_escape "$HY_ACME_CA")\""
            if [[ "$HY_ACME_TYPE" == "dns" && -n "$HY_CF_API_TOKEN" ]]; then
                echo "  type: dns"
                echo "  dns:"
                echo "    name: cloudflare"
                echo "    config:"
                echo "      cloudflare_api_token: \"$(yaml_escape "$HY_CF_API_TOKEN")\""
            fi
        else
            echo "tls:"
            echo "  cert: \"$(yaml_escape "$HY_CERT_PATH")\""
            echo "  key: \"$(yaml_escape "$HY_KEY_PATH")\""
            if [[ "$HY_CERT_MODE" == "selfsigned" && "$HY_SELF_HAS_SAN" == "0" ]]; then
                echo "  sniGuard: disable"
            fi
        fi
        echo ""
        if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
            echo "obfs:"
            echo "  type: salamander"
            echo "  salamander:"
            echo "    password: \"${esc_obfs}\""
            echo ""
        fi
        echo "auth:"
        echo "  type: password"
        echo "  password: \"${esc_pwd}\""
        if [[ "$HY_OBFS_ENABLE" != "1" ]]; then
            echo ""
            echo "masquerade:"
            echo "  type: proxy"
            echo "  proxy:"
            echo "    url: \"https://${esc_masq}\""
            echo "    rewriteHost: true"
        fi

        local isp_mode="${HY_ISP_MODE:-off}"
        local warp_mode="${HY_WARP_MODE:-off}"

        if [[ "$isp_mode" == "global" || "$isp_mode" == "split" ]]; then
            if ! is_isp_configured; then
                yellow "提示: 静态 ISP 代理参数未完整配置，已自动回退关闭静态 ISP。" >&2
                isp_mode="off"
            fi
        fi

        local warp_socks="${HY_WARP_SOCKS_ADDR:-127.0.0.1:40000}"
        local esc_warp_socks=""
        if [[ "$warp_mode" == "global" || "$warp_mode" == "split" ]]; then
            local detected_socks=""
            detected_socks=$(detect_active_warp_socks 2>/dev/null || true)
            [[ -n "$detected_socks" ]] && warp_socks="$detected_socks"
            esc_warp_socks=$(yaml_escape "$warp_socks")
        fi

        if [[ "$isp_mode" == "global" ]]; then
            echo ""
            echo "outbounds:"
            emit_isp_outbound_yaml
            echo "  - name: direct"
            echo "    type: direct"
        elif [[ "$warp_mode" == "global" && "$isp_mode" == "off" ]]; then
            echo ""
            echo "outbounds:"
            echo "  - name: warp"
            echo "    type: socks5"
            echo "    socks5:"
            echo "      addr: \"${esc_warp_socks}\""
            echo "  - name: direct"
            echo "    type: direct"
        elif [[ "$isp_mode" == "split" || "$warp_mode" == "split" ]]; then
            local core_ver="" use_legacy_acl=0
            core_ver=$(get_local_core_version 2>/dev/null || true)
            if [[ -n "$core_ver" ]] && version_gt "2.14.0" "$core_ver"; then
                use_legacy_acl=1
            fi

            local need_warp_outbound=0
            [[ "$warp_mode" == "split" || "$warp_mode" == "global" ]] && need_warp_outbound=1
            local default_out="direct"
            [[ "$warp_mode" == "global" ]] && default_out="warp"

            local isp_expr="" isp_inline="" warp_expr="" warp_inline=""
            if [[ "$isp_mode" == "split" ]]; then
                ensure_isp_rules_file
                if [[ $use_legacy_acl -eq 1 ]]; then
                    isp_inline=$(build_acl_inline_lines_for_file "$ISP_RULES_FILE" "isp")
                else
                    isp_expr=$(build_acl_match_expr_for_file "$ISP_RULES_FILE")
                fi
            fi
            if [[ "$warp_mode" == "split" ]]; then
                ensure_warp_rules_file
                if [[ $use_legacy_acl -eq 1 ]]; then
                    warp_inline=$(build_acl_inline_lines_for_file "$WARP_RULES_FILE" "warp")
                else
                    warp_expr=$(build_acl_match_expr_for_file "$WARP_RULES_FILE")
                fi
            fi

            echo ""
            echo "sniff:"
            echo "  enable: true"
            echo "  timeout: 2s"
            echo "  rewriteDomain: false"
            echo "  tcpPorts: 80,443"
            echo "  udpPorts: 443"
            echo ""
            echo "outbounds:"
            echo "  - name: direct"
            echo "    type: direct"
            if [[ "$isp_mode" == "split" ]]; then
                emit_isp_outbound_yaml
            fi
            if [[ $need_warp_outbound -eq 1 ]]; then
                echo "  - name: warp"
                echo "    type: socks5"
                echo "    socks5:"
                echo "      addr: \"${esc_warp_socks}\""
            fi
            echo ""
            echo "acl:"
            if [[ $use_legacy_acl -eq 1 ]]; then
                echo "  inline:"
                if [[ "$isp_mode" == "split" ]]; then
                    if [[ -n "$isp_inline" ]]; then
                        while IFS= read -r inline_rule; do
                            [[ -n "$inline_rule" ]] && echo "    - ${inline_rule}"
                        done <<< "$isp_inline"
                    else
                        yellow "提示: 当前静态 ISP 分流规则为空，暂不会命中静态 ISP 出口。" >&2
                    fi
                fi
                if [[ "$warp_mode" == "split" ]]; then
                    if [[ -n "$warp_inline" ]]; then
                        while IFS= read -r inline_rule; do
                            [[ -n "$inline_rule" ]] && echo "    - ${inline_rule}"
                        done <<< "$warp_inline"
                    else
                        yellow "提示: 当前 WARP 分流规则为空，所有未匹配流量将走 ${default_out}。" >&2
                    fi
                fi
                echo "    - ${default_out}(all)"
            else
                echo "  rules:"
                if [[ "$isp_mode" == "split" ]]; then
                    if [[ -n "$isp_expr" ]]; then
                        echo "    - outbound: isp"
                        echo "      match: ${isp_expr}"
                    else
                        yellow "提示: 当前静态 ISP 分流规则为空，暂不会命中静态 ISP 出口。" >&2
                    fi
                fi
                if [[ "$warp_mode" == "split" ]]; then
                    if [[ -n "$warp_expr" ]]; then
                        echo "    - outbound: warp"
                        echo "      match: ${warp_expr}"
                    else
                        yellow "提示: 当前 WARP 分流规则为空，所有未匹配流量将走 ${default_out}。" >&2
                    fi
                fi
                echo "    - outbound: ${default_out}"
            fi
        fi
    } > "$CONF_FILE"

    # 同步刷新 systemd 最小权限集、SELinux 上下文与防火墙
    write_systemd_service
    apply_firewall_rules "$old_port" "$old_hop_end"

    # 2. 生成全套客户端配置与分享链接
    local primary_host=""
    if [[ "$HY_CERT_MODE" != "selfsigned" ]]; then
        primary_host="$HY_DOMAIN"
    elif [[ -n "$IPV4" ]]; then
        primary_host="$IPV4"
    elif [[ -n "$IPV6" ]]; then
        primary_host="[${IPV6}]"
    fi

    if [[ -z "$primary_host" ]]; then
        yellow "警告: 当前未获取到可用公网地址，已保留原有客户端配置目录 (${CLIENT_DIR}) 未覆盖。"
        return 0
    fi

    mkdir -p "$CLIENT_DIR"
    rm -f "${CLIENT_DIR}"/url_*.txt

    local insecure_bool="false"
    local insecure_query=""
    local pin_query=""
    if [[ "$HY_CERT_MODE" == "selfsigned" ]]; then
        insecure_bool="true"
        insecure_query="&insecure=1"
        if [[ -n "${HY_PIN_SHA256:-}" ]]; then
            pin_query="&pinSHA256=${HY_PIN_SHA256}"
        fi
    fi

    local mport_query=""
    if [[ $hop_active -eq 1 ]]; then
        mport_query="&mport=${HY_PORT}-${HY_HOP_END}"
    fi

    local obfs_query=""
    if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
        local enc_obfs
        enc_obfs=$(urlencode "$HY_OBFS_PWD")
        obfs_query="&obfs=salamander&obfs-password=${enc_obfs}"
    fi

    local enc_pwd enc_domain
    enc_pwd=$(urlencode "$HY_AUTH_PWD")
    enc_domain=$(urlencode "$HY_DOMAIN")

    # 2.1 官方 Hysteria 2 客户端 YAML
    {
        if [[ $hop_active -eq 1 ]]; then
            echo "server: \"${primary_host}:${HY_PORT}-${HY_HOP_END}\""
        else
            echo "server: \"${primary_host}:${HY_PORT}\""
        fi
        echo "auth: \"${esc_pwd}\""
        echo ""
        if [[ $hop_active -eq 1 ]]; then
            echo "transport:"
            echo "  type: udp"
            echo "  udp:"
            echo "    minHopInterval: 15s"
            echo "    maxHopInterval: 45s"
            echo ""
        fi
        echo "tls:"
        echo "  sni: \"${esc_domain}\""
        echo "  insecure: ${insecure_bool}"
        if [[ "$HY_CERT_MODE" == "selfsigned" && -n "${HY_PIN_SHA256:-}" ]]; then
            echo "  pinSHA256: \"${HY_PIN_SHA256}\""
        fi
        echo ""
        if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
            echo "obfs:"
            echo "  type: salamander"
            echo "  salamander:"
            echo "    password: \"${esc_obfs}\""
            echo ""
        fi
        echo "fastOpen: true"
        echo ""
        echo "socks5:"
        echo "  listen: 127.0.0.1:1080"
        echo "http:"
        echo "  listen: 127.0.0.1:1080"
    } > "${CLIENT_DIR}/hy-client.yaml"

    # 2.2 更新 Hysteria 2 分享链接并合并生成 Clash Meta / Mihomo 配置
    if [[ "$HY_CERT_MODE" != "selfsigned" ]]; then
        echo "hysteria2://${enc_pwd}@${HY_DOMAIN}:${HY_PORT}/?sni=${enc_domain}${mport_query}${insecure_query}${pin_query}${obfs_query}#Hy2-Domain" > "${CLIENT_DIR}/url_domain.txt"
    fi
    if [[ -n "$IPV4" ]]; then
        echo "hysteria2://${enc_pwd}@${IPV4}:${HY_PORT}/?sni=${enc_domain}${mport_query}${insecure_query}${pin_query}${obfs_query}#Hy2-IPv4" > "${CLIENT_DIR}/url_v4.txt"
    fi
    if [[ -n "$IPV6" ]]; then
        echo "hysteria2://${enc_pwd}@[${IPV6}]:${HY_PORT}/?sni=${enc_domain}${mport_query}${insecure_query}${pin_query}${obfs_query}#Hy2-IPv6" > "${CLIENT_DIR}/url_v6.txt"
    fi

    rebuild_clash_meta_yaml
    sync_xray_if_following_outbound
}

restart_and_verify() {
    systemctl enable hysteria-server.service >/dev/null 2>&1 || true
    systemctl restart hysteria-server.service >/dev/null 2>&1 || true
    sleep 1

    if ! systemctl is-active --quiet hysteria-server.service; then
        sleep 1
    fi

    if ! systemctl is-active --quiet hysteria-server.service; then
        red "Hysteria 2 服务启动失败！最近 15 行系统日志如下："
        journalctl -u hysteria-server.service -n 15 --no-pager

        # 针对 CentOS 7 旧版 journald 易丢失短命进程 FATAL 行的问题，执行前台探测
        if command -v timeout >/dev/null 2>&1 && [[ -x "$BIN_PATH" && -f "$CONF_FILE" ]]; then
            echo ""
            yellow "正在前台捕获真实退出报错 (最多 3 秒):"
            local run_as_user=""
            run_as_user=$(awk -F= '/^User=/{print $2; exit}' "$SERVICE_FILE" 2>/dev/null)
            if [[ -n "$run_as_user" ]] && id -u "$run_as_user" >/dev/null 2>&1; then
                timeout 3 su -s /bin/sh "$run_as_user" -c '"$1" server -c "$2"' -- "$BIN_PATH" "$CONF_FILE" 2>&1 | tail -n 15 || true
            else
                timeout 3 "$BIN_PATH" server -c "$CONF_FILE" 2>&1 | tail -n 15 || true
            fi
        fi
        return 1
    fi

    local listening=0
    if [[ -n "${HY_PORT:-}" ]]; then
        if is_udp_port_listening "$HY_PORT"; then
            listening=1
        elif [[ -f "$CONF_FILE" ]] && grep -Eq 'geosite|geoip' "$CONF_FILE" 2>/dev/null; then
            yellow "检测到配置包含 GeoSite/GeoIP 规则，正在等待 Geo 数据库初始化/下载 (最多 10 秒)..."
            local w_try
            for (( w_try = 0; w_try < 10; w_try++ )); do
                sleep 1
                if ! systemctl is-active --quiet hysteria-server.service 2>/dev/null; then
                    break
                fi
                if is_udp_port_listening "$HY_PORT"; then
                    listening=1
                    break
                fi
            done
        fi
    fi

    if [[ -n "${HY_PORT:-}" && $listening -eq 1 ]]; then
        if [[ "${HY_HOP_ENABLE:-0}" == "1" && -n "${HY_HOP_END:-}" ]]; then
            green "Hysteria 2 服务运行正常，已实测监听 UDP ${HY_PORT} (原生端口跳跃范围: ${HY_PORT}-${HY_HOP_END})！"
        else
            green "Hysteria 2 服务运行正常，已实测监听 UDP ${HY_PORT}！"
        fi
    else
        yellow "Hysteria 2 进程已启动，请运行体检或 ss -ulnp 复核监听状态。"
    fi

    if [[ "${HY_CERT_MODE:-}" == "acme" && "${HY_ACME_TYPE:-auto}" == "dns" ]]; then
        yellow "提示: Cloudflare DNS-01 首次签发证书需等待约 15-60 秒完成 TXT 校验，若立即连接报错请稍等后重试，或通过菜单 5 查看日志。"
    fi
    return 0
}

# -------------------- 自签证书 (全版本 OpenSSL 1.0.2 ~ 3.x 兼容) --------------------

generate_selfsigned_cert() {
    local sni_input="$1"
    mkdir -p "$CONF_DIR"
    rm -f "${CONF_DIR}/private.key" "${CONF_DIR}/cert.crt"

    # 1. 强制使用 named_curve 编码 ECDSA 私钥，彻底避免 OpenSSL 1.0.2 的 explicit 参数被 Go 拒绝
    if ! openssl ecparam -name prime256v1 -param_enc named_curve -genkey -noout \
        -out "${CONF_DIR}/private.key" >/dev/null 2>&1; then
        openssl genpkey -algorithm EC \
            -pkeyopt ec_paramgen_curve:prime256v1 \
            -pkeyopt ec_param_enc:named_curve \
            -out "${CONF_DIR}/private.key" >/dev/null 2>&1
    fi

    if [[ ! -s "${CONF_DIR}/private.key" ]]; then
        red "自签私钥生成失败，请检查 openssl 是否正常！"
        return 1
    fi

    # 2. 优先使用 -addext (OpenSSL 1.1.1+/3.x)；失败则用临时配置兼容 OpenSSL 1.0.2 生成 DNS SAN；最后无 SAN 兜底
    if ! openssl req -new -x509 \
        -key "${CONF_DIR}/private.key" \
        -out "${CONF_DIR}/cert.crt" \
        -subj "/CN=${sni_input}" \
        -addext "subjectAltName=DNS:${sni_input}" \
        -days 3650 >/dev/null 2>&1; then

        local tmp_cnf="/tmp/hy2_san.$$.cnf"
        cat > "$tmp_cnf" << EOF
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = ${sni_input}

[v3_req]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:${sni_input}
EOF
        if ! openssl req -new -x509 \
            -key "${CONF_DIR}/private.key" \
            -out "${CONF_DIR}/cert.crt" \
            -days 3650 \
            -config "$tmp_cnf" \
            -extensions v3_req >/dev/null 2>&1; then
            openssl req -new -x509 \
                -key "${CONF_DIR}/private.key" \
                -out "${CONF_DIR}/cert.crt" \
                -subj "/CN=${sni_input}" \
                -days 3650 >/dev/null 2>&1
        fi
        rm -f "$tmp_cnf"
    fi

    if [[ ! -s "${CONF_DIR}/cert.crt" ]]; then
        red "自签证书生成失败，请检查 openssl 是否正常！"
        return 1
    fi

    # 3. 实测验证证书是否包含目标 DNS SAN，决定是否需要 sniGuard: disable
    local has_san="0"
    if openssl x509 -in "${CONF_DIR}/cert.crt" -noout -text 2>/dev/null | grep -Fq "DNS:${sni_input}"; then
        has_san="1"
    fi

    HY_CERT_MODE="selfsigned"
    HY_DOMAIN="$sni_input"
    HY_ACME_EMAIL=""
    HY_ACME_TYPE="auto"
    HY_CF_API_TOKEN=""
    HY_CERT_PATH="${CONF_DIR}/cert.crt"
    HY_KEY_PATH="${CONF_DIR}/private.key"
    HY_SELF_HAS_SAN="$has_san"
    HY_PIN_SHA256=$(get_cert_sha256_hex "${CONF_DIR}/cert.crt" || true)
    fix_conf_permissions
    return 0
}

# 兼容低权限 hysteria 用户读取自定义证书：安全位置传参校验 + 续期提醒
bind_custom_cert() {
    local cp="$1"
    local kp="$2"
    local dom="$3"

    HY_CERT_MODE="custom"
    HY_DOMAIN="$dom"
    HY_ACME_EMAIL=""
    HY_ACME_TYPE="auto"
    HY_CF_API_TOKEN=""
    HY_PIN_SHA256=""

    if id -u "$SERVICE_USER" >/dev/null 2>&1; then
        if ! su -s /bin/sh "$SERVICE_USER" -c 'test -r "$1" && test -r "$2"' -- "$cp" "$kp" 2>/dev/null; then
            mkdir -p "$CONF_DIR"
            cp -f "$cp" "${CONF_DIR}/custom.crt"
            cp -f "$kp" "${CONF_DIR}/custom.key"
            HY_CERT_PATH="${CONF_DIR}/custom.crt"
            HY_KEY_PATH="${CONF_DIR}/custom.key"
            fix_conf_permissions
            yellow "已将自定义证书复制至 ${CONF_DIR}/ 以供低权限用户读取。"
            yellow "重要提示: 若原证书由 certbot/acme.sh 自动续期，请务必在续期钩子中同步覆盖 ${CONF_DIR}/custom.crt 与 custom.key、修正属主并重启 hysteria-server！"
            return 0
        fi
    fi

    HY_CERT_PATH="$cp"
    HY_KEY_PATH="$kp"
    return 0
}

# -------------------- 交互式参数配置 --------------------

prompt_cert() {
    echo ""
    green "=================================================="
    green " 配置 TLS 证书"
    green "=================================================="
    echo -e " ${GREEN}1.${PLAIN} 自签证书 (免域名，ECDSA + pinSHA256 防劫持，默认 SNI: www.bing.com)"
    echo -e " ${GREEN}2.${PLAIN} Hysteria 2 官方原生 ACME 自动签发 (推荐，支持 HTTP/TLS 或 Cloudflare DNS-01)"
    echo -e " ${GREEN}3.${PLAIN} 自定义已有证书路径"

    local choice
    while true; do
        read -rp "请选择证书方式 [1-3] (回车默认 1): " choice </dev/tty
        [[ -z "$choice" ]] && choice=1
        case "$choice" in
            1)
                local sni_input
                read -rp "请输入自签证书 SNI 域名 (回车默认 www.bing.com): " sni_input </dev/tty
                sni_input=$(sanitize_domain "${sni_input:-www.bing.com}")
                [[ -z "$sni_input" ]] && sni_input="www.bing.com"
                generate_selfsigned_cert "$sni_input" || return 1
                green "已生成 ECDSA 自签证书 (SNI: ${HY_DOMAIN} / DNS SAN: $([[ "$HY_SELF_HAS_SAN" == "1" ]] && echo "已写入" || echo "回退免校验") / pinSHA256 已自动绑定)"
                break
                ;;
            2)
                echo ""
                echo -e " ${GREEN}1.${PLAIN} 默认 HTTP/TLS 验证 (自动签发，需临时使用 TCP 80 或 443 端口)"
                echo -e " ${GREEN}2.${PLAIN} Cloudflare DNS-01 API 验证 (免占 80/443，适合已装 Nginx/建站面板的服务器)"
                local acme_mode=""
                while true; do
                    read -rp "请选择 ACME 验证方式 [1-2] (回车默认 1): " acme_mode </dev/tty
                    [[ -z "$acme_mode" ]] && acme_mode="1"
                    [[ "$acme_mode" == "1" || "$acme_mode" == "2" ]] && break
                    red "无效选项，请输入 1 或 2！"
                done

                get_public_ips 0
                local dom email ca_opt cf_tok resolved confirm ip_matched
                while true; do
                    if [[ "$acme_mode" == "2" ]]; then
                        read -rp "请输入托管在 Cloudflare 的具体子域名 (如 hy2.example.com，不支持通配符 *): " dom </dev/tty
                    else
                        read -rp "请输入已解析到本机的域名: " dom </dev/tty
                    fi
                    dom=$(sanitize_domain "$dom")
                    if [[ -z "$dom" || "$dom" != *.* ]]; then
                        red "域名格式无效，请重新输入！"
                        continue
                    fi
                    if [[ "$dom" == *"*"* ]]; then
                        red "请填写具体域名 (如 hy2.example.com)，暂不支持通配符域名！"
                        continue
                    fi

                    resolved=$(resolve_domain_ips "$dom")
                    ip_matched=0
                    [[ -n "$IPV4" && "$resolved" == *"$IPV4"* ]] && ip_matched=1
                    [[ -n "$IPV6" && "$resolved" == *"$IPV6"* ]] && ip_matched=1
                    if [[ $ip_matched -eq 1 ]]; then
                        green "域名解析校验通过: ${dom} -> ${resolved}"
                        break
                    else
                        if [[ "$acme_mode" == "2" ]]; then
                            yellow "提示: 域名 ${dom} 当前解析 (${resolved:-无}) 与本机公网 IP (${IPV4:-无} / ${IPV6:-无}) 不一致。DNS-01 证书可正常签发，但请确保后续添加 A/AAAA 记录指向本机以便客户端连接。"
                        else
                            yellow "警告: 域名 ${dom} 当前解析结果 (${resolved:-无}) 与本机公网 IP (${IPV4:-无} / ${IPV6:-无}) 不一致。"
                        fi
                        read -rp "是否继续使用该域名？[y/N]: " confirm </dev/tty
                        [[ "${confirm,,}" == "y" ]] && break
                    fi
                done

                if [[ "$acme_mode" == "1" ]]; then
                    if is_tcp_port_in_use 80 && is_tcp_port_in_use 443; then
                        yellow "提示: 检测到 TCP 80 与 443 均已被占用，HTTP/TLS 验证可能会失败，建议改用 Cloudflare DNS-01！"
                    fi
                    HY_ACME_TYPE="auto"
                    HY_CF_API_TOKEN=""
                else
                    yellow "提示: 请提供仅具备目标域名 [Zone - DNS - Edit] 权限的 Cloudflare API Token (切勿使用 Global API Key)。"
                    while true; do
                        read -rp "请输入 Cloudflare API Token: " cf_tok </dev/tty
                        cf_tok=$(printf '%s' "$cf_tok" | tr -d ' \t\r\n')
                        if [[ -n "$cf_tok" ]]; then
                            break
                        fi
                        red "Cloudflare API Token 不能为空，请重新输入！"
                    done
                    HY_ACME_TYPE="dns"
                    HY_CF_API_TOKEN="$cf_tok"
                fi

                read -rp "请输入 ACME 通知邮箱 (回车自动生成): " email </dev/tty
                [[ -z "$email" ]] && email="admin@${dom}"

                read -rp "请选择 ACME 签发机构 [1=letsencrypt(默认) / 2=zerossl]: " ca_opt </dev/tty
                if [[ "$ca_opt" == "2" ]]; then
                    HY_ACME_CA="zerossl"
                else
                    HY_ACME_CA="letsencrypt"
                fi

                HY_CERT_MODE="acme"
                HY_DOMAIN="$dom"
                HY_ACME_EMAIL="$email"
                HY_CERT_PATH=""
                HY_KEY_PATH=""
                HY_PIN_SHA256=""
                if [[ "$HY_ACME_TYPE" == "dns" ]]; then
                    green "已配置 Cloudflare DNS-01 ACME 证书模式 (域名: ${HY_DOMAIN} / CA: ${HY_ACME_CA} / Token: $(mask_secret "$HY_CF_API_TOKEN"))"
                else
                    green "已配置官方原生 ACME 证书模式 (域名: ${HY_DOMAIN} / CA: ${HY_ACME_CA})"
                fi
                break
                ;;
            3)
                local cp kp dom
                while true; do
                    read -rp "请输入证书公钥 (.crt/.pem) 绝对路径: " cp </dev/tty
                    [[ -s "$cp" ]] && break
                    red "文件不存在或为空，请重新输入！"
                done
                while true; do
                    read -rp "请输入证书私钥 (.key) 绝对路径: " kp </dev/tty
                    [[ -s "$kp" ]] && break
                    red "文件不存在或为空，请重新输入！"
                done
                while true; do
                    read -rp "请输入证书对应的域名: " dom </dev/tty
                    dom=$(sanitize_domain "$dom")
                    [[ -n "$dom" && "$dom" == *.* && "$dom" != *"*"* ]] && break
                    red "域名格式无效，请重新输入！"
                done

                bind_custom_cert "$cp" "$kp" "$dom"
                green "已绑定自定义证书 (域名: ${HY_DOMAIN})"
                break
                ;;
            *)
                red "无效选项，请输入 1、2 或 3！"
                ;;
        esac
    done
}

prompt_port() {
    local old_port="${1:-${HY_PORT:-}}"
    local old_hop_end="${2:-${HY_HOP_END:-}}"
    echo ""
    green "=================================================="
    green " 配置 Hysteria 2 监听端口 (默认极简单端口 / 可选原生端口跳跃)"
    green "=================================================="
    if [[ -n "$old_port" ]]; then
        if [[ -n "$old_hop_end" ]]; then
            echo -e " 当前配置: ${YELLOW}UDP ${old_port}-${old_hop_end} (原生端口跳跃)${PLAIN}"
        else
            echo -e " 当前配置: ${YELLOW}UDP ${old_port} (单端口)${PLAIN}"
        fi
    fi

    local p
    while true; do
        read -rp "请输入监听端口 [1-65535] (回车自动分配随机空闲端口): " p </dev/tty
        if [[ -z "$p" ]]; then
            p=$(pick_random_free_port "$old_port" 10000 55000)
            yellow "已自动分配空闲端口: ${p}"
        fi
        if ! is_valid_port "$p"; then
            red "端口必须为 1-65535 之间的整数！"
            continue
        fi
        if is_udp_port_in_use "$p" "$old_port"; then
            red "UDP 端口 ${p} 已被其他程序占用，请更换！"
            continue
        fi
        HY_PORT="$p"
        break
    done

    local hop_choice
    read -rp "是否启用官方原生端口跳跃 (listen 端口范围)? [y/N] (回车默认关闭，保持极简单端口): " hop_choice </dev/tty
    if [[ "${hop_choice,,}" != "y" ]]; then
        HY_HOP_ENABLE="0"
        HY_HOP_END=""
        green "监听端口已设置为: 单端口 UDP ${HY_PORT}"
        return 0
    fi

    if ! has_hopping_backend; then
        red "当前系统未检测到 nft 或 iptables，无法启用原生端口跳跃，已自动回退为单端口 UDP ${HY_PORT}！"
        HY_HOP_ENABLE="0"
        HY_HOP_END=""
        return 0
    fi

    if command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt -c >/dev/null 2>&1; then
        yellow "提示: 检测到容器环境，若宿主机限制 CAP_NET_ADMIN 或 netfilter 规则写入，原生端口跳跃可能启动失败。"
    fi

    if (( HY_PORT < 10000 || HY_PORT >= 65535 )); then
        yellow "安全约束: 为避免跳跃转发劫持低端口系统 UDP 服务，原生端口跳跃起始端口需位于 10000-65534。"
        local start_p
        while true; do
            read -rp "请输入跳跃起始端口 [10000-65534] (回车自动分配): " start_p </dev/tty
            if [[ -z "$start_p" ]]; then
                start_p=$(pick_random_free_port "$old_port" 20000 45000)
                yellow "已自动分配起始端口: ${start_p}"
            fi
            if ! is_valid_port "$start_p" || (( start_p < 10000 || start_p >= 65535 )); then
                red "起始端口必须为 10000-65534 之间的整数！"
                continue
            fi
            if is_udp_port_in_use "$start_p" "$old_port"; then
                red "UDP 端口 ${start_p} 已被占用，请更换！"
                continue
            fi
            HY_PORT="$start_p"
            break
        done
    fi

    local default_end=$(( HY_PORT + 10000 ))
    (( default_end > 65535 )) && default_end=65535

    local end_p conflict_p force_range
    while true; do
        read -rp "请输入跳跃结束端口 [$((HY_PORT + 1))-65535] (回车默认 ${default_end}): " end_p </dev/tty
        [[ -z "$end_p" ]] && end_p="$default_end"
        if ! is_valid_port "$end_p" || (( end_p <= HY_PORT )); then
            red "结束端口必须为 $((HY_PORT + 1))-65535 之间的整数！"
            continue
        fi
        conflict_p=$(find_udp_conflict_in_range "$HY_PORT" "$end_p" "$old_port")
        if [[ -n "$conflict_p" ]]; then
            yellow "警告: 范围 ${HY_PORT}-${end_p} 内检测到已有本机程序监听 UDP ${conflict_p}，启用跳跃将重定向该端口流量！"
            read -rp "是否仍强制使用该范围？[y/N]: " force_range </dev/tty
            [[ "${force_range,,}" != "y" ]] && continue
        fi
        HY_HOP_ENABLE="1"
        HY_HOP_END="$end_p"
        break
    done

    green "已启用官方原生端口跳跃: UDP ${HY_PORT}-${HY_HOP_END} (内核实听 ${HY_PORT}，由 $(get_hopping_backend_name) 自动重定向)"
}

prompt_pwd() {
    echo ""
    green "=================================================="
    green " 配置连接认证密码"
    green "=================================================="
    local pwd
    read -rp "请输入认证密码 (回车随机生成 24 位强密码): " pwd </dev/tty
    if [[ -z "$pwd" ]]; then
        pwd=$(openssl rand -hex 12)
    fi
    HY_AUTH_PWD="$pwd"
    green "认证密码已设置为: ${HY_AUTH_PWD}"
}

prompt_masq() {
    echo ""
    green "=================================================="
    green " 配置 HTTP/3 流量伪装站点"
    green "=================================================="
    if [[ "${HY_OBFS_ENABLE:-0}" == "1" ]]; then
        yellow "提示: 当前已开启 Salamander 混淆，按官方文档此时 HTTP/3 伪装不生效；保存后将在关闭混淆时自动启用。"
    fi
    local site
    while true; do
        read -rp "请输入伪装目标域名 (回车默认 www.bing.com): " site </dev/tty
        site=$(sanitize_domain "${site:-www.bing.com}")
        if [[ -n "$site" && "$site" == *.* ]]; then
            HY_MASQ_SITE="$site"
            green "伪装目标已设置为: https://${HY_MASQ_SITE}"
            break
        fi
        red "域名格式无效，请重新输入！"
    done
}

prompt_obfs() {
    echo ""
    green "=================================================="
    green " 配置 Salamander 流量混淆 (对抗精准 QUIC 识别)"
    green "=================================================="
    echo -e " 当前状态: $([[ "${HY_OBFS_ENABLE:-0}" == "1" ]] && echo -e "${GREEN}已开启 (密码: ${HY_OBFS_PWD})${PLAIN}" || echo -e "${YELLOW}已关闭 (默认，纯标准 HTTP/3 伪装)${PLAIN}")"
    echo -e " ${GREEN}1.${PLAIN} 关闭 Salamander 混淆 (默认，启用标准 HTTP/3 伪装)"
    echo -e " ${GREEN}2.${PLAIN} 开启 Salamander 混淆 (适合 QUIC 握手被精准拦截的网络，开启后将自动停用 HTTP/3 伪装)"

    local choice opwd
    while true; do
        read -rp "请选择 [1-2]: " choice </dev/tty
        case "$choice" in
            1)
                HY_OBFS_ENABLE="0"
                HY_OBFS_PWD=""
                yellow "已关闭 Salamander 混淆，已恢复 HTTP/3 伪装。"
                break
                ;;
            2)
                read -rp "请输入混淆密码 (回车随机生成 24 位强密码): " opwd </dev/tty
                [[ -z "$opwd" ]] && opwd=$(openssl rand -hex 12)
                HY_OBFS_ENABLE="1"
                HY_OBFS_PWD="$opwd"
                green "已开启 Salamander 混淆，密码: ${HY_OBFS_PWD}"
                break
                ;;
            *)
                red "无效选项，请输入 1 或 2！"
                ;;
        esac
    done
}

# -------------------- 核心功能模块 --------------------

action_install() {
    local has_meta=0
    local prev_port="" prev_hop_enable="0" prev_hop_end="" prev_pwd=""
    local reuse_port_pwd=0

    # 1. 已安装拦截：展示状态与链接，默认取消防止误覆盖
    if [[ -x "$BIN_PATH" && ( -f "$CONF_FILE" || -f "$META_FILE" ) ]]; then
        local cur_ver=""
        cur_ver=$(get_local_core_version)
        [[ -z "$cur_ver" ]] && cur_ver="未知"

        if load_meta 2>/dev/null && [[ -n "${HY_PORT:-}" ]]; then
            has_meta=1
            prev_port="${HY_PORT:-}"
            prev_hop_enable="${HY_HOP_ENABLE:-0}"
            [[ "$prev_hop_enable" == "1" ]] && prev_hop_end="${HY_HOP_END:-}"
            prev_pwd="${HY_AUTH_PWD:-}"
        fi

        echo ""
        yellow "检测到当前 VPS 已安装 Hysteria 2 服务！"
        echo -e " 服务状态 : $(get_service_status_text)   /   内核版本 : ${YELLOW}${cur_ver}${PLAIN}"

        if [[ $has_meta -eq 1 ]]; then
            action_show_conf 1
        else
            echo "--------------------------------------------------------------------------------"
            echo -e " 配置文件 : ${CYAN}${CONF_FILE}${PLAIN} (未检测到本脚本元数据，可能由其他脚本安装)"
            echo "--------------------------------------------------------------------------------"
        fi

        local reinstall_opt=""
        read -rp "是否继续重新安装 / 覆盖部署？[y/N] (回车默认取消): " reinstall_opt </dev/tty
        if [[ "${reinstall_opt,,}" != "y" ]]; then
            green "已保留现有 Hysteria 2 服务，未做任何修改。"
            return 0
        fi

        if [[ $has_meta -eq 1 && -n "$prev_port" && -n "$prev_pwd" ]]; then
            local prev_port_desc="UDP ${prev_port}"
            [[ "$prev_hop_enable" == "1" && -n "$prev_hop_end" ]] && prev_port_desc="UDP ${prev_port}-${prev_hop_end} (原生跳跃)"

            local reuse_opt=""
            read -rp "是否沿用原来的端口 (${prev_port_desc}) 和密码 (${prev_pwd})？[Y/n] (回车默认沿用): " reuse_opt </dev/tty
            if [[ "${reuse_opt,,}" != "n" ]]; then
                reuse_port_pwd=1
            fi
        fi
    fi

    # 2. 正常部署 / 覆盖重装流程
    ensure_base_deps
    persist_self_script || true

    green "正在并发探测本机公网 IP..."
    get_public_ips 1
    if [[ -z "$IPV4" && -z "$IPV6" ]]; then
        red "错误: 无法获取本机公网 IPv4 或 IPv6，请检查网络连接！"
        return 1
    fi

    optimize_network_kernel
    install_or_upgrade_core 0 || return 1

    HY_PORT=""
    HY_HOP_ENABLE="0"
    HY_HOP_END=""
    HY_AUTH_PWD=""
    HY_OBFS_ENABLE="0"
    HY_OBFS_PWD=""
    HY_ACME_TYPE="auto"
    HY_CF_API_TOKEN=""

    prompt_cert || return 1

    if [[ $reuse_port_pwd -eq 1 ]]; then
        if ! systemctl is-active --quiet hysteria-server.service 2>/dev/null && is_udp_port_in_use "$prev_port"; then
            yellow "警告: 原端口 UDP ${prev_port} 当前已被其他程序占用，无法直接沿用，请重新配置端口。"
            prompt_port "$prev_port" "$prev_hop_end"
        else
            HY_PORT="$prev_port"
            HY_HOP_ENABLE="$prev_hop_enable"
            HY_HOP_END="$prev_hop_end"
            if [[ "$HY_HOP_ENABLE" == "1" && -n "$HY_HOP_END" ]]; then
                green "已沿用原端口配置: UDP ${HY_PORT}-${HY_HOP_END} (原生端口跳跃)"
            else
                green "已沿用原端口配置: UDP ${HY_PORT} (单端口)"
            fi
        fi
        HY_AUTH_PWD="$prev_pwd"
        green "已沿用原连接密码: ${HY_AUTH_PWD}"
    else
        prompt_port "$prev_port" "$prev_hop_end"
        prompt_pwd
    fi

    prompt_masq

    rebuild_configs "$prev_port" "$prev_hop_end"
    persist_self_script || true
    restart_and_verify && action_show_conf 0
}

# 无人值守 --auto 极速部署模式
# 支持环境变量: HY_PORT, HY_HOP_RANGE(如20000-30000), HY_DOMAIN, HY_CF_TOKEN, HY_ACME_CA, HY_SNI, HY_EMAIL, HY_PASS, HY_MASQ, HY_OBFS, HY_AUTO_SYNC(daily/weekly), HY_AUTO_UPDATE_SCRIPT(daily/weekly)
action_auto_install() {
    local env_port="${HY_PORT:-}"
    local env_hop_range="${HY_HOP_RANGE:-}"
    local env_domain="${HY_DOMAIN:-}"
    local env_cf_token="${HY_CF_TOKEN:-}"
    local env_acme_ca="${HY_ACME_CA:-letsencrypt}"
    local env_sni="${HY_SNI:-www.bing.com}"
    local env_email="${HY_EMAIL:-}"
    local env_pwd="${HY_PASS:-${HY_AUTH_PWD:-}}"
    local env_masq="${HY_MASQ:-www.bing.com}"
    local env_obfs="${HY_OBFS:-}"
    local env_auto_sync="${HY_AUTO_SYNC:-}"
    local env_auto_update_script="${HY_AUTO_UPDATE_SCRIPT:-}"

    cyan "=================================================="
    cyan " Hysteria 2 无人值守极速部署模式 (v${SCRIPT_VERSION})"
    cyan "=================================================="

    ensure_base_deps
    persist_self_script || true

    green "[1/4] 并发探测公网 IP 与网络调优..."
    get_public_ips 1
    if [[ -z "$IPV4" && -z "$IPV6" ]]; then
        red "错误: 无法获取本机公网 IPv4 或 IPv6，部署中止！"
        exit 1
    fi
    optimize_network_kernel

    local prev_port="" prev_hop_end=""
    if load_meta 2>/dev/null; then
        prev_port="${HY_PORT:-}"
        [[ "${HY_HOP_ENABLE:-0}" == "1" ]] && prev_hop_end="${HY_HOP_END:-}"
    fi

    HY_HOP_ENABLE="0"
    HY_HOP_END=""
    HY_ACME_TYPE="auto"
    HY_CF_API_TOKEN=""
    HY_OBFS_ENABLE="0"
    HY_OBFS_PWD=""

    green "[2/4] 下载并校验 Hysteria 2 官方最新核心..."
    install_or_upgrade_core 0 || exit 1

    green "[3/4] 自动生成证书与节点配置..."
    if [[ -n "$env_domain" ]]; then
        env_domain=$(sanitize_domain "$env_domain")
        if [[ -z "$env_domain" || "$env_domain" != *.* || "$env_domain" == *"*"* ]]; then
            red "错误: 环境变量 HY_DOMAIN (${env_domain}) 无效或包含通配符！"
            exit 1
        fi
        HY_CERT_MODE="acme"
        HY_DOMAIN="$env_domain"
        HY_ACME_EMAIL="${env_email:-admin@${env_domain}}"
        [[ "${env_acme_ca,,}" == "zerossl" ]] && HY_ACME_CA="zerossl" || HY_ACME_CA="letsencrypt"
        if [[ -n "$env_cf_token" ]]; then
            HY_ACME_TYPE="dns"
            HY_CF_API_TOKEN=$(printf '%s' "$env_cf_token" | tr -d ' \t\r\n')
        else
            HY_ACME_TYPE="auto"
            HY_CF_API_TOKEN=""
        fi
        HY_CERT_PATH=""
        HY_KEY_PATH=""
        HY_PIN_SHA256=""
    else
        env_sni=$(sanitize_domain "$env_sni")
        [[ -z "$env_sni" ]] && env_sni="www.bing.com"
        generate_selfsigned_cert "$env_sni" || exit 1
    fi

    if [[ -n "$env_hop_range" ]]; then
        if ! has_hopping_backend; then
            red "错误: 当前系统缺失 nft/iptables，无法启用 HY_HOP_RANGE (${env_hop_range})！"
            exit 1
        fi
        if [[ ! "$env_hop_range" =~ ^([0-9]+)-([0-9]+)$ ]]; then
            red "错误: HY_HOP_RANGE 格式无效，应为 起始端口-结束端口 (如 20000-30000)！"
            exit 1
        fi
        local h_start="${BASH_REMATCH[1]}"
        local h_end="${BASH_REMATCH[2]}"
        if ! is_valid_port "$h_start" || ! is_valid_port "$h_end" || (( h_start < 10000 || h_end <= h_start )); then
            red "错误: HY_HOP_RANGE (${env_hop_range}) 需满足 10000 <= 起始 < 结束 <= 65535！"
            exit 1
        fi
        if is_udp_port_in_use "$h_start" "$prev_port"; then
            red "错误: 跳跃起始端口 UDP ${h_start} 已被占用！"
            exit 1
        fi
        HY_PORT="$h_start"
        HY_HOP_ENABLE="1"
        HY_HOP_END="$h_end"
    elif [[ -n "$env_port" ]]; then
        if ! is_valid_port "$env_port"; then
            red "错误: 环境变量 HY_PORT (${env_port}) 无效！"
            exit 1
        fi
        if is_udp_port_in_use "$env_port" "$prev_port"; then
            red "错误: 指定端口 UDP ${env_port} 已被占用！"
            exit 1
        fi
        HY_PORT="$env_port"
    else
        HY_PORT=$(pick_random_free_port "$prev_port" 10000 55000)
    fi

    if [[ -n "$env_pwd" ]]; then
        HY_AUTH_PWD="$env_pwd"
    else
        HY_AUTH_PWD=$(openssl rand -hex 12)
    fi

    HY_MASQ_SITE=$(sanitize_domain "$env_masq")
    [[ -z "$HY_MASQ_SITE" ]] && HY_MASQ_SITE="www.bing.com"

    if [[ -n "$env_obfs" && "$env_obfs" != "0" && "${env_obfs,,}" != "false" ]]; then
        HY_OBFS_ENABLE="1"
        if [[ "$env_obfs" == "1" || "${env_obfs,,}" == "true" ]]; then
            HY_OBFS_PWD=$(openssl rand -hex 12)
        else
            HY_OBFS_PWD="$env_obfs"
        fi
    else
        HY_OBFS_ENABLE="0"
        HY_OBFS_PWD=""
    fi

    rebuild_configs "$prev_port" "$prev_hop_end"
    persist_self_script || true

    case "${env_auto_sync,,}" in
        daily)  enable_auto_update_timer daily || true ;;
        weekly) enable_auto_update_timer weekly || true ;;
    esac

    case "${env_auto_update_script,,}" in
        daily)  enable_script_auto_update_timer daily || true ;;
        weekly) enable_script_auto_update_timer weekly || true ;;
    esac

    green "[4/4] 启动服务并输出节点链接..."
    restart_and_verify || exit 1
    action_show_conf 1
    green "后续随时输入 hy2 即可唤出管理菜单。"
}

action_quick_change_port() {
    if ! load_meta; then
        red "尚未安装或未检测到节点配置，请先执行选项 1 安装！"
        return 1
    fi

    local old_port="$HY_PORT"
    local old_hop_enable="${HY_HOP_ENABLE:-0}"
    local old_hop_end=""
    [[ "$old_hop_enable" == "1" ]] && old_hop_end="${HY_HOP_END:-}"

    prompt_port "$old_port" "$old_hop_end"

    if [[ "$HY_PORT" == "$old_port" && "${HY_HOP_ENABLE:-0}" == "$old_hop_enable" && "${HY_HOP_END:-}" == "$old_hop_end" ]]; then
        yellow "端口与跳跃设置未发生变化，无需重启。"
        return 0
    fi

    rebuild_configs "$old_port" "$old_hop_end"
    if restart_and_verify; then
        if [[ "${HY_HOP_ENABLE:-0}" == "1" ]]; then
            green "已切换为原生端口跳跃 UDP ${HY_PORT}-${HY_HOP_END}，全部客户端配置与链接已同步更新！"
            yellow "提示: 如 VPS 控制台开启了外部安全组，请同步放行 UDP ${HY_PORT}-${HY_HOP_END}。"
        else
            green "已切换为单端口 UDP ${HY_PORT}，全部客户端配置与链接已同步更新！"
            yellow "提示: 如 VPS 控制台开启了外部安全组，请同步放行 UDP ${HY_PORT}。"
        fi
        action_show_conf 0
    fi
}

# 一键体检功能
action_health_check() {
    echo ""
    echo "================================================================================"
    cyan " Hysteria 2 一键运行体检报告"
    echo "================================================================================"

    local status_str pid="" rss_kb="" rss_mb="N/A" cpu_pct="N/A" run_user="N/A" uptime_str="N/A"
    status_str=$(get_service_status_text)
    if systemctl is-active --quiet hysteria-server.service 2>/dev/null; then
        pid=$(systemctl show -p MainPID hysteria-server.service 2>/dev/null | cut -d= -f2)
        if [[ -n "$pid" && "$pid" != "0" ]]; then
            read -r run_user cpu_pct rss_kb <<< "$(ps -p "$pid" -o user=,%cpu=,rss= 2>/dev/null)"
            if [[ "$rss_kb" =~ ^[0-9]+$ ]]; then
                rss_mb=$(awk -v kb="$rss_kb" 'BEGIN {printf "%.1f MB", kb/1024}')
            fi
            uptime_str=$(ps -p "$pid" -o etime= 2>/dev/null | awk '{$1=$1;print}')
        fi
    fi

    local cur_ver
    cur_ver=$(get_local_core_version)
    [[ -z "$cur_ver" ]] && cur_ver="未安装"

    echo -e " 1. 核心版本   : ${YELLOW}${cur_ver}${PLAIN}  |  内核同步: $(get_auto_update_status_text)"
    echo -e "    脚本版本   : ${YELLOW}v${SCRIPT_VERSION}${PLAIN}  |  脚本同步: $(get_script_auto_update_status_text)"
    echo -e " 2. 服务状态   : ${status_str} (PID: ${pid:-无} / 运行用户: ${run_user} / 已运行: ${uptime_str})"
    echo -e " 3. 资源占用   : 内存 ${CYAN}${rss_mb}${PLAIN}  |  CPU ${CYAN}${cpu_pct}%${PLAIN}"

    local ufw_check="" fwd_check="" udp_desc=""
    if load_meta 2>/dev/null && [[ -n "${HY_PORT:-}" ]]; then
        if [[ "${HY_HOP_ENABLE:-0}" == "1" && -n "${HY_HOP_END:-}" ]]; then
            ufw_check="${HY_PORT}:${HY_HOP_END}/udp"
            fwd_check="${HY_PORT}-${HY_HOP_END}/udp"
            udp_desc="UDP ${HY_PORT}-${HY_HOP_END}"
            if is_udp_port_listening "$HY_PORT"; then
                echo -e " 4. 端口监听   : ${GREEN}正常监听 UDP ${HY_PORT}${PLAIN} (跳跃范围 ${HY_PORT}-${HY_HOP_END} / 后端: $(get_hopping_backend_name))"
            else
                echo -e " 4. 端口监听   : ${RED}未检测到起始端口 UDP ${HY_PORT} 监听！${PLAIN}"
            fi
        else
            ufw_check="${HY_PORT}/udp"
            fwd_check="${HY_PORT}/udp"
            udp_desc="UDP ${HY_PORT}"
            if is_udp_port_listening "$HY_PORT"; then
                echo -e " 4. 端口监听   : ${GREEN}正常监听 UDP ${HY_PORT} (极简单端口)${PLAIN}"
            else
                echo -e " 4. 端口监听   : ${RED}未检测到 UDP ${HY_PORT} 监听！${PLAIN}"
            fi
        fi

        local cert_detail=""
        if [[ "$HY_CERT_MODE" == "selfsigned" ]]; then
            cert_detail="${HY_DOMAIN} / $([[ -n "${HY_PIN_SHA256:-}" ]] && echo "pinSHA256 已启用" || echo "无 pinSHA256")"
        elif [[ "$HY_CERT_MODE" == "acme" ]]; then
            if [[ "${HY_ACME_TYPE:-auto}" == "dns" ]]; then
                cert_detail="${HY_DOMAIN} / CF DNS-01 (${HY_ACME_CA})"
            else
                cert_detail="${HY_DOMAIN} / HTTP-TLS (${HY_ACME_CA})"
            fi
        else
            cert_detail="${HY_DOMAIN} / 自定义证书"
        fi
        echo -e " 5. 证书与混淆 : 模式=${YELLOW}${HY_CERT_MODE}${PLAIN} (${cert_detail}) | Salamander=$([[ "${HY_OBFS_ENABLE:-0}" == "1" ]] && echo -e "${GREEN}开启${PLAIN}" || echo -e "${YELLOW}关闭${PLAIN}")"
    else
        echo -e " 4. 端口监听   : ${YELLOW}未找到配置元数据${PLAIN}"
    fi

    local rmem_max wmem_max cc qdisc
    rmem_max=$(sysctl -n net.core.rmem_max 2>/dev/null || echo "N/A")
    wmem_max=$(sysctl -n net.core.wmem_max 2>/dev/null || echo "N/A")
    cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "N/A")
    qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "N/A")
    echo -e " 6. UDP 缓冲区 : rmem_max=${CYAN}${rmem_max}${PLAIN} / wmem_max=${CYAN}${wmem_max}${PLAIN}"
    echo -e " 7. TCP 拥塞   : 算法=${CYAN}${cc}${PLAIN} / 队列=${CYAN}${qdisc}${PLAIN}"

    local fw_info="未启用本机拦截防火墙 (直通)"
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        if [[ -n "$ufw_check" ]] && ufw status 2>/dev/null | grep -Eq "(^|[[:space:]])${ufw_check}([[:space:]]|$)"; then
            fw_info="UFW 活跃，已放行 ${ufw_check}"
        else
            fw_info="UFW 活跃，但未找到 ${ufw_check:-?} 放行记录！"
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        if [[ -n "$fwd_check" ]] && firewall-cmd --list-ports 2>/dev/null | grep -Eq "(^|[[:space:]])${fwd_check}([[:space:]]|$)"; then
            fw_info="Firewalld 活跃，已放行 ${fwd_check}"
        else
            fw_info="Firewalld 活跃，但未找到 ${fwd_check:-?} 放行记录！"
        fi
    elif command -v iptables >/dev/null 2>&1 && iptables -L HY2_INPUT >/dev/null 2>&1; then
        fw_info="iptables 已启用 HY2_INPUT 放行链 (${udp_desc:-?})"
    elif nftables_has_standalone_input_drop; then
        fw_info="检测到独立 nftables 入站丢弃策略 (请确认已放行 ${udp_desc:-?})"
    fi
    echo -e " 8. 本机防火墙 : ${CYAN}${fw_info}${PLAIN}"
    echo -e " 9. WARP 出口  : $(get_hy_warp_mode_text) | 引擎: $(get_warp_status_text)"
    echo -e "10. 静态 ISP   : $(get_isp_mode_text)"
    echo -e "11. Reality节点: $(get_xray_summary_text)"
    if [[ -x "$XRAY_BIN" ]] && load_xray_meta 2>/dev/null; then
        local xr_pid="" xr_rss="N/A" xr_cpu="N/A"
        if systemctl is-active --quiet xray-reality.service 2>/dev/null; then
            xr_pid=$(systemctl show -p MainPID xray-reality.service 2>/dev/null | cut -d= -f2)
            if [[ -n "$xr_pid" && "$xr_pid" != "0" ]]; then
                read -r _ xr_cpu xr_rss <<< "$(ps -p "$xr_pid" -o user=,%cpu=,rss= 2>/dev/null)"
                [[ "$xr_rss" =~ ^[0-9]+$ ]] && xr_rss=$(awk -v kb="$xr_rss" 'BEGIN {printf "%.1f MB", kb/1024}')
            fi
        fi
        local xr_tcp_st="${RED}未监听${PLAIN}"
        is_tcp_port_in_use "${XR_PORT:-}" && xr_tcp_st="${GREEN}监听 TCP ${XR_PORT}${PLAIN}"
        echo -e "    Reality详情: ${xr_tcp_st} | 内存 ${CYAN}${xr_rss}${PLAIN} / CPU ${CYAN}${xr_cpu}%${PLAIN} | 屏蔽BT=$([[ "${XR_BAN_BT:-1}" == "1" ]] && echo "开" || echo "关") | 联动出口=$([[ "${XR_FOLLOW_OUTBOUND:-1}" == "1" ]] && echo "跟随Hy2" || echo "独立直连")"
    fi
    echo "================================================================================"
}

action_service_control() {
    if [[ ! -x "$BIN_PATH" ]]; then
        red "尚未安装 Hysteria 2！"
        pause
        return 1
    fi
    load_meta 2>/dev/null || true
    while true; do
        echo ""
        cyan "--- 服务控制与体检 [当前状态: $(get_service_status_text)] ---"
        echo -e " ${GREEN}1.${PLAIN} 启动服务"
        echo -e " ${GREEN}2.${PLAIN} 停止服务"
        echo -e " ${GREEN}3.${PLAIN} 重启服务并校验监听"
        echo -e " ${GREEN}4.${PLAIN} 查看最近 30 条运行日志"
        echo -e " ${GREEN}5.${PLAIN} 一键运行体检 (内存 / 端口 / 跳跃 / 缓冲区 / 防火墙)"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        read -rp "请选择 [0-5]: " opt </dev/tty
        case "$opt" in
            1) systemctl start hysteria-server && green "已启动。" || red "启动失败！" ;;
            2) systemctl stop hysteria-server && yellow "已停止。" ;;
            3) restart_and_verify ;;
            4) journalctl -u hysteria-server.service -n 30 --no-pager ;;
            5) action_health_check ;;
            0) break ;;
            *) red "无效选项，请重新输入！" ;;
        esac
    done
}

action_modify_conf() {
    if ! load_meta; then
        red "未检测到配置元数据 (${META_FILE})，请先执行完整安装！"
        pause
        return 1
    fi

    while true; do
        local obfs_label="关闭"
        [[ "${HY_OBFS_ENABLE:-0}" == "1" ]] && obfs_label="开启"

        local port_label="UDP ${HY_PORT} (单端口)"
        [[ "${HY_HOP_ENABLE:-0}" == "1" && -n "${HY_HOP_END:-}" ]] && port_label="UDP ${HY_PORT}-${HY_HOP_END} (原生跳跃)"

        local cert_label="${HY_CERT_MODE} / ${HY_DOMAIN}"
        if [[ "$HY_CERT_MODE" == "acme" ]]; then
            cert_label="acme($( [[ "${HY_ACME_TYPE:-auto}" == "dns" ]] && echo "CF-DNS01" || echo "HTTP/TLS" )) / ${HY_DOMAIN}"
        fi

        echo ""
        cyan "--- 修改其他节点配置 (修改后自动同步服务端权限与客户端链接) ---"
        echo -e " ${GREEN}1.${PLAIN} 监听端口与端口跳跃    (当前: ${YELLOW}${port_label}${PLAIN})"
        echo -e " ${GREEN}2.${PLAIN} 修改认证密码          (当前: ${YELLOW}${HY_AUTH_PWD}${PLAIN})"
        echo -e " ${GREEN}3.${PLAIN} 修改 TLS 证书模式     (当前: ${YELLOW}${cert_label}${PLAIN})"
        echo -e " ${GREEN}4.${PLAIN} 修改 HTTP 伪装网站    (当前: ${YELLOW}${HY_MASQ_SITE}${PLAIN})"
        echo -e " ${GREEN}5.${PLAIN} Salamander 流量混淆   (当前: ${YELLOW}${obfs_label}${PLAIN})"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        read -rp "请选择 [0-5]: " opt </dev/tty

        local changed=0
        local old_port="$HY_PORT"
        local old_hop_end=""
        [[ "${HY_HOP_ENABLE:-0}" == "1" ]] && old_hop_end="${HY_HOP_END:-}"

        case "$opt" in
            1) prompt_port "$old_port" "$old_hop_end"; changed=1 ;;
            2) prompt_pwd; changed=1 ;;
            3) prompt_cert && changed=1 ;;
            4) prompt_masq; changed=1 ;;
            5) prompt_obfs; changed=1 ;;
            0) break ;;
            *) red "无效选项，请重新输入！" ;;
        esac

        if [[ $changed -eq 1 ]]; then
            rebuild_configs "$old_port" "$old_hop_end"
            restart_and_verify
            green "服务端与所有客户端配置/分享链接已同步更新！"
        fi
    done
}

# 将 hysteria share --qr 输出的全块 ANSI 二维码无损压缩为纯 UTF-8 半块字符 (2模块标准留白保护，零背景色冲突)
compress_fullblock_qr_to_halfblock() {
    awk '
    BEGIN {
        rows = 0
        valid = 1
    }
    {
        line = $0
        sub(/\015$/, "", line)
        if (line !~ /\033\[[0-9;]*m/) next

        row_cnt = 0
        delete row_bgs
        bg = ""
        i = 1
        n = length(line)
        space_run = 0

        while (i <= n) {
            ch = substr(line, i, 1)
            if (ch == "\033" && substr(line, i + 1, 1) == "[") {
                if (space_run > 0) {
                    if (bg == "" || space_run % 2 != 0) { valid = 0; break }
                    for (k = 0; k < space_run / 2; k++) {
                        row_cnt++
                        row_bgs[row_cnt] = bg
                    }
                    space_run = 0
                }
                j = i + 2
                while (j <= n && substr(line, j, 1) != "m") j++
                if (j > n) { valid = 0; break }
                seq = substr(line, i + 2, j - i - 2)
                if (seq == "" || seq == "0" || seq == "49") {
                    bg = ""
                } else {
                    bg = seq
                }
                i = j + 1
            } else if (ch == " ") {
                if (bg != "") space_run++
                i++
            } else {
                valid = 0
                break
            }
        }

        if (valid && space_run > 0) {
            if (bg == "" || space_run % 2 != 0) valid = 0
            else {
                for (k = 0; k < space_run / 2; k++) {
                    row_cnt++
                    row_bgs[row_cnt] = bg
                }
            }
        }

        if (!valid) exit 1
        if (row_cnt > 0) {
            rows++
            row_lens[rows] = row_cnt
            for (c = 1; c <= row_cnt; c++) {
                cell_bg[rows, c] = row_bgs[c]
            }
        }
    }
    END {
        if (!valid || rows < 21) exit 1
        cols = row_lens[1]
        if (cols < 21) exit 1
        diff = (rows > cols ? rows - cols : cols - rows)
        if (diff > 2) exit 1
        for (r = 1; r <= rows; r++) {
            if (row_lens[r] != cols) exit 1
        }

        # 以左上角 (1,1) 静默白边的样式作为基准亮色，自动兼容 16色/256色/真彩色
        light_bg = cell_bg[1, 1]
        dark_bg = ""
        for (r = 1; r <= rows; r++) {
            for (c = 1; c <= cols; c++) {
                if (cell_bg[r, c] != light_bg) {
                    if (dark_bg == "") dark_bg = cell_bg[r, c]
                    else if (cell_bg[r, c] != dark_bg) exit 1
                    grid[r, c] = 1
                } else {
                    grid[r, c] = 0
                }
            }
        }
        if (dark_bg == "") exit 1

        # 裁剪原有白边并统一留出 2 模块标准白边 (首行为纯白缓冲行，防止首行被终端裁切或吞掉上边框)
        top_trim = 1; bot_trim = rows; left_trim = 1; right_trim = cols
        while (top_trim <= rows) {
            has_dark = 0
            for (c = 1; c <= cols; c++) if (grid[top_trim, c] == 1) { has_dark = 1; break }
            if (has_dark) break
            top_trim++
        }
        while (bot_trim >= top_trim) {
            has_dark = 0
            for (c = 1; c <= cols; c++) if (grid[bot_trim, c] == 1) { has_dark = 1; break }
            if (has_dark) break
            bot_trim--
        }
        while (left_trim <= cols) {
            has_dark = 0
            for (r = top_trim; r <= bot_trim; r++) if (grid[r, left_trim] == 1) { has_dark = 1; break }
            if (has_dark) break
            left_trim++
        }
        while (right_trim >= left_trim) {
            has_dark = 0
            for (r = top_trim; r <= bot_trim; r++) if (grid[r, right_trim] == 1) { has_dark = 1; break }
            if (has_dark) break
            right_trim--
        }

        core_h = bot_trim - top_trim + 1
        core_w = right_trim - left_trim + 1
        if (core_h < 21 || core_w < 21 || core_h != core_w) exit 1

        margin = 2
        out_h = core_h + margin * 2
        out_w = core_w + margin * 2

        for (r = 1; r <= out_h; r++) {
            for (c = 1; c <= out_w; c++) {
                norm[r, c] = 0
            }
        }
        for (r = top_trim; r <= bot_trim; r++) {
            for (c = left_trim; c <= right_trim; c++) {
                norm[r - top_trim + 1 + margin, c - left_trim + 1 + margin] = grid[r, c]
            }
        }

        for (r = 1; r <= out_h; r += 2) {
            line_out = ""
            for (c = 1; c <= out_w; c++) {
                t = norm[r, c]
                b = (r + 1 <= out_h ? norm[r + 1, c] : 0)
                if (t == 1 && b == 1)      line_out = line_out "█"
                else if (t == 1 && b == 0) line_out = line_out "▀"
                else if (t == 0 && b == 1) line_out = line_out "▄"
                else                       line_out = line_out " "
            }
            print line_out
        }
    }'
}

build_mini_qr_yaml() {
    local out_yaml="$1"
    local primary_host=""
    if [[ "$HY_CERT_MODE" != "selfsigned" ]]; then
        primary_host="$HY_DOMAIN"
    elif [[ -n "${IPV4:-}" ]]; then
        primary_host="$IPV4"
    elif [[ -n "${IPV6:-}" ]]; then
        primary_host="[${IPV6}]"
    fi
    [[ -z "$primary_host" ]] && return 1

    local esc_pwd esc_domain esc_obfs
    esc_pwd=$(yaml_escape "$HY_AUTH_PWD")
    esc_domain=$(yaml_escape "$HY_DOMAIN")
    esc_obfs=$(yaml_escape "${HY_OBFS_PWD:-}")

    {
        if [[ "${HY_HOP_ENABLE:-0}" == "1" && -n "${HY_HOP_END:-}" ]]; then
            echo "server: \"${primary_host}:${HY_PORT}-${HY_HOP_END}\""
        else
            echo "server: \"${primary_host}:${HY_PORT}\""
        fi
        echo "auth: \"${esc_pwd}\""
        echo "tls:"
        echo "  sni: \"${esc_domain}\""
        echo "  insecure: true"
        if [[ "${HY_OBFS_ENABLE:-0}" == "1" && -n "${HY_OBFS_PWD:-}" ]]; then
            echo "obfs:"
            echo "  type: salamander"
            echo "  salamander:"
            echo "    password: \"${esc_obfs}\""
        fi
    } > "$out_yaml"
    return 0
}

print_qr_if_requested() {
    local qr_target="$1"
    local can_qr=0
    local qr_mode=""

    if command -v qrencode >/dev/null 2>&1 && [[ -s "$qr_target" ]]; then
        can_qr=1
        qr_mode="qrencode"
    elif [[ -x "$BIN_PATH" && -f "${CLIENT_DIR}/hy-client.yaml" ]] && "$BIN_PATH" share --help 2>&1 | grep -q -- '--qr'; then
        can_qr=1
        qr_mode="hysteria"
    fi

    if [[ $can_qr -eq 1 ]]; then
        local qr_opt="" qr_variant="mini"
        if [[ "$HY_CERT_MODE" == "selfsigned" && -n "${HY_PIN_SHA256:-}" ]]; then
            read -rp "是否在终端打印主节点二维码？[1=超小极简码(19行,默认) / 2=含指纹完整码(25行) / N=跳过]: " qr_opt </dev/tty
            case "${qr_opt,,}" in
                1|y|yes) qr_variant="mini" ;;
                2)       qr_variant="full" ;;
                *)       return 0 ;;
            esac
        else
            read -rp "是否在终端打印主节点二维码 (超小紧凑版)？[y/N]: " qr_opt </dev/tty
            [[ "${qr_opt,,}" == "y" || "$qr_opt" == "1" ]] || return 0
            qr_variant="full"
        fi

        echo ""
        cyan "请使用客户端扫描下方二维码:"
        if [[ "$qr_mode" == "qrencode" ]]; then
            local qr_url=""
            qr_url=$(tr -d '\015\012' < "$qr_target")
            if [[ "$qr_variant" == "mini" ]]; then
                qr_url=$(sed -E 's/&pinSHA256=[0-9a-fA-F]+//g' <<< "$qr_url")
            fi
            if ! printf '%s' "$qr_url" | qrencode -t UTF8 -l L -m 2 2>/dev/null; then
                printf '%s' "$qr_url" | qrencode -t ANSIUTF8 -l L -m 2 2>/dev/null || true
            fi
        else
            if [[ "${HY_HOP_ENABLE:-0}" == "1" ]]; then
                yellow "提示: 未安装 qrencode，以下二维码由官方 hysteria share 生成 (端口位为 :起-止 格式)；如扫码 App 报错请直接复制上方含 mport 的链接。"
            fi
            local share_cfg="${CLIENT_DIR}/hy-client.yaml"
            local tmp_mini_yaml=""
            if [[ "$qr_variant" == "mini" ]]; then
                tmp_mini_yaml="/tmp/hy2_qr.$$.yaml"
                if build_mini_qr_yaml "$tmp_mini_yaml"; then
                    share_cfg="$tmp_mini_yaml"
                else
                    rm -f "$tmp_mini_yaml"
                    tmp_mini_yaml=""
                fi
            fi

            local raw_qr="" compact_qr=""
            raw_qr=$("$BIN_PATH" share -c "$share_cfg" --qr 2>/dev/null || true)
            [[ -n "$tmp_mini_yaml" ]] && rm -f "$tmp_mini_yaml"

            if [[ -n "$raw_qr" ]]; then
                if compact_qr=$(compress_fullblock_qr_to_halfblock <<< "$raw_qr") && [[ -n "$compact_qr" ]]; then
                    printf '%s\n' "$compact_qr"
                else
                    printf '%s\n' "$raw_qr" | grep -Ev '^hysteria2?://' || true
                fi
            fi
        fi
    fi
}

action_show_conf() {
    local non_interactive="${1:-0}"
    if ! load_meta; then
        red "未找到节点配置，请先安装 Hysteria 2！"
        return 1
    fi

    local mode_title="极简单端口模式"
    [[ "${HY_HOP_ENABLE:-0}" == "1" && -n "${HY_HOP_END:-}" ]] && mode_title="官方原生端口跳跃模式"

    echo ""
    echo "================================================================================"
    green " Hysteria 2 节点配置总览 (${mode_title})"
    echo "================================================================================"
    if [[ "$HY_CERT_MODE" == "acme" ]]; then
        if [[ "${HY_ACME_TYPE:-auto}" == "dns" ]]; then
            echo -e " 证书模式 : ${YELLOW}acme / Cloudflare DNS-01${PLAIN} (域名: ${HY_DOMAIN} / CA: ${HY_ACME_CA} / Token: $(mask_secret "$HY_CF_API_TOKEN"))"
        else
            echo -e " 证书模式 : ${YELLOW}acme / HTTP-TLS${PLAIN} (域名: ${HY_DOMAIN} / CA: ${HY_ACME_CA})"
        fi
    else
        echo -e " 证书模式 : ${YELLOW}${HY_CERT_MODE}${PLAIN} (SNI/域名: ${HY_DOMAIN})"
    fi

    if [[ "$HY_CERT_MODE" == "selfsigned" && -n "${HY_PIN_SHA256:-}" ]]; then
        echo -e " 证书指纹 : ${CYAN}${HY_PIN_SHA256}${PLAIN} (已写入 pinSHA256)"
    fi

    if [[ "${HY_HOP_ENABLE:-0}" == "1" && -n "${HY_HOP_END:-}" ]]; then
        echo -e " 监听端口 : ${YELLOW}UDP ${HY_PORT}-${HY_HOP_END}${PLAIN} (内核实听 ${HY_PORT} / 原生端口跳跃)"
    else
        echo -e " 监听端口 : ${YELLOW}UDP ${HY_PORT}${PLAIN} (单端口)"
    fi

    echo -e " 连接密码 : ${YELLOW}${HY_AUTH_PWD}${PLAIN}"
    if [[ "${HY_OBFS_ENABLE:-0}" == "1" ]]; then
        echo -e " 流量混淆 : ${GREEN}Salamander 已开启${PLAIN} (密码: ${YELLOW}${HY_OBFS_PWD}${PLAIN})"
        echo -e " 伪装站点 : ${YELLOW}已自动停用 (启用混淆时 HTTP/3 伪装不生效)${PLAIN}"
    else
        echo -e " 流量混淆 : ${YELLOW}未开启 (标准 HTTP/3 伪装)${PLAIN}"
        echo -e " 伪装站点 : ${YELLOW}https://${HY_MASQ_SITE}${PLAIN}"
    fi
    if [[ "${HY_WARP_MODE:-off}" != "off" ]]; then
        echo -e " WARP 出口: $(get_hy_warp_mode_text) (${CYAN}${HY_WARP_SOCKS_ADDR:-127.0.0.1:40000}${PLAIN})"
    fi
    if [[ "${HY_ISP_MODE:-off}" != "off" ]]; then
        echo -e " 静态 ISP : $(get_isp_mode_text)"
    fi
    echo "--------------------------------------------------------------------------------"
    echo -e " 客户端配置路径:"
    echo -e "  - 官方客户端 YAML : ${CYAN}${CLIENT_DIR}/hy-client.yaml${PLAIN}"
    echo -e "  - Clash/Mihomo    : ${CYAN}${CLIENT_DIR}/clash-meta.yaml${PLAIN}"
    echo "--------------------------------------------------------------------------------"
    yellow "一键导入分享链接 (Shadowrocket / v2rayN / Nekoray / Clash / Happ / Karing):"
    echo ""

    if [[ -f "${CLIENT_DIR}/url_domain.txt" ]]; then
        green "【域名节点 (推荐)】:"
        cat "${CLIENT_DIR}/url_domain.txt"
        echo ""
    fi

    if [[ -f "${CLIENT_DIR}/url_v4.txt" ]]; then
        green "【IPv4 节点】:"
        cat "${CLIENT_DIR}/url_v4.txt"
        echo ""
    fi

    if [[ -f "${CLIENT_DIR}/url_v6.txt" ]]; then
        green "【IPv6 节点】:"
        cat "${CLIENT_DIR}/url_v6.txt"
        echo ""
    fi

    if [[ "$non_interactive" != "1" ]]; then
        local qr_target=""
        [[ -f "${CLIENT_DIR}/url_domain.txt" ]] && qr_target="${CLIENT_DIR}/url_domain.txt"
        [[ -z "$qr_target" && -f "${CLIENT_DIR}/url_v4.txt" ]] && qr_target="${CLIENT_DIR}/url_v4.txt"
        [[ -z "$qr_target" && -f "${CLIENT_DIR}/url_v6.txt" ]] && qr_target="${CLIENT_DIR}/url_v6.txt"
        [[ -n "$qr_target" ]] && print_qr_if_requested "$qr_target"
    fi
    echo "================================================================================"
}

# -------------------- 官方内核同步更新与自动回滚 (Hy2 + Xray 双核统一同步) --------------------

core_check_and_upgrade() {
    local silent="${1:-0}"
    local has_hy2=0 has_xray=0 overall_rc=0
    [[ -x "$BIN_PATH" ]] && has_hy2=1
    [[ -x "$XRAY_BIN" ]] && has_xray=1

    if [[ $has_hy2 -eq 0 && $has_xray -eq 0 ]]; then
        red "尚未安装 Hysteria 2 或 Xray (VLESS-REALITY)，请先安装！"
        return 1
    fi

    if [[ $has_hy2 -eq 1 ]]; then
        cyan ">>> 检查 Hysteria 2 官方内核..."
        hy2_core_check_and_upgrade "$silent" || overall_rc=1
    fi

    if [[ $has_xray -eq 1 ]]; then
        echo ""
        cyan ">>> 检查 Xray (VLESS-REALITY) 官方内核..."
        xray_core_check_and_upgrade "$silent" || overall_rc=1
    fi
    return $overall_rc
}

hy2_core_check_and_upgrade() {
    local silent="${1:-0}"
    if [[ ! -x "$BIN_PATH" ]]; then
        red "尚未安装 Hysteria 2，请先安装！"
        return 1
    fi

    load_meta 2>/dev/null || true

    local local_ver latest_ver
    local_ver=$(get_local_core_version)
    latest_ver=$(get_latest_core_version)

    echo -e " 当前核心版本: ${YELLOW}${local_ver:-未知}${PLAIN}"
    echo -e " 官方最新版本: ${GREEN}${latest_ver:-获取失败}${PLAIN}"

    if [[ -z "$latest_ver" ]]; then
        red "无法获取官方最新版本信息，已中止本次同步并保持当前内核运行。"
        return 1
    fi

    if [[ -n "$local_ver" && "$local_ver" == "$latest_ver" ]]; then
        green "当前版本 (${local_ver}) 已与官方最新版保持同步，无需重复更新。"
        return 0
    fi

    if [[ "$silent" == "0" ]]; then
        local confirm
        read -rp "发现官方新版本 (${latest_ver})，是否立即热更新？[Y/n]: " confirm </dev/tty
        [[ "${confirm,,}" == "n" ]] && return 0
    fi

    local was_active=0
    systemctl is-active --quiet hysteria-server.service 2>/dev/null && was_active=1

    local backup_bin="${BIN_PATH}.bak.$$"
    cp -f "$BIN_PATH" "$backup_bin" 2>/dev/null || true

    if ! install_or_upgrade_core "$silent"; then
        rm -f "$backup_bin"
        return 1
    fi

    if [[ $was_active -eq 1 || "$silent" == "0" ]]; then
        if ! restart_and_verify; then
            if [[ -x "$backup_bin" ]]; then
                red "新内核启动异常，正在自动回滚至升级前版本 (${local_ver:-backup})..."
                mv -f "$backup_bin" "$BIN_PATH"
                chmod 755 "$BIN_PATH"
                fix_selinux_contexts
                systemctl restart hysteria-server.service >/dev/null 2>&1 || true
            fi
            return 1
        fi
    fi

    rm -f "$backup_bin"
    green "Hysteria 2 官方内核同步完成: ${local_ver:-unknown} -> ${latest_ver}"
    return 0
}

enable_auto_update_timer() {
    local cycle="${1:-weekly}"
    local on_calendar="Sun *-*-* 04:00:00"
    local desc_text="每周日凌晨 04:00 左右"

    if [[ "$cycle" == "daily" ]]; then
        on_calendar="*-*-* 04:00:00"
        desc_text="每天凌晨 04:00 左右"
    fi

    if ! persist_self_script || [[ ! -f "$SELF_PATH" ]]; then
        red "错误: 无法持久化本地脚本 (${SELF_PATH})，无法创建自动同步服务！"
        return 1
    fi

    local sd_ver="" delay_line="RandomizedDelaySec=1800"
    sd_ver=$(get_systemd_version)
    if [[ "$sd_ver" =~ ^[0-9]+$ ]] && (( sd_ver < 229 )); then
        delay_line=""
    fi

    cat > "$AUTO_UPDATE_SERVICE" << EOF
[Unit]
Description=Hysteria 2 Official Core Auto Sync
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash ${SELF_PATH} --auto-update-core
EOF

    {
        echo "[Unit]"
        echo "Description=Hysteria 2 Official Core Auto Sync Timer"
        echo ""
        echo "[Timer]"
        echo "OnCalendar=${on_calendar}"
        [[ -n "$delay_line" ]] && echo "$delay_line"
        echo "Persistent=true"
        echo ""
        echo "[Install]"
        echo "WantedBy=timers.target"
    } > "$AUTO_UPDATE_TIMER"

    fix_selinux_contexts
    systemctl daemon-reload
    systemctl enable hysteria-update.timer >/dev/null 2>&1 || true
    systemctl start hysteria-update.timer >/dev/null 2>&1 || true
    green "已开启自动与官方保持同步更新 (${desc_text} 静默检查官方 Release，严格校验 SHA-256 并在异常时自动回滚)。"
}

disable_auto_update_timer() {
    systemctl stop hysteria-update.timer >/dev/null 2>&1 || true
    systemctl disable hysteria-update.timer >/dev/null 2>&1 || true
    rm -f "$AUTO_UPDATE_SERVICE" "$AUTO_UPDATE_TIMER"
    systemctl daemon-reload
    yellow "已关闭自动与官方同步更新定时器。"
}

action_auto_sync_menu() {
    while true; do
        local cur_ver
        cur_ver=$(get_local_core_version)
        [[ -z "$cur_ver" ]] && cur_ver="未安装"

        echo ""
        cyan "--- 自动与官方保持同步更新 [内核: ${cur_ver} / 状态: $(get_auto_update_status_text)] ---"
        echo -e " ${GREEN}1.${PLAIN} 开启【每日】自动同步官方最新版 (每天 04:00 检查并安全热更新)"
        echo -e " ${GREEN}2.${PLAIN} 开启【每周】自动同步官方最新版 (每周日 04:00 检查并安全热更新)"
        echo -e " ${GREEN}3.${PLAIN} 立即执行一次严格同步测试 (校验 SHA-256 + 异常自动回滚)"
        echo -e " ${GREEN}4.${PLAIN} 查看下次触发时间与最近同步日志"
        echo -e " ${GREEN}5.${PLAIN} 关闭自动同步更新"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        read -rp "请选择 [0-5]: " opt </dev/tty
        case "$opt" in
            1) enable_auto_update_timer daily ;;
            2) enable_auto_update_timer weekly ;;
            3) core_check_and_upgrade 1 ;;
            4)
                echo ""
                cyan "[定时器状态]"
                systemctl list-timers --all hysteria-update.timer --no-pager 2>/dev/null || yellow "定时器未启用。"
                echo ""
                cyan "[最近 25 条同步日志]"
                journalctl -u hysteria-update.service -n 25 --no-pager 2>/dev/null || yellow "暂无历史同步日志。"
                ;;
            5) disable_auto_update_timer ;;
            0) break ;;
            *) red "无效选项，请重新输入！" ;;
        esac
    done
}

# -------------------- 脚本自身升级 (双源独立校验 + 缓存落后自动回退 GitHub) --------------------

fetch_and_validate_script() {
    local url="$1"
    local dst="$2"
    local ts
    ts=$(date +%s)

    rm -f "$dst"
    if ! curl -fsSL -H "Cache-Control: no-cache" --connect-timeout 8 -m 20 "${url}?t=${ts}" -o "$dst" 2>/dev/null; then
        rm -f "$dst"
        return 1
    fi

    sed -i 's/\r$//' "$dst" 2>/dev/null || true

    local first_line=""
    IFS= read -r first_line < "$dst"
    if [[ "$first_line" != "#!/bin/bash"* ]]; then
        rm -f "$dst"
        return 2
    fi

    if ! bash -n "$dst" 2>/dev/null; then
        rm -f "$dst"
        return 3
    fi

    return 0
}

action_self_update() {
    local cli_mode="${1:-0}"
    local force_flag="${2:-0}"

    local tmp_primary="/tmp/hysteria.sh.primary.$$"
    local tmp_backup="/tmp/hysteria.sh.backup.$$"
    local chosen_file="" chosen_ver="" chosen_src=""
    local primary_ver="" backup_ver="" rc_p=1 rc_b=1

    green "正在检查管理脚本最新版本 (主源: ${SCRIPT_CUSTOM_URL})..."
    fetch_and_validate_script "$SCRIPT_CUSTOM_URL" "$tmp_primary"
    rc_p=$?
    if [[ $rc_p -eq 0 ]]; then
        primary_ver=$(grep -m1 '^SCRIPT_VERSION=' "$tmp_primary" 2>/dev/null | cut -d'"' -f2)
        chosen_file="$tmp_primary"
        chosen_ver="$primary_ver"
        chosen_src="主源 (${SCRIPT_CUSTOM_URL})"
    else
        case "$rc_p" in
            1) yellow "主源连接超时或不可达，正在切换至 GitHub Raw 备用源..." ;;
            2) yellow "主源返回内容异常 (非 Bash 脚本)，正在切换至 GitHub Raw 备用源..." ;;
            3) yellow "主源脚本语法校验未通过，正在切换至 GitHub Raw 备用源..." ;;
        esac
    fi

    # 若主源失败，或主源版本未高于本地（可能存在 CDN 缓存延迟），自动比对 GitHub Raw
    if [[ $rc_p -ne 0 ]] || ! version_gt "$primary_ver" "$SCRIPT_VERSION"; then
        if [[ $rc_p -eq 0 ]]; then
            cyan "主源当前为 v${primary_ver:-unknown}，同步检查 GitHub Raw 是否有更新版本..."
        fi
        fetch_and_validate_script "$SCRIPT_RAW_URL" "$tmp_backup"
        rc_b=$?
        if [[ $rc_b -eq 0 ]]; then
            backup_ver=$(grep -m1 '^SCRIPT_VERSION=' "$tmp_backup" 2>/dev/null | cut -d'"' -f2)
            if [[ -z "$chosen_file" ]] || version_gt "$backup_ver" "$chosen_ver"; then
                chosen_file="$tmp_backup"
                chosen_ver="$backup_ver"
                chosen_src="GitHub Raw (${SCRIPT_REPO})"
            fi
        fi
    fi

    if [[ -z "$chosen_file" || ! -s "$chosen_file" ]]; then
        rm -f "$tmp_primary" "$tmp_backup"
        red "主源与 GitHub 备用源均拉取或语法校验失败，为安全起见已放弃升级！"
        return 1
    fi

    echo -e " 选用更新源  : ${CYAN}${chosen_src}${PLAIN}"
    echo -e " 本地脚本版本: ${YELLOW}v${SCRIPT_VERSION}${PLAIN}"
    echo -e " 远程最新版本: ${GREEN}v${chosen_ver:-unknown}${PLAIN}"

    if [[ -n "$chosen_ver" ]] && ! version_gt "$chosen_ver" "$SCRIPT_VERSION"; then
        if [[ "$cli_mode" == "1" ]]; then
            if [[ "$force_flag" != "1" ]]; then
                green "当前已是最新稳定版本 (v${SCRIPT_VERSION})，无需重复升级。(如需强制覆写请加 --force)"
                rm -f "$tmp_primary" "$tmp_backup"
                return 0
            fi
        else
            local force
            read -rp "当前已是最新版本 (v${SCRIPT_VERSION})，是否仍强制覆盖刷新？[y/N]: " force </dev/tty
            if [[ "${force,,}" != "y" ]]; then
                rm -f "$tmp_primary" "$tmp_backup"
                return 0
            fi
        fi
    fi

    local bak_self="${SELF_PATH}.bak.$$"
    [[ -f "$SELF_PATH" ]] && cp -f "$SELF_PATH" "$bak_self" 2>/dev/null || true

    if mv -f "$chosen_file" "$SELF_PATH"; then
        rm -f "$tmp_primary" "$tmp_backup" "$bak_self"
        chmod +x "$SELF_PATH"
        ln -sf "$SELF_PATH" /usr/local/bin/hy2 2>/dev/null || true
        fix_selinux_contexts
        green "管理脚本已成功升级至 v${chosen_ver:-latest}！(快捷命令: hy2)"
        if [[ "$cli_mode" == "1" ]]; then
            return 0
        fi
        green "正在重新加载新版本脚本..."
        sleep 1
        exec bash "$SELF_PATH"
    else
        [[ -f "$bak_self" ]] && mv -f "$bak_self" "$SELF_PATH" 2>/dev/null || true
        rm -f "$tmp_primary" "$tmp_backup"
        red "写入 ${SELF_PATH} 失败，已恢复原脚本！"
        return 1
    fi
}

# -------------------- 脚本自身自动升级定时任务 --------------------

enable_script_auto_update_timer() {
    local cycle="${1:-weekly}"
    local on_calendar="Sun *-*-* 04:30:00"
    local desc_text="每周日凌晨 04:30 左右"

    if [[ "$cycle" == "daily" ]]; then
        on_calendar="*-*-* 04:30:00"
        desc_text="每天凌晨 04:30 左右"
    fi

    if ! persist_self_script || [[ ! -f "$SELF_PATH" ]]; then
        red "错误: 无法持久化本地脚本 (${SELF_PATH})，无法创建自动升级服务！"
        return 1
    fi

    local sd_ver="" delay_line="RandomizedDelaySec=1800"
    sd_ver=$(get_systemd_version)
    if [[ "$sd_ver" =~ ^[0-9]+$ ]] && (( sd_ver < 229 )); then
        delay_line=""
    fi

    cat > "$SCRIPT_UPDATE_SERVICE" << EOF
[Unit]
Description=Hysteria 2 Manager Script Auto Update
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash ${SELF_PATH} --auto-update-script
EOF

    {
        echo "[Unit]"
        echo "Description=Hysteria 2 Manager Script Auto Update Timer"
        echo ""
        echo "[Timer]"
        echo "OnCalendar=${on_calendar}"
        [[ -n "$delay_line" ]] && echo "$delay_line"
        echo "Persistent=true"
        echo ""
        echo "[Install]"
        echo "WantedBy=timers.target"
    } > "$SCRIPT_UPDATE_TIMER"

    fix_selinux_contexts
    systemctl daemon-reload
    systemctl enable hysteria-script-update.timer >/dev/null 2>&1 || true
    systemctl start hysteria-script-update.timer >/dev/null 2>&1 || true
    green "已开启自动升级本管理脚本 (${desc_text} 静默检查 ouy.cc.cd / GitHub 双源，通过语法校验后自动升级)。"
}

disable_script_auto_update_timer() {
    systemctl stop hysteria-script-update.timer >/dev/null 2>&1 || true
    systemctl disable hysteria-script-update.timer >/dev/null 2>&1 || true
    rm -f "$SCRIPT_UPDATE_SERVICE" "$SCRIPT_UPDATE_TIMER"
    systemctl daemon-reload
    yellow "已关闭自动升级本管理脚本定时器。"
}

action_script_auto_sync_menu() {
    while true; do
        echo ""
        cyan "--- 自动升级本管理脚本设置 [当前: v${SCRIPT_VERSION} / 状态: $(get_script_auto_update_status_text)] ---"
        echo -e " ${GREEN}1.${PLAIN} 开启【每日】自动升级本管理脚本 (每天 04:30 双源校验并静默升级)"
        echo -e " ${GREEN}2.${PLAIN} 开启【每周】自动升级本管理脚本 (每周日 04:30 双源校验并静默升级)"
        echo -e " ${GREEN}3.${PLAIN} 立即执行一次静默自动升级测试 (双源校验 + 语法检查)"
        echo -e " ${GREEN}4.${PLAIN} 查看下次触发时间与最近脚本升级日志"
        echo -e " ${GREEN}5.${PLAIN} 关闭自动升级本管理脚本"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        read -rp "请选择 [0-5]: " opt </dev/tty
        case "$opt" in
            1) enable_script_auto_update_timer daily ;;
            2) enable_script_auto_update_timer weekly ;;
            3) action_self_update 1 0 ;;
            4)
                echo ""
                cyan "[定时器状态]"
                systemctl list-timers --all hysteria-script-update.timer --no-pager 2>/dev/null || yellow "定时器未启用。"
                echo ""
                cyan "[最近 25 条脚本升级日志]"
                journalctl -u hysteria-script-update.service -n 25 --no-pager 2>/dev/null || yellow "暂无历史脚本升级日志。"
                ;;
            5) disable_script_auto_update_timer ;;
            0) break ;;
            *) red "无效选项，请重新输入！" ;;
        esac
    done
}

# -------------------- WARP 管理与高质量出口优选模块 --------------------

is_warp_socks_running() {
    local addr="${1:-127.0.0.1:${WARP_SOCKS_PORT}}"
    local port="${addr##*:}"
    is_tcp_port_in_use "$port"
}

is_warp_socks_port_active() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] || return 1
    local list
    list=$(ss -tlnp 2>/dev/null) || return 1
    local svc_active=0
    systemctl is-active --quiet hysteria-warp.service 2>/dev/null && svc_active=1
    awk -v port="$p" -v svc_active="$svc_active" -v cfg_port="${HY_WARP_SOCKS_PORT:-40000}" '
        NR == 1 && ($1 == "State" || $1 == "Netid") { next }
        {
            addr = ($1 == "udp" || $1 == "tcp" ? $5 : $4)
            n = split(addr, a, ":")
            if (a[n] != port) next
            host = substr(addr, 1, length(addr) - length(port) - 1)
            if (host != "127.0.0.1" && host != "::1" && host != "[::1]" && host != "0.0.0.0" && host != "*" && host != "::" && host != "[::]") next
            if ($0 ~ /"wireproxy"|"warp-svc"/ || (svc_active == 1 && port == cfg_port)) {
                found = 1
                exit
            }
        }
        END { exit !found }
    ' <<< "$list"
}

detect_active_warp_socks() {
    local p
    for p in "${HY_WARP_SOCKS_PORT:-40000}" 40000 40001 10808; do
        if is_warp_socks_port_active "$p"; then
            echo "127.0.0.1:${p}"
            return 0
        fi
    done
    return 1
}

is_warp_local_installed() {
    [[ -x "$WARP_BIN" || -f "$WARP_CONF" || -f "$WARP_SERVICE" ]]
}

get_warp_status_text() {
    local socks_addr=""
    socks_addr=$(detect_active_warp_socks 2>/dev/null || true)
    if [[ -n "$socks_addr" ]]; then
        echo -e "${GREEN}SOCKS5 运行中 (${socks_addr})${PLAIN}"
    elif ip link show warp >/dev/null 2>&1 || ip link show wgcf >/dev/null 2>&1; then
        echo -e "${GREEN}全局网卡已开启${PLAIN}"
    elif is_warp_local_installed || command -v warp-cli >/dev/null 2>&1; then
        echo -e "${YELLOW}未启动${PLAIN}"
    else
        echo -e "${YELLOW}未安装${PLAIN}"
    fi
}

get_hy_warp_mode_text() {
    case "${HY_WARP_MODE:-off}" in
        global) echo -e "${GREEN}全局走 WARP 出口${PLAIN}" ;;
        split)  echo -e "${CYAN}智能分流走 WARP${PLAIN}" ;;
        *)      echo -e "${YELLOW}VPS 原生直连${PLAIN}" ;;
    esac
}

get_warp_exit_info() {
    local socks_addr=""
    socks_addr=$(detect_active_warp_socks 2>/dev/null || true)
    local has_nic=0
    if ip link show warp >/dev/null 2>&1 || ip link show wgcf >/dev/null 2>&1; then
        has_nic=1
    fi
    if [[ -z "$socks_addr" && $has_nic -eq 0 ]]; then
        echo "未启动|未知|off"
        return 1
    fi

    local curl_proxy=()
    [[ -n "$socks_addr" ]] && curl_proxy=(-x "socks5h://${socks_addr}")

    local trace="" ip_out="" loc_out="" warp_flag=""
    trace=$(curl -fsSL "${curl_proxy[@]}" --connect-timeout 4 -m 8 "https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null || true)
    if [[ -n "$trace" ]]; then
        ip_out=$(awk -F= '/^ip=/{print $2; exit}' <<< "$trace")
        loc_out=$(awk -F= '/^loc=/{print $2; exit}' <<< "$trace")
        warp_flag=$(awk -F= '/^warp=/{print $2; exit}' <<< "$trace")
        echo "${ip_out:-未知}|${loc_out:-未知}|${warp_flag:-off}"
        return 0
    fi
    echo "获取失败|未知|off"
    return 1
}

install_wireproxy_bin() {
    if [[ -x "$WARP_BIN" ]] && "$WARP_BIN" -v >/dev/null 2>&1; then
        return 0
    fi

    local arch wp_arch=""
    arch=$(uname -m)
    case "$arch" in
        x86_64|amd64)  wp_arch="amd64" ;;
        aarch64|arm64) wp_arch="arm64" ;;
        *)
            red "错误: wireproxy 暂不支持当前架构 (${arch})！"
            return 1
            ;;
    esac

    local urls=(
        "https://github.com/windtf/wireproxy/releases/latest/download/wireproxy_linux_${wp_arch}.tar.gz"
        "https://github.com/whyvl/wireproxy/releases/latest/download/wireproxy_linux_${wp_arch}.tar.gz"
    )

    local tmp_tgz="/tmp/wireproxy.$$.tar.gz"
    local tmp_dir="/tmp/wireproxy_ext.$$"
    local ok=0 url
    for url in "${urls[@]}"; do
        green "正在下载轻量 WARP 引擎 (wireproxy-${wp_arch})..."
        rm -f "$tmp_tgz"
        rm -rf "$tmp_dir"
        if curl -fL# --connect-timeout 8 -m 90 -o "$tmp_tgz" "$url"; then
            mkdir -p "$tmp_dir"
            if tar -xzf "$tmp_tgz" -C "$tmp_dir" 2>/dev/null; then
                local found_bin=""
                found_bin=$(find "$tmp_dir" -type f -name "wireproxy" | head -n 1)
                if [[ -n "$found_bin" ]]; then
                    mv -f "$found_bin" "$WARP_BIN"
                    chmod 755 "$WARP_BIN"
                    fix_selinux_contexts
                    if "$WARP_BIN" -v >/dev/null 2>&1; then
                        ok=1
                        break
                    fi
                fi
            fi
        fi
        yellow "当前下载通道失败，切换备用通道..."
    done

    rm -f "$tmp_tgz"
    rm -rf "$tmp_dir"

    if [[ $ok -ne 1 ]]; then
        red "wireproxy 下载失败，请检查 VPS 与 GitHub 的连通性！"
        return 1
    fi
    return 0
}

generate_wg_keypair() {
    local priv="" pub=""
    if command -v wg >/dev/null 2>&1; then
        priv=$(wg genkey 2>/dev/null || true)
        [[ -n "$priv" ]] && pub=$(printf '%s' "$priv" | wg pubkey 2>/dev/null || true)
    fi

    if [[ -z "$priv" || -z "$pub" ]]; then
        local tmp_pem="/tmp/wg_x25519.$$.pem"
        if openssl genpkey -algorithm X25519 -out "$tmp_pem" >/dev/null 2>&1; then
            priv=$(openssl pkey -in "$tmp_pem" -outform DER 2>/dev/null | tail -c 32 | base64 | tr -d '\015\012')
            pub=$(openssl pkey -in "$tmp_pem" -pubout -outform DER 2>/dev/null | tail -c 32 | base64 | tr -d '\015\012')
        fi
        rm -f "$tmp_pem"
    fi

    if [[ -z "$priv" || -z "$pub" ]]; then
        yellow "正在按需安装 wireguard-tools 以生成 WireGuard 密钥..."
        pkg_install wireguard-tools
        if command -v wg >/dev/null 2>&1; then
            priv=$(wg genkey 2>/dev/null || true)
            [[ -n "$priv" ]] && pub=$(printf '%s' "$priv" | wg pubkey 2>/dev/null || true)
        fi
    fi

    if [[ -z "$priv" || -z "$pub" ]]; then
        return 1
    fi
    printf '%s|%s' "$priv" "$pub"
    return 0
}

register_warp_account_and_write_conf() {
    local endpoint="${1:-${HY_WARP_ENDPOINT:-162.159.192.1:2408}}"
    local socks_port="${2:-${HY_WARP_SOCKS_PORT:-40000}}"

    local kp priv pub
    kp=$(generate_wg_keypair) || {
        red "错误: 无法生成 Curve25519 密钥对！"
        return 1
    }
    priv="${kp%%|*}"
    pub="${kp##*|}"

    local tos
    tos=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")
    local reg_resp=""
    reg_resp=$(curl -fsSL --connect-timeout 8 -m 15 \
        -H "User-Agent: okhttp/3.12.1" \
        -H "CF-Client-Version: a-6.11-2223" \
        -H "Content-Type: application/json" \
        -d "{\"key\":\"${pub}\",\"install_id\":\"\",\"fcm_token\":\"\",\"tos\":\"${tos}\",\"type\":\"Android\",\"locale\":\"en_US\"}" \
        "https://api.cloudflareclient.com/v0a2158/reg" 2>/dev/null || true)

    if [[ -z "$reg_resp" || "$reg_resp" != *"public_key"* ]]; then
        red "Cloudflare WARP 设备注册失败，请稍后重试或检查网络！"
        return 1
    fi

    local v4_addr="" v6_addr="" peer_pub=""
    v4_addr=$(grep -Eo '"v4"[[:space:]]*:[[:space:]]*"[0-9.]+"' <<< "$reg_resp" | head -n 1 | cut -d'"' -f4)
    v6_addr=$(grep -Eo '"v6"[[:space:]]*:[[:space:]]*"[0-9a-fA-F:]+"' <<< "$reg_resp" | head -n 1 | cut -d'"' -f4)
    peer_pub=$(grep -Eo '"public_key"[[:space:]]*:[[:space:]]*"[^"]+"' <<< "$reg_resp" | head -n 1 | cut -d'"' -f4)

    [[ -z "$v4_addr" ]] && v4_addr="172.16.0.2"
    [[ -z "$peer_pub" ]] && peer_pub="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="

    mkdir -p "$CONF_DIR"
    {
        echo "[Interface]"
        echo "PrivateKey = ${priv}"
        echo "Address = ${v4_addr}/32"
        [[ -n "$v6_addr" ]] && echo "Address = ${v6_addr}/128"
        echo "DNS = 1.1.1.1, 2606:4700:4700::1111"
        echo "MTU = 1280"
        echo ""
        echo "[Peer]"
        echo "PublicKey = ${peer_pub}"
        echo "Endpoint = ${endpoint}"
        echo "AllowedIPs = 0.0.0.0/0, ::/0"
        echo "PersistentKeepalive = 25"
        echo ""
        echo "[Resolve]"
        echo "ResolveStrategy = auto"
        echo ""
        echo "[Socks5]"
        echo "BindAddress = 127.0.0.1:${socks_port}"
    } > "$WARP_CONF"

    chmod 600 "$WARP_CONF"
    fix_selinux_contexts

    if ! "$WARP_BIN" -n -c "$WARP_CONF" >/dev/null 2>&1; then
        red "错误: 生成的 WARP 配置文件校验未通过！"
        return 1
    fi

    HY_WARP_ENDPOINT="$endpoint"
    HY_WARP_SOCKS_PORT="$socks_port"
    HY_WARP_SOCKS_ADDR="127.0.0.1:${socks_port}"
    return 0
}

write_warp_systemd_service() {
    cat > "$WARP_SERVICE" << EOF
[Unit]
Description=Hysteria 2 Lightweight WARP SOCKS5 Proxy
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${WARP_BIN} -s -c ${WARP_CONF}
LimitNOFILE=65535
Restart=on-failure
RestartSec=3s

[Install]
WantedBy=multi-user.target
EOF
    fix_selinux_contexts
    systemctl daemon-reload
    systemctl enable hysteria-warp.service >/dev/null 2>&1 || true
    systemctl restart hysteria-warp.service >/dev/null 2>&1 || true
    sleep 1
}

# 一键部署轻量 WARP SOCKS5 代理
warp_install_local_proxy() {
    ensure_base_deps
    install_wireproxy_bin || return 1

    local port="${HY_WARP_SOCKS_PORT:-40000}"
    if is_tcp_port_in_use "$port" && ! is_warp_socks_port_active "$port"; then
        local found_free="" cand_p
        for (( cand_p = 40000; cand_p <= 40050; cand_p++ )); do
            if ! is_tcp_port_in_use "$cand_p"; then
                found_free="$cand_p"
                break
            fi
        done
        if [[ -z "$found_free" ]]; then
            red "错误: 本地端口 40000-40050 均已被其他程序占用，无法启动 WARP SOCKS5 代理！"
            return 1
        fi
        yellow "提示: 原首选端口 ${port} 已被其他程序占用，已自动切换至空闲端口 ${found_free}。"
        port="$found_free"
    fi

    green "正在向 Cloudflare 注册免费 WARP 账户并生成配置..."
    register_warp_account_and_write_conf "${HY_WARP_ENDPOINT:-162.159.192.1:2408}" "$port" || return 1
    write_warp_systemd_service

    if ! systemctl is-active --quiet hysteria-warp.service; then
        red "hysteria-warp 服务启动失败！日志如下："
        journalctl -u hysteria-warp.service -n 15 --no-pager
        return 1
    fi

    save_meta
    local info="" ip_now="获取失败" loc_now="未知" w_st="off" retry_i
    for (( retry_i = 1; retry_i <= 3; retry_i++ )); do
        info=$(get_warp_exit_info || true)
        IFS='|' read -r ip_now loc_now w_st <<< "$info"
        [[ "$w_st" == "on" || "$w_st" == "plus" ]] && break
        (( retry_i < 3 )) && sleep 1.5
    done
    green "轻量 WARP SOCKS5 代理启动成功！监听: 127.0.0.1:${port}"
    echo -e " 当前 WARP 出口 IP : ${CYAN}${ip_now}${PLAIN} (地区: ${loc_now} / 状态: warp=${w_st})"
}

# 一键更换 WARP 出口 IP (含智能 Endpoint 轮换，确保切到新出口节点)
WARP_ROTATE_IDX=0
warp_rotate_ip() {
    local old_info old_ip old_loc old_st
    old_info=$(get_warp_exit_info)
    IFS='|' read -r old_ip old_loc old_st <<< "$old_info"
    echo -e " 更换前 WARP IP : ${YELLOW}${old_ip}${PLAIN} (${old_loc})"

    local ep_pool=(
        "162.159.192.1:2408" "162.159.192.10:500"  "162.159.193.1:2408"  "162.159.195.1:2408"
        "188.114.96.1:2408"  "188.114.97.1:2408"   "188.114.98.1:2408"   "188.114.99.1:4500"
    )

    if systemctl is-active --quiet hysteria-warp.service 2>/dev/null; then
        yellow "正在重启本地 wireproxy 刷新 WARP 出口 IP..."
        systemctl restart hysteria-warp.service
        sleep 2

        local check_info check_ip
        check_info=$(get_warp_exit_info || true)
        check_ip="${check_info%%|*}"
        if [[ "$check_ip" == "$old_ip" && -f "$WARP_CONF" ]]; then
            local cur_ep="${HY_WARP_ENDPOINT:-}"
            [[ -z "$cur_ep" ]] && cur_ep=$(awk -F'= ' '/^Endpoint[[:space:]]*=/{print $2; exit}' "$WARP_CONF" 2>/dev/null || true)
            local pool_len="${#ep_pool[@]}" cur_idx=-1 idx_i next_ep=""
            for (( idx_i = 0; idx_i < pool_len; idx_i++ )); do
                if [[ "${ep_pool[$idx_i]}" == "$cur_ep" ]]; then
                    cur_idx="$idx_i"
                    break
                fi
            done
            if (( cur_idx >= 0 )); then
                WARP_ROTATE_IDX=$(( (cur_idx + 1) % pool_len ))
            fi
            local step_i
            for (( step_i = 0; step_i < pool_len; step_i++ )); do
                local cand_ep="${ep_pool[$(( (WARP_ROTATE_IDX + step_i) % pool_len ))]}"
                if [[ "$cand_ep" != "$cur_ep" ]]; then
                    next_ep="$cand_ep"
                    WARP_ROTATE_IDX=$(( (WARP_ROTATE_IDX + step_i + 1) % pool_len ))
                    break
                fi
            done
            [[ -z "$next_ep" ]] && next_ep="${ep_pool[0]}"

            yellow "检测到出口 IP 未变化，自动轮换 Cloudflare 边缘 Endpoint (${next_ep})..."
            sed -i -E "s|^Endpoint = .*|Endpoint = ${next_ep}|" "$WARP_CONF"
            systemctl restart hysteria-warp.service
            sleep 2

            local verify_info verify_st
            verify_info=$(get_warp_exit_info || true)
            verify_st="${verify_info##*|}"
            if [[ "$verify_st" != "on" && "$verify_st" != "plus" ]]; then
                sleep 1.5
                verify_info=$(get_warp_exit_info || true)
                verify_st="${verify_info##*|}"
            fi

            if [[ "$verify_st" == "on" || "$verify_st" == "plus" ]]; then
                HY_WARP_ENDPOINT="$next_ep"
                save_meta 2>/dev/null || true
            else
                yellow "警告: 切换至 ${next_ep} 后 WARP 握手失败 (warp=${verify_st:-off})，正在回滚至原 Endpoint (${cur_ep})..."
                if [[ -n "$cur_ep" ]]; then
                    sed -i -E "s|^Endpoint = .*|Endpoint = ${cur_ep}|" "$WARP_CONF"
                    HY_WARP_ENDPOINT="$cur_ep"
                    save_meta 2>/dev/null || true
                    systemctl restart hysteria-warp.service
                    sleep 2
                fi
            fi
        fi
    elif command -v warp-cli >/dev/null 2>&1 && systemctl is-active --quiet warp-svc 2>/dev/null; then
        yellow "正在重连 Cloudflare warp-cli 刷新出口 IP..."
        warp-cli disconnect >/dev/null 2>&1 || true
        sleep 1
        warp-cli connect >/dev/null 2>&1 || true
        sleep 2
    elif ip link show warp >/dev/null 2>&1; then
        yellow "正在重启系统 wg-quick@warp 网卡刷新出口 IP..."
        systemctl restart wg-quick@warp >/dev/null 2>&1 || true
        sleep 2
    else
        red "未检测到正在运行的 WARP 服务，请先部署本地 WARP 代理！"
        return 1
    fi

    local new_info new_ip new_loc new_st
    new_info=$(get_warp_exit_info)
    IFS='|' read -r new_ip new_loc new_st <<< "$new_info"
    green "更换后 WARP IP : ${new_ip} (${new_loc} / warp=${new_st})"
}

# 检测当前 WARP 出口质量 (Google / ChatGPT / Claude / Netflix)
check_warp_exit_quality() {
    local socks_addr=""
    socks_addr=$(detect_active_warp_socks 2>/dev/null || true)
    local cp=()
    [[ -n "$socks_addr" ]] && cp=(-x "socks5h://${socks_addr}")

    local info ip_now loc_now w_st
    info=$(get_warp_exit_info || true)
    IFS='|' read -r ip_now loc_now w_st <<< "$info"

    local ok_warp=0
    [[ "$w_st" == "on" || "$w_st" == "plus" ]] && ok_warp=1

    if [[ $ok_warp -ne 1 ]]; then
        echo -e " 出口 IP : ${RED}${ip_now}${PLAIN} (${loc_now} / warp=${w_st})"
        red " 警告: 当前流量未真正通过 WARP 隧道 (warp=${w_st})，已中止质量判定以防直连 IP 误判！"
        WARP_LAST_QUALITY="0:0:0:0"
        return 1
    fi

    local c_google c_openai c_claude c_nf
    c_google=$(curl -s -o /dev/null -w '%{http_code}' "${cp[@]}" --connect-timeout 4 -m 6 "https://www.google.com/generate_204" 2>/dev/null || echo "000")
    c_openai=$(curl -s -o /dev/null -w '%{http_code}' "${cp[@]}" --connect-timeout 4 -m 8 -A "Mozilla/5.0" "https://chatgpt.com/robots.txt" 2>/dev/null || echo "000")
    c_claude=$(curl -s -o /dev/null -w '%{http_code}' "${cp[@]}" --connect-timeout 4 -m 8 -A "Mozilla/5.0" "https://claude.ai/robots.txt" 2>/dev/null || echo "000")
    c_nf=$(curl -s -o /dev/null -w '%{http_code}' "${cp[@]}" --connect-timeout 4 -m 8 -A "Mozilla/5.0" "https://www.netflix.com/title/81280792" 2>/dev/null || echo "000")

    local ok_google=0 ok_ai=0 ok_nf=0
    [[ "$c_google" == "204" ]] && ok_google=1
    [[ "$c_openai" =~ ^(200|301|302)$ && "$c_claude" =~ ^(200|301|302)$ ]] && ok_ai=1
    [[ "$c_nf" == "200" ]] && ok_nf=1

    echo -e " 出口 IP : ${CYAN}${ip_now}${PLAIN} (${loc_now} / warp=${w_st})"
    echo -e " 连通性  : Google=$([[ $ok_google -eq 1 ]] && echo -e "${GREEN}正常(204)${PLAIN}" || echo -e "${RED}受限(${c_google})${PLAIN}") | ChatGPT/Claude=$([[ $ok_ai -eq 1 ]] && echo -e "${GREEN}通行(${c_openai}/${c_claude})${PLAIN}" || echo -e "${RED}拦截(${c_openai}/${c_claude})${PLAIN}") | Netflix=$([[ $ok_nf -eq 1 ]] && echo -e "${GREEN}完整解锁(200)${PLAIN}" || echo -e "${YELLOW}仅自制/受限(${c_nf})${PLAIN}")"

    WARP_LAST_QUALITY="${ok_warp}:${ok_google}:${ok_ai}:${ok_nf}"
}

# 自动循环刷取高质量 WARP 出口 IP
warp_auto_hunt_clean_ip() {
    if ! detect_active_warp_socks >/dev/null 2>&1 && ! ip link show warp >/dev/null 2>&1; then
        red "请先部署或启动 WARP 服务后再执行优选！"
        return 1
    fi

    echo ""
    cyan "--- 自动优选高质量 WARP 出口 IP (循环刷新直到达标) ---"
    yellow "提示: 免费 WARP 出口为 Cloudflare 共享代理段 (AS13335)，适用于 AI/Google/流媒体等常规站点；对 Talkatone 等强反代理风控应用可能依然受限。"
    echo -e " ${GREEN}1.${PLAIN} Google 无验证码 + ChatGPT/Claude AI 可用 (推荐)"
    echo -e " ${GREEN}2.${PLAIN} 完整解锁 Netflix 非自制剧 (HTTP 200)"
    echo -e " ${GREEN}3.${PLAIN} 全部通过 (Google + AI + Netflix 全绿)"
    local target_mode max_tries
    read -rp "请选择优选目标 [1-3] (回车默认 1): " target_mode </dev/tty
    [[ -z "$target_mode" ]] && target_mode=1
    read -rp "请输入最大尝试次数 [1-30] (回车默认 10): " max_tries </dev/tty
    [[ ! "$max_tries" =~ ^[0-9]+$ || "$max_tries" -lt 1 ]] && max_tries=10

    local attempt w_ok g_ok a_ok n_ok matched=0
    for (( attempt = 1; attempt <= max_tries; attempt++ )); do
        echo ""
        cyan "[第 ${attempt}/${max_tries} 次检测]"
        check_warp_exit_quality || true
        IFS=':' read -r w_ok g_ok a_ok n_ok <<< "$WARP_LAST_QUALITY"

        if [[ "$w_ok" == "1" ]]; then
            case "$target_mode" in
                1) [[ "$g_ok" == "1" && "$a_ok" == "1" ]] && matched=1 ;;
                2) [[ "$n_ok" == "1" ]] && matched=1 ;;
                3) [[ "$g_ok" == "1" && "$a_ok" == "1" && "$n_ok" == "1" ]] && matched=1 ;;
            esac
        fi

        if [[ $matched -eq 1 ]]; then
            green "已成功锁定高质量 WARP 出口 IP！"
            return 0
        fi

        if (( attempt < max_tries )); then
            yellow "当前 IP 未满足目标条件，自动切换下一个 WARP IP..."
            warp_rotate_ip >/dev/null 2>&1 || true
        fi
    done

    yellow "已达到最大尝试次数 (${max_tries} 次)，建议稍后再试或更换 Endpoint 后重试。"
}

# 优选 WARP 入口 Endpoint (Cloudflare 边缘节点测速并自动应用)
warp_optimize_endpoint() {
    echo ""
    green "正在并发探测 Cloudflare WARP 边缘节点延迟..."
    local candidates=(
        "162.159.192.1:2408" "162.159.192.10:500" "162.159.192.50:1701" "162.159.192.100:4500"
        "162.159.193.1:2408" "162.159.193.20:500" "162.159.195.1:2408"  "162.159.195.30:4500"
        "188.114.96.1:2408"  "188.114.96.20:500"  "188.114.97.1:2408"   "188.114.97.40:1701"
        "188.114.98.1:2408"  "188.114.99.1:4500"
    )

    local tmp_dir="/tmp/warp_ep.$$"
    rm -rf "$tmp_dir"
    mkdir -p "$tmp_dir"
    local ep ip_only idx=0
    for ep in "${candidates[@]}"; do
        ip_only="${ep%%:*}"
        idx=$((idx + 1))
        (
            local rtt=""
            rtt=$(ping -c 3 -W 1 -q "$ip_only" 2>/dev/null | awk -F'/' '/rtt|round-trip/{print $5}')
            if [[ -n "$rtt" ]]; then
                printf '%s %s\n' "$rtt" "$ep" > "${tmp_dir}/${idx}.res"
            fi
        ) &
    done
    wait 2>/dev/null || true

    local sorted_res=""
    if ls "${tmp_dir}"/*.res >/dev/null 2>&1; then
        sorted_res=$(cat "${tmp_dir}"/*.res | sort -n)
    fi
    rm -rf "$tmp_dir"

    if [[ -z "$sorted_res" ]]; then
        red "所有候选节点 ICMP 测速均未响应（可能机房禁 ping），保持当前 Endpoint 不变。"
        return 1
    fi

    echo ""
    cyan "延迟最低的 Top 5 WARP 入口 Endpoint:"
    head -n 5 <<< "$sorted_res" | awk '{printf "  %d. %-24s  平均延迟: %.2f ms\n", NR, $2, $1}'

    local prev_ep="${HY_WARP_ENDPOINT:-}"
    if [[ -f "$WARP_CONF" ]]; then
        local conf_ep
        conf_ep=$(awk -F'= ' '/^Endpoint[[:space:]]*=/{print $2; exit}' "$WARP_CONF" 2>/dev/null || true)
        [[ -n "$conf_ep" ]] && prev_ep="$conf_ep"
    elif [[ -f /etc/wireguard/warp.conf ]]; then
        local wg_ep
        wg_ep=$(awk -F'= ' '/^Endpoint[[:space:]]*=/{print $2; exit}' /etc/wireguard/warp.conf 2>/dev/null || true)
        [[ -n "$wg_ep" ]] && prev_ep="$wg_ep"
    fi

    local -a top_eps=()
    local line_ep
    while IFS= read -r line_ep; do
        [[ -n "$line_ep" ]] && top_eps+=("$line_ep")
    done < <(head -n 3 <<< "$sorted_res" | awk '{print $2}')

    if [[ ! -f "$WARP_CONF" && ! -f /etc/wireguard/warp.conf ]]; then
        if [[ -n "${top_eps[0]:-}" ]]; then
            HY_WARP_ENDPOINT="${top_eps[0]}"
            save_meta 2>/dev/null || true
            green "已记录最优 Endpoint: ${top_eps[0]}"
        fi
        return 0
    fi

    local applied_ep="" cand_ep verify_info verify_st w_try
    for cand_ep in "${top_eps[@]}"; do
        cyan "正在实测 WireGuard 握手: ${cand_ep} ..."
        if [[ -f "$WARP_CONF" ]]; then
            sed -i -E "s|^Endpoint = .*|Endpoint = ${cand_ep}|" "$WARP_CONF"
            systemctl restart hysteria-warp.service >/dev/null 2>&1 || true
        fi
        if [[ -f /etc/wireguard/warp.conf ]]; then
            sed -i -E "s|^Endpoint = .*|Endpoint = ${cand_ep}|" /etc/wireguard/warp.conf
            systemctl restart wg-quick@warp >/dev/null 2>&1 || true
        fi

        verify_st="off"
        for (( w_try = 0; w_try < 3; w_try++ )); do
            sleep 1
            verify_info=$(get_warp_exit_info || true)
            verify_st="${verify_info##*|}"
            [[ "$verify_st" == "on" || "$verify_st" == "plus" ]] && break
        done

        if [[ "$verify_st" == "on" || "$verify_st" == "plus" ]]; then
            applied_ep="$cand_ep"
            break
        fi
        yellow "候选 Endpoint ${cand_ep} 握手失败 (warp=${verify_st:-off})，继续尝试下一个..."
    done

    if [[ -n "$applied_ep" ]]; then
        HY_WARP_ENDPOINT="$applied_ep"
        save_meta 2>/dev/null || true
        green "已自动应用并验证最优 Endpoint: ${applied_ep} (warp=${verify_st})"
    else
        red "Top 3 低延迟节点 WireGuard 握手均未通过，正在恢复原 Endpoint (${prev_ep:-未知})..."
        if [[ -n "$prev_ep" ]]; then
            if [[ -f "$WARP_CONF" ]]; then
                sed -i -E "s|^Endpoint = .*|Endpoint = ${prev_ep}|" "$WARP_CONF"
                systemctl restart hysteria-warp.service >/dev/null 2>&1 || true
            fi
            if [[ -f /etc/wireguard/warp.conf ]]; then
                sed -i -E "s|^Endpoint = .*|Endpoint = ${prev_ep}|" /etc/wireguard/warp.conf
                systemctl restart wg-quick@warp >/dev/null 2>&1 || true
            fi
            HY_WARP_ENDPOINT="$prev_ep"
            save_meta 2>/dev/null || true
        fi
        return 1
    fi
}

# -------------------- WARP 分流规则文件管理 (/etc/hysteria/warp_rules.list) --------------------

reset_warp_rules_file() {
    mkdir -p "$CONF_DIR"
    cat > "$WARP_RULES_FILE" << 'EOF'
# Hysteria 2 WARP 智能分流规则列表 (每行一条，# 开头为注释，修改后重载生效)
# 支持格式:
#   1) 域名后缀 (匹配主域名及所有子域名): openai.com
#   2) 通配或精确域名: domain:*.example.com 或 domain:exact.example.com
#   3) IP 或 CIDR 网段: 1.1.1.1 或 104.16.0.0/12
#   4) GeoSite / GeoIP 分类: geosite:netflix 或 geoip:us

# --- AI 服务 ---
openai.com
chatgpt.com
oaistatic.com
oaiusercontent.com
anthropic.com
claude.ai
gemini.google.com
googleapis.com

# --- Google 与流媒体 ---
google.com
gstatic.com
netflix.com
nflxvideo.net
disneyplus.com
bamgrid.com

# --- IP 检测 ---
ipinfo.io
EOF
    # 兼容迁移旧版 v3.3.0 meta.env 中已填写的 HY_WARP_CUSTOM_DOMAINS
    if [[ -n "${HY_WARP_CUSTOM_DOMAINS:-}" ]]; then
        local IFS=','
        local -a legacy_arr
        read -ra legacy_arr <<< "$HY_WARP_CUSTOM_DOMAINS"
        local raw_d clean_d
        {
            echo ""
            echo "# --- 已迁移的自定义域名 ---"
            for raw_d in "${legacy_arr[@]}"; do
                clean_d=$(sanitize_domain "$raw_d")
                if [[ -n "$clean_d" ]] && ! grep -Fqx "$clean_d" "$WARP_RULES_FILE" 2>/dev/null; then
                    echo "$clean_d"
                fi
            done
        } >> "$WARP_RULES_FILE"
        HY_WARP_CUSTOM_DOMAINS=""
        save_meta 2>/dev/null || true
    fi
    chmod 640 "$WARP_RULES_FILE" 2>/dev/null || true
    fix_conf_permissions 2>/dev/null || true
}

ensure_warp_rules_file() {
    if [[ ! -f "$WARP_RULES_FILE" ]]; then
        reset_warp_rules_file
    fi
}

normalize_warp_rule_entry() {
    local item="$1"
    item="${item%%#*}"
    item="${item// /}"
    item="${item//$'\t'/}"
    item="${item//$'\r'/}"
    [[ -z "$item" ]] && return 1

    if [[ "$item" == geosite:* ]]; then
        local val="${item#geosite:}"
        val="${val,,}"
        [[ "$val" =~ ^[a-z0-9@._-]+$ ]] || return 1
        printf 'geosite:%s' "$val"
        return 0
    elif [[ "$item" == geoip:* ]]; then
        local val="${item#geoip:}"
        val="${val,,}"
        [[ "$val" =~ ^[a-z0-9_-]+$ ]] || return 1
        printf 'geoip:%s' "$val"
        return 0
    elif [[ "$item" == domain:* ]]; then
        local val="${item#domain:}"
        val=$(sanitize_domain "$val")
        [[ -n "$val" && "$val" =~ ^[a-z0-9*.-]+$ && "$val" == *.* ]] || return 1
        printf 'domain:%s' "$val"
        return 0
    elif [[ "$item" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]{1,2})?$ ]]; then
        printf '%s' "$item"
        return 0
    elif [[ "$item" == *:* && "$item" != http://* && "$item" != https://* ]]; then
        [[ "$item" =~ ^[0-9a-fA-F:]+(/[0-9]{1,3})?$ ]] || return 1
        printf '%s' "${item,,}"
        return 0
    else
        local dom
        dom=$(sanitize_domain "$item")
        [[ -n "$dom" && "$dom" =~ ^[a-z0-9.-]+$ && "$dom" == *.* ]] || return 1
        printf '%s' "$dom"
        return 0
    fi
}

get_rules_count_for_file() {
    local target_file="$1"
    [[ -f "$target_file" ]] || { echo 0; return 0; }
    awk '
        {
            sub(/#.*$/, "")
            gsub(/^[ \t\r]+|[ \t\r]+$/, "")
            if ($0 != "") cnt++
        }
        END { print cnt + 0 }
    ' "$target_file"
}

get_warp_rules_count() {
    ensure_warp_rules_file
    get_rules_count_for_file "$WARP_RULES_FILE"
}

build_acl_match_expr_for_file() {
    local target_file="$1"
    [[ -f "$target_file" ]] || return 0
    local expr="" raw_line norm term
    declare -A seen_terms=()
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
        norm=$(normalize_warp_rule_entry "$raw_line" 2>/dev/null || true)
        [[ -z "$norm" ]] && continue
        [[ -n "${seen_terms[$norm]:-}" ]] && continue
        seen_terms["$norm"]=1

        if [[ "$norm" == geosite:* ]]; then
            term="geosite(\"${norm#geosite:}\")"
        elif [[ "$norm" == geoip:* ]]; then
            term="geoip(\"${norm#geoip:}\")"
        elif [[ "$norm" == domain:* ]]; then
            term="domain(\"${norm#domain:}\")"
        elif [[ "$norm" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]{1,2})?$ ]] || [[ "$norm" == *:* ]]; then
            term="cidr(\"${norm}\")"
        else
            term="suffix(\"${norm}\")"
        fi

        if [[ -z "$expr" ]]; then
            expr="$term"
        else
            expr="${expr} || ${term}"
        fi
    done < "$target_file"
    printf '%s' "$expr"
}

build_warp_acl_match_expr() {
    ensure_warp_rules_file
    build_acl_match_expr_for_file "$WARP_RULES_FILE"
}

build_acl_inline_lines_for_file() {
    local target_file="$1"
    local outbound_name="${2:-warp}"
    [[ -f "$target_file" ]] || return 0
    local raw_line norm item
    declare -A seen_inline=()
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
        norm=$(normalize_warp_rule_entry "$raw_line" 2>/dev/null || true)
        [[ -z "$norm" ]] && continue
        [[ -n "${seen_inline[$norm]:-}" ]] && continue
        seen_inline["$norm"]=1

        if [[ "$norm" == geosite:* ]]; then
            item="${outbound_name}(geosite:${norm#geosite:})"
        elif [[ "$norm" == geoip:* ]]; then
            item="${outbound_name}(geoip:${norm#geoip:})"
        elif [[ "$norm" == domain:* ]]; then
            item="${outbound_name}(${norm#domain:})"
        elif [[ "$norm" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]{1,2})?$ ]]; then
            if [[ "$norm" == */* ]]; then
                item="${outbound_name}(${norm})"
            else
                item="${outbound_name}(${norm}/32)"
            fi
        elif [[ "$norm" == *:* ]]; then
            if [[ "$norm" == */* ]]; then
                item="${outbound_name}(${norm})"
            else
                item="${outbound_name}(${norm}/128)"
            fi
        else
            item="${outbound_name}(suffix:${norm})"
        fi
        printf '%s\n' "$item"
    done < "$target_file"
}

build_warp_acl_inline_lines() {
    ensure_warp_rules_file
    build_acl_inline_lines_for_file "$WARP_RULES_FILE" "warp"
}

# -------------------- 静态 ISP / 自定义落地代理与智能分流模块 --------------------

format_host_port() {
    local host="$1"
    local port="$2"
    if [[ "$host" == *:* && "$host" != \[*\] ]]; then
        printf '[%s]:%s' "$host" "$port"
    else
        printf '%s:%s' "$host" "$port"
    fi
}

is_isp_configured() {
    local proto="${HY_ISP_PROTO:-socks5}"
    local host="${HY_ISP_HOST:-}"
    local port="${HY_ISP_PORT:-}"
    [[ "$proto" == "socks5" || "$proto" == "http" ]] || return 1
    [[ -n "$host" ]] || return 1
    is_valid_port "$port" || return 1
    return 0
}

emit_isp_outbound_yaml() {
    local proto="${HY_ISP_PROTO:-socks5}"
    local host="${HY_ISP_HOST:-}"
    local port="${HY_ISP_PORT:-}"
    local user="${HY_ISP_USER:-}"
    local pass="${HY_ISP_PASS:-}"
    local hp
    hp=$(format_host_port "$host" "$port")

    echo "  - name: isp"
    if [[ "$proto" == "http" ]]; then
        local url_auth=""
        if [[ -n "$user" && -n "$pass" ]]; then
            url_auth="$(urlencode "$user"):$(urlencode "$pass")@"
        elif [[ -n "$user" ]]; then
            url_auth="$(urlencode "$user")@"
        fi
        local full_url="http://${url_auth}${hp}"
        echo "    type: http"
        echo "    http:"
        echo "      url: \"$(yaml_escape "$full_url")\""
    else
        echo "    type: socks5"
        echo "    socks5:"
        echo "      addr: \"$(yaml_escape "$hp")\""
        if [[ -n "$user" ]]; then
            echo "      username: \"$(yaml_escape "$user")\""
        fi
        if [[ -n "$pass" ]]; then
            echo "      password: \"$(yaml_escape "$pass")\""
        fi
    fi
}

ensure_isp_rules_file() {
    if [[ ! -f "$ISP_RULES_FILE" ]]; then
        mkdir -p "$CONF_DIR"
        cat > "$ISP_RULES_FILE" << 'EOF'
# Hysteria 2 静态 ISP / 自定义落地代理智能分流规则 (每行一条，# 开头为注释，修改后重载生效)
# 优先级: 静态 ISP 规则 (isp) > WARP 规则 (warp) > 默认直连 (direct)
# 支持格式:
#   1) 域名后缀 (匹配主域名及所有子域名): talkatone.com
#   2) 通配或精确域名: domain:*.example.com 或 domain:exact.example.com
#   3) IP 或 CIDR 网段: 1.1.1.1 或 69.46.75.0/24
#   4) GeoSite / GeoIP 分类: geosite:netflix 或 geoip:us
EOF
        chmod 640 "$ISP_RULES_FILE" 2>/dev/null || true
        fix_conf_permissions 2>/dev/null || true
    fi
}

get_isp_rules_count() {
    ensure_isp_rules_file
    get_rules_count_for_file "$ISP_RULES_FILE"
}

get_isp_mode_text() {
    if ! is_isp_configured; then
        echo -e "${YELLOW}未配置${PLAIN}"
        return 0
    fi
    local proto_u="${HY_ISP_PROTO^^}"
    local hp
    hp=$(format_host_port "$HY_ISP_HOST" "$HY_ISP_PORT")
    local cnt=0
    cnt=$(get_isp_rules_count 2>/dev/null || echo 0)
    case "${HY_ISP_MODE:-off}" in
        split)  echo -e "${GREEN}智能分流${PLAIN} (${CYAN}${proto_u} ${hp}${PLAIN} / ${GREEN}${cnt}条规则${PLAIN})" ;;
        global) echo -e "${CYAN}全局走静态 ISP${PLAIN} (${CYAN}${proto_u} ${hp}${PLAIN})" ;;
        *)      echo -e "${YELLOW}已关闭${PLAIN} (已配置 ${proto_u} ${hp})" ;;
    esac
}

append_talkatone_preset_to_isp_rules() {
    ensure_isp_rules_file
    local -a preset=(
        "talkatone.com"
        "tktn.at"
        "tktn.be"
        "agora.io"
        "edge.v.at"
        "50.117.27.0/24"
        "69.46.75.0/24"
        "205.164.56.0/24"
        "63.251.124.0/24"
    )
    local added=0 skipped=0 entry
    for entry in "${preset[@]}"; do
        if awk -v target="$entry" '
            {
                sub(/#.*$/, "")
                gsub(/^[ \t\r]+|[ \t\r]+$/, "")
                if (tolower($0) == tolower(target)) found = 1
            }
            END { exit !found }
        ' "$ISP_RULES_FILE"; then
            skipped=$((skipped + 1))
        else
            echo "$entry" >> "$ISP_RULES_FILE"
            added=$((added + 1))
        fi
    done
    chmod 640 "$ISP_RULES_FILE" 2>/dev/null || true
    fix_conf_permissions 2>/dev/null || true
    green "Talkatone 模板追加完成: 新增 ${added} 条，已存在跳过 ${skipped} 条。"
    if [[ $added -gt 0 && "${HY_ISP_MODE:-off}" == "split" ]]; then
        reload_isp_split_if_active
    fi
}

reload_isp_split_if_active() {
    if [[ "${HY_ISP_MODE:-off}" == "split" ]]; then
        rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
        restart_and_verify
    fi
}

test_isp_connectivity() {
    local proto="${1:-${HY_ISP_PROTO:-socks5}}"
    local host="${2:-${HY_ISP_HOST:-}}"
    local port="${3:-${HY_ISP_PORT:-}}"
    local user="${4:-${HY_ISP_USER:-}}"
    local pass="${5:-${HY_ISP_PASS:-}}"

    if [[ -z "$host" ]] || ! is_valid_port "$port"; then
        red "静态 ISP 主机或端口未正确配置，无法测试！"
        return 1
    fi

    local hp
    hp=$(format_host_port "$host" "$port")
    local proxy_url="socks5h://${hp}"
    [[ "$proto" == "http" ]] && proxy_url="http://${hp}"

    local -a curl_args=(-x "$proxy_url" --connect-timeout 6 -m 12)
    if [[ -n "$user" || -n "$pass" ]]; then
        curl_args+=(--proxy-user "${user}:${pass}")
    fi

    cyan "正在通过 ${proto^^} ${hp} 实测代理连通性与出口 IP..."
    local trace_raw="" rc=0
    trace_raw=$(curl -sS -w $'\n__TIME__=%{time_total}' "${curl_args[@]}" "https://www.cloudflare.com/cdn-cgi/trace" 2>&1) || rc=$?
    if [[ $rc -ne 0 || "$trace_raw" != *"ip="* ]]; then
        red "静态 ISP 代理连接失败 (curl rc=${rc}):"
        echo "  $(head -n 3 <<< "$trace_raw")"
        return 1
    fi

    local exit_ip exit_loc exit_colo elapsed
    exit_ip=$(awk -F= '/^ip=/{print $2; exit}' <<< "$trace_raw")
    exit_loc=$(awk -F= '/^loc=/{print $2; exit}' <<< "$trace_raw")
    exit_colo=$(awk -F= '/^colo=/{print $2; exit}' <<< "$trace_raw")
    elapsed=$(awk -F= '/^__TIME__=/{printf "%.2fs", $2; exit}' <<< "$trace_raw")
    green "代理连通成功！出口 IP: ${exit_ip:-未知} | 地区: ${exit_loc:-未知} (${exit_colo:-未知}) | 总耗时: ${elapsed:-未知}"

    local ipapi=""
    ipapi=$(curl -sS "${curl_args[@]}" --connect-timeout 5 -m 8 "http://ip-api.com/json/?fields=status,country,regionName,city,isp,org,as,hosting,proxy,query" 2>/dev/null || true)
    if [[ "$ipapi" == *'"status":"success"'* ]]; then
        echo -e " IP 属性详情 : ${CYAN}${ipapi}${PLAIN}"
    fi
    return 0
}

isp_prompt_configure() {
    if ! load_meta; then
        red "尚未安装 Hysteria 2，请先执行主菜单选项 1 完成安装！"
        return 1
    fi

    echo ""
    cyan "============================================================="
    cyan "       配置静态 ISP / 自定义落地代理 (账密仅存本机 root 600)"
    cyan "============================================================="
    echo -e " ${GREEN}1.${PLAIN} SOCKS5 协议 (默认推荐，原生支持 TCP+UDP，Talkatone 等必选)"
    echo -e " ${GREEN}2.${PLAIN} HTTP 协议   (仅支持 TCP，不支持 UDP)"

    local def_proto_opt="1"
    [[ "${HY_ISP_PROTO:-socks5}" == "http" ]] && def_proto_opt="2"
    local p_choice new_proto
    read -rp "请选择协议 [1-2] (回车默认 ${def_proto_opt}): " p_choice </dev/tty
    [[ -z "$p_choice" ]] && p_choice="$def_proto_opt"
    if [[ "$p_choice" == "2" ]]; then
        new_proto="http"
        yellow "警告: Hysteria 2 的 HTTP 出站协议层不支持 UDP！如用于 Talkatone 等语音/信令应用，强烈建议改用 SOCKS5 端口。"
    else
        new_proto="socks5"
    fi

    local new_host=""
    while true; do
        if [[ -n "${HY_ISP_HOST:-}" ]]; then
            read -rp "请输入静态 ISP IP 或域名 (回车沿用 ${HY_ISP_HOST}): " new_host </dev/tty
            [[ -z "$new_host" ]] && new_host="$HY_ISP_HOST"
        else
            read -rp "请输入静态 ISP IP 或域名: " new_host </dev/tty
        fi
        new_host="${new_host// /}"
        new_host="${new_host#\[}"
        new_host="${new_host%\]}"
        [[ -n "$new_host" ]] && break
        red "主机地址不能为空！"
    done

    local new_port=""
    while true; do
        if [[ -n "${HY_ISP_PORT:-}" ]]; then
            read -rp "请输入端口 [1-65535] (回车沿用 ${HY_ISP_PORT}): " new_port </dev/tty
            [[ -z "$new_port" ]] && new_port="$HY_ISP_PORT"
        else
            read -rp "请输入端口 [1-65535]: " new_port </dev/tty
        fi
        new_port="${new_port// /}"
        is_valid_port "$new_port" && break
        red "端口必须为 1-65535 之间的整数！"
    done

    local user_in new_user="${HY_ISP_USER:-}"
    if [[ -n "${HY_ISP_USER:-}" ]]; then
        read -rp "请输入用户名 (回车沿用 ${HY_ISP_USER}，输入 - 清空): " user_in </dev/tty
        if [[ "$user_in" == "-" ]]; then
            new_user=""
        elif [[ -n "$user_in" ]]; then
            new_user="$user_in"
        fi
    else
        read -rp "请输入用户名 (无认证可直接回车留空): " user_in </dev/tty
        [[ "$user_in" == "-" ]] && new_user="" || new_user="$user_in"
    fi

    local pass_in new_pass="${HY_ISP_PASS:-}"
    if [[ -n "${HY_ISP_PASS:-}" ]]; then
        read -rsp "请输入密码 (隐藏输入，回车沿用原密码，输入 - 清空): " pass_in </dev/tty
        echo ""
        if [[ "$pass_in" == "-" ]]; then
            new_pass=""
        elif [[ -n "$pass_in" ]]; then
            new_pass="$pass_in"
        fi
    else
        read -rsp "请输入密码 (隐藏输入，无认证可直接回车留空): " pass_in </dev/tty
        echo ""
        [[ "$pass_in" == "-" ]] && new_pass="" || new_pass="$pass_in"
    fi

    echo ""
    if ! test_isp_connectivity "$new_proto" "$new_host" "$new_port" "$new_user" "$new_pass"; then
        local save_anyway
        read -rp "实测未连通，是否仍强制保存该配置？[y/N]: " save_anyway </dev/tty
        if [[ "${save_anyway,,}" != "y" ]]; then
            yellow "已放弃修改，保留原配置。"
            return 1
        fi
    fi

    HY_ISP_PROTO="$new_proto"
    HY_ISP_HOST="$new_host"
    HY_ISP_PORT="$new_port"
    HY_ISP_USER="$new_user"
    HY_ISP_PASS="$new_pass"
    ensure_isp_rules_file
    save_meta
    fix_conf_permissions 2>/dev/null || true
    green "静态 ISP 代理参数已安全保存至 ${META_FILE} (root:root 600)。"

    if [[ "${HY_ISP_MODE:-off}" == "off" ]]; then
        local enable_now
        read -rp "是否立即开启静态 ISP 智能分流模式？[Y/n]: " enable_now </dev/tty
        if [[ "${enable_now,,}" != "n" ]]; then
            HY_ISP_MODE="split"
            save_meta
            rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
            restart_and_verify
            green "已启用静态 ISP 智能分流模式！请前往「管理静态 ISP 分流规则」添加需要走静态 ISP 的域名/IP。"
        fi
    else
        rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
        restart_and_verify
        green "已同步更新运行中的 Hysteria 2 静态 ISP 出站配置！"
    fi
}

isp_configure_outbound_mode() {
    if ! load_meta; then
        red "尚未安装 Hysteria 2，请先执行主菜单选项 1 完成安装！"
        return 1
    fi

    ensure_isp_rules_file
    echo ""
    cyan "--- 切换静态 ISP 出口路由模式 ---"
    echo -e " 当前静态 ISP 状态 : $(get_isp_mode_text)"
    echo -e " 当前 WARP 状态    : $(get_hy_warp_mode_text)"
    echo "----------------------------------------------------------------"
    echo -e " ${GREEN}1.${PLAIN} 关闭静态 ISP (回退 VPS 直连，或仅保留 WARP 策略)"
    echo -e " ${GREEN}2.${PLAIN} 静态 ISP 智能分流 (推荐：仅规则内站点走静态 ISP，其余直连/WARP)"
    echo -e " ${GREEN}3.${PLAIN} 全局走静态 ISP (所有流量均经静态 ISP 出口，注意 WhatsApp 等可能受限)"
    echo -e " ${GREEN}0.${PLAIN} 返回上一级"

    local opt
    read -rp "请选择 [0-3]: " opt </dev/tty
    case "$opt" in
        1)
            HY_ISP_MODE="off"
            save_meta
            rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
            restart_and_verify
            green "已关闭静态 ISP 出口。"
            ;;
        2|3)
            if ! is_isp_configured; then
                yellow "尚未配置静态 ISP 代理参数，请先完成录入："
                isp_prompt_configure || return 1
            fi
            if [[ "$opt" == "2" ]]; then
                HY_ISP_MODE="split"
            else
                HY_ISP_MODE="global"
                if [[ "${HY_WARP_MODE:-off}" == "global" ]]; then
                    HY_WARP_MODE="off"
                    yellow "提示: 已自动关闭 WARP 全局模式，避免与静态 ISP 全局冲突。"
                fi
            fi
            save_meta
            rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
            restart_and_verify
            green "静态 ISP 模式已切换为: $(get_isp_mode_text)"
            ;;
        0) return 0 ;;
        *) red "无效选项！" ;;
    esac
}

isp_manage_rules_menu() {
    ensure_isp_rules_file
    while true; do
        local total_cnt
        total_cnt=$(get_isp_rules_count)
        echo ""
        cyan "============================================================="
        cyan "     静态 ISP 智能分流规则管理 (${ISP_RULES_FILE})"
        cyan "============================================================="
        echo -e " 当前生效规则数: ${GREEN}${total_cnt} 条${PLAIN}  |  静态 ISP 状态: $(get_isp_mode_text)"
        echo -e " 优先级说明    : ${CYAN}静态 ISP 规则 > WARP 规则 > 默认直连${PLAIN}"
        echo -e " 支持格式      : ${CYAN}域名(example.com)${PLAIN} | ${CYAN}通配(domain:*.a.com)${PLAIN} | ${CYAN}IP/CIDR${PLAIN} | ${CYAN}geosite/geoip${PLAIN}"
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 查看当前全部生效规则 (带编号)"
        echo -e " ${GREEN}2.${PLAIN} 批量添加规则 (支持多个英文逗号分隔，不覆盖已有规则)"
        echo -e " ${GREEN}3.${PLAIN} 按编号或关键字删除指定规则"
        echo -e " ${GREEN}4.${PLAIN} 一键追加 Talkatone 常用域名与核心 IP 段模板 (9 条，去重)"
        echo -e " ${GREEN}5.${PLAIN} 清空全部规则"
        echo -e " ${GREEN}6.${PLAIN} 使用终端编辑器直接编辑规则文件 (nano / vi)"
        echo -e " ${GREEN}0.${PLAIN} 返回上一级"
        echo "============================================================="

        local r_opt
        read -rp "请选择 [0-6]: " r_opt </dev/tty
        case "$r_opt" in
            1)
                echo ""
                cyan "[当前静态 ISP 分流规则清单]"
                awk '
                    {
                        line = $0
                        sub(/#.*$/, "", line)
                        gsub(/^[ \t\r]+|[ \t\r]+$/, "", line)
                        if (line != "") {
                            idx++
                            printf "  %2d. %s\n", idx, line
                        }
                    }
                    END {
                        if (idx == 0) print "  (当前规则列表为空)"
                    }
                ' "$ISP_RULES_FILE"
                pause
                ;;
            2)
                local add_input
                read -rp "请输入要添加的规则 (多个用英文逗号分隔，如 talkatone.com,69.46.75.0/24,geosite:openai): " add_input </dev/tty
                if [[ -z "${add_input// /}" ]]; then
                    yellow "未输入任何内容。"
                    continue
                fi
                local -a items
                IFS=',' read -ra items <<< "$add_input"
                local raw_item norm_item added=0 skipped=0 invalid=0
                for raw_item in "${items[@]}"; do
                    norm_item=$(normalize_warp_rule_entry "$raw_item" 2>/dev/null || true)
                    if [[ -z "$norm_item" ]]; then
                        [[ -n "${raw_item// /}" ]] && invalid=$((invalid + 1))
                        continue
                    fi
                    if awk -v target="$norm_item" '
                        {
                            sub(/#.*$/, "")
                            gsub(/^[ \t\r]+|[ \t\r]+$/, "")
                            if (tolower($0) == tolower(target)) found = 1
                        }
                        END { exit !found }
                    ' "$ISP_RULES_FILE"; then
                        skipped=$((skipped + 1))
                    else
                        echo "$norm_item" >> "$ISP_RULES_FILE"
                        added=$((added + 1))
                    fi
                done
                chmod 640 "$ISP_RULES_FILE" 2>/dev/null || true
                fix_conf_permissions 2>/dev/null || true
                green "添加完成: 新增 ${added} 条，重复跳过 ${skipped} 条，格式无效 ${invalid} 条。"
                [[ $added -gt 0 ]] && reload_isp_split_if_active
                ;;
            3)
                echo ""
                awk '
                    {
                        line = $0
                        sub(/#.*$/, "", line)
                        gsub(/^[ \t\r]+|[ \t\r]+$/, "", line)
                        if (line != "") {
                            idx++
                            printf "  %2d. %s\n", idx, line
                        }
                    }
                    END {
                        if (idx == 0) print "  (当前规则列表为空)"
                    }
                ' "$ISP_RULES_FILE"
                echo ""
                local del_input
                read -rp "请输入要删除的规则编号或域名关键字 (多个用逗号分隔): " del_input </dev/tty
                [[ -z "${del_input// /}" ]] && continue

                local -a del_raw_arr
                IFS=',' read -ra del_raw_arr <<< "$del_input"
                local del_specs="" d_tok d_trim d_norm
                for d_tok in "${del_raw_arr[@]}"; do
                    d_trim="${d_tok// /}"
                    d_trim="${d_trim//$'\t'/}"
                    d_trim="${d_trim//$'\r'/}"
                    [[ -z "$d_trim" ]] && continue
                    if [[ "$d_trim" =~ ^[0-9]+$ ]]; then
                        d_norm="$d_trim"
                    else
                        d_norm=$(normalize_warp_rule_entry "$d_trim" 2>/dev/null || printf '%s' "${d_trim,,}")
                    fi
                    if [[ -z "$del_specs" ]]; then
                        del_specs="$d_norm"
                    else
                        del_specs="${del_specs},${d_norm}"
                    fi
                done
                [[ -z "$del_specs" ]] && continue

                local tmp_rules="/tmp/isp_rules_del.$$"
                awk -v specs="$del_specs" '
                    BEGIN {
                        n = split(specs, arr, ",")
                        for (i = 1; i <= n; i++) {
                            gsub(/^[ \t\r]+|[ \t\r]+$/, "", arr[i])
                            if (arr[i] != "") targets[tolower(arr[i])] = 1
                        }
                        idx = 0; removed = 0
                    }
                    {
                        orig = $0
                        clean = $0
                        sub(/#.*$/, "", clean)
                        gsub(/^[ \t\r]+|[ \t\r]+$/, "", clean)
                        if (clean == "") {
                            print orig
                            next
                        }
                        idx++
                        idx_str = idx ""
                        if ((idx_str in targets) || (tolower(clean) in targets)) {
                            removed++
                            next
                        }
                        print orig
                    }
                    END {
                        print removed > "/dev/stderr"
                    }
                ' "$ISP_RULES_FILE" > "$tmp_rules" 2>"${tmp_rules}.cnt"

                local del_cnt=0
                del_cnt=$(cat "${tmp_rules}.cnt" 2>/dev/null || echo 0)
                rm -f "${tmp_rules}.cnt"
                if [[ "$del_cnt" =~ ^[0-9]+$ && "$del_cnt" -gt 0 ]]; then
                    mv -f "$tmp_rules" "$ISP_RULES_FILE"
                    chmod 640 "$ISP_RULES_FILE" 2>/dev/null || true
                    fix_conf_permissions 2>/dev/null || true
                    green "已成功删除 ${del_cnt} 条分流规则！"
                    reload_isp_split_if_active
                else
                    rm -f "$tmp_rules"
                    yellow "未匹配到要删除的编号或规则。"
                fi
                ;;
            4)
                append_talkatone_preset_to_isp_rules
                ;;
            5)
                local clr_confirm
                read -rp "确认清空全部静态 ISP 分流规则吗？[y/N]: " clr_confirm </dev/tty
                if [[ "${clr_confirm,,}" == "y" ]]; then
                    cat > "$ISP_RULES_FILE" << 'EOF'
# Hysteria 2 静态 ISP / 自定义落地代理智能分流规则 (每行一条)
EOF
                    chmod 640 "$ISP_RULES_FILE" 2>/dev/null || true
                    fix_conf_permissions 2>/dev/null || true
                    yellow "已清空所有静态 ISP 分流规则。"
                    reload_isp_split_if_active
                fi
                ;;
            6)
                local editor=""
                if command -v nano >/dev/null 2>&1; then
                    editor="nano"
                elif command -v vi >/dev/null 2>&1; then
                    editor="vi"
                else
                    red "未检测到 nano 或 vi 编辑器！"
                    continue
                fi
                "$editor" "$ISP_RULES_FILE" </dev/tty >/dev/tty
                chmod 640 "$ISP_RULES_FILE" 2>/dev/null || true
                fix_conf_permissions 2>/dev/null || true
                green "已保存规则文件 (当前共 $(get_isp_rules_count) 条有效规则)。"
                reload_isp_split_if_active
                ;;
            0) break ;;
            *) red "无效选项，请输入 0-6！" ;;
        esac
    done
}

isp_clear_config() {
    local confirm
    read -rp "确认清除静态 ISP 代理参数并关闭静态 ISP 出口吗？(分流规则文件可选择保留) [y/N]: " confirm </dev/tty
    [[ "${confirm,,}" != "y" ]] && { yellow "已取消。"; return 0; }

    HY_ISP_MODE="off"
    HY_ISP_PROTO="socks5"
    HY_ISP_HOST=""
    HY_ISP_PORT=""
    HY_ISP_USER=""
    HY_ISP_PASS=""
    if load_meta 2>/dev/null; then
        HY_ISP_MODE="off"
        HY_ISP_PROTO="socks5"
        HY_ISP_HOST=""
        HY_ISP_PORT=""
        HY_ISP_USER=""
        HY_ISP_PASS=""
        save_meta
        rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
        restart_and_verify
    fi
    green "已清除静态 ISP 代理参数并重载 Hysteria 2 配置。"
}

action_isp_menu() {
    load_meta 2>/dev/null || true
    while true; do
        local user_desc="无认证"
        [[ -n "${HY_ISP_USER:-}" ]] && user_desc="${HY_ISP_USER} / 密码: $([[ -n "${HY_ISP_PASS:-}" ]] && mask_secret "$HY_ISP_PASS" || echo "无")"
        echo ""
        cyan "============================================================="
        cyan "     静态 ISP / 自定义代理落地管理 (服务端原生分流)"
        cyan "============================================================="
        echo -e " 当前状态   : $(get_isp_mode_text)"
        if is_isp_configured; then
            echo -e " 代理账号   : ${CYAN}${user_desc}${PLAIN}"
        fi
        echo -e " 规则文件   : ${YELLOW}${ISP_RULES_FILE}${PLAIN}"
        echo -e " WARP 状态  : $(get_hy_warp_mode_text)"
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 配置 / 修改静态 ISP 代理 (推荐填 SOCKS5 协议支持 UDP)"
        echo -e " ${GREEN}2.${PLAIN} 切换出口模式 (关闭 / 智能分流 / 全局走静态 ISP)"
        echo -e " ${GREEN}3.${PLAIN} 管理静态 ISP 分流规则 (增删 / Talkatone 模板 / 编辑)"
        echo -e " ${GREEN}4.${PLAIN} 实测当前静态 ISP 连通性与出口 IP 质量"
        echo -e " ${RED}5.${PLAIN} 清除静态 ISP 配置"
        echo -e " ${GREEN}0.${PLAIN} 返回上一级"
        echo "============================================================="
        local isp_opt
        read -rp "请选择 [0-5]: " isp_opt </dev/tty
        case "$isp_opt" in
            1) isp_prompt_configure; pause ;;
            2) isp_configure_outbound_mode; pause ;;
            3) isp_manage_rules_menu ;;
            4) test_isp_connectivity; pause ;;
            5) isp_clear_config; pause ;;
            0) break ;;
            *) red "无效选项，请输入 0-5！" ;;
        esac
    done
}

action_outbound_menu() {
    load_meta 2>/dev/null || true
    while true; do
        echo ""
        cyan "============================================================="
        cyan "       出口分流与落地管理中心 (服务端免客户端规则)"
        cyan "============================================================="
        echo -e " 静态 ISP : $(get_isp_mode_text)"
        echo -e " WARP 出口: $(get_hy_warp_mode_text) ($(get_warp_status_text))"
        echo -e " 优先级   : ${CYAN}静态 ISP 规则 > WARP 规则 > 默认直连${PLAIN}"
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 静态 ISP / 自定义代理落地管理 (推荐，支持 SOCKS5/HTTP)"
        echo -e " ${GREEN}2.${PLAIN} WARP 管理与高质量出口优选中心 (换IP / 优选 / 独立脚本)"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        echo "============================================================="
        local out_opt
        read -rp "请选择 [0-2]: " out_opt </dev/tty
        case "$out_opt" in
            1) action_isp_menu ;;
            2) action_warp_menu ;;
            0) break ;;
            *) red "无效选项，请输入 0-2！" ;;
        esac
    done
}

reload_warp_split_if_active() {
    if [[ "${HY_WARP_MODE:-off}" == "split" ]]; then
        rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
        restart_and_verify
    fi
}

warp_manage_rules_menu() {
    ensure_warp_rules_file
    while true; do
        local total_cnt
        total_cnt=$(get_warp_rules_count)
        echo ""
        cyan "============================================================="
        cyan "       WARP 智能分流规则自定义 (${WARP_RULES_FILE})"
        cyan "============================================================="
        echo -e " 当前生效规则数: ${GREEN}${total_cnt} 条${PLAIN}  |  当前出口策略: $(get_hy_warp_mode_text)"
        echo -e " 支持格式: ${CYAN}域名(example.com)${PLAIN} | ${CYAN}通配(domain:*.a.com)${PLAIN} | ${CYAN}IP/CIDR(1.2.3.0/24)${PLAIN} | ${CYAN}分类(geosite:netflix)${PLAIN}"
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 查看当前全部生效规则 (带编号)"
        echo -e " ${GREEN}2.${PLAIN} 批量添加规则 (支持多个逗号分隔，不覆盖已有规则)"
        echo -e " ${GREEN}3.${PLAIN} 按编号或关键字删除指定规则 (可删掉不想走 WARP 的内置站点)"
        echo -e " ${GREEN}4.${PLAIN} 清空全部规则 (白名单模式：仅保留你后续手动添加的站点)"
        echo -e " ${GREEN}5.${PLAIN} 重置恢复为默认 15 条常用站点模板"
        echo -e " ${GREEN}6.${PLAIN} 使用终端编辑器直接编辑规则文件 (nano / vi)"
        echo -e " ${GREEN}0.${PLAIN} 返回上一级"
        echo "============================================================="

        local r_opt
        read -rp "请选择 [0-6]: " r_opt </dev/tty
        case "$r_opt" in
            1)
                echo ""
                cyan "[当前 WARP 分流规则清单]"
                awk '
                    {
                        line = $0
                        sub(/#.*$/, "", line)
                        gsub(/^[ \t\r]+|[ \t\r]+$/, "", line)
                        if (line != "") {
                            idx++
                            printf "  %2d. %s\n", idx, line
                        }
                    }
                    END {
                        if (idx == 0) print "  (当前规则列表为空)"
                    }
                ' "$WARP_RULES_FILE"
                pause
                ;;
            2)
                local add_input
                read -rp "请输入要添加的规则 (多个用英文逗号分隔，如 talkatone.com,104.16.0.0/12,geosite:openai): " add_input </dev/tty
                if [[ -z "${add_input// /}" ]]; then
                    yellow "未输入任何内容。"
                    continue
                fi
                local IFS=','
                local -a items
                read -ra items <<< "$add_input"
                local raw_item norm_item added=0 skipped=0 invalid=0
                for raw_item in "${items[@]}"; do
                    norm_item=$(normalize_warp_rule_entry "$raw_item" 2>/dev/null || true)
                    if [[ -z "$norm_item" ]]; then
                        [[ -n "${raw_item// /}" ]] && invalid=$((invalid + 1))
                        continue
                    fi
                    if awk -v target="$norm_item" '
                        {
                            sub(/#.*$/, "")
                            gsub(/^[ \t\r]+|[ \t\r]+$/, "")
                            if ($0 == target) found = 1
                        }
                        END { exit !found }
                    ' "$WARP_RULES_FILE"; then
                        skipped=$((skipped + 1))
                    else
                        echo "$norm_item" >> "$WARP_RULES_FILE"
                        added=$((added + 1))
                    fi
                done
                fix_conf_permissions 2>/dev/null || true
                green "添加完成: 新增 ${added} 条，重复跳过 ${skipped} 条，格式无效 ${invalid} 条。"
                [[ $added -gt 0 ]] && reload_warp_split_if_active
                ;;
            3)
                echo ""
                awk '
                    {
                        line = $0
                        sub(/#.*$/, "", line)
                        gsub(/^[ \t\r]+|[ \t\r]+$/, "", line)
                        if (line != "") {
                            idx++
                            printf "  %2d. %s\n", idx, line
                        }
                    }
                    END {
                        if (idx == 0) print "  (当前规则列表为空)"
                    }
                ' "$WARP_RULES_FILE"
                echo ""
                local del_input
                read -rp "请输入要删除的规则编号或域名关键字 (如 9 或 google.com，多个用逗号分隔): " del_input </dev/tty
                [[ -z "${del_input// /}" ]] && continue

                local -a del_raw_arr
                IFS=',' read -ra del_raw_arr <<< "$del_input"
                local del_specs="" d_tok d_trim d_norm
                for d_tok in "${del_raw_arr[@]}"; do
                    d_trim="${d_tok// /}"
                    d_trim="${d_trim//$'\t'/}"
                    d_trim="${d_trim//$'\r'/}"
                    [[ -z "$d_trim" ]] && continue
                    if [[ "$d_trim" =~ ^[0-9]+$ ]]; then
                        d_norm="$d_trim"
                    else
                        d_norm=$(normalize_warp_rule_entry "$d_trim" 2>/dev/null || printf '%s' "${d_trim,,}")
                    fi
                    if [[ -z "$del_specs" ]]; then
                        del_specs="$d_norm"
                    else
                        del_specs="${del_specs},${d_norm}"
                    fi
                done
                [[ -z "$del_specs" ]] && continue

                local tmp_rules="/tmp/warp_rules_del.$$"
                awk -v specs="$del_specs" '
                    BEGIN {
                        n = split(specs, arr, ",")
                        for (i = 1; i <= n; i++) {
                            gsub(/^[ \t\r]+|[ \t\r]+$/, "", arr[i])
                            if (arr[i] != "") targets[tolower(arr[i])] = 1
                        }
                        idx = 0; removed = 0
                    }
                    {
                        orig = $0
                        clean = $0
                        sub(/#.*$/, "", clean)
                        gsub(/^[ \t\r]+|[ \t\r]+$/, "", clean)
                        if (clean == "") {
                            print orig
                            next
                        }
                        idx++
                        idx_str = idx ""
                        if ((idx_str in targets) || (tolower(clean) in targets)) {
                            removed++
                            next
                        }
                        print orig
                    }
                    END {
                        print removed > "/dev/stderr"
                    }
                ' "$WARP_RULES_FILE" > "$tmp_rules" 2>"${tmp_rules}.cnt"

                local del_cnt=0
                del_cnt=$(cat "${tmp_rules}.cnt" 2>/dev/null || echo 0)
                rm -f "${tmp_rules}.cnt"
                if [[ "$del_cnt" =~ ^[0-9]+$ && "$del_cnt" -gt 0 ]]; then
                    mv -f "$tmp_rules" "$WARP_RULES_FILE"
                    fix_conf_permissions 2>/dev/null || true
                    green "已成功删除 ${del_cnt} 条分流规则！"
                    reload_warp_split_if_active
                else
                    rm -f "$tmp_rules"
                    yellow "未匹配到要删除的编号或规则。"
                fi
                ;;
            4)
                local clr_confirm
                read -rp "确认清空全部默认及自定义规则吗？[y/N]: " clr_confirm </dev/tty
                if [[ "${clr_confirm,,}" == "y" ]]; then
                    cat > "$WARP_RULES_FILE" << 'EOF'
# Hysteria 2 WARP 自定义白名单分流规则 (每行一条)
EOF
                    fix_conf_permissions 2>/dev/null || true
                    yellow "已清空所有规则（当前列表为空，可通过选项 2 添加需要走 WARP 的指定站点）。"
                    reload_warp_split_if_active
                fi
                ;;
            5)
                HY_WARP_CUSTOM_DOMAINS=""
                reset_warp_rules_file
                green "已重置为默认 15 条常用 AI / Google / 流媒体分流规则！"
                reload_warp_split_if_active
                ;;
            6)
                local editor=""
                if command -v nano >/dev/null 2>&1; then
                    editor="nano"
                elif command -v vi >/dev/null 2>&1; then
                    editor="vi"
                else
                    red "未检测到 nano 或 vi 编辑器！"
                    continue
                fi
                "$editor" "$WARP_RULES_FILE" </dev/tty >/dev/tty
                fix_conf_permissions 2>/dev/null || true
                green "已保存规则文件 (当前共 $(get_warp_rules_count) 条有效规则)。"
                reload_warp_split_if_active
                ;;
            0) break ;;
            *) red "无效选项，请输入 0-6！" ;;
        esac
    done
}

# 配置 Hysteria 2 出站走 WARP 的策略
warp_configure_hysteria_outbound() {
    if ! load_meta; then
        red "尚未安装 Hysteria 2，请先执行主菜单选项 1 完成安装！"
        return 1
    fi

    ensure_warp_rules_file
    local socks_addr=""
    socks_addr=$(detect_active_warp_socks 2>/dev/null || true)
    local rules_cnt
    rules_cnt=$(get_warp_rules_count)

    echo ""
    cyan "--- 配置 Hysteria 2 出口路由策略 ---"
    echo -e " 当前出口策略 : $(get_hy_warp_mode_text)"
    echo -e " 本地 WARP 代理: ${CYAN}${socks_addr:-未检测到 (如选全局/分流将自动尝试部署)}${PLAIN}"
    echo -e " 分流规则文件 : ${YELLOW}${WARP_RULES_FILE}${PLAIN} (当前 ${GREEN}${rules_cnt}${PLAIN} 条规则)"
    echo "----------------------------------------------------------------"
    echo -e " ${GREEN}1.${PLAIN} VPS 原生直连 (默认，不走 WARP)"
    echo -e " ${GREEN}2.${PLAIN} Hysteria 2 全局走 WARP 出口 (所有网站均使用 WARP 新 IP)"
    echo -e " ${GREEN}3.${PLAIN} Hysteria 2 智能分流走 WARP (按规则列表分流，其余直连)"
    echo -e " ${GREEN}4.${PLAIN} 自定义管理智能分流站点/IP/GeoSite 列表 (增删改查/白名单/编辑)"
    echo -e " ${GREEN}0.${PLAIN} 返回上一级"

    local opt
    read -rp "请选择 [0-4]: " opt </dev/tty
    case "$opt" in
        1)
            HY_WARP_MODE="off"
            rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
            restart_and_verify
            green "已切换为 VPS 原生直连出口。"
            ;;
        2|3)
            if [[ -z "$socks_addr" ]]; then
                yellow "未检测到运行中的本地 WARP SOCKS5 代理，正在自动一键部署..."
                warp_install_local_proxy || return 1
                socks_addr=$(detect_active_warp_socks 2>/dev/null || true)
            fi
            HY_WARP_SOCKS_ADDR="$socks_addr"
            [[ "$opt" == "2" ]] && HY_WARP_MODE="global" || HY_WARP_MODE="split"
            rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
            restart_and_verify
            green "Hysteria 2 出口已切换为: $(get_hy_warp_mode_text) (${HY_WARP_SOCKS_ADDR})"
            ;;
        4)
            warp_manage_rules_menu
            ;;
        0) return 0 ;;
        *) red "无效选项！" ;;
    esac
}

# 调用完整版 fscarmen/warp 原版菜单 (独立脚本菜单)
launch_fscarmen_warp_menu() {
    local warp_script="/root/warp_menu.sh"
    green "正在拉取完整版 WARP 管理脚本 (fscarmen/warp)..."
    if curl -fsSL --connect-timeout 8 -m 20 "https://gitlab.com/fscarmen/warp/-/raw/main/menu.sh" -o "$warp_script" 2>/dev/null \
        || curl -fsSL --connect-timeout 8 -m 20 "https://raw.githubusercontent.com/fscarmen/warp-sh/main/menu.sh" -o "$warp_script" 2>/dev/null; then
        chmod +x "$warp_script"
        ln -sf "$warp_script" /usr/local/bin/warp 2>/dev/null || true
        bash "$warp_script"
    else
        rm -f "$warp_script"
        red "拉取 fscarmen/warp 脚本失败，请检查 VPS 网络！"
    fi
}

warp_uninstall_local() {
    local silent_mode="${1:-0}"
    systemctl stop hysteria-warp.service >/dev/null 2>&1 || true
    systemctl disable hysteria-warp.service >/dev/null 2>&1 || true
    rm -f "$WARP_SERVICE" "$WARP_BIN" "$WARP_CONF"
    systemctl daemon-reload
    HY_WARP_ENDPOINT=""
    if [[ "$silent_mode" != "1" ]] && load_meta 2>/dev/null; then
        local was_enabled=0
        [[ "${HY_WARP_MODE:-off}" != "off" ]] && was_enabled=1
        HY_WARP_MODE="off"
        HY_WARP_ENDPOINT=""
        save_meta 2>/dev/null || true
        fix_conf_permissions 2>/dev/null || true
        if [[ $was_enabled -eq 1 ]]; then
            rebuild_configs "$HY_PORT" "${HY_HOP_END:-}"
            restart_and_verify
        fi
    fi
    [[ "$silent_mode" != "1" ]] && green "已关闭并清理内置轻量 WARP 服务，Hysteria 2 已自动切回直连。"
}

action_warp_menu() {
    load_meta 2>/dev/null || true
    while true; do
        local ep_display="${YELLOW}未配置 (未安装)${PLAIN}"
        if (is_warp_local_installed || [[ -f /etc/wireguard/warp.conf ]]) && [[ -n "${HY_WARP_ENDPOINT:-}" ]]; then
            ep_display="${CYAN}${HY_WARP_ENDPOINT}${PLAIN}"
        elif is_warp_local_installed || [[ -f /etc/wireguard/warp.conf ]]; then
            ep_display="${CYAN}162.159.192.1:2408 (默认)${PLAIN}"
        fi
        echo ""
        cyan "============================================================="
        cyan "       WARP 管理与高质量出口优选中心"
        cyan "============================================================="
        echo -e " WARP 引擎状态 : $(get_warp_status_text)"
        echo -e " 入口 Endpoint : ${ep_display}"
        echo -e " Hy2 出口策略  : $(get_hy_warp_mode_text)"
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 一键部署轻量 WARP 本地代理 (wireproxy SOCKS5，零路由侵入)"
        echo -e " ${GREEN}2.${PLAIN} 切换 Hysteria 2 出口策略 (直连 / 全局 WARP / 智能分流)"
        echo -e " ${GREEN}3.${PLAIN} 自定义管理智能分流规则列表 (增删站点 / IP段 / GeoSite / 清空重设)"
        echo -e " ${GREEN}4.${PLAIN} 一键更换 WARP 出口 IP (刷新获取新 IP)"
        echo -e " ${GREEN}5.${PLAIN} 检测当前 WARP 出口质量 (Google / ChatGPT / Claude / Netflix)"
        echo -e " ${GREEN}6.${PLAIN} 自动优选高质量 WARP 出口 IP (循环刷取直到解锁/无验证码)"
        echo -e " ${GREEN}7.${PLAIN} 优选 WARP 入口 Endpoint (Cloudflare 边缘节点延迟测速并应用)"
        echo " -----------------------------------------------------------"
        echo -e " ${GREEN}8.${PLAIN} 启动完整版 fscarmen/warp 原版菜单 (独立脚本完整菜单)"
        if is_warp_local_installed; then
            echo -e " ${RED}9.${PLAIN} 卸载内置轻量 WARP 本地代理"
        else
            echo -e " ${YELLOW}9.${PLAIN} 卸载内置轻量 WARP 本地代理 (当前未安装)"
        fi
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        echo "============================================================="
        read -rp "请选择 [0-9]: " opt </dev/tty
        case "$opt" in
            1) warp_install_local_proxy; pause ;;
            2) warp_configure_hysteria_outbound; pause ;;
            3) warp_manage_rules_menu ;;
            4) warp_rotate_ip; pause ;;
            5) check_warp_exit_quality; pause ;;
            6) warp_auto_hunt_clean_ip; pause ;;
            7) warp_optimize_endpoint; pause ;;
            8) launch_fscarmen_warp_menu ;;
            9) warp_uninstall_local 0; pause ;;
            0) break ;;
            *) red "无效选项，请输入 0-9！" ;;
        esac
    done
}

# -------------------- VLESS-REALITY (官方 Xray-core) 管理模块 --------------------

REALITY_SNI_PRESETS=(
    "addons.mozilla.org"
    "www.amazon.com"
    "www.nvidia.com"
    "www.samsung.com"
    "www.ebay.com"
    "dl.google.com"
)

REALITY_FP_LIST=(
    "chrome"
    "firefox"
    "safari"
    "ios"
    "android"
    "edge"
    "randomized"
)

ensure_xray_service_user() {
    if ! id -u "$XRAY_SERVICE_USER" >/dev/null 2>&1; then
        local nologin_shell="/usr/sbin/nologin"
        [[ -x "$nologin_shell" ]] || nologin_shell="/sbin/nologin"
        [[ -x "$nologin_shell" ]] || nologin_shell="/bin/false"
        if command -v useradd >/dev/null 2>&1; then
            useradd -r -s "$nologin_shell" -M -d "$XRAY_CONF_DIR" "$XRAY_SERVICE_USER" 2>/dev/null || true
        elif command -v adduser >/dev/null 2>&1; then
            adduser -S -D -H -s "$nologin_shell" "$XRAY_SERVICE_USER" 2>/dev/null || true
        fi
    fi
}

fix_xray_conf_permissions() {
    mkdir -p "$XRAY_CONF_DIR"
    if id -u "$XRAY_SERVICE_USER" >/dev/null 2>&1; then
        chown -R "${XRAY_SERVICE_USER}:${XRAY_SERVICE_USER}" "$XRAY_CONF_DIR" 2>/dev/null || true
    fi
    chmod 750 "$XRAY_CONF_DIR" 2>/dev/null || true
    [[ -f "$XRAY_CONF_FILE" ]] && chmod 640 "$XRAY_CONF_FILE" 2>/dev/null || true
    [[ -f "${XRAY_CONF_DIR}/geoip.dat" ]] && chmod 644 "${XRAY_CONF_DIR}/geoip.dat" 2>/dev/null || true
    [[ -f "${XRAY_CONF_DIR}/geosite.dat" ]] && chmod 644 "${XRAY_CONF_DIR}/geosite.dat" 2>/dev/null || true
    if [[ -f "$XRAY_META_FILE" ]]; then
        chown root:root "$XRAY_META_FILE" 2>/dev/null || true
        chmod 600 "$XRAY_META_FILE" 2>/dev/null || true
    fi
    fix_selinux_contexts
}

is_tcp_port_listening() {
    local p="$1"
    is_valid_port "$p" || return 1
    is_tcp_port_in_use "$p"
}

pick_random_free_tcp_port() {
    local ignore_port="${1:-}"
    local min_p="${2:-10000}"
    local max_p="${3:-55000}"
    local attempt p
    for (( attempt = 0; attempt < 30; attempt++ )); do
        p=$(shuf -i "${min_p}-${max_p}" -n 1)
        [[ "$p" == "$ignore_port" ]] && continue
        if ! is_tcp_port_in_use "$p"; then
            echo "$p"
            return 0
        fi
    done
    shuf -i "${min_p}-${max_p}" -n 1
}

get_local_xray_version() {
    if [[ -x "$XRAY_BIN" ]]; then
        local out v=""
        out=$("$XRAY_BIN" version 2>/dev/null | head -n 1)
        v=$(grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' <<< "$out" | head -n 1)
        [[ -n "$v" ]] && echo "v${v}"
    fi
}

get_latest_xray_version() {
    local eff_url tag=""
    eff_url=$(curl -fsSLI --connect-timeout 6 -m 10 -o /dev/null -w '%{url_effective}' "https://github.com/XTLS/Xray-core/releases/latest" 2>/dev/null || true)
    if [[ "$eff_url" == *"/releases/tag/"* ]]; then
        tag="${eff_url##*/releases/tag/}"
        tag="${tag%%\?*}"
        tag="${tag%%#*}"
    fi
    if [[ -z "$tag" ]]; then
        local json line
        json=$(curl -fsSL --connect-timeout 6 -m 12 "https://api.github.com/repos/XTLS/Xray-core/releases/latest" 2>/dev/null || true)
        line=$(grep -m1 '"tag_name"' <<< "$json" || true)
        tag=$(sed -E 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/' <<< "$line")
    fi
    if [[ "$tag" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+ ]]; then
        [[ "$tag" == v* ]] && echo "$tag" || echo "v${tag}"
    fi
}

get_xray_service_status_text() {
    if [[ ! -x "$XRAY_BIN" ]]; then
        echo -e "${YELLOW}未安装${PLAIN}"
    elif systemctl is-active --quiet xray-reality.service 2>/dev/null; then
        echo -e "${GREEN}运行中${PLAIN}"
    else
        echo -e "${RED}已停止${PLAIN}"
    fi
}

get_xray_summary_text() {
    if [[ ! -x "$XRAY_BIN" ]]; then
        echo -e "${YELLOW}未安装${PLAIN}"
        return 0
    fi
    local xr_ver xr_port="?"
    xr_ver=$(get_local_xray_version)
    [[ -z "$xr_ver" ]] && xr_ver="未知"
    if [[ -f "$XRAY_META_FILE" ]]; then
        xr_port=$(awk -F= '/^XR_PORT=/{gsub(/['\''"]/, "", $2); print $2; exit}' "$XRAY_META_FILE" 2>/dev/null || echo "?")
    fi
    if systemctl is-active --quiet xray-reality.service 2>/dev/null; then
        echo -e "${GREEN}运行中${PLAIN} (TCP ${CYAN}${xr_port}${PLAIN} / Xray ${YELLOW}${xr_ver}${PLAIN})"
    else
        echo -e "${RED}已停止${PLAIN} (TCP ${CYAN}${xr_port}${PLAIN} / Xray ${YELLOW}${xr_ver}${PLAIN})"
    fi
}

load_xray_meta() {
    if [[ -f "$XRAY_META_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$XRAY_META_FILE"
        XR_PORT="${XR_PORT:-}"
        XR_UUID="${XR_UUID:-}"
        XR_PRIV_KEY="${XR_PRIV_KEY:-}"
        XR_PUB_KEY="${XR_PUB_KEY:-}"
        XR_SID="${XR_SID:-}"
        XR_SNI="${XR_SNI:-addons.mozilla.org}"
        XR_FP="${XR_FP:-chrome}"
        XR_BAN_BT="${XR_BAN_BT:-1}"
        XR_BAN_AD="${XR_BAN_AD:-0}"
        XR_BAN_CN="${XR_BAN_CN:-0}"
        XR_IP_STRATEGY="${XR_IP_STRATEGY:-AsIs}"
        XR_DNS_MODE="${XR_DNS_MODE:-system}"
        XR_FOLLOW_OUTBOUND="${XR_FOLLOW_OUTBOUND:-1}"
        return 0
    fi
    return 1
}

save_xray_meta() {
    mkdir -p "$XRAY_CONF_DIR"
    cat > "$XRAY_META_FILE" << EOF
XR_PORT=$(printf '%q' "${XR_PORT:-}")
XR_UUID=$(printf '%q' "${XR_UUID:-}")
XR_PRIV_KEY=$(printf '%q' "${XR_PRIV_KEY:-}")
XR_PUB_KEY=$(printf '%q' "${XR_PUB_KEY:-}")
XR_SID=$(printf '%q' "${XR_SID:-}")
XR_SNI=$(printf '%q' "${XR_SNI:-addons.mozilla.org}")
XR_FP=$(printf '%q' "${XR_FP:-chrome}")
XR_BAN_BT=$(printf '%q' "${XR_BAN_BT:-1}")
XR_BAN_AD=$(printf '%q' "${XR_BAN_AD:-0}")
XR_BAN_CN=$(printf '%q' "${XR_BAN_CN:-0}")
XR_IP_STRATEGY=$(printf '%q' "${XR_IP_STRATEGY:-AsIs}")
XR_DNS_MODE=$(printf '%q' "${XR_DNS_MODE:-system}")
XR_FOLLOW_OUTBOUND=$(printf '%q' "${XR_FOLLOW_OUTBOUND:-1}")
EOF
    chown root:root "$XRAY_META_FILE" 2>/dev/null || true
    chmod 600 "$XRAY_META_FILE" 2>/dev/null || true
}

extract_xray_zip() {
    local zip_file="$1"
    local dst_dir="$2"
    mkdir -p "$dst_dir"
    if command -v unzip >/dev/null 2>&1; then
        unzip -qo "$zip_file" -d "$dst_dir"
        return $?
    elif command -v python3 >/dev/null 2>&1; then
        python3 - "$zip_file" "$dst_dir" << 'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "r") as zf:
    zf.extractall(sys.argv[2])
PY
        return $?
    else
        yellow "正在按需安装 unzip 以解压官方 Xray-core..."
        pkg_install unzip
        command -v unzip >/dev/null 2>&1 && unzip -qo "$zip_file" -d "$dst_dir"
    fi
}

extract_dgst_sha256() {
    local dgst_file="$1"
    [[ -s "$dgst_file" ]] || return 1
    awk '
        {
            low = tolower($0)
            if (low ~ /sha2?-?256/) {
                val = low
                sub(/^[^=]*=[ \t]*/, "", val)
                gsub(/[ \t\r\n]+/, "", val)
                if (length(val) == 64 && val ~ /^[0-9a-f]+$/) {
                    print val
                    exit
                }
            }
        }
    ' "$dgst_file"
}

write_xray_systemd_service() {
    ensure_xray_service_user
    mkdir -p "$XRAY_CONF_DIR"

    local sd_ver="" legacy_sd=0
    sd_ver=$(get_systemd_version)
    if [[ "$sd_ver" =~ ^[0-9]+$ ]] && (( sd_ver < 229 )); then
        legacy_sd=1
    fi

    local run_user_lines="" cap_lines="" nnp_line="NoNewPrivileges=true"
    if [[ $legacy_sd -eq 1 ]]; then
        if [[ -n "${XR_PORT:-}" ]] && is_valid_port "$XR_PORT" && (( XR_PORT < 1024 )); then
            run_user_lines=""
            cap_lines=""
            nnp_line=""
        elif id -u "$XRAY_SERVICE_USER" >/dev/null 2>&1; then
            run_user_lines="User=${XRAY_SERVICE_USER}
Group=${XRAY_SERVICE_USER}"
        fi
    else
        if id -u "$XRAY_SERVICE_USER" >/dev/null 2>&1; then
            run_user_lines="User=${XRAY_SERVICE_USER}
Group=${XRAY_SERVICE_USER}"
        fi
        cap_lines="CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE"
    fi

    {
        echo "[Unit]"
        echo "Description=Xray VLESS-REALITY Service"
        echo "Documentation=https://xtls.github.io/"
        echo "After=network-online.target nss-lookup.target"
        echo "Wants=network-online.target"
        echo ""
        echo "[Service]"
        echo "Type=simple"
        [[ -n "$run_user_lines" ]] && echo "$run_user_lines"
        echo "Environment=XRAY_LOCATION_ASSET=${XRAY_CONF_DIR}"
        echo "ExecStart=${XRAY_BIN} run -c ${XRAY_CONF_FILE}"
        echo "WorkingDirectory=${XRAY_CONF_DIR}"
        [[ -n "$cap_lines" ]] && echo "$cap_lines"
        [[ -n "$nnp_line" ]] && echo "$nnp_line"
        echo "LimitNOFILE=1048576"
        echo "Restart=on-failure"
        echo "RestartPreventExitStatus=23"
        echo "RestartSec=3s"
        echo ""
        echo "[Install]"
        echo "WantedBy=multi-user.target"
    } > "$XRAY_SERVICE_FILE"

    fix_xray_conf_permissions
    systemctl daemon-reload
}

install_or_upgrade_xray_core() {
    local strict_sha="${1:-0}"
    local target_ver="${2:-}"
    local arch zip_name=""
    arch=$(uname -m)
    case "$arch" in
        x86_64|amd64)  zip_name="Xray-linux-64.zip" ;;
        aarch64|arm64) zip_name="Xray-linux-arm64-v8a.zip" ;;
        armv7l)        zip_name="Xray-linux-arm32-v7a.zip" ;;
        s390x)         zip_name="Xray-linux-s390x.zip" ;;
        *)
            red "错误: 官方 Xray-core 暂未提供针对架构 (${arch}) 的预编译核心！"
            return 1
            ;;
    esac

    if [[ -z "$target_ver" ]]; then
        target_ver=$(get_latest_xray_version)
    fi
    if [[ -z "$target_ver" ]]; then
        red "无法获取官方 XTLS/Xray-core 最新版本信息！"
        return 1
    fi

    local base_url="https://github.com/XTLS/Xray-core/releases/download/${target_ver}"
    local tmp_dir="/tmp/xray_dl.$$"
    local tmp_zip="${tmp_dir}/${zip_name}"
    local tmp_dgst="${tmp_dir}/${zip_name}.dgst"
    rm -rf "$tmp_dir"
    mkdir -p "$tmp_dir"

    green "正在下载官方 Xray-core ${target_ver} (${zip_name}):"
    if ! curl -fL# --connect-timeout 8 -m 120 -o "$tmp_zip" "${base_url}/${zip_name}"; then
        rm -rf "$tmp_dir"
        red "Xray-core 下载失败，请检查 VPS 与 GitHub 的连通性！"
        return 1
    fi

    local sha_note="已跳过"
    if curl -fsSL --connect-timeout 6 -m 15 -o "$tmp_dgst" "${base_url}/${zip_name}.dgst" 2>/dev/null && [[ -s "$tmp_dgst" ]]; then
        local expected actual
        expected=$(extract_dgst_sha256 "$tmp_dgst")
        if [[ -n "$expected" ]] && command -v sha256sum >/dev/null 2>&1; then
            actual=$(sha256sum "$tmp_zip" | awk '{print tolower($1)}')
            if [[ "$actual" != "$expected" ]]; then
                rm -rf "$tmp_dir"
                red "SHA-256 校验失败，疑似文件损坏或被篡改，已中止安装！"
                return 1
            fi
            sha_note="SHA-256 校验通过"
        elif [[ "$strict_sha" == "1" ]]; then
            rm -rf "$tmp_dir"
            red "自动同步中止: 无法解析 .dgst 中的 SHA-256 指纹！"
            return 1
        fi
    elif [[ "$strict_sha" == "1" ]]; then
        rm -rf "$tmp_dir"
        red "自动同步中止: 无法下载官方 .dgst 校验文件，为保障安全已放弃无人值守覆盖。"
        return 1
    fi

    local ext_dir="${tmp_dir}/ext"
    if ! extract_xray_zip "$tmp_zip" "$ext_dir" || [[ ! -f "${ext_dir}/xray" ]]; then
        rm -rf "$tmp_dir"
        red "解压 Xray-core 失败！"
        return 1
    fi

    chmod 755 "${ext_dir}/xray"
    if ! "${ext_dir}/xray" version >/dev/null 2>&1; then
        rm -rf "$tmp_dir"
        red "新下载的 Xray 二进制无法正常执行！"
        return 1
    fi

    mkdir -p "$XRAY_CONF_DIR"
    mv -f "${ext_dir}/xray" "$XRAY_BIN"
    chmod 755 "$XRAY_BIN"
    if [[ ! -s "${XRAY_CONF_DIR}/geoip.dat" && -s "${ext_dir}/geoip.dat" ]]; then
        cp -f "${ext_dir}/geoip.dat" "${XRAY_CONF_DIR}/geoip.dat"
    fi
    if [[ ! -s "${XRAY_CONF_DIR}/geosite.dat" && -s "${ext_dir}/geosite.dat" ]]; then
        cp -f "${ext_dir}/geosite.dat" "${XRAY_CONF_DIR}/geosite.dat"
    fi
    rm -rf "$tmp_dir"

    write_xray_systemd_service
    local ver_now
    ver_now=$(get_local_xray_version)
    green "Xray 官方核心就绪！版本: ${ver_now:-$target_ver} (${zip_name} / ${sha_note})"
    return 0
}

xray_update_geo_dat() {
    mkdir -p "$XRAY_CONF_DIR"
    local tmp_dir="/tmp/xray_geo.$$"
    rm -rf "$tmp_dir"
    mkdir -p "$tmp_dir"

    local base_url="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download"
    local ok=1 f
    for f in geoip.dat geosite.dat; do
        green "正在下载最新 ${f} ..."
        if ! curl -fL# --connect-timeout 8 -m 120 -o "${tmp_dir}/${f}" "${base_url}/${f}" || [[ ! -s "${tmp_dir}/${f}" ]]; then
            red "下载 ${f} 失败！"
            ok=0
            break
        fi
    done

    if [[ $ok -ne 1 ]]; then
        rm -rf "$tmp_dir"
        return 1
    fi

    mv -f "${tmp_dir}/geoip.dat" "${XRAY_CONF_DIR}/geoip.dat"
    mv -f "${tmp_dir}/geosite.dat" "${XRAY_CONF_DIR}/geosite.dat"
    rm -rf "$tmp_dir"
    fix_xray_conf_permissions

    if systemctl is-active --quiet xray-reality.service 2>/dev/null; then
        systemctl restart xray-reality.service >/dev/null 2>&1 || true
        sleep 1
    fi
    green "Xray GeoIP / GeoSite 规则数据库更新完成！"
    return 0
}

xray_restart_and_verify() {
    if [[ ! -x "$XRAY_BIN" || ! -f "$XRAY_CONF_FILE" ]]; then
        red "尚未安装或配置 VLESS-REALITY！"
        return 1
    fi
    if ! XRAY_LOCATION_ASSET="$XRAY_CONF_DIR" "$XRAY_BIN" run -test -c "$XRAY_CONF_FILE" >/dev/null 2>&1; then
        red "Xray 配置预校验失败，详细信息如下："
        XRAY_LOCATION_ASSET="$XRAY_CONF_DIR" "$XRAY_BIN" run -test -c "$XRAY_CONF_FILE" 2>&1 | tail -n 20 || true
        return 1
    fi

    systemctl enable xray-reality.service >/dev/null 2>&1 || true
    systemctl restart xray-reality.service >/dev/null 2>&1 || true
    sleep 1

    if ! systemctl is-active --quiet xray-reality.service 2>/dev/null; then
        sleep 1
    fi
    if ! systemctl is-active --quiet xray-reality.service 2>/dev/null; then
        red "xray-reality 服务启动失败！最近 20 行日志如下："
        journalctl -u xray-reality.service -n 20 --no-pager
        return 1
    fi

    load_xray_meta 2>/dev/null || true
    if [[ -n "${XR_PORT:-}" ]] && is_tcp_port_listening "$XR_PORT"; then
        green "VLESS-REALITY 服务运行正常，已实测监听 TCP ${XR_PORT}！"
    else
        yellow "xray-reality 进程已启动，请通过服务控制/体检复核 TCP ${XR_PORT:-?} 监听状态。"
    fi
    return 0
}

xray_core_check_and_upgrade() {
    local silent="${1:-0}"
    if [[ ! -x "$XRAY_BIN" ]]; then
        red "尚未安装 Xray (VLESS-REALITY)！"
        return 1
    fi

    load_xray_meta 2>/dev/null || true
    local local_ver latest_ver
    local_ver=$(get_local_xray_version)
    latest_ver=$(get_latest_xray_version)

    echo -e " 当前 Xray 版本: ${YELLOW}${local_ver:-未知}${PLAIN}"
    echo -e " 官方最新版本  : ${GREEN}${latest_ver:-获取失败}${PLAIN}"

    if [[ -z "$latest_ver" ]]; then
        red "无法获取官方 XTLS/Xray-core 最新版本信息，已中止更新。"
        return 1
    fi
    if [[ -n "$local_ver" && "$local_ver" == "$latest_ver" ]]; then
        green "当前 Xray 版本 (${local_ver}) 已与官方最新版保持同步，无需重复更新。"
        return 0
    fi

    if [[ "$silent" == "0" ]]; then
        local confirm
        read -rp "发现官方 Xray 新版本 (${latest_ver})，是否立即热更新？[Y/n]: " confirm </dev/tty
        [[ "${confirm,,}" == "n" ]] && return 0
    fi

    local was_active=0
    systemctl is-active --quiet xray-reality.service 2>/dev/null && was_active=1
    local backup_bin="${XRAY_BIN}.bak.$$"
    cp -f "$XRAY_BIN" "$backup_bin" 2>/dev/null || true

    if ! install_or_upgrade_xray_core "$silent" "$latest_ver"; then
        rm -f "$backup_bin"
        return 1
    fi

    if [[ $was_active -eq 1 || "$silent" == "0" ]]; then
        if ! xray_restart_and_verify; then
            if [[ -x "$backup_bin" ]]; then
                red "新 Xray 内核启动异常，正在自动回滚至升级前版本 (${local_ver:-backup})..."
                mv -f "$backup_bin" "$XRAY_BIN"
                chmod 755 "$XRAY_BIN"
                fix_selinux_contexts
                systemctl restart xray-reality.service >/dev/null 2>&1 || true
            fi
            return 1
        fi
    fi

    rm -f "$backup_bin"
    green "Xray 官方内核同步完成: ${local_ver:-unknown} -> ${latest_ver}"
    return 0
}

generate_xray_uuid() {
    local u=""
    if [[ -x "$XRAY_BIN" ]]; then
        u=$("$XRAY_BIN" uuid 2>/dev/null | tr -d ' \r\n')
    fi
    if [[ -z "$u" && -r /proc/sys/kernel/random/uuid ]]; then
        u=$(tr -d ' \r\n' < /proc/sys/kernel/random/uuid)
    fi
    if [[ -z "$u" ]] && command -v uuidgen >/dev/null 2>&1; then
        u=$(uuidgen 2>/dev/null | tr '[:upper:]' '[:lower:]' | tr -d ' \r\n')
    fi
    [[ -n "$u" ]] && printf '%s' "$u"
}

generate_xray_reality_keypair() {
    [[ -x "$XRAY_BIN" ]] || return 1
    local out priv pub
    out=$("$XRAY_BIN" x25519 2>/dev/null) || return 1
    priv=$(awk '
        {
            low = tolower($0)
            if (low ~ /^private[ \t]*key[ \t]*:/) {
                val = $0
                sub(/^[^:]*:[ \t]*/, "", val)
                gsub(/[ \t\r\n]+/, "", val)
                print val
                exit
            }
        }
    ' <<< "$out")
    pub=$(awk '
        {
            low = tolower($0)
            if (low ~ /^(public[ \t]*key|password([ \t]*\(publickey\))?)[ \t]*:/) {
                val = $0
                sub(/^[^:]*:[ \t]*/, "", val)
                gsub(/[ \t\r\n]+/, "", val)
                print val
                exit
            }
        }
    ' <<< "$out")
    if [[ -z "$priv" || -z "$pub" ]]; then
        return 1
    fi
    printf '%s|%s' "$priv" "$pub"
    return 0
}

generate_xray_short_id() {
    openssl rand -hex 4 2>/dev/null | tr -d ' \r\n'
}

verify_reality_sni() {
    local sni="$1"
    [[ -z "$sni" ]] && return 1
    local out=""
    if command -v timeout >/dev/null 2>&1; then
        out=$(timeout 5 openssl s_client -connect "${sni}:443" -servername "${sni}" -tls1_3 -alpn h2 </dev/null 2>&1 || true)
    else
        out=$(openssl s_client -connect "${sni}:443" -servername "${sni}" -tls1_3 -alpn h2 </dev/null 2>&1 || true)
    fi
    if grep -Eq 'Protocol[[:space:]]*:[[:space:]]*TLSv1\.3|New,[[:space:]]*TLSv1\.3' <<< "$out"; then
        if grep -Eq 'ALPN protocol:[[:space:]]*h2' <<< "$out"; then
            green "SNI 探测通过: ${sni} 支持 TLS 1.3 + H2！"
        else
            green "SNI 探测通过: ${sni} 支持 TLS 1.3。"
        fi
        return 0
    fi
    return 1
}

build_xray_rule_arrays_from_file() {
    local target_file="$1"
    XR_TMP_DOMAINS_JSON=""
    XR_TMP_IPS_JSON=""
    [[ -f "$target_file" ]] || return 0

    local raw_line norm entry
    declare -A seen_xr=()
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
        norm=$(normalize_warp_rule_entry "$raw_line" 2>/dev/null || true)
        [[ -z "$norm" ]] && continue
        [[ -n "${seen_xr[$norm]:-}" ]] && continue
        seen_xr["$norm"]=1

        if [[ "$norm" == geosite:* ]]; then
            entry="\"$(json_escape "$norm")\""
            XR_TMP_DOMAINS_JSON="${XR_TMP_DOMAINS_JSON:+${XR_TMP_DOMAINS_JSON}, }${entry}"
        elif [[ "$norm" == geoip:* ]]; then
            entry="\"$(json_escape "$norm")\""
            XR_TMP_IPS_JSON="${XR_TMP_IPS_JSON:+${XR_TMP_IPS_JSON}, }${entry}"
        elif [[ "$norm" == domain:* ]]; then
            local dval="${norm#domain:}"
            if [[ "$dval" == \*.* ]]; then
                entry="\"$(json_escape "domain:${dval#*.}")\""
            elif [[ "$dval" == *\** ]]; then
                local clean_d="${dval//\*/}"
                clean_d="${clean_d#.}"
                [[ -z "$clean_d" ]] && continue
                entry="\"$(json_escape "domain:${clean_d}")\""
            else
                entry="\"$(json_escape "full:${dval}")\""
            fi
            XR_TMP_DOMAINS_JSON="${XR_TMP_DOMAINS_JSON:+${XR_TMP_DOMAINS_JSON}, }${entry}"
        elif [[ "$norm" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]{1,2})?$ ]] || [[ "$norm" == *:* ]]; then
            entry="\"$(json_escape "$norm")\""
            XR_TMP_IPS_JSON="${XR_TMP_IPS_JSON:+${XR_TMP_IPS_JSON}, }${entry}"
        else
            entry="\"$(json_escape "domain:${norm}")\""
            XR_TMP_DOMAINS_JSON="${XR_TMP_DOMAINS_JSON:+${XR_TMP_DOMAINS_JSON}, }${entry}"
        fi
    done < "$target_file"
}

emit_xray_isp_outbound_json() {
    local proto="${HY_ISP_PROTO:-socks5}"
    local host="${HY_ISP_HOST:-}"
    local port="${HY_ISP_PORT:-}"
    local user="${HY_ISP_USER:-}"
    local pass="${HY_ISP_PASS:-}"
    local esc_host esc_user esc_pass
    esc_host=$(json_escape "$host")
    esc_user=$(json_escape "$user")
    esc_pass=$(json_escape "$pass")

    local xproto="socks"
    [[ "$proto" == "http" ]] && xproto="http"

    local auth_part=""
    if [[ -n "$user" || -n "$pass" ]]; then
        auth_part=", \"user\": \"${esc_user}\", \"pass\": \"${esc_pass}\""
    fi
    printf '    {"tag": "isp", "protocol": "%s", "settings": {"address": "%s", "port": %s%s}}' \
        "$xproto" "$esc_host" "$port" "$auth_part"
}

emit_xray_warp_outbound_json() {
    local socks_addr="$1"
    local whost wport
    whost="${socks_addr%:*}"
    wport="${socks_addr##*:}"
    whost="${whost#\[}"
    whost="${whost%\]}"
    printf '    {"tag": "warp", "protocol": "socks", "settings": {"address": "%s", "port": %s}}' \
        "$(json_escape "$whost")" "$wport"
}

emit_xray_direct_outbound_json() {
    local strategy="${XR_IP_STRATEGY:-AsIs}"
    if [[ "$strategy" == "UseIPv4v6" || "$strategy" == "UseIPv6v4" ]]; then
        printf '    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "%s"}}}' "$strategy"
    else
        printf '    {"tag": "direct", "protocol": "freedom"}'
    fi
}

xray_detect_listen_addr() {
    if [[ -f /proc/net/if_inet6 ]]; then
        local bind_only=""
        bind_only=$(sysctl -n net.ipv6.bindv6only 2>/dev/null || echo "0")
        if [[ "$bind_only" == "0" ]] && ip -6 addr show scope global 2>/dev/null | grep -q 'inet6 '; then
            echo "::"
            return 0
        fi
    fi
    echo "0.0.0.0"
}

print_plain_qr_if_requested() {
    local url_file="$1"
    [[ -s "$url_file" ]] || return 0
    if command -v qrencode >/dev/null 2>&1; then
        local qr_opt=""
        read -rp "是否在终端打印 Reality 节点二维码？[y/N]: " qr_opt </dev/tty
        if [[ "${qr_opt,,}" == "y" || "$qr_opt" == "1" ]]; then
            echo ""
            cyan "请使用客户端扫描下方二维码:"
            local url_txt
            url_txt=$(tr -d '\015\012' < "$url_file")
            if ! printf '%s' "$url_txt" | qrencode -t UTF8 -l L -m 2 2>/dev/null; then
                printf '%s' "$url_txt" | qrencode -t ANSIUTF8 -l L -m 2 2>/dev/null || true
            fi
        fi
    else
        yellow "提示: 如需在终端直接打印二维码，可安装 qrencode (apt/dnf install qrencode)。"
    fi
}

rebuild_clash_meta_yaml() {
    mkdir -p "$CLIENT_DIR"
    local has_hy2=0 has_xr=0
    local cur_hy_cert_mode="" cur_hy_domain="" cur_hy_port="" cur_hy_hop="0" cur_hy_hop_end=""
    local cur_hy_pwd="" cur_hy_obfs="0" cur_hy_obfs_pwd="" cur_hy_pin="" cur_hy_v4="" cur_hy_v6=""
    if [[ -x "$BIN_PATH" && -f "$META_FILE" ]]; then
        (
            # shellcheck disable=SC1090
            source "$META_FILE"
        ) >/dev/null 2>&1 && has_hy2=1
        cur_hy_cert_mode=$(bash -c 'source "$1"; printf "%s" "${HY_CERT_MODE:-}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_domain=$(bash -c 'source "$1"; printf "%s" "${HY_DOMAIN:-}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_port=$(bash -c 'source "$1"; printf "%s" "${HY_PORT:-}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_hop=$(bash -c 'source "$1"; printf "%s" "${HY_HOP_ENABLE:-0}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_hop_end=$(bash -c 'source "$1"; printf "%s" "${HY_HOP_END:-}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_pwd=$(bash -c 'source "$1"; printf "%s" "${HY_AUTH_PWD:-}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_obfs=$(bash -c 'source "$1"; printf "%s" "${HY_OBFS_ENABLE:-0}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_obfs_pwd=$(bash -c 'source "$1"; printf "%s" "${HY_OBFS_PWD:-}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_pin=$(bash -c 'source "$1"; printf "%s" "${HY_PIN_SHA256:-}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_v4=$(bash -c 'source "$1"; printf "%s" "${HY_IPV4:-}"' -- "$META_FILE" 2>/dev/null || true)
        cur_hy_v6=$(bash -c 'source "$1"; printf "%s" "${HY_IPV6:-}"' -- "$META_FILE" 2>/dev/null || true)
    fi

    local cur_xr_port="" cur_xr_uuid="" cur_xr_pub="" cur_xr_sid="" cur_xr_sni="" cur_xr_fp=""
    if [[ -x "$XRAY_BIN" && -f "$XRAY_META_FILE" ]]; then
        has_xr=1
        cur_xr_port=$(bash -c 'source "$1"; printf "%s" "${XR_PORT:-}"' -- "$XRAY_META_FILE" 2>/dev/null || true)
        cur_xr_uuid=$(bash -c 'source "$1"; printf "%s" "${XR_UUID:-}"' -- "$XRAY_META_FILE" 2>/dev/null || true)
        cur_xr_pub=$(bash -c 'source "$1"; printf "%s" "${XR_PUB_KEY:-}"' -- "$XRAY_META_FILE" 2>/dev/null || true)
        cur_xr_sid=$(bash -c 'source "$1"; printf "%s" "${XR_SID:-}"' -- "$XRAY_META_FILE" 2>/dev/null || true)
        cur_xr_sni=$(bash -c 'source "$1"; printf "%s" "${XR_SNI:-addons.mozilla.org}"' -- "$XRAY_META_FILE" 2>/dev/null || true)
        cur_xr_fp=$(bash -c 'source "$1"; printf "%s" "${XR_FP:-chrome}"' -- "$XRAY_META_FILE" 2>/dev/null || true)
    fi

    [[ $has_hy2 -eq 0 && $has_xr -eq 0 ]] && return 0

    local pub_v4="${cur_hy_v4:-${IPV4:-}}"
    local pub_v6="${cur_hy_v6:-${IPV6:-}}"
    if [[ -z "$pub_v4" && -z "$pub_v6" ]]; then
        get_public_ips 0
        pub_v4="${IPV4:-}"
        pub_v6="${IPV6:-}"
    fi

    local -a proxy_names=()
    {
        echo "mixed-port: 7890"
        echo "allow-lan: false"
        echo "mode: rule"
        echo "log-level: info"
        echo "ipv6: true"
        echo "dns:"
        echo "  enable: true"
        echo "  enhanced-mode: fake-ip"
        echo "  nameserver:"
        echo "    - 8.8.8.8"
        echo "    - 1.1.1.1"
        echo "proxies:"

        if [[ $has_hy2 -eq 1 && -n "$cur_hy_port" && -n "$cur_hy_pwd" ]]; then
            local hop_on=0 insecure_b="false"
            [[ "$cur_hy_hop" == "1" ]] && is_valid_port "$cur_hy_port" && is_valid_port "$cur_hy_hop_end" && (( cur_hy_hop_end > cur_hy_port )) && hop_on=1
            [[ "$cur_hy_cert_mode" == "selfsigned" ]] && insecure_b="true"
            local esc_hpwd esc_hdom esc_hobfs
            esc_hpwd=$(yaml_escape "$cur_hy_pwd")
            esc_hdom=$(yaml_escape "$cur_hy_domain")
            esc_hobfs=$(yaml_escape "$cur_hy_obfs_pwd")

            if [[ "$cur_hy_cert_mode" != "selfsigned" && -n "$cur_hy_domain" ]]; then
                proxy_names+=("Hy2-Domain")
                echo "  - name: Hy2-Domain"
                echo "    type: hysteria2"
                echo "    server: \"${cur_hy_domain}\""
                echo "    port: ${cur_hy_port}"
                if [[ $hop_on -eq 1 ]]; then
                    echo "    ports: \"${cur_hy_port}-${cur_hy_hop_end}\""
                    echo "    hop-interval: 30"
                fi
                echo "    password: \"${esc_hpwd}\""
                if [[ "$cur_hy_obfs" == "1" && -n "$cur_hy_obfs_pwd" ]]; then
                    echo "    obfs: salamander"
                    echo "    obfs-password: \"${esc_hobfs}\""
                fi
                echo "    sni: \"${esc_hdom}\""
                echo "    skip-cert-verify: ${insecure_b}"
            fi

            if [[ -n "$pub_v4" ]]; then
                proxy_names+=("Hy2-IPv4")
                echo "  - name: Hy2-IPv4"
                echo "    type: hysteria2"
                echo "    server: \"${pub_v4}\""
                echo "    port: ${cur_hy_port}"
                if [[ $hop_on -eq 1 ]]; then
                    echo "    ports: \"${cur_hy_port}-${cur_hy_hop_end}\""
                    echo "    hop-interval: 30"
                fi
                echo "    password: \"${esc_hpwd}\""
                if [[ "$cur_hy_obfs" == "1" && -n "$cur_hy_obfs_pwd" ]]; then
                    echo "    obfs: salamander"
                    echo "    obfs-password: \"${esc_hobfs}\""
                fi
                echo "    sni: \"${esc_hdom}\""
                echo "    skip-cert-verify: ${insecure_b}"
                if [[ "$cur_hy_cert_mode" == "selfsigned" && -n "$cur_hy_pin" ]]; then
                    echo "    fingerprint: \"${cur_hy_pin}\""
                fi
            fi

            if [[ -n "$pub_v6" ]]; then
                proxy_names+=("Hy2-IPv6")
                echo "  - name: Hy2-IPv6"
                echo "    type: hysteria2"
                echo "    server: \"${pub_v6}\""
                echo "    port: ${cur_hy_port}"
                if [[ $hop_on -eq 1 ]]; then
                    echo "    ports: \"${cur_hy_port}-${cur_hy_hop_end}\""
                    echo "    hop-interval: 30"
                fi
                echo "    password: \"${esc_hpwd}\""
                if [[ "$cur_hy_obfs" == "1" && -n "$cur_hy_obfs_pwd" ]]; then
                    echo "    obfs: salamander"
                    echo "    obfs-password: \"${esc_hobfs}\""
                fi
                echo "    sni: \"${esc_hdom}\""
                echo "    skip-cert-verify: ${insecure_b}"
                if [[ "$cur_hy_cert_mode" == "selfsigned" && -n "$cur_hy_pin" ]]; then
                    echo "    fingerprint: \"${cur_hy_pin}\""
                fi
            fi
        fi

        if [[ $has_xr -eq 1 && -n "$cur_xr_port" && -n "$cur_xr_uuid" && -n "$cur_xr_pub" ]]; then
            local esc_xsni
            esc_xsni=$(yaml_escape "$cur_xr_sni")
            if [[ -n "$pub_v4" ]]; then
                proxy_names+=("Reality-IPv4")
                echo "  - name: Reality-IPv4"
                echo "    type: vless"
                echo "    server: \"${pub_v4}\""
                echo "    port: ${cur_xr_port}"
                echo "    uuid: \"${cur_xr_uuid}\""
                echo "    network: tcp"
                echo "    tls: true"
                echo "    udp: true"
                echo "    flow: xtls-rprx-vision"
                echo "    servername: \"${esc_xsni}\""
                echo "    client-fingerprint: ${cur_xr_fp}"
                echo "    reality-opts:"
                echo "      public-key: \"${cur_xr_pub}\""
                echo "      short-id: \"${cur_xr_sid}\""
            fi
            if [[ -n "$pub_v6" ]]; then
                proxy_names+=("Reality-IPv6")
                echo "  - name: Reality-IPv6"
                echo "    type: vless"
                echo "    server: \"${pub_v6}\""
                echo "    port: ${cur_xr_port}"
                echo "    uuid: \"${cur_xr_uuid}\""
                echo "    network: tcp"
                echo "    tls: true"
                echo "    udp: true"
                echo "    flow: xtls-rprx-vision"
                echo "    servername: \"${esc_xsni}\""
                echo "    client-fingerprint: ${cur_xr_fp}"
                echo "    reality-opts:"
                echo "      public-key: \"${cur_xr_pub}\""
                echo "      short-id: \"${cur_xr_sid}\""
            fi
        fi

        echo ""
        echo "proxy-groups:"
        echo "  - name: PROXY"
        echo "    type: select"
        echo "    proxies:"
        local pname
        for pname in "${proxy_names[@]}"; do
            echo "      - ${pname}"
        done
        echo "      - DIRECT"
        echo ""
        echo "rules:"
        echo "  - GEOIP,CN,DIRECT"
        echo "  - MATCH,PROXY"
    } > "${CLIENT_DIR}/clash-meta.yaml"
}

xray_generate_client_artifacts() {
    load_xray_meta || return 1
    get_public_ips 0
    local v4="${IPV4:-}" v6="${IPV6:-}"
    if [[ -z "$v4" && -z "$v6" && -f "$META_FILE" ]]; then
        v4=$(bash -c 'source "$1"; printf "%s" "${HY_IPV4:-}"' -- "$META_FILE" 2>/dev/null || true)
        v6=$(bash -c 'source "$1"; printf "%s" "${HY_IPV6:-}"' -- "$META_FILE" 2>/dev/null || true)
    fi

    mkdir -p "$CLIENT_DIR"
    rm -f "${CLIENT_DIR}/vless_v4.txt" "${CLIENT_DIR}/vless_v6.txt"

    local enc_sni enc_pbk
    enc_sni=$(urlencode "$XR_SNI")
    enc_pbk=$(urlencode "$XR_PUB_KEY")

    if [[ -n "$v4" ]]; then
        echo "vless://${XR_UUID}@${v4}:${XR_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${enc_sni}&fp=${XR_FP}&pbk=${enc_pbk}&sid=${XR_SID}&type=tcp#Reality-IPv4" > "${CLIENT_DIR}/vless_v4.txt"
    fi
    if [[ -n "$v6" ]]; then
        echo "vless://${XR_UUID}@[${v6}]:${XR_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${enc_sni}&fp=${XR_FP}&pbk=${enc_pbk}&sid=${XR_SID}&type=tcp#Reality-IPv6" > "${CLIENT_DIR}/vless_v6.txt"
    fi

    local primary_addr="${v4:-$v6}"
    if [[ -n "$primary_addr" ]]; then
        cat > "${CLIENT_DIR}/vless-reality-client.json" << EOF
{
  "log": {"loglevel": "warning"},
  "inbounds": [
    {"port": 1080, "listen": "127.0.0.1", "protocol": "socks", "settings": {"udp": true}, "sniffing": {"enabled": true, "destOverride": ["http", "tls"]}}
  ],
  "outbounds": [
    {
      "tag": "proxy",
      "protocol": "vless",
      "settings": {
        "address": "$(json_escape "$primary_addr")",
        "port": ${XR_PORT},
        "id": "$(json_escape "$XR_UUID")",
        "encryption": "none",
        "flow": "xtls-rprx-vision"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "serverName": "$(json_escape "$XR_SNI")",
          "fingerprint": "$(json_escape "$XR_FP")",
          "publicKey": "$(json_escape "$XR_PUB_KEY")",
          "shortId": "$(json_escape "$XR_SID")",
          "spiderX": "/"
        }
      }
    },
    {"tag": "direct", "protocol": "freedom"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "outboundTag": "direct", "ip": ["geoip:private", "geoip:cn"]},
      {"type": "field", "outboundTag": "direct", "domain": ["geosite:cn"]}
    ]
  }
}
EOF
    fi

    rebuild_clash_meta_yaml
}

xray_rebuild_configs() {
    local old_tcp_port="${1:-}"
    load_xray_meta || return 1

    # 如需跟随 Hy2 出口，先安全加载 Hy2 侧变量
    local isp_mode="off" warp_mode="off" warp_socks=""
    if [[ "${XR_FOLLOW_OUTBOUND:-1}" == "1" ]]; then
        if [[ -f "$META_FILE" ]]; then
            # shellcheck disable=SC1090
            source "$META_FILE"
            HY_ISP_MODE="${HY_ISP_MODE:-off}"
            HY_ISP_PROTO="${HY_ISP_PROTO:-socks5}"
            HY_ISP_HOST="${HY_ISP_HOST:-}"
            HY_ISP_PORT="${HY_ISP_PORT:-}"
            HY_ISP_USER="${HY_ISP_USER:-}"
            HY_ISP_PASS="${HY_ISP_PASS:-}"
            HY_WARP_MODE="${HY_WARP_MODE:-off}"
            HY_WARP_SOCKS_ADDR="${HY_WARP_SOCKS_ADDR:-127.0.0.1:40000}"
        fi
        isp_mode="${HY_ISP_MODE:-off}"
        warp_mode="${HY_WARP_MODE:-off}"
        if [[ "$isp_mode" == "global" || "$isp_mode" == "split" ]]; then
            is_isp_configured || isp_mode="off"
        fi
        if [[ "$warp_mode" == "global" || "$warp_mode" == "split" ]]; then
            warp_socks=$(detect_active_warp_socks 2>/dev/null || true)
            if [[ -z "$warp_socks" ]]; then
                yellow "提示: 未检测到运行中的 WARP SOCKS5 代理，Reality 暂不对该出口分流。" >&2
                warp_mode="off"
            fi
        fi
    fi

    local listen_addr
    listen_addr=$(xray_detect_listen_addr)

    local dns_block=""
    if [[ -n "${XR_DNS_MODE:-system}" && "${XR_DNS_MODE:-system}" != "system" ]]; then
        dns_block="  \"dns\": {\"servers\": [\"$(json_escape "$XR_DNS_MODE")\"]},"
    fi

    local -a out_items=()
    local -a rule_items=()

    # 安全规则 (私有网段必拦，BT 默认拦，广告/CN 可选)
    rule_items+=('    {"type": "field", "ip": ["geoip:private"], "outboundTag": "block"}')
    if [[ "${XR_BAN_BT:-1}" == "1" ]]; then
        rule_items+=('    {"type": "field", "protocol": ["bittorrent"], "outboundTag": "block"}')
    fi
    if [[ "${XR_BAN_AD:-0}" == "1" ]]; then
        rule_items+=('    {"type": "field", "domain": ["geosite:category-ads-all"], "outboundTag": "block"}')
    fi
    if [[ "${XR_BAN_CN:-0}" == "1" ]]; then
        rule_items+=('    {"type": "field", "ip": ["geoip:cn"], "outboundTag": "block"}')
    fi

    # 出口顺序决定 Xray 默认兜底出站 (第一个 outbound 即默认)
    if [[ "$isp_mode" == "global" ]]; then
        out_items+=("$(emit_xray_isp_outbound_json)")
        out_items+=("$(emit_xray_direct_outbound_json)")
        out_items+=('    {"tag": "block", "protocol": "blackhole"}')
    elif [[ "$warp_mode" == "global" && "$isp_mode" == "off" ]]; then
        out_items+=("$(emit_xray_warp_outbound_json "$warp_socks")")
        out_items+=("$(emit_xray_direct_outbound_json)")
        out_items+=('    {"tag": "block", "protocol": "blackhole"}')
    else
        if [[ "$warp_mode" == "global" ]]; then
            out_items+=("$(emit_xray_warp_outbound_json "$warp_socks")")
            out_items+=("$(emit_xray_direct_outbound_json)")
        else
            out_items+=("$(emit_xray_direct_outbound_json)")
            if [[ "$warp_mode" == "split" ]]; then
                out_items+=("$(emit_xray_warp_outbound_json "$warp_socks")")
            fi
        fi
        if [[ "$isp_mode" == "split" ]]; then
            out_items+=("$(emit_xray_isp_outbound_json)")
            ensure_isp_rules_file
            build_xray_rule_arrays_from_file "$ISP_RULES_FILE"
            if [[ -n "$XR_TMP_DOMAINS_JSON" ]]; then
                rule_items+=("    {\"type\": \"field\", \"domain\": [${XR_TMP_DOMAINS_JSON}], \"outboundTag\": \"isp\"}")
            fi
            if [[ -n "$XR_TMP_IPS_JSON" ]]; then
                rule_items+=("    {\"type\": \"field\", \"ip\": [${XR_TMP_IPS_JSON}], \"outboundTag\": \"isp\"}")
            fi
        fi
        if [[ "$warp_mode" == "split" ]]; then
            ensure_warp_rules_file
            build_xray_rule_arrays_from_file "$WARP_RULES_FILE"
            if [[ -n "$XR_TMP_DOMAINS_JSON" ]]; then
                rule_items+=("    {\"type\": \"field\", \"domain\": [${XR_TMP_DOMAINS_JSON}], \"outboundTag\": \"warp\"}")
            fi
            if [[ -n "$XR_TMP_IPS_JSON" ]]; then
                rule_items+=("    {\"type\": \"field\", \"ip\": [${XR_TMP_IPS_JSON}], \"outboundTag\": \"warp\"}")
            fi
        fi
        out_items+=('    {"tag": "block", "protocol": "blackhole"}')
    fi

    mkdir -p "$XRAY_CONF_DIR"
    local tmp_json="${XRAY_CONF_FILE%.json}.tmp.$$.json"
    local i
    {
        echo "{"
        echo "  \"log\": {\"loglevel\": \"warning\"},"
        [[ -n "$dns_block" ]] && echo "$dns_block"
        echo "  \"inbounds\": ["
        echo "    {"
        echo "      \"tag\": \"vless-reality\","
        echo "      \"listen\": \"${listen_addr}\","
        echo "      \"port\": ${XR_PORT},"
        echo "      \"protocol\": \"vless\","
        echo "      \"settings\": {"
        echo "        \"clients\": ["
        echo "          {\"id\": \"$(json_escape "$XR_UUID")\", \"flow\": \"xtls-rprx-vision\"}"
        echo "        ],"
        echo "        \"decryption\": \"none\""
        echo "      },"
        echo "      \"streamSettings\": {"
        echo "        \"network\": \"tcp\","
        echo "        \"security\": \"reality\","
        echo "        \"realitySettings\": {"
        echo "          \"dest\": \"$(json_escape "${XR_SNI}:443")\","
        echo "          \"serverNames\": [\"$(json_escape "$XR_SNI")\"],"
        echo "          \"privateKey\": \"$(json_escape "$XR_PRIV_KEY")\","
        echo "          \"shortIds\": [\"$(json_escape "$XR_SID")\"]"
        echo "        }"
        echo "      },"
        echo "      \"sniffing\": {\"enabled\": true, \"destOverride\": [\"http\", \"tls\", \"quic\"], \"routeOnly\": true}"
        echo "    }"
        echo "  ],"
        echo "  \"outbounds\": ["
        for (( i = 0; i < ${#out_items[@]}; i++ )); do
            if (( i + 1 < ${#out_items[@]} )); then
                echo "${out_items[$i]},"
            else
                echo "${out_items[$i]}"
            fi
        done
        echo "  ],"
        echo "  \"routing\": {"
        echo "    \"domainStrategy\": \"IPIfNonMatch\","
        echo "    \"rules\": ["
        for (( i = 0; i < ${#rule_items[@]}; i++ )); do
            if (( i + 1 < ${#rule_items[@]} )); then
                echo "${rule_items[$i]},"
            else
                echo "${rule_items[$i]}"
            fi
        done
        echo "    ]"
        echo "  }"
        echo "}"
    } > "$tmp_json"

    if [[ -x "$XRAY_BIN" ]]; then
        if ! XRAY_LOCATION_ASSET="$XRAY_CONF_DIR" "$XRAY_BIN" run -test -c "$tmp_json" >/dev/null 2>&1; then
            red "错误: 生成的 VLESS-REALITY 配置预校验未通过，已保留原配置！"
            XRAY_LOCATION_ASSET="$XRAY_CONF_DIR" "$XRAY_BIN" run -test -c "$tmp_json" 2>&1 | tail -n 20 || true
            rm -f "$tmp_json"
            return 1
        fi
    fi

    mv -f "$tmp_json" "$XRAY_CONF_FILE"
    write_xray_systemd_service
    apply_tcp_firewall_port "$XR_PORT" "$old_tcp_port"
    xray_generate_client_artifacts
    return 0
}

sync_xray_if_following_outbound() {
    [[ -x "$XRAY_BIN" && -f "$XRAY_META_FILE" ]] || return 0
    local follow_flag=""
    follow_flag=$(bash -c 'source "$1"; printf "%s" "${XR_FOLLOW_OUTBOUND:-1}"' -- "$XRAY_META_FILE" 2>/dev/null || echo "0")
    [[ "$follow_flag" == "1" ]] || return 0
    (
        if xray_rebuild_configs "" && systemctl is-active --quiet xray-reality.service 2>/dev/null; then
            xray_restart_and_verify >/dev/null 2>&1 || true
        fi
    )
}

prompt_reality_port() {
    local old_port="${1:-${XR_PORT:-}}"
    local p=""
    while true; do
        read -rp "请输入 VLESS-REALITY 监听 TCP 端口 [1-65535] (回车自动分配随机空闲端口): " p </dev/tty
        if [[ -z "$p" ]]; then
            p=$(pick_random_free_tcp_port "$old_port" 10000 55000)
            yellow "已自动分配空闲 TCP 端口: ${p}"
        fi
        if ! is_valid_port "$p"; then
            red "端口必须为 1-65535 之间的整数！"
            continue
        fi
        if [[ "$p" != "$old_port" ]] && is_tcp_port_in_use "$p"; then
            red "TCP 端口 ${p} 已被其他程序占用，请更换！"
            continue
        fi
        XR_PORT="$p"
        break
    done
}

prompt_reality_sni() {
    echo ""
    cyan "请选择 REALITY 伪装目标域名 (SNI，需支持 TLS 1.3):"
    local i
    for (( i = 0; i < ${#REALITY_SNI_PRESETS[@]}; i++ )); do
        echo -e " ${GREEN}$((i + 1)).${PLAIN} ${REALITY_SNI_PRESETS[$i]}"
    done
    echo -e " ${GREEN}0.${PLAIN} 自定义输入其他域名"

    local pick sni_val=""
    while true; do
        read -rp "请选择 [0-${#REALITY_SNI_PRESETS[@]}] (回车默认 1: ${REALITY_SNI_PRESETS[0]}): " pick </dev/tty
        [[ -z "$pick" ]] && pick=1
        if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= ${#REALITY_SNI_PRESETS[@]} )); then
            sni_val="${REALITY_SNI_PRESETS[$((pick - 1))]}"
        elif [[ "$pick" == "0" ]]; then
            read -rp "请输入自定义 SNI 域名 (如 www.cloudflare.com): " sni_val </dev/tty
            sni_val=$(sanitize_domain "$sni_val")
            if [[ -z "$sni_val" || "$sni_val" != *.* ]]; then
                red "域名格式无效，请重新输入！"
                continue
            fi
        else
            red "无效选项！"
            continue
        fi

        cyan "正在探测 ${sni_val}:443 的 TLS 1.3 支持情况..."
        if verify_reality_sni "$sni_val"; then
            XR_SNI="$sni_val"
            break
        else
            yellow "警告: 无法确认 ${sni_val}:443 支持 TLS 1.3 (可能超时或版本过低)。"
            local force_sni
            read -rp "是否仍使用 ${sni_val}？[y/N]: " force_sni </dev/tty
            if [[ "${force_sni,,}" == "y" ]]; then
                XR_SNI="$sni_val"
                break
            fi
        fi
    done
}

prompt_reality_fp() {
    echo ""
    cyan "请选择客户端 uTLS 指纹 (Fingerprint):"
    local i
    for (( i = 0; i < ${#REALITY_FP_LIST[@]}; i++ )); do
        echo -e " ${GREEN}$((i + 1)).${PLAIN} ${REALITY_FP_LIST[$i]}"
    done
    local pick
    read -rp "请选择 [1-${#REALITY_FP_LIST[@]}] (回车默认 1: chrome): " pick </dev/tty
    [[ -z "$pick" ]] && pick=1
    if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= ${#REALITY_FP_LIST[@]} )); then
        XR_FP="${REALITY_FP_LIST[$((pick - 1))]}"
    else
        XR_FP="chrome"
    fi
    green "uTLS 指纹已设置为: ${XR_FP}"
}

xray_show_conf() {
    local non_interactive="${1:-0}"
    if ! load_xray_meta; then
        red "尚未配置 VLESS-REALITY，请先执行一键安装！"
        return 1
    fi
    local xr_ver
    xr_ver=$(get_local_xray_version)
    echo ""
    echo "================================================================================"
    green " VLESS-REALITY 节点配置总览 (Xray ${xr_ver:-未知})"
    echo "================================================================================"
    echo -e " 协议 / 流控 : ${YELLOW}VLESS + TCP + REALITY + xtls-rprx-vision${PLAIN}"
    echo -e " 监听端口    : ${YELLOW}TCP ${XR_PORT}${PLAIN}"
    echo -e " 用户 UUID   : ${YELLOW}${XR_UUID}${PLAIN}"
    echo -e " 伪装 SNI    : ${CYAN}${XR_SNI}${PLAIN}"
    echo -e " 客户端指纹  : ${CYAN}${XR_FP}${PLAIN}"
    echo -e " Public Key  : ${CYAN}${XR_PUB_KEY}${PLAIN}"
    echo -e " Short ID    : ${CYAN}${XR_SID}${PLAIN}"
    echo -e " 出口分流    : $([[ "${XR_FOLLOW_OUTBOUND:-1}" == "1" ]] && echo -e "${GREEN}跟随 Hy2 静态 ISP / WARP 规则${PLAIN}" || echo -e "${YELLOW}独立纯直连${PLAIN}")"
    echo -e " 安全规则    : 屏蔽BT=$([[ "${XR_BAN_BT:-1}" == "1" ]] && echo "开" || echo "关") | 屏蔽广告=$([[ "${XR_BAN_AD:-0}" == "1" ]] && echo "开" || echo "关") | 屏蔽CN=$([[ "${XR_BAN_CN:-0}" == "1" ]] && echo "开" || echo "关")"
    echo "--------------------------------------------------------------------------------"
    echo -e " 客户端配置路径:"
    echo -e "  - Xray 客户端 JSON : ${CYAN}${CLIENT_DIR}/vless-reality-client.json${PLAIN}"
    echo -e "  - Clash/Mihomo(合并): ${CYAN}${CLIENT_DIR}/clash-meta.yaml${PLAIN}"
    echo "--------------------------------------------------------------------------------"
    if [[ -f "${CLIENT_DIR}/vless_v4.txt" ]]; then
        green "【VLESS-REALITY IPv4 链接】:"
        cat "${CLIENT_DIR}/vless_v4.txt"
        echo ""
    fi
    if [[ -f "${CLIENT_DIR}/vless_v6.txt" ]]; then
        green "【VLESS-REALITY IPv6 链接】:"
        cat "${CLIENT_DIR}/vless_v6.txt"
        echo ""
    fi

    if [[ "$non_interactive" != "1" ]]; then
        local qr_file=""
        [[ -f "${CLIENT_DIR}/vless_v4.txt" ]] && qr_file="${CLIENT_DIR}/vless_v4.txt"
        [[ -z "$qr_file" && -f "${CLIENT_DIR}/vless_v6.txt" ]] && qr_file="${CLIENT_DIR}/vless_v6.txt"
        [[ -n "$qr_file" ]] && print_plain_qr_if_requested "$qr_file"
    fi
    echo "================================================================================"
}

xray_install_or_redeploy() {
    ensure_base_deps
    persist_self_script || true

    local old_port="" reuse_old=0
    if [[ -x "$XRAY_BIN" ]] && load_xray_meta 2>/dev/null && [[ -n "${XR_PORT:-}" ]]; then
        old_port="$XR_PORT"
        yellow "检测到已部署 VLESS-REALITY (TCP ${XR_PORT} / SNI: ${XR_SNI})！"
        xray_show_conf 1
        local re_opt
        read -rp "是否继续重新部署？[y/N] (回车默认取消): " re_opt </dev/tty
        [[ "${re_opt,,}" != "y" ]] && { green "已保留现有 Reality 配置。"; return 0; }
        local ru_opt
        read -rp "是否沿用原端口 (TCP ${old_port}) 和 UUID？[Y/n]: " ru_opt </dev/tty
        [[ "${ru_opt,,}" != "n" ]] && reuse_old=1
    fi

    green "正在探测本机公网 IP..."
    get_public_ips 1
    if [[ -z "$IPV4" && -z "$IPV6" ]]; then
        red "错误: 无法获取本机公网 IPv4/IPv6！"
        return 1
    fi

    optimize_network_kernel
    install_or_upgrade_xray_core 0 || return 1

    if [[ $reuse_old -eq 0 ]]; then
        XR_PORT=""
        XR_UUID=$(generate_xray_uuid)
        XR_BAN_BT="${XR_BAN_BT:-1}"
        XR_BAN_AD="${XR_BAN_AD:-0}"
        XR_BAN_CN="${XR_BAN_CN:-0}"
        XR_IP_STRATEGY="${XR_IP_STRATEGY:-AsIs}"
        XR_DNS_MODE="${XR_DNS_MODE:-system}"
        XR_FOLLOW_OUTBOUND="${XR_FOLLOW_OUTBOUND:-1}"
        prompt_reality_port "$old_port"
    fi

    local kp
    kp=$(generate_xray_reality_keypair) || {
        red "生成 x25519 密钥对失败！请检查 xray x25519 输出。"
        return 1
    }
    XR_PRIV_KEY="${kp%%|*}"
    XR_PUB_KEY="${kp##*|}"
    XR_SID=$(generate_xray_short_id)
    [[ -z "$XR_UUID" ]] && XR_UUID=$(generate_xray_uuid)
    XR_FP="${XR_FP:-chrome}"

    prompt_reality_sni

    save_xray_meta
    xray_rebuild_configs "$old_port" || return 1
    xray_restart_and_verify && xray_show_conf 0
}

xray_modify_params_menu() {
    if ! load_xray_meta; then
        red "尚未安装 VLESS-REALITY！"
        return 1
    fi
    while true; do
        echo ""
        cyan "--- 快捷修改 VLESS-REALITY 参数 ---"
        echo -e " ${GREEN}1.${PLAIN} 修改监听端口        (当前: ${YELLOW}TCP ${XR_PORT}${PLAIN})"
        echo -e " ${GREEN}2.${PLAIN} 更换 UUID           (当前: ${YELLOW}${XR_UUID}${PLAIN})"
        echo -e " ${GREEN}3.${PLAIN} 修改 SNI 伪装域名   (当前: ${CYAN}${XR_SNI}${PLAIN})"
        echo -e " ${GREEN}4.${PLAIN} 重置 x25519 密钥与 Short ID"
        echo -e " ${GREEN}5.${PLAIN} 切换客户端 uTLS 指纹 (当前: ${CYAN}${XR_FP}${PLAIN})"
        echo -e " ${GREEN}0.${PLAIN} 返回上一级"
        local opt changed=0 old_p="$XR_PORT"
        read -rp "请选择 [0-5]: " opt </dev/tty
        case "$opt" in
            1) prompt_reality_port "$old_p"; changed=1 ;;
            2)
                local nu
                read -rp "请输入新 UUID (回车自动生成): " nu </dev/tty
                [[ -z "$nu" ]] && nu=$(generate_xray_uuid)
                XR_UUID="$nu"; changed=1
                ;;
            3) prompt_reality_sni; changed=1 ;;
            4)
                local kp
                if kp=$(generate_xray_reality_keypair); then
                    XR_PRIV_KEY="${kp%%|*}"
                    XR_PUB_KEY="${kp##*|}"
                    XR_SID=$(generate_xray_short_id)
                    green "已生成全新 x25519 密钥对与 Short ID (${XR_SID})！"
                    changed=1
                else
                    red "密钥生成失败！"
                fi
                ;;
            5) prompt_reality_fp; changed=1 ;;
            0) break ;;
            *) red "无效选项！" ;;
        esac

        if [[ $changed -eq 1 ]]; then
            save_xray_meta
            if xray_rebuild_configs "$old_p"; then
                xray_restart_and_verify
                green "Reality 参数与客户端链接已同步更新！"
            fi
        fi
    done
}

xray_routing_advanced_menu() {
    if ! load_xray_meta; then
        red "尚未安装 VLESS-REALITY！"
        return 1
    fi
    while true; do
        local dns_label="系统默认"
        [[ "${XR_DNS_MODE:-system}" != "system" ]] && dns_label="$XR_DNS_MODE"
        echo ""
        cyan "--- VLESS-REALITY 安全路由与高级设置 ---"
        echo -e " ${GREEN}1.${PLAIN} 出口分流联动  : $([[ "${XR_FOLLOW_OUTBOUND:-1}" == "1" ]] && echo -e "${GREEN}跟随 Hy2 静态 ISP / WARP 规则${PLAIN}" || echo -e "${YELLOW}独立纯直连${PLAIN}")"
        echo -e " ${GREEN}2.${PLAIN} 屏蔽 BT 下载  : $([[ "${XR_BAN_BT:-1}" == "1" ]] && echo -e "${GREEN}已开启 (推荐防封号)${PLAIN}" || echo -e "${YELLOW}已关闭${PLAIN}")"
        echo -e " ${GREEN}3.${PLAIN} 屏蔽常见广告  : $([[ "${XR_BAN_AD:-0}" == "1" ]] && echo -e "${GREEN}已开启${PLAIN}" || echo -e "${YELLOW}已关闭${PLAIN}")"
        echo -e " ${GREEN}4.${PLAIN} 屏蔽中国 IP   : $([[ "${XR_BAN_CN:-0}" == "1" ]] && echo -e "${GREEN}已开启${PLAIN}" || echo -e "${YELLOW}已关闭${PLAIN}")"
        echo -e " ${GREEN}5.${PLAIN} 出站 IP 优先级: ${CYAN}${XR_IP_STRATEGY:-AsIs}${PLAIN}"
        echo -e " ${GREEN}6.${PLAIN} 内置 DNS 设置 : ${CYAN}${dns_label}${PLAIN}"
        echo -e " ${GREEN}0.${PLAIN} 返回上一级"
        local opt changed=0
        read -rp "请选择 [0-6]: " opt </dev/tty
        case "$opt" in
            1) [[ "${XR_FOLLOW_OUTBOUND:-1}" == "1" ]] && XR_FOLLOW_OUTBOUND="0" || XR_FOLLOW_OUTBOUND="1"; changed=1 ;;
            2) [[ "${XR_BAN_BT:-1}" == "1" ]] && XR_BAN_BT="0" || XR_BAN_BT="1"; changed=1 ;;
            3) [[ "${XR_BAN_AD:-0}" == "1" ]] && XR_BAN_AD="0" || XR_BAN_AD="1"; changed=1 ;;
            4) [[ "${XR_BAN_CN:-0}" == "1" ]] && XR_BAN_CN="0" || XR_BAN_CN="1"; changed=1 ;;
            5)
                echo -e " ${GREEN}1.${PLAIN} AsIs (系统默认自动)  ${GREEN}2.${PLAIN} UseIPv4v6 (优先 IPv4)  ${GREEN}3.${PLAIN} UseIPv6v4 (优先 IPv6)"
                local ip_opt
                read -rp "请选择 [1-3]: " ip_opt </dev/tty
                case "$ip_opt" in
                    2) XR_IP_STRATEGY="UseIPv4v6"; changed=1 ;;
                    3) XR_IP_STRATEGY="UseIPv6v4"; changed=1 ;;
                    1) XR_IP_STRATEGY="AsIs"; changed=1 ;;
                esac
                ;;
            6)
                echo -e " ${GREEN}1.${PLAIN} 系统默认"
                echo -e " ${GREEN}2.${PLAIN} 1.1.1.1"
                echo -e " ${GREEN}3.${PLAIN} 8.8.8.8"
                echo -e " ${GREEN}4.${PLAIN} https+local://cloudflare-dns.com/dns-query"
                echo -e " ${GREEN}5.${PLAIN} https+local://dns.google/dns-query"
                echo -e " ${GREEN}6.${PLAIN} 自定义"
                local d_opt
                read -rp "请选择 [1-6]: " d_opt </dev/tty
                case "$d_opt" in
                    1) XR_DNS_MODE="system"; changed=1 ;;
                    2) XR_DNS_MODE="1.1.1.1"; changed=1 ;;
                    3) XR_DNS_MODE="8.8.8.8"; changed=1 ;;
                    4) XR_DNS_MODE="https+local://cloudflare-dns.com/dns-query"; changed=1 ;;
                    5) XR_DNS_MODE="https+local://dns.google/dns-query"; changed=1 ;;
                    6)
                        local custom_dns
                        read -rp "请输入 DNS 地址: " custom_dns </dev/tty
                        [[ -n "$custom_dns" ]] && { XR_DNS_MODE="$custom_dns"; changed=1; }
                        ;;
                esac
                ;;
            0) break ;;
            *) red "无效选项！" ;;
        esac

        if [[ $changed -eq 1 ]]; then
            save_xray_meta
            if xray_rebuild_configs ""; then
                xray_restart_and_verify
                green "安全路由/高级设置已应用！"
            fi
        fi
    done
}

xray_service_control_menu() {
    if [[ ! -x "$XRAY_BIN" ]]; then
        red "尚未安装 VLESS-REALITY！"
        return 1
    fi
    while true; do
        echo ""
        cyan "--- VLESS-REALITY 服务控制 [当前状态: $(get_xray_service_status_text)] ---"
        echo -e " ${GREEN}1.${PLAIN} 启动服务"
        echo -e " ${GREEN}2.${PLAIN} 停止服务"
        echo -e " ${GREEN}3.${PLAIN} 重启服务并校验监听"
        echo -e " ${GREEN}4.${PLAIN} 执行配置预校验 (xray run -test)"
        echo -e " ${GREEN}5.${PLAIN} 查看最近 30 条运行日志"
        echo -e " ${GREEN}0.${PLAIN} 返回上一级"
        local opt
        read -rp "请选择 [0-5]: " opt </dev/tty
        case "$opt" in
            1) systemctl start xray-reality.service && green "已启动。" || red "启动失败！" ;;
            2) systemctl stop xray-reality.service && yellow "已停止。" ;;
            3) xray_restart_and_verify ;;
            4)
                if XRAY_LOCATION_ASSET="$XRAY_CONF_DIR" "$XRAY_BIN" run -test -c "$XRAY_CONF_FILE"; then
                    green "配置预校验通过！"
                else
                    red "配置预校验未通过！"
                fi
                ;;
            5) journalctl -u xray-reality.service -n 30 --no-pager ;;
            0) break ;;
            *) red "无效选项！" ;;
        esac
    done
}

xray_uninstall() {
    local silent_mode="${1:-0}"
    if [[ "$silent_mode" != "1" ]]; then
        local confirm
        read -rp "确认卸载 VLESS-REALITY (不影响 Hysteria 2)？[y/N]: " confirm </dev/tty
        [[ "${confirm,,}" != "y" ]] && { yellow "已取消。"; return 0; }
    fi

    local old_xr_port=""
    if [[ -f "$XRAY_META_FILE" ]]; then
        old_xr_port=$(awk -F= '/^XR_PORT=/{gsub(/['\''"]/, "", $2); print $2; exit}' "$XRAY_META_FILE" 2>/dev/null || true)
    fi

    systemctl stop xray-reality.service >/dev/null 2>&1 || true
    systemctl disable xray-reality.service >/dev/null 2>&1 || true
    rm -f "$XRAY_SERVICE_FILE" "$XRAY_BIN"
    rm -rf "$XRAY_CONF_DIR"
    rm -f "${CLIENT_DIR}/vless_v4.txt" "${CLIENT_DIR}/vless_v6.txt" "${CLIENT_DIR}/vless-reality-client.json"
    if id -u "$XRAY_SERVICE_USER" >/dev/null 2>&1; then
        userdel "$XRAY_SERVICE_USER" >/dev/null 2>&1 || true
    fi
    systemctl daemon-reload
    [[ -n "$old_xr_port" ]] && close_tcp_firewall_port "$old_xr_port"
    save_firewall >/dev/null 2>&1 || true

    if [[ "$silent_mode" != "1" ]]; then
        rebuild_clash_meta_yaml
        green "VLESS-REALITY 已卸载清理完成 (Hysteria 2 不受影响)。"
    fi
}

action_xray_menu() {
    load_xray_meta 2>/dev/null || true
    while true; do
        echo ""
        cyan "============================================================="
        cyan "     VLESS-REALITY 管理中心 (官方 XTLS/Xray-core 内核)"
        cyan "============================================================="
        echo -e " 服务状态  : $(get_xray_summary_text)"
        if [[ -x "$XRAY_BIN" && -f "$XRAY_META_FILE" ]]; then
            echo -e " 伪装 SNI  : ${CYAN}${XR_SNI:-addons.mozilla.org}${PLAIN}  |  指纹: ${CYAN}${XR_FP:-chrome}${PLAIN}"
            echo -e " 出口联动  : $([[ "${XR_FOLLOW_OUTBOUND:-1}" == "1" ]] && echo -e "${GREEN}跟随 Hy2 静态 ISP / WARP 规则${PLAIN}" || echo -e "${YELLOW}独立纯直连${PLAIN}")"
            echo -e " 安全规则  : 屏蔽BT=$([[ "${XR_BAN_BT:-1}" == "1" ]] && echo "开" || echo "关") | 屏蔽广告=$([[ "${XR_BAN_AD:-0}" == "1" ]] && echo "开" || echo "关") | 屏蔽CN=$([[ "${XR_BAN_CN:-0}" == "1" ]] && echo "开" || echo "关") | IP=${XR_IP_STRATEGY:-AsIs}"
        fi
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 一键安装 / 重新部署 VLESS-REALITY (免域名，自动生成密钥)"
        echo -e " ${GREEN}2.${PLAIN} 查看 Reality 节点配置、分享链接与二维码"
        echo -e " ${GREEN}3.${PLAIN} 快捷修改参数 (端口 / UUID / SNI / 密钥 / uTLS 指纹)"
        echo -e " ${GREEN}4.${PLAIN} 安全路由与高级设置 (出口联动 / 屏蔽BT / 广告 / CN / IP / DNS)"
        echo -e " ${GREEN}5.${PLAIN} 服务控制与日志 (启停 / 重启 / -test 预检 / 日志)"
        echo -e " ${GREEN}6.${PLAIN} 立即检查并更新 Xray 官方内核 (SHA-256 校验 + 自动回滚)"
        echo -e " ${GREEN}7.${PLAIN} 更新 Xray GeoIP / GeoSite 规则数据库"
        echo -e " ${RED}8.${PLAIN} 卸载 VLESS-REALITY (不影响 Hysteria 2)"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        echo "============================================================="
        local x_opt
        read -rp "请选择 [0-8]: " x_opt </dev/tty
        case "$x_opt" in
            1) xray_install_or_redeploy; pause ;;
            2) xray_show_conf 0; pause ;;
            3) xray_modify_params_menu ;;
            4) xray_routing_advanced_menu ;;
            5) xray_service_control_menu ;;
            6) xray_core_check_and_upgrade 0; pause ;;
            7) xray_update_geo_dat; pause ;;
            8) xray_uninstall 0; pause ;;
            0) break ;;
            *) red "无效选项，请输入 0-8！" ;;
        esac
    done
}

# -------------------- 卸载管理 --------------------

hy2_only_uninstall() {
    local old_port="" old_hop_end=""
    if load_meta 2>/dev/null; then
        old_port="${HY_PORT:-}"
        [[ "${HY_HOP_ENABLE:-0}" == "1" ]] && old_hop_end="${HY_HOP_END:-}"
    fi

    systemctl stop hysteria-server.service >/dev/null 2>&1 || true
    systemctl disable hysteria-server.service >/dev/null 2>&1 || true
    warp_uninstall_local 1
    rm -f /root/warp_menu.sh /usr/local/bin/warp

    rm -f "$SERVICE_FILE" \
          /lib/systemd/system/hysteria-server.service \
          /lib/systemd/system/hysteria-server@.service \
          /etc/systemd/system/hysteria-server@.service
    rm -rf "$BIN_PATH" "$CONF_DIR"
    rm -f "${CLIENT_DIR}/hy-client.yaml" "${CLIENT_DIR}"/url_*.txt
    if id -u "$SERVICE_USER" >/dev/null 2>&1; then
        userdel "$SERVICE_USER" >/dev/null 2>&1 || true
    fi
    systemctl daemon-reload

    close_firewall_spec "$old_port" "$old_hop_end"
    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        if "$tool" -L HY2_INPUT >/dev/null 2>&1; then
            if [[ -x "$XRAY_BIN" && -f "$XRAY_META_FILE" ]]; then
                local keep_xr_tcp
                keep_xr_tcp=$(awk -F= '/^XR_PORT=/{gsub(/['\''"]/, "", $2); print $2; exit}' "$XRAY_META_FILE" 2>/dev/null || true)
                "$tool" -F HY2_INPUT 2>/dev/null || true
                is_valid_port "$keep_xr_tcp" && "$tool" -A HY2_INPUT -p tcp --dport "$keep_xr_tcp" -j ACCEPT 2>/dev/null || true
            else
                "$tool" -D INPUT -j HY2_INPUT 2>/dev/null || true
                "$tool" -F HY2_INPUT 2>/dev/null || true
                "$tool" -X HY2_INPUT 2>/dev/null || true
            fi
        fi
    done
    save_firewall >/dev/null 2>&1 || true

    if [[ -x "$XRAY_BIN" ]] && load_xray_meta 2>/dev/null && [[ "${XR_FOLLOW_OUTBOUND:-1}" == "1" ]]; then
        XR_FOLLOW_OUTBOUND="0"
        save_xray_meta
        xray_rebuild_configs "" && xray_restart_and_verify >/dev/null 2>&1 || true
        yellow "提示: 检测到 VLESS-REALITY 仍在运行，已自动切换为独立纯直连。"
    fi
    rebuild_clash_meta_yaml
    green "Hysteria 2 已卸载完成！"
}

action_uninstall() {
    echo ""
    cyan "============================================================="
    cyan "                    卸载管理菜单"
    cyan "============================================================="
    echo -e " ${GREEN}1.${PLAIN} 仅卸载 Hysteria 2 (保留 VLESS-REALITY 与管理脚本)"
    echo -e " ${GREEN}2.${PLAIN} 仅卸载 VLESS-REALITY (保留 Hysteria 2 与管理脚本)"
    echo -e " ${RED}3.${PLAIN} 全部彻底卸载 (删除 Hy2 / Reality / WARP / 定时任务 / 本脚本)"
    echo -e " ${GREEN}0.${PLAIN} 取消返回"
    echo "============================================================="
    local u_opt
    read -rp "请选择 [0-3]: " u_opt </dev/tty
    case "$u_opt" in
        1)
            local c1
            read -rp "确认仅卸载 Hysteria 2 吗？[y/N]: " c1 </dev/tty
            [[ "${c1,,}" == "y" ]] && hy2_only_uninstall || yellow "已取消。"
            ;;
        2)
            xray_uninstall 0
            ;;
        3)
            red "警告: 即将彻底删除 Hysteria 2、VLESS-REALITY、WARP、定时任务、防火墙规则及本管理脚本！"
            local confirm
            read -rp "确认全部彻底卸载吗？请输入 yes (或 y) 确认: " confirm </dev/tty
            confirm="${confirm// /}"
            if [[ "${confirm,,}" != "yes" && "${confirm,,}" != "y" ]]; then
                yellow "已取消卸载。"
                return 0
            fi
            local old_port="" old_hop_end=""
            if load_meta 2>/dev/null; then
                old_port="${HY_PORT:-}"
                [[ "${HY_HOP_ENABLE:-0}" == "1" ]] && old_hop_end="${HY_HOP_END:-}"
            fi
            disable_auto_update_timer
            disable_script_auto_update_timer
            xray_uninstall 1
            hy2_only_uninstall
            rm -f "$SYSCTL_FILE"
            rm -rf "$CLIENT_DIR" /usr/local/bin/hy2 /usr/bin/hy2 "$SELF_PATH"
            clean_all_firewall_rules "$old_port" "$old_hop_end"
            green "Hysteria 2、VLESS-REALITY 及所有关联组件已彻底清理干净！"
            exit 0
            ;;
        *)
            yellow "已取消。"
            ;;
    esac
}

# -------------------- 主菜单 --------------------

show_menu() {
    local running_real=""
    running_real=$(readlink -f "$0" 2>/dev/null || true)
    if [[ ! -f "$SELF_PATH" || "$running_real" != "$SELF_PATH" ]]; then
        persist_self_script >/dev/null 2>&1 || true
    fi

    while true; do
        clear
        local local_ver port_info="未配置"
        local_ver=$(get_local_core_version)
        [[ -z "$local_ver" ]] && local_ver="未安装"

        if load_meta 2>/dev/null && [[ -n "${HY_PORT:-}" ]]; then
            if [[ "${HY_HOP_ENABLE:-0}" == "1" && -n "${HY_HOP_END:-}" ]]; then
                port_info="UDP ${HY_PORT}-${HY_HOP_END} [原生跳跃]"
            else
                port_info="UDP ${HY_PORT}"
            fi
            [[ "${HY_OBFS_ENABLE:-0}" == "1" ]] && port_info="${port_info} [Salamander]"
        fi

        echo "============================================================="
        echo -e "       ${GREEN}Hysteria 2 & VLESS-REALITY 管理脚本 v${SCRIPT_VERSION}${PLAIN}"
        echo -e "       ${CYAN}安装源: ${SCRIPT_CUSTOM_URL}  (备用: ${SCRIPT_REPO})${PLAIN}"
        echo "============================================================="
        echo -e " Hy2 状态 : $(get_service_status_text)   /   内核版本 : ${YELLOW}${local_ver}${PLAIN}"
        echo -e " 监听端口 : ${CYAN}${port_info}${PLAIN}"
        echo -e " Reality  : $(get_xray_summary_text)"
        echo -e " 内核同步 : $(get_auto_update_status_text) (Hy2+Xray双核)"
        echo -e " 脚本同步 : $(get_script_auto_update_status_text)"
        echo -e " WARP 出口: $(get_hy_warp_mode_text) ($(get_warp_status_text))"
        echo -e " 静态 ISP : $(get_isp_mode_text)"
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 安装 / 重新部署 Hysteria 2"
        echo -e " ${GREEN}2.${PLAIN} 端口与原生跳跃管理 (单端口 / 范围互切，同步防火墙与链接)"
        echo -e " ${GREEN}3.${PLAIN} 修改其他配置 (密码 / 证书 / CF DNS-01 / 伪装 / 混淆)"
        echo -e " ${GREEN}4.${PLAIN} 查看客户端配置与分享链接"
        echo -e " ${GREEN}5.${PLAIN} 服务控制与一键体检 (启停 / 日志 / 体检)"
        echo " -----------------------------------------------------------"
        echo -e " ${GREEN}6.${PLAIN} 立即检查并同步官方最新内核 (Hy2 + Xray 双核)"
        echo -e " ${GREEN}7.${PLAIN} 自动与官方保持同步更新设置 (每日 / 每周 / 日志 / 开关)"
        echo -e " ${GREEN}8.${PLAIN} 立即检查并升级本管理脚本 (ouy.cc.cd / GitHub 双源校验)"
        echo -e " ${GREEN}9.${PLAIN} 自动升级本管理脚本设置 (每日 / 每周 / 日志 / 开关)"
        echo -e " ${GREEN}10.${PLAIN} 出口分流与落地管理 (静态 ISP 落地 / WARP 管理 / 智能分流)"
        echo -e " ${GREEN}11.${PLAIN} VLESS-REALITY 管理 (Xray 官方内核 / 一键部署 / 修改 / 同步)"
        echo -e " ${RED}12.${PLAIN} 卸载管理 (单独卸载 Hy2 / 单独卸载 Reality / 全部卸载)"
        echo -e " ${GREEN}0.${PLAIN} 退出脚本"
        echo "============================================================="
        read -rp "请输入选项 [0-12]: " choice </dev/tty

        case "$choice" in
            1) action_install; pause ;;
            2) action_quick_change_port; pause ;;
            3) action_modify_conf ;;
            4) action_show_conf 0; pause ;;
            5) action_service_control ;;
            6) core_check_and_upgrade 0; pause ;;
            7) action_auto_sync_menu ;;
            8) action_self_update 0 0; pause ;;
            9) action_script_auto_sync_menu ;;
            10) action_outbound_menu ;;
            11) action_xray_menu ;;
            12) action_uninstall; pause ;;
            0) exit 0 ;;
            *) red "无效选项，请输入 0-12 之间的数字！"; sleep 1 ;;
        esac
    done
}

# -------------------- 入口调度 --------------------

detect_system

case "${1:-}" in
    --auto)
        action_auto_install
        exit 0
        ;;
    --auto-update-core)
        core_check_and_upgrade 1
        exit $?
        ;;
    --auto-update-script)
        action_self_update 1 0
        exit $?
        ;;
    --warp)
        action_warp_menu
        exit 0
        ;;
    --isp)
        action_isp_menu
        exit 0
        ;;
    --outbound)
        action_outbound_menu
        exit 0
        ;;
    --reality|--xray)
        action_xray_menu
        exit 0
        ;;
    --update|--upgrade|--self-update|update|upgrade)
        force_opt=0
        [[ "${2:-}" == "-f" || "${2:-}" == "--force" ]] && force_opt=1
        action_self_update 1 "$force_opt"
        exit $?
        ;;
    --check|--health)
        action_health_check
        exit 0
        ;;
    --version|-v)
        ver_now=$(get_local_core_version)
        xr_ver_now=$(get_local_xray_version)
        echo "hy2-manager v${SCRIPT_VERSION} (hy2-core: ${ver_now:-none}, xray-core: ${xr_ver_now:-none})"
        exit 0
        ;;
esac

show_menu
