# shellcheck shell=bash
#
# install/mansfield.sh - Mansfield Server, a self-hosted remote desktop server
# (a RustDesk-compatible rendezvous server, admin API and web UI in one Rust
# binary), plus the stock RustDesk relay (hbbr).
#
# Runs inside the container, sourced by misc/install.func.
#
# This is an EXPERIMENTAL recipe in the sense that matters here: Mansfield is
# the author's own project and its releases are private, so the .deb comes
# from a URL you give it, pinned by sha256 (see ct/mansfield.sh), not from a
# public release page. It follows these files, written against Mansfield
# v0.8.0 and rustdesk-server 1.1.16:
#
#   Mansfield repo (farmnerds-net/mansfield, private):
#     deploy/scripts/m0-install-rustdesk.sh   service user, hardening drop-in
#                                             and release discovery for the
#                                             stock RustDesk server .debs
#     deploy/rustdesk/hbbr-override.conf      the hardened hbbr unit drop-in
#     deploy/nftables/mansfield.nft           the container firewall
#     deploy/debian/postinst                  creates the mansfield user, the
#                                             config and secrets.env, and a
#                                             data key; never starts the
#                                             service on a first install
#     docs/RUNBOOK.md, docs/RECOVERY.md      what the manual steps are
#   RustDesk server (upstream, official .debs, GitHub releases):
#     https://github.com/rustdesk/rustdesk-server/releases
#     https://rustdesk.com/docs/en/self-host/rustdesk-server-oss/install/
#
# What it installs: hbbr only. Mansfield is the rendezvous server, so hbbs is
# NOT installed. hbbr runs with `-k _` (clients must present the server key).
#
# What it deliberately does not do: start anything. The two things a recipe
# cannot supply are the secrets (the Cloudflare token and the existing
# server's MANSFIELD_DATA_KEY) and the server's identity (the rendezvous key
# pair, restored from a snapshot or imported). A server started without them
# would make its own key pair, and every client would have to be re-pointed.
# Mansfield, its snapshot timer and hbbr are therefore left disabled.

# shellcheck disable=SC2034  # read by misc/install.func
{
  APP_PORTS="443/tcp (admin web UI and API, HTTPS), 21115/tcp + 21116/tcp+udp (rendezvous), 21117/tcp (relay); SSH only from the networks you gave"
  APP_CONFIG="/etc/mansfield/config.toml, secrets in /etc/mansfield/secrets.env; relay key and data in /var/lib/rustdesk-server; firewall /etc/nftables.conf; snapshots /var/backups/mansfield/snap"
}

MANSFIELD_CACHE="/var/cache/mansfield"
MANSFIELD_ETC="/etc/mansfield"
RUSTDESK_DATA="/var/lib/rustdesk-server"
RUSTDESK_API="https://api.github.com/repos/rustdesk/rustdesk-server/releases/latest"
POLICY_RC="/usr/sbin/policy-rc.d"

app_install() {
  : "${MANSFIELD_DEB_URL:?}" "${MANSFIELD_DEB_SHA256:?}" "${MANSFIELD_PUBLIC_HOST:?}"
  : "${MANSFIELD_CF_ZONE:?}" "${MANSFIELD_ACME_EMAIL:?}" "${MANSFIELD_LAN_CIDR:?}"
  step "Installing base packages"
  apt_quiet install --no-install-recommends curl ca-certificates jq nftables
  install -d -m 0755 "$MANSFIELD_CACHE"

  step "Downloading and checking the Mansfield package"
  mansfield_fetch_deb "$MANSFIELD_DEB_URL" "$MANSFIELD_DEB_SHA256"

  step "Installing the stock RustDesk relay (hbbr only)"
  relay_install

  step "Installing Mansfield (nothing is started)"
  install_no_start "${MANSFIELD_CACHE}/mansfield.deb"
  write_config
  systemctl disable mansfield mansfield-snapshot.timer >/dev/null 2>&1 || true
  systemctl disable rustdesk-hbbr >/dev/null 2>&1 || true

  step "Setting up the firewall"
  write_firewall

  msg "Mansfield $(app_version) is installed and stopped. Finish the manual steps in the container's Notes."
}

