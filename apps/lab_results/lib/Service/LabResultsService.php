<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OCA\LabResults\Service;

use DateTimeImmutable;
use DateTimeZone;
use OCP\DB\QueryBuilder\IQueryBuilder;
use OCP\Files\File;
use OCP\Files\Folder;
use OCP\Files\IRootFolder;
use OCP\Files\NotFoundException;
use OCP\Http\Client\IClientService;
use OCP\IConfig;
use OCP\IDBConnection;
use RuntimeException;
use Throwable;

class LabResultsService {
	private const APP_ID = 'lab_results';
	private const DEFAULT_FOLDER = 'Лабораторные анализы';
	private const MAX_PDF_SIZE = 52428800;

	public function __construct(
		private IConfig $config,
		private IRootFolder $rootFolder,
		private IDBConnection $db,
		private IClientService $clientService,
	) {
	}

	public function getSourceFolder(string $userId): string {
		return $this->config->getUserValue($userId, self::APP_ID, 'source_folder', self::DEFAULT_FOLDER);
	}

	public function saveSourceFolder(string $userId, string $path): array {
		$path = $this->normalizeFolderPath($path);
		$folder = $this->userFolder($userId);
		if ($path !== '') {
			try {
				$node = $folder->get($path);
			} catch (NotFoundException $e) {
				throw new RuntimeException('The selected source folder does not exist.', 0, $e);
			}
			if (!$node instanceof Folder) {
				throw new RuntimeException('The selected source path is not a folder.');
			}
		}
		$this->config->setUserValue($userId, self::APP_ID, 'source_folder', $path);
		return ['sourceFolder' => $path];
	}

	/**
	 * @return list<array{id: int, name: string, size: int, mtime: int, status: ?string, measurementCount: int}>
	 */
	public function listFiles(string $userId): array {
		$folder = $this->sourceFolderNode($userId);
		$imports = $this->getImportedFiles($userId);
		$files = [];

		foreach ($folder->getDirectoryListing() as $node) {
			if (!$node instanceof File || !str_ends_with(mb_strtolower($node->getName()), '.pdf')) {
				continue;
			}
			if ($this->isExcludedFilename($node->getName())) {
				continue;
			}
			$imported = $imports[$node->getId()] ?? null;
			$files[] = [
				'id' => $node->getId(),
				'name' => $node->getName(),
				'size' => $node->getSize(),
				'mtime' => $node->getMTime(),
				'status' => $imported['status'] ?? null,
				'measurementCount' => $imported['measurement_count'] ?? 0,
			];
		}

		usort($files, static fn (array $a, array $b): int => strnatcasecmp($a['name'], $b['name']));
		return $files;
	}

	/**
	 * @return array{fileId: int, name: string, measurementCount: int, status: string}
	 */
	public function parseFile(string $userId, int $fileId): array {
		$file = $this->findFile($userId, $fileId);
		$size = $file->getSize();
		if ($size < 1 || $size > self::MAX_PDF_SIZE) {
			throw new RuntimeException('PDF files must be between 1 byte and 50 MB.');
		}

		$content = $file->getContent();
		if (!str_starts_with($content, '%PDF-')) {
			throw new RuntimeException('The selected file is not a valid PDF.');
		}

		$parserUrl = rtrim($this->config->getSystemValueString('artiz_lab_parser_url', 'http://lab-parser:8000'), '/');
		$url = $parserUrl . '/parse';
		$contentLength = strlen($content);
		if ($contentLength < 1 || $contentLength > self::MAX_PDF_SIZE) {
			throw new RuntimeException('PDF files must be between 1 byte and 50 MB.');
		}
		$client = $this->clientService->newClient();
		$response = $client->post($url, [
			'body' => $content,
			'nextcloud' => [
				'allow_local_address' => true,
			],
			'headers' => [
				'Content-Type' => 'application/pdf',
				'X-File-Name' => rawurlencode($file->getName()),
			],
			'timeout' => 120,
			'connect_timeout' => 5,
		]);
		if ($response->getStatusCode() !== 200) {
			throw new RuntimeException('The parser could not process this PDF.');
		}

		try {
			$measurements = json_decode($response->getBody(), true, 512, JSON_THROW_ON_ERROR);
		} catch (Throwable $e) {
			throw new RuntimeException('The parser returned an invalid response.', 0, $e);
		}
		if (!is_array($measurements) || !array_is_list($measurements)) {
			throw new RuntimeException('The parser returned an invalid response.');
		}
		$this->saveParsedFile($userId, $file, $measurements);

		return [
			'fileId' => $fileId,
			'name' => $file->getName(),
			'measurementCount' => count($measurements),
			'status' => $measurements === [] ? 'no-results' : 'parsed',
		];
	}

