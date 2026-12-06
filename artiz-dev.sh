#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$ROOT/.env.personal"
COMPOSE_FILE="$ROOT/compose.personal.yaml"
PROJECT="artiz-home-dev"

usage() {
	cat <<'EOF'
Usage: ./artiz-dev.sh <command>

  up       Reset the dev volumes, build, start, wait for readiness and seed data
  seed     Load the fixture data into a running dev stack without resetting it
  stop     Stop the dev containers and keep the dev data
  down     Remove the dev containers and keep the dev data
  reset    Remove the dev containers and the dev volumes
  logs     Follow dev service logs
  status   Show dev service status

The seed loads the fixtures from docker/personal/fixtures, which are produced
from a real instance by docker/personal/extract-dev-fixtures.sh. user_1 is an
administrator with every report, user_2 has five reports.

Environment:
  ARTIZ_DEV_HTTP_PORT     Host port for the dev instance (default 8081)
  ARTIZ_DEV_DB_PORT       Host port for the dev database (default 5433)
  ARTIZ_DEV_USER_PASSWORD Password for the user_1 and user_2 accounts (default qwe)
EOF
}

if [[ $# -ne 1 ]]; then
	usage >&2
	exit 2
fi

case "$1" in
	up|seed|stop|down|reset|logs|status) ;;
	*) usage >&2; exit 2 ;;
esac

if [[ ! -f "$ENV_FILE" ]]; then
	echo "Missing .env.personal. Copy .env.personal.example, set unique passwords, and retry." >&2
	exit 1
fi

chmod 600 "$ENV_FILE"

if grep -q 'replace-with-' "$ENV_FILE"; then
	echo "Replace the example passwords in .env.personal before starting the dev stack." >&2
	exit 1
fi

