#!/bin/bash

# ==========================================================
# Hysteria 2 极速轻量稳定版部署与管理脚本
# (全系 Debian / Ubuntu / CentOS 7-9 / Rocky / Alma 兼容)
# 官方核心: https://github.com/HyNetworks/hysteria
# 脚本源码: https://github.com/stepanouyang/hy2
# 自定义源: https://ouy.cc.cd
# ==========================================================

export LANG=en_US.UTF-8
export DEBIAN_FRONTEND=noninteractive

SCRIPT_VERSION="3.2.2"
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
SYSCTL_FILE="/etc/sysctl.d/99-hysteria.conf"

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

fix_selinux_contexts() {
    command -v getenforce >/dev/null 2>&1 || return 0
    local mode=""
    mode=$(getenforce 2>/dev/null || true)
    [[ "${mode,,}" == "disabled" \vert{}\vert{} -z "$mode" ]] && return 0

    if command -v restorecon >/dev/null 2>&1; then
        restorecon -RF "$BIN_PATH" "$CONF_DIR" "$SERVICE_FILE" \
            "$AUTO_UPDATE_SERVICE" "$AUTO_UPDATE_TIMER" >/dev/null 2>&1 || true
    elif command -v chcon >/dev/null 2>&1; then
        [[ -f "$BIN_PATH" ]] && chcon -t bin_t "$BIN_PATH" >/dev/null 2>&1 || true
        [[ -f "$SERVICE_FILE" ]] && chcon -t systemd_unit_file_t "$SERVICE_FILE" >/dev/null 2>&1 || true
        [[ -f "$AUTO_UPDATE_SERVICE" ]] && chcon -t systemd_unit_file_t "$AUTO_UPDATE_SERVICE" >/dev/null 2>&1 || true
        [[ -f "$AUTO_UPDATE_TIMER" ]] && chcon -t systemd_unit_file_t "$AUTO_UPDATE_TIMER" >/dev/null 2>&1 || true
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

        if [[ $need_fetch -eq 1 ]] && command -v curl >/dev/null 2>&1; then local tmp_self="/tmp/hy2.self.$$"
            local ts
            ts=$(date +%s)
            if curl -fsSL --connect-timeout 6 -m 15 "${SCRIPT_CUSTOM_URL}?t=${ts}" -o "$tmp_self" 2>/dev/null \
                || curl -fsSL --connect-timeout 6 -m 15 "${SCRIPT_RAW_URL}?t=${ts}" -o "$tmp_self" 2>/dev/null; then
                sed -i 's/\r$//' "$tmp_self" 2>/dev/null || true
                if head -n 1 "$tmp_self" \vert{} grep -q '^#!/bin/bash' && bash -n "$tmp_self" 2>/dev/null; then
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

    local f4="/tmp/hy2_ip4.$$" local f6="/tmp/hy2_ip6.$$"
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
        ips="${d4}${d6}"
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
    [[ -f "$META_FILE" ]] && chmod 600 "$META_FILE" 2>/dev/null || true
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
