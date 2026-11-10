#!/bin/sh
set -eu

cd /var/www/html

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
if [ ! -f apps/lab_results/appinfo/info.xml ]; then
	echo "The lab results app is missing from apps/lab_results." >&2
	exit 1
fi

mkdir -p config data
if [ ! -f config/config.php ]; then
	cp -a /usr/local/share/artiz-home/config/. config/
	chown -R www-data:www-data config data

	runuser -u www-data -- php occ maintenance:install \
		--database=pgsql \
		--database-host="${POSTGRES_HOST:-db}" \
		--database-name="${POSTGRES_DB:?POSTGRES_DB is required}" \
		--database-user="${POSTGRES_USER:?POSTGRES_USER is required}" \
		--database-pass="${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}" \
		--admin-user="${ARTIZ_ADMIN_USER:?ARTIZ_ADMIN_USER is required}" \
		--admin-pass="${ARTIZ_ADMIN_PASSWORD:?ARTIZ_ADMIN_PASSWORD is required}"

	runuser -u www-data -- php occ config:system:set trusted_domains 0 \
		--value="${ARTIZ_HOME_TRUSTED_DOMAIN:-127.0.0.1:8080}"
	runuser -u www-data -- php occ config:system:set overwrite.cli.url \
		--value="${ARTIZ_HOME_URL:-http://127.0.0.1:8080}"
	runuser -u www-data -- php occ theming:config name \
		"${ARTIZ_HOME_NAME:-artiz.home}"
	runuser -u www-data -- php occ theming:config productName \
		"${ARTIZ_HOME_NAME:-artiz.home}"
fi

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
runuser -u www-data -- php occ config:system:set appstoreenabled \
	--type=boolean --value=false
runuser -u www-data -- php occ config:app:set core appstore_link_shown \
	--type=boolean --value=false
runuser -u www-data -- php occ config:system:set defaultapp --value=files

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
if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'lab_results:'; then
	runuser -u www-data -- php occ app:enable lab_results
fi
if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'admincockpit:'; then
	# The app declares compatibility only through Nextcloud 35; it is forced on
	# this development checkout and is not covered by upstream support.
	echo "WARNING: enabling admincockpit outside its declared Nextcloud version range." >&2
	runuser -u www-data -- php occ app:enable admincockpit --force
fi
if ! runuser -u www-data -- php occ app:list --enabled | grep -q 'registration:'; then
	# The app declares compatibility only through Nextcloud 35; it is forced on
	# this development checkout and is not covered by upstream support.
	echo "WARNING: enabling registration outside its declared Nextcloud version range." >&2
	runuser -u www-data -- php occ app:enable registration --force
fi
if runuser -u www-data -- php occ app:list --enabled | grep -q 'registration:'; then
	runuser -u www-data -- php occ config:app:set registration admin_approval_required \
		--type=boolean --value=1
	runuser -u www-data -- php occ config:app:set registration disable_email_verification \
		--type=boolean --value=0
	runuser -u www-data -- php occ config:app:set registration email_is_optional \
		--type=boolean --value=0
	if [ -n "${ARTIZ_REGISTRATION_ALLOWED_DOMAINS:-}" ]; then
		runuser -u www-data -- php occ config:app:set registration domains_is_blocklist \
			--type=boolean --value=0
		runuser -u www-data -- php occ config:app:set registration show_domains \
			--type=boolean --value=1
		runuser -u www-data -- php occ config:app:set registration allowed_domains \
			--value="$ARTIZ_REGISTRATION_ALLOWED_DOMAINS"
	fi
fi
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

runuser -u www-data -- php occ background:cron

# Warn when the administrator has no second factor enrolled.
if ! runuser -u www-data -- php occ twofactorauth:state "${ARTIZ_ADMIN_USER:-admin}" 2>/dev/null \
	| grep -q 'Two-factor authentication is enabled'; then
	echo "WARNING: two-factor authentication is not enrolled for the administrator." >&2
	echo "WARNING: enable it in Personal settings -> Security before exposing the instance." >&2
fi

touch config/.artiz-home-ready

exec "$@"
