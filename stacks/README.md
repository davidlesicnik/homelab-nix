# Container stacks

Each `stacks/<name>/default.nix` is a NixOS module for one or more containers.

## Add a stack

1. Add a `Dockerfile` containing one `FROM registry/image:version` line. For
   additional containers in the same stack, use names such as `postgres.Dockerfile`.
2. Define `virtualisation.oci-containers.containers` in its `default.nix`, using
   `imageManifest = ./Dockerfile;` instead of a literal `image`.
   Set `healthcheck.command` to a verified probe available inside the image.
3. Prefix container and volume names with the stack name.
4. Join frontends to `networks = [ "proxy" ];`; keep databases on private networks.
5. Import the stack in `hosts/<host>/default.nix`.
6. Add [encrypted secrets](../secrets.md), then commit and push to `main`.

`modules/nixos/containers.nix` supplies rootless defaults and the shared `proxy`
network. Images and volumes live on `/srv`; removing a stack preserves its volumes.
The proxy network sends external DNS queries to host-networked AdGuard through
pasta's host alias (`169.254.1.2`), avoiding stale host resolver settings.

## Health checks

Every container must define `healthcheck.command` as an argument list. Commands
run directly; use `[ "/bin/sh" "-ec" "..." ]` only in images with a shell.
Defaults are a 30-second interval, 10-second timeout, three failures and a
60-second startup grace period. PostgreSQL retains its 5-second interval and
12 retries. Checks report health without restarting services automatically.

Application checks use local ping/health endpoints. Litara uses
`/api/v1/setup/status`, which queries its database; LubeLogger's `/health` also
checks database connectivity. HA dashboards check HTML and compare served
`config.json` with the mounted file: unknown paths return frontend HTML, so
`/health` is not a valid endpoint. These do not test the Home Assistant connection.
AdGuard checks both its admin listener and a real DNS lookup through its LAN
address. Kiosk, DDNS Updater and Beszel use their native probe commands.

Caddy and LubeLogger mount a Nix-managed static BusyBox binary read-only for
`wget`, without changing their images. Caddy's `/health` listener is bound to
container loopback on port 8081 and is not published. It verifies HTTP serving;
it does not test public TLS or individual upstream applications.

Run as `containers` on the Podman host:

```sh
podman ps --format '{{.Names}}: {{.Status}}'
podman healthcheck run sonarr
podman inspect --format '{{json .State.Health}}' sonarr
```

## Container image updates

Dependabot checks every `Dockerfile` under `stacks/` on Mondays at 08:00
Europe/Ljubljana and opens update PRs. New stacks are discovered automatically.
Nix reads the image directly from the single `FROM` line; these files are image
declarations and do not introduce another build. Keep them to that one line.
External containers must use `imageManifest`; host evaluation rejects omissions.

Review and merge PRs to deploy through GitOps. PostgreSQL stays on major version
16 for Litara and 18 for LubeLogger; major upgrades require a database migration. Use specific version
tags for external images so PRs show version changes instead of digest changes.
Caddy is built locally and retains its dedicated updater below. CI evaluates the
host on every PR. It builds and validates Caddy only when its files, dedicated input,
updater, or CI workflows change, or when manually dispatched. Application startup
and database compatibility still need runtime checks.

## Codex Remote

The rootless `codex` container starts on boot as `homelab-codex` and connects
outbound to ChatGPT. Its home directory (including login and pairing state)
lives in `codex-home`. Repositories and uncommitted changes under `/workspace`
live in `codex-repos`. The host's 01:00 Europe/Ljubljana Restic job briefly
stops Codex to copy these volumes and restarts it afterward. Schedule long
unattended tasks around this interruption.

After GitOps applies the change, connect once and sign in with the ChatGPT
account and workspace you'll use on the phone.

```sh
ssh containers@192.168.10.20
podman exec -it codex codex login --device-auth
podman restart codex
podman wait --condition=healthy codex
podman exec -it codex codex remote-control pair
```

