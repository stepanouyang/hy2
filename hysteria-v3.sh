#!/bin/bash

# ==========================================================
# Hysteria 2 极速轻量单端口稳定版部署与管理脚本
# 官方核心: https://github.com/HyNetworks/hysteria
# 脚本源码: https://github.com/stepanouyang/hy2
# 自定义源: https://ouy.cc.cd
# ==========================================================

export LANG=en_US.UTF-8
export DEBIAN_FRONTEND=noninteractive

SCRIPT_VERSION="3.0.0"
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

PKG_UPDATED=0
pkg_update() {
    [[ $PKG_UPDATED -eq 1 ]] && return 0
    case "$PKG_MGR" in
        apt) apt-get update -qq ;;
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

    if [[ -f "$0" && "$current_real" != "$SELF_PATH" ]]; then
        cp -f "$0" "$SELF_PATH" 2>/dev/null || true
    elif [[ ! -f "$SELF_PATH" ]]; then
        local tmp_self="/tmp/hy2.self.$$"
        local ts
        ts=$(date +%s)
        if curl -fsSL --connect-timeout 6 -m 15 "${SCRIPT_CUSTOM_URL}?t=${ts}" -o "$tmp_self" 2>/dev/null \
            || curl -fsSL --connect-timeout 6 -m 15 "${SCRIPT_RAW_URL}?t=${ts}" -o "$tmp_self" 2>/dev/null; then
            if head -n 1 "$tmp_self" | grep -q '^#!/bin/bash' && bash -n "$tmp_self" 2>/dev/null; then
                mv -f "$tmp_self" "$SELF_PATH"
            else
                rm -f "$tmp_self"
            fi
        else
            rm -f "$tmp_self"
        fi
    fi

    if [[ -f "$SELF_PATH" ]]; then
        chmod +x "$SELF_PATH"
        ln -sf "$SELF_PATH" /usr/local/bin/hy2 2>/dev/null || true
    fi
}

urlencode() {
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

sanitize_domain() {
    local d="$1"
    d="${d#https://}"
    d="${d#http://}"
    d="${d%%/*}"
    d="${d// /}"
    printf '%s' "$d"
}

is_valid_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 ))
}

is_udp_port_in_use() {
    local p="$1"
    local ignore_port="${2:-}"
    local list
    if [[ -n "$ignore_port" && "$p" == "$ignore_port" ]]; then
        return 1
    fi
    list=$(ss -H -ulnp 2>/dev/null)
    awk -v port="$p" '{
        addr = ($1 == "udp" ? $5 : $4)
        n = split(addr, a, ":")
        if (a[n] == port) found = 1
    } END { exit !found }' <<< "$list"
}

is_tcp_port_in_use() {
    local p="$1"
    local list
    list=$(ss -H -tlnp 2>/dev/null)
    awk -v port="$p" '{
        addr = ($1 == "tcp" ? $5 : $4)
        n = split(addr, a, ":")
        if (a[n] == port) found = 1
    } END { exit !found }' <<< "$list"
}

is_udp_port_listening() {
    local p="$1"
    local list
    list=$(ss -H -ulnp 2>/dev/null)
    awk -v port="$p" '{
        addr = ($1 == "udp" ? $5 : $4)
        n = split(addr, a, ":")
        if (a[n] == port) found = 1
    } END { exit !found }' <<< "$list"
}

