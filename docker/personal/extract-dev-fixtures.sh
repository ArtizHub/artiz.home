#!/usr/bin/env bash
set -euo pipefail

# SPDX-FileCopyrightText: 2026 ArtizHub contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Extracts a development fixture from a real instance: the medi_cloud data of
# the account with the most measurements plus the report PDFs it refers to.
# The source volumes are only read; the database is copied into a throwaway
# volume so the running instance is never touched.
#
# The result lives in docker/personal/fixtures/ and is consumed by
# ./artiz-dev.sh seed. It contains personal medical data, so the directory is
# excluded from Git and from the image.

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
FIXTURES="$ROOT/docker/personal/fixtures"
SQL_FILE="$ROOT/docker/personal/extract-dev-fixtures.sql"
ALPINE_IMAGE="${ARTIZ_ALPINE_IMAGE:-alpine@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf}"
SOURCE_DB_VOLUME="${ARTIZ_FIXTURE_DB_VOLUME:-artiz-home-db}"
SOURCE_DATA_VOLUME="${ARTIZ_FIXTURE_DATA_VOLUME:-artiz-home-data}"
CONFIG_VOLUME="${ARTIZ_FIXTURE_CONFIG_VOLUME:-artiz-home-config}"
DEFAULT_FOLDER="Лабораторные анализы"

usage() {
	cat <<'EOF'
Usage: docker/personal/extract-dev-fixtures.sh

Reads the artiz-home-db, artiz-home-data and artiz-home-config volumes and
writes docker/personal/fixtures/snapshot.json plus the report PDFs to
docker/personal/fixtures/pdf/.

Environment:
  ARTIZ_FIXTURE_DB_VOLUME     Database volume (default artiz-home-db)
  ARTIZ_FIXTURE_DATA_VOLUME   Data volume (default artiz-home-data)
  ARTIZ_FIXTURE_CONFIG_VOLUME Config volume (default artiz-home-config)
  ARTIZ_PG_IMAGE              PostgreSQL image (default postgres:16-alpine)
EOF
}

if [[ $# -ne 0 ]]; then
	usage >&2
	exit 2
fi

for tool in docker awk sed; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "$tool is required." >&2
		exit 1
	fi
done

if ! docker volume inspect "$SOURCE_DB_VOLUME" >/dev/null 2>&1; then
	echo "The database volume $SOURCE_DB_VOLUME does not exist." >&2
	exit 1
fi
if ! docker volume inspect "$SOURCE_DATA_VOLUME" >/dev/null 2>&1; then
	echo "The data volume $SOURCE_DATA_VOLUME does not exist." >&2
	exit 1
fi

env_value() {
	awk -F= -v key="$1" '$1 == key { print substr($0, index($0, "=") + 1); exit }' \
		"$ROOT/.env.personal" 2>/dev/null || true
}

config_value() {
	local key="$1"
	local config_php="$2"

	printf '%s' "$config_php" \
		| sed -n "s/.*'$key'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
		| head -1
}

config_php=""
if docker volume inspect "$CONFIG_VOLUME" >/dev/null 2>&1; then
	config_php="$(docker run --rm -v "$CONFIG_VOLUME":/config:ro "$ALPINE_IMAGE" \
		cat /config/config.php 2>/dev/null || true)"
fi

db_name="$(config_value dbname "$config_php")"
db_user="$(config_value dbuser "$config_php")"
db_password="$(config_value dbpassword "$config_php")"
table_prefix="$(config_value dbtableprefix "$config_php")"

db_name="${db_name:-$(env_value POSTGRES_DB)}"
db_user="${db_user:-$(env_value POSTGRES_USER)}"
db_password="${db_password:-$(env_value POSTGRES_PASSWORD)}"
table_prefix="${table_prefix:-oc_}"

if [[ -z "$db_name" || -z "$db_user" || -z "$db_password" ]]; then
	echo "Could not read the database settings from $CONFIG_VOLUME or .env.personal." >&2
	exit 1
fi

pg_image="${ARTIZ_PG_IMAGE:-$(docker compose --env-file "$ROOT/.env.personal" \
	-f "$ROOT/compose.personal.yaml" config --images 2>/dev/null \
	| grep -m1 '^postgres:' || true)}"
pg_image="${pg_image:-postgres:16-alpine}"

project="artiz-fixtures-$$"
db_container="${project}-db"
db_volume="${project}-db"
workdir="$(mktemp -d)"

cleanup() {
	docker rm -f "$db_container" >/dev/null 2>&1 || true
	docker volume rm "$db_volume" >/dev/null 2>&1 || true
	rm -rf "$workdir"
}
trap cleanup EXIT

echo "Copying the database volume $SOURCE_DB_VOLUME..."
docker volume create "$db_volume" >/dev/null
docker run --rm \
	-v "$SOURCE_DB_VOLUME":/source:ro \
	-v "$db_volume":/target \
	"$ALPINE_IMAGE" sh -c 'cp -a /source/. /target/'

echo "Starting a temporary PostgreSQL container..."
docker run -d --name "$db_container" \
	-e POSTGRES_DB="$db_name" \
	-e POSTGRES_USER="$db_user" \
	-e POSTGRES_PASSWORD="$db_password" \
	--health-cmd "pg_isready -U $db_user -d $db_name" \
	--health-interval 2s \
	--health-timeout 3s \
	--health-retries 30 \
	-v "$db_volume":/var/lib/postgresql/data \
	"$pg_image" >/dev/null

for attempt in {1..120}; do
	health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
		"$db_container" 2>/dev/null || echo missing)"
	if [[ "$health" == "healthy" ]]; then
		break
	fi
	if [[ "$attempt" -eq 120 ]]; then
		echo "The temporary database did not become ready." >&2
		exit 1
	fi
	sleep 2
done

psql() {
	docker exec "$db_container" psql -U "$db_user" -d "$db_name" "$@"
}

schema="$(psql -tAc "SELECT table_schema FROM information_schema.tables \
	WHERE table_name = '${table_prefix}medi_files' \
	ORDER BY table_schema = 'public' LIMIT 1")"
schema="${schema:-public}"

source_user="$(psql -tAc "SELECT user_id FROM \"$schema\".${table_prefix}medi_measurements \
	GROUP BY user_id ORDER BY count(*) DESC LIMIT 1")"