Open Remote in the ChatGPT app, add a computer with the displayed code, and
select `homelab-codex`. Rerun the pairing command if the code expires.

To work on private GitHub repositories, authenticate Git once inside the container.

```sh
podman exec -it codex gh auth login --hostname github.com --git-protocol https --web
podman exec codex gh auth setup-git
```

For example, clone the homelab repository into the persistent workspace.

```sh
podman exec codex git clone https://github.com/davidlesicnik/homelab-nix.git /workspace/homelab-nix
```

Choose `/workspace/homelab-nix` as the project when starting a task. Clone
additional repositories under `/workspace` from the host or through a Remote
task. To check the local server, run `podman healthcheck run codex`. To see
startup or connection errors, run `podman logs --tail 50 codex`.

## Caddy

| File | Purpose |
| --- | --- |
| `caddy/config/Caddyfile` | Main configuration |
| `caddy/config/sites/*.caddy` | Automatically imported sites |
| `caddy/secrets.yaml` | Encrypted Cloudflare credential |

GitOps validates configuration and restarts Caddy for config or credential changes.
Volumes `caddy-data` and `caddy-config` persist certificates, logs and state.
Ports: TCP 80/443, UDP 443; rootless port threshold: 53 with AdGuard enabled.
Existing container-name upstreams become reachable as their stacks migrate to `proxy`.

Manage as root; run Podman commands as `containers`:

```sh
systemctl status podman-caddy.service
journalctl -u podman-caddy.service -n 30 --no-pager
```

### Caddy updates

The `Caddy updates` GitHub Actions workflow runs Mondays at 06:17 UTC and can
also be started manually. It refreshes the dedicated `caddy-nixpkgs` input on the current
NixOS branch, selects the latest stable Cloudflare plugin tag, and recalculates
and verifies the dependency hash. It builds the image and validates the Caddy
configuration before opening or refreshing one PR on `codex/update-caddy`.

The binary, image dependencies and configuration validator all use this separate
pin. Host package updates do not change Caddy. Review and merge that PR to deploy
through GitOps. The managed branch gets explicitly dispatched build
checks using GitHub's built-in token; no personal token or SOPS keys are needed.
Failures leave `main` unchanged and appear as failed workflow runs. The updater
restores its input files if dependency discovery or hash verification fails.

To refresh inputs locally on Linux, run `python3 scripts/update-caddy.py` with
Nix and authenticated `gh` available, then build `.#caddy-image` and
`.#checks.x86_64-linux.caddy-config` before committing the proposed update.

## HA Phone

Caddy serves `https://phone.lesicnik.eu` through `ha-phone:80` on `proxy`.
Authelia protects the dashboard, assets and runtime configuration. PWA metadata,
icons and `sw.js` remain public so installed apps retain their original behavior.
The hostname and Home Assistant connection are preserved. Browser-local state
stays on existing devices; no server-side data volume is required.

The live NAS `config.json` is preserved in `ha-phone/secrets.yaml` and mounted
read-only. Changes restart the service. Forgejo CI in the sister `ha-phone`
repository publishes each successful `main` build and pushes its exact commit
and digest pin on a `codex/deploy-ha-phone-<commit>` branch here. GitHub's
`HA Phone image PR` workflow validates that only the matching image declaration
changed, runs Nix checks and opens a deployment PR. Merge it to deploy through
GitOps; `main` remains protected. Required `build` and `Plex PR checks` checks
run on branch push, covering bot-created PRs without a personal token. Plex
builds are skipped only after validating that its inputs are unchanged.

The repository-scoped deployment key remains in Forgejo's
`HOMELAB_NIX_DEPLOY_KEY` secret. Superseded builds are skipped, reruns reuse their
existing branch, and push errors are reported. Dependabot ignores this image.
To roll back, open a PR restoring a previous `ha-phone/Dockerfile` pin.

