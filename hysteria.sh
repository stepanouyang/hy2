#!/bin/bash

# ==========================================================
# Hysteria 2 自动化部署与管理脚本
# 官方核心: https://github.com/HyNetworks/hysteria
# 脚本源码: https://github.com/stepanouyang/hy2
# ==========================================================

export LANG=en_US.UTF-8
export DEBIAN_FRONTEND=noninteractive

SCRIPT_VERSION="2.0.0"
SCRIPT_REPO="stepanouyang/hy2"
SCRIPT_BRANCH="main"
SCRIPT_FILE="hysteria.sh"
SCRIPT_RAW_URL="https://raw.githubusercontent.com/${SCRIPT_REPO}/${SCRIPT_BRANCH}/${SCRIPT_FILE}"

SELF_PATH="/root/hysteria.sh"
BIN_PATH="/usr/local/bin/hysteria"
CONF_DIR="/etc/hysteria"
CONF_FILE="${CONF_DIR}/config.yaml"
META_FILE="${CONF_DIR}/meta.env"
CLIENT_DIR="/root/hy"
SERVICE_FILE="/etc/systemd/system/hysteria-server.service"
AUTO_UPDATE_SERVICE="/etc/systemd/system/hysteria-update.service"
AUTO_UPDATE_TIMER="/etc/systemd/system/hysteria-update.timer"

RED="\033[31m"
GREEN="\033[32m"
YELLOW="\033[33m"
CYAN="\033[36m"
PLAIN="\033[0m"

red()    { echo -e "${RED}\033[01m$1${PLAIN}"; }
green()  { echo -e "${GREEN}\033[01m$1${PLAIN}"; }
yellow() { echo -e "${YELLOW}\033[01m$1${PLAIN}"; }
cyan()   { echo -e "${CYAN}\033[01m$1${PLAIN}"; }

[[ $EUID -ne 0 ]] && red "错误: 请使用 root 用户运行此脚本！" && exit 1

# -------------------- 基础工具函数 --------------------

pause() {
    echo ""
    read -rp "按回车键继续..." _ </dev/tty
}

detect_system() {
    if [[ -f /etc/os-release ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
        OS_ID="${ID,,}"
        OS_LIKE="${ID_LIKE,,}"
    else
        OS_ID=""
        OS_LIKE=""
    fi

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
    for cmd in curl openssl ss iptables; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        yellow "正在安装基础依赖..."
        case "$PKG_MGR" in
            apt) pkg_install curl openssl iproute2 iptables ca-certificates ;;
            dnf|yum) pkg_install curl openssl iproute iptables ca-certificates ;;
        esac
    fi
}

ensure_self_installed() {
    local current_real
    current_real=$(readlink -f "$0" 2>/dev/null || echo "")

    if [[ -f "$0" && "$current_real" != "$SELF_PATH" ]]; then
        cp -f "$0" "$SELF_PATH" 2>/dev/null || true
    elif [[ ! -f "$SELF_PATH" ]]; then
        curl -fsSL --connect-timeout 10 "$SCRIPT_RAW_URL" -o "$SELF_PATH" 2>/dev/null || true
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
    [[ -n "$ignore_port" && "$p" == "$ignore_port" ]] && return 1
    ss -ulnp 2>/dev/null | awk '{print $5}' | grep -Eq "(:|\])${p}$"
}

is_tcp_port_in_use() {
    local p="$1"
    ss -tlnp 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\])${p}$"
}