pick_random_free_port() {
    local ignore_port="${1:-}"
    local attempt p
    for (( attempt = 0; attempt < 30; attempt++ )); do
        p=$(shuf -i 10000-55000 -n 1)
        [[ "$p" == "$ignore_port" ]] && continue
        if ! is_udp_port_in_use "$p"; then
            echo "$p"
            return 0
        fi
    done
    shuf -i 10000-55000 -n 1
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
            local v4
            v4=$(curl -s4m3 https://api.ipify.org 2>/dev/null)
            [[ -z "$v4" ]] && v4=$(curl -s4m3 https://api.ip.sb/ip 2>/dev/null)
            printf '%s' "$v4" > "$f4"
        ) &
        pid4=$!
    fi

    if [[ $has_v6 -eq 1 ]]; then
        (
            local v6
            v6=$(curl -s6m3 https://api64.ipify.org 2>/dev/null)
            [[ -z "$v6" ]] && v6=$(curl -s6m3 https://api.ip.sb/ip 2>/dev/null)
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
    [[ "$IPV6" == *:* ]] || IPV6=""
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

# 深度内核网络调优 (UDP 缓冲区 + 自动尝试开启 BBR)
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
net.core.rmem_default=2097152
net.core.wmem_default=2097152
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
    local eff_url tag=""
    eff_url=$(curl -fsSLI --connect-timeout 6 -m 10 -o /dev/null -w '%{url_effective}' "https://github.com/HyNetworks/hysteria/releases/latest" 2>/dev/null)
    if [[ "$eff_url" == *"/releases/tag/"* ]]; then
        tag="${eff_url##*/releases/tag/}"
        tag="${tag//%2F//}"
    fi
    if [[ -z "$tag" ]]; then
        local json line
        json=$(curl -fsSL --connect-timeout 6 -m 12 "https://api.github.com/repos/HyNetworks/hysteria/releases/latest" 2>/dev/null)
        line=$(grep -m1 '"tag_name"' <<< "$json")
        tag=$(sed -E 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/' <<< "$line")
    fi
    echo "${tag#app/}"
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
        echo -e "${GREEN}已开启 (每周自动检查)${PLAIN}"
    else
        echo -e "${YELLOW}未开启${PLAIN}"
    fi
}

# -------------------- 防火墙管理 (轻量按需放行，不阻塞装包) --------------------

save_firewall() {
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 || true
    elif [[ -d /etc/sysconfig ]] && command -v iptables-save >/dev/null 2>&1; then
        iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
        if command -v ip6tables-save >/dev/null 2>&1; then
            ip6tables-save > /etc/sysconfig/ip6tables 2>/dev/null || true
        fi
    fi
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

close_firewall_port() {
    local old_port="$1"
    [[ -z "$old_port" ]] && return 0

    if command -v ufw >/dev/null 2>&1; then
        local ufw_st
        ufw_st=$(ufw status 2>/dev/null)
        if grep -q "Status: active" <<< "$ufw_st"; then
            ufw delete allow "${old_port}/udp" >/dev/null 2>&1 || true
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-port="${old_port}/udp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi
}

clean_all_firewall_rules() {
    local old_port="${1:-}"
    cleanup_legacy_nat_rules

    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        "$tool" -D INPUT -j HY2_INPUT 2>/dev/null || true
        "$tool" -F HY2_INPUT 2>/dev/null || true
        "$tool" -X HY2_INPUT 2>/dev/null || true
    done

    close_firewall_port "$old_port"
    save_firewall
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

apply_firewall_rules() {
    local port="$HY_PORT"
    local cert_mode="$HY_CERT_MODE"
    local old_port="${1:-}"

    cleanup_legacy_nat_rules

    if [[ -n "$old_port" && "$old_port" != "$port" ]]; then
        close_firewall_port "$old_port"
    fi

    local handled_by_frontend=0

    # 1. 优先对接高级防火墙前端 (UFW / Firewalld)
    if command -v ufw >/dev/null 2>&1; then
        local ufw_st
        ufw_st=$(ufw status 2>/dev/null)
        if grep -q "Status: active" <<< "$ufw_st"; then
            ufw allow "${port}/udp" >/dev/null 2>&1 || true
            if [[ "$cert_mode" == "acme" ]]; then
                ufw allow 80/tcp >/dev/null 2>&1 || true
                ufw allow 443/tcp >/dev/null 2>&1 || true
            fi
            handled_by_frontend=1
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${port}/udp" >/dev/null 2>&1 || true
        if [[ "$cert_mode" == "acme" ]]; then
            firewall-cmd --permanent --add-service=http >/dev/null 2>&1 || true
            firewall-cmd --permanent --add-service=https >/dev/null 2>&1 || true
        fi
        firewall-cmd --reload >/dev/null 2>&1 || true
        handled_by_frontend=1
    fi

    # 2. 仅当存在拦截策略或已有 HY2_INPUT 链时才操作原生 iptables，保持系统规则极简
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
                "$tool" -A HY2_INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
                if [[ "$cert_mode" == "acme" ]]; then
                    "$tool" -A HY2_INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || true
                    "$tool" -A HY2_INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || true
                fi
                need_save=1
            fi
        done
        [[ $need_save -eq 1 ]] && save_firewall
    fi
}

# -------------------- 核心安装、AVX 检测与 SHA-256 校验 --------------------

write_systemd_service() {
    ensure_service_user
    mkdir -p "$CONF_DIR" "$ACME_DIR"

    local run_user_lines=""
    if id -u "$SERVICE_USER" >/dev/null 2>&1; then
        run_user_lines="User=${SERVICE_USER}
Group=${SERVICE_USER}"
    fi

    # 在虚拟机/物理机中适当提高调度优先级，容器环境自动跳过防止权限报错
    local nice_line=""
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        if ! systemd-detect-virt -c >/dev/null 2>&1; then
            nice_line="Nice=-5"
        fi
    fi

    rm -f /lib/systemd/system/hysteria-server.service /lib/systemd/system/hysteria-server@.service

    cat > "$SERVICE_FILE" << EOF
[Unit]
Description=Hysteria 2 Server Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
${run_user_lines}
ExecStart=${BIN_PATH} server -c ${CONF_FILE}
WorkingDirectory=${CONF_DIR}
Environment=HYSTERIA_LOG_LEVEL=info
Environment=HYSTERIA_ACME_DIR=${ACME_DIR}
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
NoNewPrivileges=true
LimitNOFILE=1048576
${nice_line}
Restart=on-failure
RestartSec=3s

[Install]
WantedBy=multi-user.target
EOF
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

    # 预先拉取官方 SHA-256 校验清单 (体积约 2KB，毫秒级完成)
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

    local base_urls=(
        "https://download.hysteria.network/app/latest"
        "https://github.com/HyNetworks/hysteria/releases/latest/download"
    )

    local ok=0 verified_sha=0 bin_name base url sha_rc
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
                elif [[ $sha_rc -eq 0 ]]; then
                    verified_sha=1
                fi

                if "$tmp_bin" version >/dev/null 2>&1; then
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
        yellow "直连通道均受阻，尝试调用官方安装脚本 (https://get.hy2.sh/)..."
        if HYSTERIA_USER=root bash <(curl -fsSL https://get.hy2.sh/); then
            if [[ -x "$BIN_PATH" ]] && "$BIN_PATH" version >/dev/null 2>&1; then
                ok=1
            fi
        fi
    else
        mv -f "$tmp_bin" "$BIN_PATH"
        chmod 755 "$BIN_PATH"
    fi

    if [[ $ok -ne 1 ]]; then
        red "所有官方下载源均不可达，请检查 VPS 网络或 DNS！"
        return 1
    fi

    write_systemd_service
    local ver sha_note="已跳过"
    ver=$(get_local_core_version)
    [[ $verified_sha -eq 1 ]] && sha_note="SHA-256 校验通过"
    green "Hysteria 2 官方核心就绪！版本: ${ver:-unknown} (${bin_name} / ${sha_note})"
    return 0
}

# -------------------- 元数据持久化与全量配置重建 --------------------

load_meta() {
    if [[ -f "$META_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$META_FILE"
        HY_OBFS_ENABLE="${HY_OBFS_ENABLE:-0}"
        HY_OBFS_PWD="${HY_OBFS_PWD:-}"
        return 0
    fi
    return 1
}

save_meta() {
    mkdir -p "$CONF_DIR"
    cat > "$META_FILE" << EOF
HY_CERT_MODE=$(printf '%q' "$HY_CERT_MODE")
HY_DOMAIN=$(printf '%q' "$HY_DOMAIN")
HY_ACME_EMAIL=$(printf '%q' "$HY_ACME_EMAIL")
HY_CERT_PATH=$(printf '%q' "$HY_CERT_PATH")
HY_KEY_PATH=$(printf '%q' "$HY_KEY_PATH")
HY_PORT=$(printf '%q' "$HY_PORT")
HY_AUTH_PWD=$(printf '%q' "$HY_AUTH_PWD")
HY_MASQ_SITE=$(printf '%q' "$HY_MASQ_SITE")
HY_OBFS_ENABLE=$(printf '%q' "${HY_OBFS_ENABLE:-0}")
HY_OBFS_PWD=$(printf '%q' "${HY_OBFS_PWD:-}")
EOF
    chmod 600 "$META_FILE"
}

rebuild_configs() {
    local old_port="${1:-}"
    HY_OBFS_ENABLE="${HY_OBFS_ENABLE:-0}"
    HY_OBFS_PWD="${HY_OBFS_PWD:-}"
    save_meta
    get_public_ips 0

    local esc_pwd esc_domain esc_masq esc_obfs
    esc_pwd=$(yaml_escape "$HY_AUTH_PWD")
    esc_domain=$(yaml_escape "$HY_DOMAIN")
    esc_masq=$(yaml_escape "$HY_MASQ_SITE")
    esc_obfs=$(yaml_escape "$HY_OBFS_PWD")

    # 1. 生成服务端 /etc/hysteria/config.yaml
    mkdir -p "$CONF_DIR"
    {
        echo "listen: :${HY_PORT}"
        echo ""
        if [[ "$HY_CERT_MODE" == "acme" ]]; then
            echo "acme:"
            echo "  domains:"
            echo "    - \"${esc_domain}\""
            echo "  email: \"$(yaml_escape "$HY_ACME_EMAIL")\""
        else
            echo "tls:"
            echo "  cert: \"$(yaml_escape "$HY_CERT_PATH")\""
            echo "  key: \"$(yaml_escape "$HY_KEY_PATH")\""
        fi
        echo ""
        echo "quic:"
        echo "  initStreamReceiveWindow: 8388608"
        echo "  maxStreamReceiveWindow: 8388608"
        echo "  initConnReceiveWindow: 20971520"
        echo "  maxConnReceiveWindow: 20971520"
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
        echo ""
        echo "masquerade:"
        echo "  type: proxy"
        echo "  proxy:"
        echo "    url: \"https://${esc_masq}\""
        echo "    rewriteHost: true"
    } > "$CONF_FILE"

    fix_conf_permissions

    # 2. 生成全套单端口客户端配置与分享链接 (全客户端标准兼容)
    mkdir -p "$CLIENT_DIR"
    rm -f "${CLIENT_DIR}"/url_*.txt

    local insecure_bool="false"
    local insecure_query=""
    if [[ "$HY_CERT_MODE" == "selfsigned" ]]; then
        insecure_bool="true"
        insecure_query="&insecure=1"
    fi

    local obfs_query=""
    if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
        local enc_obfs
        enc_obfs=$(urlencode "$HY_OBFS_PWD")
        obfs_query="&obfs=salamander&obfs-password=${enc_obfs}"
    fi

    local enc_pwd
    enc_pwd=$(urlencode "$HY_AUTH_PWD")

    local primary_host=""
    if [[ "$HY_CERT_MODE" != "selfsigned" ]]; then
        primary_host="$HY_DOMAIN"
    elif [[ -n "$IPV4" ]]; then
        primary_host="$IPV4"
    elif [[ -n "$IPV6" ]]; then
        primary_host="[${IPV6}]"
    fi

    # 2.1 官方 Hysteria 2 客户端 YAML
    {
        echo "server: \"${primary_host}:${HY_PORT}\""
        echo "auth: \"${esc_pwd}\""
        echo ""
        echo "tls:"
        echo "  sni: \"${esc_domain}\""
        echo "  insecure: ${insecure_bool}"
        echo ""
        if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
            echo "obfs:"
            echo "  type: salamander"
            echo "  salamander:"
            echo "    password: \"${esc_obfs}\""
            echo ""
        fi
        echo "quic:"
        echo "  initStreamReceiveWindow: 8388608"
        echo "  maxStreamReceiveWindow: 8388608"
        echo "  initConnReceiveWindow: 20971520"
        echo "  maxConnReceiveWindow: 20971520"
        echo ""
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
            echo "    password: \"${esc_pwd}\""
            if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
                echo "    obfs: salamander"
                echo "    obfs-password: \"${esc_obfs}\""
            fi
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@${HY_DOMAIN}:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}${obfs_query}#Hy2-Domain" > "${CLIENT_DIR}/url_domain.txt"
        fi

        if [[ -n "$IPV4" ]]; then
            proxy_names+=("Hy2-IPv4")
            echo "  - name: Hy2-IPv4"
            echo "    type: hysteria2"
            echo "    server: \"${IPV4}\""
            echo "    port: ${HY_PORT}"
            echo "    password: \"${esc_pwd}\""
            if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
                echo "    obfs: salamander"
                echo "    obfs-password: \"${esc_obfs}\""
            fi
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@${IPV4}:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}${obfs_query}#Hy2-IPv4" > "${CLIENT_DIR}/url_v4.txt"
        fi

        if [[ -n "$IPV6" ]]; then
            proxy_names+=("Hy2-IPv6")
            echo "  - name: Hy2-IPv6"
            echo "    type: hysteria2"
            echo "    server: \"${IPV6}\""
            echo "    port: ${HY_PORT}"
            echo "    password: \"${esc_pwd}\""
            if [[ "$HY_OBFS_ENABLE" == "1" && -n "$HY_OBFS_PWD" ]]; then
                echo "    obfs: salamander"
                echo "    obfs-password: \"${esc_obfs}\""
            fi
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@[${IPV6}]:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}${obfs_query}#Hy2-IPv6" > "${CLIENT_DIR}/url_v6.txt"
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

    apply_firewall_rules "$old_port"
}

restart_and_verify() {
    systemctl enable hysteria-server.service >/dev/null 2>&1
    systemctl restart hysteria-server.service
    sleep 1

    if ! systemctl is-active --quiet hysteria-server.service; then
        sleep 1
    fi

    if ! systemctl is-active --quiet hysteria-server.service; then
        red "Hysteria 2 服务启动失败！最近 15 行日志如下："
        journalctl -u hysteria-server.service -n 15 --no-pager
        return 1
    fi

    if [[ -n "${HY_PORT:-}" ]] && is_udp_port_listening "$HY_PORT"; then
        green "Hysteria 2 服务运行正常，已实测监听 UDP ${HY_PORT}！"
    else
        yellow "Hysteria 2 进程已启动，请运行体检或 ss -ulnp 复核监听状态。"
    fi
    return 0
}

# -------------------- 自签证书与自定义证书处理 --------------------

generate_selfsigned_cert() {
    local sni_input="$1"
    mkdir -p "$CONF_DIR"
    rm -f "${CONF_DIR}/private.key" "${CONF_DIR}/cert.crt"

    if ! openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -keyout "${CONF_DIR}/private.key" \
        -out "${CONF_DIR}/cert.crt" \
        -subj "/CN=${sni_input}" \
        -addext "subjectAltName=DNS:${sni_input}" \
        -days 3650 >/dev/null 2>&1; then
        openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
            -keyout "${CONF_DIR}/private.key" \
            -out "${CONF_DIR}/cert.crt" \
            -subj "/CN=${sni_input}" \
            -days 3650 >/dev/null 2>&1
    fi

    if [[ ! -s "${CONF_DIR}/cert.crt" || ! -s "${CONF_DIR}/private.key" ]]; then
        red "自签证书生成失败，请检查 openssl 是否正常！"
        return 1
    fi

    HY_CERT_MODE="selfsigned"
    HY_DOMAIN="$sni_input"
    HY_ACME_EMAIL=""
    HY_CERT_PATH="${CONF_DIR}/cert.crt"
    HY_KEY_PATH="${CONF_DIR}/private.key"
    fix_conf_permissions
    return 0
}

# 兼容低权限 hysteria 用户读取自定义证书：若原路径不可读，安全托管副本到 /etc/hysteria/
bind_custom_cert() {
    local cp="$1"
    local kp="$2"
    local dom="$3"

    HY_CERT_MODE="custom"
    HY_DOMAIN="$dom"
    HY_ACME_EMAIL=""

    if id -u "$SERVICE_USER" >/dev/null 2>&1; then
        if ! su -s /bin/sh "$SERVICE_USER" -c "test -r '$cp' && test -r '$kp'" 2>/dev/null; then
            mkdir -p "$CONF_DIR"
            cp -f "$cp" "${CONF_DIR}/custom.crt"
            cp -f "$kp" "${CONF_DIR}/custom.key"
            HY_CERT_PATH="${CONF_DIR}/custom.crt"
            HY_KEY_PATH="${CONF_DIR}/custom.key"
            fix_conf_permissions
            yellow "已自动将自定义证书同步至 ${CONF_DIR}/ 以兼容低权限服务用户读取。"
            return 0
        fi
    fi

    HY_CERT_PATH="$cp"
    HY_KEY_PATH="$kp"
    return 0
}

# -------------------- 交互式参数配置 (全循环校验) --------------------

prompt_cert() {
    echo ""
    green "=================================================="
    green " 配置 TLS 证书"
    green "=================================================="
    echo -e " ${GREEN}1.${PLAIN} 自签证书 (免域名，默认伪装 SNI: www.bing.com)"
    echo -e " ${GREEN}2.${PLAIN} Hysteria 2 官方原生 ACME 自动签发 (推荐，需域名)"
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
                green "已生成 ECDSA 自签证书 (SNI: ${HY_DOMAIN})"
                break
                ;;
            2)
                get_public_ips 0
                local dom email resolved confirm ip_matched
                while true; do
                    read -rp "请输入已解析到本机的域名: " dom </dev/tty
                    dom=$(sanitize_domain "$dom")
                    if [[ -z "$dom" || "$dom" != *.* ]]; then
                        red "域名格式无效，请重新输入！"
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
                        yellow "警告: 域名 ${dom} 当前解析结果 (${resolved:-无}) 与本机公网 IP (${IPV4:-无} / ${IPV6:-无}) 不一致。"
                        read -rp "是否仍强制继续使用该域名？[y/N]: " confirm </dev/tty
                        [[ "${confirm,,}" == "y" ]] && break
                    fi
                done

                if is_tcp_port_in_use 80 && is_tcp_port_in_use 443; then
                    yellow "提示: 检测到 TCP 80 与 443 均已被占用，ACME 自动验证可能会失败！"
                fi

                read -rp "请输入 ACME 通知邮箱 (回车自动生成): " email </dev/tty
                [[ -z "$email" ]] && email="admin@${dom}"

                HY_CERT_MODE="acme"
                HY_DOMAIN="$dom"
                HY_ACME_EMAIL="$email"
                HY_CERT_PATH=""
                HY_KEY_PATH=""
                green "已配置官方原生 ACME 证书模式 (域名: ${HY_DOMAIN})"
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
                    [[ -n "$dom" && "$dom" == *.* ]] && break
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
    echo ""
    green "=================================================="
    green " 配置 Hysteria 2 监听端口 (UDP 单端口)"
    green "=================================================="
    [[ -n "$old_port" ]] && echo -e " 当前端口: ${YELLOW}UDP ${old_port}${PLAIN}"

    local p
    while true; do
        read -rp "请输入新端口 [1-65535] (回车自动分配随机空闲端口): " p </dev/tty
        if [[ -z "$p" ]]; then
            p=$(pick_random_free_port "$old_port")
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
        green "监听端口已设置为: UDP ${HY_PORT}"
        break
    done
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
    echo -e " ${GREEN}1.${PLAIN} 关闭 Salamander 混淆 (默认，兼容性最佳)"
    echo -e " ${GREEN}2.${PLAIN} 开启 Salamander 混淆 (适合 QUIC 握手被精准拦截的网络)"

    local choice opwd
    while true; do
        read -rp "请选择 [1-2]: " choice </dev/tty
        case "$choice" in
            1)
                HY_OBFS_ENABLE="0"
                HY_OBFS_PWD=""
                yellow "已关闭 Salamander 混淆。"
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
    ensure_base_deps
    green "正在并发探测本机公网 IP..."
    get_public_ips 1
    if [[ -z "$IPV4" && -z "$IPV6" ]]; then
        red "错误: 无法获取本机公网 IPv4 或 IPv6，请检查网络连接！"
        return 1
    fi

    local prev_port=""
    if load_meta 2>/dev/null; then
        prev_port="${HY_PORT:-}"
    fi

    optimize_network_kernel
    install_or_upgrade_core || return 1

    HY_PORT=""
    HY_OBFS_ENABLE="0"
    HY_OBFS_PWD=""

    prompt_cert || return 1
    prompt_port "$prev_port"
    prompt_pwd
    prompt_masq

    rebuild_configs "$prev_port"
    persist_self_script
    restart_and_verify && action_show_conf 0
}

# 无人值守 --auto 极速部署模式 (约 10 秒零交互完成)
action_auto_install() {
    local env_port="${HY_PORT:-}"
    local env_domain="${HY_DOMAIN:-}"
    local env_sni="${HY_SNI:-www.bing.com}"
    local env_email="${HY_EMAIL:-}"
    local env_pwd="${HY_PASS:-${HY_AUTH_PWD:-}}"
    local env_masq="${HY_MASQ:-www.bing.com}"
    local env_obfs="${HY_OBFS:-}"

    cyan "=================================================="
    cyan " Hysteria 2 无人值守极速部署模式 (v${SCRIPT_VERSION})"
    cyan "=================================================="

    ensure_base_deps
    green "[1/4] 并发探测公网 IP 与网络调优..."
    get_public_ips 1
    if [[ -z "$IPV4" && -z "$IPV6" ]]; then
        red "错误: 无法获取本机公网 IPv4 或 IPv6，部署中止！"
        exit 1
    fi
    optimize_network_kernel

    local prev_port=""
    if load_meta 2>/dev/null; then
        prev_port="${HY_PORT:-}"
    fi

    green "[2/4] 下载并校验 Hysteria 2 官方最新核心..."
    install_or_upgrade_core || exit 1

    green "[3/4] 自动生成证书与节点配置..."
    if [[ -n "$env_domain" ]]; then
        env_domain=$(sanitize_domain "$env_domain")
        HY_CERT_MODE="acme"
        HY_DOMAIN="$env_domain"
        HY_ACME_EMAIL="${env_email:-admin@${env_domain}}"
        HY_CERT_PATH=""
        HY_KEY_PATH=""
    else
        env_sni=$(sanitize_domain "$env_sni")
        [[ -z "$env_sni" ]] && env_sni="www.bing.com"
        generate_selfsigned_cert "$env_sni" || exit 1
    fi

    if [[ -n "$env_port" ]]; then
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
        HY_PORT=$(pick_random_free_port "$prev_port")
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

    rebuild_configs "$prev_port"
    persist_self_script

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
    prompt_port "$old_port"

    if [[ "$HY_PORT" == "$old_port" ]]; then
        yellow "端口未发生变化 (仍为 UDP ${HY_PORT})，无需重启。"
        return 0
    fi

    rebuild_configs "$old_port"
    if restart_and_verify; then
        green "端口已从 ${old_port} 切换为 ${HY_PORT}，全部客户端配置与链接已同步更新！"
        yellow "提示: 如 VPS 控制台开启了外部安全组，请同步放行 UDP ${HY_PORT}。"
        action_show_conf 0
    fi
}

# 一键体检功能
action_health_check() {
    echo ""
    echo "================================================================================"
    cyan " Hysteria 2 一键运行体检报告"
    echo "================================================================================"

    # 1. 服务与进程状态
    local status_str pid="" rss_kb="" rss_mb="N/A" cpu_pct="N/A" run_user="N/A" uptime_str="N/A"
    status_str=$(get_service_status_text)
    if systemctl is-active --quiet hysteria-server.service 2>/dev/null; then
        pid=$(systemctl show -p MainPID --value hysteria-server.service 2>/dev/null)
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

    echo -e " 1. 核心版本   : ${YELLOW}${cur_ver}${PLAIN}"
    echo -e " 2. 服务状态   : ${status_str} (PID: ${pid:-无} / 运行用户: ${run_user} / 已运行: ${uptime_str})"
    echo -e " 3. 资源占用   : 内存 ${CYAN}${rss_mb}${PLAIN}  |  CPU ${CYAN}${cpu_pct}%${PLAIN}"

    # 2. 端口监听实测
    if load_meta 2>/dev/null && [[ -n "${HY_PORT:-}" ]]; then
        if is_udp_port_listening "$HY_PORT"; then
            echo -e " 4. 端口监听   : ${GREEN}正常监听 UDP ${HY_PORT}${PLAIN}"
        else
            echo -e " 4. 端口监听   : ${RED}未检测到 UDP ${HY_PORT} 监听！${PLAIN}"
        fi
        echo -e " 5. 证书与混淆 : 模式=${YELLOW}${HY_CERT_MODE}${PLAIN} (${HY_DOMAIN}) | Salamander=$([[ "${HY_OBFS_ENABLE:-0}" == "1" ]] && echo -e "${GREEN}开启${PLAIN}" || echo -e "${YELLOW}关闭${PLAIN}")"
    else
        echo -e " 4. 端口监听   : ${YELLOW}未找到配置元数据${PLAIN}"
    fi

    # 3. 内核网络调优实际生效值
    local rmem_max wmem_max cc qdisc
    rmem_max=$(sysctl -n net.core.rmem_max 2>/dev/null || echo "N/A")
    wmem_max=$(sysctl -n net.core.wmem_max 2>/dev/null || echo "N/A")
    cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "N/A")
    qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "N/A")
    echo -e " 6. UDP 缓冲区 : rmem_max=${CYAN}${rmem_max}${PLAIN} / wmem_max=${CYAN}${wmem_max}${PLAIN}"
    echo -e " 7. TCP 拥塞   : 算法=${CYAN}${cc}${PLAIN} / 队列=${CYAN}${qdisc}${PLAIN}"

    # 4. 防火墙放行检测
    local fw_info="未启用本机拦截防火墙 (直通)"
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        if [[ -n "${HY_PORT:-}" ]] && ufw status 2>/dev/null | grep -Eq "(^| )${HY_PORT}/udp"; then
            fw_info="UFW 活跃，已放行 ${HY_PORT}/udp"
        else
            fw_info="UFW 活跃，但未找到 ${HY_PORT:-?}/udp 放行记录！"
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        if [[ -n "${HY_PORT:-}" ]] && firewall-cmd --list-ports 2>/dev/null | grep -qw "${HY_PORT}/udp"; then
            fw_info="Firewalld 活跃，已放行 ${HY_PORT}/udp"
        else
            fw_info="Firewalld 活跃，但未找到 ${HY_PORT:-?}/udp 放行记录！"
        fi
    elif command -v iptables >/dev/null 2>&1 && iptables -L HY2_INPUT >/dev/null 2>&1; then
        fw_info="iptables 已启用 HY2_INPUT 放行链"
    fi
    echo -e " 8. 本机防火墙 : ${CYAN}${fw_info}${PLAIN}"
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
        echo -e " ${GREEN}5.${PLAIN} 一键运行体检 (内存 / 端口 / 缓冲区 / 防火墙)"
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

        echo ""
        cyan "--- 修改其他节点配置 (修改后自动同步客户端链接) ---"
        echo -e " ${GREEN}1.${PLAIN} 更换监听端口          (当前: ${YELLOW}UDP ${HY_PORT}${PLAIN})"
        echo -e " ${GREEN}2.${PLAIN} 修改认证密码          (当前: ${YELLOW}${HY_AUTH_PWD}${PLAIN})"
        echo -e " ${GREEN}3.${PLAIN} 修改 TLS 证书模式     (当前: ${YELLOW}${HY_CERT_MODE} / ${HY_DOMAIN}${PLAIN})"
        echo -e " ${GREEN}4.${PLAIN} 修改 HTTP 伪装网站    (当前: ${YELLOW}${HY_MASQ_SITE}${PLAIN})"
        echo -e " ${GREEN}5.${PLAIN} Salamander 流量混淆   (当前: ${YELLOW}${obfs_label}${PLAIN})"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        read -rp "请选择 [0-5]: " opt </dev/tty

        local changed=0 old_port="$HY_PORT"
        case "$opt" in
            1) prompt_port "$old_port"; changed=1 ;;
            2) prompt_pwd; changed=1 ;;
            3) prompt_cert && changed=1 ;;
            4) prompt_masq; changed=1 ;;
            5) prompt_obfs; changed=1 ;;
            0) break ;;
            *) red "无效选项，请重新输入！" ;;
        esac

        if [[ $changed -eq 1 ]]; then
            rebuild_configs "$old_port"
            restart_and_verify
            green "服务端与所有客户端配置/分享链接已同步更新！"
        fi
    done
}

