#!/bin/bash
# ==============================================================================
# agsbx-sh: Unified All-Protocol Proxy Management Script (Personal / Self-use)
# License: GNU General Public License v3.0 (GPL-3.0)
# Derived from:
#   - yonggekkk/argosbx (Xray + Sing-box + Cloudflared 3-core engine, 15 protocols,
#     non-interactive env vars, 15 WARP modes, root/non-root/container support)
#   - yonggekkk/sing-box-yg (Interactive 5-in-1 management menu, VMess-TLS toggle,
#     Hy2 port hopping, domain WARP routing, local HTTP sub, TG push, Acme, BBR)
# Modified to unify state via config.env and fetch kernels from official releases.
# ==============================================================================

export LANG=en_US.UTF-8
export DEBIAN_FRONTEND=noninteractive

SCRIPT_VERSION="1.0.0"
WORK_DIR="${SBX_DIR:-$HOME/agsbx-sh}"
CONF_FILE="$WORK_DIR/config.env"
WEB_DIR="$WORK_DIR/web"
IP_QUERY_URL="https://icanhazip.com"
SELF_PATH="$(readlink -f "$0" 2>/dev/null || printf '%s' "$0")"

ALL_PROTO_VARS=(vlpt xhpt vxpt xupt xcpt vwpt vmpt hypt tupt anpt arpt sspt snpt nvpt sopt)
XRAY_PROTO_VARS=(xhpt vxpt xupt xcpt vwpt vlpt)
SB_PROTO_VARS=(nvpt tupt anpt arpt sspt snpt hypt vmpt sopt)

# ---------- Terminal Styling ----------
red()    { echo -e "\033[31m\033[01m$1\033[0m"; }
green()  { echo -e "\033[32m\033[01m$1\033[0m"; }
yellow() { echo -e "\033[33m\033[01m$1\033[0m"; }
blue()   { echo -e "\033[36m\033[01m$1\033[0m"; }
white()  { echo -e "\033[37m\033[01m$1\033[0m"; }
readp()  { read -rp "$(yellow "$1")" "$2"; }

# ---------- Environment & Utility Helpers ----------
has_cmd() { command -v "$1" >/dev/null 2>&1; }
is_root() { [ "${EUID:-$(id -u)}" -eq 0 ]; }

detect_arch() {
    case "$(uname -m)" in
        arm64|aarch64) CPU="arm64" ;;
        amd64|x86_64)  CPU="amd64" ;;
        *) red "Unsupported CPU architecture: $(uname -m)"; exit 1 ;;
    esac
}

detect_os() {
    HOSTNAME_STR="$(uname -n 2>/dev/null || hostname 2>/dev/null || echo vps)"
    OS_NAME="$(cat /etc/redhat-release 2>/dev/null || grep -i '^PRETTY_NAME=' /etc/os-release 2>/dev/null | cut -d'"' -f2)"
    [ -z "$OS_NAME" ] && OS_NAME="$(uname -s)"
    VIRT_TYPE="$(systemd-detect-virt 2>/dev/null || virt-what 2>/dev/null || echo unknown)"
    if pidof systemd >/dev/null 2>&1 && is_root; then
        INIT_SYS="systemd"
    elif has_cmd rc-service && is_root; then
        INIT_SYS="openrc"
    else
        INIT_SYS="nohup"
    fi
}

http_get() {
    local url="$1" timeout_sec="${2:-5}"
    if has_cmd curl; then
        curl -sL --connect-timeout "$timeout_sec" -m "$((timeout_sec + 5))" -k "$url" 2>/dev/null
    elif has_cmd wget; then
        timeout "$((timeout_sec + 5))" wget -qO- --no-check-certificate --tries=2 "$url" 2>/dev/null
    fi
}

http_download() {
    local url="$1" out="$2"
    mkdir -p "$(dirname "$out")"
    if has_cmd curl; then
        curl -Lo "$out" -# --retry 2 "$url"
    elif has_cmd wget; then
        wget -O "$out" --tries=2 "$url"
    else
        red "Neither curl nor wget is available."
        return 1
    fi
}

b64_oneline() {
    if base64 -w0 </dev/null >/dev/null 2>&1; then
        base64 -w0
    else
        base64 | tr -d '\r\n'
    fi
}

random_port() {
    local p
    for _ in $(seq 1 30); do
        p=$(( (RANDOM % 55000) + 10000 ))
        if ! is_port_used "$p"; then
            echo "$p"
            return 0
        fi
    done
    shuf -i 10000-65535 -n 1 2>/dev/null || echo $(( (RANDOM % 55000) + 10000 ))
}

is_port_used() {
    local p="$1"
    if has_cmd ss; then
        ss -tuln 2>/dev/null | awk '{print $5}' | grep -qE "[:.]$p$"
    elif has_cmd netstat; then
        netstat -tuln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$p$"
    else
        return 1
    fi
}

valid_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) [ "$1" -ge 1 ] && [ "$1" -le 65535 ] ;;
    esac
}

proto_meta() {
    # Returns: engine|display_name
    case "$1" in
        vlpt) echo "xray|VLESS-TCP-Reality-Vision" ;;
        xhpt) echo "xray|VLESS-XHTTP-Reality-Vision" ;;
        vxpt) echo "xray|VLESS-XHTTP (CDN/Argo)" ;;
        xupt) echo "xray|VLESS-XHTTP-TLS (H3 UDP)" ;;
        xcpt) echo "xray|VLESS-XHTTP-TLS (H2/HTTP1.1)" ;;
        vwpt) echo "xray|VLESS-WS (CDN/Argo)" ;;
        vmpt) echo "sing-box|VMess-WS(TLS) (CDN/Argo)" ;;
        hypt) echo "sing-box|Hysteria2" ;;
        tupt) echo "sing-box|TUIC-v5" ;;
        anpt) echo "sing-box|AnyTLS" ;;
        arpt) echo "sing-box|Any-Reality" ;;
        sspt) echo "sing-box|Shadowsocks-2022" ;;
        snpt) echo "sing-box|Snell-V6" ;;
        nvpt) echo "sing-box|NaiveProxy (需域名/IP证书)" ;;
        sopt) echo "sing-box|Socks5" ;;
    esac
}

join_array() {
    local sep="$1"; shift
    local first=1 item
    for item in "$@"; do
        [ -z "$item" ] && continue
        if [ "$first" -eq 1 ]; then
            printf '%s' "$item"
            first=0
        else
            printf '%s%s' "$sep" "$item"
        fi
    done
}

# ---------- State Persistence ----------
init_default_config() {
    for v in "${ALL_PROTO_VARS[@]}"; do
        eval "$v=''"
    done
    uuid=""
    reym="apple.com"
    vl_enc="false"
    vm_tls="false"
    cert_mode="self"
    cdnym=""
    cdnip1="www.shopify.com"
    cdnip2="icook.tw"
    argo_mode=""
    argo_type="temp"
    agn=""
    agk=""
    agqc=""
    warp="off"
    warp_domains=""
    ippz="auto"
    name=""
    hyjpt=""
    sub_enabled="false"
    sub_port=""
    sub_token=""
    tg_token=""
    tg_id=""
}

load_config() {
    init_default_config
    if [ -f "$CONF_FILE" ]; then
        # shellcheck disable=SC1090
        source "$CONF_FILE"
    fi
}

save_config() {
    mkdir -p "$WORK_DIR"
    {
        echo "# agsbx-sh configuration"
        for v in "${ALL_PROTO_VARS[@]}" uuid reym vl_enc vm_tls cert_mode cdnym cdnip1 cdnip2 \
                 argo_mode argo_type agn agk agqc warp warp_domains ippz name hyjpt \
                 sub_enabled sub_port sub_token tg_token tg_id; do
            printf '%s=%q\n' "$v" "${!v}"
        done
    } > "$CONF_FILE"
}

any_proto_enabled() {
    local v
    for v in "${ALL_PROTO_VARS[@]}"; do
        [ -n "${!v}" ] && return 0
    done
    return 1
}

any_xray_enabled() {
    local v
    for v in "${XRAY_PROTO_VARS[@]}"; do
        [ -n "${!v}" ] && return 0
    done
    return 1
}

any_sb_enabled() {
    local v
    for v in "${SB_PROTO_VARS[@]}"; do
        [ -n "${!v}" ] && return 0
    done
    return 1
}

ensure_proto_port() {
    local var="$1" val="${2:-}"
    if valid_port "$val"; then
        eval "$var=\"$val\""
    elif valid_port "${!var}"; then
        : # keep existing port
    else
        eval "$var=\"$(random_port)\""
    fi
}

apply_preset() {
    local p="$1" v
    case "$p" in
        all)
            for v in "${ALL_PROTO_VARS[@]}"; do
                if [ "$v" = "nvpt" ]; then
                    if find_acme_cert >/dev/null 2>&1; then
                        ensure_proto_port "$v"
                    else
                        nvpt=""
                    fi
                else
                    ensure_proto_port "$v"
                fi
            done
            vm_tls="false"
            [ -z "$argo_mode" ] && argo_mode="vxpt"
            ;;
        rec)
            for v in "${ALL_PROTO_VARS[@]}"; do eval "$v=''"; done
            for v in vlpt xhpt xcpt vxpt vmpt hypt tupt anpt arpt; do
                ensure_proto_port "$v"
            done
            vm_tls="false"
            [ -z "$argo_mode" ] && argo_mode="vxpt"
            ;;
        yg5)
            for v in "${ALL_PROTO_VARS[@]}"; do eval "$v=''"; done
            for v in vlpt vmpt hypt tupt anpt; do
                ensure_proto_port "$v"
            done
            ;;
    esac
}

capture_env_overrides() {
    ENV_HAS_ACTION=0
    local v
    for v in "${ALL_PROTO_VARS[@]}"; do
        if [ -n "${!v+x}" ]; then
            ENV_HAS_ACTION=1
            if [ "${!v}" = "off" ] || [ "${!v}" = "no" ]; then
                eval "$v=''"
            else
                ensure_proto_port "$v" "${!v}"
            fi
        fi
    done

    if [ -n "${preset+x}" ] && [ -n "$preset" ]; then
        ENV_HAS_ACTION=1
        apply_preset "$preset"
    fi

    [ -n "${reym+x}" ] && [ -n "$reym" ] && reym="$reym"
    [ -n "${vl_enc+x}" ] && vl_enc="$vl_enc"
    [ -n "${vm_tls+x}" ] && vm_tls="$vm_tls"
    [ -n "${alns+x}" ] && [ -n "$alns" ] && cert_mode="acme"
    [ -n "${cdnym+x}" ] && cdnym="$cdnym"
    [ -n "${name+x}" ] && name="$name"
    [ -n "${ippz+x}" ] && [ -n "$ippz" ] && ippz="$ippz"
    [ -n "${hyjpt+x}" ] && hyjpt="$hyjpt"
    [ -n "${warp_domains+x}" ] && warp_domains="$warp_domains"
    [ -n "${agqc+x}" ] && agqc="$agqc"

    if [ -n "${cfip+x}" ] && [ -n "$cfip" ]; then
        set -- $cfip
        [ -n "$1" ] && cdnip1="$1"
        [ -n "$2" ] && cdnip2="$2"
    fi

    if [ -n "${argo+x}" ]; then
        ENV_HAS_ACTION=1
        case "$argo" in
            vmpt|vwpt|vxpt) argo_mode="$argo" ;;
            off|none|'')    argo_mode="" ;;
            *)              argo_mode="vmpt" ;;
        esac
    fi
    if [ -n "${agn+x}" ] && [ -n "${agk+x}" ] && [ -n "$agn" ] && [ -n "$agk" ]; then
        argo_type="fixed"
    fi

    if [ -n "${warp+x}" ]; then
        ENV_HAS_ACTION=1
        [ -z "$warp" ] && warp="sx"
    fi

    if [ -n "${sub+x}" ] && [ -n "$sub" ]; then
        sub_enabled="true"
        [ -n "${subid+x}" ] && [ -n "$subid" ] && sub_token="$subid"
        [ -n "${subpt+x}" ] && valid_port "$subpt" && sub_port="$subpt"
    fi
}

# ---------- Dependencies & Core Binaries ----------
install_deps() {
    [ -f "$WORK_DIR/.deps_ok" ] && return 0
    if ! is_root; then
        mkdir -p "$WORK_DIR"
        touch "$WORK_DIR/.deps_ok"
        return 0
    fi
    echo "正在检查并安装必要依赖，请稍等..."
    if has_cmd apk; then
        apk update >/dev/null 2>&1
        apk add --no-cache bash curl wget openssl ca-certificates tar unzip busybox-extras gcompat libc6-compat iptables ip6tables jq >/dev/null 2>&1
    elif has_cmd apt-get; then
        apt-get update >/dev/null 2>&1
        printf 'iptables-persistent iptables-persistent/autosave_v4 boolean true\niptables-persistent iptables-persistent/autosave_v6 boolean true\n' | debconf-set-selections 2>/dev/null || true
        apt-get install -y curl wget openssl ca-certificates tar unzip busybox coreutils util-linux iptables iptables-persistent cron jq >/dev/null 2>&1
    elif has_cmd dnf; then
        dnf install -y curl wget openssl ca-certificates tar unzip iptables jq cronie >/dev/null 2>&1
    elif has_cmd yum; then
        yum install -y curl wget openssl ca-certificates tar unzip iptables jq cronie >/dev/null 2>&1
    fi
    mkdir -p "$WORK_DIR"
    touch "$WORK_DIR/.deps_ok"
}

up_xray() {
    local asset="Xray-linux-64.zip"
    [ "$CPU" = "arm64" ] && asset="Xray-linux-arm64-v8a.zip"
    local url="https://github.com/XTLS/Xray-core/releases/latest/download/$asset"
    local tmp_dir="$WORK_DIR/.tmp_xray"
    local out="$WORK_DIR/xray"
    rm -rf "$tmp_dir"
    mkdir -p "$tmp_dir"
    blue "从 XTLS/Xray-core 官方仓库下载/更新 Xray 内核 ($CPU)..."
    http_download "$url" "$tmp_dir/xray.zip" || { rm -rf "$tmp_dir"; red "Xray 内核下载失败"; return 1; }
    if has_cmd unzip; then
        unzip -oq "$tmp_dir/xray.zip" xray -d "$tmp_dir" >/dev/null 2>&1
    elif has_cmd busybox; then
        busybox unzip -oq "$tmp_dir/xray.zip" xray -d "$tmp_dir" >/dev/null 2>&1
    elif has_cmd python3; then
        python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); z.extract('xray', sys.argv[2])" "$tmp_dir/xray.zip" "$tmp_dir" 2>/dev/null
    else
        rm -rf "$tmp_dir"
        red "缺少 unzip 或 python3，无法解压 xray.zip"
        return 1
    fi
    if [ ! -s "$tmp_dir/xray" ]; then
        rm -rf "$tmp_dir"
        red "Xray 解压失败"
        return 1
    fi
    mv -f "$tmp_dir/xray" "$out"
    rm -rf "$tmp_dir"
    chmod +x "$out"
    local ver
    ver="$("$out" version 2>/dev/null | awk '/^Xray/{print $2}')"
    green "Xray 内核已就绪：$ver"
}

