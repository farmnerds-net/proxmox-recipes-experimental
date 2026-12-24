# Crawl4AI

> **Warning: experimental.** Crawl4AI's developers support its server only as a
> Docker image. This recipe runs the same server without Docker, by doing by
> hand what its Dockerfile does. Don't report problems with this install to
> them. For help, open an issue in this repo.

[Crawl4AI](https://github.com/unclecode/crawl4ai) opens web pages in a real
browser, so it can read pages that need JavaScript, and returns clean Markdown
for AI models, or a screenshot or PDF.

## Install

Run this on the Proxmox VE host as root:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/farmnerds-net/proxmox-recipes-experimental/main/ct/crawl4ai.sh)"
```

It asks no questions of its own. The recipe:

- installs the newest release in a Python virtualenv, with Playwright's
  Chromium
- runs upstream's own API server as its own user, with Valkey for its job
  queue
- creates an API token

## Defaults

| Setting | Value                             |
| ------- | --------------------------------- |
| OS      | Debian 13, unprivileged container |
| CPU     | 4 cores                           |
| Memory  | 6144 MB                           |
| Disk    | 16 GB                             |
| Network | DHCP on `vmbr0`                   |

## After install

The container's **Notes** in the Proxmox UI link to the playground,
`http://<container-ip>:11235/playground/`. It and the API need the token.
Inside the container (`pct enter <id>`):

```bash
grep API_TOKEN /etc/crawl4ai/crawl4ai.env
```

```bash
curl http://<container-ip>:11235/md \
  -H "Authorization: Bearer <token>" -H "Content-Type: application/json" \
  -d '{"url": "https://quotes.toscrape.com/js/", "f": "raw"}'
```

There is no HTTPS: keep it on a trusted network. Crawl4AI refuses to open
private addresses, such as your router or Proxmox; `CRAWL4AI_ALLOW_INTERNAL_URLS`
turns that protection off.

## Ports and config

| Port | What |
| ---- | ---- |
| 11235/tcp | API and playground |
| 6379/tcp | Valkey, inside the container only |

Settings are in `/etc/crawl4ai/crawl4ai.env`. After a change:
`systemctl restart crawl4ai`.

## Updating

`recipe update` builds the new release next to the old one, switches, and goes
back if it does not start. **It refuses a release whose Docker files changed**,
because this recipe follows those files and has to be checked first. The
installed version keeps running, and the message links to where to report it.

## Upstream docs

- [Self-hosting guide (Docker)](https://docs.crawl4ai.com/core/self-hosting/)
- [Dockerfile this follows](https://github.com/unclecode/crawl4ai/blob/v0.9.6/Dockerfile)
