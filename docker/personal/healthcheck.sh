#!/bin/sh
# SPDX-FileCopyrightText: 2026 ArtizHub contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Container health probe. status.php answers 200 when the instance is ready and
# 503 while it is in maintenance mode; both mean the application is up. Any
# other result, including a refused connection, means it is not.

set -eu

code="$(php -r '
$context = stream_context_create(["http" => ["ignore_errors" => true, "timeout" => 5]]);
@file_get_contents("http://127.0.0.1/status.php", false, $context);
$code = 0;
foreach ($http_response_header ?? [] as $header) {
	if (preg_match("#^HTTP/\S+\s+(\d{3})#", $header, $matches) === 1) {
		$code = (int)$matches[1];
	}
}
echo $code;
' 2>/dev/null || echo 0)"

[ "$code" = "200" ] || [ "$code" = "503" ]
