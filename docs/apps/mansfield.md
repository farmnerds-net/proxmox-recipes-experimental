# Mansfield

> **Warning: experimental.** Mansfield is a private project and has no
> official native install guide or public release page. This recipe installs
> it from a `.deb` you serve yourself, and installs the stock RustDesk relay
> by doing what Mansfield's own deploy scripts do. Don't report problems with
> this install to RustDesk. For help, open an issue in this repo.

[Mansfield](https://github.com/farmnerds-net/mansfield) is a self-hosted
remote desktop server for a small number of machines. One Rust binary does
the RustDesk-compatible rendezvous server, the admin API and the web admin
UI. The relay is still the stock RustDesk one (`hbbr`).

## What it installs

- A Debian 13 LXC container (2 cores, 1 GB RAM, 16 GB disk by default).
- The **Mansfield `.deb`** you give it, checked against a sha256 you give it.
- **`hbbr` only** from the official rustdesk-server `.deb` (latest release,
  its sha256 recorded in `/var/cache/mansfield/rustdesk-server.lock`), run as
  the unprivileged `rustdesk` user with a hardened systemd unit and `-k _`
  (clients must present the server key). **`hbbs` is not installed**: Mansfield
  is the rendezvous server.
- An **nftables firewall**: SSH only from the networks you list; 443 and
  21115-21117 (plus UDP 21116) open to everyone; everything else dropped.
- A **config** at `/etc/mansfield/config.toml` with your public name, Cloudflare
  zone and Let's Encrypt contact, rendezvous on 21116 and `require_login` on.

## Install

Mansfield's releases are private, so there is no public download URL. On the
build box (a machine logged in to GitHub with access to the repo), serve the
release for a few minutes:

```bash
deploy/scripts/serve-release.sh v0.8.0
```

It downloads and verifies the release, serves only that one file on your LAN
for 15 minutes, and prints the two values to paste in. Then, on the Proxmox VE
host as root:

```bash
MANSFIELD_DEB_URL=http://<build-box>:8099/mansfield_0.8.0-1_amd64.deb \
MANSFIELD_DEB_SHA256=<sha256 printed by serve-release.sh> \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/farmnerds-net/proxmox-recipes-experimental/main/ct/mansfield.sh)"
```

Everything else is asked in the menus, or can be preset:

| Variable | Meaning |
| --- | --- |
| `MANSFIELD_DEB_URL` | where to download the `.deb` (http or https, ends in `.deb`) |
| `MANSFIELD_DEB_SHA256` | its sha256; the install refuses to continue unless it matches |
| `MANSFIELD_PUBLIC_HOST` | the name clients connect to, e.g. `rd.example.com` |
| `MANSFIELD_CF_ZONE` | the Cloudflare zone that holds that name (DNS challenge for the certificate) |
| `MANSFIELD_ACME_EMAIL` | contact address for Let's Encrypt |
| `MANSFIELD_LAN_CIDR` | comma-separated IPv4 networks allowed to SSH in |

## The install stops before starting anything

When it finishes, Mansfield, its snapshot timer and the relay are **installed
but disabled and stopped**. Two things can't come from a recipe:

1. **Secrets.** Put `CLOUDFLARE_API_TOKEN` and the **existing** server's
   `MANSFIELD_DATA_KEY` in `/etc/mansfield/secrets.env` (replace the key the
   package generated; for a restore you need the old one, kept in your
   password manager). Without the old key nobody's 2FA secret can be read.
2. **Identity.** The rendezvous key pair is what clients trust.
   - *Disaster recovery:* copy the newest snapshot folder into
     `/var/backups/mansfield/snap/` and run
     `mansfieldctl backup restore <name> --yes` (with the service stopped).
   - *A genuinely new server:* `mansfield rendezvous import-key` (or let it
     create one). **A new key pair means every client must be re-pointed.**

Then the relay must use the same key pair:

```bash
cp -p /var/lib/mansfield/rendezvous/id_ed25519* /var/lib/rustdesk-server/
chown rustdesk:rustdesk /var/lib/rustdesk-server/id_ed25519*
systemctl enable --now mansfield mansfield-snapshot.timer rustdesk-hbbr
curl -ks https://localhost/readyz
```

Finally point your DNS record for the public name at the container. Clients
follow the name, so a rebuilt server at a new address only needs that record
changed.

## Updating

`recipe update` upgrades the operating system. It only touches Mansfield if you
give it a new package:

```bash
MANSFIELD_DEB_URL=<url> MANSFIELD_DEB_SHA256=<sha256> recipe update
```

It verifies the hash, refuses to downgrade, and the package takes its own
snapshot before any database migration. The relay stays on the version it was
installed with.

## Ports

| Port | Use |
| --- | --- |
| 443/tcp | admin web UI and API (HTTPS) |
| 21115/tcp, 21116/tcp+udp | rendezvous (Mansfield) |
| 21117/tcp | relay (`hbbr`) |
| 22/tcp | SSH, only from `MANSFIELD_LAN_CIDR` |

More: Mansfield's `docs/RUNBOOK.md` and `docs/RECOVERY.md`.
