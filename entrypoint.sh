#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="/var/lib/box-state"
SSH_DIR="/home/dev/.ssh"
AUTHORIZED_KEYS="${SSH_DIR}/authorized_keys"
DEFAULT_TZ="America/Los_Angeles"
TZ_NAME="${TZ:-${DEFAULT_TZ}}"

# 1. Validate and apply timezone dynamically
if [[ "${TZ_NAME}" != *".."* && -f "/usr/share/zoneinfo/${TZ_NAME}" ]]; then
    ln -snf "/usr/share/zoneinfo/${TZ_NAME}" /etc/localtime
    printf '%s\n' "${TZ_NAME}" > /etc/timezone
else
    echo "WARN: invalid TZ '${TZ_NAME}', falling back to ${DEFAULT_TZ}" >&2
    TZ_NAME="${DEFAULT_TZ}"
    ln -snf "/usr/share/zoneinfo/${TZ_NAME}" /etc/localtime
    printf '%s\n' "${TZ_NAME}" > /etc/timezone
fi

# 2. Write runtime env cleanup script (never includes SSH_PUBLIC_KEY)
{
    printf '%s\n' 'unset SSH_CLIENT SSH_CONNECTION SSH_TTY SSH_AUTH_SOCK'
    printf '%s\n' 'export LANG=en_US.UTF-8'
    printf '%s\n' 'export LC_ALL=en_US.UTF-8'
    printf 'export TZ=%q\n' "${TZ_NAME}"
    printf '%s\n' 'export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1'
    printf '%s\n' 'export DISABLE_TELEMETRY=1'
    printf '%s\n' 'export DISABLE_ERROR_REPORTING=1'
    printf '%s\n' 'export DO_NOT_TRACK=1'
    printf '%s\n' 'export DISABLE_AUTOUPDATER=1'
    printf '%s\n' 'export DISABLE_FEEDBACK_COMMAND=1'
    printf '%s\n' 'export CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1'
    printf '%s\n' 'export CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1'
    printf '%s\n' 'export CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1'
    printf '%s\n' 'export CLAUDE_CODE_DISABLE_AGENT_PROGRESS_SUMMARIES=1'
} > /etc/devbox-env.sh
chmod 0644 /etc/devbox-env.sh

cat <<'EOF' > /etc/default/locale
LANG=en_US.UTF-8
LC_ALL=en_US.UTF-8
EOF

# 3. Persist machine-id and supervisor drop-ins in box-state volume
mkdir -p "${STATE_DIR}/supervisor.d" /var/log/supervisor
chmod 0700 "${STATE_DIR}" "${STATE_DIR}/supervisor.d"
if [[ ! -s "${STATE_DIR}/machine-id" ]]; then
    tr -d '-' < /proc/sys/kernel/random/uuid > "${STATE_DIR}/machine-id"
fi
cp "${STATE_DIR}/machine-id" /etc/machine-id
chmod 0444 /etc/machine-id

# 4. Persist SSH host keys in box-state volume
if [[ ! -f "${STATE_DIR}/ssh_host_ed25519_key" ]]; then
    ssh-keygen -q -t ed25519 -N "" -f "${STATE_DIR}/ssh_host_ed25519_key"
fi
if [[ ! -f "${STATE_DIR}/ssh_host_rsa_key" ]]; then
    ssh-keygen -q -t rsa -b 3072 -N "" -f "${STATE_DIR}/ssh_host_rsa_key"
fi
chmod 0600 "${STATE_DIR}/ssh_host_ed25519_key" "${STATE_DIR}/ssh_host_rsa_key"
chmod 0644 "${STATE_DIR}/ssh_host_ed25519_key.pub" "${STATE_DIR}/ssh_host_rsa_key.pub"

# 5. Ensure sshd runtime dir, /home/dev root owner (non-recursive), and seed SSH_PUBLIC_KEY
mkdir -p /run/sshd
chmod 0755 /run/sshd
chown dev:dev /home/dev

mkdir -p "${SSH_DIR}"
touch "${AUTHORIZED_KEYS}"
if [[ -n "${SSH_PUBLIC_KEY:-}" ]]; then
    while IFS= read -r key_line; do
        key_line="${key_line%$'\r'}"
        key_line="${key_line#"${key_line%%[![:space:]]*}"}"
        key_line="${key_line%"${key_line##*[![:space:]]}"}"
        [[ -z "${key_line}" ]] && continue
        if ! grep -Fxq "${key_line}" "${AUTHORIZED_KEYS}"; then
            printf '%s\n' "${key_line}" >> "${AUTHORIZED_KEYS}"
        fi
    done <<< "${SSH_PUBLIC_KEY}"
fi
chown dev:dev "${SSH_DIR}" "${AUTHORIZED_KEYS}"
chmod 0700 "${SSH_DIR}"
chmod 0600 "${AUTHORIZED_KEYS}"

# Seed default Claude Code settings once (never overwrite user edits)
CLAUDE_DIR="/home/dev/.claude"
CLAUDE_SETTINGS="${CLAUDE_DIR}/settings.json"
if [[ ! -f "${CLAUDE_SETTINGS}" ]]; then
    mkdir -p "${CLAUDE_DIR}"
    cat <<'EOF' > "${CLAUDE_SETTINGS}"
{
  "env": {
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    "DISABLE_TELEMETRY": "1",
    "DISABLE_ERROR_REPORTING": "1",
    "DO_NOT_TRACK": "1",
    "DISABLE_AUTOUPDATER": "1",
    "DISABLE_FEEDBACK_COMMAND": "1",
    "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY": "1",
    "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL": "1",
    "CLAUDE_CODE_DISABLE_TERMINAL_TITLE": "1",
    "CLAUDE_CODE_DISABLE_AGENT_PROGRESS_SUMMARIES": "1"
  }
}
EOF
    chown dev:dev "${CLAUDE_DIR}" "${CLAUDE_SETTINGS}"
    chmod 0700 "${CLAUDE_DIR}"
    chmod 0600 "${CLAUDE_SETTINGS}"
fi

unset SSH_PUBLIC_KEY

exec "$@"
