<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace Test\Updater;

use OC\Updater\RegistryReleaseCheck;
use OCP\Http\Client\IClient;
use OCP\Http\Client\IClientService;
use OCP\Http\Client\IResponse;
use OCP\IConfig;
use OCP\ServerVersion;
use PHPUnit\Framework\MockObject\MockObject;
use Psr\Log\LoggerInterface;

class RegistryReleaseCheckTest extends \Test\TestCase {
	private ServerVersion&MockObject $serverVersion;
	private IClientService&MockObject $clientService;
	private IClient&MockObject $client;
	private IConfig&MockObject $config;
	private LoggerInterface&MockObject $logger;
	private RegistryReleaseCheck $check;

	#[\Override]
	protected function setUp(): void {
		parent::setUp();
		$this->serverVersion = $this->createMock(ServerVersion::class);
		$this->serverVersion->method('getVersion')->willReturn([1, 0, 0, 0]);
		$this->clientService = $this->createMock(IClientService::class);
		$this->client = $this->createMock(IClient::class);
		$this->clientService->method('newClient')->willReturn($this->client);
		$this->config = $this->createMock(IConfig::class);
		$this->logger = $this->createMock(LoggerInterface::class);
		$this->check = new RegistryReleaseCheck(
			$this->serverVersion,
			$this->clientService,
			$this->config,
			$this->logger,
		);
	}

	private function jsonResponse(array $payload, array $headers = []): IResponse&MockObject {
		$response = $this->createMock(IResponse::class);
		$response->method('getBody')->willReturn(json_encode($payload, JSON_THROW_ON_ERROR));
		$response->method('getHeaders')->willReturn($headers);
		return $response;
	}

	private function useRegistry(array $tags, string $token = 'anonymous-token'): void {
		$this->config->method('getSystemValueString')->willReturnMap([
			['updater.registry.token', '', ''],
			['updater.registry.url', '', ''],
			['updater.registry.web', '', ''],
		]);

		$this->client->method('get')->willReturnCallback(
			function (string $url, array $options = []) use ($tags, $token) {
				if (str_contains($url, '/token?')) {
					return $this->jsonResponse(['token' => $token]);
				}
				$this->assertSame('Bearer ' . $token, $options['headers']['Authorization'] ?? '');
				return $this->jsonResponse(['name' => 'artizhub/artiz-home', 'tags' => $tags]);
			}
		);
	}

	public function testNoNewerRelease(): void {
		$this->useRegistry(['1.0.0', '0.9.0', 'latest', 'stable']);

		$this->assertSame([], $this->check->check('ghcr.io/artizhub/artiz-home'));
	}

	public function testNewerRelease(): void {
		$this->useRegistry(['1.0.0', '1.1.0', 'latest', 'sha-1a2b3c4']);

		$this->assertSame([
			'version' => '1.1.0.0',
			'versionstring' => '1.1.0',
			'url' => 'https://github.com/artizhub/pkgs/container/artiz-home',
			'web' => 'https://github.com/artizhub/pkgs/container/artiz-home',
			'changes' => '',
			'autoupdater' => '0',
			'eol' => '0',
		], $this->check->check('ghcr.io/artizhub/artiz-home'));
	}

	public function testPrefersTheHighestVersion(): void {
		$this->useRegistry(['1.9.0', '1.10.0', '1.2.0']);

		$result = $this->check->check('ghcr.io/artizhub/artiz-home');

		$this->assertSame('1.10.0.0', $result['version']);
		$this->assertSame('1.10.0', $result['versionstring']);
	}

	public function testAcceptsTagWithVersionPrefix(): void {
		$this->useRegistry(['v1.2.0']);

		$this->assertSame('1.2.0.0', $this->check->check('ghcr.io/artizhub/artiz-home')['version']);
	}

	public function testIgnoresTagsWithoutVersion(): void {
		$this->useRegistry(['latest', 'stable', 'main', 'sha-1a2b3c4']);

		$this->assertSame([], $this->check->check('ghcr.io/artizhub/artiz-home'));
	}

