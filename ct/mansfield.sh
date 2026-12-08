#!/usr/bin/env bash
#
# ct/mansfield.sh - Mansfield Server, a self-hosted remote desktop server
# (RustDesk-compatible rendezvous, admin API and web UI) in one binary.
#
# Run on the Proxmox VE host as root:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/farmnerds-net/proxmox-recipes-experimental/main/ct/mansfield.sh)"
#
# From local checkouts (loads the engine and the app files from disk):
#   RECIPES_SRC=/root/proxmox-recipes RECIPES_APP_SRC=/root/proxmox-recipes-experimental bash ct/mansfield.sh
#
# Options (preset them to skip the questions):
#   MANSFIELD_DEB_URL=<url>       where to download the mansfield .deb. Mansfield's
#                                 releases are private, so there is no public
#                                 URL: on the build box run
#                                 deploy/scripts/serve-release.sh vX.Y.Z, which
#                                 serves the one file on the LAN for 15 minutes
#                                 and prints this and the next value
#   MANSFIELD_DEB_SHA256=<hex>    the .deb's sha256. The install refuses to
#                                 continue unless the download matches it
#   MANSFIELD_PUBLIC_HOST=<name>  the name clients connect to, e.g. rd.example.com
#   MANSFIELD_CF_ZONE=<zone>      the Cloudflare zone that holds that name (the
#                                 certificate is issued with a DNS challenge)
#   MANSFIELD_ACME_EMAIL=<email>  contact address for Let's Encrypt
#   MANSFIELD_LAN_CIDR=<cidrs>    comma-separated IPv4 networks allowed to SSH in
#                                 (the client ports are open to everyone)
#
# Two things a recipe cannot supply, so the install stops short of starting
# anything and says what to do (also in the container's Notes):
# the secrets, and the server's identity (its key pair).

set -Eeuo pipefail

# shellcheck disable=SC2034  # read by misc/build.func
{
  APP_NAME="Mansfield"
  APP_SLUG="mansfield"
  RECIPES_APP_REPO="farmnerds-net/proxmox-recipes-experimental"
  APP_DEBIAN_RELEASE=13    # the release .deb is built on debian:trixie
  APP_DEFAULT_HOSTNAME="mansfield"
  APP_DEFAULT_CORES=2
  APP_DEFAULT_RAM_MB=1024
  APP_DEFAULT_DISK_GB=16
  APP_INSTALL_SCRIPT="install/mansfield.sh"
  APP_ENV_VARS=(MANSFIELD_DEB_URL MANSFIELD_DEB_SHA256 MANSFIELD_PUBLIC_HOST MANSFIELD_CF_ZONE MANSFIELD_ACME_EMAIL MANSFIELD_LAN_CIDR)
}