app_update() {
  local have
  have=$(app_version)
  if [[ -z "${MANSFIELD_DEB_URL:-}" && -z "${MANSFIELD_DEB_SHA256:-}" ]]; then
    msg "Mansfield ${have}: no new package given, so only the OS was updated."
    msg "To upgrade Mansfield: MANSFIELD_DEB_URL=<url> MANSFIELD_DEB_SHA256=<sha256> recipe update"
    return 0
  fi
  [[ -n "${MANSFIELD_DEB_URL:-}" && -n "${MANSFIELD_DEB_SHA256:-}" ]] \
    || fail "Give both MANSFIELD_DEB_URL and MANSFIELD_DEB_SHA256 to upgrade Mansfield."
  install -d -m 0755 "$MANSFIELD_CACHE"
  step "Downloading and checking the new Mansfield package"
  mansfield_fetch_deb "$MANSFIELD_DEB_URL" "$MANSFIELD_DEB_SHA256"

  local new
  new=$(dpkg-deb -f "${MANSFIELD_CACHE}/mansfield.deb" Version)
  if [[ "$new" == "$have" ]]; then
    msg "Mansfield ${have} is already installed."
    return 0
  fi
  if dpkg --compare-versions "$new" lt "$have"; then
    fail "That package is ${new}, older than the installed ${have}. Not downgrading (the database may already be migrated)."
  fi

  step "Upgrading Mansfield ${have} -> ${new}"
  # The package's postinst restarts the service only if it is already
  # running, and the server takes its own snapshot before any migration.
  apt_quiet install "${MANSFIELD_CACHE}/mansfield.deb"
  if systemctl is-active --quiet mansfield; then
    wait_ready
  fi
}

app_version() {
  dpkg-query -W -f='${Version}' mansfield 2>/dev/null || printf 'unknown'
}

app_web() {
  printf 'https 443 /\n'
}

# ---- the Mansfield package ---------------------------------------------------

# <url> <sha256>: download to $MANSFIELD_CACHE/mansfield.deb, refuse unless the
# hash matches and the package is what we expect.
mansfield_fetch_deb() {
  local url=$1 want=$2 tmp got
  tmp="${MANSFIELD_CACHE}/download.tmp"
  rm -f -- "$tmp"
  curl -fsSL --proto '=http,https' --retry 2 --max-time 600 -o "$tmp" "$url" \
    || fail "Could not download ${url}. Is serve-release.sh still running (it stops after 15 minutes)?"
  got=$(sha256sum "$tmp" | cut -d' ' -f1)
  if [[ "$got" != "$want" ]]; then
    rm -f -- "$tmp"
    fail "The download's sha256 is ${got}, not ${want}. Not installing."
  fi
  [[ "$(dpkg-deb -f "$tmp" Package 2>/dev/null)" == mansfield ]] \
    || { rm -f -- "$tmp"; fail "That file is not the mansfield package."; }
  [[ "$(dpkg-deb -f "$tmp" Architecture)" == "$(dpkg --print-architecture)" ]] \
    || { rm -f -- "$tmp"; fail "The package is for a different architecture."; }
  mv -f -- "$tmp" "${MANSFIELD_CACHE}/mansfield.deb"
  msg "Verified mansfield $(dpkg-deb -f "${MANSFIELD_CACHE}/mansfield.deb" Version) (sha256 ${got})."
}

# Install a .deb without letting its postinst start or restart anything: the
# packages start their services immediately, before the files they need exist.
install_no_start() {
  local rc=0
  printf '#!/bin/sh\nexit 101\n' >"$POLICY_RC"
  chmod 0755 "$POLICY_RC"
  apt_quiet install "$@" || rc=$?
  rm -f -- "$POLICY_RC"
  (( rc == 0 )) || fail "apt could not install $*."
  systemctl daemon-reload
}

# Rendered once, after the package's postinst has made the mansfield user and
# put its example config in place. Same keys as the production server.
write_config() {
  install -o root -g mansfield -m 0640 /dev/null "${MANSFIELD_ETC}/config.toml"
  cat >"${MANSFIELD_ETC}/config.toml" <<CONF
# Written by the proxmox-recipes Mansfield recipe. Validate with:
#   mansfield check-config --config /etc/mansfield/config.toml
# Secrets never go in this file: see /etc/mansfield/secrets.env.

[server]
public_host = "${MANSFIELD_PUBLIC_HOST}"
https_bind  = "0.0.0.0:443"
data_dir    = "/var/lib/mansfield"
log_format  = "json"

[tls]
mode = "acme"
acme_directory    = "production"
acme_contact      = "mailto:${MANSFIELD_ACME_EMAIL}"
renew_before_days = 30

[tls.cloudflare]
zone = "${MANSFIELD_CF_ZONE}"

[database]
path = "/var/lib/mansfield/mansfield.db"

[rendezvous]
enabled = true
port = 21116
require_login = true
CONF
  chown root:mansfield "${MANSFIELD_ETC}/config.toml"
  chmod 0640 "${MANSFIELD_ETC}/config.toml"
}

wait_ready() {
  local i
  for i in $(seq 1 30); do
    if curl -ksf --max-time 3 https://127.0.0.1/readyz >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  fail "Mansfield did not report ready after the upgrade; see: journalctl -u mansfield -n 50"
}

# ---- the stock relay ---------------------------------------------------------

