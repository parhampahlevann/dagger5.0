#!/bin/bash

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
DIM='\033[2m'
BOLD='\033[1m'
NC='\033[0m'
if [ ! -t 1 ] || [ "${TERM:-dumb}" = dumb ] || [ -n "${NO_COLOR+x}" ]; then
    RED='' GREEN='' YELLOW='' CYAN='' MAGENTA='' DIM='' BOLD='' NC=''
fi

LAUNCHER="/usr/local/bin/DaggerConnect"
LAUNCHER_LINK="/usr/local/bin/DaggerLauncher"
LAUNCHER_STAMP="/usr/local/bin/.DaggerConnect.source"
BINARY_ZIP_URL="https://github.com/parhampahlevann/dagger4.3.1/releases/download/v.4.3.1/DaggerConnect-v4.3.1-Offline-CyberPatcher.zip"
OFFLINE_VERSION="v4.3.1"
DEFAULT_TUNNEL_PORT="2053"
DEFAULT_TUNNEL_PSK="123"
SYSCTL_TUNING_FILE="/etc/sysctl.d/99-daggerconnect-tuning.conf"

case "$(uname -m)" in
    x86_64|amd64) LAUNCHER_ARCH="amd64"; LAUNCHER_ELF_MACHINE="3e00" ;;
    *)            LAUNCHER_ARCH="";      LAUNCHER_ELF_MACHINE="" ;;
esac

CONFIG_DIR="/etc/DaggerConnect"
CONFIG=""
CONFIG_FMT=""
SERVICE_NAME=""
SERVICE_FILE=""
TRANSPORT=""
XHTTP_CDN="false"
XHTTP_CDN_HOST=""
XHTTP_CDN_PORT="${DEFAULT_TUNNEL_PORT}"
XHTTP_CDN_IPS=""
XHTTP_INSECURE="true"
XHTTP_ORIGIN_PORT="${DEFAULT_TUNNEL_PORT}"
XHTTP_PEER_IP=""
XHTTP_PUBLIC_IP=""
XHTTP_CDN_POOL="12"
XHTTP_UP_MAX_BYTES="1048576"
XHTTP_UP_CONCURRENCY="12"
XHTTP_BUFFER_BYTES="524288"
XHTTP_PROBE_MS="5000"
XHTTP_SOCKET_BUF_BYTES="4194304"
CHANNEL="offline"
VERSION="${OFFLINE_VERSION}"
SERVER_PUBLIC_IP=""
SSL_MODE=""
DOMAIN=""
CERT_FILE=""
KEY_FILE=""

TUNING_PROFILE="stable"
TUNNEL_LOG_LEVEL="info"
TUNNEL_RETRY_INTERVAL="2"
TUNNEL_DIAL_TIMEOUT="10"
IPX_SOCK_BUF="4194304"
VIP_MTU="1280"
TUNING_NICE="0"
TUNING_GOGC=""
TUNING_GOMEMLIMIT=""
TUNING_GOMAXPROCS=""

info()  { printf '  %s\n' "$*"; }
ok()    { printf '%b  OK%b  %s\n' "$GREEN" "$NC" "$*"; }
warn()  { printf '%b  !%b  %s\n' "$YELLOW" "$NC" "$*"; }
step()  { printf '\n%b  %s%b\n' "$BOLD" "$*" "$NC"; }

error() { printf '%b  Error:%b %s\n' "$RED" "$NC" "$*" >&2; exit 1; }
hr()    { printf '\n%b  %s%b\n\n' "$BOLD" "$*" "$NC"; }

have_libpcap() {
    if command -v ldconfig >/dev/null 2>&1 && ldconfig -p 2>/dev/null | grep -q 'libpcap\.so'; then
        return 0
    fi
    local d
    for d in /usr/lib /usr/lib64 /lib /lib64 /usr/lib/x86_64-linux-gnu /usr/lib/aarch64-linux-gnu /lib/x86_64-linux-gnu /lib/aarch64-linux-gnu /usr/local/lib; do
        compgen -G "${d}/libpcap.so*" >/dev/null 2>&1 && return 0
    done
    return 1
}

install_packages() {
    local -a apt=() rpm=() apk=() pac=()
    local mode=apt arg
    for arg in "$@"; do
        if [ "$arg" = "--" ]; then
            case "$mode" in apt) mode=rpm ;; rpm) mode=apk ;; apk) mode=pac ;; esac
            continue
        fi
        case "$mode" in apt) apt+=("$arg") ;; rpm) rpm+=("$arg") ;; apk) apk+=("$arg") ;; pac) pac+=("$arg") ;; esac
    done
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -qq >/dev/null 2>&1
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${apt[@]}" >/dev/null 2>&1
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y -q "${rpm[@]}" >/dev/null 2>&1
    elif command -v yum >/dev/null 2>&1; then
        yum install -y -q "${rpm[@]}" >/dev/null 2>&1
    elif command -v zypper >/dev/null 2>&1; then
        zypper --non-interactive install "${rpm[@]}" >/dev/null 2>&1
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache "${apk[@]}" >/dev/null 2>&1
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Sy --noconfirm --needed "${pac[@]}" >/dev/null 2>&1
    else
        return 1
    fi
}

ensure_runtime_dependencies() {
    local missing=0 cmd
    for cmd in curl od cmp wc python3 iptables ip; do
        command -v "$cmd" >/dev/null 2>&1 || missing=1
    done
    have_libpcap || missing=1
    [ "$missing" -eq 0 ] && return 0

    info "Installing required system packages..."
    if ! install_packages ca-certificates curl coreutils python3 iptables iproute2 -- \
            ca-certificates curl coreutils python3 iptables iproute -- \
            ca-certificates curl coreutils python3 iptables iproute2 -- \
            ca-certificates curl coreutils python gawk iptables iproute2; then
        command -v curl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1 ||
            error "Missing curl/coreutils/python3 and no supported package manager was found."
    fi
    if ! have_libpcap; then
        install_packages libpcap0.8t64 -- libpcap -- libpcap -- libpcap ||
            install_packages libpcap0.8 -- libpcap -- libpcap -- libpcap || true
    fi
    for cmd in curl od cmp wc python3; do
        command -v "$cmd" >/dev/null 2>&1 || error "Required command is still missing after installation: ${cmd}"
    done
    command -v iptables >/dev/null 2>&1 || warn "iptables is not installed: raw transports may disconnect soon after they connect."
    command -v ip >/dev/null 2>&1 || warn "iproute2 (ip) is not installed: the tun transport cannot create its device."
    have_libpcap || warn "libpcap is not installed: install it (libpcap0.8 / libpcap) before starting the service."
}

ask() {
    local var="$1" prompt="$2" default="$3" input
    while true; do
        if [ -n "$default" ]; then
            printf '%b  ?%b %s [%s]: ' "$CYAN" "$NC" "$prompt" "$default"
        else
            printf '%b  ?%b %s: ' "$CYAN" "$NC" "$prompt"
        fi
        if ! read -r input; then
            printf '\n' >&2
            exit 130
        fi
        [ -z "$input" ] && [ -n "$default" ] && input="$default"
        case "$prompt" in
            *'(y/n)'*)
                case "${input,,}" in
                    y|yes) input=y ;;
                    n|no) input=n ;;
                    *) warn "Enter y or n."; continue ;;
                esac ;;
            *'(yes/no)'*)
                case "${input,,}" in
                    yes) input=yes ;;
                    no) input=no ;;
                    *) warn "Enter yes or no."; continue ;;
                esac ;;
        esac
        break
    done
    printf -v "$var" '%s' "$input"
}

ask_required() {
    local var="$1" prompt="$2"
    while true; do
        ask "$var" "$prompt" ""
        [ -n "${!var}" ] && break
        warn "This field cannot be empty."
    done
}

validate_label() {
    echo "$1" | grep -qE '^[A-Za-z0-9_-]+$'
}

service_name_taken_by_system() {
    local f="/etc/systemd/system/$1.service"
    if [ -f "/lib/systemd/system/$1.service" ] || [ -f "/usr/lib/systemd/system/$1.service" ]; then
        return 0
    fi
    [ -f "$f" ] && ! grep -qE 'DaggerConnect|DaggerLauncher' "$f"
}

generate_random_service_name() {
    local role="${1:-srv}" prefix="dc-srv" rand_id svc_name svc_file
    [ "$role" = "client" ] && prefix="dc-cli"

    while true; do
        rand_id=$(python3 -c 'import secrets; print(secrets.token_hex(3))')
        svc_name="${prefix}-${rand_id}"
        svc_file="/etc/systemd/system/${svc_name}.service"

        if service_name_taken_by_system "$svc_name"; then
            continue
        fi
        if [ -f "$svc_file" ] || \
           [ -f "${CONFIG_DIR}/${svc_name}.json" ] || \
           [ -f "${CONFIG_DIR}/${svc_name}.yaml" ]; then
            continue
        fi
        break
    done

    LABEL="${svc_name}"
    CONFIG_FMT="json"
    SERVICE_NAME="${LABEL}"
    SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
    CONFIG="${CONFIG_DIR}/${SERVICE_NAME}.${CONFIG_FMT}"

    info "Service Name : ${SERVICE_NAME}  (auto-generated)"
    info "Config File  : ${CONFIG}"
}

generate_pair_profile_id() {
    local hash
    hash=$(python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.argv[1].encode("utf-8")).hexdigest()[:10])' "$PSK")
    PAIR_PROFILE_ID="dc-${hash}"
    info "Profile ID   : ${PAIR_PROFILE_ID}  (auto-generated)"
}

detect_server_public_ip() {
    if [ -n "$DC_SERVER_PUBLIC_IP" ] && validate_public_ip "$DC_SERVER_PUBLIC_IP"; then
        echo "$DC_SERVER_PUBLIC_IP"
        return 0
    fi

    local ip
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="src") {print $(i+1); exit}}')
    if validate_public_ip "$ip"; then
        echo "$ip"
        return 0
    fi

    return 1
}

validate_ip() {
    local value="$1" part
    [[ "$value" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    local -a octets
    IFS=. read -r -a octets <<< "$value"
    for part in "${octets[@]}"; do
        [[ "$part" = "0" || "$part" != 0* ]] || return 1
        (( 10#$part <= 255 )) || return 1
    done
}

validate_public_ip() {
    validate_ip "$1" || return 1
    local a b c d
    IFS=. read -r a b c d <<< "$1"
    (( a > 0 && a < 224 && a != 10 && a != 127 )) || return 1
    (( a != 100 || b < 64 || b > 127 )) || return 1
    (( a != 169 || b != 254 )) || return 1
    (( a != 172 || b < 16 || b > 31 )) || return 1
    (( a != 192 || b != 168 )) || return 1
    (( a != 198 || (b != 18 && b != 19) )) || return 1
    (( a != 192 || b != 0 || (c != 0 && c != 2) )) || return 1
    (( a != 198 || b != 51 || c != 100 )) || return 1
    (( a != 203 || b != 0 || c != 113 )) || return 1
    return 0
}

ask_server_public_ip() {
    echo ""
    local detected
    detected=$(detect_server_public_ip)

    if [ -n "$detected" ]; then
        info "Server IP : ${detected}  (local configuration)"
        ask USE_DETECTED "Use this IP? (y/n)" "y"
        if [ "$USE_DETECTED" = "y" ] || [ "$USE_DETECTED" = "Y" ]; then
            SERVER_PUBLIC_IP="$detected"
            return
        fi
    else
        warn "No public IPv4 found in local routing. Behind NAT, enter the mapped public IP."
    fi

    while true; do
        ask SERVER_PUBLIC_IP "Enter server public IP manually" "$detected"
        if [ -z "$SERVER_PUBLIC_IP" ]; then
            warn "IP cannot be empty."
            continue
        fi
        if validate_public_ip "$SERVER_PUBLIC_IP"; then
            break
        fi
        warn "Enter a public IPv4 address, not a private, loopback or reserved address."
    done
    info "Public IP : ${SERVER_PUBLIC_IP}  (manual)"
}

ask_transport() {
    echo ""
    echo -e "  ${BOLD}Transport${NC}"
    local index=1 name
    QM_PROFILE=""
    for name in tcp ws wss http https quantum quantum+ tun xhttp xhttps dc6 quantum-gaming nova; do
        printf '   %2d) %s\n' "$index" "$name"
        index=$((index + 1))
    done
    echo ""
    while true; do
        ask T_CHOICE "Transport" "1"
        case "$T_CHOICE" in
            1|tcp)     TRANSPORT="tcp";     break ;;
            2|ws)      TRANSPORT="ws";      break ;;
            3|wss)     TRANSPORT="wss";     break ;;
            4|http)    TRANSPORT="http";    break ;;
            5|https)   TRANSPORT="https";   break ;;
            6|quantum) TRANSPORT="quantum"; break ;;
            7|quantum+|quantumplus|qplus) TRANSPORT="quantum+"; break ;;
            8|tun)     TRANSPORT="tun";     break ;;
            9|xhttp)   TRANSPORT="xhttp";   break ;;
            10|xhttps) TRANSPORT="xhttps";  break ;;
            11|dc6)    TRANSPORT="dc6";     break ;;
            12|quantum-gaming|quantumgaming|qgaming)
                TRANSPORT="quantum"; QM_PROFILE="gaming"
                info "Quantum Gaming is Quantum with quantum.profile=gaming. Use it on BOTH endpoints."
                break ;;
            13|nova)   TRANSPORT="nova";    break ;;
            *) warn "Please enter 1-13 or transport name." ;;
        esac
    done
    case "$TRANSPORT" in
        tcp|ws|wss|http|https|xhttp|xhttps)
            info "If this does not stay connected on your route, use quantum, nova or tun instead." ;;
    esac
}

select_transport_release() {
    CHANNEL="offline"
    VERSION="${OFFLINE_VERSION}"
    info "Version : ${VERSION} (${CHANNEL})"
    return 0
}

validate_transport_ip() {
    python3 -c '
import ipaddress, sys
try:
    value, family, side = sys.argv[1:]
    if "%" in value: raise ValueError()
    ip = ipaddress.ip_address(value)
    valid = ip.version == int(family) and not ip.is_multicast and not ip.is_loopback and not ip.is_link_local
    if ip.version == 6:
        valid = valid and ip.ipv4_mapped is None and (not ip.is_unspecified or side == "server")
    else:
        valid = valid and not ip.is_unspecified and str(ip) != "255.255.255.255"
    sys.exit(0 if valid else 1)
except ValueError:
    sys.exit(1)
' "$1" "$2" "$3"
}

local_has_transport_ip() {
    ip -j addr show 2>/dev/null | python3 -c '
import ipaddress, json, sys
try:
    wanted = ipaddress.ip_address(sys.argv[1])
    found = any(ipaddress.ip_address(a["local"]) == wanted
                for iface in json.load(sys.stdin) for a in iface.get("addr_info", []) if "local" in a)
    sys.exit(0 if found else 1)
except (ValueError, KeyError):
    sys.exit(1)
' "$1"
}

ask_dc6_address() {
    local side="$1" value default=""
    [ "$side" = "server" ] && default="::"
    info "IPv4 for endpoint reference; IPv6 for the tunnel."
    while true; do
        if [ "$side" = "server" ]; then
            ask value "Local IPv6 to listen on (:: = all IPv6 interfaces, no port)" "$default"
        else
            ask_required value "Server IPv6 for tunnel traffic (address only, no port)"
        fi
        value="${value#[}"; value="${value%]}"
        if ! validate_transport_ip "$value" 6 "$side"; then
            warn "Enter an IPv6 unicast address; no IPv4, zone, link-local address or port."
            continue
        fi
        if [ "$side" = "server" ] && [ "$value" != "::" ] && ! local_has_transport_ip "$value"; then
            warn "That IPv6 is not assigned locally. Choose a local address or ::."
            continue
        fi
        DC6_IPV6="$value"
        break
    done
}

lane_tcp_port() {
    local p="$1"
    if [ $((p + 256)) -le 65535 ]; then echo $((p + 256)); else echo $((p - 257)); fi
}

show_firewall_note() {
    local port="$1" lane knock
    lane=$(lane_tcp_port "$port")
    knock=$((port + 10000)); [ "$knock" -gt 65535 ] && knock=$((port - 1000))
    case "$TRANSPORT" in
        tcp|ws|wss|http|https)
            echo -e "  ${DIM}Firewall: TCP ${port}.${NC}" ;;
        xhttp|xhttps)
            [ "$XHTTP_CDN" = "true" ] || echo -e "  ${DIM}Firewall: TCP ${port}.${NC}" ;;
        quantum+)
            echo -e "  ${YELLOW}Firewall: UDP ${port}, UDP ${knock} (knock) and TCP ${lane} (lane, used where UDP is cut).${NC}" ;;
        quantum)
            echo -e "  ${YELLOW}Firewall: TCP ${port}..$((port + 255)) (raw range) and TCP ${lane} (lane).${NC}" ;;
        nova)
            echo -e "  ${YELLOW}Firewall: TCP ${port}..$((port + 255)) (raw range) and TCP ${lane} (lane).${NC}"
            echo -e "  ${DIM}Client side: TCP ${lane} in is optional; the lanes pick whichever side opens them faster.${NC}" ;;
        tun)
            echo -e "  ${YELLOW}Firewall: TCP $(lane_tcp_port "${TUN_L4_PORT:-${DEFAULT_TUNNEL_PORT}}") (lane; the raw wire needs no port).${NC}" ;;
    esac
}

show_new_transport_summary() {
    local side="$1" port
    if [ "$side" = "server" ]; then port="$PORT"; else port="$SERVER_PORT"; fi
    case "$TRANSPORT" in
        dc6)
            info "IPv6 tunnel endpoint : [${DC6_IPV6}]:${port}"
            info "IPv4 address : ${SERVER_PUBLIC_IP:-${SERVER_IP}}"
            warn "Allow TCP and UDP on the tunnel port in the server's IPv6 firewall; both hosts need working IPv6 routing."
            ;;
    esac
    return 0
}