	public function testConfiguredTokenSkipsTheTokenRequest(): void {
		$this->config->method('getSystemValueString')->willReturnMap([
			['updater.registry.token', '', 'registry-secret'],
			['updater.registry.url', '', ''],
			['updater.registry.web', '', ''],
		]);

		$requests = 0;
		$this->client->method('get')->willReturnCallback(
			function (string $url, array $options = []) use (&$requests) {
				$requests++;
				$this->assertStringNotContainsString('/token?', $url);
				$this->assertSame('Bearer registry-secret', $options['headers']['Authorization'] ?? '');
				return $this->jsonResponse(['tags' => ['1.1.0']]);
			}
		);

		$this->check->check('ghcr.io/artizhub/artiz-home');
		$this->assertSame(1, $requests);
	}

	public function testCustomRegistryUrl(): void {
		$this->config->method('getSystemValueString')->willReturnMap([
			['updater.registry.token', '', ''],
			['updater.registry.url', '', 'https://registry.example.org/'],
			['updater.registry.web', '', ''],
		]);

		$urls = [];
		$this->client->method('get')->willReturnCallback(
			function (string $url, array $options = []) use (&$urls) {
				$urls[] = $url;
				if (str_contains($url, '/token?')) {
					return $this->jsonResponse(['token' => 'anon']);
				}
				return $this->jsonResponse(['tags' => ['1.1.0']]);
			}
		);

		$this->check->check('registry.example.org/team/artiz-home');

		$this->assertSame('https://registry.example.org/token?service=registry.example.org&scope=repository%3Ateam%2Fartiz-home%3Apull', $urls[0]);
		$this->assertSame('https://registry.example.org/v2/team/artiz-home/tags/list', $urls[1]);
	}

	public function testConfiguredWebLink(): void {
		$this->config->method('getSystemValueString')->willReturnMap([
			['updater.registry.token', '', ''],
			['updater.registry.url', '', ''],
			['updater.registry.web', '', 'https://artiz.home/changelog'],
		]);
		$this->client->method('get')->willReturnCallback(
			function (string $url) {
				if (str_contains($url, '/token?')) {
					return $this->jsonResponse(['token' => 'anon']);
				}
				return $this->jsonResponse(['tags' => ['1.1.0']]);
			}
		);

		$result = $this->check->check('ghcr.io/artizhub/artiz-home');

		$this->assertSame('https://artiz.home/changelog', $result['url']);
		$this->assertSame('https://artiz.home/changelog', $result['web']);
	}

	public function testRegistryFailureIsReportedAsNoUpdate(): void {
		$this->config->method('getSystemValueString')->willReturnMap([
			['updater.registry.token', '', ''],
			['updater.registry.url', '', ''],
			['updater.registry.web', '', ''],
		]);
		$this->client->method('get')->willThrowException(new \RuntimeException('connection refused'));
		$this->logger
			->expects($this->once())
			->method('info');

		$this->assertSame([], $this->check->check('ghcr.io/artizhub/artiz-home'));
	}

	public function testFollowsTagPagination(): void {
		$this->config->method('getSystemValueString')->willReturnMap([
			['updater.registry.token', '', ''],
			['updater.registry.url', '', ''],
			['updater.registry.web', '', ''],
		]);

		$this->client->method('get')->willReturnCallback(
			function (string $url) {
				if (str_contains($url, '/token?')) {
					return $this->jsonResponse(['token' => 'anon']);
				}
				if (str_ends_with($url, '?last=1.1.0')) {
					return $this->jsonResponse(['tags' => ['1.5.0']]);
				}
				return $this->jsonResponse(
					['tags' => ['1.0.0', '1.1.0']],
					['Link' => ['</v2/artizhub/artiz-home/tags/list?last=1.1.0>; rel="next"']]
				);
			}
		);

		$result = $this->check->check('ghcr.io/artizhub/artiz-home');

		$this->assertSame('1.5.0.0', $result['version']);
	}

	public function testMissingTagListIsReportedAsNoUpdate(): void {
		$this->config->method('getSystemValueString')->willReturnMap([
			['updater.registry.token', '', ''],
			['updater.registry.url', '', ''],
			['updater.registry.web', '', ''],
		]);
		$this->client->method('get')->willReturnCallback(
			function (string $url) {
				if (str_contains($url, '/token?')) {
					return $this->jsonResponse(['token' => 'anon']);
				}
				return $this->jsonResponse(['errors' => [['code' => 'NAME_UNKNOWN']]]);
			}
		);

		$this->assertSame([], $this->check->check('ghcr.io/artizhub/artiz-home'));
	}
}
