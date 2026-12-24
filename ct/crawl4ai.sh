#!/usr/bin/env bash
#
# ct/crawl4ai.sh - Crawl4AI, a web crawler API that runs a real browser.
#
# Run on the Proxmox VE host as root:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/farmnerds-net/proxmox-recipes-experimental/main/ct/crawl4ai.sh)"
#
# From a local checkout (loads the scripts from disk instead of GitHub):
#   RECIPES_SRC=/path/to/proxmox-recipes \
#   RECIPES_APP_SRC=/path/to/proxmox-recipes-experimental bash ct/crawl4ai.sh
#
# From another branch or tag on GitHub (default main):
#   RECIPES_APP_REF=<branch> bash ct/crawl4ai.sh
#
# EXPERIMENTAL: Crawl4AI supports its server only as a Docker image. This
# recipe runs that same server without Docker, by doing by hand what its
# Dockerfile does. The browser is Playwright's Chromium.

set -Eeuo pipefail

# shellcheck disable=SC2034  # read by misc/build.func
{
  RECIPES_APP_REPO="farmnerds-net/proxmox-recipes-experimental"
  APP_NAME="Crawl4AI"
  APP_SLUG="crawl4ai"
  APP_DEBIAN_RELEASE=13
  APP_DEFAULT_HOSTNAME="crawl4ai"
  APP_DEFAULT_CORES=4
  APP_DEFAULT_RAM_MB=6144   # each open page is a browser tab
  APP_DEFAULT_DISK_GB=16
  APP_INSTALL_SCRIPT="install/crawl4ai.sh"
}

app_summary_text() {
  say "  API docs:  /docs on the same address and port"
  say "  Token:     sent as 'Authorization: Bearer <token>'. Inside the container:"
  say "             grep API_TOKEN /etc/crawl4ai/crawl4ai.env"
  say "  Support:   experimental: Crawl4AI does not support this install"
}

app_notes_rows() {
  notes_row "Token" "paste it into the playground, or send \`Authorization: Bearer <token>\`. Show it: \`pct exec ${CT_ID} -- grep API_TOKEN /etc/crawl4ai/crawl4ai.env\`"
  notes_row "Settings" "\`/etc/crawl4ai/crawl4ai.env\`, then \`systemctl restart crawl4ai\`"
  notes_row "Support" "experimental: Crawl4AI does not support this install, so don't report problems with it there"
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