print_qr_if_requested() {
    local qr_target="$1"
    local can_qr=0
    local qr_mode=""

    if [[ -x "$BIN_PATH" && -f "${CLIENT_DIR}/hy-client.yaml" ]] && "$BIN_PATH" share --help 2>&1 | grep -q -- '--qr'; then
        can_qr=1
        qr_mode="hysteria"
    elif command -v qrencode >/dev/null 2>&1 && [[ -f "$qr_target" ]]; then
        can_qr=1
        qr_mode="qrencode"
    fi

    if [[ $can_qr -eq 1 ]]; then
        local qr_opt
        read -rp "是否在终端打印主节点二维码？[y/N]: " qr_opt </dev/tty
        if [[ "${qr_opt,,}" == "y" ]]; then
            if [[ "$qr_mode" == "hysteria" ]]; then
                "$BIN_PATH" share -c "${CLIENT_DIR}/hy-client.yaml" --qr 2>/dev/null || true
            else
                qrencode -t ANSIUTF8 < "$qr_target"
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

    echo ""
    echo "================================================================================"
    green " Hysteria 2 节点配置总览 (极速单端口稳定版)"
    echo "================================================================================"
    echo -e " 证书模式 : ${YELLOW}${HY_CERT_MODE}${PLAIN} (SNI/域名: ${HY_DOMAIN})"
    echo -e " 监听端口 : ${YELLOW}UDP ${HY_PORT}${PLAIN}"
    echo -e " 连接密码 : ${YELLOW}${HY_AUTH_PWD}${PLAIN}"
    if [[ "${HY_OBFS_ENABLE:-0}" == "1" ]]; then
        echo -e " 流量混淆 : ${GREEN}Salamander 已开启${PLAIN} (密码: ${YELLOW}${HY_OBFS_PWD}${PLAIN})"
    else
        echo -e " 流量混淆 : ${YELLOW}未开启 (标准 HTTP/3 伪装)${PLAIN}"
    fi
    echo -e " 伪装站点 : ${YELLOW}https://${HY_MASQ_SITE}${PLAIN}"
    echo "--------------------------------------------------------------------------------"
    echo -e " 客户端配置路径:"
    echo -e "  • 官方客户端 YAML : ${CYAN}${CLIENT_DIR}/hy-client.yaml${PLAIN}"
    echo -e "  • Clash/Mihomo    : ${CYAN}${CLIENT_DIR}/clash-meta.yaml${PLAIN}"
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

# -------------------- 内核升级与自动升级定时任务 --------------------

core_check_and_upgrade() {
    local silent="${1:-0}"
    if [[ ! -x "$BIN_PATH" ]]; then
        [[ "$silent" == "0" ]] && red "尚未安装 Hysteria 2，请先安装！"
        return 1
    fi

    load_meta 2>/dev/null || true

    local local_ver latest_ver
    local_ver=$(get_local_core_version)
    latest_ver=$(get_latest_core_version)

    [[ "$silent" == "0" ]] && echo -e " 当前核心版本: ${YELLOW}${local_ver:-未知}${PLAIN}"
    [[ "$silent" == "0" ]] && echo -e " 官方最新版本: ${GREEN}${latest_ver:-获取失败}${PLAIN}"

    if [[ -n "$local_ver" && -n "$latest_ver" && "$local_ver" == "$latest_ver" ]]; then
        [[ "$silent" == "0" ]] && green "已是官方最新版本，无需重复升级！"
        return 0
    fi

    if [[ "$silent" == "0" ]]; then
        local confirm
        read -rp "发现新版本或需覆盖安装，是否立即热更新？[Y/n]: " confirm </dev/tty
        [[ "${confirm,,}" == "n" ]] && return 0
    fi

    install_or_upgrade_core || return 1
    restart_and_verify
}

enable_auto_update_timer() {
    persist_self_script
    cat > "$AUTO_UPDATE_SERVICE" << EOF
[Unit]
Description=Hysteria 2 Core Auto Update Check
After=network-online.target

[Service]
Type=oneshot
ExecStart=${SELF_PATH} --auto-update-core
EOF

    cat > "$AUTO_UPDATE_TIMER" << 'EOF'
[Unit]
Description=Weekly Hysteria 2 Core Auto Update

[Timer]
OnCalendar=Sun *-*-* 04:00:00
RandomizedDelaySec=1800
Persistent=true

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now hysteria-update.timer >/dev/null 2>&1
    green "已开启内核每周自动检查升级 (每周日凌晨 04:00 左右静默检查，仅在新版本发布时热更新)。"
}

disable_auto_update_timer() {
    systemctl disable --now hysteria-update.timer >/dev/null 2>&1 || true
    rm -f "$AUTO_UPDATE_SERVICE" "$AUTO_UPDATE_TIMER"
    systemctl daemon-reload
    yellow "已关闭内核自动升级定时器。"
}

action_core_menu() {
    while true; do
        local cur_ver
        cur_ver=$(get_local_core_version)
        [[ -z "$cur_ver" ]] && cur_ver="未安装"

        echo ""
        cyan "--- 内核升级管理 [当前: ${cur_ver} / 自动升级: $(get_auto_update_status_text)] ---"
        echo -e " ${GREEN}1.${PLAIN} 立即检查并更新 Hysteria 2 官方内核"
        echo -e " ${GREEN}2.${PLAIN} 开启每周自动检查更新 (systemd timer)"
        echo -e " ${GREEN}3.${PLAIN} 关闭自动检查更新"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        read -rp "请选择 [0-3]: " opt </dev/tty
        case "$opt" in
            1) core_check_and_upgrade 0 ;;
            2) enable_auto_update_timer ;;
            3) disable_auto_update_timer ;;
            0) break ;;
            *) red "无效选项，请重新输入！" ;;
        esac
    done
}

