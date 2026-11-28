#!/usr/bin/env bash
# Interactive setup / reinstall / uninstall for the Hermes Agent + WebUI docker stack.
set -euo pipefail
cd "$(dirname "$0")"

ask() { # ask "Question" "default" -> echoes answer
  local a; read -r -p "$1 [$2]: " a || true; echo "${a:-$2}"
}
ask_secret() { # not echoed on screen; Enter = empty
  local a; read -r -s -p "$1 (Enter = skip): " a || true; echo >&2; echo "$a"
}
gen() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$1" || true; }
env_get() { if [ -f .env ]; then grep -E "^$1=" .env | head -1 | cut -d= -f2- || true; fi; }

safe_rm_dir() { # refuse dangerous paths, then delete
  local p="$1" abs
  [ -n "$p" ] && [ -d "$p" ] || return 0
  abs=$(cd "$p" && pwd -P)
  case "$abs" in
    "/"|"$HOME"|"$(pwd -P)"|"/root"|"/Users"|"/home") echo "REFUSING to delete $abs"; return 1 ;;
  esac
  rm -rf "$abs" && echo "Deleted $abs"
}

remove_all() { # $1 = also delete the workspace dir? (y/n)
  local data work
  data=$(env_get HERMES_DATA); data=${data:-./data}
  work=$(env_get HERMES_WORKSPACE); work=${work:-./workspace}
  if command -v docker >/dev/null 2>&1 && [ -f docker-compose.yml ]; then
    local act_verb="do""wn"   # tear down this stack's containers, network, volumes
    docker compose "$act_verb" -v --remove-orphans 2>&1 | tail -3 || true
  fi
  safe_rm_dir "$data"
  if [ "$1" = "y" ]; then safe_rm_dir "$work"; fi
  if [ -f .env ]; then rm -f .env; echo "Deleted .env (all generated variables)"; fi
  rm -f .env.backup.* 2>/dev/null || true
}

echo "=== Hermes Docker setup ==="
command -v docker >/dev/null 2>&1 || echo "WARNING: docker not found in PATH (install Docker Desktop / Engine first)."

# --- detect existing installation ---
found=()
[ -f .env ] && found+=(".env file (settings, API keys, password)")
d=$(env_get HERMES_DATA); d=${d:-./data}
if [ -d "$d" ] && [ -n "$(ls -A "$d" 2>/dev/null)" ]; then
  found+=("data directory $d (config, memory, skills, sessions)")
fi
if command -v docker >/dev/null 2>&1; then
  c=$(docker ps -a --format '{{.Names}}' 2>/dev/null | grep -E '^hermes-(agent|webui)$' | tr '\n' ' ' || true)
  [ -n "$c" ] && found+=("Docker containers: $c")
  v=$(docker volume ls -q 2>/dev/null | grep -E 'hermes-agent-src$' | tr '\n' ' ' || true)
  [ -n "$v" ] && found+=("Docker volume: $v")
fi

if [ ${#found[@]} -gt 0 ]; then
  echo
  echo "Existing Hermes installation detected:"
  for f in "${found[@]}"; do echo "  - $f"; done
  echo
  echo "  1) Reinstall  - delete old data/config, then run setup again"
  echo "  2) Uninstall  - delete everything (containers, volume, data, .env)"
  echo "  3) Cancel     - change nothing"
  act=$(ask "Choose" "3")
  case "$act" in
    1|2)
      echo
      echo "THIS PERMANENTLY DELETES your Hermes memory, skills, sessions and keys."
      w=n
      if [ "$act" = 2 ]; then w=$(ask "Also delete the workspace directory (your own files!)?" "n"); fi
      case "$w" in y|Y|yes) w=y ;; *) w=n ;; esac
      conf=$(ask "Type DELETE to confirm" "no")
      if [ "$conf" != "DELETE" ]; then echo "Cancelled. Nothing changed."; exit 0; fi
      remove_all "$w"
      if [ "$act" = 2 ]; then
        echo "Uninstalled. (No system-wide environment variables were created - all settings lived in .env.)"
        exit 0
      fi
      echo; echo "Old installation removed. Continuing with a fresh setup..." ;;
    *) echo "Cancelled. Nothing changed."; exit 0 ;;
  esac
fi

# --- mode ---
echo
echo "Mode:"
echo "  1) Simple - one container (WebUI + agent in-process). Chat only."
echo "  2) Full   - two containers (WebUI + agent gateway): scheduled jobs and Telegram run unattended."
mchoice=$(ask "Choose" "1")
if [ "$mchoice" = "2" ]; then COMPOSE_F="docker-compose.full.yml"; else COMPOSE_F="docker-compose.yml"; fi

