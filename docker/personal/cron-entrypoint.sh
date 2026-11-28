#!/bin/sh
set -eu

cd /opt/artiz/.cloud

until [ -f /opt/artiz/config/.artiz-home-ready ]; do
	sleep 5
done

while :; do
	touch /tmp/artiz-home-cron-heartbeat
	php -f cron.php
	sleep 300
done
