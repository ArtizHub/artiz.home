# artiz.home personal cloud

This setup runs the source in this checkout as a personal Nextcloud-compatible
cloud, with the adjacent `artiz.mail-importer` repository installed as the
`mail_importer` app and `medi_cloud` included as a Git submodule from the
`artiz.medi-cloud` repository. It starts the web application, PostgreSQL, the
background-job runner, and a private stateless PDF parser. Adminer and Mailhog
are not included. The database, configuration, and user files live in separate
Docker volumes.

## Container layout

The application code is baked into the image at `/opt/artiz/.cloud`, which is
the Apache document root. The mutable state lives next to it, outside the
document root:

| Path | Contents | Docker volume |
| --- | --- | --- |
| `/opt/artiz/.cloud` | Nextcloud code from the image | none |
| `/opt/artiz/config` | `config.php` and the instance configuration | `artiz-home-config` |
| `/opt/artiz/data` | user files | `artiz-home-data` |
| `/opt/artiz/data/log` | `artiz.log` | `artiz-home-data` |

The configuration directory is passed to PHP through `NEXTCLOUD_CONFIG_DIR`, and
the data directory is set with `datadirectory` in `config.php`. Both sit outside
the document root, so `config.php` and the user files are unreachable over HTTP
regardless of the web server rules. Logs are written to
`/opt/artiz/data/log/artiz.log`; startup creates the directory and sets
`logfile` on every run. When the directory is not writable, Nextcloud falls back
to `<datadirectory>/nextcloud.log`.

Existing installations created before this layout keep their volumes: startup
detects an outdated `datadirectory` in `config.php` and points it at
`/opt/artiz/data`. The data is the same volume, only the mount point changed, so
no files are copied. Back up the instance before the first start with the new
layout:

```sh
./artiz-home.sh backup
./artiz-home.sh upgrade
```

## First start

Requirements: Docker Desktop (or Docker Engine) with the Compose plugin, Git,
`openssl`, and sibling checkouts of both `artiz.home`, `artiz.mail-importer`, and `artiz.lab`
inside the same `artiz.nodes` directory.

1. Copy `.env.personal.example` to `.env.personal` and restrict its permissions:

   ```sh
   cp .env.personal.example .env.personal
   chmod 600 .env.personal
   ```

2. Replace both password values with different random secrets, and set
   `ARTIZ_LAB_PARSER_TOKEN` to another random value. For example, generate each
   with `openssl rand -hex 32`. The parser refuses to start without its token.
   Keep `.env.personal` private; it is excluded from Git.
3. Start the stack:

   ```sh
   ./artiz-home.sh up
   ```

   The script initializes the required `3rdparty` and private app Git
   submodules on first use, then builds the runtime image from this checkout.
   GitHub access to the ArtizHub app repositories is required.
4. Open <http://127.0.0.1:8080> and sign in with the administrator account
   configured in `.env.personal`.

The web port is bound to loopback, so the service is not exposed to the LAN.
Before enabling remote access, configure HTTPS and a trusted domain using a
reverse proxy, and update `ARTIZ_HOME_URL` and `ARTIZ_HOME_TRUSTED_DOMAIN`.
The instance name and product name are set to `artiz.home`; technical
references in the source and upstream documentation are intentionally kept.

### Deploy on a trusted local network

Set different random passwords of at least 32 characters for the administrator
and database in `.env.personal` before exposing the service. Then run
`./artiz-home.sh up-lan` to detect the server's LAN IPv4 address and publish
the application on port 80, bound only to that address. You can pass the address explicitly with
`./artiz-home.sh up-lan 192.168.1.20`. Reserve that address in the router's DHCP
settings, then add a local DNS A record `artiz.home` pointing to it. If the
router does not support local DNS records, add the same mapping to each client
device's hosts file. After DNS resolves, open <http://artiz.home>.

The LAN mode binds port 80 to the selected LAN interface and uses unencrypted HTTP.
Use it only on a trusted private network; do not expose it directly to the
Internet. Port 80 must not already be in use on the server.

### Publish over HTTPS

Set `ARTIZ_HOME_DOMAIN` to a DNS name that resolves to this host and
`ARTIZ_HOME_ACME_EMAIL` to an address used for the ACME account, then run:

```sh
./artiz-home.sh up-tls
```

