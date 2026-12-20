#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$ROOT/.env.personal"
COMPOSE_FILE="$ROOT/compose.personal.yaml"
# Helper image for volume archives; pinned like the service images.
ALPINE_IMAGE="${ARTIZ_ALPINE_IMAGE:-alpine@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf}"

usage() {
	cat <<'EOF'
Usage: ./artiz-home.sh <command> [argument]

  up                     Build and start artiz.home locally at http://127.0.0.1:8080
  up-tls [DOMAIN]        Publish artiz.home over HTTPS through the Caddy proxy
  up-lan [LAN_IP]        Publish artiz.home on LAN at http://artiz.home:80
  stop                   Stop containers and keep all data
  down                   Remove containers and keep all data
  logs                   Follow service logs
  status                 Show service status
  doctor [--notify]      Check the instance; exit 1 and optionally mail alerts
  mail-test EMAIL        Send a test message through the configured SMTP server
  backup [DIR]           Back up the database, config and data to DIR (default ./backups)
  upgrade [DIR]          Back up, rebuild, run occ upgrade and verify; DIR defaults to ./backups
  restore ARCHIVE        Replace the current database and volumes from ARCHIVE
  restore-verify ARCHIVE Restore ARCHIVE into temporary volumes and check the result

Environment:
  ARTIZ_BACKUP_KEEP      Number of backups to keep in DIR (default 7)
  ARTIZ_ALERT_EMAIL      Recipient for ./artiz-home.sh doctor --notify
  ARTIZ_HOME_IMAGE       Image to run; a registry reference such as
                         ghcr.io/artizhub/artiz-home:1.1.0 makes `upgrade`
                         pull the release instead of building it locally
EOF
}