valid_mansfield_deb_url() {
  [[ "$1" =~ ^https?://[A-Za-z0-9._~:/?#@!+,=%-]+\.deb$ ]]
}

valid_mansfield_sha256() { [[ "$1" =~ ^[0-9a-f]{64}$ ]]; }

valid_mansfield_fqdn() {
  [[ "$1" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ ]] && (( ${#1} <= 253 ))
}

valid_mansfield_email() {
  [[ "$1" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]
}

valid_mansfield_cidrs() {
  local c found=0
  local -a parts
  IFS=',' read -r -a parts <<<"$1"
  for c in "${parts[@]}"; do
    c=${c//[[:space:]]/}
    [[ -n "$c" ]] || continue
    valid_cidr4 "$c" || return 1
    found=1
  done
  (( found == 1 ))
}

app_ask_options() {
  ui_input MANSFIELD_DEB_URL "Mansfield .deb download URL

Where the container should download the mansfield .deb. Mansfield's releases are private, so serve one on your LAN: on the build box run deploy/scripts/serve-release.sh vX.Y.Z. It prints this URL and the sha256 for the next question, and serves only that file for 15 minutes." \
    "http://10.0.0.1:8099/mansfield_0.0.0-1_amd64.deb" valid_mansfield_deb_url \
    "Enter an http:// or https:// URL that ends in .deb."
  ui_input MANSFIELD_DEB_SHA256 "sha256 of that .deb

64 lowercase hex characters, as printed by serve-release.sh. The install stops without installing if the download does not match." \
    "" valid_mansfield_sha256 \
    "Enter the 64-character lowercase hex sha256 of the .deb."
  ui_input MANSFIELD_PUBLIC_HOST "Public name clients connect to

The DNS name your clients use, e.g. rd.example.com. It must point at this container (or at whatever forwards to it). If you restore an existing server's data, use the same name as before." \
    "rd.example.com" valid_mansfield_fqdn \
    "Enter a lower-case DNS name such as rd.example.com."
  ui_input MANSFIELD_CF_ZONE "Cloudflare zone

The Cloudflare zone that holds ${MANSFIELD_PUBLIC_HOST}. Mansfield gets its Let's Encrypt certificate with a DNS challenge in this zone. The API token goes in the container afterwards, not here." \
    "${MANSFIELD_PUBLIC_HOST#*.}" valid_mansfield_fqdn \
    "Enter the zone name, e.g. example.com."
  ui_input MANSFIELD_ACME_EMAIL "Let's Encrypt contact email

Let's Encrypt writes here about expiring certificates." \
    "" valid_mansfield_email \
    "Enter an email address."
  ui_input MANSFIELD_LAN_CIDR "Networks allowed to SSH in

Comma-separated IPv4 networks, e.g. 192.168.1.0/24,10.0.2.0/24. The container's firewall allows SSH only from these. The Mansfield client ports (21115-21117) and 443 stay open to everyone, because clients can be anywhere." \
    "192.168.0.0/16" valid_mansfield_cidrs \
    "Enter one or more IPv4 CIDRs separated by commas, e.g. 192.168.1.0/24."
}

app_validate_options() {
  valid_mansfield_deb_url "$MANSFIELD_DEB_URL" || die "MANSFIELD_DEB_URL must be an http(s) URL ending in .deb."
  valid_mansfield_sha256 "$MANSFIELD_DEB_SHA256" || die "MANSFIELD_DEB_SHA256 must be 64 lowercase hex characters."
  valid_mansfield_fqdn "$MANSFIELD_PUBLIC_HOST" || die "MANSFIELD_PUBLIC_HOST must be a lower-case DNS name such as rd.example.com."
  valid_mansfield_fqdn "$MANSFIELD_CF_ZONE" || die "MANSFIELD_CF_ZONE must be a lower-case zone name such as example.com."
  valid_mansfield_email "$MANSFIELD_ACME_EMAIL" || die "MANSFIELD_ACME_EMAIL must be an email address."
  valid_mansfield_cidrs "$MANSFIELD_LAN_CIDR" || die "MANSFIELD_LAN_CIDR must be one or more IPv4 CIDRs separated by commas."
}

app_settings_text() {
  printf '%s\n' \
    "Package:   ${MANSFIELD_DEB_URL}" \
    "sha256:    ${MANSFIELD_DEB_SHA256}" \
    "Name:      ${MANSFIELD_PUBLIC_HOST} (zone ${MANSFIELD_CF_ZONE})" \
    "SSH from:  ${MANSFIELD_LAN_CIDR}"
}

app_summary_text() {
  say "  NOT STARTED. Mansfield and its relay are installed but stopped, on purpose."
  say "  Two things must be done by hand before they start:"
  say "  1. Secrets: pct enter ${CT_ID}, then put these in /etc/mansfield/secrets.env"
  say "     CLOUDFLARE_API_TOKEN=...   (Cloudflare, DNS edit on ${MANSFIELD_CF_ZONE})"
  say "     MANSFIELD_DATA_KEY=...     (the existing server's key from your password"
  say "     manager; a restore needs the OLD one. Replace the generated line.)"
  say "  2. Identity (the key pair clients trust). Either:"
  say "     - disaster recovery: copy the newest snapshot folder into"
  say "       /var/backups/mansfield/snap/ and run: mansfieldctl backup restore <name> --yes"
  say "     - a genuinely new server: mansfield rendezvous import-key"
  say "     A NEW key pair means EVERY CLIENT MUST BE RE-POINTED to the new key."
  say "  3. Relay key (it must be the same key pair):"
  say "     cp -p /var/lib/mansfield/rendezvous/id_ed25519* /var/lib/rustdesk-server/"
  say "     chown rustdesk:rustdesk /var/lib/rustdesk-server/id_ed25519*"
  say "  4. systemctl enable --now mansfield mansfield-snapshot.timer rustdesk-hbbr   (also in the container's Notes)"
}

app_notes_rows() {
  notes_row "Status" "**Installed but stopped.** Mansfield and the relay (\`rustdesk-hbbr\`) are disabled until you finish the two steps below"
  notes_row "1. Secrets" "\`pct enter ${CT_ID}\`, put \`CLOUDFLARE_API_TOKEN\` and the existing server's \`MANSFIELD_DATA_KEY\` in \`/etc/mansfield/secrets.env\` (replace the generated key)"
  notes_row "2. Identity" "Restore from a snapshot (\`mansfieldctl backup restore <name> --yes\`) or import the old key (\`mansfield rendezvous import-key\`). **A new key pair means every client must be re-pointed**"
  notes_row "3. Relay key" "\`cp -p /var/lib/mansfield/rendezvous/id_ed25519* /var/lib/rustdesk-server/\` then \`chown rustdesk:rustdesk /var/lib/rustdesk-server/id_ed25519*\`. The relay requires the same key"
  notes_row "4. Start" "\`systemctl enable --now mansfield mansfield-snapshot.timer rustdesk-hbbr\`; check \`curl -ks https://localhost/readyz\`"
  notes_row "DNS" "Point \`${MANSFIELD_PUBLIC_HOST}\` at this container's address"
  notes_row "Ports" "443, 21115-21117 open to all; SSH from \`${MANSFIELD_LAN_CIDR}\` only"
  notes_row "Docs" "<https://github.com/farmnerds-net/mansfield> (RUNBOOK, RECOVERY)"
}

if [[ -n "${RECIPES_SRC:-}" ]]; then
  # shellcheck source=/dev/null
  source "${RECIPES_SRC%/}/misc/build.func"
else
  engine=$(curl -fsSL --retry 2 --max-time 30 \
    "https://raw.githubusercontent.com/farmnerds-net/proxmox-recipes/${RECIPES_REF:-main}/misc/build.func") || {
    printf 'proxmox-recipes: could not download misc/build.func\n' >&2
    exit 1
  }
  # shellcheck source=/dev/null
  source /dev/stdin <<<"$engine"
fi

recipe_main