	/**
	 * @return array{
	 *   sourceFolder: string,
	 *   files: list<array<string, mixed>>,
	 *   metrics: list<array{id: int, name: string}>,
	 *   unmapped: list<array{normalizedName: string, rawName: string, resultCount: int, units: string, sources: list<array{fileId: int, fileName: string, page: int}>}>,
	 *   excluded: list<array{normalizedName: string, originalName: string}>
	 * }
	 */
	public function getState(string $userId): array {
		$qb = $this->db->getQueryBuilder();
		$qb->select('id', 'name')
			->from('lab_metrics')
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
			->orderBy('name', 'ASC');
		$metrics = array_map(static fn (array $row): array => [
			'id' => (int)$row['id'],
			'name' => $row['name'],
		], $qb->executeQuery()->fetchAll());

		$qb = $this->db->getQueryBuilder();
		$qb->select('m.normalized_name')
			->selectAlias($qb->createFunction('COUNT(*)'), 'result_count')
			->selectAlias($qb->createFunction('MIN(m.raw_name)'), 'raw_name')
			->from('lab_measurements', 'm')
			->leftJoin('m', 'lab_aliases', 'a', $qb->expr()->andX(
				$qb->expr()->eq('a.user_id', 'm.user_id'),
				$qb->expr()->eq('a.normalized_name', 'm.normalized_name'),
			))
			->leftJoin('m', 'lab_excluded', 'e', $qb->expr()->andX(
				$qb->expr()->eq('e.user_id', 'm.user_id'),
				$qb->expr()->eq('e.normalized_name', 'm.normalized_name'),
			))
			->where($qb->expr()->eq('m.user_id', $qb->createNamedParameter($userId)))
			->andWhere($qb->expr()->isNull('a.id'))
			->andWhere($qb->expr()->isNull('e.id'))
			->groupBy('m.normalized_name')
			->orderBy('raw_name', 'ASC');
		$unmappedRows = $qb->executeQuery()->fetchAll();
		$unmapped = [];
		foreach ($unmappedRows as $row) {
			$unitQb = $this->db->getQueryBuilder();
			$unitQb->selectDistinct('unit')
				->from('lab_measurements')
				->where($unitQb->expr()->eq('user_id', $unitQb->createNamedParameter($userId)))
				->andWhere($unitQb->expr()->eq('normalized_name', $unitQb->createNamedParameter($row['normalized_name'])));
			$units = array_filter(array_column($unitQb->executeQuery()->fetchAll(), 'unit'));
			$sourceQb = $this->db->getQueryBuilder();
			$sourceQb->selectDistinct(['m.file_id', 'm.page', 'f.name'])
				->from('lab_measurements', 'm')
				->innerJoin('m', 'lab_files', 'f', $sourceQb->expr()->andX(
					$sourceQb->expr()->eq('f.user_id', 'm.user_id'),
					$sourceQb->expr()->eq('f.file_id', 'm.file_id'),
				))
				->where($sourceQb->expr()->eq('m.user_id', $sourceQb->createNamedParameter($userId)))
				->andWhere($sourceQb->expr()->eq('m.normalized_name', $sourceQb->createNamedParameter($row['normalized_name'])))
				->orderBy('f.name', 'ASC');
			$unmapped[] = [
				'normalizedName' => $row['normalized_name'],
				'rawName' => $row['raw_name'],
				'resultCount' => (int)$row['result_count'],
				'units' => implode(', ', $units),
				'sources' => array_map(static fn (array $source): array => [
					'fileId' => (int)$source['file_id'],
					'fileName' => $source['name'],
					'page' => (int)$source['page'],
				], $sourceQb->executeQuery()->fetchAll()),
			];
		}

		$qb = $this->db->getQueryBuilder();
		$qb->select('normalized_name', 'original_name')
			->from('lab_excluded')
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
			->orderBy('original_name', 'ASC');
		$excluded = array_map(static fn (array $row): array => [
			'normalizedName' => $row['normalized_name'],
			'originalName' => $row['original_name'],
		], $qb->executeQuery()->fetchAll());

		return [
			'sourceFolder' => $this->getSourceFolder($userId),
			'files' => $this->getImportHistory($userId),
			'metrics' => $metrics,
			'unmapped' => $unmapped,
			'excluded' => $excluded,
		];
	}