get_public_ips() {
    IPV4=$(curl -s4m5 https://api.ipify.org 2>/dev/null || curl -s4m5 https://api.ip.sb/ip 2>/dev/null || echo "")
    IPV6=$(curl -s6m5 https://api64.ipify.org 2>/dev/null || curl -s6m5 https://api.ip.sb/ip 2>/dev/null || echo "")
    [[ "$IPV4" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || IPV4=""
    [[ "$IPV6" == *:* ]] || IPV6=""
}

resolve_domain_ips() {
    local domain="$1"
    local ips=""
    if command -v getent >/dev/null 2>&1; then
        ips=$(getent ahosts "$domain" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ')
    fi
    if [[ -z "$ips" ]] && command -v dig >/dev/null 2>&1; then
        ips="$(dig @1.1.1.1 +time=2 +short A "$domain" 2>/dev/null) $(dig @1.1.1.1 +time=2 +short AAAA "$domain" 2>/dev/null)"
    fi
    printf '%s' "$ips"
}

optimize_udp_kernel() {
    cat > /etc/sysctl.d/99-hysteria.conf << 'EOF'
net.core.rmem_max=16777216
net.core.wmem_max=16777216
EOF
    sysctl -p /etc/sysctl.d/99-hysteria.conf >/dev/null 2>&1 || true
}

# -------------------- 版本与状态查询 --------------------

get_local_core_version() {
    if [[ -x "$BIN_PATH" ]]; then
        "$BIN_PATH" version 2>/dev/null | awk '/^Version:/{print $2}' | head -n1
    else
        echo ""
    fi
}

get_latest_core_version() {
    local tag
    tag=$(curl -fsSL --connect-timeout 8 -m 15 "https://api.github.com/repos/HyNetworks/hysteria/releases/latest" 2>/dev/null \
        | grep -m1 '"tag_name"' \
        | sed -E 's/.*"tag_name":\s*"([^"]+)".*/\1/')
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

# -------------------- 防火墙管理 (无残留独立链) --------------------

save_firewall() {
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 || true
    elif [[ -d /etc/sysconfig ]] && command -v iptables-save >/dev/null 2>&1; then
        iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
        command -v ip6tables-save >/dev/null 2>&1 && ip6tables-save > /etc/sysconfig/ip6tables 2>/dev/null || true
    fi
}

init_firewall_chains() {
    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        $tool -t nat -N HY2_PREROUTING 2>/dev/null || true
        $tool -t nat -C PREROUTING -j HY2_PREROUTING 2>/dev/null || $tool -t nat -I PREROUTING 1 -j HY2_PREROUTING 2>/dev/null || true

        $tool -N HY2_INPUT 2>/dev/null || true
        $tool -C INPUT -j HY2_INPUT 2>/dev/null || $tool -I INPUT 1 -j HY2_INPUT 2>/dev/null || true
    done
}

clean_firewall_chains() {
    local remove_chains="${1:-0}"
    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        $tool -t nat -F HY2_PREROUTING 2>/dev/null || true
        $tool -F HY2_INPUT 2>/dev/null || true
        if [[ "$remove_chains" == "1" ]]; then
            $tool -t nat -D PREROUTING -j HY2_PREROUTING 2>/dev/null || true
            $tool -t nat -X HY2_PREROUTING 2>/dev/null || true
            $tool -D INPUT -j HY2_INPUT 2>/dev/null || true
            $tool -X HY2_INPUT 2>/dev/null || true
        fi
    done
    save_firewall
}

apply_firewall_rules() {
    local port="$HY_PORT"
    local jump_enable="$HY_JUMP_ENABLE"
    local fp="$HY_FIRST_PORT"
    local ep="$HY_END_PORT"
    local cert_mode="$HY_CERT_MODE"

    init_firewall_chains
    clean_firewall_chains 0

    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        $tool -A HY2_INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
        if [[ "$cert_mode" == "acme" ]]; then
            $tool -A HY2_INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || true
            $tool -A HY2_INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || true
        fi
        if [[ "$jump_enable" == "1" && -n "$fp" && -n "$ep" ]]; then
            $tool -A HY2_INPUT -p udp --dport "${fp}:${ep}" -j ACCEPT 2>/dev/null || true
            $tool -t nat -A HY2_PREROUTING -p udp --dport "${fp}:${ep}" -j DNAT --to-destination ":${port}" 2>/dev/null \
                || $tool -t nat -A HY2_PREROUTING -p udp --dport "${fp}:${ep}" -j REDIRECT --to-ports "$port" 2>/dev/null || true
        fi
    done

    # 兼容 UFW / Firewalld
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw allow "${port}/udp" >/dev/null 2>&1 || true
        [[ "$cert_mode" == "acme" ]] && ufw allow 80/tcp >/dev/null 2>&1 && ufw allow 443/tcp >/dev/null 2>&1 || true
        [[ "$jump_enable" == "1" && -n "$fp" && -n "$ep" ]] && ufw allow "${fp}:${ep}/udp" >/dev/null 2>&1 || true
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${port}/udp" >/dev/null 2>&1 || true
        [[ "$cert_mode" == "acme" ]] && firewall-cmd --permanent --add-service=http --add-service=https >/dev/null 2>&1 || true
        [[ "$jump_enable" == "1" && -n "$fp" && -n "$ep" ]] && firewall-cmd --permanent --add-port="${fp}-${ep}/udp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    save_firewall
}

# -------------------- 核心安装与原子升级 --------------------

write_systemd_service() {
    mkdir -p "$CONF_DIR"
    cat > "$SERVICE_FILE" << 'EOF'
[Unit]
Description=Hysteria 2 Server Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/hysteria server -c /etc/hysteria/config.yaml
WorkingDirectory=/etc/hysteria
Environment=HYSTERIA_LOG_LEVEL=info
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
NoNewPrivileges=true
Restart=on-failure
RestartSec=3s

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
}

install_or_upgrade_core() {
    local arch hy_arch tmp_bin
    arch=$(uname -m)
    case "$arch" in
        x86_64|amd64)   hy_arch="amd64" ;;
        aarch64|arm64)  hy_arch="arm64" ;;
        armv7l)         hy_arch="arm" ;;
        s390x)          hy_arch="s390x" ;;
        *) red "错误: 官方未提供针对架构 (${arch}) 的预编译核心！" && return 1 ;;
    esac

    local sources=(
        "https://download.hysteria.network/app/latest/hysteria-linux-${hy_arch}"
        "https://github.com/HyNetworks/hysteria/releases/latest/download/hysteria-linux-${hy_arch}"
    )

    tmp_bin="/tmp/hysteria.new.$$"
    local ok=0 url
    for url in "${sources[@]}"; do
        green "正在从官方通道下载核心: ${url}"
        rm -f "$tmp_bin"
        if curl -fL --connect-timeout 10 -m 120 -o "$tmp_bin" "$url"; then
            chmod +x "$tmp_bin"
            if "$tmp_bin" version >/dev/null 2>&1; then
                ok=1
                break
            fi
        fi
        yellow "当前通道失败，自动切换下一个官方通道..."
    done

    if [[ $ok -ne 1 ]]; then
        rm -f "$tmp_bin"
        yellow "直连通道失败，尝试调用官方安装脚本 (https://get.hy2.sh/)..."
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
    local ver
    ver=$(get_local_core_version)
    green "Hysteria 2 官方核心就绪！当前版本: ${ver:-unknown}"
    return 0
}

# -------------------- 元数据持久化与全量配置重建 --------------------

load_meta() {
    if [[ -f "$META_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$META_FILE"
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
HY_JUMP_ENABLE=$(printf '%q' "$HY_JUMP_ENABLE")
HY_FIRST_PORT=$(printf '%q' "$HY_FIRST_PORT")
HY_END_PORT=$(printf '%q' "$HY_END_PORT")
HY_AUTH_PWD=$(printf '%q' "$HY_AUTH_PWD")
HY_MASQ_SITE=$(printf '%q' "$HY_MASQ_SITE")
EOF
    chmod 600 "$META_FILE"
}

rebuild_configs() {
    save_meta
    get_public_ips

    local esc_pwd esc_domain esc_masq
    esc_pwd=$(yaml_escape "$HY_AUTH_PWD")
    esc_domain=$(yaml_escape "$HY_DOMAIN")
    esc_masq=$(yaml_escape "$HY_MASQ_SITE")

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
    chmod 600 "$CONF_FILE"

    # 2. 生成全套客户端配置与链接
    mkdir -p "$CLIENT_DIR"
    rm -f "${CLIENT_DIR}"/url_*.txt

    local insecure_bool="false"
    local insecure_query=""
    if [[ "$HY_CERT_MODE" == "selfsigned" ]]; then
        insecure_bool="true"
        insecure_query="&insecure=1"
    fi

    local port_expr="$HY_PORT"
    if [[ "$HY_JUMP_ENABLE" == "1" && -n "$HY_FIRST_PORT" && -n "$HY_END_PORT" ]]; then
        port_expr="${HY_PORT},${HY_FIRST_PORT}-${HY_END_PORT}"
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

    # 2.1 官方 Hysteria 2 客户端 YAML (完全符合官方 Full Client Config)
    {
        echo "server: ${primary_host}:${port_expr}"
        echo "auth: \"${esc_pwd}\""
        echo ""
        echo "tls:"
        echo "  sni: \"${esc_domain}\""
        echo "  insecure: ${insecure_bool}"
        echo ""
        echo "quic:"
        echo "  initStreamReceiveWindow: 8388608"
        echo "  maxStreamReceiveWindow: 8388608"
        echo "  initConnReceiveWindow: 20971520"
        echo "  maxConnReceiveWindow: 20971520"
        echo ""
        if [[ "$HY_JUMP_ENABLE" == "1" ]]; then
            echo "transport:"
            echo "  type: udp"
            echo "  udp:"
            echo "    hopInterval: 30s"
            echo ""
        fi
        echo "fastOpen: true"
        echo ""
        echo "socks5:"
        echo "  listen: 127.0.0.1:1080"
        echo "http:"
        echo "  listen: 127.0.0.1:1080"
    } > "${CLIENT_DIR}/hy-client.yaml"

    # 2.2 完整 Clash Meta / Mihomo 配置 (含 proxy-groups 与 rules)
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
            echo "    server: ${HY_DOMAIN}"
            echo "    port: ${HY_PORT}"
            if [[ "$HY_JUMP_ENABLE" == "1" ]]; then
                echo "    ports: \"${port_expr}\""
                echo "    hop-interval: 30"
            fi
            echo "    password: \"${esc_pwd}\""
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@${HY_DOMAIN}:${port_expr}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-Domain" > "${CLIENT_DIR}/url_domain.txt"
            echo "hysteria2://${enc_pwd}@${HY_DOMAIN}:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-Domain-NoHop" > "${CLIENT_DIR}/url_domain_nohop.txt"
        fi

        if [[ -n "$IPV4" ]]; then
            proxy_names+=("Hy2-IPv4")
            echo "  - name: Hy2-IPv4"
            echo "    type: hysteria2"
            echo "    server: ${IPV4}"
            echo "    port: ${HY_PORT}"
            if [[ "$HY_JUMP_ENABLE" == "1" ]]; then
                echo "    ports: \"${port_expr}\""
                echo "    hop-interval: 30"
            fi
            echo "    password: \"${esc_pwd}\""
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@${IPV4}:${port_expr}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-IPv4" > "${CLIENT_DIR}/url_v4.txt"
            echo "hysteria2://${enc_pwd}@${IPV4}:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-IPv4-NoHop" > "${CLIENT_DIR}/url_v4_nohop.txt"
        fi

        if [[ -n "$IPV6" ]]; then
            proxy_names+=("Hy2-IPv6")
            echo "  - name: Hy2-IPv6"
            echo "    type: hysteria2"
            echo "    server: ${IPV6}"
            echo "    port: ${HY_PORT}"
            if [[ "$HY_JUMP_ENABLE" == "1" ]]; then
                echo "    ports: \"${port_expr}\""
                echo "    hop-interval: 30"
            fi
            echo "    password: \"${esc_pwd}\""
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@[${IPV6}]:${port_expr}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-IPv6" > "${CLIENT_DIR}/url_v6.txt"
            echo "hysteria2://${enc_pwd}@[${IPV6}]:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-IPv6-NoHop" > "${CLIENT_DIR}/url_v6_nohop.txt"
        fi

        echo ""
        echo "proxy-groups:"
        echo "  - name: PROXY"
        echo "    type: select"
        echo "    proxies:"
        for name in "${proxy_names[@]}"; do
            echo "      - ${name}"
        done
        echo "      - DIRECT"
        echo ""
        echo "rules:"
        echo "  - GEOIP,CN,DIRECT"
        echo "  - MATCH,PROXY"
    } > "${CLIENT_DIR}/clash-meta.yaml"

    apply_firewall_rules
}

restart_and_verify() {
    systemctl enable hysteria-server.service >/dev/null 2>&1
    systemctl restart hysteria-server.service
    sleep 2
    if systemctl is-active --quiet hysteria-server.service; then
        green "Hysteria 2 服务启动并运行正常！"
        return 0
    else
        red "Hysteria 2 服务启动失败！最近 15 行日志如下："
        journalctl -u hysteria-server.service -n 15 --no-pager
        return 1
    fi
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

                mkdir -p "$CONF_DIR"
                openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
                    -keyout "${CONF_DIR}/private.key" \
                    -out "${CONF_DIR}/cert.crt" \
                    -subj "/CN=${sni_input}" \
                    -addext "subjectAltName=DNS:${sni_input}" \
                    -days 3650 >/dev/null 2>&1
                chmod 600 "${CONF_DIR}/private.key"
                chmod 644 "${CONF_DIR}/cert.crt"

                HY_CERT_MODE="selfsigned"
                HY_DOMAIN="$sni_input"
                HY_ACME_EMAIL=""
                HY_CERT_PATH="${CONF_DIR}/cert.crt"
                HY_KEY_PATH="${CONF_DIR}/private.key"
                green "已生成 ECDSA 自签证书 (SNI: ${HY_DOMAIN})"
                break
                ;;
            2)
                get_public_ips
                local dom email resolved confirm
                while true; do
                    read -rp "请输入已解析到本机的域名: " dom </dev/tty
                    dom=$(sanitize_domain "$dom")
                    if [[ -z "$dom" || "$dom" != *.* ]]; then
                        red "域名格式无效，请重新输入！"
                        continue
                    fi
                    resolved=$(resolve_domain_ips "$dom")
                    if [[ -n "$IPV4" && "$resolved" == *"$IPV4"* ]] || [[ -n "$IPV6" && "$resolved" == *"$IPV6"* ]]; then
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

                HY_CERT_MODE="custom"
                HY_DOMAIN="$dom"
                HY_ACME_EMAIL=""
                HY_CERT_PATH="$cp"
                HY_KEY_PATH="$kp"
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
    local check_jump_conflict="${1:-0}"
    local old_port="${HY_PORT:-}"
    echo ""
    green "=================================================="
    green " 配置 Hysteria 2 主监听端口 (UDP)"
    green "=================================================="

    local p
    while true; do
        read -rp "请输入主监听端口 [1-65535] (回车随机生成): " p </dev/tty
        if [[ -z "$p" ]]; then
            p=$(shuf -i 10000-50000 -n 1)
            yellow "已随机分配端口: ${p}"
        fi
        if ! is_valid_port "$p"; then
            red "端口必须为 1-65535 之间的整数！"
            continue
        fi
        if is_udp_port_in_use "$p" "$old_port"; then
            red "UDP 端口 ${p} 已被其他程序占用，请更换！"
            continue
        fi
        if [[ "$check_jump_conflict" == "1" && "$HY_JUMP_ENABLE" == "1" ]]; then
            if (( p >= HY_FIRST_PORT && p <= HY_END_PORT )); then
                red "主端口 (${p}) 不能落在当前跳跃区间 (${HY_FIRST_PORT}-${HY_END_PORT}) 内，请避开！"
                continue
            fi
        fi
        HY_PORT="$p"
        green "主监听端口已设置为: ${HY_PORT}"
        break
    done
}

prompt_jump() {
    echo ""
    green "=================================================="
    green " 配置端口跳跃 (Port Hopping)"
    green "=================================================="
    echo -e " ${GREEN}1.${PLAIN} 单端口模式 (默认)"
    echo -e " ${GREEN}2.${PLAIN} 启用端口跳跃 (推荐: 对抗运营商单端口 UDP 限速/阻断)"

    local choice fp ep
    while true; do
        read -rp "请选择端口模式 [1-2] (回车默认 1): " choice </dev/tty
        [[ -z "$choice" ]] && choice=1
        case "$choice" in
            1)
                HY_JUMP_ENABLE="0"
                HY_FIRST_PORT=""
                HY_END_PORT=""
                yellow "已设置为单端口模式。"
                break
                ;;
            2)
                while true; do
                    read -rp "请输入跳跃起始端口 [10000-65535] (回车默认 20000): " fp </dev/tty
                    [[ -z "$fp" ]] && fp=20000
                    read -rp "请输入跳跃末尾端口 [10000-65535] (回车默认 40000): " ep </dev/tty
                    [[ -z "$ep" ]] && ep=40000

                    if ! is_valid_port "$fp" || ! is_valid_port "$ep"; then
                        red "端口必须为 1-65535 之间的整数！"
                    elif (( fp >= ep )); then
                        red "起始端口 (${fp}) 必须小于末尾端口 (${ep})！"
                    elif (( HY_PORT >= fp && HY_PORT <= ep )); then
                        red "主监听端口 (${HY_PORT}) 不能位于跳跃区间 (${fp}-${ep}) 内，请避开！"
                    else
                        HY_JUMP_ENABLE="1"
                        HY_FIRST_PORT="$fp"
                        HY_END_PORT="$ep"
                        green "端口跳跃区间已设置为: ${fp}-${ep} -> :${HY_PORT}"
                        break
                    fi
                done
                break
                ;;
            *)
                red "无效选项，请输入 1 或 2！"
                ;;
        esac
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