relay_install() {
  local rel tag url name digest got
  if ! id rustdesk >/dev/null 2>&1; then
    adduser --system --group --no-create-home --home "$RUSTDESK_DATA" \
      --shell /usr/sbin/nologin rustdesk
  fi
  install -d -o rustdesk -g rustdesk -m 0750 "$RUSTDESK_DATA"

  # The hardening goes in before the package exists, so its first start (if any)
  # is already the hardened one. The stock unit runs as root; this runs as
  # `rustdesk`, logs to the journal and requires the key (stock hbbr with no
  # key is an open relay).
  install -d -m 0755 /etc/systemd/system/rustdesk-hbbr.service.d
  cat >/etc/systemd/system/rustdesk-hbbr.service.d/override.conf <<'UNIT'
[Service]
User=rustdesk
Group=rustdesk
ExecStart=
ExecStart=/usr/bin/hbbr -k _
WorkingDirectory=/var/lib/rustdesk-server/
StandardOutput=journal
StandardError=journal
UMask=0077
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictSUIDSGID=yes
RestrictRealtime=yes
RestrictNamespaces=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
CapabilityBoundingSet=
AmbientCapabilities=
ReadWritePaths=/var/lib/rustdesk-server
UNIT
  systemctl daemon-reload

  rel=$(curl -fsSL --retry 2 --max-time 60 -H 'Accept: application/vnd.github+json' "$RUSTDESK_API") \
    || fail "Could not read the rustdesk-server release list from GitHub."
  tag=$(jq -r '.tag_name' <<<"$rel")
  url=$(jq -r '[.assets[] | select(.name | test("^rustdesk-server-hbbr_.*_amd64\\.deb$"))][0].browser_download_url // empty' <<<"$rel")
  if [[ -z "$url" ]]; then
    printf 'recipe: release %s has no amd64 hbbr .deb. Its assets:\n' "$tag" >&2
    jq -r '.assets[].name' <<<"$rel" >&2
    fail "rustdesk-server's asset names may have changed; not guessing."
  fi
  name=${url##*/}
  digest=$(jq -r --arg n "$name" '[.assets[] | select(.name == $n)][0].digest // empty' <<<"$rel")
  curl -fsSL --retry 2 --max-time 300 -o "${MANSFIELD_CACHE}/${name}" "$url" \
    || fail "Could not download ${url}."
  got=$(sha256sum "${MANSFIELD_CACHE}/${name}" | cut -d' ' -f1)
  # GitHub publishes a sha256 for each asset ("sha256:<hex>") on newer releases.
  # When it is there it must match; either way the hash is recorded.
  if [[ "$digest" == sha256:* && "${digest#sha256:}" != "$got" ]]; then
    rm -f -- "${MANSFIELD_CACHE}/${name}"
    fail "${name} does not match GitHub's published sha256. Not installing."
  fi
  printf 'tag=%s\n%s  %s\n' "$tag" "$got" "$name" >"${MANSFIELD_CACHE}/rustdesk-server.lock"
  msg "Pinned rustdesk-server ${tag}: ${name} (sha256 ${got})."

  install_no_start "${MANSFIELD_CACHE}/${name}"
  chown -R rustdesk:rustdesk "$RUSTDESK_DATA"
  # Never started here: with no key file, hbbr would make a key of its own.
  systemctl disable rustdesk-hbbr >/dev/null 2>&1 || true
}

# ---- firewall ----------------------------------------------------------------

# Same ruleset as the production server: SSH only from the LAN networks; the
# client ports and 443 open to all; everything else dropped.
write_firewall() {
  local c lan="" tmp
  local -a parts
  IFS=',' read -r -a parts <<<"$MANSFIELD_LAN_CIDR"
  for c in "${parts[@]}"; do
    c=${c//[[:space:]]/}
    [[ -n "$c" ]] || continue
    lan+="${lan:+, }${c}"
  done
  tmp=$(mktemp)
  cat >"$tmp" <<NFT
#!/usr/sbin/nft -f
# Firewall for the Mansfield container (proxmox-recipes Mansfield recipe).
flush ruleset
define LAN = { ${lan} }

table inet filter {
  chain input {
    type filter hook input priority 0; policy drop;
    ct state established,related accept
    ct state invalid drop
    iif "lo" accept
    meta l4proto { icmp, ipv6-icmp } accept
    ip saddr \$LAN tcp dport 22 accept
    tcp dport { 21115, 21116, 21117, 443 } accept
    udp dport 21116 accept
  }
  chain forward { type filter hook forward priority 0; policy drop; }
  chain output  { type filter hook output priority 0; policy accept; }
}
NFT
  nft -c -f "$tmp" || { rm -f -- "$tmp"; fail "The firewall rules did not pass nft's check; nothing was applied."; }
  install -m 0755 "$tmp" /etc/nftables.conf
  rm -f -- "$tmp"
  systemctl enable nftables >/dev/null 2>&1
  systemctl restart nftables
}