Caddy terminates TLS on ports 80 and 443, obtains a certificate for the domain,
redirects HTTP to HTTPS and sends `Strict-Transport-Security`. It forwards
requests to Nextcloud over a private proxy network. Nextcloud is configured
with `overwritehost`, `overwriteprotocol=https`, `forwarded_for_headers` and a
`trusted_proxies` entry for that network, so generated URLs and client
addresses are correct behind the proxy. The application port itself stays
bound to loopback.

Ports 80 and 443 must be reachable from the internet, and the domain must
already point at the host, for certificate issuance to succeed. To test the
setup without a public domain, set `ARTIZ_HOME_CADDY_CONFIG=Caddyfile.internal`
to use Caddy's local CA and trust the generated root certificate on the client.

The proxy runs a custom Caddy image built from `Dockerfile.caddy`, which adds the
Cloudflare DNS plugin. Set `ARTIZ_HOME_CADDY_CONFIG=Caddyfile.cloudflare` and
`CLOUDFLARE_API_TOKEN` (DNS edit access to the zone) to issue the certificate
through the DNS-01 challenge; Caddy then does not need port 80 to be reachable.
Certificates obtained this way are stored in the `artiz-home-caddy-data` volume.

The importer, laboratory results, Teams, Group folders, Photos, and Admin
Cockpit apps are enabled automatically. Teams is the official `circles` app.
Admin Cockpit currently declares compatibility only through Nextcloud 35, so
startup forces it on this Nextcloud 36 development checkout; compatibility is
not guaranteed.

### Outgoing mail

Notification messages need an SMTP server. Set
`ARTIZ_SMTP_HOST`, `ARTIZ_SMTP_PORT`, `ARTIZ_SMTP_SECURE`, `ARTIZ_SMTP_USER`,
`ARTIZ_SMTP_PASSWORD`, `ARTIZ_SMTP_FROM_ADDRESS` and `ARTIZ_SMTP_FROM_DOMAIN`
in `.env.personal`. The values are applied on every start. Check delivery with:

```sh
./artiz-home.sh mail-test you@example.org
```

The PHP IMAP extension is installed for both the web and cron runtimes. The
instance is configured to run background jobs through the included five-minute
cron worker. Open **Personal settings → Mail importer** to configure mailboxes.

The personal image omits Dashboard, Weather Status, File reminders, User status,
Contacts interaction, System tags, Webhook listeners, Federation, and Share by
mail. Startup also disables them in the instance configuration. Self-registration
is not available: the Registration app is not shipped, a leftover copy is
disabled on startup, and the upstream signup link on the login page is hidden.
The app store is disabled and its Apps navigation entry is hidden; mandatory core
components remain in the image.

Federated file sharing is not offered. The personal and admin panels of
`federatedfilesharing` are unregistered, so no **Sharing** section appears in
the personal settings, and startup sets the `files_sharing` server-to-server
and lookup server flags to `no`. The app itself stays enabled: `files_sharing`
loads its share provider class for every share type, and removing the app
would break regular sharing. Sharing between accounts on this instance, the
admin **Sharing** section and the ownership transfer form at
`/settings/user/sharing` keep working.

The **Availability** section is not registered in the personal settings, so no
working-hours or absence form appears there. The CalDAV availability endpoint,
the absence API and the user status automation stay in place; only the settings
section is hidden.

The admin **Assistant** and **Groupware** sections are not registered either.
Their panels (AI providers, CalDAV invitations and reminders, example event and
contact) are unregistered too, so the pages are not reachable. The underlying
CalDAV and CardDAV services, event reminders and birthday calendars keep
working; only the admin forms are gone.

The **Результаты анализов** app is available to signed-in users from the
Nextcloud app menu. Each person chooses a PDF folder in their own files;
imports, extracted measurements, mappings, exclusions, and charts are stored
separately per account. The parser service has no file mount or persistent
volume; Nextcloud passes a PDF to it in memory only while parsing or rendering
a source page. Every parser request carries the shared
`ARTIZ_LAB_PARSER_TOKEN` as a Bearer token, and the parser rejects requests
without it; only its `/health` endpoint stays open for container healthchecks.
The app is developed in the separate `artiz.medi-cloud`
repository and included here as a Git submodule; update the submodule commit
to pick up a new version. The standalone Streamlit app in `artiz.lab` remains
available separately and is not required for this integration.