up_singbox() {
    local sb_ver=""
    if has_cmd curl; then
        sb_ver="$(curl -sI --connect-timeout 5 -m 10 https://github.com/SagerNet/sing-box/releases/latest 2>/dev/null | grep -i '^location:' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
    elif has_cmd wget; then
        sb_ver="$(timeout 10 wget --spider -S https://github.com/SagerNet/sing-box/releases/latest 2>&1 | grep -i 'Location:' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
    fi
    [ -z "$sb_ver" ] && sb_ver="$(http_get "https://api.github.com/repos/SagerNet/sing-box/releases/latest" 5 | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"v[^"]+"' | head -n1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')"
    if [ -z "$sb_ver" ]; then
        red "获取 Sing-box 最新版本号失败"
        return 1
    fi
    local pkg="sing-box-${sb_ver}-linux-${CPU}"
    local url="https://github.com/SagerNet/sing-box/releases/download/v${sb_ver}/${pkg}.tar.gz"
    local tmp_dir="$WORK_DIR/.tmp_sb"
    local out="$WORK_DIR/sing-box"
    rm -rf "$tmp_dir"
    mkdir -p "$tmp_dir"
    blue "从 SagerNet/sing-box 官方仓库下载/更新 Sing-box 内核 v${sb_ver} ($CPU)..."
    http_download "$url" "$tmp_dir/sb.tar.gz" || { rm -rf "$tmp_dir"; red "Sing-box 内核下载失败"; return 1; }
    tar -xzf "$tmp_dir/sb.tar.gz" -C "$tmp_dir" >/dev/null 2>&1 || { rm -rf "$tmp_dir"; red "Sing-box 解压失败"; return 1; }
    if [ ! -s "$tmp_dir/$pkg/sing-box" ]; then
        rm -rf "$tmp_dir"
        red "Sing-box 二进制文件未找到"
        return 1
    fi
    mv -f "$tmp_dir/$pkg/sing-box" "$out"
    rm -rf "$tmp_dir"
    chmod +x "$out"
    local ver
    ver="$("$out" version 2>/dev/null | awk '/version/{print $NF}')"
    green "Sing-box 内核已就绪：$ver"
}

up_cloudflared() {
    local url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$CPU"
    local out="$WORK_DIR/cloudflared"
    blue "下载/更新 Cloudflared 内核 ($CPU)..."
    http_download "$url" "$out" || { red "Cloudflared 内核下载失败"; return 1; }
    chmod +x "$out"
    local ver
    ver="$("$out" version 2>/dev/null | awk '{print $3}')"
    green "Cloudflared 内核已就绪：$ver"
}

ensure_cores() {
    mkdir -p "$WORK_DIR"
    if any_xray_enabled && [ ! -x "$WORK_DIR/xray" ]; then
        up_xray || return 1
    fi
    if any_sb_enabled && [ ! -x "$WORK_DIR/sing-box" ]; then
        up_singbox || return 1
    fi
    if [ -n "$argo_mode" ] && [ ! -x "$WORK_DIR/cloudflared" ]; then
        up_cloudflared || return 1
    fi
}

# ---------- Certificates & Keys ----------
find_acme_cert() {
    if [ -s "$WORK_DIR/acme/private.key" ] && [ -s "$WORK_DIR/acme/cert.crt" ]; then
        echo "$WORK_DIR/acme/cert.crt|$WORK_DIR/acme/private.key|$WORK_DIR/acme/ca.log"
        return 0
    elif [ -s "/root/ygkkkca/private.key" ] && [ -s "/root/ygkkkca/cert.crt" ]; then
        echo "/root/ygkkkca/cert.crt|/root/ygkkkca/private.key|/root/ygkkkca/ca.log"
        return 0
    fi
    return 1
}

resolve_cert_paths() {
    if [ "$cert_mode" = "acme" ] && find_acme_cert >/dev/null 2>&1; then
        local info
        info="$(find_acme_cert)"
        CERT_FILE="${info%%|*}"
        local rest="${info#*|}"
        KEY_FILE="${rest%%|*}"
        CA_LOG="${rest#*|}"
        CERT_IS_ACME="true"
    else
        CERT_FILE="$WORK_DIR/cert.crt"
        KEY_FILE="$WORK_DIR/private.key"
        CA_LOG=""
        CERT_IS_ACME="false"
    fi
}

ensure_credentials() {
    mkdir -p "$WORK_DIR/xrk" "$WORK_DIR/sbk"

    if [ -z "$uuid" ]; then
        if [ -x "$WORK_DIR/sing-box" ]; then
            uuid="$("$WORK_DIR/sing-box" generate uuid 2>/dev/null)"
        elif [ -x "$WORK_DIR/xray" ]; then
            uuid="$("$WORK_DIR/xray" uuid 2>/dev/null)"
        elif [ -r /proc/sys/kernel/random/uuid ]; then
            uuid="$(cat /proc/sys/kernel/random/uuid)"
        else
            uuid="$(openssl rand -hex 16 | sed -E 's/(.{8})(.{4})(.{4})(.{4})(.{12})/\1-\2-\3-\4-\5/')"
        fi
    fi

    # Self-signed certificate
    if [ ! -s "$WORK_DIR/private.key" ] || [ ! -s "$WORK_DIR/cert.crt" ] || [ ! -s "$WORK_DIR/SHA256.txt" ]; then
        if has_cmd openssl; then
            openssl ecparam -genkey -name prime256v1 -out "$WORK_DIR/private.key" >/dev/null 2>&1
            openssl req -new -x509 -days 36500 -key "$WORK_DIR/private.key" -out "$WORK_DIR/cert.crt" -subj "/CN=www.bing.com" >/dev/null 2>&1
            openssl x509 -in "$WORK_DIR/cert.crt" -outform DER 2>/dev/null | sha256sum | awk '{print $1}' > "$WORK_DIR/SHA256.txt"
        fi
    fi

    # Xray Reality + VLESS encryption keys
    if [ -x "$WORK_DIR/xray" ]; then
        if [ ! -s "$WORK_DIR/xrk/private_key" ]; then
            local kp
            kp="$("$WORK_DIR/xray" x25519 2>/dev/null)"
            echo "$kp" | awk -F':' '/PrivateKey|Private key/ {print $2}' | xargs > "$WORK_DIR/xrk/private_key"
            echo "$kp" | awk -F':' '/Password|Public key/ {print $2}' | xargs > "$WORK_DIR/xrk/public_key"
            date +%s%N | sha256sum | cut -c 1-8 > "$WORK_DIR/xrk/short_id"
        fi
        if [ ! -s "$WORK_DIR/xrk/dekey" ]; then
            local vk
            vk="$("$WORK_DIR/xray" vlessenc 2>/dev/null)"
            echo "$vk" | grep '"decryption":' | sed -n '2p' | cut -d' ' -f2- | tr -d '",' > "$WORK_DIR/xrk/dekey"
            echo "$vk" | grep '"encryption":' | sed -n '2p' | cut -d' ' -f2- | tr -d '",' > "$WORK_DIR/xrk/enkey"
        fi
    fi

    # Sing-box Reality + SS2022 keys
    if [ -x "$WORK_DIR/sing-box" ]; then
        if [ ! -s "$WORK_DIR/sbk/private_key" ]; then
            local skp
            skp="$("$WORK_DIR/sing-box" generate reality-keypair 2>/dev/null)"
            echo "$skp" | awk '/PrivateKey/ {print $2}' | tr -d '"' > "$WORK_DIR/sbk/private_key"
            echo "$skp" | awk '/PublicKey/ {print $2}' | tr -d '"' > "$WORK_DIR/sbk/public_key"
            "$WORK_DIR/sing-box" generate rand --hex 4 > "$WORK_DIR/sbk/short_id"
        fi
        if [ ! -s "$WORK_DIR/sskey" ]; then
            "$WORK_DIR/sing-box" generate rand 16 --base64 > "$WORK_DIR/sskey"
        fi
    fi
}

# ---------- Network & WARP ----------
detect_ips() {
    V4=""
    V6=""
    V4_LOC=""
    V6_LOC=""
    if has_cmd curl; then
        V4="$(curl -s4m4 -k "$IP_QUERY_URL" 2>/dev/null | tr -d '[:space:]')"
        V6="$(curl -s6m4 -k "$IP_QUERY_URL" 2>/dev/null | tr -d '[:space:]')"
    elif has_cmd wget; then
        V4="$(timeout 4 wget -4 --tries=2 -qO- "$IP_QUERY_URL" 2>/dev/null | tr -d '[:space:]')"
        V6="$(timeout 4 wget -6 --tries=2 -qO- "$IP_QUERY_URL" 2>/dev/null | tr -d '[:space:]')"
    fi
    # Basic sanity check
    echo "$V4" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || V4=""
    echo "$V6" | grep -q ':' || V6=""

    if [ -n "$V4" ]; then
        V4_LOC="$(http_get "https://ip.fm" 3 | grep -oE 'Location: [^<]+' | head -n1 | sed 's/Location: //')"
    fi
    if [ -n "$V6" ]; then
        V6_LOC="$(curl -s6m3 -k https://ip.fm 2>/dev/null | sed -n 's/.*Location: //p' | head -n1)"
    fi

    if [ "$ippz" = "4" ] && [ -n "$V4" ]; then
        SERVER_IP="$V4"
    elif [ "$ippz" = "6" ] && [ -n "$V6" ]; then
        SERVER_IP="[$V6]"
    elif [ -n "$V4" ]; then
        SERVER_IP="$V4"
    elif [ -n "$V6" ]; then
        SERVER_IP="[$V6]"
    else
        SERVER_IP="127.0.0.1"
    fi
    echo "$SERVER_IP" > "$WORK_DIR/server_ip.log"
}

register_warp_account() {
    local force="${1:-0}"
    if [ "$force" -eq 0 ] && [ -s "$WORK_DIR/warp.conf" ]; then
        # shellcheck disable=SC1090
        source "$WORK_DIR/warp.conf"
        return 0
    fi

    local warp_resp=""
    warp_resp="$(http_get "https://warp.xijp.eu.org" 4)"
    if [ -n "$warp_resp" ] && ! printf '%s' "$warp_resp" | grep -qi html; then
        WARP_PVK="$(echo "$warp_resp" | awk -F'：' '/Private_key/{print $2}' | xargs)"
        WARP_V6="$(echo "$warp_resp" | awk -F'：' '/IPV6/{print $2}' | xargs)"
        WARP_RES="$(echo "$warp_resp" | awk -F'：' '/reserved/{print $2}' | xargs)"
    fi

    if [ -z "$WARP_PVK" ] || [ -z "$WARP_V6" ] || [ -z "$WARP_RES" ]; then
        WARP_V6="2606:4700:110:8d8d:1845:c39f:2dd5:a03a"
        WARP_PVK="52cuYFgCJXp0LAq7+nWJIbCXXgU9eGggOc+Hlfz5u6A="
        WARP_RES="[215, 69, 233]"
    fi

    {
        printf 'WARP_PVK=%q\n' "$WARP_PVK"
        printf 'WARP_V6=%q\n' "$WARP_V6"
        printf 'WARP_RES=%q\n' "$WARP_RES"
    } > "$WORK_DIR/warp.conf"
}

compute_warp_routing() {
    register_warp_account 0
    detect_ips

    if [ -n "$V6" ]; then
        SB_WARP_END="2606:4700:d0::a29f:c001"
        XR_WARP_END="[2606:4700:d0::a29f:c001]"
    else
        SB_WARP_END="162.159.192.1"
        XR_WARP_END="162.159.192.1"
    fi

    S1_OUT="direct"; S2_OUT="direct"; X1_OUT="direct"; X2_OUT="direct"
    X_IP_CIDR='"::/0", "0.0.0.0/0"'
    S_IP_CIDR='"::/0", "0.0.0.0/0"'

    if ! echo "$V6" | grep -q '^2a09' && ! echo "$V4" | grep -q '^104.28'; then
        case "$warp" in
            off|none) ;;
            ""|sx|xs)  S1_OUT="warp-out"; S2_OUT="warp-out"; X1_OUT="warp-out"; X2_OUT="warp-out" ;;
            s)         S1_OUT="warp-out"; S2_OUT="warp-out" ;;
            s4)        S1_OUT="warp-out"; S_IP_CIDR='"0.0.0.0/0"' ;;
            s6)        S1_OUT="warp-out"; S_IP_CIDR='"::/0"' ;;
            x)         X1_OUT="warp-out"; X2_OUT="warp-out" ;;
            x4)        X1_OUT="warp-out"; X_IP_CIDR='"0.0.0.0/0"' ;;
            x6)        X1_OUT="warp-out"; X_IP_CIDR='"::/0"' ;;
            s4x4|x4s4) S1_OUT="warp-out"; X1_OUT="warp-out"; S_IP_CIDR='"0.0.0.0/0"'; X_IP_CIDR='"0.0.0.0/0"' ;;
            s4x6|x6s4) S1_OUT="warp-out"; X1_OUT="warp-out"; S_IP_CIDR='"0.0.0.0/0"'; X_IP_CIDR='"::/0"' ;;
            s6x4|x4s6) S1_OUT="warp-out"; X1_OUT="warp-out"; S_IP_CIDR='"::/0"'; X_IP_CIDR='"0.0.0.0/0"' ;;
            s6x6|x6s6) S1_OUT="warp-out"; X1_OUT="warp-out"; S_IP_CIDR='"::/0"'; X_IP_CIDR='"::/0"' ;;
            sx4|x4s)   S1_OUT="warp-out"; S2_OUT="warp-out"; X1_OUT="warp-out"; X_IP_CIDR='"0.0.0.0/0"' ;;
            sx6|x6s)   S1_OUT="warp-out"; S2_OUT="warp-out"; X1_OUT="warp-out"; X_IP_CIDR='"::/0"' ;;
            xs4|s4x)   S1_OUT="warp-out"; X1_OUT="warp-out"; X2_OUT="warp-out"; S_IP_CIDR='"0.0.0.0/0"' ;;
            xs6|s6x)   S1_OUT="warp-out"; X1_OUT="warp-out"; X2_OUT="warp-out"; S_IP_CIDR='"::/0"' ;;
        esac
    fi

    case "$warp" in
        *x4*) WXRYX="ForceIPv4" ;;
        *x6*) WXRYX="ForceIPv6" ;;
        *)    WXRYX="ForceIPv6v4" ;;
    esac

    if [ -n "$V4" ] && [ -n "$V6" ]; then
        case "$warp" in *s4*) SBYX="prefer_ipv4" ;; *) SBYX="prefer_ipv6" ;; esac
        case "$warp" in *x4*) XRYX="ForceIPv4v6" ;; *) XRYX="ForceIPv6v4" ;; esac
    elif [ -n "$V4" ]; then
        case "$warp" in *s4*|x) SBYX="ipv4_only" ;; *) SBYX="prefer_ipv6" ;; esac
        case "$warp" in *x4*) XRYX="ForceIPv4" ;; *x*) XRYX="ForceIPv6v4" ;; *) XRYX="ForceIPv4v6" ;; esac
    else
        case "$warp" in *s6*|x) SBYX="ipv6_only" ;; *) SBYX="prefer_ipv4" ;; esac
        case "$warp" in *x6*) XRYX="ForceIPv6" ;; *x*) XRYX="ForceIPv4v6" ;; *) XRYX="ForceIPv6v4" ;; esac
    fi
}

