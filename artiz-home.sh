#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$ROOT/.env.personal"
COMPOSE_FILE="$ROOT/compose.personal.yaml"

usage() {
	cat <<'EOF'
Usage: ./artiz-home.sh <up|up-tls|up-lan|stop|down|logs|status|mail-test> [DOMAIN|LAN_IP|EMAIL]

  up        Build and start artiz.home locally at http://127.0.0.1:8080
  up-tls    Publish artiz.home over HTTPS through the Caddy reverse proxy
            DOMAIN overrides ARTIZ_HOME_DOMAIN from .env.personal
  up-lan    Publish artiz.home on LAN at http://artiz.home:80
            Optional LAN_IP overrides automatic IP detection
  stop      Stop containers and keep all data
  down      Remove containers and keep all data
  logs      Follow service logs
  status    Show service status
  doctor    Check versions, disk space, permissions, cron and recent errors
  mail-test Send a test message to EMAIL through the configured SMTP server
EOF
}

if [[ $# -lt 1 || $# -gt 2 || ( $# -eq 2 && "$1" != "up-lan" && "$1" != "up-tls" && "$1" != "mail-test" ) ]]; then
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
	[[ ! -f "$ROOT/apps/registration/appinfo/info.xml" ]] ||
	[[ ! -f "$ROOT/apps/admincockpit/appinfo/info.xml" ]] ||
	[[ ! -f "$ROOT/apps/lab_results/appinfo/info.xml" ]]
}; then
	echo "Initializing the required source and app submodules..."
	git -C "$ROOT" submodule update --init 3rdparty apps/circles apps/groupfolders apps/photos apps/registration apps/admincockpit apps/lab_results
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
				test -f /var/www/html/config/.artiz-home-ready; then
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
		compose() {
			docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" --profile tls "$@"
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
		echo "== background jobs =="
		occ_report background-job:list | sed -n '1,12p'
		compose exec -T cron sh -c 'test -f /var/www/html/config/.artiz-home-ready && echo "cron: ready marker present" || echo "cron: waiting for ready marker"' 2>/dev/null \
			|| echo "cron: not running"

		echo
		echo "== disk usage =="
		docker system df 2>/dev/null | sed -n '1,5p'
		compose exec -T db sh -c 'df -h /var/lib/postgresql/data' 2>/dev/null | tail -2 \
			|| echo "database volume: not reachable"
		compose exec -T nextcloud-pg sh -c 'df -h /var/www/html/data' 2>/dev/null | tail -2 \
			|| echo "data volume: not reachable"

		echo
		echo "== permissions =="
		compose exec -T nextcloud-pg sh -c '
			owner="$(stat -c "%U" /var/www/html/config)"
			echo "config owner: $owner"
			owner="$(stat -c "%U" /var/www/html/data)"
			echo "data owner: $owner"
		' 2>/dev/null || echo "permission check unavailable"

		echo
		echo "== setup checks =="
		occ_report setupchecks | tail -25

		echo
		echo "== recent errors =="
		compose exec -T -u www-data nextcloud-pg sh -c \
			'tail -n 200 /var/www/html/data/nextcloud.log 2>/dev/null | grep -c "\"level\":3" || true' 2>/dev/null \
			| sed 's/^/error entries in the last 200 log lines: /' || echo "log unavailable"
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
				require "/var/www/html/lib/base.php";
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