### Interface language

The instance defaults to Russian: `default_language` is `ru` and
`default_locale` is `ru_RU`. The default applies when the request carries no
language, for example a browser that sends no `Accept-Language` header. A
browser language still wins on public pages such as the login screen, and a
saved choice in **Personal settings → Personal info** wins for a signed-in
user; the language selector stays available.

Startup switches the administrator account to Russian once and records it in
`config/.artiz-home-language-ru`, so a later choice in the personal settings
survives restarts. Accounts created before this default was introduced keep
their language; switch one explicitly:

```sh
docker compose exec -u www-data nextcloud-pg php occ user:setting <uid> core lang ru
docker compose exec -u www-data nextcloud-pg php occ user:setting <uid> core locale ru_RU
```

## Operations

```sh
./artiz-home.sh status
./artiz-home.sh doctor
./artiz-home.sh logs
./artiz-home.sh stop
./artiz-home.sh down
```

`doctor` reports container state, Nextcloud, PHP and PostgreSQL versions, the
enabled apps, background jobs, disk usage of the data and database volumes,
ownership of `config` and `data`, the results of `occ setupchecks` and the
number of error entries in the recent log.

### Health checks and alerts

`nextcloud-pg` and `cron` declare container health checks. The web container
probes `status.php` over loopback and is healthy on both 200 (ready) and 503
(maintenance mode), so an upgrade does not mark it unhealthy. The cron container
refreshes `/tmp/artiz-home-cron-heartbeat` before every `cron.php` run; the probe
fails when the file is older than 20 minutes, which catches a stopped loop or a
stuck job. Inspect the current state with:

```sh
docker compose -f compose.personal.yaml ps
```

`doctor` ends with an `alerts` section and exits with status 1 when it finds
anything actionable: a service that is not running, an unhealthy or restarting
container, a stale cron heartbeat, a volume or the host filesystem at 90% or
more. This makes it usable from a scheduler. To also mail the alerts, set
`ARTIZ_ALERT_EMAIL` in `.env.personal` and pass the flag:

```sh
./artiz-home.sh doctor --notify
```

Mail delivery uses the configured SMTP settings, so configure SMTP first and
check it with `./artiz-home.sh mail-test`.

### Account and session hardening

Startup applies settings suitable for an internet-facing instance:
`session_lifetime` of one day without keepalive, brute-force protection enabled
with 10 attempts, encrypted password storage and a disabled password-reset link,
since no recovery mail flow is configured. Override the defaults with
`ARTIZ_SESSION_LIFETIME` and `ARTIZ_BRUTEFORCE_MAX_ATTEMPTS`, or set
`ARTIZ_ALLOW_PASSWORD_RESET=1` once mail recovery is in place.

Second-factor enrollment for the administrator cannot be automated: enroll it in
**Personal settings → Security**. Until then startup prints a warning on every
run.

Admin Cockpit declares compatibility only through Nextcloud 35 and is enabled
with `--force` on this Nextcloud 36 development checkout. Startup prints a
warning for it. The app works today but is not covered by upstream support;
revisit it when a newer release declares Nextcloud 36 compatibility.

### Backup and restore

```sh
./artiz-home.sh backup              # writes to ./backups
./artiz-home.sh backup /mnt/backup  # explicit target directory
./artiz-home.sh restore-verify ./backups/artiz-home-20260101T000000Z.tar.gz
./artiz-home.sh restore ./backups/artiz-home-20260101T000000Z.tar.gz
```

`backup` dumps the database with `pg_dump` and archives the `artiz-home-config`
and `artiz-home-data` volumes, together with a copy of `.env.personal` and the
database connection settings from `config.php`. The archive contains
`SHA256SUMS`; `restore` and `restore-verify` refuse an archive whose checksums,
gzip streams or tar members are damaged.

Backups are named `artiz-home-<UTC timestamp>.tar.gz` and rotated: the newest
`ARTIZ_BACKUP_KEEP` files stay in the target directory (default 7). Archives
contain credentials and file contents, so keep the directory private and store
a copy off the machine.

`restore-verify` unpacks the archive into temporary volumes and a throwaway
PostgreSQL container, loads the dump and checks that the schema and file tree
are intact. It never touches the running instance, so run it after every backup
that matters. `restore` replaces the current database and both volumes; it stops
the application containers first, recreates the database with the original owner
role, and starts the containers again when it finishes. Sign in and run
`./artiz-home.sh doctor` afterwards.