parser_token="$(awk -F= '$1 == "ARTIZ_LAB_PARSER_TOKEN" { print substr($0, index($0, "=") + 1); exit }' "$ENV_FILE")"
if [[ ${#parser_token} -lt 16 ]]; then
	echo "Set ARTIZ_LAB_PARSER_TOKEN in .env.personal to a random secret of at least 16 characters." >&2
	exit 1
fi

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
	echo "Docker with the Compose plugin is required." >&2
	exit 1
fi

env_value() {
	awk -F= -v key="$1" '$1 == key { print substr($0, index($0, "=") + 1); exit }' "$ENV_FILE"
}

DEV_HTTP_PORT="${ARTIZ_DEV_HTTP_PORT:-$(env_value ARTIZ_DEV_HTTP_PORT)}"
DEV_HTTP_PORT="${DEV_HTTP_PORT:-8081}"
DEV_DB_PORT="${ARTIZ_DEV_DB_PORT:-$(env_value ARTIZ_DEV_DB_PORT)}"
DEV_DB_PORT="${DEV_DB_PORT:-5433}"
DEV_USER_PASSWORD="${ARTIZ_DEV_USER_PASSWORD:-$(env_value ARTIZ_DEV_USER_PASSWORD)}"
DEV_USER_PASSWORD="${DEV_USER_PASSWORD:-qwe}"
FIXTURES_DIR="$ROOT/docker/personal/fixtures"

if [[ ! "$DEV_HTTP_PORT" =~ ^[0-9]+$ ]] || (( DEV_HTTP_PORT < 1 || DEV_HTTP_PORT > 65535 )); then
	echo "ARTIZ_DEV_HTTP_PORT must be a TCP port number, got '$DEV_HTTP_PORT'." >&2
	exit 2
fi

if [[ ! "$DEV_DB_PORT" =~ ^[0-9]+$ ]] || (( DEV_DB_PORT < 1 || DEV_DB_PORT > 65535 )); then
	echo "ARTIZ_DEV_DB_PORT must be a TCP port number, got '$DEV_DB_PORT'." >&2
	exit 2
fi

if [[ "$1" == "up" || "$1" == "seed" ]] && {
	[[ ! -f "$ROOT/3rdparty/autoload.php" ]] ||
	[[ ! -f "$ROOT/apps/circles/appinfo/info.xml" ]] ||
	[[ ! -f "$ROOT/apps/groupfolders/appinfo/info.xml" ]] ||
	[[ ! -f "$ROOT/apps/photos/appinfo/info.xml" ]] ||
	[[ ! -f "$ROOT/apps/admincockpit/appinfo/info.xml" ]] ||
	[[ ! -f "$ROOT/apps/medi_cloud/appinfo/info.xml" ]]
}; then
	echo "Initializing the required source and app submodules..."
	git -C "$ROOT" submodule update --init 3rdparty apps/circles apps/groupfolders apps/photos apps/admincockpit apps/medi_cloud
fi

if [[ "$1" == "up" || "$1" == "seed" ]] && [[ ! -f "$ROOT/../artiz.mail-importer/appinfo/info.xml" ]]; then
	echo "The mail importer checkout is missing. Place artiz.mail-importer next to artiz.home." >&2
	exit 1
fi

# Every name is overridden so the dev stack never touches the production
# containers, volumes, networks or the published port.
export ARTIZ_HOME_IMAGE=artiz-home:dev
export ARTIZ_HOME_APP_CONTAINER=artiz-home-dev
export ARTIZ_HOME_DB_CONTAINER=artiz-postgres-dev
export ARTIZ_HOME_CRON_CONTAINER=artiz-cron-dev
export ARTIZ_HOME_PARSER_CONTAINER=artiz-medi-cloud-dev
export ARTIZ_HOME_CONFIG_VOLUME=artiz-home-dev-config
export ARTIZ_HOME_DATA_VOLUME=artiz-home-dev-data
export ARTIZ_HOME_DB_VOLUME=artiz-home-dev-db
export ARTIZ_HOME_CADDY_DATA_VOLUME=artiz-home-dev-caddy-data
export ARTIZ_HOME_CADDY_CONFIG_VOLUME=artiz-home-dev-caddy-config
export ARTIZ_HOME_NETWORK=artiz-net-dev
export ARTIZ_HOME_PROXY_NAME=artiz-home-proxy-dev
export ARTIZ_HOME_PROXY_NETWORK=172.31.241.0/24
export ARTIZ_HOME_BIND_ADDRESS=127.0.0.1
export ARTIZ_HOME_HTTP_PORT="$DEV_HTTP_PORT"
export ARTIZ_DB_BIND_ADDRESS=127.0.0.1
export ARTIZ_DB_PORT="$DEV_DB_PORT"
export ARTIZ_HOME_URL="http://127.0.0.1:$DEV_HTTP_PORT"
export ARTIZ_HOME_TRUSTED_DOMAIN="127.0.0.1:$DEV_HTTP_PORT"
export ARTIZ_HOME_TLS=0
# The parser checkout may be absent locally; reuse the already built image.
export ARTIZ_LAB_PARSER_IMAGE="${ARTIZ_LAB_PARSER_IMAGE:-artiz-lab-parser:local}"

compose() {
	docker compose --project-name "$PROJECT" --env-file "$ENV_FILE" -f "$COMPOSE_FILE" "$@"
}

wait_for_ready() {
	local attempt

	for attempt in {1..180}; do
		if compose exec -T nextcloud-pg test -f /opt/artiz/config/.artiz-home-ready 2>/dev/null; then
			return 0
		fi
		if [[ "$attempt" -eq 180 ]]; then
			echo "The dev instance did not finish starting; inspect logs with ./artiz-dev.sh logs." >&2
			return 1
		fi
		sleep 2
	done
}

seed_stack() {
	local container

	container="$(compose ps -q nextcloud-pg)"
	if [[ -z "$container" ]]; then
		echo "The dev stack is not running. Start it with ./artiz-dev.sh up." >&2
		exit 1
	fi

	if [[ ! -f "$FIXTURES_DIR/snapshot.json" ]] || [[ ! -d "$FIXTURES_DIR/pdf" ]]; then
		echo "The dev fixtures are missing. Run docker/personal/extract-dev-fixtures.sh first." >&2
		exit 1
	fi

	echo "Loading the fixture data..."
	docker cp "$ROOT/docker/personal/seed-dev.php" "$container:/tmp/artiz-seed-dev.php"
	docker cp "$FIXTURES_DIR" "$container:/tmp/artiz-fixtures"
	compose exec -T \
		-e ARTIZ_DEV_USER_PASSWORD="$DEV_USER_PASSWORD" \
		-e ARTIZ_DEV_FIXTURES=/tmp/artiz-fixtures \
		-u www-data nextcloud-pg \
		php /tmp/artiz-seed-dev.php
	compose exec -T nextcloud-pg rm -rf /tmp/artiz-seed-dev.php /tmp/artiz-fixtures
}

case "$1" in
	up)
		echo "Removing the dev containers and volumes..."
		compose down --volumes --remove-orphans

		echo "Building the dev image..."
		compose build nextcloud-pg

		echo "Starting the dev stack..."
		compose up --detach --no-build

		wait_for_ready
		seed_stack

		printf 'Dev artiz.home is available at http://127.0.0.1:%s\n' "$DEV_HTTP_PORT"
		printf 'Sign in as user_1 (administrator) or user_2 with the password from ARTIZ_DEV_USER_PASSWORD (default qwe).\n'
		;;
	seed)
		seed_stack
		;;
	stop)
		compose stop
		;;
	down)
		compose down --remove-orphans
		;;
	reset)
		compose down --volumes --remove-orphans
		;;
	logs)
		compose logs --follow
		;;
	status)
		compose ps
		;;
esac