ask_xhttp() {
    local side="$1"
    echo ""
    echo -e "  ${BOLD}xhttp settings${NC}"
    ask XHTTP_PATH "URL path  (must match the other side)" "/api/v2"
    case "$XHTTP_PATH" in
        /*) ;;
        *) XHTTP_PATH="/$XHTTP_PATH" ;;
    esac

    if [ "$side" = "client" ]; then
        echo ""
        echo -e "  ${BOLD}Upload mode${NC}"
        printf '    1) auto\n    2) streaming\n    3) sequenced\n\n'
        while true; do
            ask XHTTP_MODE_CHOICE "Upload mode" "1"
            case "$XHTTP_MODE_CHOICE" in
                1|auto) XHTTP_MODE="auto"; break ;;
                2|stream|streaming|stream-up) XHTTP_MODE="stream-up"; break ;;
                3|packet|sequenced|packet-up) XHTTP_MODE="packet-up"; break ;;
                *) warn "Choose 1-3." ;;
            esac
        done
    else
        XHTTP_MODE="auto"
    fi
}

ask_xhttp_cdn() {
    local side="$1"
    XHTTP_CDN="false"
    XHTTP_CDN_HOST=""
    XHTTP_CDN_PORT="${DEFAULT_TUNNEL_PORT}"
    XHTTP_CDN_IPS=""
    XHTTP_INSECURE="true"
    XHTTP_ORIGIN_PORT="${DEFAULT_TUNNEL_PORT}"
    XHTTP_PEER_IP=""
    XHTTP_PUBLIC_IP=""

    echo ""
    echo -e "  ${YELLOW}Answer the same on both sides.${NC}"
    echo ""
    ask XHTTP_CDN_CHOICE "Use Cloudflare (y/n)" "n"
    case "$XHTTP_CDN_CHOICE" in
        y|Y|yes) ;;
        *) return ;;
    esac

    XHTTP_CDN="true"
    XHTTP_INSECURE="false"

    if [ "$side" = "client" ]; then
        echo ""
        echo -e "  ${BOLD}This side is the origin${NC}"
        echo -e "  ${DIM}Cloudflare connects to THIS machine on fixed port ${DEFAULT_TUNNEL_PORT}.${NC}"
        echo -e "  ${DIM}Point your domain's DNS record here, orange cloud on, and open TCP ${DEFAULT_TUNNEL_PORT}.${NC}"
        XHTTP_ORIGIN_PORT="${DEFAULT_TUNNEL_PORT}"

        echo ""
        local mine
        mine=$(detect_server_public_ip)
        while true; do
            ask XHTTP_PUBLIC_IP "Client IP  (blank = skip)" "$mine"
            [ -z "$XHTTP_PUBLIC_IP" ] && break
            validate_ip "$XHTTP_PUBLIC_IP" && break
            warn "That is not an IP address."
        done
        return
    fi

    ask_required XHTTP_CDN_HOST "Your Cloudflare-proxied domain  (e.g. cdn.example.com)"
    echo ""
    echo -e "  ${YELLOW}That domain's DNS record must point at the FOREIGN server,${NC}"
    echo -e "  ${YELLOW}not at this one, with the orange cloud on.${NC}"
    echo ""
    XHTTP_CDN_PORT="${DEFAULT_TUNNEL_PORT}"
    info "Cloudflare HTTPS port : ${XHTTP_CDN_PORT}  (fixed)"
    echo ""
    echo -e "  ${BOLD}Edge IPv4 addresses (comma-separated)${NC}"
    echo ""
    while true; do
        ask_required XHTTP_CDN_IPS "Edge addresses"
        if validate_edge_ips "$XHTTP_CDN_IPS"; then
            break
        fi
    done
    XHTTP_CDN_IPS="$(normalize_edge_ips "$XHTTP_CDN_IPS")"
    ok "Edge addresses: ${XHTTP_CDN_IPS}"

    echo ""
    while true; do
        ask XHTTP_PEER_IP "Client IPv4 (blank = any)" ""
        [ -z "$XHTTP_PEER_IP" ] && break
        validate_ip "$XHTTP_PEER_IP" && break
        warn "Enter a valid IPv4 address."
    done
    [ -n "$XHTTP_PEER_IP" ] && ok "Only ${XHTTP_PEER_IP} will be accepted"
    return 0
}

validate_edge_ips() {
    local list="$1" ip bad=0 count=0
    IFS=',' read -ra _VIPS <<< "$list"
    for ip in "${_VIPS[@]}"; do
        ip="$(echo "$ip" | xargs)"
        [ -z "$ip" ] && continue
        count=$((count + 1))
        if ! [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            warn "\"${ip}\" is not an IP address."
            bad=1
            continue
        fi
        local o
        for o in ${ip//./ }; do
            if [ "$o" -gt 255 ] 2>/dev/null; then
                warn "\"${ip}\" is not a valid IP address (${o} is above 255)."
                bad=1
                break
            fi
        done
    done
    if [ "$count" -eq 0 ]; then
        warn "Enter at least one address."
        return 1
    fi
    [ "$bad" -eq 0 ]
}

normalize_edge_ips() {
    local list="$1" out="" ip
    local -a _NIPS
    IFS=',' read -ra _NIPS <<< "$list"
    for ip in "${_NIPS[@]}"; do
        ip="$(echo "$ip" | xargs)"
        [ -z "$ip" ] && continue
        case ",${out}," in *",${ip},"*) continue ;; esac
        [ -n "$out" ] && out="${out},"
        out="${out}${ip}"
    done
    printf '%s' "$out"
}

build_edge_ips_json() {
    local ips="$1" out="" ip
    [ -z "$ips" ] && { printf ''; return; }
    IFS=',' read -ra _EIPS <<< "$ips"
    for ip in "${_EIPS[@]}"; do
        ip="$(echo "$ip" | xargs)"
        [ -z "$ip" ] && continue
        [ -n "$out" ] && out="${out}, "
        out="${out}\"${ip}\""
    done
    printf '%s' "$out"
}

build_edge_ips_yaml() {
    printf '[%s]' "$(build_edge_ips_json "$1")"
}

install_certbot() {
    if command -v certbot &>/dev/null; then
        ok "certbot already installed."
        return
    fi
    info "Installing certbot..."
    if command -v apt-get &>/dev/null; then
        apt-get update -qq
        apt-get install -y -qq certbot
    elif command -v yum &>/dev/null; then
        yum install -y -q certbot
    elif command -v dnf &>/dev/null; then
        dnf install -y -q certbot
    else
        error "Cannot install certbot — package manager not found. Install it manually."
    fi
    ok "certbot installed."
}

obtain_cert_auto() {
    local domain="$1"
    local cert_dir="/etc/letsencrypt/live/${domain}"

    install_certbot

    if ss -tlnp 2>/dev/null | grep -q ':80 '; then
        error "Port 80 is busy. Free it before requesting a certificate."
    fi

    info "Obtaining SSL certificate for: ${domain}"
    if certbot certonly \
        --standalone \
        --non-interactive \
        --agree-tos \
        --register-unsafely-without-email \
        -d "$domain" \
        --http-01-port 80; then
        ok "Certificate obtained successfully."
    else
        error "certbot failed. Make sure port 80 is open and domain points to this server."
    fi

    CERT_FILE="${cert_dir}/fullchain.pem"
    KEY_FILE="${cert_dir}/privkey.pem"

    if [ ! -f "$CERT_FILE" ] || [ ! -f "$KEY_FILE" ]; then
        error "Certificate files not found at ${cert_dir}"
    fi

    ok "Cert : ${CERT_FILE}"
    ok "Key  : ${KEY_FILE}"

    local hook_dir="/etc/letsencrypt/renewal-hooks/deploy"
    mkdir -p "$hook_dir"
    cat > "${hook_dir}/daggerconnect-${SERVICE_NAME}.sh" << EOF
#!/bin/bash
systemctl restart ${SERVICE_NAME} 2>/dev/null || true
EOF
    chmod +x "${hook_dir}/daggerconnect-${SERVICE_NAME}.sh"
    ok "Auto-renew hook installed."
}

install_openssl() {
    command -v openssl &>/dev/null && return
    info "Installing openssl..."
    if command -v apt-get &>/dev/null; then
        apt-get update -qq && apt-get install -y -qq openssl
    elif command -v yum &>/dev/null; then
        yum install -y -q openssl
    elif command -v dnf &>/dev/null; then
        dnf install -y -q openssl
    else
        error "Cannot install openssl — package manager not found. Install it manually."
    fi
}

make_self_signed_cert() {
    local domain="$1"
    local dir="/etc/daggerconnect/tls"

    install_openssl
    mkdir -p "$dir"
    CERT_FILE="${dir}/${SERVICE_NAME}.crt"
    KEY_FILE="${dir}/${SERVICE_NAME}.key"

    info "Creating a self-signed certificate for ${domain} ..."
    if ! openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
            -keyout "$KEY_FILE" -out "$CERT_FILE" \
            -subj "/CN=${domain}" \
            -addext "subjectAltName=DNS:${domain}" >/dev/null 2>&1; then
        openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
            -keyout "$KEY_FILE" -out "$CERT_FILE" \
            -subj "/CN=${domain}" >/dev/null 2>&1 \
            || error "openssl could not create the certificate."
    fi
    chmod 600 "$KEY_FILE"
    chmod 644 "$CERT_FILE"
    ok "Cert : ${CERT_FILE}"
    ok "Key  : ${KEY_FILE}"
    ok "Valid for 10 years. Set Cloudflare's SSL mode to \"Full\"."
}

ask_ssl_cert() {
    echo ""
    echo -e "  ${BOLD}Certificate:${NC}"
    echo "    1)  Self-signed"
    echo "    2)  Let's Encrypt"
    echo "    3)  Custom"
    echo ""
    while true; do
        ask SSL_CHOICE "Certificate" "1"
        case "$SSL_CHOICE" in
            1|self|selfsigned)  SSL_MODE="self";   break ;;
            2|auto|letsencrypt) SSL_MODE="auto";   break ;;
            3|custom)           SSL_MODE="custom"; break ;;
            *) warn "Please enter 1, 2 or 3." ;;
        esac
    done

    case "$SSL_MODE" in
        self)
            echo ""
            local def_domain="${XHTTP_CDN_HOST:-daggerconnect.local}"
            ask DOMAIN "Domain name" "$def_domain"
            echo ""
            make_self_signed_cert "$DOMAIN"
            ;;
        auto)
            echo ""
            info "DNS must point here and TCP port 80 must be reachable."
            ask_required DOMAIN "Domain name  (e.g. tunnel.example.com)"
            echo ""
            obtain_cert_auto "$DOMAIN"
            ;;
        custom)
            echo ""
            while true; do
                ask_required CERT_FILE "Certificate file path  (e.g. /etc/ssl/certs/cert.pem)"
                [ -f "$CERT_FILE" ] && break
                warn "File not found: ${CERT_FILE}"
            done
            while true; do
                ask_required KEY_FILE "Private key file path  (e.g. /etc/ssl/private/key.pem)"
                [ -f "$KEY_FILE" ] && break
                warn "File not found: ${KEY_FILE}"
            done
            echo ""
            ok "Cert : ${CERT_FILE}"
            ok "Key  : ${KEY_FILE}"
            ;;
    esac
}

apply_sysctl_tuning() {
    local profile="$1"
    local sysctl_file="${SYSCTL_TUNING_FILE}"
    local cc="cubic"

    modprobe tcp_bbr >/dev/null 2>&1 || true
    if [ -r /proc/sys/net/ipv4/tcp_available_congestion_control ] && \
       grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
        cc="bbr"
    fi

    mkdir -p /etc/sysctl.d 2>/dev/null || true

    case "$profile" in
        stable)
            cat > "$sysctl_file" << EOF
# DaggerConnect Tuning Profile: stable (maximum stability & resilience, no speed caps)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = ${cc}
net.core.rmem_max = 33554432
net.core.wmem_max = 33554432
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 262144 33554432
net.ipv4.tcp_wmem = 4096 262144 33554432
net.core.netdev_max_backlog = 32768
net.core.somaxconn = 32768
net.core.busy_read = 0
net.core.busy_poll = 0
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_sack = 1
net.ipv4.tcp_dsack = 1
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_autocorking = 1
net.ipv4.tcp_retries2 = 10
net.ipv4.tcp_keepalive_time = 60
net.ipv4.tcp_keepalive_intvl = 10
net.ipv4.tcp_keepalive_probes = 6
EOF
            ;;
        fast)
            cat > "$sysctl_file" << EOF
# DaggerConnect Tuning Profile: fast (lightweight, low ping & high speed, no speed caps)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = ${cc}
net.core.rmem_max = 67108864
net.core.wmem_max = 67108864
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 524288 67108864
net.ipv4.tcp_wmem = 4096 524288 67108864
net.core.netdev_max_backlog = 65536
net.core.somaxconn = 65536
net.core.busy_read = 0
net.core.busy_poll = 0
net.ipv4.tcp_notsent_lowat = 16384
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_sack = 1
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_autocorking = 0
net.ipv4.tcp_keepalive_time = 45
net.ipv4.tcp_keepalive_intvl = 10
net.ipv4.tcp_keepalive_probes = 5
EOF
            ;;
        turbo)
            cat > "$sysctl_file" << EOF
# DaggerConnect Tuning Profile: turbo (maximum uncapped throughput + stability)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = ${cc}
net.core.rmem_max = 134217728
net.core.wmem_max = 134217728
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.core.optmem_max = 65536
net.ipv4.tcp_rmem = 4096 1048576 134217728
net.ipv4.tcp_wmem = 4096 1048576 134217728
net.ipv4.udp_rmem_min = 65536
net.ipv4.udp_wmem_min = 65536
net.core.netdev_max_backlog = 131072
net.core.somaxconn = 65536
net.core.busy_read = 0
net.core.busy_poll = 0
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_sack = 1
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_no_metrics_save = 1
net.ipv4.tcp_keepalive_time = 60
net.ipv4.tcp_keepalive_intvl = 10
net.ipv4.tcp_keepalive_probes = 6
EOF
            ;;
        gaming)
            cat > "$sysctl_file" << EOF
# DaggerConnect Tuning Profile: gaming (ultra-low ping, jitter & latency + stability)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = ${cc}
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 131072
net.core.wmem_default = 131072
net.ipv4.tcp_rmem = 4096 131072 16777216
net.ipv4.tcp_wmem = 4096 131072 16777216
net.core.netdev_max_backlog = 32768
net.core.somaxconn = 32768
net.core.busy_read = 50
net.core.busy_poll = 50
net.ipv4.tcp_notsent_lowat = 8192
net.ipv4.tcp_low_latency = 1
net.ipv4.tcp_autocorking = 0
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_timestamps = 1
net.ipv4.tcp_sack = 1
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_keepalive_time = 30
net.ipv4.tcp_keepalive_intvl = 5
net.ipv4.tcp_keepalive_probes = 4
EOF
            ;;
        low-cpu)
            cat > "$sysctl_file" << EOF
# DaggerConnect Tuning Profile: low-cpu (minimal CPU, RAM & overhead traffic)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = ${cc}
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.core.rmem_default = 131072
net.core.wmem_default = 131072
net.ipv4.tcp_rmem = 4096 131072 8388608
net.ipv4.tcp_wmem = 4096 131072 8388608
net.core.netdev_max_backlog = 8192
net.core.somaxconn = 8192
net.core.busy_read = 0
net.core.busy_poll = 0
net.ipv4.tcp_autocorking = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_keepalive_time = 120
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_keepalive_probes = 5
EOF
            ;;
    esac

    if command -v sysctl >/dev/null 2>&1; then
        sysctl -e -p "$sysctl_file" >/dev/null 2>&1 || sysctl -p "$sysctl_file" >/dev/null 2>&1 || true
    fi
    ok "Kernel network tuning applied (${profile}, congestion control: ${cc})."
}

apply_tuning_profile() {
    local profile="$1" cpus
    TUNING_PROFILE="$profile"
    TUNING_NICE="0"
    TUNING_GOGC=""
    TUNING_GOMEMLIMIT=""
    TUNING_GOMAXPROCS=""

    case "$profile" in
        stable)
            CLIENT_CONN_POOL="8"
            XHTTP_CDN_POOL="8"
            XHTTP_UP_MAX_BYTES="524288"
            XHTTP_UP_CONCURRENCY="8"
            XHTTP_BUFFER_BYTES="262144"
            XHTTP_PROBE_MS="5000"
            XHTTP_SOCKET_BUF_BYTES="2097152"
            TUNNEL_LOG_LEVEL="info"
            TUNNEL_RETRY_INTERVAL="2"
            TUNNEL_DIAL_TIMEOUT="15"
            IPX_SOCK_BUF="4194304"
            VIP_MTU="1280"
            TUNING_NICE="-5"
            TUNING_GOGC="100"
            ;;
        fast)
            CLIENT_CONN_POOL="12"
            XHTTP_CDN_POOL="12"
            XHTTP_UP_MAX_BYTES="1048576"
            XHTTP_UP_CONCURRENCY="12"
            XHTTP_BUFFER_BYTES="524288"
            XHTTP_PROBE_MS="4000"
            XHTTP_SOCKET_BUF_BYTES="4194304"
            TUNNEL_LOG_LEVEL="warn"
            TUNNEL_RETRY_INTERVAL="1"
            TUNNEL_DIAL_TIMEOUT="8"
            IPX_SOCK_BUF="8388608"
            VIP_MTU="1360"
            TUNING_NICE="-10"
            TUNING_GOGC="200"
            ;;
        turbo)
            CLIENT_CONN_POOL="24"
            XHTTP_CDN_POOL="20"
            XHTTP_UP_MAX_BYTES="4194304"
            XHTTP_UP_CONCURRENCY="16"
            XHTTP_BUFFER_BYTES="1048576"
            XHTTP_PROBE_MS="6000"
            XHTTP_SOCKET_BUF_BYTES="8388608"
            TUNNEL_LOG_LEVEL="warn"
            TUNNEL_RETRY_INTERVAL="2"
            TUNNEL_DIAL_TIMEOUT="10"
            IPX_SOCK_BUF="16777216"
            VIP_MTU="1400"
            TUNING_NICE="-10"
            TUNING_GOGC="300"
            ;;
        gaming)
            CLIENT_CONN_POOL="6"
            XHTTP_CDN_POOL="6"
            XHTTP_UP_MAX_BYTES="262144"
            XHTTP_UP_CONCURRENCY="8"
            XHTTP_BUFFER_BYTES="131072"
            XHTTP_PROBE_MS="3000"
            XHTTP_SOCKET_BUF_BYTES="1048576"
            TUNNEL_LOG_LEVEL="error"
            TUNNEL_RETRY_INTERVAL="1"
            TUNNEL_DIAL_TIMEOUT="5"
            IPX_SOCK_BUF="4194304"
            VIP_MTU="1280"
            TUNING_NICE="-15"
            TUNING_GOGC="250"
            if [ "$TRANSPORT" = "quantum" ]; then
                QM_PROFILE="gaming"
            fi
            ;;
        low-cpu)
            CLIENT_CONN_POOL="3"
            XHTTP_CDN_POOL="3"
            XHTTP_UP_MAX_BYTES="262144"
            XHTTP_UP_CONCURRENCY="4"
            XHTTP_BUFFER_BYTES="65536"
            XHTTP_PROBE_MS="20000"
            XHTTP_SOCKET_BUF_BYTES="524288"
            TUNNEL_LOG_LEVEL="error"
            TUNNEL_RETRY_INTERVAL="5"
            TUNNEL_DIAL_TIMEOUT="15"
            IPX_SOCK_BUF="1048576"
            VIP_MTU="1280"
            TUNING_NICE="5"
            TUNING_GOGC="40"
            TUNING_GOMEMLIMIT="256MiB"
            cpus=$(nproc 2>/dev/null || echo 1)
            if [ "$cpus" -gt 2 ]; then
                TUNING_GOMAXPROCS="2"
            else
                TUNING_GOMAXPROCS="1"
            fi
            ;;
    esac

    apply_sysctl_tuning "$profile"
    ok "Tuning profile selected : ${TUNING_PROFILE} (no script/OS speed caps)"
}

ask_tuning_profile() {
    echo ""
    echo -e "  ${BOLD}Tuning Profile:${NC}"
    echo "    1)  stable   - Most stable & resilient connection"
    echo "    2)  fast     - Fastest & lightest connection (low ping, high speed)"
    echo "    3)  turbo    - Maximum uncapped speed with high stability"
    echo "    4)  gaming   - Ultra-low ping, jitter & latency with stable connection"
    echo "    5)  low-cpu  - Lowest CPU, RAM & overhead traffic usage"
    echo ""
    while true; do
        ask TUNING_CHOICE "Select Tuning Profile" "1"
        case "${TUNING_CHOICE,,}" in
            1|stable)                       TUNING_PROFILE="stable";  break ;;
            2|fast)                         TUNING_PROFILE="fast";    break ;;
            3|turbo)                        TUNING_PROFILE="turbo";   break ;;
            4|gaming|game)                  TUNING_PROFILE="gaming";  break ;;
            5|low-cpu|lowcpu|"low cpu"|low) TUNING_PROFILE="low-cpu"; break ;;
            *) warn "Please enter 1-5 or profile name (stable, fast, turbo, gaming, low-cpu)." ;;
        esac
    done
    apply_tuning_profile "$TUNING_PROFILE"
}

tune_network() {
    info "OS/script bandwidth caps removed; tuning profile will be applied at the final step."
}

download_offline_binary() {
    local tmp_zip tmp_dir
    if [ -z "$LAUNCHER_ARCH" ]; then
        warn "Only amd64 servers are supported by this package (this one reports: $(uname -m))."
        return 1
    fi
    mkdir -p "$(dirname "$LAUNCHER")"
    tmp_zip=$(mktemp /tmp/dagger-release.XXXXXX.zip)
    tmp_dir=$(mktemp -d /tmp/dagger-extract.XXXXXX)

    info "Downloading DaggerConnect ${OFFLINE_VERSION} from:"
    info "${BINARY_ZIP_URL}"
    if ! curl --fail --silent --show-error --location \
        --retry 3 --retry-delay 2 --retry-connrefused \
        --connect-timeout 15 --max-time 180 \
        -o "$tmp_zip" "$BINARY_ZIP_URL"; then
        rm -rf "$tmp_zip" "$tmp_dir"
        return 1
    fi

    if ! python3 - "$tmp_zip" "$tmp_dir" "$LAUNCHER" "$LAUNCHER_LINK" "$LAUNCHER_ELF_MACHINE" <<'PY'
import os, shutil, sys, tarfile, zipfile

zip_path, extract_dir, target_bin, link_bin, expected_machine = sys.argv[1:6]
expected_bytes = bytes.fromhex(expected_machine)

try:
    with zipfile.ZipFile(zip_path, "r") as zf:
        zf.extractall(extract_dir)
except (zipfile.BadZipFile, OSError) as exc:
    print(f"Failed to extract archive: {exc}", file=sys.stderr)
    sys.exit(1)

for root, _, files in list(os.walk(extract_dir)):
    for name in files:
        full = os.path.join(root, name)
        low = name.lower()
        if low.endswith((".tar.gz", ".tgz", ".tar", ".tar.xz")):
            sub = full + "_extracted"
            os.makedirs(sub, exist_ok=True)
            try:
                with tarfile.open(full, "r:*") as tf:
                    tf.extractall(sub)
            except (tarfile.TarError, OSError):
                pass
        elif low.endswith(".zip"):
            sub = full + "_extracted"
            os.makedirs(sub, exist_ok=True)
            try:
                with zipfile.ZipFile(full, "r") as nzf:
                    nzf.extractall(sub)
            except (zipfile.BadZipFile, OSError):
                pass

elf_files = []
all_files = []
for root, _, files in os.walk(extract_dir):
    for name in files:
        full = os.path.join(root, name)
        if not os.path.isfile(full) or os.path.islink(full):
            continue
        all_files.append(os.path.relpath(full, extract_dir))
        low = name.lower()
        if low.endswith(".so") or ".so." in low:
            continue
        try:
            with open(full, "rb") as f:
                hdr = f.read(20)
        except OSError:
            continue
        if len(hdr) >= 20 and hdr[:4] == b"\x7fELF" and hdr[18:20] == expected_bytes:
            elf_type = int.from_bytes(hdr[16:18], "little")
            if elf_type in (2, 3):
                elf_files.append((os.path.getsize(full), name, full))

if not elf_files:
    print("No valid Linux amd64 ELF executable found inside the zip archive.", file=sys.stderr)
    print("Archive contents: " + ", ".join(all_files[:20]), file=sys.stderr)
    sys.exit(1)

def sort_key(item):
    size, name, _ = item
    low = name.lower()
    is_exact_dc = 1 if ("daggerconnect" in low and "launcher" not in low) else 0
    is_dagger = 1 if ("dagger" in low and "launcher" not in low) else 0
    not_only_patcher = 1 if not ("patcher" in low and "dagger" not in low) else 0
    return (is_exact_dc, is_dagger, not_only_patcher, size)

elf_files.sort(key=sort_key, reverse=True)
chosen_size, chosen_name, chosen_path = elf_files[0]

tmp_out = target_bin + ".new"
shutil.copy2(chosen_path, tmp_out)
os.chmod(tmp_out, 0o755)
os.replace(tmp_out, target_bin)

launcher_candidates = [p for _, n, p in elf_files if "launcher" in n.lower() and p != chosen_path]
if link_bin and link_bin != target_bin:
    tmp_l = link_bin + ".new"
    if os.path.lexists(tmp_l):
        os.unlink(tmp_l)
    if launcher_candidates:
        shutil.copy2(launcher_candidates[0], tmp_l)
        os.chmod(tmp_l, 0o755)
    else:
        os.symlink(target_bin, tmp_l)
    os.replace(tmp_l, link_bin)

print(f"  Installed executable: {chosen_name} ({chosen_size / (1024 * 1024):.2f} MB) -> {target_bin}")
PY
    then
        rm -rf "$tmp_zip" "$tmp_dir"
        warn "Failed to extract a valid amd64 ELF binary from the downloaded zip."
        return 1
    fi

    printf '%s\n' "$BINARY_ZIP_URL" > "$LAUNCHER_STAMP" 2>/dev/null || true
    rm -rf "$tmp_zip" "$tmp_dir"
    return 0
}

restart_running_services_after_binary_update() {
    mapfile -t SERVICES < <(list_services)
    local running=() svc
    for svc in "${SERVICES[@]}"; do
        systemctl is-active --quiet "$svc" && running+=("$svc")
    done
    [ ${#running[@]} -eq 0 ] && return 0

    for svc in "${running[@]}"; do
        step "Restarting ${svc} with ${OFFLINE_VERSION} binary..."
        systemctl restart "$svc"
        sleep 2
        if systemctl is-active --quiet "$svc"; then
            ok "${svc} is running."
        else
            warn "${svc} failed to start -- check: journalctl -u ${svc}"
        fi
    done
}

ensure_launcher() {
    local auto_restart="${1:-false}" current_src=""
    [ -f "$LAUNCHER_STAMP" ] && current_src=$(cat "$LAUNCHER_STAMP" 2>/dev/null)
    if [ -x "$LAUNCHER" ] && [ "$current_src" = "$BINARY_ZIP_URL" ]; then
        ok "Offline binary ready : ${LAUNCHER} (${OFFLINE_VERSION})"
        return 0
    fi
    if [ -x "$LAUNCHER" ]; then
        info "Replacing existing binary with ${OFFLINE_VERSION}..."
    else
        info "Binary not found locally; installing ${OFFLINE_VERSION}..."
    fi
    if download_offline_binary; then
        ok "Binary installed : ${LAUNCHER} (${OFFLINE_VERSION})"
        [ "$auto_restart" = "true" ] && restart_running_services_after_binary_update
        return 0
    fi
    error "Failed to install binary -- check network/DNS, or place the Linux amd64 binary at ${LAUNCHER}, chmod +x it, and re-run."
}

update_launcher() {
    hr "Reinstall / Update Offline Binary (${OFFLINE_VERSION})"
    echo ""

    step "Downloading offline package..."
    if ! download_offline_binary; then
        error "Download/extraction failed -- check network/DNS. Existing binary was left untouched."
    fi
    ok "Binary installed : ${LAUNCHER} (${OFFLINE_VERSION})"

    mapfile -t SERVICES < <(list_services)
    local running=()
    for svc in "${SERVICES[@]}"; do
        systemctl is-active --quiet "$svc" && running+=("$svc")
    done

    if [ ${#running[@]} -eq 0 ]; then
        info "No running services to restart. The updated binary will be used on next start."
        return 0
    fi

    echo ""
    echo "    Currently running: ${running[*]}"
    echo ""
    ask RESTART_NOW "Restart these services now? (y/n)" "y"
    if [ "$RESTART_NOW" = "y" ] || [ "$RESTART_NOW" = "Y" ]; then
        for svc in "${running[@]}"; do
            step "Restarting ${svc} ..."
            systemctl restart "$svc"
            sleep 2
            if systemctl is-active --quiet "$svc"; then ok "Running."; else warn "Failed to start -- check: journalctl -u ${svc}"; fi
        done
    else
        warn "Not restarted -- restart manually when ready (menu option 4, or 'systemctl restart <service>')."
    fi
}

ask_ports() {
    local default_type=tcp ptype _p parsed normalized previous duplicate
    local -a _parts
    echo ""
    info "Port mappings: 8080 or 8080=80, separated by commas. Blank to finish."
    PORTS=()
    while true; do
        ask P "Port" ""
        [ -z "$P" ] && break
        while true; do
            ask ptype "Type for '$P' - tcp or udp" "$default_type"
            ptype="$(echo "$ptype" | tr '[:upper:]' '[:lower:]')"
            case "$ptype" in
                tcp|udp) break ;;
                *) warn "Please type 'tcp' or 'udp'." ;;
            esac
        done
        IFS="," read -ra _parts <<< "$P"
        for _p in "${_parts[@]}"; do
            _p="${_p// /}"
            [ -z "$_p" ] && continue
            [[ "$_p" == */* ]] || _p="${_p}/${ptype}"
            if ! parsed=$(parse_port_entry "$_p"); then
                warn "Invalid mapping: $_p. Use ports 1-65535 and tcp/udp/both."
                continue
            fi
            local protocol bind target
            IFS='|' read -r protocol bind target <<< "$parsed"
            normalized="${bind}=${target}/${protocol}"
            duplicate=false
            for previous in "${PORTS[@]}"; do
                if [ "$previous" = "$normalized" ]; then duplicate=true; break; fi
                if [[ "$previous" == "$bind="* ]] &&
                   { [[ "$previous" == */both ]] || [ "$protocol" = both ] || [[ "$previous" == */"$protocol" ]]; }; then
                    warn "Port ${bind}/${protocol} already has a mapping."
                    duplicate=true
                    break
                fi
            done
            [ "$duplicate" = true ] || PORTS+=("$normalized")
        done
    done
    if [ ${#PORTS[@]} -eq 0 ]; then
        info "No port mappings."
    fi
}

parse_port_entry() {
    local entry="$1" ptype="tcp" pbind ptarget
    if [[ "$entry" == */* ]]; then
        ptype="${entry##*/}"
        entry="${entry%/*}"
        ptype="$(echo "$ptype" | tr '[:upper:]' '[:lower:]')"
        case "$ptype" in
            tcp|udp|both) ;;
            any) ptype=both ;;
            *) return 1 ;;
        esac
    fi
    if [[ "$entry" == *=* ]]; then
        pbind="${entry%%=*}"
        ptarget="${entry#*=}"
    else
        pbind="$entry"
        ptarget="$entry"
    fi
    [[ "$pbind" =~ ^[0-9]{1,5}$ && "$ptarget" =~ ^[0-9]{1,5}$ ]] || return 1
    pbind=$((10#$pbind)); ptarget=$((10#$ptarget))
    (( pbind >= 1 && pbind <= 65535 && ptarget >= 1 && ptarget <= 65535 )) || return 1
    printf '%s|%s|%s\n' "$ptype" "$pbind" "$ptarget"
}

build_ports_json() {
    local first=1 p ptype pbind ptarget parsed
    for p in "$@"; do
        parsed=$(parse_port_entry "$p") || return 1
        IFS='|' read -r ptype pbind ptarget <<< "$parsed"
        if [ "$first" = "1" ]; then
            printf '    { "type": "%s", "bind": "0.0.0.0:%s", "target": "127.0.0.1:%s" }' "$ptype" "$pbind" "$ptarget"
            first=0
        else
            printf ',\n    { "type": "%s", "bind": "0.0.0.0:%s", "target": "127.0.0.1:%s" }' "$ptype" "$pbind" "$ptarget"
        fi
    done
    echo ""
}

build_ports_yaml() {
    local p ptype pbind ptarget parsed
    for p in "$@"; do
        parsed=$(parse_port_entry "$p") || return 1
        IFS='|' read -r ptype pbind ptarget <<< "$parsed"
        printf '      - type: "%s"\n        bind: "0.0.0.0:%s"\n        target: "127.0.0.1:%s"\n' "$ptype" "$pbind" "$ptarget"
    done
}

SOCKS5_ENABLED="false"
SOCKS5_BIND=""

CLIENT_CONN_POOL="12"

virtual_ip_tool() {
    python3 -c '
import glob, ipaddress, json, sys
mode, directory, current = sys.argv[1:4]
nets, names = [], set()
for path in glob.glob(directory + "/*.json"):
    if path == current:
        continue
    try:
        with open(path, encoding="utf-8") as handle:
            v = json.load(handle).get("virtual_ip") or {}
        if v.get("enabled"):
            names.add(v.get("name") or "dcvip0")
            nets.append(ipaddress.ip_interface(v["local"]).network)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        pass
if mode == "name":
    print(next("dcvip%d" % i for i in range(1000) if "dcvip%d" % i not in names))
elif mode == "free":
    print(next(i for i in range(256) if not any(ipaddress.ip_network("10.88.%d.0/30" % i).overlaps(n) for n in nets)))
else:
    try:
        local, peer = (ipaddress.ip_interface(a + "/30") for a in sys.argv[4:6])
        ok = (local.version == 4 and peer.version == 4 and local.network == peer.network and local.ip != peer.ip
              and all(i.ip.is_private and not i.ip.is_loopback and not i.ip.is_link_local
                      and i.ip not in (i.network.network_address, i.network.broadcast_address) for i in (local, peer)))
        if not ok:
            sys.exit(1)
        if any(local.network.overlaps(n) for n in nets):
            sys.exit(2)
    except ValueError:
        sys.exit(1)
' "$1" "$CONFIG_DIR" "$CONFIG" "${@:2}"
}

ask_virtual_ip() {
    local role="$1" free mine=1 other=2 rc
    VIP_ENABLED="false"
    [ "$TRANSPORT" = "tun" ] && return 0
    echo ""
    echo -e "  ${BOLD}Virtual IP:${NC}"
    echo ""
    info "A private IP pair between the two servers of this tunnel; programs on them"
    info "reach each other directly on it. Enable it on BOTH ends."
    ask VIP_CHOICE "Enable Virtual IP? (y/n)" "n"
    case "$VIP_CHOICE" in y|Y) ;; *) return 0 ;; esac
    [ "$role" = "server" ] || { mine=2; other=1; }
    free=$(virtual_ip_tool free) || error "Cannot choose a Virtual IP pair."
    info "The other end must use the same two addresses, swapped."
    while true; do
        ask VIP_LOCAL "Virtual IP of THIS server" "10.88.${free}.${mine}"
        ask VIP_PEER  "Virtual IP of the OTHER server" "10.88.${free}.${other}"
        VIP_LOCAL="${VIP_LOCAL%%/*}"; VIP_PEER="${VIP_PEER%%/*}"
        rc=0
        virtual_ip_tool check "$VIP_LOCAL" "$VIP_PEER" || rc=$?
        [ "$rc" -eq 0 ] && break
        if [ "$rc" -eq 2 ]; then
            warn "That range is already used by another tunnel on this server."
        else
            warn "Use two private IPv4 addresses of one /30, e.g. 10.88.0.1 and 10.88.0.2."
        fi
    done
    VIP_NAME=$(virtual_ip_tool name) || error "Cannot choose a Virtual IP device name."
    VIP_ENABLED="true"
}