	public function saveAlias(string $userId, string $normalizedName, string $originalName, string $metricName): array {
		$normalizedName = trim($normalizedName);
		$originalName = trim($originalName);
		$metricName = trim($metricName);
		if ($normalizedName === '' || mb_strlen($normalizedName) > 255 || $originalName === '' || mb_strlen($originalName) > 255 || $metricName === '' || mb_strlen($metricName) > 128) {
			throw new RuntimeException('A valid parameter name and chart label are required.');
		}
		if (!$this->hasMeasurement($userId, $normalizedName)) {
			throw new RuntimeException('This parameter is not present in your results.');
		}

		$this->db->beginTransaction();
		try {
			$qb = $this->db->getQueryBuilder();
			$qb->select('id')
				->from('lab_metrics')
				->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
				->andWhere($qb->expr()->eq(
					$qb->func()->lower('name'),
					$qb->createNamedParameter(mb_strtolower($metricName)),
				));
			$metric = $qb->executeQuery()->fetch();
			if ($metric === false) {
				$qb = $this->db->getQueryBuilder();
				$qb->insert('lab_metrics')
					->values([
						'user_id' => $qb->createNamedParameter($userId),
						'name' => $qb->createNamedParameter($metricName),
					]);
				$qb->executeStatement();

				$qb = $this->db->getQueryBuilder();
				$qb->select('id')
					->from('lab_metrics')
					->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
					->andWhere($qb->expr()->eq('name', $qb->createNamedParameter($metricName)));
				$metric = $qb->executeQuery()->fetch();
			}
			if ($metric === false) {
				throw new RuntimeException('Could not save the chart label.');
			}

			$this->deleteByName('lab_aliases', $userId, $normalizedName);
			$this->deleteByName('lab_excluded', $userId, $normalizedName);
			$qb = $this->db->getQueryBuilder();
			$qb->insert('lab_aliases')
				->values([
					'user_id' => $qb->createNamedParameter($userId),
					'normalized_name' => $qb->createNamedParameter($normalizedName),
					'original_name' => $qb->createNamedParameter($originalName),
					'metric_id' => $qb->createNamedParameter((int)$metric['id'], IQueryBuilder::PARAM_INT),
				]);
			$qb->executeStatement();
			$this->db->commit();
		} catch (Throwable $e) {
			$this->db->rollBack();
			throw $e;
		}
		return ['saved' => true];
	}

