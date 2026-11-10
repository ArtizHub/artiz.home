#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$ROOT/.env.personal"
COMPOSE_FILE="$ROOT/compose.personal.yaml"

usage() {
	cat <<'EOF'
Usage: ./artiz-home.sh <up|stop|down|logs|status>

  up      Build and start artiz.home, the mail importer, and PostgreSQL
  stop    Stop containers and keep all data
  down    Remove containers and keep all data
  logs    Follow service logs
  status  Show service status
EOF
}

if [[ $# -ne 1 ]]; then
	usage >&2
	exit 2
fi

if [[ ! -f "$ENV_FILE" ]]; then
	echo "Missing .env.personal. Copy .env.personal.example, set unique passwords, and retry." >&2
	exit 1
fi

chmod 600 "$ENV_FILE"

if grep -q 'replace-with-' "$ENV_FILE"; then
	echo "Replace the example passwords in .env.personal before starting artiz.home." >&2
	exit 1
fi

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
	echo "Docker with the Compose plugin is required." >&2
	exit 1
fi

if [[ "$1" == "up" ]] && {
	[[ ! -f "$ROOT/3rdparty/autoload.php" ]] ||
	[[ ! -f "$ROOT/apps/photos/appinfo/info.xml" ]] ||
	[[ ! -f "$ROOT/apps/registration/appinfo/info.xml" ]] ||
	[[ ! -f "$ROOT/apps/admincockpit/appinfo/info.xml" ]]
}; then
	echo "Initializing the required source and app submodules..."
	git -C "$ROOT" submodule update --init 3rdparty apps/photos apps/registration apps/admincockpit
fi

if [[ "$1" == "up" ]] && [[ ! -f "$ROOT/../artiz.mail-importer/appinfo/info.xml" ]]; then
	echo "The mail importer checkout is missing. Place artiz.mail-importer next to artiz.home." >&2
	exit 1
fi

case "$1" in
	up)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" up --detach --build
		printf 'artiz.home and the mail importer are available at %s\n' "$(grep '^ARTIZ_HOME_URL=' "$ENV_FILE" | cut -d= -f2-)"
		;;
	stop)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" stop
		;;
	down)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" down
		;;
	logs)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" logs --follow
		;;
	status)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" ps
		;;
	*)
		usage >&2
		exit 2
		;;
esac
