FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

# 1. Base system, SSH, tmux, and dev toolchain
RUN apt-get update && apt-get install -y --no-install-recommends \
    openssh-server \
    supervisor \
    tmux \
    git \
    curl \
    ca-certificates \
    ripgrep \
    jq \
    sudo \
    locales \
    tzdata \
    gnupg \
    less \
    iproute2 \
    dnsutils \
    procps \
    unzip \
    vim \
    python3 \
    python3-venv \
    python3-pip \
    && rm -rf /var/lib/apt/lists/*

# 2. Locale and default timezone (overridden dynamically at startup via TZ env)
RUN locale-gen en_US.UTF-8 \
    && update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
ENV LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    TZ=America/Los_Angeles
RUN ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime \
    && printf '%s\n' "${TZ}" > /etc/timezone

# 3. Node.js 24 LTS and GitHub CLI via official signed apt repositories
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
        | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg \
    && chmod a+r /etc/apt/keyrings/nodesource.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_24.x nodistro main" \
        > /etc/apt/sources.list.d/nodesource.list \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod a+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends nodejs gh \
    && rm -rf /var/lib/apt/lists/*

# 4. Ensure non-root dev user owns UID/GID 1000 (rename Ubuntu 24.04 default user if present)
RUN if id -u ubuntu >/dev/null 2>&1; then \
        usermod -l dev -d /home/dev -m ubuntu && groupmod -n dev ubuntu; \
    else \
        useradd -m -s /bin/bash -u 1000 dev; \
    fi \
    && chsh -s /bin/bash dev \
    && echo "dev ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/dev \
    && chmod 0440 /etc/sudoers.d/dev

# 5. Configure sshd: disable client AcceptEnv, validate config, never bake host keys
COPY sshd_dev.conf /etc/ssh/sshd_config.d/00-dev.conf
RUN mkdir -p /run/sshd /var/lib/box-state \
    && chmod 0700 /var/lib/box-state \
    && sed -i 's/^[[:space:]]*AcceptEnv/#AcceptEnv/' /etc/ssh/sshd_config \
    && rm -f /etc/ssh/ssh_host_* \
    && ssh-keygen -q -t ed25519 -N "" -f /var/lib/box-state/ssh_host_ed25519_key \
    && ssh-keygen -q -t rsa -b 3072 -N "" -f /var/lib/box-state/ssh_host_rsa_key \
    && sshd -t -f /etc/ssh/sshd_config \
    && rm -f /var/lib/box-state/ssh_host_*

# 6. Hook runtime env cleanup script into both login and interactive non-login shells
RUN printf '%s\n' '[ -r /etc/devbox-env.sh ] && . /etc/devbox-env.sh' > /etc/profile.d/99-devbox-env.sh \
    && chmod 0644 /etc/profile.d/99-devbox-env.sh \
    && printf '\n%s\n' '[ -r /etc/devbox-env.sh ] && . /etc/devbox-env.sh' >> /etc/bash.bashrc

COPY supervisord.conf /etc/supervisor/supervisord.conf
COPY tmux.conf /etc/tmux.conf
COPY --chmod=0755 ssh-clean-exec /usr/local/bin/ssh-clean-exec
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

EXPOSE 22

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["sh", "-c", "test -S /var/run/supervisor.sock && pgrep -x sshd >/dev/null"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["/usr/bin/supervisord", "-c", "/etc/supervisor/supervisord.conf"]
