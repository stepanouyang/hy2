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
        firewall-cmd --reload >/dev/null 2>&1 || true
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

    # 2.2 完整 Clash Meta / Mihomo 配置
    local proxy_names=()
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

        if [[ "$HY_CERT_MODE" != "selfsigned" ]]; then
            proxy_names+=("Hy2-Domain")
            echo "  - name: Hy2-Domain"
            echo "    type: hysteria2"
            echo "    server: \"${HY_DOMAIN}\""
            echo "    port: ${HY_PORT}"
            if [[ $hop_active -eq 1 ]]; then
                echo "    ports: \"${HY_PORT}-${HY_HOP_END}\""
                echo "    hop-interval: 30"
            fi
            echo "    password: \"${esc_pwd}\""
            if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
                echo "    obfs: salamander"
                echo "    obfs-password: \"${esc_obfs}\""
            fi
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@${HY_DOMAIN}:${HY_PORT}/?sni=${enc_domain}${mport_query}${insecure_query}${pin_query}${obfs_query}#Hy2-Domain" > "${CLIENT_DIR}/url_domain.txt"
        fi

        if [[ -n "$IPV4" ]]; then
            proxy_names+=("Hy2-IPv4")
            echo "  - name: Hy2-IPv4"
            echo "    type: hysteria2"
            echo "    server: \"${IPV4}\""
            echo "    port: ${HY_PORT}"
            if [[ $hop_active -eq 1 ]]; then
                echo "    ports: \"${HY_PORT}-${HY_HOP_END}\""
                echo "    hop-interval: 30"
            fi
            echo "    password: \"${esc_pwd}\""
            if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
                echo "    obfs: salamander"
                echo "    obfs-password: \"${esc_obfs}\""
            fi
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            if [[ "$HY_CERT_MODE" == "selfsigned" && -n "${HY_PIN_SHA256:-}" ]]; then
                echo "    fingerprint: \"${HY_PIN_SHA256}\""
            fi
            echo "hysteria2://${enc_pwd}@${IPV4}:${HY_PORT}/?sni=${enc_domain}${mport_query}${insecure_query}${pin_query}${obfs_query}#Hy2-IPv4" > "${CLIENT_DIR}/url_v4.txt"
        fi

        if [[ -n "$IPV6" ]]; then
            proxy_names+=("Hy2-IPv6")
            echo "  - name: Hy2-IPv6"
            echo "    type: hysteria2"
            echo "    server: \"${IPV6}\""
            echo "    port: ${HY_PORT}"
            if [[ $hop_active -eq 1 ]]; then
                echo "    ports: \"${HY_PORT}-${HY_HOP_END}\""
                echo "    hop-interval: 30"
            fi
            echo "    password: \"${esc_pwd}\""
            if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
                echo "    obfs: salamander"
                echo "    obfs-password: \"${esc_obfs}\""
            fi
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            if [[ "$HY_CERT_MODE" == "selfsigned" && -n "${HY_PIN_SHA256:-}" ]]; then
                echo "    fingerprint: \"${HY_PIN_SHA256}\""
            fi
            echo "hysteria2://${enc_pwd}@[${IPV6}]:${HY_PORT}/?sni=${enc_domain}${mport_query}${insecure_query}${pin_query}${obfs_query}#Hy2-IPv6" > "${CLIENT_DIR}/url_v6.txt"
        fi

        echo ""
        echo "proxy-groups:"
        echo "  - name: PROXY"
        echo "    type: select"
        echo "    proxies:"
        local name
        for name in "${proxy_names[@]}"; do
            echo "      - ${name}"
        done
        echo "      - DIRECT"
        echo ""
        echo "rules:"
        echo "  - GEOIP,CN,DIRECT"
        echo "  - MATCH,PROXY"
    } > "${CLIENT_DIR}/clash-meta.yaml"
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

    if [[ -n "${HY_PORT:-}" ]] && is_udp_port_listening "$HY_PORT"; then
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
    if
