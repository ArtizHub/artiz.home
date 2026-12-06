<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * Development seed for ./artiz-dev.sh. It loads the fixtures produced by
 * docker/personal/extract-dev-fixtures.sh into two anonymised accounts:
 * user_1 (administrator, every report) and user_2 (five evenly spread
 * reports). Measurements, aliases, exclusions, groups, personal settings and
 * unit merges are imported as stored data, so the parser is not involved and
 * every run rebuilds exactly the same state.
 *
 * The script is excluded from the production image and is only copied into
 * the dev application container.
 */

use OCA\MediCloud\Db\MediCloudDatabase;
use OCA\MediCloud\Service\MediCloudService;
use OCP\DB\QueryBuilder\IQueryBuilder;
use OCP\Files\File;
use OCP\Files\Folder;
use OCP\Files\IRootFolder;
use OCP\IConfig;
use OCP\IGroupManager;
use OCP\IUser;
use OCP\IUserManager;
use OCP\Server;

const DEFAULT_FOLDER = 'Лабораторные анализы';
const PRIMARY_USER = 'user_1';
const SECONDARY_USER = 'user_2';
const SECONDARY_REPORTS = 5;
const LEGACY_USERS = ['dev1', 'dev2'];
const LEGACY_GROUP = 'dev-users';
const USER_TABLES = [
	'medi_aliases',
	'medi_excluded',
	'medi_files',
	'medi_measurements',
	'medi_groups',
	'medi_group_metrics',
	'medi_metric_settings',
	'medi_unit_merges',
	'medi_parse_queue',
];
const USER_PREFERENCES = ['source_folder', 'auto_parse', 'seeded'];

function fail(string $message): never {
	fwrite(STDERR, $message . "\n");
	exit(1);
}

function ensureUser(IUserManager $userManager, string $uid, string $displayName, string $password): IUser {
	$user = $userManager->get($uid);
	if ($user === null) {
		$user = $userManager->createUser($uid, $password);
		if ($user === false) {
			fail("Could not create the user $uid.");
		}
	}
	$user->setDisplayName($displayName);
	$user->setPassword($password);

	return $user;
}

/**
 * Switches an account to the Russian interface. An existing preference set in
 * the personal settings is left untouched.
 */
function ensureUserLanguage(IConfig $config, string $uid): void {
	if ($config->getUserValue($uid, 'core', 'lang', '') === '') {
		$config->setUserValue($uid, 'core', 'lang', 'ru');
	}
	if ($config->getUserValue($uid, 'core', 'locale', '') === '') {
		$config->setUserValue($uid, 'core', 'locale', 'ru_RU');
	}
}

function ensureAdmin(IGroupManager $groupManager, IUser $user): void {
	$group = $groupManager->get('admin');
	if ($group === null) {
		$group = $groupManager->createGroup('admin');
		if ($group === null) {
			fail('Could not create the admin group.');
		}
	}
	$group->addUser($user);
}

function removeLegacyAccounts(IUserManager $userManager, IGroupManager $groupManager): void {
	foreach (LEGACY_USERS as $uid) {
		$user = $userManager->get($uid);
		if ($user !== null) {
			$user->delete();
			echo "Removed the legacy account $uid.\n";
		}
	}

	$group = $groupManager->get(LEGACY_GROUP);
	if ($group !== null) {
		$group->delete();
		echo 'Removed the legacy group ' . LEGACY_GROUP . ".\n";
	}
}

function ensureFolder(Folder $parent, string $name): Folder {
	if ($parent->nodeExists($name)) {
		$parent->get($name)->delete();
	}

	return $parent->newFolder($name);
}

/**
 * Drops the medi_cloud rows of one account so a seed run always starts from
 * the fixture. The shared indicator directory is left alone.
 */
function resetUserData(MediCloudDatabase $database, IConfig $config, string $uid): void {
	foreach (USER_TABLES as $table) {
		$qb = $database->queryBuilder();
		$qb->delete($database->table($table))
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($uid)));
		$qb->executeStatement();
	}

	foreach (USER_PREFERENCES as $key) {
		$config->deleteUserValue($uid, 'medi_cloud', $key);
	}
}

/**
 * @return array<string, mixed>
 */
