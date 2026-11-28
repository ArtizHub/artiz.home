<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OC\Updater;

use OCP\Http\Client\IClientService;
use OCP\Http\Client\IResponse;
use OCP\IConfig;
use OCP\ServerVersion;
use Psr\Log\LoggerInterface;

/**
 * Resolves the newest published release from an OCI image registry.
 *
 * artiz.home is shipped as a container image, so a new release is a new image
 * tag. Only plain version tags are considered; floating tags such as "latest"
 * or "stable" carry no version information.
 */
class RegistryReleaseCheck {
	private const VERSION_PATTERN = '/^v?(\d+)\.(\d+)\.(\d+)$/';
	private const MAX_TAG_PAGES = 20;

	public function __construct(
		private ServerVersion $serverVersion,
		private IClientService $clientService,
		private IConfig $config,
		private LoggerInterface $logger,
	) {
	}

	/**
	 * @param string $image image reference, for example "ghcr.io/artizhub/artiz-home"
	 * @return array<string, string> update information in the format VersionCheck returns
	 */
	public function check(string $image): array {
		$tags = $this->fetchTags($image);
		if ($tags === null) {
			return [];
		}

		$newest = $this->newestVersion($tags);
		if ($newest === null) {
			return [];
		}

		[$version, $versionString] = $newest;
		if (version_compare($version, $this->currentVersion(), '<=')) {
			return [];
		}

		$link = $this->releaseLink($image);
		return [
			'version' => $version,
			'versionstring' => $versionString,
			'url' => $link,
			'web' => $link,
			'changes' => '',
			// The release is applied by pulling the image, not by the web updater.
			'autoupdater' => '0',
			'eol' => '0',
		];
	}

	/**
	 * @return string[]|null tag names, or null when the registry could not be read
	 */
	private function fetchTags(string $image): ?array {
		[$host, $repository] = $this->splitImage($image);
		$baseUrl = $this->config->getSystemValueString('updater.registry.url', '');
		if ($baseUrl === '') {
			$baseUrl = 'https://' . $host;
		}
		$baseUrl = rtrim($baseUrl, '/');

		$tags = [];
		try {
			$token = $this->config->getSystemValueString('updater.registry.token', '');
			if ($token === '') {
				$token = $this->requestToken($baseUrl, $host, $repository);
			}

			$url = $baseUrl . '/v2/' . $repository . '/tags/list';
			// Registries page the tag list, and the newest tags are not
			// necessarily on the first page.
			for ($page = 0; $page < self::MAX_TAG_PAGES && $url !== null; $page++) {
				$response = $this->clientService->newClient()->get($url, [
					'timeout' => 10,
					'headers' => ['Authorization' => 'Bearer ' . $token],
				]);
				$data = json_decode((string)$response->getBody(), true, 512, JSON_THROW_ON_ERROR);

				if (!is_array($data) || !isset($data['tags']) || !is_array($data['tags'])) {
					$this->logger->info('The release registry returned no tag list for ' . $image);
					return null;
				}

				foreach ($data['tags'] as $tag) {
					if (is_string($tag)) {
						$tags[] = $tag;
					}
				}

				$url = $this->nextPageUrl($response, $baseUrl);
			}
		} catch (\Exception $e) {
			$this->logger->info('Could not read the image tags from the release registry: ' . $image, ['exception' => $e]);
			return null;
		}

		return $tags;
	}

	/**
	 * Follows the registry pagination link, if the page has one.
	 */
	private function nextPageUrl(IResponse $response, string $baseUrl): ?string {
		$link = '';
		foreach ($response->getHeaders() as $name => $values) {
			if (strtolower((string)$name) === 'link') {
				$link = is_array($values) ? implode(', ', $values) : (string)$values;
				break;
			}
		}

		if (preg_match('/<([^>]+)>\s*;\s*rel="?next"?/', $link, $matches) !== 1) {
			return null;
		}

		// The registry may answer with an absolute or an absolute-path link.
		if (str_starts_with($matches[1], '/')) {
			return $baseUrl . $matches[1];
		}

		return $matches[1];
	}

	private function requestToken(string $baseUrl, string $host, string $repository): string {
		$response = $this->clientService->newClient()->get(
			$baseUrl . '/token?service=' . rawurlencode($host) . '&scope=' . rawurlencode('repository:' . $repository . ':pull'),
			['timeout' => 10]
		);
		$data = json_decode((string)$response->getBody(), true, 512, JSON_THROW_ON_ERROR);
		$token = $data['token'] ?? $data['access_token'] ?? '';

		if (!is_string($token) || $token === '') {
			throw new \RuntimeException('The release registry returned no access token');
		}

		return $token;
	}

	/**
	 * @param string[] $tags
	 * @return array{0: string, 1: string}|null version in the four part form and its display form
	 */
	private function newestVersion(array $tags): ?array {
		$newest = null;
		$newestString = null;

		foreach ($tags as $tag) {
			if (preg_match(self::VERSION_PATTERN, $tag, $matches) !== 1) {
				continue;
			}

			$versionString = $matches[1] . '.' . $matches[2] . '.' . $matches[3];
			$version = $versionString . '.0';
			if ($newest === null || version_compare($version, $newest, '>')) {
				$newest = $version;
				$newestString = $versionString;
			}
		}

		if ($newest === null || $newestString === null) {
			return null;
		}

		return [$newest, $newestString];
	}

	/**
	 * @return array{0: string, 1: string} registry host and repository path
	 */
	private function splitImage(string $image): array {
		$slash = strpos($image, '/');
		if ($slash === false) {
			return ['docker.io', 'library/' . $image];
		}

		return [substr($image, 0, $slash), substr($image, $slash + 1)];
	}

	private function currentVersion(): string {
		return implode('.', $this->serverVersion->getVersion());
	}

	private function releaseLink(string $image): string {
		$link = $this->config->getSystemValueString('updater.registry.web', '');
		if ($link !== '') {
			return $link;
		}

		[$host, $repository] = $this->splitImage($image);
		if ($host === 'ghcr.io') {
			$parts = explode('/', $repository);
			$owner = $parts[0] ?? '';
			$name = $parts[1] ?? '';
			if ($owner !== '' && $name !== '') {
				return 'https://github.com/' . $owner . '/pkgs/container/' . $name;
			}
		}

		return 'https://' . $host;
	}
}