apply_virtual_ip() {
    [ "${VIP_ENABLED:-false}" = "true" ] || return 0
    python3 -c '
import json, os, sys
path, name, local, peer, mtu = sys.argv[1:]
with open(path, encoding="utf-8") as handle:
    doc = json.load(handle)
doc["virtual_ip"] = {"enabled": True, "name": name, "local": local + "/30", "peer": peer + "/30", "mtu": int(mtu)}
tmp = path + ".vip"
with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as handle:
    json.dump(doc, handle, indent=2)
    handle.write("\n")
os.replace(tmp, path)
' "$CONFIG" "$VIP_NAME" "$VIP_LOCAL" "$VIP_PEER" "${VIP_MTU:-1280}" || warn "Virtual IP could not be added to the config."
}

show_virtual_ip_summary() {
    [ "${VIP_ENABLED:-false}" = "true" ] || return 0
    echo -e "  Virtual IP: ${BOLD}${VIP_LOCAL}${NC}  other end ${BOLD}${VIP_PEER}${NC}  ${DIM}(device ${VIP_NAME}, MTU ${VIP_MTU:-1280}; set the mirrored pair there)${NC}"
}

ask_socks5() {
    echo ""
    echo -e "  ${BOLD}Standalone SOCKS5 Proxy:${NC}"
    echo ""
    ask SOCKS5_CHOICE "Enable SOCKS5 proxy? (y/n)" "n"
    if [ "$SOCKS5_CHOICE" = "y" ] || [ "$SOCKS5_CHOICE" = "Y" ]; then
        SOCKS5_ENABLED="true"
        ask SOCKS5_BIND "SOCKS5 bind address  (keep on 127.0.0.1 unless you add auth)" "127.0.0.1:6060"
    else
        SOCKS5_ENABLED="false"
        SOCKS5_BIND=""
    fi
}

ask_num_range() {
    local __var="$1" prompt="$2" def="$3" lo="$4" hi="$5" val
    while true; do
        ask val "$prompt" "$def"
        case "$val" in
            ''|*[!0-9]*) warn "Enter a whole number." ; continue ;;
        esac
        if [ "${#val}" -gt 9 ]; then
            warn "Number is too large."
            continue
        fi
        val=$((10#$val))
        if [ "$val" -lt "$lo" ] || [ "$val" -gt "$hi" ]; then
            warn "Out of range — expected ${lo}..${hi}."
            continue
        fi
        printf -v "$__var" '%s' "$val"
        return
    done
}

ask_tun_encapsulation() {
    printf '\n  TUN encapsulation\n    1) tcp\n    2) udp\n    3) icmp\n    4) gre\n    5) ipip\n    6) bip\n\n'
    while true; do
        ask TUN_PROFILE_CHOICE "Profile (match both ends)" 1
        case "$TUN_PROFILE_CHOICE" in
            1|tcp)  TUN_PROFILE=tcp;  break ;;
            2|udp)  TUN_PROFILE=udp;  break ;;
            3|icmp) TUN_PROFILE=icmp; break ;;
            4|gre)  TUN_PROFILE=gre;  break ;;
            5|ipip) TUN_PROFILE=ipip; break ;;
            6|bip)  TUN_PROFILE=bip;  break ;;
            *) warn "Choose 1-6." ;;
        esac
    done
    TUN_ENCAP=ipx
    TUN_L4_PORT=""
    case "$TUN_PROFILE" in
        tcp|udp)
            TUN_L4_PORT="${DEFAULT_TUNNEL_PORT}"
            info "TUN service port : ${TUN_L4_PORT}  (fixed)"
            ;;
    esac
    return 0
}

quantum_profile_json() {
    if [ "${QM_PROFILE:-}" = gaming ]; then
        printf ',\n    "profile": "gaming"'
    fi
    return 0
}

quantum_profile_yaml() {
    if [ "${QM_PROFILE:-}" = gaming ]; then
        printf '\n  profile: gaming'
    fi
    return 0
}

ask_quantum_settings() {
    ask_num_range QM_MTU "MTU" 1350 512 9000
    while true; do
        ask QM_BLOCK "Header cipher (salsa20/aes/none; match both ends)" salsa20
        case "$QM_BLOCK" in
            aes|salsa20|none) break ;;
            *) warn "Choose aes, salsa20 or none." ;;
        esac
    done
}

ask_server_endpoint() {
    while true; do
        ask SERVER_ADDR "Server IPv4" ""
        SERVER_IP="${SERVER_ADDR%%:*}"
        if ! validate_ip "$SERVER_IP"; then
            warn "Enter a valid IPv4 address (port ${DEFAULT_TUNNEL_PORT} is set automatically)."
            continue
        fi
        if [ "$TRANSPORT" = dc6 ] && ! validate_transport_ip "$SERVER_IP" 4 client; then
            warn "Enter a unicast IPv4 address."
            continue
        fi
        SERVER_PORT="${DEFAULT_TUNNEL_PORT}"
        break
    done
    info "Server Endpoint : ${SERVER_IP}:${SERVER_PORT}  (fixed tunnel port)"
}

ask_tun_liveness() {
    local device_default
    device_default="dc$(printf '%s' "$SERVICE_NAME" | cksum | awk '{print $1}')"
    while true; do
        ask TUN_NAME "TUN device name (unique for this profile)" "$device_default"
        [[ "$TUN_NAME" =~ ^[A-Za-z0-9_-]{1,15}$ ]] && break
        warn "Use 1-15 letters, digits, underscores or hyphens."
    done
    ask_num_range TUN_HEARTBEAT_SEC "Heartbeat interval (sec)" 10 1 60
    local min_idle=$((TUN_HEARTBEAT_SEC * 3))
    local default_idle=90
    [ "$default_idle" -lt "$min_idle" ] && default_idle=$min_idle
    ask_num_range TUN_IDLE_TIMEOUT_SEC "Peer silence before confirmation (sec)" "$default_idle" "$min_idle" 3600
}

build_socks5_json() {
    printf '  "socks5": {\n    "enabled": %s,\n    "bind": "%s"\n  },\n' "$SOCKS5_ENABLED" "$SOCKS5_BIND"
}

build_socks5_yaml() {
    printf 'socks5:\n  enabled: %s\n  bind: "%s"\n\n' "$SOCKS5_ENABLED" "$SOCKS5_BIND"
}

build_dc_json() {
    printf '  "profile_id": "%s"\n' "${PAIR_PROFILE_ID:-default}"
}

build_dc_yaml() {
    printf 'profile_id: "%s"\n' "${PAIR_PROFILE_ID:-default}"
}

write_native_dc_config() {
    local role="$1" transport="$2" endpoint="$3" license_addr="$4" ipv6_addr="$5" psk="$6"
    shift 6
    local common maps socks tmp
    common="{$(build_dc_json)}"
    maps=$(build_ports_json "$@") || error "Invalid port mapping; config unchanged."
    maps="[$maps]"
    socks="{$(build_socks5_json)\"_end\":0}"
    if [ ! -d "$CONFIG_DIR" ]; then
        mkdir -p "$CONFIG_DIR" || error "Cannot create config directory."
    fi
    tmp=$(umask 077; mktemp "${CONFIG}.XXXXXX") || error "Cannot create temporary config."
    if ! DC_LOG_LEVEL="${TUNNEL_LOG_LEVEL:-info}" \
         DC_RETRY_INTERVAL="${TUNNEL_RETRY_INTERVAL:-2}" \
         DC_DIAL_TIMEOUT="${TUNNEL_DIAL_TIMEOUT:-10}" \
         python3 -c '
import ipaddress, json, os, sys
role, transport, endpoint, license_addr, ipv6_addr, psk, common, maps, socks, pool = sys.argv[1:]
def address(value, family, wildcard=False):
    host, port = value.rsplit(":", 1)
    if family == 6:
        if not (host.startswith("[") and host.endswith("]")): raise ValueError("IPv6 brackets required")
        host = host[1:-1]
    ip = ipaddress.ip_address(host)
    if ("%" in host or ip.version != family or ip.is_multicast or ip.is_loopback or ip.is_link_local
        or (ip.is_unspecified and not wildcard) or (family == 6 and ip.ipv4_mapped is not None)
        or str(ip) == "255.255.255.255" or not port.isascii() or not port.isdigit() or not 1 <= int(port) <= 65535):
        raise ValueError("invalid transport endpoint")
    return int(port)
if role not in ("server", "client") or transport != "dc6" or not psk:
    raise ValueError("invalid transport configuration")
port = address(endpoint, 6 if transport == "dc6" else 4, role == "server" and transport == "dc6")
doc = json.loads(common)
doc.update(mode=role, transport=transport, psk=psk, log_level=os.environ.get("DC_LOG_LEVEL", "info"))
if role == "server":
    mappings = json.loads(maps)
    for m in mappings:
        for key in ("bind", "target"):
            mp = m[key].rsplit(":", 1)[-1]
            if not mp.isascii() or not mp.isdigit() or not 1 <= int(mp) <= 65535:
                raise ValueError("mapped ports must be 1..65535")
    doc["listeners"] = [dict(addr=endpoint, transport=transport, maps=mappings)]
    doc["socks5"] = json.loads(socks)["socks5"]
else:
    address(license_addr, 4)
    pool = int(pool)
    if not 1 <= pool <= 256: raise ValueError("invalid connection pool")
    path = dict(
        transport=transport,
        addr=license_addr,
        connection_pool=pool,
        retry_interval=int(os.environ.get("DC_RETRY_INTERVAL", "2")),
        dial_timeout=int(os.environ.get("DC_DIAL_TIMEOUT", "10")),
    )
    if transport == "dc6":
        address(ipv6_addr, 6)
        path["ipv6_addr"] = ipv6_addr
    doc["paths"] = [path]
print(json.dumps(doc, indent=2))
' "$role" "$transport" "$endpoint" "$license_addr" "$ipv6_addr" "$psk" \
        "$common" "$maps" "$socks" "${CLIENT_CONN_POOL:-8}" > "$tmp"; then
        rm -f "$tmp"
        error "Invalid transport configuration; existing config left unchanged."
    fi
    mv -f "$tmp" "$CONFIG" || error "Cannot install configuration."
}