# ---------- JSON Server Config Builders ----------
build_xray_config() {
    if ! any_xray_enabled; then
        rm -f "$WORK_DIR/xr.json"
        return 0
    fi

    resolve_cert_paths
    local priv_x short_x dekey_val="none"
    priv_x="$(cat "$WORK_DIR/xrk/private_key" 2>/dev/null)"
    short_x="$(cat "$WORK_DIR/xrk/short_id" 2>/dev/null)"
    if [ "$vl_enc" = "true" ] && [ -s "$WORK_DIR/xrk/dekey" ]; then
        dekey_val="$(cat "$WORK_DIR/xrk/dekey")"
    fi

    local inbounds=()
    if valid_port "$xhpt"; then
        inbounds+=("$(cat <<EOF
    {
      "tag": "xhttp-reality",
      "listen": "::",
      "port": $xhpt,
      "protocol": "vless",
      "settings": {
        "clients": [{"id": "$uuid", "flow": "xtls-rprx-vision"}],
        "decryption": "$dekey_val"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "reality",
        "realitySettings": {
          "fingerprint": "chrome",
          "target": "${reym}:443",
          "serverNames": ["$reym"],
          "privateKey": "$priv_x",
          "shortIds": ["$short_x"]
        },
        "xhttpSettings": {"host": "", "path": "${uuid}-xh", "mode": "auto"}
      },
      "sniffing": {"enabled": true, "destOverride": ["http", "tls", "quic"], "metadataOnly": false}
    }
EOF
)")
    fi

    if valid_port "$vxpt"; then
        inbounds+=("$(cat <<EOF
    {
      "tag": "vless-xhttp",
      "listen": "::",
      "port": $vxpt,
      "protocol": "vless",
      "settings": {
        "clients": [{"id": "$uuid", "flow": "xtls-rprx-vision"}],
        "decryption": "$dekey_val"
      },
      "streamSettings": {
        "network": "xhttp",
        "xhttpSettings": {"host": "", "path": "${uuid}-vx", "mode": "auto"}
      },
      "sniffing": {"enabled": true, "destOverride": ["http", "tls", "quic"], "metadataOnly": false}
    }
EOF
)")
    fi

    if valid_port "$xupt"; then
        inbounds+=("$(cat <<EOF
    {
      "tag": "xhttp-h3",
      "listen": "::",
      "port": $xupt,
      "protocol": "vless",
      "settings": {
        "clients": [{"id": "$uuid", "flow": ""}],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "tls",
        "xhttpSettings": {"mode": "auto", "path": "${uuid}-xu"},
        "tlsSettings": {
          "alpn": ["h3"],
          "certificates": [{"certificateFile": "$CERT_FILE", "keyFile": "$KEY_FILE"}]
        }
      },
      "sniffing": {"enabled": true, "destOverride": ["http", "tls", "quic"], "metadataOnly": false}
    }
EOF
)")
    fi

    if valid_port "$xcpt"; then
        inbounds+=("$(cat <<EOF
    {
      "tag": "xhttp-h23",
      "listen": "::",
      "port": $xcpt,
      "protocol": "vless",
      "settings": {
        "clients": [{"id": "$uuid", "flow": ""}],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "tls",
        "xhttpSettings": {"mode": "auto", "path": "${uuid}-xc"},
        "tlsSettings": {
          "alpn": ["h2", "http/1.1"],
          "certificates": [{"certificateFile": "$CERT_FILE", "keyFile": "$KEY_FILE"}]
        }
      },
      "sniffing": {"enabled": true, "destOverride": ["http", "tls", "quic"], "metadataOnly": false}
    }
EOF
)")
    fi

    if valid_port "$vwpt"; then
        inbounds+=("$(cat <<EOF
    {
      "tag": "vless-ws",
      "listen": "::",
      "port": $vwpt,
      "protocol": "vless",
      "settings": {
        "clients": [{"id": "$uuid", "flow": "xtls-rprx-vision"}],
        "decryption": "$dekey_val"
      },
      "streamSettings": {
        "network": "ws",
        "wsSettings": {"path": "${uuid}-vw"}
      },
      "sniffing": {"enabled": true, "destOverride": ["http", "tls", "quic"], "metadataOnly": false}
    }
EOF
)")
    fi

    if valid_port "$vlpt"; then
        inbounds+=("$(cat <<EOF
    {
      "tag": "reality-vision",
      "listen": "::",
      "port": $vlpt,
      "protocol": "vless",
      "settings": {
        "clients": [{"id": "$uuid", "flow": "xtls-rprx-vision"}],
        "decryption": "$dekey_val"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "fingerprint": "chrome",
          "dest": "${reym}:443",
          "serverNames": ["$reym"],
          "privateKey": "$priv_x",
          "shortIds": ["$short_x"]
        }
      },
      "sniffing": {"enabled": true, "destOverride": ["http", "tls", "quic"], "metadataOnly": false}
    }
EOF
)")
    fi

    local domain_rule=""
    if [ -n "$warp_domains" ]; then
        local d_items=() d
        for d in $warp_domains; do
            d_items+=("\"domain:$d\"")
        done
        local d_list
        d_list="$(join_array ", " "${d_items[@]}")"
        domain_rule="{\"type\": \"field\", \"domain\": [$d_list], \"outboundTag\": \"warp-out\"},"
    fi

    local inbounds_json
    inbounds_json="$(join_array $',\n' "${inbounds[@]}")"

    cat > "$WORK_DIR/xr.json" <<EOF
{
  "log": {"loglevel": "warning"},
  "inbounds": [
$inbounds_json
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct",
      "streamSettings": {"sockopt": {"domainStrategy": "$XRYX"}}
    },
    {
      "tag": "x-warp-out",
      "protocol": "wireguard",
      "settings": {
        "secretKey": "$WARP_PVK",
        "address": ["172.16.0.2/32", "$WARP_V6/128"],
        "peers": [{
          "publicKey": "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
          "allowedIPs": ["0.0.0.0/0", "::/0"],
          "endpoint": "$XR_WARP_END:2408"
        }],
        "noKernelTun": true,
        "reserved": $WARP_RES
      }
    },
    {
      "tag": "warp-out",
      "protocol": "freedom",
      "streamSettings": {"sockopt": {"domainStrategy": "$WXRYX", "dialerProxy": "x-warp-out"}}
    }
  ],
  "routing": {
    "domainStrategy": "IPOnDemand",
    "rules": [
      $domain_rule
      {"type": "field", "ip": [$X_IP_CIDR], "network": "tcp,udp", "outboundTag": "$X1_OUT"},
      {"type": "field", "network": "tcp,udp", "outboundTag": "$X2_OUT"}
    ]
  }
}
EOF
}

build_singbox_config() {
    if ! any_sb_enabled; then
        rm -f "$WORK_DIR/sb.json"
        return 0
    fi

    resolve_cert_paths
    local priv_s short_s sskey
    priv_s="$(cat "$WORK_DIR/sbk/private_key" 2>/dev/null)"
    short_s="$(cat "$WORK_DIR/sbk/short_id" 2>/dev/null)"
    sskey="$(cat "$WORK_DIR/sskey" 2>/dev/null)"

    local inbounds=()
    if valid_port "$nvpt"; then
        if find_acme_cert >/dev/null 2>&1; then
            local acme_info acme_cert acme_key
            acme_info="$(find_acme_cert)"
            acme_cert="${acme_info%%|*}"
            acme_key="${acme_info#*|}"
            acme_key="${acme_key%%|*}"
            inbounds+=("$(cat <<EOF
    {
      "type": "naive",
      "tag": "naive-sb",
      "listen": "::",
      "listen_port": $nvpt,
      "users": [{"username": "$uuid", "password": "$uuid"}],
      "tls": {"enabled": true, "certificate_path": "$acme_cert", "key_path": "$acme_key"}
    }
EOF
)")
        else
            yellow "提示：NaiveProxy 需要 ACME 域名/IP 证书，当前未检测到证书，本次跳过生成 naive-sb 入站。"
        fi
    fi

    if valid_port "$tupt"; then
        inbounds+=("$(cat <<EOF
    {
      "type": "tuic",
      "tag": "tuic5-sb",
      "listen": "::",
      "listen_port": $tupt,
      "users": [{"uuid": "$uuid", "password": "$uuid"}],
      "congestion_control": "bbr",
      "tls": {"enabled": true, "alpn": ["h3"], "certificate_path": "$CERT_FILE", "key_path": "$KEY_FILE"}
    }
EOF
)")
    fi

    if valid_port "$anpt"; then
        inbounds+=("$(cat <<EOF
    {
      "type": "anytls",
      "tag": "anytls-sb",
      "listen": "::",
      "listen_port": $anpt,
      "users": [{"password": "$uuid"}],
      "padding_scheme": [],
      "tls": {"enabled": true, "certificate_path": "$CERT_FILE", "key_path": "$KEY_FILE"}
    }
EOF
)")
    fi

    if valid_port "$arpt"; then
        inbounds+=("$(cat <<EOF
    {
      "type": "anytls",
      "tag": "anyreality-sb",
      "listen": "::",
      "listen_port": $arpt,
      "users": [{"password": "$uuid"}],
      "padding_scheme": [],
      "tls": {
        "enabled": true,
        "server_name": "$reym",
        "reality": {
          "enabled": true,
          "handshake": {"server": "$reym", "server_port": 443},
          "private_key": "$priv_s",
          "short_id": ["$short_s"]
        }
      }
    }
EOF
)")
    fi

    if valid_port "$sspt"; then
        inbounds+=("$(cat <<EOF
    {
      "type": "shadowsocks",
      "tag": "ss-2022",
      "listen": "::",
      "listen_port": $sspt,
      "method": "2022-blake3-aes-128-gcm",
      "password": "$sskey"
    }
EOF
)")
    fi

    if valid_port "$snpt"; then
        inbounds+=("$(cat <<EOF
    {
      "type": "snell",
      "tag": "snellv",
      "listen": "::",
      "listen_port": $snpt,
      "version": 6,
      "psk": "$uuid",
      "mode": "default"
    }
EOF
)")
    fi

    if valid_port "$hypt"; then
        inbounds+=("$(cat <<EOF
    {
      "type": "hysteria2",
      "tag": "hy2-sb",
      "listen": "::",
      "listen_port": $hypt,
      "users": [{"password": "$uuid"}],
      "ignore_client_bandwidth": false,
      "tls": {"enabled": true, "alpn": ["h3"], "certificate_path": "$CERT_FILE", "key_path": "$KEY_FILE"}
    }
EOF
)")
    fi

    if valid_port "$vmpt"; then
        local vm_tls_block='"tls": {"enabled": false}'
        if [ "$vm_tls" = "true" ] && [ "$argo_mode" != "vmpt" ]; then
            local vm_sni="www.bing.com"
            [ "$CERT_IS_ACME" = "true" ] && [ -s "$CA_LOG" ] && vm_sni="$(cat "$CA_LOG")"
            vm_tls_block="\"tls\": {\"enabled\": true, \"server_name\": \"$vm_sni\", \"certificate_path\": \"$CERT_FILE\", \"key_path\": \"$KEY_FILE\"}"
        fi
        inbounds+=("$(cat <<EOF
    {
      "type": "vmess",
      "tag": "vmess-sb",
      "listen": "::",
      "listen_port": $vmpt,
      "users": [{"uuid": "$uuid", "alterId": 0}],
      "transport": {
        "type": "ws",
        "path": "${uuid}-vm",
        "max_early_data": 2048,
        "early_data_header_name": "Sec-WebSocket-Protocol"
      },
      $vm_tls_block
    }
EOF
)")
    fi

    if valid_port "$sopt"; then
        inbounds+=("$(cat <<EOF
    {
      "type": "socks",
      "tag": "socks5-sb",
      "listen": "::",
      "listen_port": $sopt,
      "users": [{"username": "$uuid", "password": "$uuid"}]
    }
EOF
)")
    fi

    if [ "${#inbounds[@]}" -eq 0 ]; then
        rm -f "$WORK_DIR/sb.json"
        return 0
    fi

    local domain_rule=""
    if [ -n "$warp_domains" ]; then
        local d_items=() d
        for d in $warp_domains; do
            d_items+=("\"$d\"")
        done
        local d_list
        d_list="$(join_array ", " "${d_items[@]}")"
        domain_rule="{\"domain_suffix\": [$d_list], \"outbound\": \"warp-out\"},"
    fi

    local inbounds_json
    inbounds_json="$(join_array $',\n' "${inbounds[@]}")"

    cat > "$WORK_DIR/sb.json" <<EOF
{
  "log": {"disabled": false, "level": "info", "timestamp": true},
  "inbounds": [
$inbounds_json
  ],
  "outbounds": [
    {"type": "direct", "tag": "direct"}
  ],
  "endpoints": [
    {
      "type": "wireguard",
      "tag": "warp-out",
      "address": ["172.16.0.2/32", "$WARP_V6/128"],
      "private_key": "$WARP_PVK",
      "peers": [
        {
          "address": "$SB_WARP_END",
          "port": 2408,
          "public_key": "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
          "allowed_ips": ["0.0.0.0/0", "::/0"],
          "reserved": $WARP_RES
        }
      ]
    }
  ],
  "route": {
    "rules": [
      {"action": "sniff"},
      {"action": "resolve", "strategy": "$SBYX"},
      $domain_rule
      {"ip_cidr": [$S_IP_CIDR], "outbound": "$S1_OUT"}
    ],
    "final": "$S2_OUT"
  }
}
EOF
}

