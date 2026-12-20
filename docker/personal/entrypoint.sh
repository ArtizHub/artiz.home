#!/bin/sh
set -eu

cd /opt/artiz/.cloud

if [ ! -f 3rdparty/autoload.php ]; then
	echo "The 3rdparty submodule is missing. Run: git submodule update --init 3rdparty" >&2
	exit 1
fi
if [ ! -f apps/circles/appinfo/info.xml ]; then
	echo "The Teams app submodule is missing. Run: git submodule update --init apps/circles" >&2
	exit 1
fi
if [ ! -f apps/groupfolders/appinfo/info.xml ]; then
	echo "The Group folders app submodule is missing. Run: git submodule update --init apps/groupfolders" >&2
	exit 1
fi
if [ ! -f apps/mail_importer/appinfo/info.xml ]; then
	echo "The mail importer checkout is missing. Place artiz.mail-importer next to artiz.home." >&2
	exit 1
fi
if [ ! -f apps/medi_cloud/appinfo/info.xml ]; then
	echo "The medi_cloud app is missing from apps/medi_cloud." >&2
	exit 1
fi

mkdir -p /opt/artiz/config /opt/artiz/data/log
chown www-data:www-data /opt/artiz/config /opt/artiz/data /opt/artiz/data/log
if [ ! -f /opt/artiz/config/config.php ]; then
	cp -a /usr/local/share/artiz-home/config/. /opt/artiz/config/
	chown -R www-data:www-data /opt/artiz/config

	runuser -u www-data -- php occ maintenance:install \
		--database=pgsql \
		--database-host="${POSTGRES_HOST:-db}" \
		--database-name="${POSTGRES_DB:?POSTGRES_DB is required}" \
		--database-user="${POSTGRES_USER:?POSTGRES_USER is required}" \
		--database-pass="${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}" \
		--admin-user="${ARTIZ_ADMIN_USER:?ARTIZ_ADMIN_USER is required}" \
		--admin-pass="${ARTIZ_ADMIN_PASSWORD:?ARTIZ_ADMIN_PASSWORD is required}" \
		--data-dir=/opt/artiz/data

	runuser -u www-data -- php occ config:system:set trusted_domains 0 \
		--value="${ARTIZ_HOME_TRUSTED_DOMAIN:-127.0.0.1:8080}"
	runuser -u www-data -- php occ config:system:set overwrite.cli.url \
		--value="${ARTIZ_HOME_URL:-http://127.0.0.1:8080}"
	runuser -u www-data -- php occ theming:config name \
		"${ARTIZ_HOME_NAME:-artiz.home}"
	runuser -u www-data -- php occ theming:config productName \
		"${ARTIZ_HOME_NAME:-artiz.home}"
else
	# Instances created before the move kept the data directory inside the old
	# webroot. The volume is the same, only its mount point changed, but occ
	# refuses to start until config.php points at an existing directory, so the
	# migration runs on the bootstrap alone. Local storage ids embed the data
	# directory path and must follow it, otherwise files become unreachable.
	runuser -u www-data -- php -r '
		define("OC_CONSOLE", 1);
		require "/opt/artiz/.cloud/lib/base.php";
		$config = \OCP\Server::get(\OCP\IConfig::class);
		$previous = rtrim($config->getSystemValueString("datadirectory", ""), "/");
		if ($previous === "" || $previous === "/opt/artiz/data") {
			exit(0);
		}
		$config->setSystemValue("datadirectory", "/opt/artiz/data");
		$db = \OCP\Server::get(\OCP\IDBConnection::class);
		$qb = $db->getQueryBuilder();
		$id = $qb->getColumnName("id");
		$qb->update("storages")
			->set("id", $qb->createFunction(
				"replace(" . $id . ", " . $qb->createNamedParameter("local::" . $previous)
				. ", " . $qb->createNamedParameter("local::/opt/artiz/data") . ")"
			))
			->where($qb->expr()->like("id", $qb->createNamedParameter("local::" . $previous . "%")));
		$qb->executeStatement();
		fwrite(STDERR, "datadirectory: $previous -> /opt/artiz/data\n");
	'
fi

runuser -u www-data -- php occ config:system:set logfile \
	--value=/opt/artiz/data/log/artiz.log