write_server_config_dc6() {
    local port="$1" psk="$2" ipv6="$3"
    shift 3
    write_native_dc_config server dc6 "[${ipv6}]:${port}" "" "" "$psk" "$@"
}

write_client_config_dc6() {
    write_native_dc_config client dc6 "[$4]:$2" "$1:$2" "[$4]:$2" "$3"
}

write_server_config_tcp() {
    local port="$1" psk="$2"
    shift 2
    local ports_json ports_yaml
    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "server",
  "transport": "tcp",
  "psk": "%s",
  "log_level": "%s",
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "transport": "tcp",
      "maps": [
%s
      ]
    }
  ],
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_json"; build_socks5_json; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: server
transport: tcp
psk: "%s"
log_level: %s
listeners:
- addr: "0.0.0.0:%s"
    transport: tcp
    maps:
%s
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_yaml"; build_socks5_yaml; build_dc_yaml; } > "$CONFIG"
    fi
}

finalize_nova_config() {
    python3 - "$CONFIG" "$CONFIG_FMT" <<'PY'
import json, re, sys
file, fmt = sys.argv[1:]
text = open(file, encoding="utf-8").read()
if fmt == "json":
    data = json.loads(text)
    data["transport"] = "nova"
    for entry in data.get("listeners", []) + data.get("paths", []):
        entry["transport"] = "nova"
    text = json.dumps(data, indent=2) + "\n"
else:
    text = re.sub(r'(?m)^(\s*(?:- )?transport:)\s*"?tcp"?\s*$', r'\1 nova', text)
with open(file, "w", encoding="utf-8") as out:
    out.write(text)
PY
}

write_server_config_nova() { write_server_config_tcp "$@" && finalize_nova_config; }
write_client_config_nova() { write_client_config_tcp "$@" && finalize_nova_config; }