# -------------------- 核心功能模块 --------------------

action_install() {
    ensure_base_deps
    get_public_ips
    if [[ -z "$IPV4" && -z "$IPV6" ]]; then
        red "错误: 无法获取本机公网 IPv4 或 IPv6，请检查网络连接！"
        return 1
    fi

    # 安装可选持久化组件
    if [[ "$PKG_MGR" == "apt" ]]; then
        pkg_install iptables-persistent netfilter-persistent qrencode || true
    else
        pkg_install qrencode || true
    fi

    optimize_udp_kernel
    install_or_upgrade_core || return 1

    HY_PORT=""
    HY_JUMP_ENABLE="0"
    HY_FIRST_PORT=""
    HY_END_PORT=""

    prompt_cert
    prompt_port 0
    prompt_jump
    prompt_pwd
    prompt_masq

    rebuild_configs
    restart_and_verify && action_show_conf
}

action_service_control() {
    if [[ ! -x "$BIN_PATH" ]]; then
        red "尚未安装 Hysteria 2！"
        return 1
    fi
    while true; do
        echo ""
        cyan "--- 服务控制 [当前状态: $(get_service_status_text)] ---"
        echo -e " ${GREEN}1.${PLAIN} 启动服务"
        echo -e " ${GREEN}2.${PLAIN} 停止服务"
        echo -e " ${GREEN}3.${PLAIN} 重启服务"
        echo -e " ${GREEN}4.${PLAIN} 查看最近 30 条运行日志"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        read -rp "请选择 [0-4]: " opt </dev/tty
        case "$opt" in
            1) systemctl start hysteria-server && green "已启动。" || red "启动失败！" ;;
            2) systemctl stop hysteria-server && yellow "已停止。" ;;
            3) restart_and_verify ;;
            4) journalctl -u hysteria-server.service -n 30 --no-pager ;;
            0) break ;;
            *) red "无效选项，请重新输入！" ;;
        esac
    done
}