# -------------------- 脚本自身更新 (主源 ouy.cc.cd + 备用 GitHub Raw) --------------------

action_self_update() {
    green "正在检查管理脚本更新 (主源: ${SCRIPT_CUSTOM_URL})..."
    local tmp_script="/tmp/hysteria.sh.new.$$"
    local ts
    ts=$(date +%s)
    local fetched=0

    if curl -fsSL --connect-timeout 8 -m 20 "${SCRIPT_CUSTOM_URL}?t=${ts}" -o "$tmp_script" 2>/dev/null; then
        fetched=1
    else
        yellow "主源连接超时，自动切换至 GitHub Raw 备用源..."
        if curl -fsSL --connect-timeout 8 -m 20 "${SCRIPT_RAW_URL}?t=${ts}" -o "$tmp_script" 2>/dev/null; then
            fetched=1
        fi
    fi

    if [[ $fetched -ne 1 ]]; then
        rm -f "$tmp_script"
        red "拉取远程脚本失败！请检查网络或源站状态。"
        return 1
    fi

    local first_line=""
    IFS= read -r first_line < "$tmp_script"
    if [[ "$first_line" != "#!/bin/bash"* ]]; then
        rm -f "$tmp_script"
        red "下载内容异常 (非有效 Bash 脚本)，已中止更新！"
        return 1
    fi

    if ! bash -n "$tmp_script" 2>/dev/null; then
        rm -f "$tmp_script"
        red "远程脚本语法校验未通过，为安全起见已放弃覆盖！"
        return 1
    fi

    local ver_line="" remote_ver=""
    ver_line=$(grep -m1 '^SCRIPT_VERSION=' "$tmp_script" 2>/dev/null)
    remote_ver=$(cut -d'"' -f2 <<< "$ver_line")
    echo -e " 本地脚本版本: ${YELLOW}v${SCRIPT_VERSION}${PLAIN}"
    echo -e " 远程脚本版本: ${GREEN}v${remote_ver:-unknown}${PLAIN}"

    if [[ -n "$remote_ver" && "$remote_ver" == "$SCRIPT_VERSION" ]]; then
        local force
        read -rp "版本一致，是否仍强制覆盖更新？[y/N]: " force </dev/tty
        if [[ "${force,,}" != "y" ]]; then
            rm -f "$tmp_script"
            return 0
        fi
    fi

    mv -f "$tmp_script" "$SELF_PATH"
    chmod +x "$SELF_PATH"
    ln -sf "$SELF_PATH" /usr/local/bin/hy2 2>/dev/null || true
    green "脚本更新成功！正在重新加载新版本..."
    sleep 1
    exec bash "$SELF_PATH"
}

