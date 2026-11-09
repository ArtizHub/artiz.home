# artiz.home personal cloud

This setup runs the source in this checkout as a personal Nextcloud-compatible
cloud, with the adjacent `artiz.mail-importer` repository installed as the
`mail_importer` app. It starts only the web application, PostgreSQL, and the
background-job runner. Adminer and Mailhog are not included. The database,
configuration, and user files live in separate Docker volumes.

## First start

Requirements: Docker Desktop (or Docker Engine) with the Compose plugin, Git,
`openssl`, and sibling checkouts of both `artiz.home` and `artiz.mail-importer`
inside the same `artiz.nodes` directory.

1. Copy `.env.personal.example` to `.env.personal` and restrict its permissions:

   ```sh
   cp .env.personal.example .env.personal
   chmod 600 .env.personal
   ```

2. Replace both password values with different random secrets. For example,
   generate each with `openssl rand -hex 32`. Keep `.env.personal` private; it
   is excluded from Git.
3. Start the stack:

   ```sh
   ./artiz-home.sh up
   ```

   The script initializes the required `3rdparty` Git submodule on first use
   and builds the runtime image from this checkout.
4. Open <http://127.0.0.1:8080> and sign in with the administrator account
   configured in `.env.personal`.

The web port is bound to loopback, so the service is not exposed to the LAN.
Before enabling remote access, configure HTTPS and a trusted domain using a
reverse proxy, and update `ARTIZ_HOME_URL` and `ARTIZ_HOME_TRUSTED_DOMAIN`.
The instance name and product name are set to `artiz.home`; technical
references in the source and upstream documentation are intentionally kept.

The importer is enabled automatically and its PHP IMAP extension is installed
for both the web and cron runtimes. The instance is configured to run background
jobs through the included five-minute cron worker. Open
**Personal settings → Mail importer** to configure mailboxes. The stack creates
the `nextcloud-pg-net` Docker network for the lab parser. A container on that
network can reach the cloud at
`http://nextcloud-pg`. Use a separate account and app password for the parser
rather than the administrator credentials.

## Operations

```sh
./artiz-home.sh status
./artiz-home.sh logs
./artiz-home.sh stop
./artiz-home.sh down
```

`stop` and `down` preserve all named volumes. Do not remove the volumes if you
need the stored files, database, or configuration. Back up the `artiz-home-data`,
`artiz-home-db`, and `artiz-home-config` volumes before upgrading or moving the
instance.

After updating this checkout, run `./artiz-home.sh up` to rebuild and restart
the image. Check the logs and sign in before deleting any old image or backup.

The `artiz.home` Dev Container remains available for development. Adminer and
Mailhog are disabled by default there; enable them explicitly with:

```sh
docker compose -f .devcontainer/docker-compose.yml --profile dev-tools up -d adminer mailhog
```
