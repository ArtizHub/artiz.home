<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OCA\LabResults\Controller;

use OCA\LabResults\Service\LabResultsService;
use OCP\AppFramework\Controller;
use OCP\AppFramework\Http\DataDisplayResponse;
use OCP\AppFramework\Http\DataResponse;
use OCP\AppFramework\Http\Attribute\NoAdminRequired;
use OCP\AppFramework\Http\Attribute\OpenAPI;
use OCP\AppFramework\Http;
use OCP\IRequest;
use OCP\IUserSession;
use Psr\Log\LoggerInterface;
use RuntimeException;
use Throwable;

#[OpenAPI(scope: OpenAPI::SCOPE_IGNORE)]
class ApiController extends Controller {
	public function __construct(
		string $appName,
		IRequest $request,
		private LabResultsService $service,
		private IUserSession $userSession,
		private LoggerInterface $logger,
	) {
		parent::__construct($appName, $request);
	}

	#[NoAdminRequired]
	public function files(): DataResponse {
		return $this->respond(fn (string $userId): array => $this->service->listFiles($userId));
	}

	#[NoAdminRequired]
	public function state(): DataResponse {
		return $this->respond(fn (string $userId): array => $this->service->getState($userId));
	}

	#[NoAdminRequired]
	public function parse(): DataResponse {
		$fileId = filter_var($this->request->getParam('fileId'), FILTER_VALIDATE_INT);
		if ($fileId === false || $fileId < 1) {
			return new DataResponse(['error' => 'Invalid file ID.'], Http::STATUS_BAD_REQUEST);
		}
		return $this->respond(fn (string $userId): array => $this->service->parseFile($userId, $fileId));
	}

	#[NoAdminRequired]
	public function saveAlias(): DataResponse {
		return $this->respond(fn (string $userId): array => $this->service->saveAlias(
			$userId,
			(string)$this->request->getParam('normalizedName', ''),
			(string)$this->request->getParam('originalName', ''),
			(string)$this->request->getParam('metricName', ''),
		));
	}

	#[NoAdminRequired]
	public function saveExclusion(): DataResponse {
		return $this->respond(fn (string $userId): array => $this->service->saveExclusion(
			$userId,
			(string)$this->request->getParam('normalizedName', ''),
			(string)$this->request->getParam('originalName', ''),
		));
	}

	#[NoAdminRequired]
	public function removeExclusion(): DataResponse {
		return $this->respond(fn (string $userId): array => $this->service->removeExclusion(
			$userId,
			(string)$this->request->getParam('normalizedName', ''),
		));
	}

	#[NoAdminRequired]
	public function saveSourceFolder(): DataResponse {
		return $this->respond(fn (string $userId): array => $this->service->saveSourceFolder(
			$userId,
			(string)$this->request->getParam('sourceFolder', ''),
		));
	}

	#[NoAdminRequired]
	public function chart(int $metricId): DataResponse {
		return $this->respond(fn (string $userId): array => $this->service->getChart($userId, $metricId));
	}

	#[NoAdminRequired]
	public function preview(int $fileId, int $page): DataDisplayResponse|DataResponse {
		try {
			$user = $this->userSession->getUser();
			if ($user === null) {
				return new DataResponse(['error' => 'Authentication required.'], Http::STATUS_UNAUTHORIZED);
			}
			$image = $this->service->renderPage($user->getUID(), $fileId, $page);
			return new DataDisplayResponse($image, Http::STATUS_OK, ['Content-Type' => 'image/png']);
		} catch (Throwable $e) {
			$this->logger->error('Could not render a laboratory source page.', ['exception' => $e]);
			return new DataResponse(['error' => 'The source page could not be displayed.'], Http::STATUS_INTERNAL_SERVER_ERROR);
		}
	}

	private function respond(callable $action): DataResponse {
		$user = $this->userSession->getUser();
		if ($user === null) {
			return new DataResponse(['error' => 'Authentication required.'], Http::STATUS_UNAUTHORIZED);
		}
		try {
			return new DataResponse($action($user->getUID()));
		} catch (RuntimeException $e) {
			$this->logger->warning('Laboratory results request rejected.', ['exception' => $e]);
			return new DataResponse(['error' => $e->getMessage()], Http::STATUS_BAD_REQUEST);
		} catch (Throwable $e) {
			$this->logger->error('Laboratory results request failed.', ['exception' => $e]);
			return new DataResponse(['error' => 'The request could not be completed.'], Http::STATUS_INTERNAL_SERVER_ERROR);
		}
	}
}