validate_json_files() {
    local f
    for f in "$WORK_DIR/xr.json" "$WORK_DIR/sb.json"; do
        [ -f "$f" ] || continue
        if has_cmd jq; then
            jq empty "$f" >/dev/null 2>&1 || { red "JSON 配置校验失败: $f"; return 1; }
        elif has_cmd python3; then
            python3 -m json.tool "$f" >/dev/null 2>&1 || { red "JSON 配置校验失败: $f"; return 1; }
        fi
    done
}

# ---------- Service Lifecycle (systemd / OpenRC / nohup) ----------
proc_running() {
    local pattern="$1"
    pgrep -f "$pattern" >/dev/null 2>&1
}

stop_proc() {
    local svc="$1" pattern="$2"
    if [ "$INIT_SYS" = "systemd" ]; then
        systemctl stop "$svc" >/dev/null 2>&1
        systemctl disable "$svc" >/dev/null 2>&1
    elif [ "$INIT_SYS" = "openrc" ]; then
        rc-service "$svc" stop >/dev/null 2>&1
        rc-update del "$svc" default >/dev/null 2>&1
    fi
    local pids
    pids="$(pgrep -f "$pattern" 2>/dev/null)"
    [ -n "$pids" ] && kill -15 $pids >/dev/null 2>&1
}