The NAS Caddy forwards the hostname to the new Caddy. Its previous configuration
and the stopped original container remain available for rollback.

```sh
systemctl status podman-ha-phone.service
journalctl -u podman-ha-phone.service -n 30 --no-pager
```

## HA Tablet

Caddy serves `https://tablet.lesicnik.eu` through `ha-tablet:80` on `proxy`.
The existing runtime `config.json`, including its Home Assistant connection,
is preserved in `ha-tablet/secrets.yaml` and mounted read-only. Secret changes
restart the service; application state does not require a persistent volume.

Forgejo CI in the sister `ha-tablet` repository builds every push to `main`,
publishes the image, then pushes its exact commit tag and digest on a
`codex/deploy-ha-tablet-<commit>` branch here. GitHub's `HA Tablet image PR`
workflow validates that only the matching image declaration changed, runs Nix
checks and opens a deployment PR. Merge it to deploy through GitOps; `main`
remains protected. Required `build` and `Plex PR checks` checks run on the branch
push, covering bot-created PRs without a personal token. Plex builds are skipped
only after validating that its inputs are unchanged.

The repository-scoped GitHub deployment key remains in Forgejo's
`HOMELAB_NIX_DEPLOY_KEY` secret. Superseded builds are skipped, reruns reuse their
existing branch, and push errors are reported. Dependabot ignores this image.
To roll back, open a PR restoring a previous `FROM` line.

The NAS Caddy forwards this hostname to the new Caddy. The old container and
runtime configuration remain available for rollback.

```sh
systemctl status podman-ha-tablet.service
journalctl -u podman-ha-tablet.service -n 30 --no-pager
```

## Authelia

`authelia/config.nix` is the source of truth for settings, access rules and OIDC
clients. Edit it, commit and push to `main`; GitOps renders the configuration
and recreates Authelia. The runtime configuration is read-only. Credentials,
signing/encryption keys and the user database are in `authelia/secrets.yaml`.
Edit them with SOPS; keys ending in `_json` contain a JSON-encoded value
(including string quotes), preserving multiline keys and special characters.
The user database is ordinary YAML stored as one encrypted string.

The image is pinned to the migrated `4.39.16` digest. `/srv/authelia/data`
preserves the complete SQLite identity store, MFA registrations, OIDC grants,
consents and notifier files. Startup requires `/srv/authelia/.migration-complete`;
restore that marker only with verified data. Backups and verification evidence
are retained under `/srv/authelia/migration-20261031` with restricted permissions.
The original NAS container and data remain available for rollback.

Caddy serves `https://login.lesicnik.eu` through `authelia:9091` on `proxy`.
The NAS Caddy forwards the login portal and HA Phone's authorization requests
to the new host. Existing OIDC issuer, clients, keys and callbacks are preserved.
Sessions use a dedicated native `redis-authelia.service` through a Unix socket;
Redis has no TCP listener. Append-only state in `/var/lib/redis-authelia` preserves
sessions across Authelia deployments, Redis restarts and host reboots. A sudden
power loss may lose the last second of session updates. The socket directory is
preserved during Redis restarts so the container can reconnect without recreation.
The session secret, cookie name and domain must stay unchanged to retain logins.
Switching from the previous memory store requires signing in once on each device.
Select **Remember me** when signing in so browser restarts retain the login cookie;
session, inactivity and remembered lifetimes remain one year.

Nightly Restic backups use SQLite's online backup API and leave Authelia running,
protecting MFA and OIDC state. Redis session state is intentionally outside these
backups; losing it requires signing in again, not re-enrolling MFA. Restoring old
session state could also revive previously revoked logins.
Caddy still pauses during backups, which can briefly interrupt access.
Password changes must be applied to the encrypted user
database through GitOps, matching the original read-only user file.

```sh
systemctl status podman-authelia.service
systemctl status redis-authelia.service
journalctl -u podman-authelia.service -n 30 --no-pager
```

