#!/usr/bin/env bash
set -euo pipefail

DEVBOX_CONTAINER="${DEVBOX_CONTAINER:-devbox}"
TUNNEL_CONTAINER="${TUNNEL_CONTAINER:-devbox-tunnel}"
CHECK_IP=1

usage() {
    cat <<'EOF'
Usage: ./check.sh [--no-ip] [-h|--help]

Run on the Docker host to verify the local devbox and tunnel containers,
plus outbound connectivity from inside the devbox container.

Environment overrides:
  DEVBOX_CONTAINER  (default: devbox)
  TUNNEL_CONTAINER  (default: devbox-tunnel)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-ip)  CHECK_IP=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *)        echo "ERROR: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

pass() { printf '[OK]   %s\n' "$1"; }
warn() { printf '[WARN] %s\n' "$1"; }
fail() { printf '[FAIL] %s\n' "$1"; FAILED=1; }
FAILED=0

if ! command -v docker >/dev/null 2>&1; then
    fail "docker command not found"
    exit 1
fi

echo "=== Checking containers (${DEVBOX_CONTAINER}, ${TUNNEL_CONTAINER}) ==="

# 1. Container runtime state
DEVBOX_STATUS=$(docker inspect -f '{{.State.Status}}:{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${DEVBOX_CONTAINER}" 2>/dev/null || echo "missing:none")
if [[ "${DEVBOX_STATUS}" == "running:healthy" ]]; then
    pass "${DEVBOX_CONTAINER}: running (healthy)"
elif [[ "${DEVBOX_STATUS}" == "running:"* ]]; then
    warn "${DEVBOX_CONTAINER}: ${DEVBOX_STATUS}"
else
    fail "${DEVBOX_CONTAINER}: ${DEVBOX_STATUS}"
    exit 1
fi

TUNNEL_STATUS=$(docker inspect -f '{{.State.Status}}' "${TUNNEL_CONTAINER}" 2>/dev/null || echo "missing")
if [[ "${TUNNEL_STATUS}" == "running" ]]; then
    pass "${TUNNEL_CONTAINER}: running"
else
    fail "${TUNNEL_CONTAINER}: ${TUNNEL_STATUS}"
fi

# 2. Tunnel registration check (from recent logs)
if [[ "${TUNNEL_STATUS}" == "running" ]]; then
    TUNNEL_LOGS=$(docker logs --tail 100 "${TUNNEL_CONTAINER}" 2>&1 || true)
    REG_COUNT=$(printf '%s\n' "${TUNNEL_LOGS}" | grep -c 'Registered tunnel connection' || true)
    ERR_COUNT=$(printf '%s\n' "${TUNNEL_LOGS}" | grep -cE ' ERR |failed to connect|unauthorized' || true)
    if [[ "${REG_COUNT}" -gt 0 ]]; then
        pass "Tunnel registered connections (recent logs): ${REG_COUNT}"
    else
        fail "Tunnel has no 'Registered tunnel connection' entries in recent logs"
    fi
    if [[ "${ERR_COUNT}" -gt 0 ]]; then
        warn "Tunnel recent logs contain ${ERR_COUNT} error line(s); check: docker logs ${TUNNEL_CONTAINER}"
    fi
fi

# 3. Internal devbox state & outbound connectivity
if ! INSIDE_OUT=$(docker exec -i "${DEVBOX_CONTAINER}" bash -s -- "${CHECK_IP}" <<'EOF'
set -u
CHECK_IP="$1"

echo "SUP_SSHD=$(supervisorctl status sshd 2>/dev/null | awk '{print $2}' || echo unknown)"
echo "DATE=$(date)"
echo "TZ=$(cat /etc/timezone 2>/dev/null || echo unknown)"
echo "NODE=$(node -v 2>/dev/null || echo missing)"
echo "MACHINE_ID=$(cat /etc/machine-id 2>/dev/null || echo missing)"
echo "HOST_KEYS=$(ls /var/lib/box-state/ssh_host_*_key 2>/dev/null | wc -l)"
echo "AUTH_KEYS=$(grep -cve '^[[:space:]]*$' /home/dev/.ssh/authorized_keys 2>/dev/null || echo 0)"
echo "IFACES=$(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | cut -d@ -f1 | paste -sd, - || echo unknown)"
echo "DNS=$(awk '/^nameserver/{print $2}' /etc/resolv.conf 2>/dev/null | paste -sd, - || echo unknown)"

check_http() {
    local label="$1" url="$2" code
    code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 8 "${url}" 2>/dev/null) || true
    echo "HTTP_${label}=${code:-000}"
}

check_http GITHUB "https://github.com"
check_http ANTHROPIC "https://api.anthropic.com"
check_http CLOUDFLARE "https://www.cloudflare.com/cdn-cgi/trace"

if [[ "${CHECK_IP}" == "1" ]]; then
    IP4_JSON=$(curl -4 -fsS --connect-timeout 5 --max-time 8 https://ipinfo.io/json 2>/dev/null || true)
    if [[ -n "${IP4_JSON}" ]]; then
        echo "IP4=$(printf '%s' "${IP4_JSON}" | jq -r '"\(.ip) (\(.country)/\(.region), \(.org))"' 2>/dev/null || echo parse_error)"
    else
        echo "IP4=unavailable"
    fi
    IP6_JSON=$(curl -6 -fsS --connect-timeout 5 --max-time 8 https://ipinfo.io/json 2>/dev/null || true)
    if [[ -n "${IP6_JSON}" ]]; then
        echo "IP6=$(printf '%s' "${IP6_JSON}" | jq -r '"\(.ip) (\(.country)/\(.region), \(.org))"' 2>/dev/null || echo parse_error)"
    else
        echo "IP6=none"
    fi
fi
EOF
); then
    fail "Failed to exec checks inside ${DEVBOX_CONTAINER}"
    exit 1
fi

get_val() {
    printf '%s\n' "${INSIDE_OUT}" | sed -n "s/^$1=//p" | head -n1
}

SUP_SSHD=$(get_val SUP_SSHD)
[[ "${SUP_SSHD}" == "RUNNING" ]] && pass "sshd (supervisord): RUNNING" || fail "sshd (supervisord): ${SUP_SSHD}"

pass "Container time: $(get_val DATE) (TZ=$(get_val TZ))"
pass "Runtime: node=$(get_val NODE) | machine-id=$(get_val MACHINE_ID) | host-keys=$(get_val HOST_KEYS)"

AUTH_KEYS=$(get_val AUTH_KEYS)
if [[ "${AUTH_KEYS:-0}" -ge 1 ]]; then
    pass "authorized_keys entries: ${AUTH_KEYS}"
else
    fail "authorized_keys is empty (SSH login will fail)"
fi

pass "Interfaces: $(get_val IFACES) | DNS: $(get_val DNS)"

# Any valid 1xx-5xx HTTP status confirms TCP/TLS reachability
for target in GITHUB ANTHROPIC CLOUDFLARE; do
    code=$(get_val "HTTP_${target}")
    if [[ "${code}" =~ ^[1-5][0-9][0-9]$ ]]; then
        pass "Reachable ${target} (HTTP ${code})"
    else
        fail "Unreachable ${target} from inside ${DEVBOX_CONTAINER} (code=${code:-000})"
    fi
done

if [[ "${CHECK_IP}" == "1" ]]; then
    IP4=$(get_val IP4)
    IP6=$(get_val IP6)
    if [[ "${IP4}" == "unavailable" || -z "${IP4}" ]]; then
        warn "Outbound IPv4 lookup unavailable"
    else
        pass "Outbound IPv4: ${IP4}"
    fi
    if [[ "${IP6}" != "none" && -n "${IP6}" ]]; then
        pass "Outbound IPv6: ${IP6}"
    fi
fi

# 4. Shared Docker network check (cloudflared image is distroless, no sh/nc)
if [[ "${TUNNEL_STATUS}" == "running" ]]; then
    COMMON_NET=$(comm -12 \
        <(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}{{"\n"}}{{end}}' "${DEVBOX_CONTAINER}" | grep -v '^$' | sort) \
        <(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}{{"\n"}}{{end}}' "${TUNNEL_CONTAINER}" | grep -v '^$' | sort) \
        | head -n1 || true)
    if [[ -n "${COMMON_NET}" ]]; then
        pass "Shared Docker network: ${COMMON_NET}"
    else
        fail "${DEVBOX_CONTAINER} and ${TUNNEL_CONTAINER} share no Docker network"
    fi
fi

if [[ "${FAILED}" -ne 0 ]]; then
    echo "=== RESULT: FAILED ==="
    exit 1
fi
echo "=== RESULT: PASS ==="