	public function saveExclusion(string $userId, string $normalizedName, string $originalName): array {
		$normalizedName = trim($normalizedName);
		$originalName = trim($originalName);
		if ($normalizedName === '' || mb_strlen($normalizedName) > 255 || $originalName === '' || mb_strlen($originalName) > 255) {
			throw new RuntimeException('A valid parameter name is required.');
		}
		if (!$this->hasMeasurement($userId, $normalizedName)) {
			throw new RuntimeException('This parameter is not present in your results.');
		}
		$this->db->beginTransaction();
		try {
			$this->deleteByName('lab_aliases', $userId, $normalizedName);
			$this->deleteByName('lab_excluded', $userId, $normalizedName);
			$qb = $this->db->getQueryBuilder();
			$qb->insert('lab_excluded')
				->values([
					'user_id' => $qb->createNamedParameter($userId),
					'normalized_name' => $qb->createNamedParameter($normalizedName),
					'original_name' => $qb->createNamedParameter($originalName),
				]);
			$qb->executeStatement();
			$this->db->commit();
		} catch (Throwable $e) {
			$this->db->rollBack();
			throw $e;
		}
		return ['saved' => true];
	}

	public function removeExclusion(string $userId, string $normalizedName): array {
		$this->deleteByName('lab_excluded', $userId, $normalizedName);
		return ['saved' => true];
	}

	/**
	 * @return array{id: int, name: string, units: list<array{unit: string, results: list<array<string, mixed>>}>}
	 */
	public function getChart(string $userId, int $metricId): array {
		$qb = $this->db->getQueryBuilder();
		$qb->select('id', 'name')
			->from('lab_metrics')
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
			->andWhere($qb->expr()->eq('id', $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT)));
		$metric = $qb->executeQuery()->fetch();
		if ($metric === false) {
			throw new RuntimeException('Chart not found.');
		}