# -------------------- 彻底卸载 (兼容大小写确认 + 清理低权限用户) --------------------

action_uninstall() {
    echo ""
    red "警告: 即将彻底删除 Hysteria 2 内核、配置文件、定时任务、防火墙规则及管理脚本！"
    local confirm
    read -rp "确认彻底卸载吗？请输入 yes (或 y) 确认: " confirm </dev/tty
    confirm="${confirm// /}"
    if [[ "${confirm,,}" != "yes" && "${confirm,,}" != "y" ]]; then
        yellow "已取消卸载。"
        return 0
    fi

    local old_port=""
    if load_meta 2>/dev/null; then
        old_port="${HY_PORT:-}"
    fi

    systemctl stop hysteria-server.service >/dev/null 2>&1 || true
    systemctl disable hysteria-server.service >/dev/null 2>&1 || true
    disable_auto_update_timer

    rm -f "$SERVICE_FILE" /lib/systemd/system/hysteria-server.service /lib/systemd/system/hysteria-server@.service
    rm -f "$SYSCTL_FILE"
    rm -rf "$BIN_PATH" "$CONF_DIR" "$CLIENT_DIR" /usr/local/bin/hy2 /usr/bin/hy2 "$SELF_PATH"
    if id -u "$SERVICE_USER" >/dev/null 2>&1; then
        userdel "$SERVICE_USER" >/dev/null 2>&1 || true
    fi
    systemctl daemon-reload

    clean_all_firewall_rules "$old_port"
    green "Hysteria 2 及所有关联规则、用户与脚本已彻底清理干净！"
    exit 0
}

