# shellcheck shell=bash
#
# install/crawl4ai.sh - Crawl4AI, a web crawler API that runs a real browser.
#
# Runs inside the container, sourced by misc/install.func.
#
# EXPERIMENTAL: upstream supports the server only as a Docker image. This
# does by hand what these files do, written against v0.9.6:
#
#   https://github.com/unclecode/crawl4ai/blob/v0.9.6/Dockerfile
#       the Python packages, Chromium, the read-only app folder and the
#       unprivileged user
#   https://github.com/unclecode/crawl4ai/blob/v0.9.6/deploy/docker/entrypoint.sh
#       the API token, the Redis password and the address it listens on
#   https://github.com/unclecode/crawl4ai/blob/v0.9.6/deploy/docker/supervisord.conf
#       the Redis and gunicorn command lines, here as systemd services
#   https://github.com/unclecode/crawl4ai/blob/v0.9.6/deploy/docker/requirements.txt
#       the server's own Python packages, installed from this file
#
# Different from upstream: Debian's Valkey instead of Redis (it speaks the
# same protocol), Debian 13's Python, and only the browser the server uses.
#
# C4_BUILD_SUM is a checksum of the first three. A release where they differ
# needs a look by a person first, so the recipe refuses to install it.
#
# There are two slots, /opt/crawl4ai/a and /opt/crawl4ai/b, and 'current'
# links to the one in use. An update is built in the other one, so it is
# complete before the switch, and going back is moving the link.

# shellcheck disable=SC2034  # read by misc/install.func
{
  APP_PORTS="11235/tcp (API and playground), 6379 on 127.0.0.1 only (Valkey)"
  APP_CONFIG="/etc/crawl4ai/crawl4ai.env (settings and the API token)"
}

C4_REPO="https://github.com/unclecode/crawl4ai"
C4_BUILD_SUM="20209b2b7857b1d69b52cc244e9e23ec06ed60e339e3838c0d4830dca4367b39"
C4_BUILD_VERSION="0.9.6"
C4_DIR="/opt/crawl4ai"
C4_CURRENT="${C4_DIR}/current"
C4_ENV="/etc/crawl4ai/crawl4ai.env"
C4_STATE="/var/lib/crawl4ai"
C4_USER="crawl4ai"
C4_UNIT="/etc/systemd/system/crawl4ai.service"
C4_PORT=11235

app_install() {
  local ver
  step "Installing Crawl4AI's packages"
  apt_quiet install --no-install-recommends git python3-venv python3-dev \
    build-essential valkey-server valkey-tools openssl
  ver=$(c4_latest)
  if ! getent passwd "$C4_USER" >/dev/null; then
    useradd --system --user-group --no-create-home --home-dir "$C4_STATE" \
      --shell /usr/sbin/nologin "$C4_USER"
  fi
  install -d -m 0755 "$C4_DIR"
  c4_build "$ver" a || fail "Could not install Crawl4AI ${ver}."
  c4_link a
  c4_write_env
  c4_write_unit
  step "Starting Crawl4AI"
  systemctl daemon-reload
  systemctl enable crawl4ai >/dev/null 2>&1
  systemctl restart crawl4ai || fail "Crawl4AI did not start; see: journalctl -u crawl4ai -n 50"
  c4_wait_ready || {
    journalctl -u crawl4ai -n 40 --no-pager >&2 || true
    fail "Crawl4AI did not answer; see: journalctl -u crawl4ai -n 50"
  }
}