start_service_unit() {
    local svc="$1" bin="$2" args="$3" logfile="${4:-/dev/null}"
    stop_proc "$svc" "$bin"
    sleep 0.5
    if [ "$INIT_SYS" = "systemd" ]; then
        cat > "/etc/systemd/system/${svc}.service" <<EOF
[Unit]
Description=$svc service
After=network.target
[Service]
Type=simple
NoNewPrivileges=yes
TimeoutStartSec=0
ExecStart=$bin $args
Restart=on-failure
RestartSec=5s
StandardOutput=journal
StandardError=journal
[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload >/dev/null 2>&1
        systemctl enable "$svc" >/dev/null 2>&1
        systemctl start "$svc" >/dev/null 2>&1
    elif [ "$INIT_SYS" = "openrc" ]; then
        cat > "/etc/init.d/${svc}" <<EOF
#!/sbin/openrc-run
description="$svc service"
command="$bin"
command_args="$args"
command_background="yes"
pidfile="/run/${svc}.pid"
depend() {
    need net
}
EOF
        chmod +x "/etc/init.d/${svc}"
        rc-update add "$svc" default >/dev/null 2>&1
        rc-service "$svc" start >/dev/null 2>&1
    else
        nohup "$bin" $args > "$logfile" 2>&1 &
    fi
}

sync_crontab_nohup() {
    has_cmd crontab || return 0
    [ "$INIT_SYS" != "nohup" ] && return 0
    crontab -l 2>/dev/null > /tmp/sbx_cron.tmp || true
    sed -i '/agsbx-sh\//d' /tmp/sbx_cron.tmp
    if [ -f "$WORK_DIR/xr.json" ]; then
        echo "@reboot sleep 10 && nohup $WORK_DIR/xray run -c $WORK_DIR/xr.json >/dev/null 2>&1 &" >> /tmp/sbx_cron.tmp
    fi
    if [ -f "$WORK_DIR/sb.json" ]; then
        echo "@reboot sleep 10 && nohup $WORK_DIR/sing-box run -c $WORK_DIR/sb.json >/dev/null 2>&1 &" >> /tmp/sbx_cron.tmp
    fi
    if [ -n "$argo_mode" ] && [ -x "$WORK_DIR/cloudflared" ]; then
        local cf_proto="http2"
        [ -n "$agqc" ] && cf_proto="quic"
        if [ "$argo_type" = "fixed" ] && [ -n "$agk" ]; then
            echo "@reboot sleep 10 && nohup $WORK_DIR/cloudflared tunnel --no-autoupdate --edge-ip-version auto --protocol $cf_proto run --token $agk >/dev/null 2>&1 &" >> /tmp/sbx_cron.tmp
        else
            local aport="${!argo_mode}"
            [ -n "$aport" ] && echo "@reboot sleep 12 && nohup $WORK_DIR/cloudflared tunnel --url http://localhost:$aport --edge-ip-version auto --no-autoupdate --protocol $cf_proto > $WORK_DIR/argo.log 2>&1 &" >> /tmp/sbx_cron.tmp
        fi
    fi
    if [ "$sub_enabled" = "true" ] && valid_port "$sub_port"; then
        local httpd_bin="busybox httpd"
        has_cmd busybox-extras && httpd_bin="busybox-extras httpd"
        echo "@reboot sleep 10 && $httpd_bin -f -p $sub_port -h $WEB_DIR >/dev/null 2>&1 &" >> /tmp/sbx_cron.tmp
    fi
    crontab /tmp/sbx_cron.tmp >/dev/null 2>&1
    rm -f /tmp/sbx_cron.tmp
}

start_argo() {
    stop_proc "sbx-argo" "$WORK_DIR/cloudflared"
    rm -f "$WORK_DIR/argo.log"
    [ -z "$argo_mode" ] && return 0

    local target_port="${!argo_mode}"
    if ! valid_port "$target_port"; then
        yellow "Argo 绑定的协议 ($argo_mode) 未启用，跳过启动 Cloudflared。"
        return 0
    fi
    if [ "$argo_mode" = "vmpt" ] && [ "$vm_tls" = "true" ]; then
        yellow "提示：VMess-WS 开启了原站 TLS，Argo 将回退跳过；如需走 Argo 请关闭 VMess 原站 TLS。"
        return 0
    fi

    [ -x "$WORK_DIR/cloudflared" ] || up_cloudflared || return 1
    local cf_proto="http2"
    [ -n "$agqc" ] && cf_proto="quic"

    if [ "$argo_type" = "fixed" ] && [ -n "$agn" ] && [ -n "$agk" ]; then
        blue "启动 Argo 固定隧道 ($agn)..."
        start_service_unit "sbx-argo" "$WORK_DIR/cloudflared" "tunnel --no-autoupdate --edge-ip-version auto --protocol $cf_proto run --token $agk" "$WORK_DIR/argo.log"
    else
        blue "申请 Argo 临时隧道 (端口: $target_port, 传输: $cf_proto)..."
        nohup "$WORK_DIR/cloudflared" tunnel --url "http://localhost:$target_port" --edge-ip-version auto --no-autoupdate --protocol "$cf_proto" > "$WORK_DIR/argo.log" 2>&1 &
    fi
    sleep 12
}

apply_hy2_hopping() {
    is_root || return 0
    has_cmd iptables || return 0
    iptables -t nat -F PREROUTING >/dev/null 2>&1 || true
    ip6tables -t nat -F PREROUTING >/dev/null 2>&1 || true
    if valid_port "$hypt" && [ -n "$hyjpt" ]; then
        local item
        for item in $hyjpt; do
            iptables -t nat -A PREROUTING -p udp --dport "$item" -j DNAT --to-destination ":$hypt" >/dev/null 2>&1
            ip6tables -t nat -A PREROUTING -p udp --dport "$item" -j DNAT --to-destination ":$hypt" >/dev/null 2>&1
        done
        netfilter-persistent save >/dev/null 2>&1 || true
        if [ "$INIT_SYS" = "openrc" ]; then
            rc-service iptables save >/dev/null 2>&1 || true
            rc-service ip6tables save >/dev/null 2>&1 || true
        fi
    fi
}

setup_sub_http() {
    local pids
    pids="$(pgrep -f "httpd.*$WEB_DIR" 2>/dev/null)"
    [ -n "$pids" ] && kill -15 $pids >/dev/null 2>&1
    rm -rf "$WEB_DIR"
    [ "$sub_enabled" = "true" ] || return 0

    [ -z "$sub_token" ] && sub_token="$uuid"
    valid_port "$sub_port" || sub_port="$(random_port)"
    save_config

    mkdir -p "$WEB_DIR/$sub_token"
    ln -sf "$WORK_DIR/clmi.yaml" "$WEB_DIR/$sub_token/clmi.yaml"
    ln -sf "$WORK_DIR/sbox.json" "$WEB_DIR/$sub_token/sbox.json"
    ln -sf "$WORK_DIR/jhsub.txt" "$WEB_DIR/$sub_token/jhsub.txt"

    if has_cmd busybox-extras; then
        nohup busybox-extras httpd -f -p "$sub_port" -h "$WEB_DIR" >/dev/null 2>&1 &
    elif has_cmd busybox; then
        nohup busybox httpd -f -p "$sub_port" -h "$WEB_DIR" >/dev/null 2>&1 &
    elif has_cmd python3; then
        nohup python3 -m http.server "$sub_port" --directory "$WEB_DIR" >/dev/null 2>&1 &
    else
        yellow "未检测到 busybox 或 python3，本地 HTTP 订阅服务未启动。"
    fi
}

apply_and_restart_all() {
    install_deps
    ensure_cores || return 1
    ensure_credentials
    compute_warp_routing
    build_xray_config
    build_singbox_config
    validate_json_files || return 1
    save_config

    if [ -f "$WORK_DIR/xr.json" ]; then
        start_service_unit "sbx-xray" "$WORK_DIR/xray" "run -c $WORK_DIR/xr.json" "$WORK_DIR/xray.log"
    else
        stop_proc "sbx-xray" "$WORK_DIR/xray"
    fi

    if [ -f "$WORK_DIR/sb.json" ]; then
        start_service_unit "sbx-singbox" "$WORK_DIR/sing-box" "run -c $WORK_DIR/sb.json" "$WORK_DIR/singbox.log"
    else
        stop_proc "sbx-singbox" "$WORK_DIR/sing-box"
    fi

    start_argo
    apply_hy2_hopping
    sync_crontab_nohup
    install_shortcut
    generate_outputs
    setup_sub_http
    sync_crontab_nohup
}

install_shortcut() {
    mkdir -p "$WORK_DIR"
    local installed_script="$WORK_DIR/agsbx-sh.sh"
    if [ -f "$SELF_PATH" ] && [[ "$SELF_PATH" != /dev/fd/* ]] && [[ "$SELF_PATH" != /proc/*/fd/* ]] && [ "$SELF_PATH" != "$installed_script" ]; then
        cp -f "$SELF_PATH" "$installed_script" 2>/dev/null || true
    fi
    chmod +x "$installed_script" 2>/dev/null || true
    if is_root && [ -d /usr/local/bin ]; then
        cat > /usr/local/bin/sbx <<EOF
#!/bin/bash
exec bash "$installed_script" "\$@"
EOF
        chmod +x /usr/local/bin/sbx
    else
        mkdir -p "$HOME/bin"
        cat > "$HOME/bin/sbx" <<EOF
#!/bin/bash
exec bash "$installed_script" "\$@"
EOF
        chmod +x "$HOME/bin/sbx"
        grep -qxF 'export PATH="$HOME/bin:$PATH"' "$HOME/.bashrc" 2>/dev/null || echo 'export PATH="$HOME/bin:$PATH"' >> "$HOME/.bashrc"
    fi
}

# ---------- Output Links & Client Configs (jhsub / sbox.json / clmi.yaml) ----------
get_argo_domain() {
    if [ "$argo_type" = "fixed" ] && [ -n "$agn" ]; then
        echo "$agn"
    else
        grep -a 'trycloudflare.com' "$WORK_DIR/argo.log" 2>/dev/null | grep -oE '[a-zA-Z0-9.-]+\.trycloudflare\.com' | tail -n1
    fi
}

generate_outputs() {
    local quiet="${1:-0}"
    [ -f "$WORK_DIR/xr.json" ] || [ -f "$WORK_DIR/sb.json" ] || {
        [ "$quiet" -eq 0 ] && yellow "尚未安装任何节点。"
        return 1
    }

    detect_ips
    resolve_cert_paths

    local sxname="" sni="www.bing.com" add="$SERVER_IP" jhins=1 msins="true"
    [ -n "$name" ] && sxname="${name}-"
    if [ "$CERT_IS_ACME" = "true" ] && [ -s "$CA_LOG" ]; then
        sni="$(cat "$CA_LOG")"
        add="$sni"
        jhins=0
        msins="false"
    fi

    local sha="" pub_x="" sid_x="" enkey="none" pub_s="" sid_s="" sskey=""
    [ -s "$WORK_DIR/SHA256.txt" ] && sha="$(cat "$WORK_DIR/SHA256.txt")"
    [ -s "$WORK_DIR/xrk/public_key" ] && pub_x="$(cat "$WORK_DIR/xrk/public_key")"
    [ -s "$WORK_DIR/xrk/short_id" ] && sid_x="$(cat "$WORK_DIR/xrk/short_id")"
    if [ "$vl_enc" = "true" ] && [ -s "$WORK_DIR/xrk/enkey" ]; then
        enkey="$(cat "$WORK_DIR/xrk/enkey")"
    fi
    [ -s "$WORK_DIR/sbk/public_key" ] && pub_s="$(cat "$WORK_DIR/sbk/public_key")"
    [ -s "$WORK_DIR/sbk/short_id" ] && sid_s="$(cat "$WORK_DIR/sbk/short_id")"
    [ -s "$WORK_DIR/sskey" ] && sskey="$(cat "$WORK_DIR/sskey")"

    : > "$WORK_DIR/jhsub.txt"
    local sb_outbounds=() sb_tags=() cl_proxies=() cl_names=()
    local summary_lines=()

    # --- Xray Nodes ---
    if valid_port "$vlpt" && grep -q '"reality-vision"' "$WORK_DIR/xr.json" 2>/dev/null; then
        local tag="${sxname}vl-reality-$HOSTNAME_STR"
        local link="vless://${uuid}@${SERVER_IP}:${vlpt}?encryption=${enkey}&flow=xtls-rprx-vision&security=reality&sni=${reym}&fp=chrome&pbk=${pub_x}&sid=${sid_x}&type=tcp&headerType=none#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【VLESS-TCP-Reality-Vision】 ($vlpt)" "$link" "")
        cl_names+=("  - $tag")
        local cl_enc_line=""
        [ "$enkey" != "none" ] && cl_enc_line="  encryption: \"$enkey\""$'\n'
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: vless
  server: $SERVER_IP
  port: $vlpt
  uuid: $uuid
  network: tcp
  udp: true
  tls: true
  flow: xtls-rprx-vision
${cl_enc_line}  servername: $reym
  reality-opts:
    public-key: $pub_x
    short-id: $sid_x
  client-fingerprint: chrome
EOF
)")
        if [ "$enkey" = "none" ]; then
            sb_tags+=("\"$tag\"")
            sb_outbounds+=("$(cat <<EOF
    {
      "type": "vless",
      "tag": "$tag",
      "server": "$SERVER_IP",
      "server_port": $vlpt,
      "uuid": "$uuid",
      "flow": "xtls-rprx-vision",
      "tls": {
        "enabled": true,
        "server_name": "$reym",
        "utls": {"enabled": true, "fingerprint": "chrome"},
        "reality": {"enabled": true, "public_key": "$pub_x", "short_id": "$sid_x"}
      }
    }
EOF
)")
        fi
    fi

    if valid_port "$xhpt" && grep -q '"xhttp-reality"' "$WORK_DIR/xr.json" 2>/dev/null; then
        local tag="${sxname}vl-xhttp-reality-$HOSTNAME_STR"
        local link="vless://${uuid}@${SERVER_IP}:${xhpt}?encryption=${enkey}&flow=xtls-rprx-vision&security=reality&sni=${reym}&fp=chrome&pbk=${pub_x}&sid=${sid_x}&type=xhttp&path=${uuid}-xh&mode=auto#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【VLESS-XHTTP-Reality】 ($xhpt)" "$link" "")
        cl_names+=("  - $tag")
        local cl_enc_line=""
        [ "$enkey" != "none" ] && cl_enc_line="  encryption: \"$enkey\""$'\n'
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: vless
  server: $SERVER_IP
  port: $xhpt
  uuid: $uuid
  udp: true
  network: xhttp
  tls: true
  servername: $reym
  client-fingerprint: chrome
  flow: xtls-rprx-vision
${cl_enc_line}  reality-opts:
    public-key: $pub_x
    short-id: $sid_x
  xhttp-opts:
    path: ${uuid}-xh
    mode: auto
EOF
)")
    fi

    if valid_port "$xcpt" && grep -q '"xhttp-h23"' "$WORK_DIR/xr.json" 2>/dev/null; then
        local tag="${sxname}vl-xhttp-tls-TCP-$HOSTNAME_STR"
        local hpkp_part=""
        [ "$CERT_IS_ACME" != "true" ] && [ -n "$sha" ] && hpkp_part="&hpkp=${sha}&pcs=${sha}"
        local link="vless://${uuid}@${add}:${xcpt}?encryption=none&security=tls&sni=${sni}&insecure=0&allowInsecure=0${hpkp_part}&type=xhttp&path=${uuid}-xc&mode=auto#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【VLESS-XHTTP-TLS (H2/HTTP1.1)】 ($xcpt)" "$link" "")
        cl_names+=("  - $tag")
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: vless
  server: $add
  port: $xcpt
  uuid: $uuid
  udp: true
  tls: true
  network: xhttp
  servername: $sni
  client-fingerprint: chrome
  skip-cert-verify: $msins
  xhttp-opts:
    path: "${uuid}-xc"
    mode: auto
EOF
)")
    fi

    if valid_port "$xupt" && grep -q '"xhttp-h3"' "$WORK_DIR/xr.json" 2>/dev/null; then
        local tag="${sxname}vl-xhttp-tls-UDP-$HOSTNAME_STR"
        local hpkp_part=""
        [ "$CERT_IS_ACME" != "true" ] && [ -n "$sha" ] && hpkp_part="&hpkp=${sha}&pcs=${sha}"
        local link="vless://${uuid}@${add}:${xupt}?encryption=none&security=tls&sni=${sni}&alpn=h3&insecure=0&allowInsecure=0${hpkp_part}&type=xhttp&path=${uuid}-xu&mode=auto#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【VLESS-XHTTP-TLS (H3 UDP)】 ($xupt)" "$link" "")
        cl_names+=("  - $tag")
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: vless
  server: $add
  port: $xupt
  uuid: $uuid
  udp: true
  tls: true
  network: xhttp
  alpn: [h3]
  servername: $sni
  client-fingerprint: chrome
  skip-cert-verify: $msins
  xhttp-opts:
    path: "${uuid}-xu"
    mode: auto
EOF
)")
    fi

    if valid_port "$vxpt" && grep -q '"vless-xhttp"' "$WORK_DIR/xr.json" 2>/dev/null; then
        local tag="${sxname}vl-xhttp-$HOSTNAME_STR"
        local link="vless://${uuid}@${SERVER_IP}:${vxpt}?encryption=${enkey}&flow=xtls-rprx-vision&type=xhttp&path=${uuid}-vx&mode=auto#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【VLESS-XHTTP】 ($vxpt)" "$link" "")
        if [ -n "$cdnym" ]; then
            local cdn_link="vless://${uuid}@${cdnip1}:${vxpt}?encryption=${enkey}&flow=xtls-rprx-vision&type=xhttp&host=${cdnym}&path=${uuid}-vx&mode=auto#${sxname}vl-xhttp-cdn-$HOSTNAME_STR"
            echo "$cdn_link" >> "$WORK_DIR/jhsub.txt"
            summary_lines+=("【VLESS-XHTTP-CDN】" "$cdn_link" "")
        fi
        cl_names+=("  - $tag")
        local cl_enc_line=""
        [ "$enkey" != "none" ] && cl_enc_line="  encryption: \"$enkey\""$'\n'
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: vless
  server: $SERVER_IP
  port: $vxpt
  uuid: $uuid
  udp: true
  network: xhttp
  tls: false
  flow: xtls-rprx-vision
${cl_enc_line}  xhttp-opts:
    path: ${uuid}-vx
    mode: auto
EOF
)")
    fi

    if valid_port "$vwpt" && grep -q '"vless-ws"' "$WORK_DIR/xr.json" 2>/dev/null; then
        local tag="${sxname}vl-ws-$HOSTNAME_STR"
        local link="vless://${uuid}@${SERVER_IP}:${vwpt}?encryption=${enkey}&flow=xtls-rprx-vision&type=ws&path=${uuid}-vw#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【VLESS-WS】 ($vwpt)" "$link" "")
        if [ -n "$cdnym" ]; then
            local cdn_link="vless://${uuid}@${cdnip1}:${vwpt}?encryption=${enkey}&flow=xtls-rprx-vision&type=ws&host=${cdnym}&path=${uuid}-vw#${sxname}vl-ws-cdn-$HOSTNAME_STR"
            echo "$cdn_link" >> "$WORK_DIR/jhsub.txt"
            summary_lines+=("【VLESS-WS-CDN】" "$cdn_link" "")
        fi
        cl_names+=("  - $tag")
        local cl_enc_line=""
        [ "$enkey" != "none" ] && cl_enc_line="  encryption: \"$enkey\""$'\n'
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: vless
  server: $SERVER_IP
  port: $vwpt
  uuid: $uuid
  udp: true
  tls: false
  network: ws
  flow: xtls-rprx-vision
${cl_enc_line}  ws-opts:
    path: ${uuid}-vw
EOF
)")
    fi

    # --- Sing-box Nodes ---
    if valid_port "$vmpt" && grep -q '"vmess-sb"' "$WORK_DIR/sb.json" 2>/dev/null; then
        local vm_tls_flag="" vm_tls_bool="false" vm_sni="www.bing.com" vm_add="$SERVER_IP"
        if [ "$vm_tls" = "true" ] && [ "$argo_mode" != "vmpt" ]; then
            vm_tls_flag="tls"
            vm_tls_bool="true"
            vm_sni="$sni"
            vm_add="$add"
        fi
        local tag="${sxname}vmess-ws-$HOSTNAME_STR"
        local vm_json="{\"v\":\"2\",\"ps\":\"${tag}\",\"add\":\"${vm_add}\",\"port\":\"${vmpt}\",\"id\":\"${uuid}\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${vm_sni}\",\"path\":\"/${uuid}-vm\",\"tls\":\"${vm_tls_flag}\"}"
        local link="vmess://$(printf '%s' "$vm_json" | b64_oneline)"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【VMess-WS$([ "$vm_tls_bool" = "true" ] && echo "-TLS" || true)】 ($vmpt)" "$link" "")
        if [ -n "$cdnym" ]; then
            local cdn_vm_json="{\"v\":\"2\",\"ps\":\"${sxname}vm-cdn-$HOSTNAME_STR\",\"add\":\"${cdnip1}\",\"port\":\"${vmpt}\",\"id\":\"${uuid}\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${cdnym}\",\"path\":\"/${uuid}-vm\",\"tls\":\"${vm_tls_flag}\"}"
            local cdn_link="vmess://$(printf '%s' "$cdn_vm_json" | b64_oneline)"
            echo "$cdn_link" >> "$WORK_DIR/jhsub.txt"
            summary_lines+=("【VMess-WS-CDN】" "$cdn_link" "")
        fi
        sb_tags+=("\"$tag\"")
        sb_outbounds+=("$(cat <<EOF
    {
      "type": "vmess",
      "tag": "$tag",
      "server": "$vm_add",
      "server_port": $vmpt,
      "uuid": "$uuid",
      "security": "auto",
      "tls": {"enabled": $vm_tls_bool, "server_name": "$vm_sni", "insecure": $msins, "utls": {"enabled": true, "fingerprint": "chrome"}},
      "transport": {"type": "ws", "path": "${uuid}-vm", "headers": {"Host": ["$vm_sni"]}}
    }
EOF
)")
        cl_names+=("  - $tag")
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: vmess
  server: $vm_add
  port: $vmpt
  uuid: $uuid
  alterId: 0
  cipher: auto
  udp: true
  tls: $vm_tls_bool
  skip-cert-verify: $msins
  network: ws
  servername: $vm_sni
  ws-opts:
    path: "${uuid}-vm"
    headers:
      Host: $vm_sni
EOF
)")
    fi

    if valid_port "$hypt" && grep -q '"hy2-sb"' "$WORK_DIR/sb.json" 2>/dev/null; then
        local tag="${sxname}hy2-$HOSTNAME_STR"
        local shamy="" hyps="" cmhy2pt="" sb_mport=""
        [ "$CERT_IS_ACME" != "true" ] && [ -n "$sha" ] && shamy="&pinSHA256=$sha"
        if [ -n "$hyjpt" ]; then
            cmhy2pt="$(echo "$hyjpt" | tr ' ' ',' | tr ':' '-')"
            hyps="&mport=$cmhy2pt"
            local jarr=() jp
            for jp in $hyjpt; do jarr+=("\"$jp\""); done
            sb_mport="\"server_ports\": [$(join_array ", " "${jarr[@]}")],"
        fi
        local link="hysteria2://${uuid}@${add}:${hypt}?security=tls&alpn=h3${hyps}&sni=${sni}${shamy}#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【Hysteria2】 ($hypt$([ -n "$hyjpt" ] && echo " 跳跃: $hyjpt" || true))" "$link" "")
        sb_tags+=("\"$tag\"")
        sb_outbounds+=("$(cat <<EOF
    {
      "type": "hysteria2",
      "tag": "$tag",
      "server": "$add",
      "server_port": $hypt,
      $sb_mport
      "password": "$uuid",
      "tls": {"enabled": true, "server_name": "$sni", "insecure": $msins, "alpn": ["h3"]}
    }
EOF
)")
        cl_names+=("  - $tag")
        local cl_ports_line=""
        [ -n "$cmhy2pt" ] && cl_ports_line="  ports: $cmhy2pt"$'\n'
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: hysteria2
  server: $add
  port: $hypt
${cl_ports_line}  password: $uuid
  alpn: [h3]
  sni: $sni
  skip-cert-verify: $msins
  fast-open: true
EOF
)")
    fi

    if valid_port "$tupt" && grep -q '"tuic5-sb"' "$WORK_DIR/sb.json" 2>/dev/null; then
        local tag="${sxname}tuic5-$HOSTNAME_STR"
        local link="tuic://${uuid}:${uuid}@${add}:${tupt}?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=${sni}&insecure=${jhins}&allowInsecure=${jhins}#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【TUIC-v5】 ($tupt)" "$link" "")
        sb_tags+=("\"$tag\"")
        sb_outbounds+=("$(cat <<EOF
    {
      "type": "tuic",
      "tag": "$tag",
      "server": "$add",
      "server_port": $tupt,
      "uuid": "$uuid",
      "password": "$uuid",
      "congestion_control": "bbr",
      "udp_relay_mode": "native",
      "tls": {"enabled": true, "server_name": "$sni", "insecure": $msins, "alpn": ["h3"]}
    }
EOF
)")
        cl_names+=("  - $tag")
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: tuic
  server: $add
  port: $tupt
  uuid: $uuid
  password: $uuid
  alpn: [h3]
  disable-sni: true
  reduce-rtt: true
  udp-relay-mode: native
  congestion-controller: bbr
  sni: $sni
  skip-cert-verify: $msins
EOF
)")
    fi

    if valid_port "$anpt" && grep -q '"anytls-sb"' "$WORK_DIR/sb.json" 2>/dev/null; then
        local tag="${sxname}anytls-$HOSTNAME_STR"
        local link="anytls://${uuid}@${add}:${anpt}?sni=${sni}&insecure=${jhins}&allowInsecure=${jhins}#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【AnyTLS】 ($anpt)" "$link" "")
        sb_tags+=("\"$tag\"")
        sb_outbounds+=("$(cat <<EOF
    {
      "type": "anytls",
      "tag": "$tag",
      "server": "$add",
      "server_port": $anpt,
      "password": "$uuid",
      "idle_session_check_interval": "30s",
      "idle_session_timeout": "30s",
      "min_idle_session": 5,
      "tls": {"enabled": true, "insecure": $msins, "server_name": "$sni"}
    }
EOF
)")
        cl_names+=("  - $tag")
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: anytls
  server: $add
  port: $anpt
  password: $uuid
  client-fingerprint: chrome
  udp: true
  sni: $sni
  skip-cert-verify: $msins
EOF
)")
    fi

    if valid_port "$arpt" && grep -q '"anyreality-sb"' "$WORK_DIR/sb.json" 2>/dev/null; then
        local tag="${sxname}any-reality-$HOSTNAME_STR"
        local link="anytls://${uuid}@${SERVER_IP}:${arpt}?security=reality&sni=${reym}&fp=chrome&pbk=${pub_s}&sid=${sid_s}&type=tcp&headerType=none#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【Any-Reality】 ($arpt)" "$link" "")
        sb_tags+=("\"$tag\"")
        sb_outbounds+=("$(cat <<EOF
    {
      "type": "anytls",
      "tag": "$tag",
      "server": "$SERVER_IP",
      "server_port": $arpt,
      "password": "$uuid",
      "tls": {
        "enabled": true,
        "server_name": "$reym",
        "utls": {"enabled": true, "fingerprint": "chrome"},
        "reality": {"enabled": true, "public_key": "$pub_s", "short_id": "$sid_s"}
      }
    }
EOF
)")
    fi

    if valid_port "$sspt" && grep -q '"ss-2022"' "$WORK_DIR/sb.json" 2>/dev/null; then
        local tag="${sxname}ss2022-$HOSTNAME_STR"
        local ss_creds
        ss_creds="$(printf '%s' "2022-blake3-aes-128-gcm:${sskey}@${SERVER_IP}:${sspt}" | b64_oneline)"
        local link="ss://${ss_creds}#${tag}"
        echo "$link" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【Shadowsocks-2022】 ($sspt)" "$link" "")
        sb_tags+=("\"$tag\"")
        sb_outbounds+=("$(cat <<EOF
    {
      "type": "shadowsocks",
      "tag": "$tag",
      "server": "$SERVER_IP",
      "server_port": $sspt,
      "method": "2022-blake3-aes-128-gcm",
      "password": "$sskey",
      "udp_over_tcp": {"enabled": true, "version": 2}
    }
EOF
)")
        cl_names+=("  - $tag")
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: ss
  server: $SERVER_IP
  port: $sspt
  cipher: 2022-blake3-aes-128-gcm
  password: "$sskey"
  udp: true
  udp-over-tcp: true
  udp-over-tcp-version: 2
EOF
)")
    fi

    if valid_port "$snpt" && grep -q '"snellv"' "$WORK_DIR/sb.json" 2>/dev/null; then
        local tag="${sxname}snell-v6-$HOSTNAME_STR"
        local sn1="snell://${uuid}@${SERVER_IP}:${snpt}?version=6&reuse=true&mode=default#${tag}"
        local sn2_cred
        sn2_cred="$(printf '%s' "chacha20-ietf-poly1305:${uuid}@${SERVER_IP}:${snpt}" | b64_oneline)"
        local sn2="snell://${sn2_cred}?tfo=1&version=6&reuse=1&mode=default&udp=1#${tag}"
        echo "$sn1" >> "$WORK_DIR/jhsub.txt"
        echo "$sn2" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【Snell-V6】 ($snpt | 密钥: $uuid)" "Throne: $sn1" "小火箭: $sn2" "")
        sb_tags+=("\"$tag\"")
        sb_outbounds+=("$(cat <<EOF
    {
      "type": "snell",
      "tag": "$tag",
      "server": "$SERVER_IP",
      "server_port": $snpt,
      "version": 6,
      "psk": "$uuid",
      "mode": "default",
      "reuse": true
    }
EOF
)")
        cl_names+=("  - $tag")
        cl_proxies+=("$(cat <<EOF
- name: $tag
  type: snell
  server: $SERVER_IP
  port: $snpt
  psk: "$uuid"
  version: 6
  mode: default
  udp: true
  reuse: true
EOF
)")
    fi

    if valid_port "$nvpt" && grep -q '"naive-sb"' "$WORK_DIR/sb.json" 2>/dev/null; then
        local nv_dom="$sni"
        local nv1="naive+https://${uuid}:${uuid}@${nv_dom}:${nvpt}?security=tls&sni=${nv_dom}&insecure=0#${sxname}naive-h2-$HOSTNAME_STR"
        local nv2="naive+quic://${uuid}:${uuid}@${nv_dom}:${nvpt}?congestion_control=bbr&security=tls&sni=${nv_dom}&insecure=0#${sxname}naive-h3-$HOSTNAME_STR"
        echo "$nv1" >> "$WORK_DIR/jhsub.txt"
        echo "$nv2" >> "$WORK_DIR/jhsub.txt"
        summary_lines+=("【NaiveProxy】 ($nvpt)" "H2: $nv1" "H3: $nv2" "")
        sb_tags+=("\"${sxname}naive-h2-$HOSTNAME_STR\"" "\"${sxname}naive-h3-$HOSTNAME_STR\"")
        sb_outbounds+=("$(cat <<EOF
    {
      "type": "naive",
      "tag": "${sxname}naive-h2-$HOSTNAME_STR",
      "server": "$nv_dom",
      "server_port": $nvpt,
      "username": "$uuid",
      "password": "$uuid",
      "udp_over_tcp": true,
      "tls": {"enabled": true, "insecure": false, "server_name": "$nv_dom"}
    },
    {
      "type": "naive",
      "tag": "${sxname}naive-h3-$HOSTNAME_STR",
      "server": "$nv_dom",
      "server_port": $nvpt,
      "username": "$uuid",
      "password": "$uuid",
      "quic": true,
      "quic_congestion_control": "bbr",
      "tls": {"enabled": true, "insecure": false, "server_name": "$nv_dom"}
    }
EOF
)")
    fi

    if valid_port "$sopt" && grep -q '"socks5-sb"' "$WORK_DIR/sb.json" 2>/dev/null; then
        summary_lines+=("【Socks5】 地址: $SERVER_IP  端口: $sopt  用户/密码: $uuid" "")
    fi

    # --- Argo Tunnel Nodes ---
    local argo_dom
    argo_dom="$(get_argo_domain)"
    if [ -n "$argo_mode" ] && [ -n "$argo_dom" ]; then
        local tu="(TCP)"
        [ -n "$agqc" ] && tu="(UDP)"
        if [ "$argo_mode" = "vmpt" ] && valid_port "$vmpt"; then
            local a443 a80
            a443="vmess://$(printf '%s' "{\"v\":\"2\",\"ps\":\"${sxname}vm-argo${tu}-443\",\"add\":\"${cdnip1}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${argo_dom}\",\"path\":\"/${uuid}-vm\",\"tls\":\"tls\",\"sni\":\"${argo_dom}\",\"fp\":\"chrome\"}" | b64_oneline)"
            a80="vmess://$(printf '%s' "{\"v\":\"2\",\"ps\":\"${sxname}vm-argo${tu}-80\",\"add\":\"${cdnip2}\",\"port\":\"80\",\"id\":\"${uuid}\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${argo_dom}\",\"path\":\"/${uuid}-vm\",\"tls\":\"\"}" | b64_oneline)"
            echo "$a443" >> "$WORK_DIR/jhsub.txt"
            echo "$a80" >> "$WORK_DIR/jhsub.txt"
            summary_lines+=("【Argo 隧道 VMess-WS ($argo_dom)】" "443 TLS: $a443" "80 无TLS: $a80" "")
            sb_tags+=("\"${sxname}vm-argo-443\"" "\"${sxname}vm-argo-80\"")
            sb_outbounds+=("$(cat <<EOF
    {
      "type": "vmess",
      "tag": "${sxname}vm-argo-443",
      "server": "$cdnip1",
      "server_port": 443,
      "uuid": "$uuid",
      "security": "auto",
      "tls": {"enabled": true, "server_name": "$argo_dom", "utls": {"enabled": true, "fingerprint": "chrome"}},
      "transport": {"type": "ws", "path": "${uuid}-vm", "headers": {"Host": ["$argo_dom"]}}
    },
    {
      "type": "vmess",
      "tag": "${sxname}vm-argo-80",
      "server": "$cdnip2",
      "server_port": 80,
      "uuid": "$uuid",
      "security": "auto",
      "tls": {"enabled": false},
      "transport": {"type": "ws", "path": "${uuid}-vm", "headers": {"Host": ["$argo_dom"]}}
    }
EOF
)")
            cl_names+=("  - ${sxname}vm-argo-443" "  - ${sxname}vm-argo-80")
            cl_proxies+=("$(cat <<EOF
- name: ${sxname}vm-argo-443
  type: vmess
  server: $cdnip1
  port: 443
  uuid: $uuid
  alterId: 0
  cipher: auto
  udp: true
  tls: true
  network: ws
  servername: $argo_dom
  ws-opts:
    path: "${uuid}-vm"
    headers:
      Host: $argo_dom
- name: ${sxname}vm-argo-80
  type: vmess
  server: $cdnip2
  port: 80
  uuid: $uuid
  alterId: 0
  cipher: auto
  udp: true
  tls: false
  network: ws
  servername: $argo_dom
  ws-opts:
    path: "${uuid}-vm"
    headers:
      Host: $argo_dom
EOF
)")
        elif [ "$argo_mode" = "vwpt" ] && valid_port "$vwpt"; then
            local a443 a80
            a443="vless://${uuid}@${cdnip1}:443?encryption=${enkey}&flow=xtls-rprx-vision&type=ws&host=${argo_dom}&path=${uuid}-vw&security=tls&sni=${argo_dom}&fp=chrome#${sxname}vl-ws-argo${tu}-443"
            a80="vless://${uuid}@${cdnip2}:80?encryption=${enkey}&flow=xtls-rprx-vision&type=ws&host=${argo_dom}&path=${uuid}-vw&security=none#${sxname}vl-ws-argo${tu}-80"
            echo "$a443" >> "$WORK_DIR/jhsub.txt"
            echo "$a80" >> "$WORK_DIR/jhsub.txt"
            summary_lines+=("【Argo 隧道 VLESS-WS ($argo_dom)】" "443 TLS: $a443" "80 无TLS: $a80" "")
            cl_names+=("  - ${sxname}vl-ws-argo-443" "  - ${sxname}vl-ws-argo-80")
            local cl_enc_line=""
            [ "$enkey" != "none" ] && cl_enc_line="  encryption: \"$enkey\""$'\n'
            cl_proxies+=("$(cat <<EOF
- name: ${sxname}vl-ws-argo-443
  type: vless
  server: $cdnip1
  port: 443
  uuid: $uuid
${cl_enc_line}  flow: xtls-rprx-vision
  udp: true
  tls: true
  servername: $argo_dom
  network: ws
  ws-opts:
    path: "${uuid}-vw"
    headers:
      Host: $argo_dom
- name: ${sxname}vl-ws-argo-80
  type: vless
  server: $cdnip2
  port: 80
  uuid: $uuid
${cl_enc_line}  flow: xtls-rprx-vision
  udp: true
  network: ws
  ws-opts:
    path: "${uuid}-vw"
    headers:
      Host: $argo_dom
EOF
)")
        elif [ "$argo_mode" = "vxpt" ] && valid_port "$vxpt"; then
            local a443 a80
            a443="vless://${uuid}@${cdnip1}:443?encryption=${enkey}&flow=xtls-rprx-vision&type=xhttp&host=${argo_dom}&path=${uuid}-vx&security=tls&sni=${argo_dom}&mode=auto&fp=chrome#${sxname}vl-xhttp-argo${tu}-443"
            a80="vless://${uuid}@${cdnip2}:80?encryption=${enkey}&flow=xtls-rprx-vision&type=xhttp&host=${argo_dom}&mode=auto&path=${uuid}-vx&security=none#${sxname}vl-xhttp-argo${tu}-80"
            echo "$a443" >> "$WORK_DIR/jhsub.txt"
            echo "$a80" >> "$WORK_DIR/jhsub.txt"
            summary_lines+=("【Argo 隧道 VLESS-XHTTP ($argo_dom)】" "443 TLS: $a443" "80 无TLS: $a80" "")
            cl_names+=("  - ${sxname}vl-xhttp-argo-443" "  - ${sxname}vl-xhttp-argo-80")
            local cl_enc_line=""
            [ "$enkey" != "none" ] && cl_enc_line="  encryption: \"$enkey\""$'\n'
            cl_proxies+=("$(cat <<EOF
- name: ${sxname}vl-xhttp-argo-443
  type: vless
  server: $cdnip1
  port: 443
  uuid: $uuid
${cl_enc_line}  flow: xtls-rprx-vision
  udp: true
  tls: true
  servername: $argo_dom
  network: xhttp
  xhttp-opts:
    path: "${uuid}-vx"
    host: $argo_dom
    mode: auto
- name: ${sxname}vl-xhttp-argo-80
  type: vless
  server: $cdnip2
  port: 80
  uuid: $uuid
${cl_enc_line}  flow: xtls-rprx-vision
  udp: true
  network: xhttp
  xhttp-opts:
    path: "${uuid}-vx"
    host: $argo_dom
    mode: auto
EOF
)")
        fi
    fi

    # --- Write Sing-box Client Config (sbox.json) ---
    local sb_out_json="" sb_tag_json=""
    [ "${#sb_outbounds[@]}" -gt 0 ] && sb_out_json="$(join_array $',\n' "${sb_outbounds[@]}"),"
    [ "${#sb_tags[@]}" -gt 0 ] && sb_tag_json="$(join_array ", " "${sb_tags[@]}")"
    local sb_selector_list="\"direct\""
    [ -n "$sb_tag_json" ] && sb_selector_list="\"auto\", $sb_tag_json"
    local sb_auto_block=""
    if [ -n "$sb_tag_json" ]; then
        sb_auto_block="{\"type\": \"urltest\", \"tag\": \"auto\", \"outbounds\": [$sb_tag_json], \"url\": \"https://www.gstatic.com/generate_204\", \"interval\": \"10m\", \"tolerance\": 30},"
    fi

    cat > "$WORK_DIR/sbox.json" <<EOF
{
  "log": {"level": "info", "timestamp": true},
  "dns": {
    "servers": [
      {"type": "fakeip", "tag": "fakeip", "inet4_range": "198.18.0.0/15", "inet6_range": "fc00::/18"},
      {"type": "udp", "tag": "dns-cn", "server": "223.5.5.5", "server_port": 53},
      {"type": "https", "tag": "dns-proxy", "server": "dns.google", "domain_resolver": "dns-cn", "detour": "proxy"}
    ],
    "rules": [
      {"rule_set": ["geosite-cn"], "action": "route", "server": "dns-cn"},
      {"query_type": ["A", "AAAA"], "action": "route", "server": "fakeip"}
    ],
    "final": "dns-proxy",
    "strategy": "prefer_ipv4"
  },
  "inbounds": [
    {"type": "tun", "tag": "tun-in", "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"], "auto_route": true, "strict_route": true, "mtu": 1420}
  ],
  "outbounds": [
    $sb_out_json
    {"type": "selector", "tag": "proxy", "default": "$([ -n "$sb_tag_json" ] && echo auto || echo direct)", "outbounds": [$sb_selector_list]},
    $sb_auto_block
    {"type": "direct", "tag": "direct"}
  ],
  "route": {
    "default_domain_resolver": "dns-cn",
    "auto_detect_interface": true,
    "rule_set": [
      {"tag": "geosite-cn", "type": "remote", "format": "binary", "url": "https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geosite/cn.srs"},
      {"tag": "geoip-cn", "type": "remote", "format": "binary", "url": "https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip/cn.srs"}
    ],
    "rules": [
      {"inbound": ["tun-in"], "protocol": ["dns"], "action": "hijack-dns"},
      {"clash_mode": "Global", "action": "route", "outbound": "proxy"},
      {"ip_is_private": true, "action": "route", "outbound": "direct"},
      {"rule_set": ["geosite-cn", "geoip-cn"], "action": "route", "outbound": "direct"},
      {"clash_mode": "Direct", "action": "route", "outbound": "direct"}
    ],
    "final": "proxy"
  }
}
EOF

    # --- Write Clash/Mihomo Client Config (clmi.yaml) ---
    local cl_proxies_str="" cl_names_str="  - DIRECT"
    [ "${#cl_proxies[@]}" -gt 0 ] && cl_proxies_str="$(printf '%s\n' "${cl_proxies[@]}")"
    [ "${#cl_names[@]}" -gt 0 ] && cl_names_str="$(printf '%s\n' "${cl_names[@]}")"

    cat > "$WORK_DIR/clmi.yaml" <<EOF
port: 7890
allow-lan: true
mode: rule
log-level: info
unified-delay: true
dns:
  enable: true
  listen: "0.0.0.0:1053"
  ipv6: true
  enhanced-mode: "fake-ip"
  fake-ip-range: "198.18.0.1/16"
  default-nameserver: ["223.5.5.5", "119.29.29.29"]
  nameserver: ["https://1.1.1.1/dns-query", "https://8.8.8.8/dns-query"]
proxies:
$cl_proxies_str
proxy-groups:
- name: 自动选择
  type: url-test
  url: https://www.gstatic.com/generate_204
  interval: 300
  tolerance: 50
  proxies:
$cl_names_str
- name: 选择代理节点
  type: select
  proxies:
  - 自动选择
  - DIRECT
$cl_names_str
rules:
  - GEOIP,LAN,DIRECT
  - GEOSITE,CN,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,选择代理节点
EOF

    if [ "$quiet" -eq 0 ]; then
        echo
        green "==================== 节点输出汇总 ===================="
        local line
        for line in "${summary_lines[@]}"; do
            if [[ "$line" == 【* ]]; then
                blue "$line"
            else
                echo "$line"
            fi
        done
        echo "------------------------------------------------------"
        echo "聚合链接文件：$WORK_DIR/jhsub.txt"
        echo "Mihomo 配置 ：$WORK_DIR/clmi.yaml"
        echo "Sing-box配置：$WORK_DIR/sbox.json"
        if [ "$sub_enabled" = "true" ] && valid_port "$sub_port"; then
            local sub_base="http://${SERVER_IP}:${sub_port}/${sub_token}"
            echo "本地订阅(聚合)：${sub_base}/jhsub.txt"
            echo "本地订阅(Mihomo)：${sub_base}/clmi.yaml"
            echo "本地订阅(Sing-box)：${sub_base}/sbox.json"
        fi
        green "======================================================"
    fi
}

tg_push() {
    if [ -z "$tg_token" ] || [ -z "$tg_id" ]; then
        yellow "未设置 Telegram Bot Token 或 User ID。"
        return 1
    fi
    generate_outputs 1 || return 1
    local text
    text="🚀 agsbx-sh 节点更新 ($HOSTNAME_STR)"$'\n\n'"$(cat "$WORK_DIR/jhsub.txt" 2>/dev/null)"
    local res
    res="$(curl -s -m 15 -X POST "https://api.telegram.org/bot${tg_token}/sendMessage" \
        -d chat_id="$tg_id" \
        --data-urlencode "text=$text" 2>/dev/null)"
    if echo "$res" | grep -q '"ok":true'; then
        green "Telegram 推送成功！"
    else
        red "Telegram 推送失败：$res"
    fi
}

# ---------- Uninstall ----------
uninstall_all() {
    stop_proc "sbx-xray" "$WORK_DIR/xray"
    stop_proc "sbx-singbox" "$WORK_DIR/sing-box"
    stop_proc "sbx-argo" "$WORK_DIR/cloudflared"
    local sub_pids
    sub_pids="$(pgrep -f "httpd.*$WEB_DIR" 2>/dev/null)"
    [ -n "$sub_pids" ] && kill -15 $sub_pids >/dev/null 2>&1

    if is_root; then
        rm -f /etc/systemd/system/{sbx-xray,sbx-singbox,sbx-argo}.service
        rm -f /etc/init.d/{sbx-xray,sbx-singbox,sbx-argo}
        has_cmd systemctl && systemctl daemon-reload >/dev/null 2>&1
        if has_cmd iptables; then
            iptables -t nat -F PREROUTING >/dev/null 2>&1 || true
            ip6tables -t nat -F PREROUTING >/dev/null 2>&1 || true
            netfilter-persistent save >/dev/null 2>&1 || true
        fi
        rm -f /usr/local/bin/sbx
    else
        rm -f "$HOME/bin/sbx"
    fi

    if has_cmd crontab; then
        crontab -l 2>/dev/null > /tmp/sbx_cron.tmp || true
        sed -i '/agsbx-sh\//d' /tmp/sbx_cron.tmp
        crontab /tmp/sbx_cron.tmp >/dev/null 2>&1
        rm -f /tmp/sbx_cron.tmp
    fi

    rm -rf "$WORK_DIR"
    green "agsbx-sh 已彻底卸载并清理。"
}

# ---------- Interactive Menus (5-in-1 Style) ----------
pause_enter() {
    echo
    readp "按回车键返回..." _dummy
}

menu_install() {
    clear
    green "========== 1. 一键安装 / 重装节点 =========="
    echo " 1. 一键全开所有协议 (含全部 Xray + Sing-box 协议 + Argo)"
    echo " 2. 精选推荐组合 (VLESS-Reality + XHTTP-TLS + XHTTP-Argo + VMess + Hy2 + TUIC + AnyTLS + Any-Reality)"
    echo " 3. 五合一经典组合 (VLESS-Reality + VMess-WS + Hysteria2 + TUIC-v5 + AnyTLS)"
    echo " 4. 自定义勾选协议 (逐个选择开启或关闭)"
    echo " 0. 返回主菜单"
    echo "--------------------------------------------"
    readp "请选择 [0-4]：" c
    case "$c" in
        1)
            apply_preset "all"
            readp "是否开启 VLESS 抗量子加密(vlessenc)? [y/N]：" ans
            [[ "$ans" =~ ^[yY]$ ]] && vl_enc="true" || vl_enc="false"
            apply_and_restart_all
            pause_enter
            ;;
        2)
            apply_preset "rec"
            apply_and_restart_all
            pause_enter
            ;;
        3)
            apply_preset "yg5"
            readp "VMess-WS 是否开启原站 TLS? (开启后无法走 Argo) [y/N]：" ans
            [[ "$ans" =~ ^[yY]$ ]] && vm_tls="true" || vm_tls="false"
            apply_and_restart_all
            pause_enter
            ;;
        4)
            local v meta eng label port_in
            for v in "${ALL_PROTO_VARS[@]}"; do
                meta="$(proto_meta "$v")"
                eng="${meta%%|*}"
                label="${meta#*|}"
                readp "启用 [$eng] $label ? (y=启用随机端口 / 端口号=指定 / 回车=跳过)：" port_in
                if [ -z "$port_in" ] || [[ "$port_in" =~ ^[nN]$ ]]; then
                    eval "$v=''"
                elif [[ "$port_in" =~ ^[yY]$ ]]; then
                    ensure_proto_port "$v"
                elif valid_port "$port_in"; then
                    eval "$v=\"$port_in\""
                else
                    yellow "无效输入，跳过 $label"
                    eval "$v=''"
                fi
            done
            if any_proto_enabled; then
                apply_and_restart_all
            else
                yellow "未选择任何协议，取消安装。"
            fi
            pause_enter
            ;;
        0|*) return 0 ;;
    esac
}

menu_config() {
    while true; do
        clear
        green "========== 3. 变更配置 =========="
        echo " 1. 开关单个协议 (增删 15 种协议)"
        echo " 2. 更换 Reality 伪装域名 (当前: $reym)"
        echo " 3. 切换证书模式 (当前: $cert_mode | 自签 / ACME域名IP证书)"
        echo " 4. 开关 VLESS 抗量子加密 vlessenc (当前: $vl_enc)"
        echo " 5. 开关 VMess-WS 原站 TLS (当前: $vm_tls)"
        echo " 6. 重置/自定义全协议 UUID"
        echo " 7. 配置 Cloudflared Argo 隧道 (当前绑定: ${argo_mode:-未启用}, 类型: $argo_type)"
        echo " 8. 设置 CDN 优选 IP 与回源 Host"
        echo " 9. 设置节点名称前缀 (当前: ${name:-无})"
        echo " 0. 返回主菜单"
        echo "--------------------------------"
        readp "请选择 [0-9]：" c
        case "$c" in
            1)
                local idx=1 v meta state
                for v in "${ALL_PROTO_VARS[@]}"; do
                    meta="$(proto_meta "$v")"
                    state="$([ -n "${!v}" ] && echo "已开启:${!v}" || echo "未开启")"
                    printf " %2d. %-36s [%s]\n" "$idx" "${meta#*|}" "$state"
                    idx=$((idx + 1))
                done
                readp "输入要切换状态的序号 (1-15，0取消)：" pnum
                if valid_port "$pnum" && [ "$pnum" -ge 1 ] && [ "$pnum" -le "${#ALL_PROTO_VARS[@]}" ]; then
                    local target_var="${ALL_PROTO_VARS[$((pnum - 1))]}"
                    if [ -n "${!target_var}" ]; then
                        eval "$target_var=''"
                        yellow "已关闭 $target_var"
                    else
                        readp "输入端口 (回车随机)：" np
                        ensure_proto_port "$target_var" "$np"
                        green "已开启 $target_var (端口: ${!target_var})"
                    fi
                    apply_and_restart_all
                fi
                pause_enter
                ;;
            2)
                readp "输入新的 Reality 伪装域名 (如 apple.com / learn.microsoft.com)：" new_reym
                if [ -n "$new_reym" ]; then
                    reym="$new_reym"
                    apply_and_restart_all
                fi
                pause_enter
                ;;
            3)
                if [ "$cert_mode" = "self" ]; then
                    if find_acme_cert >/dev/null 2>&1; then
                        cert_mode="acme"
                        green "已切换为 ACME 域名/IP 证书。"
                    else
                        yellow "未在 /root/ygkkkca 或 $WORK_DIR/acme 找到证书，请先在系统工具里申请 ACME 证书。"
                    fi
                else
                    cert_mode="self"
                    green "已切换为自签证书。"
                fi
                apply_and_restart_all
                pause_enter
                ;;
            4)
                [ "$vl_enc" = "true" ] && vl_enc="false" || vl_enc="true"
                green "VLESS 抗量子加密已设为：$vl_enc"
                apply_and_restart_all
                pause_enter
                ;;
            5)
                [ "$vm_tls" = "true" ] && vm_tls="false" || vm_tls="true"
                green "VMess-WS 原站 TLS 已设为：$vm_tls"
                apply_and_restart_all
                pause_enter
                ;;
            6)
                readp "输入新 UUID (回车自动生成)：" nuuid
                if [ -n "$nuuid" ]; then
                    uuid="$nuuid"
                else
                    uuid=""
                fi
                apply_and_restart_all
                pause_enter
                ;;
            7)
                echo " 1. 临时 Argo 隧道"
                echo " 2. 固定 Argo 隧道 (Token + 域名)"
                echo " 3. 切换绑定协议 (vmpt / vwpt / vxpt)"
                echo " 4. 切换 Argo 传输模式 (当前: $([ -n "$agqc" ] && echo quic || echo http2))"
                echo " 5. 关闭 Argo 隧道"
                readp "请选择 [1-5]：" ac
                case "$ac" in
                    1)
                        argo_type="temp"
                        [ -z "$argo_mode" ] && argo_mode="vxpt"
                        ensure_proto_port "$argo_mode"
                        ;;
                    2)
                        readp "输入 Argo 固定隧道域名：" new_agn
                        readp "输入 Argo 固定隧道 Token：" new_agk
                        if [ -n "$new_agn" ] && [ -n "$new_agk" ]; then
                            argo_type="fixed"; agn="$new_agn"; agk="$new_agk"
                            [ -z "$argo_mode" ] && argo_mode="vxpt"
                            ensure_proto_port "$argo_mode"
                        fi
                        ;;
                    3)
                        readp "输入要绑定 Argo 的协议变量 (vmpt / vwpt / vxpt)：" am
                        case "$am" in
                            vmpt|vwpt|vxpt) argo_mode="$am"; ensure_proto_port "$am" ;;
                            *) yellow "无效变量名" ;;
                        esac
                        ;;
                    4)
                        [ -n "$agqc" ] && agqc="" || agqc="yes"
                        ;;
                    5)
                        argo_mode=""
                        ;;
                esac
                apply_and_restart_all
                pause_enter
                ;;
            8)
                readp "输入优选 IP/域名1 (用于443系节点，当前: $cdnip1)：" c1
                readp "输入优选 IP/域名2 (用于80系节点，当前: $cdnip2)：" c2
                readp "输入直连回源 CDN Host 域名 (留空清除，当前: $cdnym)：" cy
                [ -n "$c1" ] && cdnip1="$c1"
                [ -n "$c2" ] && cdnip2="$c2"
                cdnym="$cy"
                save_config
                generate_outputs
                pause_enter
                ;;
            9)
                readp "输入节点名称前缀 (回车清空)：" nname
                name="$nname"
                save_config
                generate_outputs
                pause_enter
                ;;
            0) return 0 ;;
        esac
    done
}

menu_ports() {
    clear
    green "========== 4. 端口管理与 Hysteria2 跳跃 =========="
    local idx=1 v meta
    for v in "${ALL_PROTO_VARS[@]}"; do
        meta="$(proto_meta "$v")"
        printf " %2d. %-36s [端口: %s]\n" "$idx" "${meta#*|}" "${!v:-未启用}"
        idx=$((idx + 1))
    done
    echo " 16. 设置/清空 Hysteria2 跳跃端口范围 (当前: ${hyjpt:-未设置})"
    echo "  0. 返回主菜单"
    echo "-------------------------------------------------"
    readp "请选择 [0-16]：" pc
    if [ "$pc" = "0" ] || [ -z "$pc" ]; then
        return 0
    elif [ "$pc" = "16" ]; then
        readp "输入跳跃端口范围 (如 20000:30000，多段空格分隔，回车清空)：" jrange
        hyjpt="$jrange"
        apply_and_restart_all
        pause_enter
    elif valid_port "$pc" && [ "$pc" -ge 1 ] && [ "$pc" -le "${#ALL_PROTO_VARS[@]}" ]; then
        local target_var="${ALL_PROTO_VARS[$((pc - 1))]}"
        readp "输入新端口 (回车随机)：" np
        if [ -z "$np" ]; then
            eval "$target_var=\"$(random_port)\""
        elif valid_port "$np"; then
            eval "$target_var=\"$np\""
        else
            red "无效端口"; pause_enter; return 1
        fi
        apply_and_restart_all
        pause_enter
    fi
}

menu_warp() {
    clear
    green "========== 5. WARP 出站与域名分流 =========="
    echo " 当前 WARP 模式: $warp"
    echo " 当前 WARP 分流域名: ${warp_domains:-未设置}"
    echo "--------------------------------------------"
    echo " 1. 切换 WARP 15 种出站组合 (sx/s/s4/s6/x/x4/x6/s4x4... 或 off 关闭)"
    echo " 2. 设置需要走 WARP 分流的域名后缀 (如 openai.com netflix.com)"
    echo " 3. 刷新重新注册 Cloudflare WARP 账户"
    echo " 0. 返回主菜单"
    readp "请选择 [0-3]：" wc
    case "$wc" in
        1)
            echo "常用选项：off(关闭) | sx(双内核全走WARP) | s(仅Sing-box) | x(仅Xray) | s4/s6/x4/x6/s4x4/s6x6..."
            readp "请输入 WARP 模式代码：" wm
            [ -n "$wm" ] && warp="$wm"
            apply_and_restart_all
            pause_enter
            ;;
        2)
            readp "输入域名后缀列表 (空格分隔，如 openai.com gemini.google.com，回车清空)：" wdom
            warp_domains="$wdom"
            apply_and_restart_all
            pause_enter
            ;;
        3)
            register_warp_account 1
            apply_and_restart_all
            pause_enter
            ;;
        0|*) return 0 ;;
    esac
}

menu_services() {
    clear
    green "========== 6. 服务开关与重启 =========="
    echo " 1. 全部重启 (Xray + Sing-box + Argo)"
    echo " 2. 仅重启 Xray"
    echo " 3. 仅重启 Sing-box"
    echo " 4. 仅重启 Argo"
    echo " 5. 全部停止"
    echo " 0. 返回主菜单"
    readp "请选择 [0-5]：" sc
    case "$sc" in
        1) apply_and_restart_all; pause_enter ;;
        2) [ -f "$WORK_DIR/xr.json" ] && start_service_unit "sbx-xray" "$WORK_DIR/xray" "run -c $WORK_DIR/xr.json" "$WORK_DIR/xray.log"; pause_enter ;;
        3) [ -f "$WORK_DIR/sb.json" ] && start_service_unit "sbx-singbox" "$WORK_DIR/sing-box" "run -c $WORK_DIR/sb.json" "$WORK_DIR/singbox.log"; pause_enter ;;
        4) start_argo; generate_outputs 1; pause_enter ;;
        5)
            stop_proc "sbx-xray" "$WORK_DIR/xray"
            stop_proc "sbx-singbox" "$WORK_DIR/sing-box"
            stop_proc "sbx-argo" "$WORK_DIR/cloudflared"
            yellow "全部代理进程已停止。"
            pause_enter
            ;;
        0|*) return 0 ;;
    esac
}

menu_sub_and_share() {
    clear
    green "========== 7. 节点查看、本地订阅与 TG 推送 =========="
    echo " 1. 刷新并打印全部节点链接"
    echo " 2. 开启 / 重置本地 HTTP IP 订阅服务 (当前: $sub_enabled | 端口: ${sub_port:-未设})"
    echo " 3. 关闭本地 HTTP IP 订阅服务"
    echo " 4. 配置并立即发送 Telegram 推送通知"
    echo " 0. 返回主菜单"
    readp "请选择 [0-4]：" c
    case "$c" in
        1) generate_outputs; pause_enter ;;
        2)
            sub_enabled="true"
            readp "输入订阅路径密码 (回车使用 UUID)：" st
            [ -n "$st" ] && sub_token="$st" || sub_token="$uuid"
            readp "输入订阅端口 (回车随机)：" sp
            valid_port "$sp" && sub_port="$sp" || sub_port="$(random_port)"
            save_config
            generate_outputs
            setup_sub_http
            sync_crontab_nohup
            pause_enter
            ;;
        3)
            sub_enabled="false"
            save_config
            setup_sub_http
            sync_crontab_nohup
            yellow "本地 HTTP 订阅服务已关闭。"
            pause_enter
            ;;
        4)
            readp "输入 Telegram Bot Token (回车保留当前)：" tt
            readp "输入 Telegram User/Chat ID (回车保留当前)：" ti
            [ -n "$tt" ] && tg_token="$tt"
            [ -n "$ti" ] && tg_id="$ti"
            save_config
            tg_push
            pause_enter
            ;;
        0|*) return 0 ;;
    esac
}

menu_cores_and_logs() {
    clear
    green "========== 8. 内核更新与运行日志 =========="
    echo " 1. 更新 Xray 内核"
    echo " 2. 更新 Sing-box 内核"
    echo " 3. 更新 Cloudflared 内核"
    echo " 4. 查看 Xray 最近日志"
    echo " 5. 查看 Sing-box 最近日志"
    echo " 6. 查看 Argo 最近日志"
    echo " 0. 返回主菜单"
    readp "请选择 [0-6]：" c
    case "$c" in
        1) up_xray && [ -f "$WORK_DIR/xr.json" ] && start_service_unit "sbx-xray" "$WORK_DIR/xray" "run -c $WORK_DIR/xr.json" "$WORK_DIR/xray.log"; pause_enter ;;
        2) up_singbox && [ -f "$WORK_DIR/sb.json" ] && start_service_unit "sbx-singbox" "$WORK_DIR/sing-box" "run -c $WORK_DIR/sb.json" "$WORK_DIR/singbox.log"; pause_enter ;;
        3) up_cloudflared && start_argo; pause_enter ;;
        4)
            if [ "$INIT_SYS" = "systemd" ]; then journalctl -u sbx-xray -n 40 --no-pager; else tail -n 40 "$WORK_DIR/xray.log" 2>/dev/null; fi
            pause_enter
            ;;
        5)
            if [ "$INIT_SYS" = "systemd" ]; then journalctl -u sbx-singbox -n 40 --no-pager; else tail -n 40 "$WORK_DIR/singbox.log" 2>/dev/null; fi
            pause_enter
            ;;
        6)
            if [ -f "$WORK_DIR/argo.log" ]; then tail -n 40 "$WORK_DIR/argo.log"; elif [ "$INIT_SYS" = "systemd" ]; then journalctl -u sbx-argo -n 40 --no-pager; fi
            pause_enter
            ;;
        0|*) return 0 ;;
    esac
}

menu_system_tools() {
    clear
    green "========== 9. 系统工具 =========="
    echo " 1. 申请 ACME 域名/IP 证书 (需 root 权限)"
    echo " 2. 一键开启原版 BBR + FQ 加速 (需 root 权限)"
    echo " 3. 切换输出 IP 偏好 (当前: $ippz | auto/4/6)"
    echo " 4. 开放 iptables 防火墙端口 (需 root 权限)"
    echo " 0. 返回主菜单"
    readp "请选择 [0-4]：" c
    case "$c" in
        1)
            is_root || { red "需要 root 权限"; pause_enter; return 1; }
            bash <(http_get "https://raw.githubusercontent.com/yonggekkk/acme-yg/main/acme.sh" 10)
            pause_enter
            ;;
        2)
            is_root || { red "需要 root 权限"; pause_enter; return 1; }
            if echo "$VIRT_TYPE" | grep -qiE 'lxc|openvz'; then
                yellow "容器架构 ($VIRT_TYPE) 通常不支持修改内核 BBR。"
            else
                bash <(http_get "https://raw.githubusercontent.com/teddysun/across/master/bbr.sh" 10)
            fi
            pause_enter
            ;;
        3)
            readp "输入输出 IP 偏好 (auto / 4 / 6)：" ipchoice
            case "$ipchoice" in auto|4|6) ippz="$ipchoice"; save_config; generate_outputs ;; *) yellow "无效输入" ;; esac
            pause_enter
            ;;
        4)
            is_root || { red "需要 root 权限"; pause_enter; return 1; }
            if has_cmd iptables; then
                iptables -P INPUT ACCEPT; iptables -P FORWARD ACCEPT; iptables -P OUTPUT ACCEPT; iptables -F
                netfilter-persistent save >/dev/null 2>&1 || true
                green "iptables 规则已开放。"
            fi
            pause_enter
            ;;
        0|*) return 0 ;;
    esac
}

show_main_menu() {
    detect_ips
    while true; do
        clear
        local xr_st sb_st ag_st xr_ver sb_ver
        if proc_running "$WORK_DIR/xray"; then
            xr_ver=""
            [ -x "$WORK_DIR/xray" ] && xr_ver=" ($("$WORK_DIR/xray" version 2>/dev/null | awk '/^Xray/{print $2}'))"
            xr_st="\033[32m运行中${xr_ver}\033[0m"
        else
            xr_st="\033[33m未启用\033[0m"
        fi
        if proc_running "$WORK_DIR/sing-box"; then
            sb_ver=""
            [ -x "$WORK_DIR/sing-box" ] && sb_ver=" ($("$WORK_DIR/sing-box" version 2>/dev/null | awk '/version/{print $NF}'))"
            sb_st="\033[32m运行中${sb_ver}\033[0m"
        else
            sb_st="\033[33m未启用\033[0m"
        fi
        if proc_running "$WORK_DIR/cloudflared"; then
            ag_st="\033[32m运行中\033[0m"
        else
            ag_st="\033[33m未启用\033[0m"
        fi

        white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
        blue  "  agsbx-sh 全协议整合管理脚本 v${SCRIPT_VERSION}   |   快捷命令: sbx"
        white "  融合 ArgoSBX 三内核全15协议 + 五合一交互管理菜单 (支持 root / 非root / 容器)"
        white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
        echo -e " 系统: \033[36m$OS_NAME\033[0m | 架构: \033[36m$CPU\033[0m | 虚拟化: \033[36m$VIRT_TYPE\033[0m | 初始化: \033[36m$INIT_SYS\033[0m"
        echo -e " IPv4: \033[36m${V4:-无}\033[0m  |  IPv6: \033[36m${V6:-无}\033[0m"
        echo -e " Xray: ${xr_st}  |  Sing-box: ${sb_st}  |  Argo: ${ag_st}"
        white "----------------------------------------------------------------------------------"
        local active_summary=() v
        for v in "${ALL_PROTO_VARS[@]}"; do
            [ -n "${!v}" ] && active_summary+=("${v}=${!v}")
        done
        if [ "${#active_summary[@]}" -gt 0 ]; then
            echo -e " 已开启协议: \033[32m${active_summary[*]}\033[0m"
        else
            echo -e " 已开启协议: \033[31m尚未安装（请选择 1 进行安装）\033[0m"
        fi
        white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
        green " 1. 一键安装 / 重装节点 【全15协议全开 / 精选推荐 / 五合一 / 自定义】"
        green " 2. 彻底卸载并清理脚本"
        white "----------------------------------------------------------------------------------"
        green " 3. 变更配置 【开关协议 / 证书 / Reality域名 / vlessenc / VMess-TLS / Argo / CDN】"
        green " 4. 端口管理 【修改各协议主端口 / Hysteria2 端口跳跃】"
        green " 5. WARP 出站与分流 【15种WARP组合 / 域名分流 / 刷新WARP账户】"
        green " 6. 服务管理 【启动 / 停止 / 重启 Xray、Sing-box、Argo】"
        green " 7. 查看节点与订阅 【打印节点 / 本地HTTP订阅 / Telegram推送】"
        green " 8. 内核与日志 【更新三内核 / 查看运行日志】"
        green " 9. 系统工具 【ACME证书 / BBR加速 / IP偏好 / 防火墙】"
        white "----------------------------------------------------------------------------------"
        green " 0. 退出脚本"
        white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
        readp "请输入菜单编号 [0-9]：" choice
        case "$choice" in
            1) menu_install ;;
            2)
                readp "确定要卸载 agsbx-sh 并清除所有配置和内核吗？[y/N]：" confirm
                [[ "$confirm" =~ ^[yY]$ ]] && uninstall_all && exit 0
                ;;
            3) menu_config ;;
            4) menu_ports ;;
            5) menu_warp ;;
            6) menu_services ;;
            7) menu_sub_and_share ;;
            8) menu_cores_and_logs ;;
            9) menu_system_tools ;;
            0) exit 0 ;;
            *) yellow "无效选择"; sleep 1 ;;
        esac
    done
}

# ---------- Entrypoint ----------
main() {
    detect_arch
    detect_os
    load_config

    case "${1:-}" in
        del|uninstall)
            uninstall_all
            exit 0
            ;;
        list)
            generate_outputs
            exit 0
            ;;
        res|restart)
            apply_and_restart_all
            exit 0
            ;;
        upx)
            up_xray && [ -f "$WORK_DIR/xr.json" ] && start_service_unit "sbx-xray" "$WORK_DIR/xray" "run -c $WORK_DIR/xr.json" "$WORK_DIR/xray.log"
            exit 0
            ;;
        ups)
            up_singbox && [ -f "$WORK_DIR/sb.json" ] && start_service_unit "sbx-singbox" "$WORK_DIR/sing-box" "run -c $WORK_DIR/sb.json" "$WORK_DIR/singbox.log"
            exit 0
            ;;
        upa)
            up_cloudflared && start_argo
            exit 0
            ;;
        menu)
            show_main_menu
            exit 0
            ;;
    esac

    capture_env_overrides

    if [ "$ENV_HAS_ACTION" -eq 1 ] || [ "${1:-}" = "rep" ]; then
        if ! any_proto_enabled; then
            red "提示：无交互模式下未启用任何协议。请设置 preset=all / preset=rec 或具体协议变量（如 vlpt= xupt= ）。"
            exit 1
        fi
        apply_and_restart_all
    else
        show_main_menu
    fi
}

main "$@"