# -------------------- 主菜单 --------------------

show_menu() {
    while true; do
        clear
        local local_ver port_info="未配置"
        local_ver=$(get_local_core_version)
        [[ -z "$local_ver" ]] && local_ver="未安装"

        if load_meta 2>/dev/null && [[ -n "${HY_PORT:-}" ]]; then
            port_info="UDP ${HY_PORT}"
            [[ "${HY_OBFS_ENABLE:-0}" == "1" ]] && port_info="${port_info} [Salamander]"
        fi

        echo "============================================================="
        echo -e "       ${GREEN}Hysteria 2 管理脚本 v${SCRIPT_VERSION} (极速单端口版)${PLAIN}"
        echo -e "       ${CYAN}安装源: ${SCRIPT_CUSTOM_URL}  (备用: ${SCRIPT_REPO})${PLAIN}"
        echo "============================================================="
        echo -e " 服务状态 : $(get_service_status_text)   /   内核版本 : ${YELLOW}${local_ver}${PLAIN}"
        echo -e " 监听端口 : ${CYAN}${port_info}${PLAIN}"
        echo -e " 自动升级 : $(get_auto_update_status_text)"
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 安装 / 重新部署 Hysteria 2"
        echo -e " ${GREEN}2.${PLAIN} 一键更换端口 (自动同步防火墙与分享链接)"
        echo -e " ${GREEN}3.${PLAIN} 修改其他配置 (密码 / 证书 / 伪装 / Salamander 混淆)"
        echo -e " ${GREEN}4.${PLAIN} 查看客户端配置与分享链接"
        echo -e " ${GREEN}5.${PLAIN} 服务控制与一键体检 (启停 / 日志 / 体检)"
        echo " -----------------------------------------------------------"
        echo -e " ${GREEN}6.${PLAIN} 内核升级与定时自动更新管理"
        echo -e " ${GREEN}7.${PLAIN} 检查并更新本管理脚本 (${SCRIPT_CUSTOM_URL})"
        echo -e " ${RED}8.${PLAIN} 彻底卸载 Hysteria 2"
        echo -e " ${GREEN}0.${PLAIN} 退出脚本"
        echo "============================================================="
        read -rp "请输入选项 [0-8]: " choice </dev/tty

        case "$choice" in
            1) action_install; pause ;;
            2) action_quick_change_port; pause ;;
            3) action_modify_conf ;;
            4) action_show_conf 0; pause ;;
            5) action_service_control ;;
            6) action_core_menu ;;
            7) action_self_update; pause ;;
            8) action_uninstall; pause ;;
            0) exit 0 ;;
            *) red "无效选项，请输入 0-8 之间的数字！"; sleep 1 ;;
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
    --check|--health)
        action_health_check
        exit 0
        ;;
    --version)
        ver_now=$(get_local_core_version)
        echo "hy2-manager v${SCRIPT_VERSION} (core: ${ver_now:-none})"
        exit 0
        ;;
esac

show_menu