if [ "${ARTIZ_HOME_TLS:-0}" = "1" ]; then
	if [ -z "${ARTIZ_HOME_DOMAIN:-}" ]; then
		echo "ARTIZ_HOME_DOMAIN is required for the TLS setup." >&2
		exit 1
	fi
	runuser -u www-data -- php occ config:system:set overwritehost \
		--value="$ARTIZ_HOME_DOMAIN"
	runuser -u www-data -- php occ config:system:set overwriteprotocol \
		--value=https
	runuser -u www-data -- php occ config:system:set overwrite.cli.url \
		--value="https://$ARTIZ_HOME_DOMAIN"
	runuser -u www-data -- php occ config:system:set forwarded_for_headers 0 \
		--value=HTTP_X_FORWARDED_FOR
	runuser -u www-data -- php occ config:system:set trusted_proxies 0 \
		--value="${ARTIZ_HOME_PROXY_NETWORK:-172.31.240.0/24}"

	existing_domains="$(runuser -u www-data -- php occ --no-warnings config:system:get trusted_domains --output=json 2>/dev/null || printf '[]')"
	domain_index="$(printf '%s' "$existing_domains" | runuser -u www-data -- php -r '
		$domains = json_decode(stream_get_contents(STDIN), true);
		if (!is_array($domains)) {
			$domains = [];
		}
		$wanted = getenv("ARTIZ_HOME_DOMAIN");
		foreach ($domains as $domain) {
			if ($domain === $wanted) {
				echo "existing";
				exit;
			}
		}
		$index = 0;
		while (array_key_exists($index, $domains)) {
			$index++;
		}
		echo $index;
	')"
	if [ "$domain_index" != "existing" ]; then
		runuser -u www-data -- php occ config:system:set trusted_domains "$domain_index" \
			--value="$ARTIZ_HOME_DOMAIN"
	fi
else
	runuser -u www-data -- php occ config:system:delete overwritehost >/dev/null 2>&1 || true
	runuser -u www-data -- php occ config:system:delete overwriteprotocol >/dev/null 2>&1 || true
	runuser -u www-data -- php occ config:system:delete forwarded_for_headers >/dev/null 2>&1 || true
	runuser -u www-data -- php occ config:system:delete trusted_proxies >/dev/null 2>&1 || true
fi

runuser -u www-data -- php occ app:disable \
	dashboard weather_status files_reminders user_status contactsinteraction \
	systemtags webhook_listeners federation sharebymail
# Federated file sharing is not offered: the instance neither sends nor accepts
# server-to-server shares, and the lookup server is off. The federatedfilesharing
# app itself stays enabled because files_sharing loads its share provider class
# for every share type.
runuser -u www-data -- php occ config:app:set files_sharing outgoing_server2server_share_enabled --value=no
runuser -u www-data -- php occ config:app:set files_sharing incoming_server2server_share_enabled --value=no
runuser -u www-data -- php occ config:app:set files_sharing outgoing_server2server_group_share_enabled --value=no
runuser -u www-data -- php occ config:app:set files_sharing incoming_server2server_group_share_enabled --value=no
runuser -u www-data -- php occ config:app:set files_sharing lookupServerEnabled --value=no
runuser -u www-data -- php occ config:app:set files_sharing lookupServerUploadEnabled --value=no
runuser -u www-data -- php occ config:system:set appstoreenabled \
	--type=boolean --value=false
runuser -u www-data -- php occ config:app:set core appstore_link_shown \
	--type=boolean --value=false
runuser -u www-data -- php occ config:system:set defaultapp --value=files

# The administration overview reports releases from the container registry.
# ARTIZ_HOME_REGISTRY_WEB overrides the release page link; when it is empty the
# link is derived from the image reference.
registry_image="${ARTIZ_HOME_REGISTRY_IMAGE:-ghcr.io/artizhub/artiz-home}"
registry_web="${ARTIZ_HOME_REGISTRY_WEB:-}"
if [ -z "$registry_web" ]; then
	case "$registry_image" in
		ghcr.io/*/*)
			registry_owner="${registry_image#ghcr.io/}"
			registry_owner="${registry_owner%%/*}"
			registry_name="${registry_image##*/}"
			registry_web="https://github.com/$registry_owner/pkgs/container/$registry_name"
			;;
	esac
fi
runuser -u www-data -- php occ config:system:set updater.registry.image \
	--value="$registry_image"
if [ -n "$registry_web" ]; then
	runuser -u www-data -- php occ config:system:set updater.registry.web \
		--value="$registry_web"
else
	runuser -u www-data -- php occ config:system:delete updater.registry.web >/dev/null 2>&1 || true
fi

# The interface defaults to Russian. Users keep the language selector in the
# personal settings, so a saved choice still wins over these values.
runuser -u www-data -- php occ config:system:set default_language --value=ru
runuser -u www-data -- php occ config:system:set default_locale --value=ru_RU
# Switch the administrator once; the marker keeps a later personal choice from
# being overwritten on every restart.
if [ ! -f /opt/artiz/config/.artiz-home-language-ru ]; then
	runuser -u www-data -- php occ user:setting \
		"${ARTIZ_ADMIN_USER:?ARTIZ_ADMIN_USER is required}" core lang ru
	runuser -u www-data -- php occ user:setting \
		"${ARTIZ_ADMIN_USER:?ARTIZ_ADMIN_USER is required}" core locale ru_RU
	touch /opt/artiz/config/.artiz-home-language-ru
