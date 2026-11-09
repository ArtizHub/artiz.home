#!/bin/sh
set -eu

cd /var/www/html

until [ -f config/.artiz-home-ready ]; do
	sleep 5
done

while :; do
	php -f cron.php
	sleep 300
done
