#!/bin/bash

# ==========================================================
# Hysteria 2 单端口极简稳定版部署与管理脚本
# 官方核心: https://github.com/HyNetworks/hysteria
# 脚本源码: https://github.com/stepanouyang/hy2
# ==========================================================

export LANG=en_US.UTF-8
export DEBIAN_FRONTEND=noninteractive

SCRIPT_VERSION="2.1.1"
SCRIPT_REPO="stepanouyang/hy2"
SCRIPT_BRANCH="main"
SCRIPT_FILE="hysteria.sh"
SCRIPT_RAW_URL="https://raw.githubusercontent.com/${SCRIPT_REPO}/${SCRIPT_BRANCH}/${SCRIPT_FILE}"

SELF_PATH="/root/hysteria.sh"
BIN_PATH="/usr/local/bin/hysteria"
CONF_DIR="/etc/hysteria"
CONF_FILE="${CONF_DIR}/config.yaml"
META_FILE="${CONF_DIR}/meta.env"
ACME_DIR="${CONF_DIR}/acme"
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
    for cmd in curl openssl ss; do
        command -v "$cmd" >/dev/null 2>&1 \vert{}\vert{} missing+=("$cmd")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        yellow "正在安装基础依赖 (curl / openssl / iproute2)..."
        case "$PKG_MGR" in
            apt) pkg_install curl openssl iproute2 ca-certificates ;;
            dnf|yum) pkg_install curl openssl iproute ca-certificates ;;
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
    ss -H -ulnp 2>/dev/null | awk '{print ($1=="udp" ? $5 : $4)}' | grep -Eq "(:|\])${p}$"
}

is_tcp_port_in_use() {
    local p="$1"
    ss -H -tlnp 2>/dev/null | awk '{print ($1=="tcp" ? $5 : $4)}' | grep -Eq "(:|\])${p}$"
}

is_udp_port_listening() {
    local p="$1"
    ss -H -ulnp 2>/dev/null | awk '{print ($1=="udp" ? $5 : $4)}' | grep -Eq "(:|\])${p}$"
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
        local v
        v=$("$BIN_PATH" version 2>/dev/null | awk '/^Version:/{print $2; exit}')
        if [[ -z "$v" ]]; then
            v=$("$BIN_PATH" version 2>/dev/null | grep -Eo 'v[0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*' | head -n1)
        fi
        echo "$v"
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

# -------------------- 防火墙管理 (单端口纯净放行 + 清理历史残留) --------------------

save_firewall() {
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 || true
    elif [[ -d /etc/sysconfig ]] && command -v iptables-save >/dev/null 2>&1; then
        iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
        command -v ip6tables-save >/dev/null 2>&1 && ip6tables-save > /etc/sysconfig/ip6tables 2>/dev/null || true
    fi
}

cleanup_legacy_nat_rules() {
    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        $tool -t nat -D PREROUTING -j HY2_PREROUTING 2>/dev/null || true
        $tool -t nat -F HY2_PREROUTING 2>/dev/null \vert{}\vert{} true$tool -t nat -X HY2_PREROUTING 2>/dev/null || true
    done
}

close_firewall_port() {
    local old_port="$1"
    [[ -z "$old_port" ]] && return 0

    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw delete allow "${old_port}/udp" >/dev/null 2>&1 || true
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
        $tool -D INPUT -j HY2_INPUT 2>/dev/null || true
        $tool -F HY2_INPUT 2>/dev/null \vert{}\vert{} true$tool -X HY2_INPUT 2>/dev/null || true
    done

    close_firewall_port "$old_port"
    save_firewall
}

apply_firewall_rules() {
    local port="$HY_PORT"
    local cert_mode="$HY_CERT_MODE"
    local old_port="${1:-}"

    cleanup_legacy_nat_rules

    local tool
    for tool in iptables ip6tables; do
        command -v "$tool" >/dev/null 2>&1 || continue
        $tool -N HY2_INPUT 2>/dev/null \vert{}\vert{} true$tool -C INPUT -j HY2_INPUT 2>/dev/null || $tool -I INPUT 1 -j HY2_INPUT 2>/dev/null \vert{}\vert{} true$tool -F HY2_INPUT 2>/dev/null || true

        $tool -A HY2_INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
        if [[ "$cert_mode" == "acme" ]]; then
            $tool -A HY2_INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null \vert{}\vert{} true$tool -A HY2_INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || true
        fi
    done

    if [[ -n "$old_port" && "$old_port" != "$port" ]]; then
        close_firewall_port "$old_port"
    fi

    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw allow "${port}/udp" >/dev/null 2>&1 || true
        if [[ "$cert_mode" == "acme" ]]; then
            ufw allow 80/tcp >/dev/null 2>&1 || true
            ufw allow 443/tcp >/dev/null 2>&1 || true
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${port}/udp" >/dev/null 2>&1 || true
        if [[ "$cert_mode" == "acme" ]]; then
            firewall-cmd --permanent --add-service=http >/dev/null 2>&1 || true
            firewall-cmd --permanent --add-service=https >/dev/null 2>&1 || true
        fi
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    save_firewall
}

# -------------------- 核心安装与原子升级 --------------------

write_systemd_service() {
    mkdir -p "$CONF_DIR" "$ACME_DIR"
    cat > "$SERVICE_FILE" << EOF
[Unit]
Description=Hysteria 2 Server Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${BIN_PATH} server -c${CONF_FILE}
WorkingDirectory=${CONF_DIR}
Environment=HYSTERIA_LOG_LEVEL=info
Environment=HYSTERIA_ACME_DIR=${ACME_DIR}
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
        "https://github.com/HyNetworks/hysteria/releases/latest/download/hysteria-linux-${hy_arch}" )      tmp_bin="/tmp/hysteria.new.$$"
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
HY_AUTH_PWD=$(printf '%q' "$HY_AUTH_PWD")
HY_MASQ_SITE=$(printf '%q' "$HY_MASQ_SITE")
EOF
    chmod 600 "$META_FILE"
}