## AdGuard Home

The image is pinned to `v0.107.79` in `adguard/Dockerfile`. This is a fresh
installation; no settings, users, certificates or query history are imported.
Volumes `adguard-work` and `adguard-conf` persist state on `/srv`.

The rootless container uses host networking to preserve DNS client IPs. The
unprivileged port threshold is 53; only TCP/UDP 53 is allowed on
the LAN interface. Admin TCP 3001 is not opened to the LAN; Caddy reaches it
locally. AdGuard does not join `proxy` or claim Caddy's ports 80/443.

Setup is complete and port 3000 is closed. For a fresh installation, temporarily
allow TCP 3000 on `ens18` and open `http://192.168.10.20:3000`.
Select **All interfaces,
port 3001 for the admin interface**, and **192.168.10.20, port 53 for DNS**;
port 80 is already occupied by Caddy. Create your account in the wizard.
Caddy serves `https://adguard.lesicnik.eu` through `host.containers.internal:3001`
after setup. Close setup port 3000 again when finished.
Configure AdGuard's upstream resolvers explicitly to avoid a DNS loop.
The host tries AdGuard (`192.168.10.20`) first, then Cloudflare (`1.1.1.1`)
when AdGuard is unavailable. Keep resolver rotation disabled so AdGuard stays
primary. This lets Podman download AdGuard updates while its container is stopped.
The fallback applies only to the host; router/DHCP settings and the proxy
network's AdGuard resolver are configured separately. Encrypted DNS requires
separate configuration; no unused encrypted-DNS or DHCP ports are opened.

```sh
systemctl status podman-adguardhome.service
journalctl -u podman-adguardhome.service -n 30 --no-pager
```

## DDNS Updater

Edit records in `ddns-updater/config.nix`, then commit and push to `main`.
GitOps generates fresh configuration and recreates `ddns-updater` whenever an
entry is added, removed, or changed. Credential changes also restart it.

The Cloudflare token is encrypted in `ddns-updater/secrets.yaml`. Configuration
is passed through a SOPS-rendered `CONFIG` environment variable; the persistent
`ddns-updater-data` volume holds update history, not the managed configuration.
The existing Caddy route serves `https://ddns.lesicnik.eu` over `proxy`.
Timezone `Europe/Ljubljana` and upstream DNS `8.8.8.8` match the Compose stack.
The image is pinned to `2.10.0`; change its version in `ddns-updater/Dockerfile`
and push to `main` to deploy an image update.

```sh
systemctl status podman-ddns-updater.service
journalctl -u podman-ddns-updater.service -n 30 --no-pager
```

## FolderFrame

`kiosk/folderframe.config.json` configures a controls-free, shuffled slideshow
every 30 minutes. `kiosk/entrypoint.sh` extends the upstream interval list. Caddy
serves `https://kiosk.lesicnik.eu` through `folderframe:8080` on `proxy` using
local DNS. The container mounts only the curated album display
folder `/mnt/media/photos/iCloud-Kiosk/Display`, read-only, and keeps its index
and thumbnails in `folderframe-config`.

The UGI iCloud archive job syncs the personal `Photo Frame` album to the dedicated
NAS directory. `kiosk/sync-album.sh` assembles the current display selection
from an independently downloaded cache. Changes to album membership take effect
after the nightly 04:15 archive run and the next five-minute FolderFrame scan.
The full iCloud archive is separate. To request an immediate album sync on UGI:

```sh
cd /home/david/docker/icloud-photo-archive
docker compose exec -T archive sh /job/archive.sh kiosk
```

On the Podman host:

```sh
systemctl status podman-folderframe.service
journalctl -u podman-folderframe.service -n 30 --no-pager
```

## Beszel

The hub image is pinned to `0.21.1` in `beszel/Dockerfile`. Volume `beszel-data`
persists `/beszel_data`. This migration starts with a fresh database: create an
account and reconnect agents after switching the Caddy route. Old accounts,
systems, credentials and history are not imported.