		$qb = $this->db->getQueryBuilder();
		$qb->select('m.observed_date', 'm.value', 'm.value_raw', 'm.unit', 'm.reference_range', 'm.flag', 'm.file_id', 'm.page', 'm.raw_name')
			->selectAlias('f.name', 'file_name')
			->from('lab_measurements', 'm')
			->innerJoin('m', 'lab_aliases', 'a', $qb->expr()->andX(
				$qb->expr()->eq('a.user_id', 'm.user_id'),
				$qb->expr()->eq('a.normalized_name', 'm.normalized_name'),
			))
			->innerJoin('m', 'lab_files', 'f', $qb->expr()->andX(
				$qb->expr()->eq('f.user_id', 'm.user_id'),
				$qb->expr()->eq('f.file_id', 'm.file_id'),
			))
			->where($qb->expr()->eq('m.user_id', $qb->createNamedParameter($userId)))
			->andWhere($qb->expr()->eq('a.metric_id', $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT)))
			->orderBy('m.observed_date', 'ASC')
			->addOrderBy('m.id', 'ASC');
		$resultsByUnit = [];
		foreach ($qb->executeQuery()->fetchAll() as $row) {
			$unit = $row['unit'] !== '' ? $row['unit'] : 'без единицы';
			$resultsByUnit[$unit][] = [
				'date' => $row['observed_date'],
				'value' => $row['value'] === null ? null : (float)$row['value'],
				'valueRaw' => $row['value_raw'],
				'referenceRange' => $row['reference_range'],
				'flag' => $row['flag'],
				'fileId' => (int)$row['file_id'],
				'fileName' => $row['file_name'],
				'page' => (int)$row['page'],
				'rawName' => $row['raw_name'],
			];
		}

		$units = [];
		foreach ($resultsByUnit as $unit => $results) {
			$units[] = ['unit' => $unit, 'results' => $results];
		}
		return ['id' => (int)$metric['id'], 'name' => $metric['name'], 'units' => $units];
	}

	public function renderPage(string $userId, int $fileId, int $page): string {
		$file = $this->findFile($userId, $fileId);
		$parserUrl = rtrim($this->config->getSystemValueString('artiz_lab_parser_url', 'http://lab-parser:8000'), '/');
		$url = $parserUrl . '/render?page=' . $page;
		$content = $file->getContent();
		if (strlen($content) > self::MAX_PDF_SIZE) {
			throw new RuntimeException('PDF files must be between 1 byte and 50 MB.');
		}
		$response = $this->clientService->newClient()->post($url, [
			'body' => $content,
			'nextcloud' => [
				'allow_local_address' => true,
			],
			'headers' => [
				'Content-Type' => 'application/pdf',
				'X-File-Name' => rawurlencode($file->getName()),
			],
			'timeout' => 120,
			'connect_timeout' => 5,
		]);
		if ($response->getStatusCode() !== 200) {
			throw new RuntimeException('The source page could not be rendered.');
		}
		return $response->getBody();
	}

	private function saveParsedFile(string $userId, File $file, array $measurements): void {
		foreach ($measurements as $measurement) {
			if (!is_array($measurement)
				|| !isset($measurement['page'], $measurement['rowIndex'], $measurement['rawName'], $measurement['normalizedName'], $measurement['valueRaw'])
				|| !is_numeric($measurement['page'])
				|| !is_numeric($measurement['rowIndex'])) {
				throw new RuntimeException('The parser returned an invalid measurement.');
			}
		}

		$fileId = $file->getId();
		$this->db->beginTransaction();
		try {
			$qb = $this->db->getQueryBuilder();
			$qb->delete('lab_measurements')
				->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
				->andWhere($qb->expr()->eq('file_id', $qb->createNamedParameter($fileId, IQueryBuilder::PARAM_INT)));
			$qb->executeStatement();

			$qb = $this->db->getQueryBuilder();
			$qb->delete('lab_files')
				->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
				->andWhere($qb->expr()->eq('file_id', $qb->createNamedParameter($fileId, IQueryBuilder::PARAM_INT)));
			$qb->executeStatement();

			$qb = $this->db->getQueryBuilder();
			$qb->insert('lab_files')
				->values([
					'user_id' => $qb->createNamedParameter($userId),
					'file_id' => $qb->createNamedParameter($fileId, IQueryBuilder::PARAM_INT),
					'name' => $qb->createNamedParameter($file->getName()),
					'etag' => $qb->createNamedParameter($file->getEtag()),
					'mtime' => $qb->createNamedParameter($file->getMTime(), IQueryBuilder::PARAM_INT),
					'size' => $qb->createNamedParameter($file->getSize(), IQueryBuilder::PARAM_INT),
					'imported_at' => $qb->createNamedParameter(new DateTimeImmutable('now', new DateTimeZone('UTC')), IQueryBuilder::PARAM_DATETIME_IMMUTABLE),
					'measurement_count' => $qb->createNamedParameter(count($measurements), IQueryBuilder::PARAM_INT),
					'status' => $qb->createNamedParameter($measurements === [] ? 'no-results' : 'parsed'),
				]);
			$qb->executeStatement();

			foreach ($measurements as $measurement) {
				$qb = $this->db->getQueryBuilder();
				$qb->insert('lab_measurements')
					->values([
						'user_id' => $qb->createNamedParameter($userId),
						'file_id' => $qb->createNamedParameter($fileId, IQueryBuilder::PARAM_INT),
						'page' => $qb->createNamedParameter((int)$measurement['page'], IQueryBuilder::PARAM_INT),
						'row_index' => $qb->createNamedParameter((int)$measurement['rowIndex'], IQueryBuilder::PARAM_INT),
						'raw_name' => $qb->createNamedParameter(mb_substr((string)$measurement['rawName'], 0, 255)),
						'normalized_name' => $qb->createNamedParameter(mb_substr((string)$measurement['normalizedName'], 0, 255)),
						'value_raw' => $qb->createNamedParameter(mb_substr((string)$measurement['valueRaw'], 0, 64)),
						'value' => $qb->createNamedParameter(
							isset($measurement['value']) && is_numeric($measurement['value']) ? (string)$measurement['value'] : null,
							isset($measurement['value']) && is_numeric($measurement['value']) ? IQueryBuilder::PARAM_STR : IQueryBuilder::PARAM_NULL,
						),
						'unit' => $qb->createNamedParameter(mb_substr((string)($measurement['unit'] ?? ''), 0, 64)),
						'reference_range' => $qb->createNamedParameter(mb_substr((string)($measurement['referenceRange'] ?? ''), 0, 128)),
						'flag' => $qb->createNamedParameter(mb_substr((string)($measurement['flag'] ?? ''), 0, 32)),
						'observed_date' => $qb->createNamedParameter($measurement['observedDate'] ?? null, ($measurement['observedDate'] ?? null) === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
					]);
				$qb->executeStatement();
			}
			$this->db->commit();
		} catch (Throwable $e) {
			$this->db->rollBack();
			throw $e;
		}
	}

	private function hasMeasurement(string $userId, string $normalizedName): bool {
		$qb = $this->db->getQueryBuilder();
		$qb->select('id')
			->from('lab_measurements')
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
			->andWhere($qb->expr()->eq('normalized_name', $qb->createNamedParameter($normalizedName)))
			->setMaxResults(1);
		return $qb->executeQuery()->fetch() !== false;
	}

	private function deleteByName(string $table, string $userId, string $normalizedName): void {
		$qb = $this->db->getQueryBuilder();
		$qb->delete($table)
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
			->andWhere($qb->expr()->eq('normalized_name', $qb->createNamedParameter($normalizedName)));
		$qb->executeStatement();
	}

	private function getImportedFiles(string $userId): array {
		$qb = $this->db->getQueryBuilder();
		$qb->select('file_id', 'status', 'measurement_count')
			->from('lab_files')
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)));
		$imports = [];
		foreach ($qb->executeQuery()->fetchAll() as $row) {
			$imports[(int)$row['file_id']] = [
				'status' => $row['status'],
				'measurement_count' => (int)$row['measurement_count'],
			];
		}
		return $imports;
	}

	private function getImportHistory(string $userId): array {
		$qb = $this->db->getQueryBuilder();
		$qb->select('file_id', 'name', 'measurement_count', 'status', 'imported_at')
			->from('lab_files')
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($userId)))
			->orderBy('imported_at', 'DESC');
		return array_map(static fn (array $row): array => [
			'fileId' => (int)$row['file_id'],
			'name' => $row['name'],
			'measurementCount' => (int)$row['measurement_count'],
			'status' => $row['status'],
			'importedAt' => $row['imported_at'],
		], $qb->executeQuery()->fetchAll());
	}

	private function findFile(string $userId, int $fileId): File {
		foreach ($this->sourceFolderNode($userId)->getDirectoryListing() as $node) {
			if ($node instanceof File && $node->getId() === $fileId && str_ends_with(mb_strtolower($node->getName()), '.pdf')) {
				return $node;
			}
		}
		throw new RuntimeException('PDF not found in your configured source folder.');
	}

	private function sourceFolderNode(string $userId): Folder {
		$path = $this->getSourceFolder($userId);
		$userFolder = $this->userFolder($userId);
		if ($path === '') {
			return $userFolder;
		}
		if (!$userFolder->nodeExists($path) && $path === self::DEFAULT_FOLDER) {
			return $userFolder->newFolder($path);
		}
		try {
			$folder = $userFolder->get($path);
		} catch (NotFoundException $e) {
			throw new RuntimeException('The configured source folder does not exist.', 0, $e);
		}
		if (!$folder instanceof Folder) {
			throw new RuntimeException('The configured source folder does not exist.');
		}
		return $folder;
	}

	private function userFolder(string $userId): Folder {
		return $this->rootFolder->getUserFolder($userId);
	}

	private function normalizeFolderPath(string $path): string {
		$path = trim(str_replace('\\', '/', $path), '/');
		if (mb_strlen($path) > 1024 || in_array('..', explode('/', $path), true) || str_contains($path, "\0")) {
			throw new RuntimeException('Invalid source folder path.');
		}
		return $path;
	}

	private function isExcludedFilename(string $filename): bool {
		$filename = mb_strtolower($filename);
		foreach (['оферта', 'договор', 'спецификация', 'приложение'] as $term) {
			if (str_contains($filename, $term)) {
				return true;
			}
		}
		return false;
	}
}