rebuild_configs() {
    local old_port="${1:-}"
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

    # 2. 生成全套单端口客户端配置与分享链接 (全客户端标准兼容)
    mkdir -p "$CLIENT_DIR"
    rm -f "${CLIENT_DIR}"/url_*.txt

    local insecure_bool="false"
    local insecure_query=""
    if [[ "$HY_CERT_MODE" == "selfsigned" ]]; then
        insecure_bool="true"
        insecure_query="&insecure=1"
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
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@${HY_DOMAIN}:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-Domain" > "${CLIENT_DIR}/url_domain.txt"
        fi

        if [[ -n "$IPV4" ]]; then
            proxy_names+=("Hy2-IPv4")
            echo "  - name: Hy2-IPv4"
            echo "    type: hysteria2"
            echo "    server: \"${IPV4}\""
            echo "    port: ${HY_PORT}"
            echo "    password: \"${esc_pwd}\""
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@${IPV4}:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-IPv4" > "${CLIENT_DIR}/url_v4.txt"
        fi

        if [[ -n "$IPV6" ]]; then
            proxy_names+=("Hy2-IPv6")
            echo "  - name: Hy2-IPv6"
            echo "    type: hysteria2"
            echo "    server: \"${IPV6}\""
            echo "    port: ${HY_PORT}"
            echo "    password: \"${esc_pwd}\""
            echo "    sni: \"${esc_domain}\""
            echo "    skip-cert-verify: ${insecure_bool}"
            echo "hysteria2://${enc_pwd}@[${IPV6}]:${HY_PORT}/?sni=${HY_DOMAIN}${insecure_query}#Hy2-IPv6" > "${CLIENT_DIR}/url_v6.txt"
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
    sleep 2

    if ! systemctl is-active --quiet hysteria-server.service; then
        red "Hysteria 2 服务启动失败！最近 15 行日志如下："
        journalctl -u hysteria-server.service -n 15 --no-pager
        return 1
    fi

    if [[ -n "${HY_PORT:-}" ]] && is_udp_port_listening "$HY_PORT"; then
        green "Hysteria 2 服务运行正常，已实测监听 UDP ${HY_PORT}！"
    else
        yellow "Hysteria 2 进程已启动，请运行 ss -ulnp | grep hysteria 复核监听状态。"
    fi
    return 0
}

# -------------------- 交互式参数配置 (全循环校验) --------------------

prompt_cert() {
    echo ""
    green "=================================================="
    green " 配置 TLS 证书"
    green "=================================================="
    echo -e " ${GREEN}1.${PLAIN} 自签证书 (免域名
