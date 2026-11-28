# hermes-docker

Hermes Agent + Hermes WebUI in Docker, ready to run on any machine
(macOS, Linux, Windows/WSL2). Two modes, chosen by `setup.sh`:

| Mode | Compose file | Containers | Good for |
|---|---|---|---|
| **Simple** (default) | `docker-compose.yml` | WebUI (runs the agent in-process) | chat; no unattended cron/Telegram |
| **Full** | `docker-compose.full.yml` | WebUI + agent gateway | scheduled jobs and Telegram running while the browser is closed |

Based on the official `nesquena/hermes-webui` compose files. `setup.sh` stores the choice as
`COMPOSE_FILE` in `.env`, so a plain `docker compose up -d` always uses the right file.

## Requirements
- Docker Desktop (macOS/Windows) or Docker Engine + Compose plugin (Linux)
- An LLM provider key (OpenAI, Anthropic, OpenRouter, ...) - or configure it later

## Quick start
```bash
git clone https://github.com/Skarbki/hermes-docker.git
cd hermes-docker
bash setup.sh          # interactive: UID/GID, folders, password, provider key
docker compose up -d
```
Open http://localhost:8787 (log in with the password from setup).

If you skipped the provider key, run the wizard inside the container:
```bash
docker exec -it hermes-agent hermes setup
```

## What `setup.sh` does
- Detects an existing installation (`.env`, data folder, containers, volume) and offers:
  **reinstall**, **uninstall** (removes containers, volume, data, `.env`) or cancel.
  Deleting requires typing `DELETE`; the workspace folder is only removed if you say so.
- Asks for the mode (simple / full).
- Asks for UID/GID and checks that the data/workspace folders are accessible.
- Writes `.env` (permissions 600). Everything lives in this folder - no system-wide variables.

Always run it with `bash setup.sh` and copy the whole file (a lost `#!` first line breaks it).

## Layout
| Path | Purpose |
|---|---|
| `./data` | Hermes home: config, memory, skills, sessions (back this folder up) |
| `./workspace` | Files visible to the agent as `/workspace` |
| `.env` | Generated settings and keys - never commit (see `.gitignore`) |
| volume `hermes-agent-src` | Full mode only: agent source shared with the WebUI (managed by Docker) |

## Daily use
    docker compose logs -f      # logs
    docker compose down         # stop (data stays in ./data)
    docker compose up -d        # start

## Upgrade
Simple mode: `docker compose pull && docker compose up -d --force-recreate`.

Full mode:
    docker compose down
    docker volume rm $(basename "$PWD")_hermes-agent-src   # not refreshed automatically
    docker compose pull && docker compose up -d

## Notes
- Ports are bound to 127.0.0.1 only. For remote access use an SSH tunnel; never expose without a password.
- Telegram needs Full mode (the gateway). In Simple mode the token in `.env` is ignored.
- Tools triggered from the WebUI run in the WebUI container (upstream limitation).
- If you get "Permission denied" on `./data`, make sure UID/GID in `.env` own the folder
  (`sudo chown UID:GID data workspace`).