Caddy serves `https://beszel.lesicnik.eu` through `beszel:8090` on `proxy`.
The public URL and OAuth user-creation setting match the Compose stack.

```sh
systemctl status podman-beszel.service
journalctl -u podman-beszel.service -n 30 --no-pager
```

## Dockhand

The image is pinned to `v1.0.55`. Caddy serves `https://docker.lesicnik.eu`.
On first installation, the service creates a `NixOS Podman` environment with
metrics and activity collection enabled. The rootless user's Podman socket is
mounted at `/var/run/docker.sock`; the rootful API stays disabled.

Volume `dockhand-data` persists its database and preferences on the data disk.
The socket starts before Dockhand, and the initial environment setup runs only
once, preserving later authentication and UI changes. Enable authentication
under Settings.

Use Dockhand as an overview of Nix-controlled containers: status, resource use,
logs, inspection, images, volumes and networks. Nix-managed containers carry
`NixOS` tags and labels disabling Dockhand updates and stack adoption. Manage
service definitions, lifecycle and image versions through Nix and GitOps.

```sh
systemctl status podman-dockhand.service
journalctl -u podman-dockhand.service -n 30 --no-pager
```

## Litara

Litara uses image tag `1.41.1`; PostgreSQL uses `16.15-alpine`.
The application joins `proxy` and the private `litara` network; PostgreSQL joins
only the private network, with no published database port. The original database
URL, password and JWT secret are encrypted in `litara/secrets.yaml`.

The complete library is at `/srv/litara/books`, mounted at the original `/books`
path. Volume `litara-postgres-data` holds the restored database, including users,
settings, metadata, reading progress and history. Caddy serves
`https://books.lesicnik.eu`; Dockhand displays both containers as Nix-managed.

Startup waits for PostgreSQL readiness. The application also requires
`/srv/litara/.migration-complete`, created only after the database restore and
file verification. Preserve that marker with the library when restoring a host;
do not create it over an empty database or missing library. Migration backups
are retained under `/srv/litara/migration-20261030` with restricted permissions.

```sh
systemctl status podman-litara.service podman-litara-postgres.service
journalctl -u podman-litara.service -n 30 --no-pager
```

## SABnzbd

The image uses tag `5.1.3-ls278`. The complete
configuration, API keys, history and queue state live at `/srv/sabnzbd/config`.
The NAS media share remains at `/mnt/media`, mounted at the original `/media`
container path, preserving incomplete downloads, completed files and categories.
UID/GID `1000` maps directly to the NAS identity through Podman's `keep-id` mode.

Caddy serves `https://usenet.lesicnik.eu` through `sabnzbd:8080` on `proxy`.
Startup requires the NFS mount and `/srv/sabnzbd/.migration-complete`; preserve
that marker with a verified configuration restore. A complete configuration
archive and checksum manifests are retained in `/srv/sabnzbd/migration-20261030`
with restricted permissions. The stopped NAS container and original volume are
retained for rollback. Sonarr and Radarr settings remain unchanged.

```sh
systemctl status podman-sabnzbd.service
journalctl -u podman-sabnzbd.service -n 30 --no-pager
```

## Prowlarr

The image uses tag `release-2.6.5.5623`. The complete
configuration is at `/srv/prowlarr/config`, including the database, indexers,
application connections, credentials, history, logs and backups. The existing
Sonarr and Radarr application URLs remain unchanged.

Caddy serves `https://prowlarr.lesicnik.eu` through `prowlarr:9696` on `proxy`.
Startup requires `/srv/prowlarr/.migration-complete`, created after file and
database verification. Preserve that marker with a verified restore. The full
configuration archive, checksum manifests and database checks are retained in
`/srv/prowlarr/migration-20261030` with restricted permissions. The stopped NAS
container and its original volume remain available for rollback.

