<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

return [
	'routes' => [
		['name' => 'page#index', 'url' => '/', 'verb' => 'GET'],
		['name' => 'api#files', 'url' => '/api/v1/files', 'verb' => 'GET'],
		['name' => 'api#state', 'url' => '/api/v1/state', 'verb' => 'GET'],
		['name' => 'api#parse', 'url' => '/api/v1/parse', 'verb' => 'POST'],
		['name' => 'api#saveAlias', 'url' => '/api/v1/aliases', 'verb' => 'POST'],
		['name' => 'api#saveExclusion', 'url' => '/api/v1/exclusions', 'verb' => 'POST'],
		['name' => 'api#removeExclusion', 'url' => '/api/v1/exclusions/{normalizedName}', 'verb' => 'DELETE'],
		['name' => 'api#saveSourceFolder', 'url' => '/api/v1/source-folder', 'verb' => 'PUT'],
		['name' => 'api#chart', 'url' => '/api/v1/metrics/{metricId}', 'verb' => 'GET'],
		['name' => 'api#preview', 'url' => '/api/v1/preview/{fileId}/{page}', 'verb' => 'GET'],
	],
];
