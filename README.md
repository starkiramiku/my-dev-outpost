# my-dev-outpost

Minimal Ubuntu 24.04 remote dev container (`ghcr.io/starkiramiku/skm-dev-outpost`) with SSH, `tmux`, `supervisord`, and a `cloudflared` tunnel sidecar. No exposed ports, privileged flags, or bind mounts.

## Deploy

1. Copy `docker-compose.example.yml` to `docker-compose.yml` and `.env.example` to `.env`.
2. Fill in `SSH_PUBLIC_KEY`, `TUNNEL_TOKEN`, and `TZ` in `.env` (override `DEVBOX_IMAGE` or `CLOUDFLARED_VERSION` if needed).
3. Start:
   ```bash
   docker compose up -d
   ```

## Tunnel Route

In Cloudflare Zero Trust → **Tunnels → Configure → Public Hostname**:
- **Type**: `SSH`
- **URL**: `devbox:22`

## Connect

Install `cloudflared`, add to `~/.ssh/config`, then run `ssh devbox`:

```sshconfig
Host devbox
    HostName ssh.example.com
    User dev
    IdentityFile ~/.ssh/id_ed25519
    ProxyCommand cloudflared access ssh --hostname %h
    SendEnv -*
    Compression yes
```

## Notes

- **Volumes**: `dev-home` (`/home/dev`) and `box-state` (`/var/lib/box-state` for `machine-id`, SSH host keys, and `supervisor.d/*.conf`).
- **Services**: add configs under `/var/lib/box-state/supervisor.d/`, then run `sudo supervisorctl reread && sudo supervisorctl update`.
- **Base**: `linux/amd64` + `linux/arm64`, user `dev` (`1000:1000`) with passwordless `sudo`.