function loadSnapshot(string $fixturesDir): array {
	$path = $fixturesDir . '/snapshot.json';
	if (!is_file($path)) {
		fail("The fixture snapshot $path is missing. Run docker/personal/extract-dev-fixtures.sh first.");
	}
	$contents = file_get_contents($path);
	if ($contents === false) {
		fail("Could not read $path.");
	}
	try {
		$snapshot = json_decode($contents, true, 512, JSON_THROW_ON_ERROR);
	} catch (JsonException $e) {
		fail('The fixture snapshot is not valid JSON: ' . $e->getMessage());
	}
	if (!is_array($snapshot) || !isset($snapshot['files']) || !is_array($snapshot['files']) || $snapshot['files'] === []) {
		fail('The fixture snapshot contains no reports.');
	}
	if (!is_dir($fixturesDir . '/pdf')) {
		fail("The fixture PDF directory $fixturesDir/pdf is missing.");
	}

	return $snapshot;
}

/**
 * Adds the indicators of the fixture to the shared directory and returns a
 * map of lower-cased names to ids.
 *
 * @param list<array<string, mixed>> $metrics
 * @return array<string, int>
 */
function importMetricCatalog(MediCloudDatabase $database, array $metrics): array {
	$qb = $database->queryBuilder();
	$qb->select('id', 'name')
		->from($database->table('medi_metrics'));
	$ids = [];
	foreach ($qb->executeQuery()->fetchAll() as $row) {
		$ids[mb_strtolower((string)$row['name'])] = (int)$row['id'];
	}

	foreach ($metrics as $metric) {
		$name = (string)($metric['name'] ?? '');
		if ($name === '') {
			continue;
		}
		$key = mb_strtolower($name);
		if (isset($ids[$key])) {
			continue;
		}

		$description = $metric['description'] ?? null;
		$descriptionLow = $metric['descriptionLow'] ?? null;
		$descriptionHigh = $metric['descriptionHigh'] ?? null;

		$qb = $database->queryBuilder();
		$qb->insert($database->table('medi_metrics'))
			->values([
				'name' => $qb->createNamedParameter(mb_substr($name, 0, 128)),
				'description' => $qb->createNamedParameter($description, $description === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
				'description_low' => $qb->createNamedParameter($descriptionLow, $descriptionLow === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
				'description_high' => $qb->createNamedParameter($descriptionHigh, $descriptionHigh === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
				'seeded' => $qb->createNamedParameter((bool)($metric['seeded'] ?? false), IQueryBuilder::PARAM_BOOL),
			]);
		$qb->executeStatement();
		$ids[$key] = (int)$qb->getLastInsertId();
	}

	return $ids;
}

/**
 * @param array<string, mixed> $report
 */
function insertReport(MediCloudDatabase $database, string $uid, File $file, array $report): int {
	$measurements = is_array($report['measurements'] ?? null) ? $report['measurements'] : [];
	$importedAt = (string)($report['importedAt'] ?? '');

	$qb = $database->queryBuilder();
	$qb->insert($database->table('medi_files'))
		->values([
			'user_id' => $qb->createNamedParameter($uid),
			'file_id' => $qb->createNamedParameter($file->getId(), IQueryBuilder::PARAM_INT),
			'name' => $qb->createNamedParameter($file->getName()),
			'etag' => $qb->createNamedParameter($file->getEtag()),
			'mtime' => $qb->createNamedParameter($file->getMTime(), IQueryBuilder::PARAM_INT),
			'size' => $qb->createNamedParameter($file->getSize(), IQueryBuilder::PARAM_INT),
			'imported_at' => $qb->createNamedParameter(
				$importedAt === '' ? new DateTimeImmutable('now', new DateTimeZone('UTC')) : new DateTimeImmutable($importedAt, new DateTimeZone('UTC')),
				IQueryBuilder::PARAM_DATETIME_IMMUTABLE,
			),
			'measurement_count' => $qb->createNamedParameter(count($measurements), IQueryBuilder::PARAM_INT),
			'status' => $qb->createNamedParameter((string)($report['status'] ?? 'parsed')),
		]);
	$qb->executeStatement();

	foreach ($measurements as $measurement) {
		if (!is_array($measurement)) {
			continue;
		}
		insertMeasurement($database, $uid, $file->getId(), $measurement);
	}

	return count($measurements);
}

/**
 * @param array<string, mixed> $measurement
 */
function insertMeasurement(MediCloudDatabase $database, string $uid, int $fileId, array $measurement): void {
	$value = $measurement['value'] ?? null;
	$valueNormalized = $measurement['valueNormalized'] ?? null;
	$unitNormalized = $measurement['unitNormalized'] ?? null;
	$referenceLow = $measurement['referenceLow'] ?? null;
	$referenceHigh = $measurement['referenceHigh'] ?? null;
	$observedDate = $measurement['observedDate'] ?? null;
	$editedAt = $measurement['editedAt'] ?? null;
	$deletedAt = $measurement['deletedAt'] ?? null;

	$qb = $database->queryBuilder();
	$qb->insert($database->table('medi_measurements'))
		->values([
			'user_id' => $qb->createNamedParameter($uid),
			'file_id' => $qb->createNamedParameter($fileId, IQueryBuilder::PARAM_INT),
			'page' => $qb->createNamedParameter((int)($measurement['page'] ?? 1), IQueryBuilder::PARAM_INT),
			'row_index' => $qb->createNamedParameter((int)($measurement['rowIndex'] ?? 0), IQueryBuilder::PARAM_INT),
			'raw_name' => $qb->createNamedParameter(mb_substr((string)($measurement['rawName'] ?? ''), 0, 255)),
			'normalized_name' => $qb->createNamedParameter(mb_substr((string)($measurement['normalizedName'] ?? ''), 0, 255)),
			'value_raw' => $qb->createNamedParameter(mb_substr((string)($measurement['valueRaw'] ?? ''), 0, 64)),
			'value' => $qb->createNamedParameter($value, $value === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
			'value_normalized' => $qb->createNamedParameter($valueNormalized, $valueNormalized === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
			'unit' => $qb->createNamedParameter(mb_substr((string)($measurement['unit'] ?? ''), 0, 64)),
			'unit_normalized' => $qb->createNamedParameter($unitNormalized, $unitNormalized === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
			'reference_range' => $qb->createNamedParameter(mb_substr((string)($measurement['referenceRange'] ?? ''), 0, 128)),
			'reference_low' => $qb->createNamedParameter($referenceLow, $referenceLow === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
			'reference_high' => $qb->createNamedParameter($referenceHigh, $referenceHigh === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
			'flag' => $qb->createNamedParameter(mb_substr((string)($measurement['flag'] ?? ''), 0, 32)),
			'observed_date' => $qb->createNamedParameter($observedDate, $observedDate === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
			'edited_at' => $qb->createNamedParameter(
				$editedAt === null ? null : new DateTimeImmutable((string)$editedAt, new DateTimeZone('UTC')),
				$editedAt === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_DATETIME_IMMUTABLE,
			),
			'deleted_at' => $qb->createNamedParameter(
				$deletedAt === null ? null : new DateTimeImmutable((string)$deletedAt, new DateTimeZone('UTC')),
				$deletedAt === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_DATETIME_IMMUTABLE,
			),
		]);
	$qb->executeStatement();
}

/**
 * @param list<array<string, mixed>> $reports
 * @return array{reports: int, measurements: int}
 */
function importReports(
	MediCloudDatabase $database,
	IRootFolder $rootFolder,
	string $uid,
	string $folderName,
	array $reports,
	string $pdfDir,
): array {
	$userFolder = $rootFolder->getUserFolder($uid);
	$folder = ensureFolder($userFolder, $folderName);

	$imported = 0;
	$measurements = 0;
	foreach ($reports as $report) {
		$name = (string)($report['name'] ?? '');
		if ($name === '') {
			continue;
		}
		$source = $pdfDir . '/' . $name;
		if (!is_file($source)) {
			fwrite(STDERR, "Skipping $name: the fixture PDF is missing.\n");
			continue;
		}
		$content = file_get_contents($source);
		if ($content === false) {
			fail("Could not read $source.");
		}

		$node = $folder->newFile($name, $content);
		if (!$node instanceof File) {
			fail("Could not create $name.");
		}
		$mtime = (int)($report['mtime'] ?? 0);
		if ($mtime > 0) {
			$node->touch($mtime);
		}
		// Re-read the node so the stored etag and mtime match the file on disk.
		$node = $folder->get($name);
		if (!$node instanceof File) {
			fail("Could not reload $name.");
		}

		$measurements += insertReport($database, $uid, $node, $report);
		$imported++;
	}

	return ['reports' => $imported, 'measurements' => $measurements];
}

/**
 * @param array<string, int> $metricIds
 * @param list<array<string, mixed>> $aliases
 */
function importAliases(MediCloudDatabase $database, string $uid, array $metricIds, array $aliases): void {
	foreach ($aliases as $alias) {
		$metricId = $metricIds[mb_strtolower((string)($alias['metricName'] ?? ''))] ?? null;
		if ($metricId === null) {
			continue;
		}
		$qb = $database->queryBuilder();
		$qb->insert($database->table('medi_aliases'))
			->values([
				'user_id' => $qb->createNamedParameter($uid),
				'normalized_name' => $qb->createNamedParameter(mb_substr((string)($alias['normalizedName'] ?? ''), 0, 255)),
				'original_name' => $qb->createNamedParameter(mb_substr((string)($alias['originalName'] ?? ''), 0, 255)),
				'metric_id' => $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT),
				'source' => $qb->createNamedParameter((string)($alias['source'] ?? 'manual')),
			]);
		$qb->executeStatement();
	}
}

/**
 * @param list<array<string, mixed>> $excluded
 */
function importExcluded(MediCloudDatabase $database, string $uid, array $excluded): void {
	foreach ($excluded as $row) {
		$qb = $database->queryBuilder();
		$qb->insert($database->table('medi_excluded'))
			->values([
				'user_id' => $qb->createNamedParameter($uid),
				'normalized_name' => $qb->createNamedParameter(mb_substr((string)($row['normalizedName'] ?? ''), 0, 255)),
				'original_name' => $qb->createNamedParameter(mb_substr((string)($row['originalName'] ?? ''), 0, 255)),
			]);
		$qb->executeStatement();
	}
}

/**
 * @param array<string, int> $metricIds
 * @param list<array<string, mixed>> $groups
 */
function importGroups(MediCloudDatabase $database, string $uid, array $metricIds, array $groups): void {
	$qb = $database->queryBuilder();
	$qb->select('id', 'name')
		->from($database->table('medi_groups'))
		->where($qb->expr()->eq('user_id', $qb->createNamedParameter($uid)));
	$groupIds = [];
	foreach ($qb->executeQuery()->fetchAll() as $row) {
		$groupIds[mb_strtolower((string)$row['name'])] = (int)$row['id'];
	}

	foreach ($groups as $group) {
		$name = (string)($group['name'] ?? '');
		if ($name === '') {
			continue;
		}
		$key = mb_strtolower($name);
		$groupId = $groupIds[$key] ?? null;
		if ($groupId === null) {
			$description = $group['description'] ?? null;
			$qb = $database->queryBuilder();
			$qb->insert($database->table('medi_groups'))
				->values([
					'user_id' => $qb->createNamedParameter($uid),
					'name' => $qb->createNamedParameter(mb_substr($name, 0, 128)),
					'description' => $qb->createNamedParameter($description, $description === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
				]);
			$qb->executeStatement();
			$groupId = (int)$qb->getLastInsertId();
			$groupIds[$key] = $groupId;
		}

		$metrics = is_array($group['metrics'] ?? null) ? $group['metrics'] : [];
		foreach ($metrics as $metricName) {
			$metricId = $metricIds[mb_strtolower((string)$metricName)] ?? null;
			if ($metricId === null) {
				continue;
			}
			$qb = $database->queryBuilder();
			$qb->select($qb->func()->count('id'))
				->from($database->table('medi_group_metrics'))
				->where($qb->expr()->eq('user_id', $qb->createNamedParameter($uid)))
				->andWhere($qb->expr()->eq('group_id', $qb->createNamedParameter($groupId, IQueryBuilder::PARAM_INT)))
				->andWhere($qb->expr()->eq('metric_id', $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT)));
			if ((int)$qb->executeQuery()->fetchOne() > 0) {
				continue;
			}

			$qb = $database->queryBuilder();
			$qb->insert($database->table('medi_group_metrics'))
				->values([
					'user_id' => $qb->createNamedParameter($uid),
					'group_id' => $qb->createNamedParameter($groupId, IQueryBuilder::PARAM_INT),
					'metric_id' => $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT),
				]);
			$qb->executeStatement();
		}
	}
}

/**
 * @param array<string, int> $metricIds
 * @param list<array<string, mixed>> $settings
 */
function importMetricSettings(MediCloudDatabase $database, string $uid, array $metricIds, array $settings): void {
	foreach ($settings as $row) {
		$metricId = $metricIds[mb_strtolower((string)($row['metricName'] ?? ''))] ?? null;
		if ($metricId === null) {
			continue;
		}
		$qb = $database->queryBuilder();
		$qb->select($qb->func()->count('id'))
			->from($database->table('medi_metric_settings'))
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($uid)))
			->andWhere($qb->expr()->eq('metric_id', $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT)));
		if ((int)$qb->executeQuery()->fetchOne() > 0) {
			continue;
		}

		$referenceLow = $row['referenceLow'] ?? null;
		$referenceHigh = $row['referenceHigh'] ?? null;
		$referenceUnit = $row['referenceUnit'] ?? null;

		$qb = $database->queryBuilder();
		$qb->insert($database->table('medi_metric_settings'))
			->values([
				'user_id' => $qb->createNamedParameter($uid),
				'metric_id' => $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT),
				'favorite' => $qb->createNamedParameter((bool)($row['favorite'] ?? false), IQueryBuilder::PARAM_BOOL),
				'reference_low' => $qb->createNamedParameter($referenceLow, $referenceLow === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
				'reference_high' => $qb->createNamedParameter($referenceHigh, $referenceHigh === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
				'reference_unit' => $qb->createNamedParameter($referenceUnit, $referenceUnit === null ? IQueryBuilder::PARAM_NULL : IQueryBuilder::PARAM_STR),
			]);
		$qb->executeStatement();
	}
}

/**
 * @param array<string, int> $metricIds
 * @param list<array<string, mixed>> $merges
 */
function importUnitMerges(MediCloudDatabase $database, string $uid, array $metricIds, array $merges): void {
	foreach ($merges as $row) {
		$metricId = $metricIds[mb_strtolower((string)($row['metricName'] ?? ''))] ?? null;
		if ($metricId === null) {
			continue;
		}
		$sourceUnit = trim((string)($row['sourceUnit'] ?? ''));
		$targetUnit = trim((string)($row['targetUnit'] ?? ''));
		if ($sourceUnit === '' || $targetUnit === '') {
			continue;
		}

		$qb = $database->queryBuilder();
		$qb->select($qb->func()->count('id'))
			->from($database->table('medi_unit_merges'))
			->where($qb->expr()->eq('user_id', $qb->createNamedParameter($uid)))
			->andWhere($qb->expr()->eq('metric_id', $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT)))
			->andWhere($qb->expr()->eq('source_unit', $qb->createNamedParameter($sourceUnit)));
		if ((int)$qb->executeQuery()->fetchOne() > 0) {
			continue;
		}

		$qb = $database->queryBuilder();
		$qb->insert($database->table('medi_unit_merges'))
			->values([
				'user_id' => $qb->createNamedParameter($uid),
				'metric_id' => $qb->createNamedParameter($metricId, IQueryBuilder::PARAM_INT),
				'source_unit' => $qb->createNamedParameter($sourceUnit),
				'target_unit' => $qb->createNamedParameter($targetUnit),
			]);
		$qb->executeStatement();
	}
}

/**
 * Picks reports evenly spread over the reporting period, so the secondary
 * account gets a short but representative history.
 *
 * @param list<array<string, mixed>> $reports
 * @return list<array<string, mixed>>
 */
function selectReports(array $reports, int $count): array {
	$sorted = $reports;
	usort($sorted, static function (array $a, array $b): int {
		$dateA = (string)($a['observedDate'] ?? '');
		$dateB = (string)($b['observedDate'] ?? '');
		return ($dateA <=> $dateB) ?: strnatcasecmp((string)($a['name'] ?? ''), (string)($b['name'] ?? ''));
	});

	$total = count($sorted);
	if ($total <= $count) {
		return $sorted;
	}
	if ($count < 2) {
		return [$sorted[0]];
	}

	$selected = [];
	for ($i = 0; $i < $count; $i++) {
		$index = (int)round($i * ($total - 1) / ($count - 1));
		$selected[(string)$sorted[$index]['name']] = $sorted[$index];
	}

	return array_values($selected);
}

function writePreferences(IConfig $config, string $uid, string $folderName): void {
	$config->setUserValue($uid, 'medi_cloud', 'source_folder', $folderName);
	$config->setUserValue($uid, 'medi_cloud', 'auto_parse', '1');
	$config->setUserValue($uid, 'medi_cloud', 'seeded', '1');
}

/**
 * @param array<string, mixed> $snapshot
 * @param array<string, int> $metricIds
 */
function seedAccount(
	MediCloudDatabase $database,
	IRootFolder $rootFolder,
	IConfig $config,
	MediCloudService $service,
	string $uid,
	string $folderName,
	array $snapshot,
	array $metricIds,
	string $pdfDir,
): void {
	resetUserData($database, $config, $uid);
	$userFolder = $rootFolder->getUserFolder($uid);
	if ($userFolder->nodeExists($folderName)) {
		$userFolder->get($folderName)->delete();
	}
	$service->ensureSeeds($uid);

	$reports = $uid === PRIMARY_USER
		? $snapshot['files']
		: selectReports($snapshot['files'], SECONDARY_REPORTS);
	$result = importReports($database, $rootFolder, $uid, $folderName, $reports, $pdfDir);

	importAliases($database, $uid, $metricIds, is_array($snapshot['aliases'] ?? null) ? $snapshot['aliases'] : []);
	importExcluded($database, $uid, is_array($snapshot['excluded'] ?? null) ? $snapshot['excluded'] : []);
	importGroups($database, $uid, $metricIds, is_array($snapshot['groups'] ?? null) ? $snapshot['groups'] : []);
	importMetricSettings($database, $uid, $metricIds, is_array($snapshot['metricSettings'] ?? null) ? $snapshot['metricSettings'] : []);
	importUnitMerges($database, $uid, $metricIds, is_array($snapshot['unitMerges'] ?? null) ? $snapshot['unitMerges'] : []);

	writePreferences($config, $uid, $folderName);

	printf(
		"Seeded %s: %d reports, %d measurements.\n",
		$uid,
		$result['reports'],
		$result['measurements'],
	);
}

if (PHP_SAPI !== 'cli') {
	fwrite(STDERR, "This script must be run from the command line.\n");
	exit(1);
}

define('OC_CONSOLE', 1);
require '/opt/artiz/.cloud/lib/base.php';

$password = getenv('ARTIZ_DEV_USER_PASSWORD');
$password = $password === false || $password === '' ? 'qwe' : $password;
$fixturesDir = getenv('ARTIZ_DEV_FIXTURES');
$fixturesDir = $fixturesDir === false || $fixturesDir === '' ? '/tmp/artiz-fixtures' : $fixturesDir;

$snapshot = loadSnapshot($fixturesDir);
$folderName = (string)($snapshot['source']['folder'] ?? '');
$folderName = $folderName === '' ? DEFAULT_FOLDER : $folderName;

/** @var IUserManager $userManager */
$userManager = Server::get(IUserManager::class);
/** @var IGroupManager $groupManager */
$groupManager = Server::get(IGroupManager::class);
/** @var IConfig $config */
$config = Server::get(IConfig::class);
/** @var IRootFolder $rootFolder */
$rootFolder = Server::get(IRootFolder::class);
/** @var MediCloudDatabase $database */
$database = Server::get(MediCloudDatabase::class);
/** @var MediCloudService $service */
$service = Server::get(MediCloudService::class);

removeLegacyAccounts($userManager, $groupManager);

$primary = ensureUser($userManager, PRIMARY_USER, 'User One', $password);
ensureAdmin($groupManager, $primary);
ensureUserLanguage($config, PRIMARY_USER);

ensureUser($userManager, SECONDARY_USER, 'User Two', $password);
ensureUserLanguage($config, SECONDARY_USER);

$metricIds = importMetricCatalog($database, is_array($snapshot['metrics'] ?? null) ? $snapshot['metrics'] : []);

seedAccount($database, $rootFolder, $config, $service, PRIMARY_USER, $folderName, $snapshot, $metricIds, $fixturesDir . '/pdf');
seedAccount($database, $rootFolder, $config, $service, SECONDARY_USER, $folderName, $snapshot, $metricIds, $fixturesDir . '/pdf');

printf("Dev password for %s/%s: %s\n", PRIMARY_USER, SECONDARY_USER, $password);