```sh
systemctl status podman-prowlarr.service
journalctl -u podman-prowlarr.service -n 30 --no-pager
```

## Sonarr and Radarr

The image tags are `release-4.0.20.3014` for Sonarr and
`release-6.4.4.10685` for Radarr. Complete configurations, databases, artwork, credentials,
profiles, history and backups live in `/srv/sonarr/config` and
`/srv/radarr/config`. Download clients, indexers and remote path mappings retain
their existing settings and public URLs.

The NAS media stays on NFS with the original container paths:

| Container | `/data` | `/downloads` |
| --- | --- | --- |
| Sonarr | `/mnt/media/tv` | `/mnt/media/download/tv` |
| Radarr | `/mnt/media/movies` | `/mnt/media/download` |

UID/GID `1000` maps to the NAS identity through Podman's `keep-id` mode. Both
services require the NFS mount and their own `/srv/<name>/.migration-complete`
marker. Preserve the marker with a verified restore. Full configuration
archives, file checksums and database checks are retained in each service's
`/srv/<name>/migration-20261030` directory with restricted permissions. The old
NAS containers are stopped, with their original volumes retained for rollback.

Caddy serves `https://sonarr.lesicnik.eu` and `https://radarr.lesicnik.eu`
through `sonarr:8989` and `radarr:7878` on `proxy`.

```sh
systemctl status podman-sonarr.service podman-radarr.service
journalctl -u podman-sonarr.service -u podman-radarr.service -n 30 --no-pager
```

## qBittorrent

The image in `qbittorrent/Dockerfile` is pinned to the migrated `5.1.4` image
digest. `/srv/qbittorrent/config` preserves settings, torrents and resume state;
payload files remain on the NAS, with `/mnt/media` mounted at the original
`/media` path. Rootless UID/GID mapping matches the NAS identity, and startup
requires the real NFS mount and `/srv/qbittorrent/.migration-complete` marker.

The peer port is TCP/UDP `30054`. The WebUI stays internal on `1234`, served by
Caddy at `https://torrent.lesicnik.eu`. Keep any router forwarding pointed at
`192.168.10.20:30054`. Radarr/Sonarr retain the same HTTPS hostname, categories
and remote path mappings. The copied authentication whitelist additionally
trusts the new Podman proxy subnet, matching the old proxy's existing access.
Migration backup and inventory are retained in `/srv/qbittorrent/migration-20261030`.


## LubeLogger

Caddy serves `https://fuel.lesicnik.eu` through `lubelogger:8080` on `proxy`.
The migrated application is pinned to `1.7.4` and PostgreSQL to `18.6`, with
both original image digests preserved. PostgreSQL joins only the private
`lubelogger` network and has no published port.

`/srv/lubelogger/data` contains uploads, settings and all application files;
`/srv/lubelogger/keys` preserves ASP.NET encryption keys. The database lives in
volume `lubelogger-postgres-data`, mounted at `/var/lib/postgresql` for PostgreSQL
18. Original credentials and Authelia OIDC settings are preserved; credentials
are encrypted in `lubelogger/secrets.yaml`.

Startup requires `/srv/lubelogger/.migration-complete`. Restore that marker only
with a verified database, data directory and encryption keys. The migration on
2026-11-02 verified identical row counts and content hashes for all 22 tables,
including 4 vehicles and 68 fuel records, plus checksums for all 16 data/key
files. Restricted backups and verification evidence are retained under
`/srv/lubelogger/migration-20261102`. The original `ugi` containers and volumes
remain intact, stopped with restart policies disabled.

Back up both PostgreSQL and the data/key directories; the application's built-in
backup alone does not include PostgreSQL records. For rollback, stop the new
app before restarting the old stack and restoring routing; changes made since
the migration must first be copied back.

```sh
systemctl status podman-lubelogger.service podman-lubelogger-db.service
journalctl -u podman-lubelogger.service -n 30 --no-pager
```