if [[ $# -lt 1 || $# -gt 2 ]]; then
	usage >&2
	exit 2
fi

case "$1" in
	up|up-tls|up-lan|stop|down|logs|status|doctor|backup|upgrade|restore|restore-verify) ;;
	mail-test) [[ $# -eq 2 ]] || { usage >&2; exit 2; } ;;
	*) usage >&2; exit 2 ;;
esac

if [[ ! -f "$ENV_FILE" ]]; then
	echo "Missing .env.personal. Copy .env.personal.example, set unique passwords, and retry." >&2
	exit 1
fi

chmod 600 "$ENV_FILE"

if grep -q 'replace-with-' "$ENV_FILE"; then
	echo "Replace the example passwords in .env.personal before starting artiz.home." >&2
	exit 1
fi

parser_token="$(awk -F= '$1 == "ARTIZ_LAB_PARSER_TOKEN" { print substr($0, index($0, "=") + 1); exit }' "$ENV_FILE")"
if [[ ${#parser_token} -lt 16 ]]; then
	echo "Set ARTIZ_LAB_PARSER_TOKEN in .env.personal to a random secret of at least 16 characters." >&2
	echo "Generate one with: openssl rand -hex 32" >&2
	exit 1
fi

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
	echo "Docker with the Compose plugin is required." >&2
	exit 1
fi

if [[ "$1" == "up" || "$1" == "up-tls" || "$1" == "up-lan" ]] && {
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

if [[ "$1" == "up" || "$1" == "up-tls" || "$1" == "up-lan" ]] && [[ ! -f "$ROOT/../artiz.mail-importer/appinfo/info.xml" ]]; then
	echo "The mail importer checkout is missing. Place artiz.mail-importer next to artiz.home." >&2
	exit 1
fi

validate_ipv4() {
	local ip="$1"
	local octet
	local -a octets

	[[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
	IFS=. read -r -a octets <<< "$ip"
	for octet in "${octets[@]}"; do
		((10#$octet <= 255)) || return 1
	done
}

detect_lan_ip() {
	local interface
	local ip

	if command -v ipconfig >/dev/null 2>&1; then
		for interface in en0 en1; do
			ip="$(ipconfig getifaddr "$interface" 2>/dev/null || true)"
			if [[ -n "$ip" ]] && validate_ipv4 "$ip"; then
				printf '%s\n' "$ip"
				return
			fi
		done
	fi

	if command -v ip >/dev/null 2>&1; then
		ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") {print $(i + 1); exit}}')"
	elif command -v hostname >/dev/null 2>&1; then
		ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
	else
		ip=""
	fi

	if [[ -n "$ip" ]] && validate_ipv4 "$ip"; then
		printf '%s\n' "$ip"
		return
	fi

	echo "Could not detect the LAN IPv4 address. Pass it explicitly: ./artiz-home.sh up-lan <LAN_IP>" >&2
	return 1
}

check_lan_credentials() {
	local admin_password
	local database_password

	admin_password="$(awk -F= '$1 == "ARTIZ_ADMIN_PASSWORD" { print substr($0, index($0, "=") + 1); exit }' "$ENV_FILE")"
	database_password="$(awk -F= '$1 == "POSTGRES_PASSWORD" { print substr($0, index($0, "=") + 1); exit }' "$ENV_FILE")"

	if (( ${#admin_password} < 32 || ${#database_password} < 32 )) || [[ "$admin_password" == "$database_password" ]]; then
		echo "LAN deployment requires different admin and database passwords, each at least 32 characters." >&2
		echo "Generate strong values with: openssl rand -hex 32" >&2
		return 1
	fi
}

compose() {
	docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" --profile tls "$@"
}

env_value() {
	awk -F= -v key="$1" '$1 == key { print substr($0, index($0, "=") + 1); exit }' "$ENV_FILE"
}

database_config() {
	compose exec -T -u www-data nextcloud-pg php -r '
		$CONFIG = [];
		require "/opt/artiz/config/config.php";
		printf("%s\n%s\n%s\n", $CONFIG["dbname"], $CONFIG["dbuser"], $CONFIG["dbpassword"]);
	' 2>/dev/null
}

require_running_stack() {
	if ! compose ps --status running --services 2>/dev/null | grep -qx 'db'; then
		echo "The database container is not running. Start the stack with ./artiz-home.sh up first." >&2
		exit 1
	fi
}

sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | awk '{print $1}'
	else
		shasum -a 256 "$1" | awk '{print $1}'
	fi
}

write_checksums() {
	local workdir="$1"
	local file

	shift
	: > "$workdir/SHA256SUMS"
	for file in "$@"; do
		printf '%s  %s\n' "$(sha256_of "$workdir/$file")" "$file" >> "$workdir/SHA256SUMS"
	done
}

verify_checksums() {
	local workdir="$1"
	local expected file actual

	while read -r expected file; do
		[[ -n "$expected" && -n "$file" ]] || continue
		if [[ ! -f "$workdir/$file" ]]; then
			echo "Backup is incomplete: $file is missing." >&2
			return 1
		fi
		actual="$(sha256_of "$workdir/$file")"
		if [[ "$actual" != "$expected" ]]; then
			echo "Checksum mismatch for $file." >&2
			return 1
		fi
	done < "$workdir/SHA256SUMS"
}

create_backup() {
	local target_dir="$1"
	local timestamp archive db_name db_user db_password

	require_running_stack

	{
		read -r db_name
		read -r db_user
		read -r db_password
	} < <(database_config) || true
	if [[ -z "$db_name" || -z "$db_user" ]]; then
		db_name="$(env_value POSTGRES_DB)"
		db_user="$(env_value POSTGRES_USER)"
		db_password="$(env_value POSTGRES_PASSWORD)"
	fi

	timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
	mkdir -p "$target_dir"

	(
		workdir="$(mktemp -d)"
		trap 'rm -rf "$workdir"' EXIT

		echo "Dumping the database..."
		# --no-owner/--no-privileges keep the dump restorable into a fresh
		# cluster where only the application role exists.
		compose exec -T db pg_dump -U "$(env_value POSTGRES_USER)" \
			--clean --if-exists --no-owner --no-privileges "$db_name" \
			| gzip -9 > "$workdir/database.sql.gz"

		{
			printf 'DB_NAME=%q\n' "$db_name"
			printf 'DB_USER=%q\n' "$db_user"
			printf 'DB_PASSWORD=%q\n' "$db_password"
		} > "$workdir/database.env"
		chmod 600 "$workdir/database.env"

		echo "Archiving the config volume..."
		docker run --rm -v artiz-home-config:/source:ro -v "$workdir":/backup "$ALPINE_IMAGE" \
			tar -czf /backup/config.tar.gz -C /source .

		echo "Archiving the data volume..."
		docker run --rm -v artiz-home-data:/source:ro -v "$workdir":/backup "$ALPINE_IMAGE" \
			tar -czf /backup/data.tar.gz -C /source .

		cp "$ENV_FILE" "$workdir/env.personal"
		chmod 600 "$workdir/env.personal"

		compose exec -T -u www-data nextcloud-pg php occ -V 2>/dev/null \
			| grep -v -e 'PCNTL' -e 'pcntl_signal' > "$workdir/version.txt" || true

		write_checksums "$workdir" database.sql.gz database.env config.tar.gz data.tar.gz env.personal

		archive="$target_dir/artiz-home-$timestamp.tar.gz"
		tar -czf "$archive" -C "$workdir" .
		echo "Backup written to $archive"
	)

	prune_backups "$target_dir"
}

prune_backups() {
	local target_dir="$1"
	local keep="${ARTIZ_BACKUP_KEEP:-7}"
	local index=0 archive

	if [[ ! "$keep" =~ ^[0-9]+$ ]] || (( keep < 1 )); then
		echo "ARTIZ_BACKUP_KEEP must be a positive integer, got '$keep'." >&2
		return 1
	fi

	while IFS= read -r archive; do
		index=$((index + 1))
		if (( index > keep )); then
			rm -f "$archive"
			echo "Removed old backup $archive"
		fi
	done < <(ls -1t "$target_dir"/artiz-home-*.tar.gz 2>/dev/null || true)
}

verify_backup_archive() {
	local archive="$1"
	local required

	if [[ ! -f "$archive" ]]; then
		echo "Backup archive not found: $archive" >&2
		return 1
	fi

	(
		workdir="$(mktemp -d)"
		trap 'rm -rf "$workdir"' EXIT

		# Every check is explicit: this function is called from an `||`
		# context, where bash disables errexit inside the function body.
		gzip -t "$archive" || { echo "Backup archive is not a valid gzip stream." >&2; exit 1; }
		tar -xzf "$archive" -C "$workdir" || { echo "Backup archive could not be unpacked." >&2; exit 1; }

		for required in database.sql.gz database.env config.tar.gz data.tar.gz env.personal SHA256SUMS; do
			if [[ ! -f "$workdir/$required" ]]; then
				echo "Backup is incomplete: $required is missing." >&2
				exit 1
			fi
		done

		verify_checksums "$workdir" || exit 1
		gzip -t "$workdir/database.sql.gz" || { echo "Database dump is corrupt." >&2; exit 1; }
		tar -tzf "$workdir/config.tar.gz" > /dev/null || { echo "Config archive is corrupt." >&2; exit 1; }
		tar -tzf "$workdir/data.tar.gz" > /dev/null || { echo "Data archive is corrupt." >&2; exit 1; }
		echo "Backup integrity verified: $archive"
	)
}

restore_backup() {
	local archive="$1"

	verify_backup_archive "$archive" || return 1
	require_running_stack

	(
		workdir="$(mktemp -d)"
		stopped=0

		cleanup_restore() {
			if (( stopped )); then
				echo "Starting the application containers..."
				compose start nextcloud-pg cron >/dev/null 2>&1 || true
			fi
			rm -rf "$workdir"
		}
		trap cleanup_restore EXIT

		tar -xzf "$archive" -C "$workdir" || exit 1
		. "$workdir/database.env"
		escaped_password="${DB_PASSWORD//\'/\'\'}"

		echo "Stopping the application containers..."
		compose stop nextcloud-pg cron >/dev/null 2>&1 || true
		stopped=1

		echo "Preparing the database role $DB_USER..."
		role_exists="$(compose exec -T db psql -U "$(env_value POSTGRES_USER)" -d postgres \
			-tAc "SELECT 1 FROM pg_roles WHERE rolname = '$DB_USER'")"
		if [[ "$role_exists" != "1" ]]; then
			compose exec -T db psql -U "$(env_value POSTGRES_USER)" -d postgres -v ON_ERROR_STOP=1 \
				-c "CREATE ROLE \"$DB_USER\" LOGIN PASSWORD '$escaped_password'"
		fi

		echo "Recreating the database $DB_NAME..."
		compose exec -T db psql -U "$(env_value POSTGRES_USER)" -d postgres -v ON_ERROR_STOP=1 \
			-c "DROP DATABASE IF EXISTS \"$DB_NAME\" WITH (FORCE)"
		compose exec -T db psql -U "$(env_value POSTGRES_USER)" -d postgres -v ON_ERROR_STOP=1 \
			-c "CREATE DATABASE \"$DB_NAME\" OWNER \"$DB_USER\""

		echo "Restoring the database..."
		gunzip -c "$workdir/database.sql.gz" \
			| compose exec -T db psql -v ON_ERROR_STOP=1 -U "$DB_USER" -d "$DB_NAME" --quiet -o /dev/null

		echo "Restoring the config volume..."
		docker run --rm -v artiz-home-config:/target -v "$workdir":/backup "$ALPINE_IMAGE" \
			sh -c 'rm -rf /target/* /target/.[!.]* 2>/dev/null; tar -xzf /backup/config.tar.gz -C /target'

		echo "Restoring the data volume..."
		docker run --rm -v artiz-home-data:/target -v "$workdir":/backup "$ALPINE_IMAGE" \
			sh -c 'rm -rf /target/* /target/.[!.]* 2>/dev/null; tar -xzf /backup/data.tar.gz -C /target'

		echo "Restore finished. Run ./artiz-home.sh doctor to verify the instance."
	)
}

restore_verify() {
	local archive="$1"

	verify_backup_archive "$archive" || return 1

	(
		workdir="$(mktemp -d)"
		project="artiz-verify-$$"
		db_container="${project}-db"
		db_image="$(compose config --images 2>/dev/null | grep -m1 '^postgres:' || true)"
		db_image="${db_image:-postgres:16-alpine}"

		cleanup_verify() {
			docker rm -f "$db_container" >/dev/null 2>&1 || true
			docker volume rm "${project}-config" "${project}-data" "${project}-db" >/dev/null 2>&1 || true
			rm -rf "$workdir"
		}
		trap cleanup_verify EXIT

		tar -xzf "$archive" -C "$workdir" || exit 1
		. "$workdir/database.env"

		echo "Creating temporary volumes for $project..."
		docker volume create "${project}-config" >/dev/null
		docker volume create "${project}-data" >/dev/null
		docker volume create "${project}-db" >/dev/null

		echo "Restoring the config volume..."
		docker run --rm -v "${project}-config":/target -v "$workdir":/backup "$ALPINE_IMAGE" \
			tar -xzf /backup/config.tar.gz -C /target
		echo "Restoring the data volume..."
		docker run --rm -v "${project}-data":/target -v "$workdir":/backup "$ALPINE_IMAGE" \
			tar -xzf /backup/data.tar.gz -C /target

		echo "Starting a temporary database container..."
		docker run -d --name "$db_container" \
			-e POSTGRES_DB="$DB_NAME" \
			-e POSTGRES_USER="$DB_USER" \
			-e POSTGRES_PASSWORD="$DB_PASSWORD" \
			--health-cmd "pg_isready -U $DB_USER -d $DB_NAME" \
			--health-interval 2s \
			--health-timeout 3s \
			--health-retries 30 \
			-v "${project}-db":/var/lib/postgresql/data \
			"$db_image" >/dev/null

		# initdb starts a temporary server that answers pg_isready before the
		# real one is ready, so wait for the container health status instead.
		for attempt in {1..120}; do
			health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$db_container" 2>/dev/null || echo missing)"
			if [[ "$health" == "healthy" ]]; then
				break
			fi
			if [[ "$attempt" -eq 120 ]]; then
				echo "The temporary database did not become ready." >&2
				exit 1
			fi
			sleep 2
		done

		echo "Loading the database dump..."
		gunzip -c "$workdir/database.sql.gz" \
			| docker exec -i "$db_container" psql -v ON_ERROR_STOP=1 -U "$DB_USER" -d "$DB_NAME" --quiet -o /dev/null

		echo "Checking the restored database..."
		table_count="$(docker exec "$db_container" psql -U "$DB_USER" -d "$DB_NAME" \
			-tAc "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'")"
		user_count="$(docker exec "$db_container" psql -U "$DB_USER" -d "$DB_NAME" \
			-tAc 'SELECT count(*) FROM oc_users')"

		if [[ "${table_count:-0}" -lt 50 ]]; then
			echo "Restored database has only $table_count tables; expected a full Nextcloud schema." >&2
			exit 1
		fi
		echo "Restored database: $table_count tables, $user_count users."

		echo "Checking the restored data volume..."
		data_files="$(docker run --rm -v "${project}-data":/data "$ALPINE_IMAGE" sh -c 'find /data -type f | wc -l')"
		if [[ "${data_files:-0}" -lt 1 ]]; then
			echo "The restored data volume is empty." >&2
			exit 1
		fi
		echo "Restored data volume: $data_files files."

		echo "Restore verification succeeded for $archive."
	)
}

upgrade_stack() {
	local backup_dir="$1"
	local archive attempt container_id bind domain

	require_running_stack

	echo "== 1/6 backup =="
	create_backup "$backup_dir"
	archive="$(ls -1t "$backup_dir"/artiz-home-*.tar.gz 2>/dev/null | head -1)"
	if [[ -z "$archive" ]]; then
		echo "The backup archive was not found; aborting the upgrade." >&2
		return 1
	fi
	echo "Rollback point: $archive"

	# Keep the current publication mode: recreate the container with the same
	# host binding and TLS settings it runs with now.
	container_id="$(compose ps -q nextcloud-pg 2>/dev/null || true)"
	if [[ -n "$container_id" ]]; then
		bind="$(docker port "$container_id" 80 2>/dev/null | head -1 || true)"
		if [[ -n "$bind" ]]; then
			export ARTIZ_HOME_BIND_ADDRESS="${bind%:*}"
			export ARTIZ_HOME_HTTP_PORT="${bind##*:}"
		fi
	fi
	if compose ps --status running --services 2>/dev/null | grep -qx 'proxy'; then
		export ARTIZ_HOME_TLS=1
		domain="$(compose exec -T -u www-data nextcloud-pg php occ --no-warnings config:system:get overwritehost 2>/dev/null || true)"
		if [[ -n "$domain" ]]; then
			export ARTIZ_HOME_DOMAIN="$domain"
			export ARTIZ_HOME_TRUSTED_DOMAIN="$domain"
			export ARTIZ_HOME_URL="https://$domain"
		fi
	fi

	echo "== 2/6 maintenance mode =="
	compose exec -T -u www-data nextcloud-pg php occ maintenance:mode --on

	echo "== 3/6 preparing images =="
	image="${ARTIZ_HOME_IMAGE:-$(env_value ARTIZ_HOME_IMAGE)}"
	if [[ "$image" == */* ]]; then
		# A registry reference means releases are pulled, not built locally.
		compose pull nextcloud-pg cron
	else
		compose build
	fi

	echo "== 4/6 recreating containers =="
	if [[ "${ARTIZ_HOME_TLS:-0}" = "1" ]]; then
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" --profile tls up --detach --no-build
	else
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" up --detach --no-build
	fi

	for attempt in {1..60}; do
		if compose exec -T -u www-data nextcloud-pg php occ status >/dev/null 2>&1; then
			break
		fi
		if [[ "$attempt" -eq 60 ]]; then
			echo "The application container did not become ready; the instance stays in maintenance mode." >&2
			echo "Inspect the logs, then roll back with: ./artiz-home.sh restore $archive" >&2
			return 1
		fi
		sleep 5
	done

	# occ upgrade refuses to run while maintenance mode is already on: it
	# enables and disables the mode itself around the database migration.
	echo "== 5/6 upgrading the database =="
	compose exec -T -u www-data nextcloud-pg php occ maintenance:mode --off
	if ! compose exec -T -u www-data nextcloud-pg php occ upgrade; then
		echo "occ upgrade failed; the instance stays in maintenance mode." >&2
		echo "Inspect the logs, then roll back with: ./artiz-home.sh restore $archive" >&2
		return 1
	fi

	echo "== 6/6 verifying the instance =="
	for attempt in {1..60}; do
		if compose exec -T nextcloud-pg /usr/local/bin/artiz-home-healthcheck >/dev/null 2>&1; then
			break
		fi
		if [[ "$attempt" -eq 60 ]]; then
			echo "The instance does not answer status.php after the upgrade." >&2
			echo "Inspect the logs, then roll back with: ./artiz-home.sh restore $archive" >&2
			return 1
		fi
		sleep 5
	done

	echo "Upgrade finished. Run ./artiz-home.sh doctor to verify the instance."
}

case "$1" in
	up)
		export ARTIZ_HOME_TLS=0
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" up --detach --build
		printf 'artiz.home and the mail importer are available at %s\n' "$(grep '^ARTIZ_HOME_URL=' "$ENV_FILE" | cut -d= -f2-)"
		;;
	up-tls)
		domain="${2:-$(grep '^ARTIZ_HOME_DOMAIN=' "$ENV_FILE" | cut -d= -f2-)}"
		if [[ -z "$domain" ]]; then
			echo "Set ARTIZ_HOME_DOMAIN in .env.personal or pass a domain: ./artiz-home.sh up-tls home.example.org" >&2
			exit 1
		fi
		if [[ ! "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
			echo "Invalid domain name: $domain" >&2
			exit 2
		fi

		caddy_config="$(grep '^ARTIZ_HOME_CADDY_CONFIG=' "$ENV_FILE" | cut -d= -f2-)"
		caddy_config="${caddy_config:-Caddyfile}"
		acme_email="$(grep '^ARTIZ_HOME_ACME_EMAIL=' "$ENV_FILE" | cut -d= -f2-)"
		if [[ "$caddy_config" != "Caddyfile.internal" && -z "$acme_email" ]]; then
			echo "Set ARTIZ_HOME_ACME_EMAIL in .env.personal to obtain public certificates." >&2
			echo "For a local test with Caddy's own CA set ARTIZ_HOME_CADDY_CONFIG=Caddyfile.internal." >&2
			exit 1
		fi

		export ARTIZ_HOME_TLS=1
		export ARTIZ_HOME_DOMAIN="$domain"
		export ARTIZ_HOME_CADDY_CONFIG="$caddy_config"
		export ARTIZ_HOME_TRUSTED_DOMAIN="$domain"
		export ARTIZ_HOME_URL="https://$domain"

		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" --profile tls up --detach --build
		printf 'artiz.home is available at https://%s\n' "$domain"
		printf 'Ports 80 and 443 must be reachable from the internet for certificate issuance.\n'
		;;
	up-lan)
		lan_ip="${2:-$(detect_lan_ip)}"
		if ! validate_ipv4 "$lan_ip"; then
			echo "Invalid LAN IPv4 address: $lan_ip" >&2
			exit 2
		fi
		check_lan_credentials

		export ARTIZ_HOME_TLS=0
		export ARTIZ_HOME_BIND_ADDRESS="$lan_ip"
		export ARTIZ_HOME_HTTP_PORT=80
		export ARTIZ_HOME_TRUSTED_DOMAIN=artiz.home
		export ARTIZ_HOME_URL=http://artiz.home

		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" up --detach --build

		for attempt in {1..60}; do
			if docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" exec -T nextcloud-pg \
				test -f /opt/artiz/config/.artiz-home-ready; then
				break
			fi
			if [[ "$attempt" -eq 60 ]]; then
				echo "artiz.home did not finish starting; inspect logs with ./artiz-home.sh logs." >&2
				exit 1
			fi
			sleep 2
		done

		trusted_domains="$(docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" exec -T -u www-data nextcloud-pg \
			php occ --no-warnings config:system:get trusted_domains --output=json)"
		for domain in artiz.home "$lan_ip"; do
			domain_index="$(printf '%s' "$trusted_domains" | docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" exec -T nextcloud-pg \
				php -r '$domains = json_decode(stream_get_contents(STDIN), true, 512, JSON_THROW_ON_ERROR); $wanted = $argv[1]; foreach ($domains as $index => $domain) { if ($domain === $wanted) { echo "existing"; exit; } } $index = 0; while (array_key_exists($index, $domains)) { $index++; } echo $index;' "$domain")"
			if [[ "$domain_index" != "existing" ]]; then
				docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" exec -T -u www-data nextcloud-pg \
					php occ --no-warnings config:system:set trusted_domains "$domain_index" --value="$domain"
				trusted_domains="$(docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" exec -T -u www-data nextcloud-pg \
					php occ --no-warnings config:system:get trusted_domains --output=json)"
			fi
		done
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" exec -T -u www-data nextcloud-pg \
			php occ --no-warnings config:system:set overwrite.cli.url --value=http://artiz.home

		printf 'artiz.home is available on this host at http://%s/ and http://artiz.home/\n' "$lan_ip"
		printf 'Configure your router local DNS: artiz.home -> %s (reserve this IP in DHCP).\n' "$lan_ip"
		printf 'If the router has no local DNS, add this mapping to each client hosts file: %s artiz.home\n' "$lan_ip"
		printf 'This publishes HTTP port 80 to the LAN without TLS; use only on a trusted network.\n'
		;;
	stop)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" --profile tls stop
		;;
	down)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" --profile tls down
		;;
	logs)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" --profile tls logs --follow
		;;
	status)
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" --profile tls ps
		;;
	doctor)
		if [[ -n "${2:-}" && "${2:-}" != "--notify" ]]; then
			echo "Usage: ./artiz-home.sh doctor [--notify]" >&2
			exit 2
		fi

		alerts=""
		add_alert() {
			alerts="${alerts}${alerts:+
}- $1"
		}

		send_alerts() {
			local recipient="$1"
			local body="$2"

			if [[ -z "$recipient" ]]; then
				echo "ARTIZ_ALERT_EMAIL is not set; the alert was not mailed." >&2
				return 1
			fi

			compose exec -T -u www-data nextcloud-pg php -r '
				define("OC_CONSOLE", 1);
				require "/opt/artiz/.cloud/lib/base.php";
				$recipient = $argv[1];
				$body = $argv[2];
				$mailer = \OCP\Server::get(\OCP\Mail\IMailer::class);
				if (!$mailer->validateMailAddress($recipient)) {
					fwrite(STDERR, "Invalid alert address.\n");
					exit(1);
				}
				$config = \OCP\Server::get(\OCP\IConfig::class);
				$from = $config->getSystemValueString("mail_from_address", "no-reply")
					. "@" . $config->getSystemValueString("mail_domain", "localhost");
				$message = $mailer->createMessage();
				$message->setTo([$recipient => $recipient]);
				$message->setFrom([$from => $config->getSystemValueString("theme", "artiz.home")]);
				$message->setSubject("artiz.home alerts");
				$message->setPlainBody($body);
				$mailer->send($message);
				echo "Alert message sent to $recipient.\n";
			' "$recipient" "$body"
		}

		# occ prints PCNTL notices on stdout in this image; drop them from reports.
		occ_report() {
			compose exec -T -u www-data nextcloud-pg php occ "$@" 2>/dev/null \
				| grep -v -e 'The process control (PCNTL) extensions are required' \
					-e "Additionally the function 'pcntl_signal'" || true
		}

		echo "== containers =="
		compose ps

		echo
		echo "== image and server versions =="
		occ_report -V || echo "nextcloud: not reachable"
		compose exec -T nextcloud-pg sh -c 'php -r "echo \"php \", PHP_VERSION, PHP_EOL;"' 2>/dev/null \
			|| echo "php: not reachable"
		compose exec -T db postgres --version 2>/dev/null || echo "postgres: not reachable"

		echo
		echo "== enabled apps =="
		occ_report app:list --enabled | sed -n '1,25p'

		echo
		echo "== submodule releases =="
		if ! "$ROOT/scripts/submodules.sh" check; then
			add_alert "one or more app submodules are not pinned to a compatible release tag"
		fi

		echo
		echo "== background jobs =="
		occ_report background-job:list | sed -n '1,12p'
		compose exec -T cron sh -c 'test -f /opt/artiz/config/.artiz-home-ready && echo "cron: ready marker present" || echo "cron: waiting for ready marker"' 2>/dev/null \
			|| echo "cron: not running"

		echo
		echo "== disk usage =="
		docker system df 2>/dev/null | sed -n '1,5p'
		compose exec -T db sh -c 'df -h /var/lib/postgresql/data' 2>/dev/null | tail -2 \
			|| echo "database volume: not reachable"
		compose exec -T nextcloud-pg sh -c 'df -h /opt/artiz/data' 2>/dev/null | tail -2 \
			|| echo "data volume: not reachable"

		echo
		echo "== permissions =="
		compose exec -T nextcloud-pg sh -c '
			owner="$(stat -c "%U" /opt/artiz/config)"
			echo "config owner: $owner"
			owner="$(stat -c "%U" /opt/artiz/data)"
			echo "data owner: $owner"
		' 2>/dev/null || echo "permission check unavailable"

		echo
		echo "== setup checks =="
		occ_report setupchecks | tail -25

		echo
		echo "== recent errors =="
		compose exec -T -u www-data nextcloud-pg sh -c \
			'tail -n 200 /opt/artiz/data/log/artiz.log 2>/dev/null | grep -c "\"level\":3" || true' 2>/dev/null \
			| sed 's/^/error entries in the last 200 log lines: /' || echo "log unavailable"

		running_services="$(compose ps --status running --services 2>/dev/null || true)"
		for service in nextcloud-pg cron db lab-parser; do
			if ! printf '%s\n' "$running_services" | grep -qx "$service"; then
				add_alert "service $service is not running"
			fi
		done

		for container in $(compose ps -q 2>/dev/null || true); do
			name="$(docker inspect --format '{{.Name}}' "$container" 2>/dev/null | sed 's|^/||' || true)"
			health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$container" 2>/dev/null || echo unknown)"
			restarting="$(docker inspect --format '{{.State.Restarting}}' "$container" 2>/dev/null || echo false)"
			if [[ "$health" == "unhealthy" ]]; then
				add_alert "container $name is unhealthy"
			fi
			if [[ "$restarting" == "true" ]]; then
				add_alert "container $name keeps restarting"
			fi
		done

		if printf '%s\n' "$running_services" | grep -qx 'cron'; then
			if ! compose exec -T cron /usr/local/bin/artiz-home-cron-healthcheck >/dev/null 2>&1; then
				add_alert "the cron heartbeat is stale; background jobs may be stalled"
			fi
		fi

		for service in nextcloud-pg db; do
			percent="$(compose exec -T "$service" sh -c "df -P / | awk 'NR==2 {gsub(/%/, \"\", \$5); print \$5}'" 2>/dev/null || true)"
			if [[ "$percent" =~ ^[0-9]+$ ]] && (( percent >= 90 )); then
				add_alert "the $service volume is ${percent}% full"
			fi
		done

		host_percent="$(df -P "$ROOT" 2>/dev/null | awk 'NR==2 {gsub(/%/, "", $5); print $5}' || true)"
		if [[ "$host_percent" =~ ^[0-9]+$ ]] && (( host_percent >= 90 )); then
			add_alert "the host filesystem is ${host_percent}% full; Docker may become read-only"
		fi

		echo
		echo "== alerts =="
		if [[ -z "$alerts" ]]; then
			echo "no alerts"
			exit 0
		fi

		printf '%s\n' "$alerts"

		if [[ "${2:-}" == "--notify" ]]; then
			send_alerts "$(env_value ARTIZ_ALERT_EMAIL)" "$alerts" \
				|| echo "Could not send the alert message." >&2
		fi

		exit 1
		;;
	backup)
		create_backup "${2:-$ROOT/backups}"
		;;
	upgrade)
		upgrade_stack "${2:-$ROOT/backups}"
		;;
	restore)
		if [[ -z "${2:-}" ]]; then
			echo "Usage: ./artiz-home.sh restore <archive.tar.gz>" >&2
			exit 2
		fi
		restore_backup "$2"
		;;
	restore-verify)
		if [[ -z "${2:-}" ]]; then
			echo "Usage: ./artiz-home.sh restore-verify <archive.tar.gz>" >&2
			exit 2
		fi
		restore_verify "$2"
		;;
	mail-test)
		recipient="${2:-}"
		if [[ -z "$recipient" ]]; then
			echo "Usage: ./artiz-home.sh mail-test <email>" >&2
			exit 2
		fi
		docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" exec -T -u www-data nextcloud-pg \
			php -r '
				define("OC_CONSOLE", 1);
				require "/opt/artiz/.cloud/lib/base.php";
				$recipient = $argv[1];
				$mailer = \OCP\Server::get(\OCP\Mail\IMailer::class);
				if (!$mailer->validateMailAddress($recipient)) {
					fwrite(STDERR, "Invalid email address.\n");
					exit(1);
				}
				$config = \OCP\Server::get(\OCP\IConfig::class);
				$from = $config->getSystemValueString("mail_from_address", "no-reply")
					. "@" . $config->getSystemValueString("mail_domain", "localhost");
				$message = $mailer->createMessage();
				$message->setTo([$recipient => $recipient]);
				$message->setFrom([$from => $config->getSystemValueString("theme", "artiz.home")]);
				$message->setSubject("artiz.home test message");
				$message->setPlainBody("This is a test message from artiz.home.");
				$mailer->send($message);
				echo "Test message sent to $recipient.\n";
			' "$recipient"
		;;
	*)
		usage >&2
		exit 2
		;;
esac