app_update() {
  local new cur old_slot new_slot
  cur=$(app_version) || fail "Cannot read the installed version from ${C4_CURRENT}, so nothing was changed."
  new=$(c4_latest)
  if [[ "$new" == "$cur" ]]; then
    msg "Crawl4AI ${cur} is already the latest release."
    return 0
  fi
  if [[ "$(printf '%s\n%s\n' "$new" "$cur" | sort -V | head -n 1)" == "$new" ]]; then
    fail "The newest release (${new}) is older than the installed ${cur}; not downgrading."
  fi

  old_slot=$(readlink "$C4_CURRENT")
  if [[ "$old_slot" == a ]]; then new_slot=b; else new_slot=a; fi
  c4_build "$new" "$new_slot" ||
    fail "Could not install Crawl4AI ${new}; ${cur} is still running, unchanged."
  step "Switching Crawl4AI ${cur} -> ${new}"
  c4_link "$new_slot"
  c4_write_unit
  systemctl daemon-reload
  if systemctl restart crawl4ai && c4_wait_ready; then
    msg "Crawl4AI is now ${new}. Your settings were not changed."
    return 0
  fi

  journalctl -u crawl4ai -n 30 --no-pager >&2 || true
  warn "Crawl4AI ${new} does not work here; going back to ${cur}."
  c4_link "$old_slot"
  if ! systemctl restart crawl4ai || ! c4_wait_ready; then
    fail "Going back failed too; see: journalctl -u crawl4ai -n 50"
  fi
  fail "Crawl4AI was not updated; ${cur} is running again."
}

app_web() {
  printf 'http %s /playground/\n' "$(c4_port)"
}

app_version() {
  [[ -r "${C4_CURRENT}/version" ]] || return 1
  tr -d '[:space:]' <"${C4_CURRENT}/version"
}

# ---- helpers ----------------------------------------------------------------

c4_latest() {
  local final v
  # /releases/latest redirects to /releases/tag/v<version>; no API limit applies.
  final=$(curl -fsL --retry 2 --max-time 30 -o /dev/null -w '%{url_effective}' "${C4_REPO}/releases/latest") ||
    fail "Could not reach ${C4_REPO} to find the newest version."
  v=${final##*/v}
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Could not read a version from ${final}."
  printf '%s' "$v"
}

# The lines with the version number differ in every release.
c4_build_sum() {   # <source folder>
  ( cd "$1" && cat Dockerfile deploy/docker/entrypoint.sh deploy/docker/supervisord.conf |
      sed '/C4AI_VER/d' | sha256sum | cut -d ' ' -f 1 )
}

c4_clear_slot() {   # <a|b>
  case "$1" in
    a) rm -rf /opt/crawl4ai/a ;;
    b) rm -rf /opt/crawl4ai/b ;;
    *) return 1 ;;
  esac
}

# Every step is chained: this runs as a condition, where 'set -e' is off.
c4_build() {   # <version> <slot>
  local dir="${C4_DIR}/$2"
  local -x TMPDIR=/var/tmp PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_CACHE_DIR=1 PIP_ROOT_USER_ACTION=ignore
  local -x PLAYWRIGHT_BROWSERS_PATH="${dir}/browsers"
  c4_clear_slot "$2" || return 1
  step "Downloading Crawl4AI $1"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "v$1" "$C4_REPO" "${dir}/src" || return 1
  if [[ "$(c4_build_sum "${dir}/src")" != "$C4_BUILD_SUM" ]]; then
    warn "Crawl4AI $1 is built differently from ${C4_BUILD_VERSION}, which this recipe was written for. The recipe has to be checked against it first: https://github.com/farmnerds-net/proxmox-recipes-experimental/issues"
    return 1
  fi
  step "Installing its Python packages"
  python3 -m venv "${dir}/venv" &&
    "${dir}/venv/bin/pip" install --quiet --upgrade pip &&
    "${dir}/venv/bin/pip" install --quiet -r "${dir}/src/deploy/docker/requirements.txt" "${dir}/src" || return 1
  step "Installing the browser"
  # playwright and patchright, its harder to detect twin, can want different builds.
  "${dir}/venv/bin/playwright" install --with-deps chromium >/dev/null &&
    "${dir}/venv/bin/patchright" install chromium >/dev/null &&
    cp -r "${dir}/src/deploy/docker" "${dir}/app" &&
    printf '%s\n' "$1" >"${dir}/version" &&
    chmod -R a+rX,go-w "$dir"
}

c4_link() {   # <slot>
  ln -sfn "$1" "${C4_CURRENT}.new" && mv -Tf "${C4_CURRENT}.new" "$C4_CURRENT"
}