action_modify_conf() {
    if ! load_meta; then
        red "未检测到配置元数据 (${META_FILE})，请先执行完整安装！"
        return 1
    fi

    while true; do
        echo ""
        cyan "--- 修改节点配置 (修改后自动同步重建全部客户端链接) ---"
        echo -e " ${GREEN}1.${PLAIN} 修改主监听端口       (当前: ${YELLOW}${HY_PORT}${PLAIN})"
        echo -e " ${GREEN}2.${PLAIN} 修改/开关端口跳跃    (当前: ${YELLOW}$([[ "$HY_JUMP_ENABLE" == "1" ]] && echo "${HY_FIRST_PORT}-${HY_END_PORT}" || echo "未启用")${PLAIN})"
        echo -e " ${GREEN}3.${PLAIN} 修改认证密码         (当前: ${YELLOW}${HY_AUTH_PWD}${PLAIN})"
        echo -e " ${GREEN}4.${PLAIN} 修改 TLS 证书模式    (当前: ${YELLOW}${HY_CERT_MODE} / ${HY_DOMAIN}${PLAIN})"
        echo -e " ${GREEN}5.${PLAIN} 修改 HTTP 伪装网站   (当前: ${YELLOW}${HY_MASQ_SITE}${PLAIN})"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        read -rp "请选择 [0-5]: " opt </dev/tty

        local changed=0
        case "$opt" in
            1) prompt_port 1; changed=1 ;;
            2) prompt_jump; changed=1 ;;
            3) prompt_pwd; changed=1 ;;
            4) prompt_cert; changed=1 ;;
            5) prompt_masq; changed=1 ;;
            0) break ;;
            *) red "无效选项，请重新输入！" ;;
        esac

        if [[ $changed -eq 1 ]]; then
            rebuild_configs
            restart_and_verify
            green "服务端与所有客户端配置/分享链接已同步更新！"
        fi
    done
}