if [[ -z "$source_user" ]]; then
	echo "No parsed measurements were found in the database." >&2
	exit 1
fi

source_folder="$(psql -tAc "SELECT configvalue FROM ${table_prefix}preferences \
	WHERE userid = '$source_user' AND appid = 'medi_cloud' AND configkey = 'source_folder'" \
	2>/dev/null || true)"
source_folder="${source_folder:-$DEFAULT_FOLDER}"

echo "Exporting the medi_cloud data of $source_user (schema $schema)..."
docker cp "$SQL_FILE" "$db_container":/extract-dev-fixtures.sql >/dev/null
mkdir -p "$FIXTURES/pdf"
rm -f "$FIXTURES/pdf"/*.pdf
psql -v ON_ERROR_STOP=1 -v schema="$schema" -v user_id="$source_user" \
	-tA -f /extract-dev-fixtures.sql | sed '/^SET$/d' > "$FIXTURES/snapshot.json"

if [[ ! -s "$FIXTURES/snapshot.json" ]]; then
	echo "The snapshot is empty." >&2
	exit 1
fi

psql -tAc "SELECT name FROM \"$schema\".${table_prefix}medi_files \
	WHERE user_id = '$source_user' AND measurement_count > 0 ORDER BY name" \
	> "$workdir/file-names.txt"

echo "Copying the report PDFs from $source_folder..."
docker run --rm -i \
	-v "$SOURCE_DATA_VOLUME":/source:ro \
	-v "$FIXTURES/pdf":/target \
	"$ALPINE_IMAGE" sh -c '
		source_dir="$1"
		missing=0
		while IFS= read -r name; do
			[ -n "$name" ] || continue
			if [ ! -f "$source_dir/$name" ]; then
				echo "Missing report PDF: $name" >&2
				missing=$((missing + 1))
				continue
			fi
			cp "$source_dir/$name" /target/
		done
		if [ "$missing" -gt 0 ]; then
			echo "Skipped $missing report PDF(s) that are no longer stored." >&2
		fi
	' sh "/source/$source_user/files/$source_folder" < "$workdir/file-names.txt"

chmod -R a+rX "$FIXTURES"

reports="$(find "$FIXTURES/pdf" -type f -name '*.pdf' | wc -l | tr -d ' ')"
size="$(du -sh "$FIXTURES" | awk '{print $1}')"
echo "Fixtures written to $FIXTURES ($reports PDFs, $size)."
echo "Run ./artiz-dev.sh up to reset the dev stack and load them."