write_client_config_tcp() {
    local server_ip="$1" server_port="$2" psk="$3"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "client",
  "transport": "tcp",
  "psk": "%s",
  "log_level": "%s",
  "paths": [
    {
      "transport": "tcp",
      "addr": "%s:%s",
      "connection_pool": %s,
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT"; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: client
transport: tcp
psk: "%s"
log_level: %s
paths:
- transport: tcp
    addr: "%s:%s"
    connection_pool: %s
    retry_interval: %s
    dial_timeout: %s

' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT"; build_dc_yaml; } > "$CONFIG"
    fi
}

write_server_config_ws() {
    local port="$1" psk="$2" ws_path="$3"
    shift 3
    local ports_json ports_yaml
    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "server",
  "transport": "ws",
  "psk": "%s",
  "log_level": "%s",
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "transport": "ws",
      "maps": [
%s
      ]
    }
  ],
  "ws_settings": {
    "path": "%s"
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_json" "$ws_path"; build_socks5_json; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: server
transport: ws
psk: "%s"
log_level: %s
listeners:
- addr: "0.0.0.0:%s"
    transport: ws
    maps:
%s
ws_settings:
  path: "%s"

' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_yaml" "$ws_path"; build_socks5_yaml; build_dc_yaml; } > "$CONFIG"
    fi
}

write_client_config_ws() {
    local server_ip="$1" server_port="$2" psk="$3" ws_path="$4"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "client",
  "transport": "ws",
  "psk": "%s",
  "log_level": "%s",
  "paths": [
    {
      "transport": "ws",
      "addr": "%s:%s",
      "connection_pool": %s,
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
  "ws_settings": {
    "path": "%s"
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$ws_path"; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: client
transport: ws
psk: "%s"
log_level: %s
paths:
- transport: ws
    addr: "%s:%s"
    connection_pool: %s
    retry_interval: %s
    dial_timeout: %s

ws_settings:
  path: "%s"

' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$ws_path"; build_dc_yaml; } > "$CONFIG"
    fi
}

write_server_config_wss() {
    local port="$1" psk="$2" ws_path="$3" cert="$4" key="$5"
    shift 5
    local ports_json ports_yaml
    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "server",
  "transport": "wss",
  "psk": "%s",
  "log_level": "%s",
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "transport": "wss",
      "cert_file": "%s",
      "key_file": "%s",
      "maps": [
%s
      ]
    }
  ],
  "ws_settings": {
    "path": "%s"
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$cert" "$key" "$ports_json" "$ws_path"; build_socks5_json; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: server
transport: wss
psk: "%s"
log_level: %s
listeners:
- addr: "0.0.0.0:%s"
    transport: wss
    cert_file: "%s"
    key_file: "%s"
    maps:
%s
ws_settings:
  path: "%s"

' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$cert" "$key" "$ports_yaml" "$ws_path"; build_socks5_yaml; build_dc_yaml; } > "$CONFIG"
    fi
}

write_client_config_wss() {
    local server_ip="$1" server_port="$2" psk="$3" ws_path="$4"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "client",
  "transport": "wss",
  "psk": "%s",
  "log_level": "%s",
  "paths": [
    {
      "transport": "wss",
      "addr": "%s:%s",
      "connection_pool": %s,
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
  "ws_settings": {
    "path": "%s"
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$ws_path"; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: client
transport: wss
psk: "%s"
log_level: %s
paths:
- transport: wss
    addr: "%s:%s"
    connection_pool: %s
    retry_interval: %s
    dial_timeout: %s

ws_settings:
  path: "%s"


' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$ws_path"; build_dc_yaml; } > "$CONFIG"
    fi
}

write_server_config_http() {
    local port="$1" psk="$2" http_domain="$3" http_path="$4"
    shift 4
    local ports_json ports_yaml
    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "server",
  "transport": "http",
  "psk": "%s",
  "log_level": "%s",
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "transport": "http",
      "maps": [
%s
      ]
    }
  ],
  "http_settings": {
    "fake_domain": "%s",
    "path": "%s"
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_json" "$http_domain" "$http_path"; build_socks5_json; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: server
transport: http
psk: "%s"
log_level: %s
listeners:
- addr: "0.0.0.0:%s"
    transport: http
    maps:
%s
http_settings:
  fake_domain: "%s"
  path: "%s"

' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_yaml" "$http_domain" "$http_path"; build_socks5_yaml; build_dc_yaml; } > "$CONFIG"
    fi
}

write_server_config_xhttp() {
    local port="$1" psk="$2" path="$3" secure="$4" cert="$5" key="$6"
    local cdn="$7" cdn_host="$8" cdn_port="$9" cdn_ips="${10}" insecure="${11}"
    local pool="${12}" peer_ip="${13}"
    shift 13
    local ports_json ports_yaml transport edge_json edge_yaml peer_json peer_yaml up_concurrency
    local cert_json cert_yaml

    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    edge_json=$(build_edge_ips_json "$cdn_ips")
    edge_yaml=$(build_edge_ips_yaml "$cdn_ips")
    peer_json=$(build_edge_ips_json "$peer_ip")
    peer_yaml=$(build_edge_ips_yaml "$peer_ip")

    transport="xhttp"
    [ "$secure" = "true" ] && transport="xhttps"
    [ -z "$pool" ] && pool="${XHTTP_CDN_POOL:-12}"
    up_concurrency="${XHTTP_UP_CONCURRENCY:-12}"

    cert_json=""
    cert_yaml=""
    if [ "$cdn" != "true" ] && [ "$secure" = "true" ]; then
        cert_json=$(printf '\n  "cert_file": "%s",\n  "key_file": "%s",' "$cert" "$key")
        cert_yaml=$(printf '\ncert_file: "%s"\nkey_file: "%s"' "$cert" "$key")
    fi

    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        {
        if [ "$cdn" = "true" ]; then
            printf '{
  "mode": "server",
  "transport": "%s",
  "psk": "%s",
  "log_level": "%s",
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "connection_pool": %s,
      "peer_ips": [%s],
      "maps": [
%s
      ]
    }
  ],
  "xhttp": {
    "path": "%s",
    "mode": "auto",
    "up_max_bytes": %s,
    "up_concurrency": %s,
    "buffer_bytes": %s,
    "separate_conns": true,
    "probe_ms": %s,
    "socket_buf_bytes": %s,
    "allow_insecure_tls": %s,
    "cdn": {
      "enabled": true,
      "host": "%s",
      "port": %s,
      "edge_ips": [%s]
    }
  },
' "$transport" "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$pool" "$peer_json" "$ports_json" \
  "$path" "$XHTTP_UP_MAX_BYTES" "$up_concurrency" "$XHTTP_BUFFER_BYTES" "$XHTTP_PROBE_MS" "$XHTTP_SOCKET_BUF_BYTES" \
  "$insecure" "$cdn_host" "$cdn_port" "$edge_json"
        else
            printf '{
  "mode": "server",
  "transport": "%s",
  "psk": "%s",
  "log_level": "%s",%s
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "maps": [
%s
      ]
    }
  ],
  "xhttp": {
    "path": "%s",
    "mode": "auto",
    "up_max_bytes": %s,
    "up_concurrency": %s,
    "buffer_bytes": %s,
    "separate_conns": true,
    "probe_ms": %s,
    "socket_buf_bytes": %s
  },
' "$transport" "$psk" "$TUNNEL_LOG_LEVEL" "$cert_json" "$port" "$ports_json" "$path" \
  "$XHTTP_UP_MAX_BYTES" "$up_concurrency" "$XHTTP_BUFFER_BYTES" "$XHTTP_PROBE_MS" "$XHTTP_SOCKET_BUF_BYTES"
        fi
        build_socks5_json; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        {
        if [ "$cdn" = "true" ]; then
            printf 'mode: server
transport: %s
psk: "%s"
log_level: %s
listeners:
- addr: "0.0.0.0:%s"
    connection_pool: %s
    peer_ips: %s
    maps:
%s
xhttp:
  path: "%s"
  mode: auto
  up_max_bytes: %s
  up_concurrency: %s
  buffer_bytes: %s
  separate_conns: true
  probe_ms: %s
  socket_buf_bytes: %s
  allow_insecure_tls: %s
  cdn:
    enabled: true
    host: "%s"
    port: %s
    edge_ips: %s

' "$transport" "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$pool" "$peer_yaml" "$ports_yaml" \
  "$path" "$XHTTP_UP_MAX_BYTES" "$up_concurrency" "$XHTTP_BUFFER_BYTES" "$XHTTP_PROBE_MS" "$XHTTP_SOCKET_BUF_BYTES" \
  "$insecure" "$cdn_host" "$cdn_port" "$edge_yaml"
        else
            printf 'mode: server
transport: %s
psk: "%s"
log_level: %s%s
listeners:
- addr: "0.0.0.0:%s"
    maps:
%s
xhttp:
  path: "%s"
  mode: auto
  up_max_bytes: %s
  up_concurrency: %s
  buffer_bytes: %s
  separate_conns: true
  probe_ms: %s
  socket_buf_bytes: %s

' "$transport" "$psk" "$TUNNEL_LOG_LEVEL" "$cert_yaml" "$port" "$ports_yaml" "$path" \
  "$XHTTP_UP_MAX_BYTES" "$up_concurrency" "$XHTTP_BUFFER_BYTES" "$XHTTP_PROBE_MS" "$XHTTP_SOCKET_BUF_BYTES"
        fi
        build_socks5_yaml; build_dc_yaml; } > "$CONFIG"
    fi
}

write_client_config_xhttp() {
    local server_ip="$1" server_port="$2" psk="$3" path="$4" mode="$5" secure="$6"
    local insecure="$7" cdn="$8" cdn_host="$9" cdn_port="${10}" cdn_ips="${11}"
    local origin_port="${12}" cert="${13}" key="${14}" public_ip="${15}"
    local transport addr peer_json peer_yaml cert_json cert_yaml up_concurrency

    transport="xhttp"
    [ "$secure" = "true" ] && transport="xhttps"
    up_concurrency="${XHTTP_UP_CONCURRENCY:-12}"

    addr="${server_ip}:${server_port}"
    peer_json=$(build_edge_ips_json "$(echo "$server_ip" | xargs)")
    peer_yaml=$(build_edge_ips_yaml "$(echo "$server_ip" | xargs)")

    cert_json=""
    cert_yaml=""
    if [ "$cdn" = "true" ] && [ -n "$cert" ] && [ -n "$key" ]; then
        cert_json=$(printf '\n  "cert_file": "%s",\n  "key_file": "%s",' "$cert" "$key")
        cert_yaml=$(printf '\ncert_file: "%s"\nkey_file: "%s"' "$cert" "$key")
    fi

    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        {
        if [ "$cdn" = "true" ]; then
            printf '{
  "mode": "client",
  "transport": "%s",
  "psk": "%s",
  "log_level": "%s",%s
  "paths": [
    {
      "addr": "%s",
      "peer_ips": [%s],
      "public_ip": "%s",
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
  "xhttp": {
    "path": "%s",
    "mode": "%s",
    "up_max_bytes": %s,
    "up_concurrency": %s,
    "buffer_bytes": %s,
    "separate_conns": true,
    "probe_ms": %s,
    "socket_buf_bytes": %s,
    "cdn": {
      "enabled": true,
      "origin_bind": "0.0.0.0:%s"
    }
  },
' "$transport" "$psk" "$TUNNEL_LOG_LEVEL" "$cert_json" "$addr" "$peer_json" "$public_ip" \
  "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" \
  "$path" "$mode" "$XHTTP_UP_MAX_BYTES" "$up_concurrency" "$XHTTP_BUFFER_BYTES" "$XHTTP_PROBE_MS" "$XHTTP_SOCKET_BUF_BYTES" "$origin_port"
        else
            printf '{
  "mode": "client",
  "transport": "%s",
  "psk": "%s",
  "log_level": "%s",
  "paths": [
    {
      "addr": "%s",
      "connection_pool": %s,
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
  "xhttp": {
    "path": "%s",
    "mode": "%s",
    "up_max_bytes": %s,
    "up_concurrency": %s,
    "buffer_bytes": %s,
    "separate_conns": true,
    "probe_ms": %s,
    "socket_buf_bytes": %s,
    "allow_insecure_tls": %s
  },
' "$transport" "$psk" "$TUNNEL_LOG_LEVEL" "$addr" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$path" "$mode" \
  "$XHTTP_UP_MAX_BYTES" "$up_concurrency" "$XHTTP_BUFFER_BYTES" "$XHTTP_PROBE_MS" "$XHTTP_SOCKET_BUF_BYTES" "$insecure"
        fi
        build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        {
        if [ "$cdn" = "true" ]; then
            printf 'mode: client
transport: %s
psk: "%s"
log_level: %s%s
paths:
- addr: "%s"
    peer_ips: %s
    public_ip: "%s"
    retry_interval: %s
    dial_timeout: %s

xhttp:
  path: "%s"
  mode: "%s"
  up_max_bytes: %s
  up_concurrency: %s
  buffer_bytes: %s
  separate_conns: true
  probe_ms: %s
  socket_buf_bytes: %s
  cdn:
    enabled: true
    origin_bind: "0.0.0.0:%s"

' "$transport" "$psk" "$TUNNEL_LOG_LEVEL" "$cert_yaml" "$addr" "$peer_yaml" "$public_ip" \
  "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" \
  "$path" "$mode" "$XHTTP_UP_MAX_BYTES" "$up_concurrency" "$XHTTP_BUFFER_BYTES" "$XHTTP_PROBE_MS" "$XHTTP_SOCKET_BUF_BYTES" "$origin_port"
        else
            printf 'mode: client
transport: %s
psk: "%s"
log_level: %s
paths:
- addr: "%s"
    connection_pool: %s
    retry_interval: %s
    dial_timeout: %s

xhttp:
  path: "%s"
  mode: "%s"
  up_max_bytes: %s
  up_concurrency: %s
  buffer_bytes: %s
  separate_conns: true
  probe_ms: %s
  socket_buf_bytes: %s
  allow_insecure_tls: %s

' "$transport" "$psk" "$TUNNEL_LOG_LEVEL" "$addr" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$path" "$mode" \
  "$XHTTP_UP_MAX_BYTES" "$up_concurrency" "$XHTTP_BUFFER_BYTES" "$XHTTP_PROBE_MS" "$XHTTP_SOCKET_BUF_BYTES" "$insecure"
        fi
        build_dc_yaml; } > "$CONFIG"
    fi
}

write_server_config_https() {
    local port="$1" psk="$2" http_domain="$3" http_path="$4" cert="$5" key="$6"
    shift 6
    local ports_json ports_yaml
    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "server",
  "transport": "https",
  "psk": "%s",
  "log_level": "%s",
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "transport": "https",
      "cert_file": "%s",
      "key_file": "%s",
      "maps": [
%s
      ]
    }
  ],
  "http_settings": {
    "fake_domain": "%s",
    "path": "%s"
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$cert" "$key" "$ports_json" "$http_domain" "$http_path"; build_socks5_json; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: server
transport: https
psk: "%s"
log_level: %s
listeners:
- addr: "0.0.0.0:%s"
    transport: https
    cert_file: "%s"
    key_file: "%s"
    maps:
%s
http_settings:
  fake_domain: "%s"
  path: "%s"

' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$cert" "$key" "$ports_yaml" "$http_domain" "$http_path"; build_socks5_yaml; build_dc_yaml; } > "$CONFIG"
    fi
}

write_client_config_https() {
    local server_ip="$1" server_port="$2" psk="$3" http_domain="$4" http_path="$5"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "client",
  "transport": "https",
  "psk": "%s",
  "log_level": "%s",
  "paths": [
    {
      "transport": "https",
      "addr": "%s:%s",
      "connection_pool": %s,
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
  "http_settings": {
    "fake_domain": "%s",
    "path": "%s"
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$http_domain" "$http_path"; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: client
transport: https
psk: "%s"
log_level: %s
paths:
- transport: https
    addr: "%s:%s"
    connection_pool: %s
    retry_interval: %s
    dial_timeout: %s

http_settings:
  fake_domain: "%s"
  path: "%s"


' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$http_domain" "$http_path"; build_dc_yaml; } > "$CONFIG"
    fi
}

write_server_config_quantum() {
    local port="$1" psk="$2" mtu="$3" block="$4"
    shift 4
    local ports_json ports_yaml
    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "server",
  "transport": "quantum",
  "psk": "%s",
  "log_level": "%s",
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "transport": "quantum",
      "maps": [
%s
      ]
    }
  ],
  "quantum": {
    "mtu": %s,
    "block": "%s"%s
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_json" "$mtu" "$block" "$(quantum_profile_json)"; build_socks5_json; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: server
transport: quantum
psk: "%s"
log_level: %s
listeners:
- addr: "0.0.0.0:%s"
    transport: quantum
    maps:
%s
quantum:
  mtu: %s
  block: "%s"%s

' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_yaml" "$mtu" "$block" "$(quantum_profile_yaml)"; build_socks5_yaml; build_dc_yaml; } > "$CONFIG"
    fi
}

write_client_config_quantum() {
    local server_ip="$1" server_port="$2" psk="$3" mtu="$4" block="$5"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "client",
  "transport": "quantum",
  "psk": "%s",
  "log_level": "%s",
  "paths": [
    {
      "transport": "quantum",
      "addr": "%s:%s",
      "connection_pool": %s,
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
  "quantum": {
    "mtu": %s,
    "block": "%s"%s
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$mtu" "$block" "$(quantum_profile_json)"; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: client
transport: quantum
psk: "%s"
log_level: %s
paths:
- transport: quantum
    addr: "%s:%s"
    connection_pool: %s
    retry_interval: %s
    dial_timeout: %s

quantum:
  mtu: %s
  block: "%s"%s

' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$mtu" "$block" "$(quantum_profile_yaml)"; build_dc_yaml; } > "$CONFIG"
    fi
}

write_server_config_quantumplus() {
    local port="$1" psk="$2"
    shift 2
    local ports_json ports_yaml
    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "server",
  "transport": "quantum+",
  "psk": "%s",
  "log_level": "%s",
  "listeners": [
    {
      "addr": "0.0.0.0:%s",
      "transport": "quantum+",
      "maps": [
%s
      ]
    }
  ],
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_json"; build_socks5_json; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: server
transport: "quantum+"
psk: "%s"
log_level: %s
listeners:
- addr: "0.0.0.0:%s"
    transport: "quantum+"
    maps:
%s
' "$psk" "$TUNNEL_LOG_LEVEL" "$port" "$ports_yaml"; build_socks5_yaml; build_dc_yaml; } > "$CONFIG"
    fi
}

write_client_config_quantumplus() {
    local server_ip="$1" server_port="$2" psk="$3"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "client",
  "transport": "quantum+",
  "psk": "%s",
  "log_level": "%s",
  "paths": [
    {
      "transport": "quantum+",
      "addr": "%s:%s",
      "connection_pool": %s,
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT"; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: client
transport: "quantum+"
psk: "%s"
log_level: %s
paths:
- transport: "quantum+"
    addr: "%s:%s"
    connection_pool: %s
    retry_interval: %s
    dial_timeout: %s

' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT"; build_dc_yaml; } > "$CONFIG"
    fi
}

write_client_config_http() {
    local server_ip="$1" server_port="$2" psk="$3" http_domain="$4" http_path="$5"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        { printf '{
  "mode": "client",
  "transport": "http",
  "psk": "%s",
  "log_level": "%s",
  "paths": [
    {
      "transport": "http",
      "addr": "%s:%s",
      "connection_pool": %s,
      "retry_interval": %s,
      "dial_timeout": %s
    }
  ],
  "http_settings": {
    "fake_domain": "%s",
    "path": "%s"
  },
' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$http_domain" "$http_path"; build_dc_json; printf '}\n'; } > "$CONFIG"
    else
        { printf 'mode: client
transport: http
psk: "%s"
log_level: %s
paths:
- transport: http
    addr: "%s:%s"
    connection_pool: %s
    retry_interval: %s
    dial_timeout: %s

http_settings:
  fake_domain: "%s"
  path: "%s"

' "$psk" "$TUNNEL_LOG_LEVEL" "$server_ip" "$server_port" "$CLIENT_CONN_POOL" "$TUNNEL_RETRY_INTERVAL" "$TUNNEL_DIAL_TIMEOUT" "$http_domain" "$http_path"; build_dc_yaml; } > "$CONFIG"
    fi
}

write_server_config_tun() {
    local port="$1" psk="$2" listen_ip="$3" dst_ip="$4" local_addr="$5" remote_addr="$6"
    local encap="$7" profile="$8" iface="$9" spoof_src="${10}" spoof_dst="${11}" dcpi="${12}" tun_name="${13}"
    local heartbeat_sec="${14}" idle_timeout_sec="${15}"
    shift 15
    local ports_json ports_yaml
    ports_json=$(build_ports_json "$@")
    ports_yaml=$(build_ports_yaml "$@")
    [ -z "$tun_name" ] && tun_name="dagger0"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        {
            printf '{\n'
            printf '  "mode": "server",\n'
            printf '  "transport": "tun",\n'
            printf '  "psk": "%s",\n' "$psk"
            printf '  "log_level": "%s",\n' "$TUNNEL_LOG_LEVEL"
            printf '  "listeners": [\n'
            printf '    {\n'
            printf '      "addr": "0.0.0.0:%s",\n' "$port"
            printf '      "transport": "tun",\n'
            printf '      "maps": [\n'
            printf '%s\n' "$ports_json"
            printf '      ]\n'
            printf '    }\n'
            printf '  ],\n'
            printf '  "tun": {\n'
            printf '    "encapsulation": "%s",\n' "$encap"
            printf '    "name": "%s",\n' "$tun_name"
            printf '    "local_addr": "%s",\n' "$local_addr"
            printf '    "remote_addr": "%s",\n' "$remote_addr"
            printf '    "encrypt": true,\n'
            printf '    "heartbeat_sec": %s,\n' "$heartbeat_sec"
            printf '    "idle_timeout_sec": %s\n' "$idle_timeout_sec"
            printf '  },\n'
            printf '  "ipx": {\n'
            printf '    "mode": "server",\n'
            printf '    "profile": "%s",\n' "$profile"
            { [ "$profile" = "tcp" ] || [ "$profile" = "udp" ]; } && [ -n "$TUN_L4_PORT" ] && printf '    "l4_port": %s,\n' "$TUN_L4_PORT"
            printf '    "listen_ip": "%s",\n' "$listen_ip"
            printf '    "dst_ip": "%s",\n' "$dst_ip"
            [ -n "$iface"     ] && printf '    "interface": "%s",\n' "$iface"
            [ "$dcpi" = "yes" ] && printf '    "dcpi_mode": true,\n'
            [ -n "$spoof_src" ] && printf '    "spoof_src_ip": "%s",\n' "$spoof_src"
            [ -n "$spoof_dst" ] && printf '    "spoof_dst_ip": "%s",\n' "$spoof_dst"
            printf '    "sock_buf": %s\n' "${IPX_SOCK_BUF:-4194304}"
            printf '  },\n'
            build_socks5_json
            build_dc_json
            printf '}\n'
        } > "$CONFIG"
    else
        {
            printf 'mode: server\n'
            printf 'transport: tun\n'
            printf 'psk: "%s"\n' "$psk"
            printf 'log_level: %s\n' "$TUNNEL_LOG_LEVEL"
            printf 'listeners:\n'
            printf '  - addr: "0.0.0.0:%s"\n' "$port"
            printf '    transport: tun\n'
            if [ -n "$ports_yaml" ]; then
                printf '    maps:\n'
                printf '%s\n' "$ports_yaml"
            else
                printf '    maps: []\n'
            fi
            printf 'tun:\n'
            printf '  encapsulation: "%s"\n' "$encap"
            printf '  name: "%s"\n' "$tun_name"
            printf '  local_addr: "%s"\n' "$local_addr"
            printf '  remote_addr: "%s"\n' "$remote_addr"
            printf '  encrypt: true\n'
            printf '  heartbeat_sec: %s\n' "$heartbeat_sec"
            printf '  idle_timeout_sec: %s\n\n' "$idle_timeout_sec"
            printf 'ipx:\n'
            printf '  mode: server\n'
            printf '  profile: "%s"\n' "$profile"
            { [ "$profile" = "tcp" ] || [ "$profile" = "udp" ]; } && [ -n "$TUN_L4_PORT" ] && printf '  l4_port: %s\n' "$TUN_L4_PORT"
            printf '  listen_ip: "%s"\n' "$listen_ip"
            printf '  dst_ip: "%s"\n' "$dst_ip"
            [ -n "$iface"     ] && printf '  interface: "%s"\n' "$iface"
            [ "$dcpi" = "yes" ] && printf '  dcpi_mode: true\n'
            [ -n "$spoof_src" ] && printf '  spoof_src_ip: "%s"\n' "$spoof_src"
            [ -n "$spoof_dst" ] && printf '  spoof_dst_ip: "%s"\n' "$spoof_dst"
            printf '  sock_buf: %s\n\n' "${IPX_SOCK_BUF:-4194304}"
            build_socks5_yaml
            build_dc_yaml
        } > "$CONFIG"
    fi
}

write_client_config_tun() {
    local server_port="$1" psk="$2" listen_ip="$3" dst_ip="$4" local_addr="$5" remote_addr="$6"
    local encap="$7" profile="$8" iface="$9" spoof_src="${10}" spoof_dst="${11}" dcpi="${12}" tun_name="${13}"
    local heartbeat_sec="${14}" idle_timeout_sec="${15}"
    [ -z "$tun_name" ] && tun_name="dagger0"
    mkdir -p "$CONFIG_DIR"
    if [ "$CONFIG_FMT" = "json" ]; then
        {
            printf '{\n'
            printf '  "mode": "client",\n'
            printf '  "transport": "tun",\n'
            printf '  "psk": "%s",\n' "$psk"
            printf '  "log_level": "%s",\n' "$TUNNEL_LOG_LEVEL"
            printf '  "paths": [\n'
            printf '    {\n'
            printf '      "transport": "tun",\n'
            printf '      "addr": "%s:%s",\n' "$dst_ip" "$server_port"
            printf '      "retry_interval": %s,\n' "$TUNNEL_RETRY_INTERVAL"
            printf '      "dial_timeout": 30\n'
            printf '    }\n'
            printf '  ],\n'
            printf '  "tun": {\n'
            printf '    "encapsulation": "%s",\n' "$encap"
            printf '    "name": "%s",\n' "$tun_name"
            printf '    "local_addr": "%s",\n' "$local_addr"
            printf '    "remote_addr": "%s",\n' "$remote_addr"
            printf '    "encrypt": true,\n'
            printf '    "heartbeat_sec": %s,\n' "$heartbeat_sec"
            printf '    "idle_timeout_sec": %s\n' "$idle_timeout_sec"
            printf '  },\n'
            printf '  "ipx": {\n'
            printf '    "mode": "client",\n'
            printf '    "profile": "%s",\n' "$profile"
            { [ "$profile" = "tcp" ] || [ "$profile" = "udp" ]; } && [ -n "$TUN_L4_PORT" ] && printf '    "l4_port": %s,\n' "$TUN_L4_PORT"
            printf '    "listen_ip": "%s",\n' "$listen_ip"
            printf '    "dst_ip": "%s",\n' "$dst_ip"
            [ -n "$iface"     ] && printf '    "interface": "%s",\n' "$iface"
            [ "$dcpi" = "yes" ] && printf '    "dcpi_mode": true,\n'
            [ -n "$spoof_src" ] && printf '    "spoof_src_ip": "%s",\n' "$spoof_src"
            [ -n "$spoof_dst" ] && printf '    "spoof_dst_ip": "%s",\n' "$spoof_dst"
            printf '    "sock_buf": %s\n' "${IPX_SOCK_BUF:-4194304}"
            printf '  },\n'
            build_dc_json
            printf '}\n'
        } > "$CONFIG"
    else
        {
            printf 'mode: client\n'
            printf 'transport: tun\n'
            printf 'psk: "%s"\n' "$psk"
            printf 'log_level: %s\n' "$TUNNEL_LOG_LEVEL"
            printf 'paths:\n'
            printf '  - transport: tun\n'
            printf '    addr: "%s:%s"\n' "$dst_ip" "$server_port"
            printf '    retry_interval: %s\n' "$TUNNEL_RETRY_INTERVAL"
            printf '    dial_timeout: 30\n\n'
            printf 'tun:\n'
            printf '  encapsulation: "%s"\n' "$encap"
            printf '  name: "%s"\n' "$tun_name"
            printf '  local_addr: "%s"\n' "$local_addr"
            printf '  remote_addr: "%s"\n' "$remote_addr"
            printf '  encrypt: true\n'
            printf '  heartbeat_sec: %s\n' "$heartbeat_sec"
            printf '  idle_timeout_sec: %s\n\n' "$idle_timeout_sec"
            printf 'ipx:\n'
            printf '  mode: client\n'
            printf '  profile: "%s"\n' "$profile"
            { [ "$profile" = "tcp" ] || [ "$profile" = "udp" ]; } && [ -n "$TUN_L4_PORT" ] && printf '  l4_port: %s\n' "$TUN_L4_PORT"
            printf '  listen_ip: "%s"\n' "$listen_ip"
            printf '  dst_ip: "%s"\n' "$dst_ip"
            [ -n "$iface"     ] && printf '  interface: "%s"\n' "$iface"
            [ "$dcpi" = "yes" ] && printf '  dcpi_mode: true\n'
            [ -n "$spoof_src" ] && printf '  spoof_src_ip: "%s"\n' "$spoof_src"
            [ -n "$spoof_dst" ] && printf '  spoof_dst_ip: "%s"\n' "$spoof_dst"
            printf '  sock_buf: %s\n\n' "${IPX_SOCK_BUF:-4194304}"
            build_dc_yaml
        } > "$CONFIG"
    fi
}

config_write_begin() {
    CONFIG_UMASK=$(umask)
    umask 077
    rm -f "${CONFIG}.prev"
    if [ -f "$CONFIG" ]; then
        cp -p "$CONFIG" "${CONFIG}.prev"
    fi
}

config_write_end() {
    umask "$CONFIG_UMASK"
}

install_service() {
    if ! python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$CONFIG" >/dev/null 2>&1; then
        if [ -f "${CONFIG}.prev" ]; then
            mv -f "${CONFIG}.prev" "$CONFIG"
        else
            rm -f "$CONFIG"
        fi
        error "Invalid JSON configuration; service and config unchanged. Check quoted input values."
    fi
    rm -f "${CONFIG}.prev"

    {
        printf '[Unit]\n'
        printf 'Description=DaggerConnect Tunnel (%s) [profile: %s]\n' "$SERVICE_NAME" "$TUNING_PROFILE"
        printf 'After=network-online.target\n'
        printf 'Wants=network-online.target\n'
        printf 'StartLimitIntervalSec=0\n\n'
        printf '[Service]\n'
        printf 'Type=simple\n'
        if [ -n "$GUARD_SCRIPT" ]; then
            printf 'ExecStartPre=-%s up\n' "$GUARD_SCRIPT"
            printf 'ExecStartPost=-%s post\n' "$GUARD_SCRIPT"
            printf 'ExecStopPost=-%s down\n' "$GUARD_SCRIPT"
        fi
        [ -n "$SERVER_PUBLIC_IP" ]  && printf 'Environment=DC_SERVER_PUBLIC_IP=%s\n' "$SERVER_PUBLIC_IP"
        [ -n "$TUNING_GOGC" ]       && printf 'Environment=GOGC=%s\n' "$TUNING_GOGC"
        [ -n "$TUNING_GOMEMLIMIT" ] && printf 'Environment=GOMEMLIMIT=%s\n' "$TUNING_GOMEMLIMIT"
        [ -n "$TUNING_GOMAXPROCS" ] && printf 'Environment=GOMAXPROCS=%s\n' "$TUNING_GOMAXPROCS"
        [ -n "$TUNING_NICE" ] && [ "$TUNING_NICE" != "0" ] && printf 'Nice=%s\n' "$TUNING_NICE"
        printf 'ExecStart=%s -c %s\n' "$LAUNCHER" "$CONFIG"
        printf 'Restart=always\n'
        printf 'RestartSec=5\n'
        printf 'RestartPreventExitStatus=78\n'
        printf 'TimeoutStopSec=20\n'
        printf 'KillSignal=SIGTERM\n'
        printf 'LimitNOFILE=1048576\n'
        printf 'LimitNPROC=infinity\n'
        printf 'LimitMEMLOCK=infinity\n'
        printf 'TasksMax=infinity\n'
        printf 'StandardOutput=journal\n'
        printf 'StandardError=journal\n'
        printf 'SyslogIdentifier=DaggerConnect\n\n'
        printf '[Install]\n'
        printf 'WantedBy=multi-user.target\n'
    } > "$SERVICE_FILE"

    systemctl daemon-reload
    systemctl enable "$SERVICE_NAME" > /dev/null 2>&1
    ok "Service installed: ${SERVICE_NAME}"
}

SERVICE_STARTED="false"
start_service() {
    local waited=0
    SERVICE_STARTED="false"
    systemctl restart "$SERVICE_NAME"
    while [ "$waited" -lt 8 ]; do
        sleep 1
        waited=$((waited + 1))
        systemctl is-active --quiet "$SERVICE_NAME" || break
    done
    if systemctl is-active --quiet "$SERVICE_NAME"; then
        SERVICE_STARTED="true"
        ok "Service is running."
    else
        warn "Service failed to start. Logs:"
        journalctl -u "$SERVICE_NAME" -n 20 --no-pager
    fi
}

show_install_result() {
    echo ""
    if [ "$SERVICE_STARTED" = "true" ]; then
        echo -e "${GREEN}${BOLD}  $1 installed successfully.${NC}"
    else
        echo -e "${YELLOW}${BOLD}  $1 installed, but its service is not running. It retries by itself; see the logs above.${NC}"
    fi
}

list_services() {
    local found=()
    for cfg in "${CONFIG_DIR}"/*.json "${CONFIG_DIR}"/*.yaml; do
        [ -f "$cfg" ] || continue
        local name
        name=$(basename "$cfg")
        name="${name%.*}"
        [ -f "/etc/systemd/system/${name}.service" ] && found+=("${name}.service")
    done
    [ ${#found[@]} -eq 0 ] && return 0
    printf '%s\n' "${found[@]}" | sort -u
}


# ---------------------------------------------------------------------------
# Connection fixes: input validation, firewall ports, tun guard (iptables/MTU)
# ---------------------------------------------------------------------------
DC_GUARD_DIR="/usr/local/lib/daggerconnect"
GUARD_SCRIPT=""

ask_ipv4_required() {
    local __var="$1" prompt="$2" def="${3:-}" v
    while true; do
        ask v "$prompt" "$def"
        v="${v%%/*}"
        v="$(printf '%s' "$v" | tr -d '[:space:]')"
        if validate_ip "$v"; then
            printf -v "$__var" '%s' "$v"
            return 0
        fi
        warn "Enter a valid IPv4 address (e.g. 203.0.113.10)."
    done
}

fix_tun_inner_addrs() {
    while [ "$TUN_LOCAL_IP" = "$TUN_PEER_IP" ]; do
        warn "Both real IPs are ${TUN_PEER_IP}. The peer must be the OTHER server."
        ask_ipv4_required TUN_PEER_IP "Real IP of the other server"
    done
    while true; do
        if validate_ip "$TUN_LOCAL_ADDR" && validate_ip "$TUN_REMOTE_ADDR" &&
           [ "$TUN_LOCAL_ADDR" != "$TUN_REMOTE_ADDR" ] &&
           [ "$TUN_LOCAL_ADDR" != "$TUN_LOCAL_IP" ] && [ "$TUN_LOCAL_ADDR" != "$TUN_PEER_IP" ] &&
           [ "$TUN_REMOTE_ADDR" != "$TUN_LOCAL_IP" ] && [ "$TUN_REMOTE_ADDR" != "$TUN_PEER_IP" ]; then
            break
        fi
        warn "TUN IPs must be two different private IPv4 addresses, not the real server IPs (e.g. 10.0.0.1 and 10.0.0.2)."
        ask_ipv4_required TUN_LOCAL_ADDR  "TUN local IP"
        ask_ipv4_required TUN_REMOTE_ADDR "TUN remote IP"
    done
    if command -v ip >/dev/null 2>&1 && ! local_has_transport_ip "$TUN_LOCAL_IP"; then
        warn "${TUN_LOCAL_IP} is not assigned to any interface on this server."
        warn "Raw tun profiles must listen on this server's own interface IP (see: ip -4 addr)."
    fi
}

firewall_kind() {
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        echo ufw
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        echo firewalld
    elif command -v iptables >/dev/null 2>&1 &&
         iptables -S INPUT 2>/dev/null | grep -qE '^-P INPUT (DROP|REJECT)|-j (DROP|REJECT)'; then
        echo iptables
    else
        echo none
    fi
}

open_firewall_ports() {
    local tcp="$1" udp="$2" kind p proto list failed=0
    [ -z "${tcp}${udp}" ] && return 0
    kind=$(firewall_kind)
    if [ "$kind" = none ]; then
        info "No active local firewall found. If the tunnel still fails, open these in your provider's panel:"
        info "  TCP ${tcp:-none}   UDP ${udp:-none}"
        return 0
    fi
    echo ""
    info "Firewall ${kind} is active. Needed ports: TCP ${tcp:-none}   UDP ${udp:-none}"
    ask FW_OPEN "Open these ports in ${kind} now? (y/n)" "y"
    if [ "$FW_OPEN" != "y" ]; then
        warn "Ports were not opened; the tunnel will not connect until they are."
        return 0
    fi
    for proto in tcp udp; do
        if [ "$proto" = tcp ]; then list="$tcp"; else list="$udp"; fi
        local -a _FWP=()
        IFS=',' read -ra _FWP <<< "$list"
        for p in "${_FWP[@]}"; do
            [ -z "$p" ] && continue
            case "$kind" in
                ufw)
                    ufw allow "${p}/${proto}" >/dev/null 2>&1 ;;
                firewalld)
                    firewall-cmd -q --permanent --add-port="${p/:/-}/${proto}" 2>/dev/null
                    firewall-cmd -q --add-port="${p/:/-}/${proto}" 2>/dev/null ;;
                iptables)
                    iptables -C INPUT -p "$proto" --dport "$p" -j ACCEPT 2>/dev/null ||
                        iptables -I INPUT -p "$proto" --dport "$p" -j ACCEPT 2>/dev/null ;;
            esac || { warn "Could not open ${p}/${proto}."; failed=1; }
        done
    done
    if [ "$kind" = iptables ] && command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 || true
    fi
    [ "$failed" -eq 0 ] && ok "Firewall ports opened (${kind})."
    return 0
}

write_tun_guard() {
    local peer="$1" prof="$2" l4="$3" dev="$4" mtu="1280"
    GUARD_SCRIPT=""
    if ! validate_ip "$peer"; then
        warn "Peer IP for the tun guard is missing; iptables/MTU fixes were skipped."
        return 0
    fi
    mkdir -p "$DC_GUARD_DIR" || return 0
    GUARD_SCRIPT="${DC_GUARD_DIR}/${SERVICE_NAME}-guard.sh"
    {
        printf '#!/bin/bash\n'
        printf '# Generated by DaggerConnect setup for %s\n' "$SERVICE_NAME"
        printf 'PEER="%s"\nPROFILE="%s"\nL4="%s"\nDEV="%s"\nMTU="%s"\nTAG="dc-%s"\n' \
            "$peer" "$prof" "$l4" "$dev" "$mtu" "$SERVICE_NAME"
        cat <<'EOF'
MSS=$((MTU - 40))
rules() {
    # Accept every packet from the peer (raw gre/ipip/bip/icmp packets are dropped by most firewalls).
    echo "filter INPUT -s $PEER -m comment --comment $TAG -j ACCEPT"
    # Stop the kernel from answering raw tunnel packets with ICMP unreachable.
    echo "filter OUTPUT -d $PEER -p icmp --icmp-type destination-unreachable -m comment --comment $TAG -j DROP"
    if [ "$PROFILE" = tcp ] && [ -n "$L4" ]; then
        echo "filter OUTPUT -d $PEER -p tcp --sport $L4 --tcp-flags RST RST -m comment --comment $TAG -j DROP"
        echo "filter OUTPUT -d $PEER -p tcp --dport $L4 --tcp-flags RST RST -m comment --comment $TAG -j DROP"
    fi
    if [ -n "$DEV" ]; then
        # Clamp TCP MSS inside the tunnel so large packets are not silently dropped.
        echo "mangle POSTROUTING -o $DEV -p tcp --tcp-flags SYN,RST SYN -m tcpmss --mss $((MSS + 1)):65535 -m comment --comment $TAG -j TCPMSS --set-mss $MSS"
        echo "mangle PREROUTING -i $DEV -p tcp --tcp-flags SYN,RST SYN -m tcpmss --mss $((MSS + 1)):65535 -m comment --comment $TAG -j TCPMSS --set-mss $MSS"
    fi
}
fw_down() {
    command -v iptables >/dev/null 2>&1 || return 0
    rules | while read -r table chain spec; do
        while iptables -w -t "$table" -D "$chain" $spec 2>/dev/null; do :; done
    done
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd -q --remove-rich-rule="rule family=ipv4 source address=$PEER accept" 2>/dev/null
    fi
}
fw_up() {
    sysctl -q -w net.ipv4.conf.all.rp_filter=2 net.ipv4.conf.default.rp_filter=2 >/dev/null 2>&1
    command -v iptables >/dev/null 2>&1 || return 0
    fw_down
    rules | while read -r table chain spec; do
        iptables -w -t "$table" -I "$chain" 1 $spec 2>/dev/null || echo "guard: rule failed: $table $chain $spec" >&2
    done
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd -q --add-rich-rule="rule family=ipv4 source address=$PEER accept" 2>/dev/null
    fi
}
set_mtu() {
    [ -n "$DEV" ] || return 0
    local i
    for i in $(seq 1 20); do
        if ip link show "$DEV" >/dev/null 2>&1; then
            local cur
            cur=$(cat "/sys/class/net/$DEV/mtu" 2>/dev/null || echo 0)
            # Only lower the MTU; never raise a smaller value chosen by the tunnel itself.
            if [ "${cur:-0}" -gt "$MTU" ]; then
                ip link set dev "$DEV" mtu "$MTU" 2>/dev/null
            fi
            return 0
        fi
        sleep 1
    done
}
case "$1" in
    up)   fw_up ;;
    down) fw_down ;;
    post) set_mtu >/dev/null 2>&1 & ;;
esac
exit 0
EOF
    } > "$GUARD_SCRIPT"
    chmod 0755 "$GUARD_SCRIPT"
    ok "Tun guard installed: ${GUARD_SCRIPT}  (peer ${peer}, MTU ${mtu})"
}

prepare_tunnel_host() {
    GUARD_SCRIPT=""
    local plan tr tcp_ports udp_ports peer prof l4 dev mode nmaps
    plan=$(python3 - "$CONFIG" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
mode = d.get("mode", ""); tr = d.get("transport", "")
tcp, udp = [], []
def lane(p): return p + 256 if p + 256 <= 65535 else p - 257
def port_of(a):
    try: return int(str(a).rsplit(":", 1)[1])
    except Exception: return None
lst = d.get("listeners") or []
first = lst[0] if lst and isinstance(lst[0], dict) else {}
p = port_of(first.get("addr", ""))
maps = first.get("maps") or []
if mode == "server":
    for m in maps:
        b = port_of(m.get("bind", "")); t = m.get("type", "tcp")
        if b:
            if t in ("tcp", "both"): tcp.append(str(b))
            if t in ("udp", "both"): udp.append(str(b))
    if p:
        if tr in ("tcp", "ws", "wss", "http", "https"):
            tcp.append(str(p))
        elif tr in ("xhttp", "xhttps"):
            if not ((d.get("xhttp") or {}).get("cdn") or {}).get("enabled"):
                tcp.append(str(p))
        elif tr in ("quantum", "nova"):
            tcp += ["%d:%d" % (p, min(p + 255, 65535)), str(lane(p))]
        elif tr == "quantum+":
            k = p + 10000 if p + 10000 <= 65535 else p - 1000
            udp += [str(p), str(k)]; tcp.append(str(lane(p)))
        elif tr == "dc6":
            tcp.append(str(p)); udp.append(str(p))
else:
    x = d.get("xhttp") or {}
    if (x.get("cdn") or {}).get("enabled"):
        o = port_of(x["cdn"].get("origin_bind", "0.0.0.0:2053"))
        if o: tcp.append(str(o))
    if tr == "nova":
        q = port_of(((d.get("paths") or [{}])[0]).get("addr", ""))
        if q: tcp.append(str(lane(q)))
peer = prof = l4 = dev = ""
if tr == "tun":
    ipx = d.get("ipx") or {}
    peer = ipx.get("dst_ip", ""); prof = ipx.get("profile", "")
    l4 = str(ipx.get("l4_port", "") or "")
    dev = (d.get("tun") or {}).get("name", "")
    tcp.append(str(lane(int(l4) if l4 else 2053)))
    if prof == "tcp" and l4: tcp.append(l4)
    if prof == "udp" and l4: udp.append(l4)
dedup = lambda l: ",".join(dict.fromkeys(l))
for v in (tr, dedup(tcp), dedup(udp), peer, prof, l4, dev, mode, len(maps)):
    print(v)
PY
    ) || { warn "Could not read ${CONFIG}; firewall step skipped."; return 0; }
    {
        read -r tr; read -r tcp_ports; read -r udp_ports; read -r peer
        read -r prof; read -r l4; read -r dev; read -r mode; read -r nmaps
    } <<< "$plan"

    if [ "$mode" = server ] && [ "${nmaps:-0}" = "0" ]; then
        warn "No port mappings: the tunnel can connect, but no port is forwarded through it."
    fi
    open_firewall_ports "$tcp_ports" "$udp_ports"
    if [ "$tr" = tun ]; then
        write_tun_guard "$peer" "$prof" "$l4" "$dev"
    fi
    return 0
}

install_server() {
    hr "Install Server"
    ensure_launcher false
    tune_network
    echo ""

    generate_random_service_name server
    echo ""

    ask_server_public_ip
    echo ""

    ask_transport
    select_transport_release server || return 1
    echo ""

    PORT="${DEFAULT_TUNNEL_PORT}"
    PSK="${DEFAULT_TUNNEL_PSK}"
    info "Tunnel Port  : ${PORT}  (fixed)"
    info "Tunnel PSK   : ${PSK}  (fixed)"
    generate_pair_profile_id
    echo ""

    case "$TRANSPORT" in
        dc6) ask_dc6_address server ;;
        ws|wss)
            ask WS_PATH "WebSocket path" "/ws"
            echo ""
            ;;
        http|https)
            ask HTTP_DOMAIN "Fake domain  (e.g. www.google.com)" "www.google.com"
            ask HTTP_PATH   "Fake path    (e.g. /search)" "/search"
            echo ""
            ;;
        xhttp|xhttps)
            ask_xhttp server
            if [ "$TRANSPORT" = "xhttps" ]; then
                ask_xhttp_cdn server
            else
                XHTTP_CDN="false"; XHTTP_CDN_HOST=""; XHTTP_CDN_PORT="${DEFAULT_TUNNEL_PORT}"
                XHTTP_CDN_IPS=""; XHTTP_INSECURE="true"; XHTTP_ORIGIN_PORT="${DEFAULT_TUNNEL_PORT}"
                XHTTP_PEER_IP=""; XHTTP_PUBLIC_IP=""
            fi
            PORT="${DEFAULT_TUNNEL_PORT}"
            echo ""
            ;;
        quantum)
            ask_quantum_settings
            echo ""
            ;;
        tun)
            ask_tun_encapsulation
            echo ""
            _DEFAULT_IP=$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' | head -1)
            ask_ipv4_required TUN_LOCAL_IP "Server real IP" "${_DEFAULT_IP}"
            ask_ipv4_required TUN_PEER_IP "Client real IP"
            echo ""
            ask_required TUN_LOCAL_ADDR  "TUN local IP   (server side, any IP, e.g. 10.0.0.1)"
            ask_required TUN_REMOTE_ADDR "TUN remote IP  (client side, any IP, e.g. 10.0.0.2)"
            TUN_LOCAL_ADDR="$(echo "$TUN_LOCAL_ADDR" | cut -d/ -f1)"
            TUN_REMOTE_ADDR="$(echo "$TUN_REMOTE_ADDR" | cut -d/ -f1)"
            fix_tun_inner_addrs
            echo ""
            ask TUN_IFACE "Network interface  (leave empty for auto-detect)" ""
            ask_tun_liveness
            echo ""
            ask TUN_DCPI_CHOICE "Enable DCPI (IPv4/proto58) (y/n)" "n"
            [ "$TUN_DCPI_CHOICE" = "y" ] || [ "$TUN_DCPI_CHOICE" = "Y" ] && TUN_DCPI="yes" || TUN_DCPI="no"
            TUN_SPOOF_CHOICE="n"
            if [ "$TUN_DCPI" != "yes" ]; then
                ask TUN_SPOOF_CHOICE "Enable IP Spoof (y/n)" "n"
            fi
            if [ "$TUN_SPOOF_CHOICE" = "y" ] || [ "$TUN_SPOOF_CHOICE" = "Y" ]; then
                ask TUN_SPOOF_SRC "Spoof Source IP" ""
                ask TUN_SPOOF_DST "Spoof Dest IP  " ""
            else
                TUN_SPOOF_SRC="" TUN_SPOOF_DST=""
            fi
            echo ""
            ;;
    esac

    if [ "$TRANSPORT" = "wss" ] || [ "$TRANSPORT" = "https" ] ||
       { [ "$TRANSPORT" = "xhttps" ] && [ "$XHTTP_CDN" != "true" ]; }; then
        ask_ssl_cert
        echo ""
    fi

    ask_ports
    echo ""

    ask_socks5
    ask_virtual_ip server

    ask_tuning_profile
    echo ""

    config_write_begin
    case "$TRANSPORT" in
        dc6)      write_server_config_dc6 "$PORT" "$PSK" "$DC6_IPV6" "${PORTS[@]}" ;;
        nova)     write_server_config_nova "$PORT" "$PSK" "${PORTS[@]}" || return 1 ;;
        tcp)      write_server_config_tcp     "$PORT" "$PSK" "${PORTS[@]}" ;;
        ws)       write_server_config_ws      "$PORT" "$PSK" "$WS_PATH" "${PORTS[@]}" ;;
        wss)      write_server_config_wss     "$PORT" "$PSK" "$WS_PATH" "$CERT_FILE" "$KEY_FILE" "${PORTS[@]}" ;;
        http)     write_server_config_http    "$PORT" "$PSK" "$HTTP_DOMAIN" "$HTTP_PATH" "${PORTS[@]}" ;;
        https)    write_server_config_https   "$PORT" "$PSK" "$HTTP_DOMAIN" "$HTTP_PATH" "$CERT_FILE" "$KEY_FILE" "${PORTS[@]}" ;;
        quantum)  write_server_config_quantum "$PORT" "$PSK" "$QM_MTU" "$QM_BLOCK" "${PORTS[@]}" ;;
        quantum+) write_server_config_quantumplus "$PORT" "$PSK" "${PORTS[@]}" ;;
        xhttp)    write_server_config_xhttp   "$PORT" "$PSK" "$XHTTP_PATH" "false" "" "" \
                      "$XHTTP_CDN" "$XHTTP_CDN_HOST" "$XHTTP_CDN_PORT" "$XHTTP_CDN_IPS" "$XHTTP_INSECURE" \
                      "$XHTTP_CDN_POOL" "$XHTTP_PEER_IP" "${PORTS[@]}" ;;
        xhttps)   write_server_config_xhttp   "$PORT" "$PSK" "$XHTTP_PATH" "true" "$CERT_FILE" "$KEY_FILE" \
                      "$XHTTP_CDN" "$XHTTP_CDN_HOST" "$XHTTP_CDN_PORT" "$XHTTP_CDN_IPS" "$XHTTP_INSECURE" \
                      "$XHTTP_CDN_POOL" "$XHTTP_PEER_IP" "${PORTS[@]}" ;;
        tun)      write_server_config_tun     "$PORT" "$PSK" "$TUN_LOCAL_IP" "$TUN_PEER_IP" "$TUN_LOCAL_ADDR" "$TUN_REMOTE_ADDR" "$TUN_ENCAP" "$TUN_PROFILE" "$TUN_IFACE" "$TUN_SPOOF_SRC" "$TUN_SPOOF_DST" "$TUN_DCPI" "$TUN_NAME" "$TUN_HEARTBEAT_SEC" "$TUN_IDLE_TIMEOUT_SEC" "${PORTS[@]}" ;;
    esac
    config_write_end
    apply_virtual_ip
    chmod 0600 "$CONFIG"
    ok "Config written: ${CONFIG}"

    prepare_tunnel_host
    install_service
    start_service

    show_install_result Server
    echo ""
    echo -e "  Service    : ${BOLD}${SERVICE_NAME}${NC}"
    echo -e "  Profile ID : ${BOLD}${PAIR_PROFILE_ID}${NC}"
    echo -e "  Tuning     : ${BOLD}${TUNING_PROFILE}${NC}"
    echo -e "  Binary     : ${BOLD}${LAUNCHER}${NC}"
    echo -e "  Version    : ${BOLD}${VERSION} (${CHANNEL})${NC}"
    echo -e "  Public IP  : ${BOLD}${SERVER_PUBLIC_IP}${NC}"
    echo -e "  Transport  : ${BOLD}${TRANSPORT}${NC}"
    echo -e "  Port       : ${BOLD}${PORT}${NC}"
    show_new_transport_summary server
    echo -e "  PSK        : ${BOLD}${PSK}${NC}  ${DIM}(fixed)${NC}"
    [ "$TRANSPORT" = "ws"  ] && echo -e "  WS Path    : ${BOLD}${WS_PATH}${NC}"
    if [ "$TRANSPORT" = "wss" ]; then
        echo -e "  WS Path    : ${BOLD}${WS_PATH}${NC}"
        echo -e "  SSL Mode   : ${BOLD}${SSL_MODE}${NC}"
        [ "$SSL_MODE" = "auto" ] && echo -e "  Domain     : ${BOLD}${DOMAIN}${NC}"
        echo -e "  Cert       : ${BOLD}${CERT_FILE}${NC}"
        echo -e "  Key        : ${BOLD}${KEY_FILE}${NC}"
    fi
    if [ "$TRANSPORT" = "http" ]; then
        echo -e "  Fake Domain : ${BOLD}${HTTP_DOMAIN}${NC}"
        echo -e "  Fake Path   : ${BOLD}${HTTP_PATH}${NC}"
    fi
    if [ "$TRANSPORT" = "https" ]; then
        echo -e "  Fake Domain : ${BOLD}${HTTP_DOMAIN}${NC}"
        echo -e "  Fake Path   : ${BOLD}${HTTP_PATH}${NC}"
        echo -e "  SSL Mode    : ${BOLD}${SSL_MODE}${NC}"
        [ "$SSL_MODE" = "auto" ] && echo -e "  Domain      : ${BOLD}${DOMAIN}${NC}"
        echo -e "  Cert        : ${BOLD}${CERT_FILE}${NC}"
        echo -e "  Key         : ${BOLD}${KEY_FILE}${NC}"
    fi
    if [ "$TRANSPORT" = "quantum" ]; then
        echo -e "  Interface  : ${BOLD}auto-detect${NC}"
        echo -e "  MTU        : ${BOLD}${QM_MTU}${NC}"
        echo -e "  Block      : ${BOLD}${QM_BLOCK}${NC}"
        if [ "${QM_PROFILE:-}" = gaming ]; then
            echo -e "  Profile    : ${BOLD}gaming${NC}  ${DIM}(set it on both endpoints)${NC}"
        fi
    fi
    show_firewall_note "$PORT"
    if [ "$TRANSPORT" = "xhttp" ] || [ "$TRANSPORT" = "xhttps" ]; then
        echo -e "  URL path   : ${BOLD}${XHTTP_PATH}${NC}  ${DIM}(the other side must use the same one)${NC}"
        if [ "$XHTTP_CDN" = "true" ]; then
            echo -e "  Cloudflare : ${BOLD}on — this side dials OUT${NC}"
            echo -e "  Domain     : ${BOLD}${XHTTP_CDN_HOST}${NC}  ${DIM}(this is what decides where traffic goes)${NC}"
            echo -e "  CF port    : ${BOLD}${XHTTP_CDN_PORT}${NC}"
            echo -e "  Edge IPs   : ${BOLD}${XHTTP_CDN_IPS}${NC}  ${DIM}(tried in this order)${NC}"
            echo -e "  ${DIM}Nothing needs opening in this firewall — this side only dials out.${NC}"
            echo -e "  ${DIM}The far side must be running and reachable through Cloudflare.${NC}"
        fi
        if [ "$TRANSPORT" = "xhttps" ] && [ "$XHTTP_CDN" != "true" ]; then
            echo -e "  SSL Mode   : ${BOLD}${SSL_MODE}${NC}"
            [ "$SSL_MODE" = "auto" ] && echo -e "  Domain     : ${BOLD}${DOMAIN}${NC}"
            echo -e "  Cert       : ${BOLD}${CERT_FILE}${NC}"
        fi
    fi
    if [ "$TRANSPORT" = "tun" ]; then
        echo -e "  Encap      : ${BOLD}${TUN_ENCAP}${NC}"
        echo -e "  Profile    : ${BOLD}${TUN_PROFILE}${NC}"
        echo -e "  TUN Local  : ${BOLD}${TUN_LOCAL_ADDR}${NC}"
        echo -e "  TUN Peer   : ${BOLD}${TUN_REMOTE_ADDR}${NC}"
        echo -e "  Wire IP    : ${BOLD}${TUN_LOCAL_IP} -> ${TUN_PEER_IP}${NC}"
        echo -e "  Device     : ${BOLD}${TUN_NAME}${NC}"
    fi
    if [ "$SOCKS5_ENABLED" = "true" ]; then
        echo -e "  SOCKS5     : ${BOLD}${SOCKS5_BIND}${NC}"
    fi
    show_virtual_ip_summary
    echo -e "  Config     : ${BOLD}${CONFIG}${NC}"
    echo ""
    echo -e "  Logs       : journalctl -u ${SERVICE_NAME} -f"
    echo ""
}

install_client() {
    SERVER_PUBLIC_IP=""
    hr "Install Client"
    ensure_launcher false
    tune_network
    echo ""

    generate_random_service_name client
    echo ""

    ask_transport
    select_transport_release client || return 1
    echo ""

    SERVER_PORT="${DEFAULT_TUNNEL_PORT}"

    if [ "$TRANSPORT" = "tun" ]; then
        info "Tunnel Port  : ${SERVER_PORT}  (fixed)"
    elif [ "$TRANSPORT" = "xhttp" ] || [ "$TRANSPORT" = "xhttps" ]; then
        info "Tunnel Port  : ${SERVER_PORT}  (fixed)"
    else
        [ "$TRANSPORT" = "dc6" ] && info "Enter the server's IPv4 here (port ${DEFAULT_TUNNEL_PORT} is fixed). IPv6 is requested separately."
        ask_server_endpoint
        echo ""
    fi

    PSK="${DEFAULT_TUNNEL_PSK}"
    info "Tunnel PSK   : ${PSK}  (fixed)"
    generate_pair_profile_id
    echo ""

    case "$TRANSPORT" in
        dc6) ask_dc6_address client ;;
        ws|wss)
            ask WS_PATH "WebSocket path  (must match server)" "/ws"
            echo ""
            ;;
        http|https)
            ask HTTP_DOMAIN "Fake domain  (must match server)" "www.google.com"
            ask HTTP_PATH   "Fake path    (must match server)" "/search"
            echo ""
            ;;
        xhttp|xhttps)
            ask_xhttp client
            if [ "$TRANSPORT" = "xhttps" ]; then
                ask_xhttp_cdn client
            else
                XHTTP_CDN="false"; XHTTP_CDN_HOST=""; XHTTP_CDN_PORT="${DEFAULT_TUNNEL_PORT}"
                XHTTP_CDN_IPS=""; XHTTP_INSECURE="true"; XHTTP_ORIGIN_PORT="${DEFAULT_TUNNEL_PORT}"
                XHTTP_PEER_IP=""; XHTTP_PUBLIC_IP=""
            fi
            if [ "$XHTTP_CDN" = "true" ]; then
                echo ""
                while true; do
                    ask_required SERVER_IP "Server IP"
                    if ! validate_ip "$SERVER_IP"; then
                        warn "That is not an IP address."
                        continue
                    fi
                    if [ -n "$XHTTP_PUBLIC_IP" ] && [ "$SERVER_IP" = "$XHTTP_PUBLIC_IP" ]; then
                        warn "That is the same as the Client IP (${XHTTP_PUBLIC_IP})."
                        warn "These are two different servers — one of the two is wrong."
                        continue
                    fi
                    break
                done
                echo ""
                ok "Client IP : ${XHTTP_PUBLIC_IP:-not stated}"
                ok "Server IP : ${SERVER_IP}"
                SERVER_PORT="${DEFAULT_TUNNEL_PORT}"

                echo ""
                echo -e "  ${BOLD}Certificate for Cloudflare to connect to${NC}"
                ask_ssl_cert
            else
                echo ""
                ask_server_endpoint
            fi
            echo ""
            ;;
        quantum)
            ask_quantum_settings
            echo ""
            ;;
        tun)
            ask_tun_encapsulation
            echo ""
            _DEFAULT_IP=$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' | head -1)
            ask_ipv4_required TUN_LOCAL_IP "Client real IP" "${_DEFAULT_IP}"
            ask_ipv4_required TUN_PEER_IP "Server real IP"
            echo ""
            ask_required TUN_LOCAL_ADDR  "TUN local IP   (client side, any IP, e.g. 10.0.0.2)"
            ask_required TUN_REMOTE_ADDR "TUN remote IP  (server side, any IP, e.g. 10.0.0.1)"
            TUN_LOCAL_ADDR="$(echo "$TUN_LOCAL_ADDR" | cut -d/ -f1)"
            TUN_REMOTE_ADDR="$(echo "$TUN_REMOTE_ADDR" | cut -d/ -f1)"
            fix_tun_inner_addrs
            echo ""
            ask TUN_IFACE "Network interface  (leave empty for auto-detect)" ""
            ask_tun_liveness
            echo ""
            ask TUN_DCPI_CHOICE "Enable DCPI (IPv4/proto58) (y/n)" "n"
            [ "$TUN_DCPI_CHOICE" = "y" ] || [ "$TUN_DCPI_CHOICE" = "Y" ] && TUN_DCPI="yes" || TUN_DCPI="no"
            TUN_SPOOF_CHOICE="n"
            if [ "$TUN_DCPI" != "yes" ]; then
                ask TUN_SPOOF_CHOICE "Enable IP Spoof (y/n)" "n"
            fi
            if [ "$TUN_SPOOF_CHOICE" = "y" ] || [ "$TUN_SPOOF_CHOICE" = "Y" ]; then
                ask TUN_SPOOF_SRC "Spoof Source IP" ""
                ask TUN_SPOOF_DST "Spoof Dest IP  " ""
            else
                TUN_SPOOF_SRC="" TUN_SPOOF_DST=""
            fi
            echo ""
            ;;
    esac

    if [ "$TRANSPORT" = "wss" ] || [ "$TRANSPORT" = "https" ]; then
        echo ""
    fi

    ask_virtual_ip client

    ask_tuning_profile
    echo ""

    config_write_begin
    case "$TRANSPORT" in
        dc6)      write_client_config_dc6 "$SERVER_IP" "$SERVER_PORT" "$PSK" "$DC6_IPV6" ;;
        nova)     write_client_config_nova "$SERVER_IP" "$SERVER_PORT" "$PSK" || return 1 ;;
        tcp)      write_client_config_tcp     "$SERVER_IP" "$SERVER_PORT" "$PSK" ;;
        ws)       write_client_config_ws      "$SERVER_IP" "$SERVER_PORT" "$PSK" "$WS_PATH" ;;
        wss)      write_client_config_wss     "$SERVER_IP" "$SERVER_PORT" "$PSK" "$WS_PATH" ;;
        http)     write_client_config_http    "$SERVER_IP" "$SERVER_PORT" "$PSK" "$HTTP_DOMAIN" "$HTTP_PATH" ;;
        https)    write_client_config_https   "$SERVER_IP" "$SERVER_PORT" "$PSK" "$HTTP_DOMAIN" "$HTTP_PATH" ;;
        quantum)  write_client_config_quantum "$SERVER_IP" "$SERVER_PORT" "$PSK" "$QM_MTU" "$QM_BLOCK" ;;
        quantum+) write_client_config_quantumplus "$SERVER_IP" "$SERVER_PORT" "$PSK" ;;
        xhttp)    write_client_config_xhttp   "$SERVER_IP" "$SERVER_PORT" "$PSK" "$XHTTP_PATH" "$XHTTP_MODE" "false" \
                      "$XHTTP_INSECURE" "$XHTTP_CDN" "$XHTTP_CDN_HOST" "$XHTTP_CDN_PORT" "$XHTTP_CDN_IPS" \
                      "$XHTTP_ORIGIN_PORT" "$CERT_FILE" "$KEY_FILE" "$XHTTP_PUBLIC_IP" ;;
        xhttps)   write_client_config_xhttp   "$SERVER_IP" "$SERVER_PORT" "$PSK" "$XHTTP_PATH" "$XHTTP_MODE" "true" \
                      "$XHTTP_INSECURE" "$XHTTP_CDN" "$XHTTP_CDN_HOST" "$XHTTP_CDN_PORT" "$XHTTP_CDN_IPS" \
                      "$XHTTP_ORIGIN_PORT" "$CERT_FILE" "$KEY_FILE" "$XHTTP_PUBLIC_IP" ;;
        tun)      write_client_config_tun     "$SERVER_PORT" "$PSK" "$TUN_LOCAL_IP" "$TUN_PEER_IP" "$TUN_LOCAL_ADDR" "$TUN_REMOTE_ADDR" "$TUN_ENCAP" "$TUN_PROFILE" "$TUN_IFACE" "$TUN_SPOOF_SRC" "$TUN_SPOOF_DST" "$TUN_DCPI" "$TUN_NAME" "$TUN_HEARTBEAT_SEC" "$TUN_IDLE_TIMEOUT_SEC" ;;
    esac
    config_write_end
    apply_virtual_ip
    chmod 0600 "$CONFIG"
    ok "Config written: ${CONFIG}"

    prepare_tunnel_host
    install_service
    start_service

    show_install_result Client
    echo ""
    echo -e "  Service    : ${BOLD}${SERVICE_NAME}${NC}"
    echo -e "  Profile ID : ${BOLD}${PAIR_PROFILE_ID}${NC}"
    echo -e "  Tuning     : ${BOLD}${TUNING_PROFILE}${NC}"
    echo -e "  Binary     : ${BOLD}${LAUNCHER}${NC}"
    echo -e "  Version    : ${BOLD}${VERSION} (${CHANNEL})${NC}"
    echo -e "  Transport  : ${BOLD}${TRANSPORT}${NC}"
    if [ "$TRANSPORT" = "tun" ]; then
        echo -e "  Server     : ${BOLD}${TUN_PEER_IP}${NC}  ${DIM}(tun — fixed port ${SERVER_PORT})${NC}"
    else
        echo -e "  Server     : ${BOLD}${SERVER_IP}:${SERVER_PORT}${NC}"
    fi
    show_new_transport_summary client
    echo -e "  PSK        : ${BOLD}${PSK}${NC}  ${DIM}(fixed)${NC}"
    [ "$TRANSPORT" = "ws"  ] && echo -e "  WS Path    : ${BOLD}${WS_PATH}${NC}"
    if [ "$TRANSPORT" = "wss" ]; then
        echo -e "  WS Path    : ${BOLD}${WS_PATH}${NC}"
    fi
    if [ "$TRANSPORT" = "http" ]; then
        echo -e "  Fake Domain : ${BOLD}${HTTP_DOMAIN}${NC}"
        echo -e "  Fake Path   : ${BOLD}${HTTP_PATH}${NC}"
    fi
    if [ "$TRANSPORT" = "https" ]; then
        echo -e "  Fake Domain : ${BOLD}${HTTP_DOMAIN}${NC}"
        echo -e "  Fake Path   : ${BOLD}${HTTP_PATH}${NC}"
    fi
    if [ "$TRANSPORT" = "quantum" ]; then
        echo -e "  Interface  : ${BOLD}auto-detect${NC}"
        echo -e "  MTU        : ${BOLD}${QM_MTU}${NC}"
        echo -e "  Block      : ${BOLD}${QM_BLOCK}${NC}"
        if [ "${QM_PROFILE:-}" = gaming ]; then
            echo -e "  Profile    : ${BOLD}gaming${NC}  ${DIM}(set it on both endpoints)${NC}"
        fi
    fi
    if [ "$TRANSPORT" = "xhttp" ] || [ "$TRANSPORT" = "xhttps" ]; then
        echo -e "  URL path   : ${BOLD}${XHTTP_PATH}${NC}"
        echo -e "  Upload     : ${BOLD}${XHTTP_MODE}${NC}"
        if [ "$XHTTP_CDN" = "true" ]; then
            echo -e "  Route      : ${BOLD}Cloudflare — this side is the ORIGIN${NC}"
            echo -e "  Waiting on : ${BOLD}0.0.0.0:${XHTTP_ORIGIN_PORT}${NC}"
            echo ""
            warn "Point the proxied DNS record here and allow TCP ${XHTTP_ORIGIN_PORT}."
        else
            echo -e "  Route      : ${BOLD}direct to the server${NC}"
        fi
    fi
    show_virtual_ip_summary
    echo -e "  Config     : ${BOLD}${CONFIG}${NC}"
    echo ""
    echo -e "  Logs       : journalctl -u ${SERVICE_NAME} -f"
    echo ""
}

show_status() {
    hr "Service Status"
    echo ""

    mapfile -t SERVICES < <(list_services)

    if [ ${#SERVICES[@]} -eq 0 ]; then
        warn "No DaggerConnect services found."
        return
    fi

    for svc in "${SERVICES[@]}"; do
        echo -e "${BOLD}${svc}${NC}"
        systemctl status "$svc" --no-pager --lines=5 2>/dev/null || true
        echo ""
    done
}

show_logs() {
    hr "Logs"
    pick_service "Logs for" || return 0
    journalctl -u "$PICKED_SVC" -n 80 --no-pager
}

uninstall() {
    hr "Remove"
    echo ""

    mapfile -t SERVICES < <(list_services)

    if [ ${#SERVICES[@]} -eq 0 ]; then
        warn "No DaggerConnect services found."
        return
    fi

    echo "Installed services:"
    for i in "${!SERVICES[@]}"; do
        echo "  $((i+1)))  ${SERVICES[$i]}"
    done
    echo "  a)  Remove ALL"
    echo ""
    ask IDX "Select number (or a)" ""

    if [ "$IDX" = "a" ]; then
        TARGETS=("${SERVICES[@]}")
    else
        if ! [[ "$IDX" =~ ^[0-9]{1,9}$ ]] || (( 10#$IDX < 1 || 10#$IDX > ${#SERVICES[@]} )); then
            warn "Invalid selection."
            return 1
        fi
        IDX=$((10#$IDX))
        TARGETS=("${SERVICES[$((IDX-1))]}")
    fi

    echo ""
    warn "Will stop and remove: ${TARGETS[*]}"
    ask CONFIRM "Confirm? (yes/no)" "no"
    [ "$CONFIRM" != "yes" ] && { info "Cancelled."; return; }

    for svc in "${TARGETS[@]}"; do
        svc_name="${svc%.service}"
        systemctl stop    "$svc_name" 2>/dev/null || true
        systemctl disable "$svc_name" 2>/dev/null || true
        rm -f "/etc/systemd/system/${svc_name}.service" "/etc/systemd/system/${svc_name}.service.bak"
        rm -f "${DC_GUARD_DIR}/${svc_name}-guard.sh"
        cfg_json="${CONFIG_DIR}/${svc_name}.json"
        cfg_yaml="${CONFIG_DIR}/${svc_name}.yaml"
        [ -f "$cfg_json" ] && rm -f "$cfg_json" && ok "Removed config: ${cfg_json}"
        [ -f "$cfg_yaml" ] && rm -f "$cfg_yaml" && ok "Removed config: ${cfg_yaml}"
        rm -f "${cfg_json}.bak" "${cfg_yaml}.bak" "${cfg_json}.prev" "${cfg_yaml}.prev"
        rm -f "/etc/daggerconnect/tls/${svc_name}.crt" "/etc/daggerconnect/tls/${svc_name}.key"
        rm -f "/etc/letsencrypt/renewal-hooks/deploy/daggerconnect-${svc_name}.sh" 2>/dev/null || true
        ok "Removed service: ${svc_name}"
    done

    systemctl daemon-reload
    [ -d "$CONFIG_DIR" ] && [ -z "$(ls -A "$CONFIG_DIR")" ] && rmdir "$CONFIG_DIR"
    rmdir /etc/daggerconnect/tls /etc/daggerconnect 2>/dev/null || true
    ok "Done."
}

PICKED_SVC=""
pick_service() {
    PICKED_SVC=""
    local prompt="${1:-Select service}"
    mapfile -t SERVICES < <(list_services)

    if [ ${#SERVICES[@]} -eq 0 ]; then
        warn "No DaggerConnect services found."
        return 1
    fi

    if [ ${#SERVICES[@]} -eq 1 ]; then
        PICKED_SVC="${SERVICES[0]}"
        return 0
    fi

    echo -e "  ${BOLD}Available services:${NC}"
    for i in "${!SERVICES[@]}"; do
        local st="stopped" prof=""
        systemctl is-active --quiet "${SERVICES[$i]}" && st="${GREEN}running${NC}" || st="${RED}stopped${NC}"
        prof=$(sed -n 's/^Description=.*\[profile: \([^]]*\)\].*/\1/p' "/etc/systemd/system/${SERVICES[$i]}" 2>/dev/null | head -1)
        if [ -n "$prof" ]; then
            echo -e "    $((i+1)))  ${SERVICES[$i]}   [${st}]   ${DIM}(profile: ${prof})${NC}"
        else
            echo -e "    $((i+1)))  ${SERVICES[$i]}   [${st}]"
        fi
    done
    echo ""
    ask_num_range IDX "$prompt" 1 1 "${#SERVICES[@]}"
    PICKED_SVC="${SERVICES[$((IDX-1))]}"
    return 0
}

show_logs_live() {
    hr "Live Logs"
    echo ""
    pick_service "Follow logs for" || return 0
    info "Following ${PICKED_SVC} — press Ctrl+C to return to the menu."
    echo ""
    trap ' ' INT
    journalctl -u "$PICKED_SVC" -n 40 -f --no-pager
    trap - INT
    echo ""
    ok "Stopped following logs."
}

service_control() {
    hr "Service Control"
    echo ""
    pick_service "Manage" || return 0
    local svc="$PICKED_SVC"

    echo ""
    local st
    systemctl is-active --quiet "$svc" && st="${GREEN}running${NC}" || st="${RED}stopped${NC}"
    echo -e "  Selected : ${BOLD}${svc}${NC}   [${st}]"
    echo ""
    echo "  1)  Restart"
    echo "  2)  Stop"
    echo "  3)  Start"
    echo "  4)  Status"
    echo "  0)  Back"
    echo ""
    ask ACT "Action" "1"

    case "$ACT" in
        1)
            step "Restarting ${svc} ..."
            systemctl restart "$svc"
            sleep 2
            if systemctl is-active --quiet "$svc"; then ok "Running."; else warn "Failed to start — see logs."; fi
            ;;
        2)
            step "Stopping ${svc} ..."
            systemctl stop "$svc" && ok "Stopped." || warn "Could not stop."
            ;;
        3)
            step "Starting ${svc} ..."
            systemctl start "$svc"
            sleep 2
            if systemctl is-active --quiet "$svc"; then ok "Running."; else warn "Failed to start — see logs."; fi
            ;;
        4)
            systemctl status "$svc" --no-pager --lines=10 2>/dev/null || true
            ;;
        0|"") return 0 ;;
        *) warn "Invalid action." ;;
    esac
}

apply_tuning_to_existing_service() {
    local svc_unit="$1"
    local svc="${svc_unit%.service}"
    local svc_file="/etc/systemd/system/${svc_unit}"

    local cfg
    cfg=$(sed -n 's/^ExecStart=.* -c //p' "$svc_file" 2>/dev/null | head -1)
    cfg="${cfg#\"}"
    cfg="${cfg%\"}"
    if [ ! -f "$cfg" ]; then
        cfg=""
        [ -f "${CONFIG_DIR}/${svc}.json" ] && cfg="${CONFIG_DIR}/${svc}.json"
        [ -z "$cfg" ] && [ -f "${CONFIG_DIR}/${svc}.yaml" ] && cfg="${CONFIG_DIR}/${svc}.yaml"
    fi
    if [ -z "$cfg" ] || [ ! -f "$cfg" ]; then
        warn "No config file found for ${svc}; skipping."
        return 1
    fi

    local cur_profile svc_transport
    cur_profile=$(sed -n 's/^Description=.*\[profile: \([^]]*\)\].*/\1/p' "$svc_file" 2>/dev/null | head -1)
    [ -z "$cur_profile" ] && cur_profile="default/unknown"

    if [[ "$cfg" == *.json ]]; then
        svc_transport=$(python3 - "$cfg" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        print(json.load(f).get("transport", ""))
except Exception:
    print("")
PY
        )
    else
        svc_transport=$(sed -n 's/^transport:[[:space:]]*"\?\([^"[:space:]]*\)"\?.*/\1/p' "$cfg" 2>/dev/null | head -1)
    fi

    cp -p "$cfg" "${cfg}.bak" 2>/dev/null || true
    cp -p "$svc_file" "${svc_file}.bak" 2>/dev/null || true

    if [[ "$cfg" == *.json ]]; then
        if ! TUNING_PROFILE="$TUNING_PROFILE" \
             TUNNEL_LOG_LEVEL="$TUNNEL_LOG_LEVEL" \
             CLIENT_CONN_POOL="$CLIENT_CONN_POOL" \
             XHTTP_CDN_POOL="$XHTTP_CDN_POOL" \
             TUNNEL_RETRY_INTERVAL="$TUNNEL_RETRY_INTERVAL" \
             TUNNEL_DIAL_TIMEOUT="$TUNNEL_DIAL_TIMEOUT" \
             XHTTP_UP_MAX_BYTES="$XHTTP_UP_MAX_BYTES" \
             XHTTP_UP_CONCURRENCY="$XHTTP_UP_CONCURRENCY" \
             XHTTP_BUFFER_BYTES="$XHTTP_BUFFER_BYTES" \
             XHTTP_PROBE_MS="$XHTTP_PROBE_MS" \
             XHTTP_SOCKET_BUF_BYTES="$XHTTP_SOCKET_BUF_BYTES" \
             IPX_SOCK_BUF="$IPX_SOCK_BUF" \
             VIP_MTU="$VIP_MTU" \
             python3 - "$cfg" <<'PY'
import json, os, sys

cfg_path = sys.argv[1]
with open(cfg_path, encoding="utf-8") as f:
    doc = json.load(f)

profile = os.environ["TUNING_PROFILE"]
transport = doc.get("transport", "")
doc["log_level"] = os.environ["TUNNEL_LOG_LEVEL"]

xhttp_cdn_enabled = isinstance(doc.get("xhttp"), dict) and isinstance(doc["xhttp"].get("cdn"), dict) and bool(doc["xhttp"]["cdn"].get("enabled"))

if isinstance(doc.get("paths"), list):
    for p in doc["paths"]:
        if not isinstance(p, dict):
            continue
        p["retry_interval"] = int(os.environ["TUNNEL_RETRY_INTERVAL"])
        p_tr = p.get("transport", transport)
        if p_tr != "tun":
            p["dial_timeout"] = int(os.environ["TUNNEL_DIAL_TIMEOUT"])
            if not xhttp_cdn_enabled:
                p["connection_pool"] = int(os.environ["CLIENT_CONN_POOL"])

if isinstance(doc.get("listeners"), list):
    for l in doc["listeners"]:
        if isinstance(l, dict) and "connection_pool" in l:
            l["connection_pool"] = int(os.environ["XHTTP_CDN_POOL"])

if isinstance(doc.get("xhttp"), dict):
    xh = doc["xhttp"]
    xh["up_max_bytes"] = int(os.environ["XHTTP_UP_MAX_BYTES"])
    xh["up_concurrency"] = int(os.environ["XHTTP_UP_CONCURRENCY"])
    xh["buffer_bytes"] = int(os.environ["XHTTP_BUFFER_BYTES"])
    xh["probe_ms"] = int(os.environ["XHTTP_PROBE_MS"])
    xh["socket_buf_bytes"] = int(os.environ["XHTTP_SOCKET_BUF_BYTES"])

if isinstance(doc.get("ipx"), dict):
    doc["ipx"]["sock_buf"] = int(os.environ["IPX_SOCK_BUF"])

if isinstance(doc.get("virtual_ip"), dict) and doc["virtual_ip"].get("enabled"):
    doc["virtual_ip"]["mtu"] = int(os.environ["VIP_MTU"])

if transport == "quantum" and isinstance(doc.get("quantum"), dict):
    if profile == "gaming":
        doc["quantum"]["profile"] = "gaming"
    elif doc["quantum"].get("profile") == "gaming":
        doc["quantum"].pop("profile", None)

tmp = cfg_path + ".tuning.tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(doc, f, indent=2)
    f.write("\n")
os.replace(tmp, cfg_path)
PY
        then
            warn "Failed to update JSON config for ${svc}; restoring backup."
            [ -f "${cfg}.bak" ] && cp -p "${cfg}.bak" "$cfg"
            return 1
        fi
    else
        if ! TUNING_PROFILE="$TUNING_PROFILE" \
             TUNNEL_LOG_LEVEL="$TUNNEL_LOG_LEVEL" \
             CLIENT_CONN_POOL="$CLIENT_CONN_POOL" \
             TUNNEL_RETRY_INTERVAL="$TUNNEL_RETRY_INTERVAL" \
             TUNNEL_DIAL_TIMEOUT="$TUNNEL_DIAL_TIMEOUT" \
             XHTTP_UP_MAX_BYTES="$XHTTP_UP_MAX_BYTES" \
             XHTTP_UP_CONCURRENCY="$XHTTP_UP_CONCURRENCY" \
             XHTTP_BUFFER_BYTES="$XHTTP_BUFFER_BYTES" \
             XHTTP_PROBE_MS="$XHTTP_PROBE_MS" \
             XHTTP_SOCKET_BUF_BYTES="$XHTTP_SOCKET_BUF_BYTES" \
             IPX_SOCK_BUF="$IPX_SOCK_BUF" \
             python3 - "$cfg" <<'PY'
import os, re, sys

cfg_path = sys.argv[1]
with open(cfg_path, encoding="utf-8") as f:
    text = f.read()

replacements = [
    (r'(?m)^(\s*log_level:\s*).*$', r'\g<1>' + os.environ["TUNNEL_LOG_LEVEL"]),
    (r'(?m)^(\s*connection_pool:\s*).*$', r'\g<1>' + os.environ["CLIENT_CONN_POOL"]),
    (r'(?m)^(\s*retry_interval:\s*).*$', r'\g<1>' + os.environ["TUNNEL_RETRY_INTERVAL"]),
    (r'(?m)^(\s*dial_timeout:\s*).*$', r'\g<1>' + os.environ["TUNNEL_DIAL_TIMEOUT"]),
    (r'(?m)^(\s*up_max_bytes:\s*).*$', r'\g<1>' + os.environ["XHTTP_UP_MAX_BYTES"]),
    (r'(?m)^(\s*up_concurrency:\s*).*$', r'\g<1>' + os.environ["XHTTP_UP_CONCURRENCY"]),
    (r'(?m)^(\s*buffer_bytes:\s*).*$', r'\g<1>' + os.environ["XHTTP_BUFFER_BYTES"]),
    (r'(?m)^(\s*probe_ms:\s*).*$', r'\g<1>' + os.environ["XHTTP_PROBE_MS"]),
    (r'(?m)^(\s*socket_buf_bytes:\s*).*$', r'\g<1>' + os.environ["XHTTP_SOCKET_BUF_BYTES"]),
    (r'(?m)^(\s*sock_buf:\s*).*$', r'\g<1>' + os.environ["IPX_SOCK_BUF"]),
]
for pat, rep in replacements:
    text = re.sub(pat, rep, text)

tmp = cfg_path + ".tuning.tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write(text)
os.replace(tmp, cfg_path)
PY
        then
            warn "Failed to update YAML config for ${svc}; restoring backup."
            [ -f "${cfg}.bak" ] && cp -p "${cfg}.bak" "$cfg"
            return 1
        fi
    fi

    if ! SVC_NAME="$svc" \
         TUNING_PROFILE="$TUNING_PROFILE" \
         TUNING_GOGC="$TUNING_GOGC" \
         TUNING_GOMEMLIMIT="$TUNING_GOMEMLIMIT" \
         TUNING_GOMAXPROCS="$TUNING_GOMAXPROCS" \
         TUNING_NICE="$TUNING_NICE" \
         python3 - "$svc_file" <<'PY'
import os, sys

svc_path = sys.argv[1]
svc_name = os.environ["SVC_NAME"]
profile = os.environ["TUNING_PROFILE"]
gogc = os.environ.get("TUNING_GOGC", "")
gomem = os.environ.get("TUNING_GOMEMLIMIT", "")
gomax = os.environ.get("TUNING_GOMAXPROCS", "")
nice = os.environ.get("TUNING_NICE", "0")

with open(svc_path, encoding="utf-8") as f:
    lines = f.read().splitlines()

drop_prefixes = (
    "Environment=GOGC=",
    "Environment=GOMEMLIMIT=",
    "Environment=GOMAXPROCS=",
    "Nice=",
    "LimitNOFILE=",
    "LimitNPROC=",
    "LimitMEMLOCK=",
    "TasksMax=",
)

tuning_lines = []
if gogc:
    tuning_lines.append(f"Environment=GOGC={gogc}")
if gomem:
    tuning_lines.append(f"Environment=GOMEMLIMIT={gomem}")
if gomax:
    tuning_lines.append(f"Environment=GOMAXPROCS={gomax}")
if nice and nice != "0":
    tuning_lines.append(f"Nice={nice}")

limit_lines = [
    "LimitNOFILE=1048576",
    "LimitNPROC=infinity",
    "LimitMEMLOCK=infinity",
    "TasksMax=infinity",
]

out = []
inserted_tuning = False
inserted_limits = False
desc_updated = False

for line in lines:
    stripped = line.strip()
    if stripped.startswith("Description="):
        out.append(f"Description=DaggerConnect Tunnel ({svc_name}) [profile: {profile}]")
        desc_updated = True
        continue
    if any(stripped.startswith(p) for p in drop_prefixes):
        continue
    if stripped.startswith("ExecStart=") and not inserted_tuning:
        out.extend(tuning_lines)
        inserted_tuning = True
        out.append(line)
        out.extend(limit_lines)
        inserted_limits = True
        continue
    out.append(line)

if not desc_updated:
    out.insert(1 if out and out[0].strip() == "[Unit]" else 0,
               f"Description=DaggerConnect Tunnel ({svc_name}) [profile: {profile}]")
if not inserted_tuning:
    out.extend(tuning_lines)
if not inserted_limits:
    out.extend(limit_lines)

tmp = svc_path + ".tuning.tmp"
with open(tmp, "w", encoding="utf-8") as f:
    f.write("\n".join(out) + "\n")
os.chmod(tmp, 0o644)
os.replace(tmp, svc_path)
PY
    then
        warn "Failed to update systemd unit for ${svc}; restoring backups."
        [ -f "${cfg}.bak" ] && cp -p "${cfg}.bak" "$cfg"
        [ -f "${svc_file}.bak" ] && cp -p "${svc_file}.bak" "$svc_file"
        return 1
    fi

    step "Reloading systemd and restarting ${svc} ..."
    systemctl daemon-reload
    systemctl restart "${svc}"

    local waited=0
    while [ "$waited" -lt 8 ]; do
        sleep 1
        waited=$((waited + 1))
        systemctl is-active --quiet "${svc}" || break
    done

    if systemctl is-active --quiet "${svc}"; then
        ok "${svc} (${svc_transport:-unknown}) is running with profile: ${TUNING_PROFILE} (was: ${cur_profile})"
        if [ "$svc_transport" = "quantum" ] && { [ "$TUNING_PROFILE" = "gaming" ] || [ "$cur_profile" = "gaming" ]; }; then
            warn "Quantum gaming profile changed on ${svc}: make sure the OTHER server uses the same profile."
        fi
        return 0
    else
        warn "${svc} failed to start after applying ${TUNING_PROFILE}. Recent logs:"
        journalctl -u "${svc}" -n 20 --no-pager
        echo ""
        ask REVERT "Restore previous backup for ${svc} and restart? (y/n)" "y"
        if [ "$REVERT" = "y" ] || [ "$REVERT" = "Y" ]; then
            [ -f "${cfg}.bak" ] && cp -p "${cfg}.bak" "$cfg"
            [ -f "${svc_file}.bak" ] && cp -p "${svc_file}.bak" "$svc_file"
            if [ -f "${SYSCTL_TUNING_FILE}.bak" ]; then
                cp -p "${SYSCTL_TUNING_FILE}.bak" "${SYSCTL_TUNING_FILE}"
                sysctl -e -p "${SYSCTL_TUNING_FILE}" >/dev/null 2>&1 || true
            fi
            systemctl daemon-reload
            systemctl restart "${svc}"
            sleep 2
            if systemctl is-active --quiet "${svc}"; then
                ok "Reverted ${svc} to previous configuration and service is running."
            else
                warn "${svc} still did not start after revert — check: journalctl -u ${svc}"
            fi
        fi
        return 1
    fi
}

change_tuning_profile() {
    hr "Change Tuning Profile"
    echo ""

    mapfile -t SERVICES < <(list_services)
    if [ ${#SERVICES[@]} -eq 0 ]; then
        warn "No DaggerConnect services found."
        return 0
    fi

    local -a TARGETS=()
    if [ ${#SERVICES[@]} -eq 1 ]; then
        TARGETS=("${SERVICES[0]}")
        local prof
        prof=$(sed -n 's/^Description=.*\[profile: \([^]]*\)\].*/\1/p' "/etc/systemd/system/${SERVICES[0]}" 2>/dev/null | head -1)
        info "Service         : ${SERVICES[0]}"
        info "Current Profile : ${prof:-default/unknown}"
    else
        echo -e "  ${BOLD}Available services:${NC}"
        for i in "${!SERVICES[@]}"; do
            local st="stopped" prof=""
            systemctl is-active --quiet "${SERVICES[$i]}" && st="${GREEN}running${NC}" || st="${RED}stopped${NC}"
            prof=$(sed -n 's/^Description=.*\[profile: \([^]]*\)\].*/\1/p' "/etc/systemd/system/${SERVICES[$i]}" 2>/dev/null | head -1)
            if [ -n "$prof" ]; then
                echo -e "    $((i+1)))  ${SERVICES[$i]}   [${st}]   ${DIM}(profile: ${prof})${NC}"
            else
                echo -e "    $((i+1)))  ${SERVICES[$i]}   [${st}]"
            fi
        done
        echo "    a)  Apply to ALL installed services"
        echo ""
        ask IDX "Select service number (or a)" "1"
        if [ "${IDX,,}" = "a" ]; then
            TARGETS=("${SERVICES[@]}")
        else
            if ! [[ "$IDX" =~ ^[0-9]{1,9}$ ]] || (( 10#$IDX < 1 || 10#$IDX > ${#SERVICES[@]} )); then
                warn "Invalid selection."
                return 1
            fi
            IDX=$((10#$IDX))
            TARGETS=("${SERVICES[$((IDX-1))]}")
        fi
    fi

    if [ -f "${SYSCTL_TUNING_FILE}" ]; then
        cp -p "${SYSCTL_TUNING_FILE}" "${SYSCTL_TUNING_FILE}.bak" 2>/dev/null || true
    fi

    TRANSPORT=""
    ask_tuning_profile

    for svc_unit in "${TARGETS[@]}"; do
        apply_tuning_to_existing_service "$svc_unit"
    done
}

edit_config() {
    hr "Edit Config"
    echo ""
    pick_service "Edit config for" || return 0
    local svc="${PICKED_SVC%.service}"

    local cfg
    cfg=$(sed -n 's/^ExecStart=.* -c //p' "/etc/systemd/system/${PICKED_SVC}" 2>/dev/null | head -1)
    if [ ! -f "$cfg" ]; then
        cfg=""
        [ -f "${CONFIG_DIR}/${svc}.yaml" ] && cfg="${CONFIG_DIR}/${svc}.yaml"
        [ -f "${CONFIG_DIR}/${svc}.json" ] && cfg="${CONFIG_DIR}/${svc}.json"
    fi
    if [ -z "$cfg" ]; then
        warn "No config file found for ${svc}."
        return 0
    fi

    local ed="${EDITOR:-}"
    if [ -z "$ed" ]; then
        for cand in nano vim vi; do
            command -v "$cand" >/dev/null 2>&1 && { ed="$cand"; break; }
        done
    fi
    if [ -z "$ed" ]; then
        warn "No editor found (nano/vim/vi). Install one: apt install nano"
        return 0
    fi

    cp "$cfg" "${cfg}.bak" 2>/dev/null && info "Backup saved: ${cfg}.bak"
    info "Opening ${cfg} in ${ed} ..."
    "$ed" "$cfg"

    echo ""
    ask DORESTART "Restart the service to apply changes? (y/n)" "y"
    if [ "$DORESTART" = "y" ] || [ "$DORESTART" = "Y" ]; then
        step "Restarting ${svc} ..."
        systemctl restart "${svc}"
        sleep 2
        if systemctl is-active --quiet "${svc}"; then ok "Running with new config."; else
            warn "Service failed to start — config may be invalid."
            ask REVERT "Restore backup and restart? (y/n)" "y"
            if [ "$REVERT" = "y" ] || [ "$REVERT" = "Y" ]; then
                cp "${cfg}.bak" "$cfg" && systemctl restart "${svc}" && ok "Reverted to previous config."
            fi
        fi
    fi
}

LINKTEST_PROFILE_ID="DC-TEST"
LINKTEST_TMP_CFG=""
LT_PSK=""
LT_PROFILE=""

linktest_cleanup() {
    if [ -n "$LINKTEST_TMP_CFG" ]; then
        rm -f -- "$LINKTEST_TMP_CFG"
        LINKTEST_TMP_CFG=""
    fi
}

linktest_pick_pairing() {
    LT_PSK="${DEFAULT_TUNNEL_PSK}"
    LT_PROFILE="$LINKTEST_PROFILE_ID"
    ok "Using fixed PSK : ${LT_PSK}"
}

linktest_write_config() {
    local role="$1" peer="${2:-}" old_umask
    old_umask=$(umask)
    umask 077
    LINKTEST_TMP_CFG=$(mktemp --suffix=.json /var/tmp/dc-linktest.XXXXXX) || { umask "$old_umask"; error "Cannot create a temporary config."; }
    umask "$old_umask"
    if ! LT_PSK="$LT_PSK" LT_PROFILE="$LT_PROFILE" LT_PEER="$peer" python3 - "$role" "$LINKTEST_TMP_CFG" <<'PY'
import json, os, sys
role, path = sys.argv[1], sys.argv[2]
psk, profile, peer = os.environ["LT_PSK"], os.environ["LT_PROFILE"], os.environ.get("LT_PEER", "")
if role == "server":
    cfg = {"mode": "server", "psk": psk, "profile_id": profile,
           "listeners": [{"addr": "0.0.0.0:20000", "transport": "tcp", "maps": []}]}
else:
    cfg = {"mode": "client", "psk": psk, "profile_id": profile,
           "paths": [{"transport": "tcp", "addr": peer + ":20000"}]}
with open(path, "w", encoding="utf-8") as f:
    json.dump(cfg, f)
PY
    then
        linktest_cleanup
        error "Could not write the temporary test config."
    fi
    chmod 600 "$LINKTEST_TMP_CFG"
}

linktest_run_core() {
    local role="$1"; shift
    env ${SERVER_PUBLIC_IP:+DC_SERVER_PUBLIC_IP="$SERVER_PUBLIC_IP"} \
        "$LAUNCHER" -c "$LINKTEST_TMP_CFG" "$@"
}

linktest_firewall_hint() {
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        warn "ufw is active here: allow the listed ports, e.g. ufw allow <port>/tcp and ufw allow <port>/udp"
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        warn "firewalld is active here: allow the listed ports, e.g. firewall-cmd --add-port=<port>/tcp --add-port=<port>/udp"
    elif command -v iptables >/dev/null 2>&1 && iptables -S INPUT 2>/dev/null | grep -qE '^-P INPUT (DROP|REJECT)|-j (DROP|REJECT)'; then
        warn "iptables here drops or rejects some incoming traffic: allow the listed ports (TCP and UDP)."
    fi
}

linktest_run() {
    local role="$1" peer="${2:-}" quick="${3:-}" rc args=()
    ensure_launcher false
    echo ""
    linktest_pick_pairing
    SERVER_PUBLIC_IP=""
    if [ "$role" = "server" ]; then
        ask_server_public_ip
        echo ""
        info "Wait until this side shows \"LINK TEST waiting for the Client\","
        info "then on the other server choose Tester > Client and enter this IP: ${SERVER_PUBLIC_IP}"
        info "Allow the ports it lists (TCP and UDP) in this server's firewall while testing."
        linktest_firewall_hint
    else
        info "If the Server side is still starting, this side waits up to 90 seconds for it."
    fi
    trap linktest_cleanup EXIT
    trap 'linktest_cleanup; exit 130' INT TERM
    linktest_write_config "$role" "$peer"
    echo ""
    if [ "$role" = "server" ]; then
        args=(-linktest listen)
    else
        args=(-linktest probe -lt-peer "$peer")
        [ "$quick" = "quick" ] && args+=(-lt-quick)
    fi
    rc=0
    linktest_run_core "$role" "${args[@]}" || rc=$?
    linktest_cleanup
    return "$rc"
}

linktest_listen() {
    hr "Tester: Server side (waiting for the Client)"
    linktest_run server
}

linktest_probe() {
    local peer="$1" quick="${2:-}"
    hr "Tester: Client side (testing the path to ${peer})"
    linktest_run client "$peer" "$quick"
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        echo ""
        info "To use the result: run Install Server and Install Client and choose the transport"
        info "under RECOMMENDED on BOTH servers (same transport and profile on each)."
    fi
    return "$rc"
}

linktest_menu() {
    hr "Tester"
    info "Find out which tunnel works best between two of YOUR servers."
    info "Run the Server side first, then the Client side on the other server."
    info "Both sides automatically use PSK ${DEFAULT_TUNNEL_PSK}."
    echo ""
    echo "    1) Server   (this server waits for the test; its IP is detected)"
    echo "    2) Client   (this server runs the test against the Server)"
    echo "    0) Back"
    echo ""
    local c peer mode
    ask c "Choice" ""
    case "$c" in
        1) linktest_listen ;;
        2)
            while true; do
                ask_required peer "Server public IPv4 (the server running the Server side)"
                validate_ip "$peer" && break
                warn "Enter an IPv4 address such as 203.0.113.10."
            done
            echo ""
            echo "    1) Quick test  (about 1 minute)"
            echo "    2) Full test   (about 2-3 minutes, more accurate speeds)"
            echo ""
            ask mode "Choice" "2"
            if [ "$mode" = "1" ]; then linktest_probe "$peer" quick; else linktest_probe "$peer"; fi ;;
        0|"") return 0 ;;
        *) warn "Invalid choice: ${c}" ;;
    esac
}

show_banner() {
    echo ""
    echo -e "  ${CYAN}${BOLD}DaggerConnect Installer ${OFFLINE_VERSION} (Offline)${NC}"
    if [ -x "$LAUNCHER" ]; then
        echo -e "  ${DIM}Binary: ${LAUNCHER} (${OFFLINE_VERSION})${NC}"
    fi
    echo ""
}

show_menu() {
    echo -e "${BOLD}  Select an option:${NC}"
    echo ""
    echo -e "  ${BOLD}Install${NC}"
    echo "    1)  Install Server"
    echo "    2)  Install Client"
    echo ""
    echo -e "  ${BOLD}Manage${NC}"
    echo "    3)  Service Status"
    echo "    4)  Service Control"
    echo "    5)  Edit Config"
    echo "   11)  Change Tuning Profile"
    echo ""
    echo -e "  ${BOLD}Logs${NC}"
    echo "    6)  Recent Logs"
    echo "    7)  Live Logs"
    echo ""
    echo -e "  ${BOLD}Diagnose${NC}"
    echo "   10)  Tester (which tunnel works best between two servers)"
    echo ""
    echo -e "  ${BOLD}Other${NC}"
    echo "    8)  Remove"
    echo "    9)  Reinstall / Update Offline Binary"
    echo "    0)  Exit"
    echo ""
    ask CHOICE "Choice" ""
}

run_action() {
    ( "$@" )
    return 0
}

pause() {
    echo ""
    printf '  Press Enter to return: '
    read -r _ || exit 130
}

if [ "${BASH_SOURCE[0]}" != "${0}" ]; then
    return 0 2>/dev/null || true
fi

[ "$EUID" -ne 0 ] && { echo -e "${RED}[ERR ]${NC}  Run as root: sudo bash setup.sh"; exit 1; }
ensure_runtime_dependencies
ensure_launcher true

FIRST_DRAW=1
while true; do
    if [ "$FIRST_DRAW" -eq 0 ]; then
        clear 2>/dev/null || true
    fi
    FIRST_DRAW=0
    show_banner
    show_menu

    case "$CHOICE" in
        1)  run_action install_server        ;;
        2)  run_action install_client        ;;
        3)  run_action show_status           ;;
        4)  run_action service_control       ;;
        5)  run_action edit_config           ;;
        6)  run_action show_logs             ;;
        7)  run_action show_logs_live        ;;
        8)  run_action uninstall             ;;
        9)  run_action update_launcher       ;;
        10) run_action linktest_menu         ;;
        11) run_action change_tuning_profile ;;
        0)  echo -e "\n  ${CYAN}Bye.${NC}\n"; exit 0 ;;
        *)  warn "Invalid choice: ${CHOICE}" ;;
    esac

    pause
done