action_show_conf() {
    if ! load_meta; then
        red "未找到节点配置，请先安装 Hysteria 2！"
        return 1
    fi

    echo ""
    echo "================================================================================"
    green " Hysteria 2 节点配置总览"
    echo "================================================================================"
    echo -e " 证书模式 : ${YELLOW}${HY_CERT_MODE}${PLAIN} (SNI/域名: ${HY_DOMAIN})"
    echo -e " 主端口   : ${YELLOW}UDP ${HY_PORT}${PLAIN}"
    if [[ "$HY_JUMP_ENABLE" == "1" ]]; then
        echo -e " 端口跳跃 : ${GREEN}已开启 (${HY_FIRST_PORT}-${HY_END_PORT} -> :${HY_PORT})${PLAIN}"
    else
        echo -e " 端口跳跃 : ${YELLOW}单端口模式${PLAIN}"
    fi
    echo -e " 连接密码 : ${YELLOW}${HY_AUTH_PWD}${PLAIN}"
    echo -e " 伪装站点 : ${YELLOW}https://${HY_MASQ_SITE}${PLAIN}"
    echo "--------------------------------------------------------------------------------"
    echo -e " 客户端配置路径:"
    echo -e "  • 官方客户端 YAML : ${CYAN}${CLIENT_DIR}/hy-client.yaml${PLAIN}"
    echo -e "  • Clash/Mihomo    : ${CYAN}${CLIENT_DIR}/clash-meta.yaml${PLAIN}"
    echo "--------------------------------------------------------------------------------"
    yellow "一键导入分享链接 (Shadowrocket / v2rayN / Nekoray / Happ / Karing):"
    echo ""

    if [[ -f "${CLIENT_DIR}/url_domain.txt" ]]; then
        green "【域名节点 (推荐)】:"
        cat "${CLIENT_DIR}/url_domain.txt"
        if [[ "$HY_JUMP_ENABLE" == "1" && -f "${CLIENT_DIR}/url_domain_nohop.txt" ]]; then
            yellow "【域名单端口备用】:"
            cat "${CLIENT_DIR}/url_domain_nohop.txt"
        fi
        echo ""
    fi

    if [[ -f "${CLIENT_DIR}/url_v4.txt" ]]; then
        green "【IPv4 节点】:"
        cat "${CLIENT_DIR}/url_v4.txt"
        if [[ "$HY_JUMP_ENABLE" == "1" && -f "${CLIENT_DIR}/url_v4_nohop.txt" ]]; then
            yellow "【IPv4 单端口备用】:"
            cat "${CLIENT_DIR}/url_v4_nohop.txt"
        fi
        echo ""
    fi

    if [[ -f "${CLIENT_DIR}/url_v6.txt" ]]; then
        green "【IPv6 节点】:"
        cat "${CLIENT_DIR}/url_v6.txt"
        if [[ "$HY_JUMP_ENABLE" == "1" && -f "${CLIENT_DIR}/url_v6_nohop.txt" ]]; then
            yellow "【IPv6 单端口备用】:"
            cat "${CLIENT_DIR}/url_v6_nohop.txt"
        fi
        echo ""
    fi

    if command -v qrencode >/dev/null 2>&1; then
        local qr_opt qr_target=""
        [[ -f "${CLIENT_DIR}/url_domain.txt" ]] && qr_target="${CLIENT_DIR}/url_domain.txt"
        [[ -z "$qr_target" && -f "${CLIENT_DIR}/url_v4.txt" ]] && qr_target="${CLIENT_DIR}/url_v4.txt"
        [[ -z "$qr_target" && -f "${CLIENT_DIR}/url_v6.txt" ]] && qr_target="${CLIENT_DIR}/url_v6.txt"
        if [[ -n "$qr_target" ]]; then
            read -rp "是否在终端打印主节点二维码？[y/N]: " qr_opt </dev/tty
            if [[ "${qr_opt,,}" == "y" ]]; then
                qrencode -t ANSIUTF8 < "$qr_target"
            fi
        fi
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
        echo ""
        cyan "--- 内核升级管理 [当前: $(get_local_core_version || echo 未安装) | 自动升级: $(get_auto_update_status_text)] ---"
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

# -------------------- 脚本自身更新 (绑定 stepanouyang/hy2) --------------------

action_self_update() {
    green "正在从 GitHub (${SCRIPT_REPO}) 检查管理脚本更新..."
    local tmp_script="/tmp/hysteria.sh.new.$$"
    if ! curl -fsSL --connect-timeout 10 -m 30 "$SCRIPT_RAW_URL" -o "$tmp_script"; then
        rm -f "$tmp_script"
        red "拉取远程脚本失败！请确认仓库文件存在: ${SCRIPT_RAW_URL}"
        return 1
    fi

    if ! head -n 1 "$tmp_script" | grep -q "^#!/bin/bash"; then
        rm -f "$tmp_script"
        red "下载内容异常 (非有效 Bash 脚本)，已中止更新！"
        return 1
    fi

    if ! bash -n "$tmp_script" 2>/dev/null; then
        rm -f "$tmp_script"
        red "远程脚本语法校验未通过，为安全起见已放弃覆盖！"
        return 1
    fi

    local remote_ver
    remote_ver=$(grep -m1 '^SCRIPT_VERSION=' "$tmp_script" | cut -d'"' -f2)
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

# -------------------- 彻底卸载 (带二次确认) --------------------

action_uninstall() {
    echo ""
    red "警告: 即将彻底删除 Hysteria 2 内核、配置文件、定时任务、防火墙规则及管理脚本！"
    local confirm
    read -rp "确认彻底卸载吗？请输入 YES 确认: " confirm </dev/tty
    if [[ "$confirm" != "YES" ]]; then
        yellow "已取消卸载。"
        return 0
    fi

    systemctl stop hysteria-server.service >/dev/null 2>&1 || true
    systemctl disable hysteria-server.service >/dev/null 2>&1 || true
    disable_auto_update_timer

    rm -f "$SERVICE_FILE" /lib/systemd/system/hysteria-server.service /lib/systemd/system/hysteria-server@.service
    rm -f /etc/sysctl.d/99-hysteria.conf
    rm -rf "$BIN_PATH" "$CONF_DIR" "$CLIENT_DIR" /usr/local/bin/hy2 /usr/bin/hy2 "$SELF_PATH"
    systemctl daemon-reload

    clean_firewall_chains 1
    green "Hysteria 2 及所有关联规则与脚本已彻底清理干净！"
    exit 0
}

# -------------------- 主菜单 (死循环防意外退出) --------------------

show_menu() {
    while true; do
        clear
        local local_ver
        local_ver=$(get_local_core_version)
        local port_info="未配置"
        if load_meta 2>/dev/null; then
            if [[ "$HY_JUMP_ENABLE" == "1" ]]; then
                port_info="UDP ${HY_PORT} (跳跃 ${HY_FIRST_PORT}-${HY_END_PORT})"
            else
                port_info="UDP ${HY_PORT} (单端口)"
            fi
        fi

        echo "============================================================="
        echo -e "       ${GREEN}Hysteria 2 管理脚本 v${SCRIPT_VERSION}${PLAIN}"
        echo -e "       ${CYAN}安装源: github.com/${SCRIPT_REPO}${PLAIN}"
        echo "============================================================="
        echo -e " 服务状态 : $(get_service_status_text)   |   内核版本 : ${YELLOW}${local_ver:-未安装}${PLAIN}"
        echo -e " 监听端口 : ${CYAN}${port_info}${PLAIN}"
        echo -e " 自动升级 : $(get_auto_update_status_text)"
        echo "-------------------------------------------------------------"
        echo -e " ${GREEN}1.${PLAIN} 安装 / 重新部署 Hysteria 2"
        echo -e " ${GREEN}2.${PLAIN} 服务控制 (启动 / 停止 / 重启 / 日志)"
        echo -e " ${GREEN}3.${PLAIN} 修改节点配置 (端口 / 跳跃 / 密码 / 证书 / 伪装)"
        echo -e " ${GREEN}4.${PLAIN} 查看客户端配置与分享链接"
        echo " -----------------------------------------------------------"
        echo -e " ${GREEN}5.${PLAIN} 内核升级与定时自动更新管理"
        echo -e " ${GREEN}6.${PLAIN} 检查并更新本管理脚本 (${SCRIPT_REPO})"
        echo -e " ${RED}7.${PLAIN} 彻底卸载 Hysteria 2"
        echo -e " ${GREEN}0.${PLAIN} 退出脚本"
        echo "============================================================="
        read -rp "请输入选项 [0-7]: " choice </dev/tty

        case "$choice" in
            1) action_install; pause ;;
            2) action_service_control ;;
            3) action_modify_conf ;;
            4) action_show_conf; pause ;;
            5) action_core_menu ;;
            6) action_self_update; pause ;;
            7) action_uninstall ;;
            0) exit 0 ;;
            *) red "无效选项，请输入 0-7 之间的数字！"; sleep 1 ;;
        esac
    done
}

# -------------------- 入口调度 --------------------

detect_system

case "${1:-}" in
    --auto-update-core)
        core_check_and_upgrade 1
        exit $?
        ;;
    --version)
        echo "hy2-manager v${SCRIPT_VERSION} (core: $(get_local_core_version || echo none))"
        exit 0
        ;;
esac

ensure_base_deps
ensure_self_installed
show_menu