`stop` and `down` preserve all named volumes. Do not remove the volumes if you
need the stored files, database, or configuration. Back up the `artiz-home-data`,
`artiz-home-db`, and `artiz-home-config` volumes before upgrading or moving the
instance.

### Releases

A release is a git tag and a container image tag with the same version:

1. Set `$OC_VersionString` in `version.php` to the release version without the
   `dev` suffix, for example `1.1.0`, and bump `$OC_Version` when the build
   changes.
2. Tag the commit `v1.1.0` and push the tag. The `Release image` workflow
   refuses to publish when the tag and `version.php` disagree, then builds
   `linux/amd64` and `linux/arm64` into one manifest list and pushes
   `ghcr.io/artizhub/artiz-home:1.1.0`, `:1.1` and `:latest`. The same tag
   therefore runs on both hosts; docker resolves the platform during pull.
   The workflow fails when either platform is missing from the list.
3. `develop` never reaches production on its own: only a published image tag
   is a release.

A production instance pins the image tag it runs:

```sh
ARTIZ_HOME_IMAGE=ghcr.io/artizhub/artiz-home:1.1.0 ./artiz-home.sh upgrade
```

To let the administration overview report available releases, point the update
check at the registry instead of the update server. The entrypoint writes
`updater.registry.image` on every start from `ARTIZ_HOME_REGISTRY_IMAGE`, which
defaults to `ghcr.io/artizhub/artiz-home`:

```sh
ARTIZ_HOME_REGISTRY_IMAGE=ghcr.io/artizhub/artiz-home ./artiz-home.sh up
```

The check reads the version tags of that image, picks the highest one and
reports it when it is newer than the running version. Floating tags such as
`latest` are ignored, so only real releases are offered. The release page link
comes from `ARTIZ_HOME_REGISTRY_WEB`; when it is empty it is derived from the
image. For a private image add `updater.registry.token` to `config.php`; for a
self-hosted registry add `updater.registry.url`. The result is cached for 30
minutes like the update server response, and `updatechecker => false` disables
the check entirely.

### Application submodules

The app submodules `apps/photos`, `apps/admincockpit`, `apps/circles`,
`apps/groupfolders` and `apps/medi_cloud` are pinned to release tags. A release
tag `vX.Y.Z` must match `<version>` in `appinfo/info.xml` and declare an
`<artizhome min-version="..." max-version="..."/>` range that covers the current
version from `version.php`.

```sh
scripts/submodules.sh status
scripts/submodules.sh check
scripts/submodules.sh update medi_cloud 2.16.0
```

`status` prints the pinned commit, manifest version, compatibility range and
newest known tag. `check` fails when the pinned commit is not exactly on a
`vX.Y.Z` tag, the manifest version differs from the tag, or the range does not
cover the current artiz.home version. `./artiz-home.sh doctor` runs the same
check and adds an alert on failure.

`update <app> [version]` fetches tags, checks out the requested release (or the
newest `vX.Y.Z` tag) and stages the updated gitlink; commit the staged change in
artiz.home. Tag the app repository before updating so the pinned commit and the
release tag stay identical.

### Updating

```sh
git pull
./artiz-home.sh upgrade
```

`upgrade` runs the whole procedure in order: it writes a backup and prints the
archive path as the rollback point, keeps the current publication mode (the same
host binding and TLS settings the container runs with), enters maintenance mode,
rebuilds or pulls the images, recreates the containers, leaves maintenance mode
and runs `occ upgrade`. When `ARTIZ_HOME_IMAGE` is a registry reference the
script pulls it; otherwise it builds the image from the checkout. The upgrade
command enables and disables maintenance mode itself around the database
migration, which is why the mode is turned off right before it. Finally the
script waits until `status.php` answers again.

To move to a specific release, pass its image tag for that run:

```sh
ARTIZ_HOME_IMAGE=ghcr.io/artizhub/artiz-home:1.1.0 ./artiz-home.sh upgrade
```

If any step fails, the script stops and prints the command that restores the
rollback archive. A failed upgrade leaves the instance in maintenance mode on
purpose, so users do not see a half-migrated database.