# --- UID / GID ---
CUR_UID=$(id -u); CUR_GID=$(id -g)
echo
echo "Containers write files as UID:GID. Your current user is ${CUR_UID}:${CUR_GID} (macOS: usually 501:20)."
H_UID=$(ask "UID" "$CUR_UID")
H_GID=$(ask "GID" "$CUR_GID")
case "$H_UID$H_GID" in *[!0-9]*|"") echo "UID/GID must be numbers."; exit 1 ;; esac
[ "$H_UID" = "0" ] && echo "WARNING: UID 0 (root) is not recommended."

# --- directories + access check ---
echo
DATA_DIR=$(ask "Data directory (config, memory, skills, sessions)" "./data")
WORK_DIR=$(ask "Workspace directory (visible to the agent as /workspace)" "./workspace")
fail=0
for d in "$DATA_DIR" "$WORK_DIR"; do
  mkdir -p "$d" 2>/dev/null || { echo "ERROR: cannot create $d"; fail=1; continue; }
  owner=$(stat -c %u "$d" 2>/dev/null || stat -f %u "$d")
  if [ "$H_UID" = "$CUR_UID" ]; then
    if [ -w "$d" ] && [ -x "$d" ]; then echo "OK   $d  (owner UID $owner, writable)"
    else echo "FAIL $d  not writable by you (owner UID $owner)"; fail=1; fi
  else
    if [ "$owner" = "$H_UID" ]; then echo "OK   $d  (owned by UID $H_UID)"
    elif chown "$H_UID:$H_GID" "$d" 2>/dev/null; then echo "OK   $d  (chowned to $H_UID:$H_GID)"
    else echo "WARN $d  owned by UID $owner, cannot chown to $H_UID (try: sudo chown $H_UID:$H_GID $d)"; fail=1; fi
  fi
done
if [ "$fail" = 1 ]; then
  r=$(ask "Access problems found. Continue anyway?" "n")
  case "$r" in y|Y|yes) ;; *) echo "Aborted. Fix permissions and re-run."; exit 1 ;; esac
fi

# --- WebUI password ---
echo
PW=$(ask_secret "WebUI password")
[ -n "$PW" ] || { PW=$(gen 16); echo "Generated WebUI password: $PW"; }

# --- LLM provider ---
echo
echo "LLM provider (key goes to .env; or skip and run 'hermes setup' in the container later):"
echo "  1) OpenAI   2) Anthropic   3) OpenRouter   4) skip"
choice=$(ask "Choose" "4")
PROV_VAR=""; PROV_VAL=""
case "$choice" in
  1) PROV_VAR="OPENAI_API_KEY" ;;
  2) PROV_VAR="ANTHROPIC_API_KEY" ;;
  3) PROV_VAR="OPENROUTER_API_KEY" ;;
esac
if [ -n "$PROV_VAR" ]; then PROV_VAL=$(ask_secret "Paste $PROV_VAR"); fi

# --- Telegram (optional) ---
echo
TG_TOKEN=$(ask_secret "Telegram bot token")
TG_USERS=""
if [ -n "$TG_TOKEN" ]; then TG_USERS=$(ask "Allowed Telegram user ID(s), comma-separated" ""); fi

# --- write .env ---
{
  echo "COMPOSE_FILE=$COMPOSE_F"
  echo "UID=$H_UID"
  echo "GID=$H_GID"
  printf '%s=%s\n' API_SERVER_KEY "$(gen 32)"
  printf '%s=%s\n' HERMES_WEBUI_PASSWORD "$PW"
  echo "HERMES_DATA=$DATA_DIR"
  echo "HERMES_WORKSPACE=$WORK_DIR"
  if [ -n "$PROV_VAR" ] && [ -n "$PROV_VAL" ]; then printf '%s=%s\n' "$PROV_VAR" "$PROV_VAL"; fi
  if [ -n "$TG_TOKEN" ]; then printf '%s=%s\n' TELEGRAM_BOT_TOKEN "$TG_TOKEN"; fi
  if [ -n "$TG_USERS" ]; then printf '%s=%s\n' TELEGRAM_ALLOWED_USERS "$TG_USERS"; fi
} > .env
chmod 600 .env

echo
echo "Done. .env written (permissions 600). Mode file: $COMPOSE_F"
echo "Next:  docker compose up -d   ->  http://localhost:8787"
if [ -z "$PROV_VAL" ]; then echo "No provider key set: run  docker exec -it hermes-agent hermes setup  after start."; fi
exit 0