fi

# Account and session hardening for an internet-facing instance.
runuser -u www-data -- php occ config:system:set session_lifetime \
	--type=integer --value="${ARTIZ_SESSION_LIFETIME:-86400}"
runuser -u www-data -- php occ config:system:set session_keepalive --type=boolean --value=false
runuser -u www-data -- php occ config:system:set auth.bruteforce.protection.enabled \
	--type=boolean --value=true
runuser -u www-data -- php occ config:system:set auth.bruteforce.max-attempts \
	--type=integer --value="${ARTIZ_BRUTEFORCE_MAX_ATTEMPTS:-10}"
runuser -u www-data -- php occ config:system:set auth.storeCryptedPassword \
	--type=boolean --value=true
if [ "${ARTIZ_ALLOW_PASSWORD_RESET:-0}" != "1" ]; then
	runuser -u www-data -- php occ config:system:set lost_password_link --value=disabled
else
	runuser -u www-data -- php occ config:system:delete lost_password_link >/dev/null 2>&1 || true
fi

if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'mail_importer:'; then
	runuser -u www-data -- php occ app:enable mail_importer
fi
if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'medi_cloud:'; then
	runuser -u www-data -- php occ app:enable medi_cloud
fi
if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'admincockpit:'; then
	runuser -u www-data -- php occ app:enable admincockpit
fi
# Self-registration is not part of this deployment. The app is not shipped in
# the image; disabling it also keeps an existing instance from loading a
# leftover copy. simpleSignUpLink.shown hides the upstream signup link.
runuser -u www-data -- php occ app:disable registration >/dev/null 2>&1 || true
runuser -u www-data -- php occ config:system:set simpleSignUpLink.shown \
	--type=boolean --value=false
if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'photos:'; then
	runuser -u www-data -- php occ app:enable photos
fi
if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'circles:'; then
	runuser -u www-data -- php occ app:enable circles
fi
if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'groupfolders:'; then
	runuser -u www-data -- php occ app:enable groupfolders
fi
runuser -u www-data -- php occ config:system:set artiz_lab_parser_url \
	--value="${ARTIZ_LAB_PARSER_URL:-http://lab-parser:8000}"
runuser -u www-data -- php occ config:system:set artiz_lab_parser_token \
	--value="${ARTIZ_LAB_PARSER_TOKEN:?ARTIZ_LAB_PARSER_TOKEN is required}"

if [ -n "${ARTIZ_SMTP_HOST:-}" ]; then
	runuser -u www-data -- php occ config:system:set mail_smtpmode --value=smtp
	runuser -u www-data -- php occ config:system:set mail_smtphost --value="$ARTIZ_SMTP_HOST"
	runuser -u www-data -- php occ config:system:set mail_smtpport \
		--type=integer --value="${ARTIZ_SMTP_PORT:-587}"
	runuser -u www-data -- php occ config:system:set mail_smtpsecure \
		--value="${ARTIZ_SMTP_SECURE:-tls}"
	runuser -u www-data -- php occ config:system:set mail_smtpauth --type=boolean --value=true
	runuser -u www-data -- php occ config:system:set mail_smtpname --value="$ARTIZ_SMTP_USER"
	runuser -u www-data -- php occ config:system:set mail_smtppassword --value="$ARTIZ_SMTP_PASSWORD"
	runuser -u www-data -- php occ config:system:set mail_from_address \
		--value="${ARTIZ_SMTP_FROM_ADDRESS:-no-reply}"
	runuser -u www-data -- php occ config:system:set mail_domain \
		--value="${ARTIZ_SMTP_FROM_DOMAIN:-${ARTIZ_HOME_DOMAIN:-localhost}}"
fi

# Example contacts are disabled by default; ensure the flag is off and the
# existing preset contact is removed. The repair step does the DB cleanup on
# upgrade; this line keeps the config value in sync on every restart.
runuser -u www-data -- php occ config:app:set dav enableDefaultContact --value=false 2>/dev/null || true

runuser -u www-data -- php occ background:cron

# Warn when the administrator has no second factor enrolled.
if ! runuser -u www-data -- php occ twofactorauth:state "${ARTIZ_ADMIN_USER:-admin}" 2>/dev/null \
	| grep -q 'Two-factor authentication is enabled'; then
	echo "WARNING: two-factor authentication is not enrolled for the administrator." >&2
	echo "WARNING: enable it in Personal settings -> Security before exposing the instance." >&2
fi

touch /opt/artiz/config/.artiz-home-ready

exec "$@"
