#!/bin/sh
set -eu

cd /var/www/html

until [ -f config/config.php ]; do
	sleep 5
done

until php occ status | grep -q 'installed: true'; do
	sleep 5
done

while :; do
	php -f cron.php
	sleep 300
done