Roll back after a failed upgrade:

```sh
ARTIZ_HOME_IMAGE=ghcr.io/artizhub/artiz-home:1.0.0 ./artiz-home.sh restore /path/to/artiz-home-<timestamp>.tar.gz
ARTIZ_HOME_IMAGE=ghcr.io/artizhub/artiz-home:1.0.0 ./artiz-home.sh up
```

The `up` call is required after `restore`, because the code in the image must
match the restored database.

### Pinned images

Base images are pinned by digest, so a rebuild does not silently pull a new
upstream release:

| Image | Pinned in |
| --- | --- |
| `php:8.3-apache-bookworm` | `Dockerfile.personal` (`PHP_IMAGE`), `compose.personal.yaml` |
| `composer:2` | `Dockerfile.personal` (`COMPOSER_IMAGE`), `compose.personal.yaml` |
| `postgres:16-alpine` | `compose.personal.yaml` (`ARTIZ_PG_IMAGE`) |
| `caddy:2-builder-alpine` | `Dockerfile.caddy` (`CADDY_BUILDER_IMAGE`), `compose.personal.yaml` (`ARTIZ_CADDY_BUILDER_IMAGE`) |
| `caddy:2-alpine` | `Dockerfile.caddy` (`CADDY_IMAGE`), `compose.personal.yaml` (`ARTIZ_CADDY_IMAGE`) |
| `python:3.12-slim` | `../artiz.lab/Dockerfile.worker` (`PYTHON_IMAGE`), `compose.personal.yaml` |
| `alpine` | `artiz-home.sh` (`ARTIZ_ALPINE_IMAGE`) |

To update a base image, resolve its current digest, replace the pinned value and
run `./artiz-home.sh upgrade`:

```sh
docker buildx imagetools inspect postgres:16-alpine --format '{{json .Manifest.Digest}}'
```

Every variable can be overridden from the environment for a one-off run, which
is useful to test a digest before committing it:

```sh
ARTIZ_PG_IMAGE=postgres:16-alpine@sha256:<new digest> ./artiz-home.sh upgrade
```

### Development stack

`./artiz-dev.sh` runs a second, isolated copy of the stack for development. It
uses the same `.env.personal` and source checkout but its own Compose project
`artiz-home-dev`, containers, volumes and networks, and it listens on
<http://127.0.0.1:8081>. The parser image `artiz-lab-parser:local` is reused, so
a local `artiz.lab` checkout is not required.

```sh
./artiz-dev.sh up      # reset dev volumes, build, start and seed data
./artiz-dev.sh seed    # reload the data without resetting the volumes
./artiz-dev.sh stop
./artiz-dev.sh down
./artiz-dev.sh reset   # remove the dev containers and volumes
./artiz-dev.sh logs
./artiz-dev.sh status
```

The seed loads the fixtures from `docker/personal/fixtures/`, which are not
stored in Git. Generate them once from an existing instance with
`docker/personal/extract-dev-fixtures.sh`. The script reads the
`artiz-home-db`, `artiz-home-data` and `artiz-home-config` volumes without
modifying them, copies the database into a throwaway volume, exports the
`medi_cloud` data of the account with the most measurements, and copies only
the report PDFs that produced measurements. Other files, photos, group folders
and the remaining accounts are not included.

The seed creates two anonymised accounts with the password from
`ARTIZ_DEV_USER_PASSWORD` (default `qwe`):

- `user_1` is an administrator and receives every report from the fixture,
  together with its measurements, aliases, exclusions, groups, personal
  settings and unit merges;
- `user_2` receives five reports evenly spread over the reporting period and
  the same configuration, which keeps the per-account data isolation testable.

`up` removes the dev volumes first, so every run starts from an empty database
and rebuilds the fixture; a change made in the previous run is gone. `seed`
rebuilds the same state without touching the volumes. The fixture contains
personal medical data, so keep `docker/personal/fixtures/` private: it is
excluded from Git and from the image, and it must not be published.

The dev stack does not share containers, volumes, networks or ports with the
production stack, and `./artiz-home.sh status` keeps showing only production
services. Remove the dev volumes with `./artiz-dev.sh reset` when the seeded
data is no longer needed.

## Roadmap

Planned work on this setup and the adjacent applications is tracked in
[ROADMAP.md](ROADMAP.md).