# Written once: after that it belongs to the user.
c4_write_env() {
  local redis_pass
  if [[ -e "$C4_ENV" ]]; then return 0; fi
  step "Setting up Valkey and the settings"
  redis_pass=$(openssl rand -hex 32)
  install -m 0640 -g valkey /dev/null /etc/valkey/crawl4ai.conf
  printf 'bind 127.0.0.1 -::1\nrequirepass %s\n' "$redis_pass" >/etc/valkey/crawl4ai.conf
  printf '\n# Added by proxmox-recipes\ninclude /etc/valkey/crawl4ai.conf\n' >>/etc/valkey/valkey.conf
  # PrivateUsers does not work in an unprivileged container.
  install -d /etc/systemd/system/valkey-server.service.d
  printf '[Service]\nPrivateUsers=false\n' >/etc/systemd/system/valkey-server.service.d/container.conf
  systemctl daemon-reload
  systemctl enable valkey-server >/dev/null 2>&1
  systemctl restart valkey-server || fail "Valkey did not start; see: journalctl -u valkey-server -n 50"

  install -d -m 0755 "${C4_ENV%/*}"
  install -m 0600 /dev/null "$C4_ENV"
  cat >"$C4_ENV" <<CONF
# Crawl4AI settings, written once by proxmox-recipes. Updates leave this file
# alone. After a change: systemctl restart crawl4ai

# Every request must send this as 'Authorization: Bearer <token>'.
CRAWL4AI_API_TOKEN=$(openssl rand -hex 32)
REDIS_PASSWORD=${redis_pass}
CRAWL4AI_PORT=${C4_PORT}

# Set to true to let it open pages on private addresses (your own network).
CRAWL4AI_ALLOW_INTERNAL_URLS=false

# For the features that use a language model, any OpenAI-style server:
# LLM_PROVIDER=openai/model-name
# LLM_BASE_URL=http://192.168.1.50:8080/v1
# LLM_API_KEY=
CONF
}

c4_write_unit() {
  cat >"$C4_UNIT" <<UNIT
# Written by proxmox-recipes, from Crawl4AI's deploy/docker/supervisord.conf.
# Every update writes this file again: change settings in ${C4_ENV}, or use
# 'systemctl edit crawl4ai'.
[Unit]
Description=Crawl4AI server
After=network-online.target valkey-server.service
Wants=network-online.target
Requires=valkey-server.service

[Service]
User=${C4_USER}
Group=${C4_USER}
StateDirectory=crawl4ai crawl4ai/outputs
StateDirectoryMode=0700
WorkingDirectory=${C4_CURRENT}/app
Environment=HOME=${C4_STATE} CRAWL4_AI_BASE_DIRECTORY=${C4_STATE}
Environment=PLAYWRIGHT_BROWSERS_PATH=${C4_CURRENT}/browsers
Environment=PATH=${C4_CURRENT}/venv/bin:/usr/bin:/bin
Environment=PYTHON_ENV=production PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
Environment=REDIS_HOST=127.0.0.1 REDIS_PORT=6379
Environment=CRAWL4AI_PORT=${C4_PORT}
EnvironmentFile=${C4_ENV}
ExecStart=${C4_CURRENT}/venv/bin/gunicorn --bind 0.0.0.0:\${CRAWL4AI_PORT} --workers 1 --threads 4 --timeout 1800 --graceful-timeout 30 --keep-alive 300 --log-level info --limit-request-line 8190 --limit-request-fields 100 --worker-class uvicorn.workers.UvicornWorker server:app
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
CapabilityBoundingSet=
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
UNIT
}

c4_port() {
  local port
  port=$(sed -n 's/^CRAWL4AI_PORT=\([0-9]\{1,5\}\).*/\1/p' "$C4_ENV" 2>/dev/null | tail -n 1)
  printf '%s' "${port:-$C4_PORT}"
}

c4_wait_ready() {
  local port deadline=$(( SECONDS + 180 ))
  port=$(c4_port)
  step "Waiting for Crawl4AI on port ${port}"
  # By the clock: with a broken release, requests hang instead of failing.
  while (( SECONDS < deadline )); do
    if curl -fs -o /dev/null --max-time 5 "http://127.0.0.1:${port}/health"; then
      return 0
    fi
    sleep 2
  done
  return 1
}
