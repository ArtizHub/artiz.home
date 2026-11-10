#!/bin/sh
# SPDX-FileCopyrightText: 2026 ArtizHub contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# The cron loop refreshes this heartbeat before every cron.php run, so a stale
# file means the loop stopped or a run has been stuck for longer than expected.

set -eu

heartbeat=/tmp/artiz-home-cron-heartbeat

[ -f "$heartbeat" ] || exit 1
[ -n "$(find "$heartbeat" -mmin -20 2>/dev/null)" ]
