<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * Idempotent development seed for ./artiz-dev.sh. It creates two accounts,
 * writes English laboratory report PDFs into the default source folder,
 * parses them synchronously, maps the parsed names to the default Russian
 * indicators and enables automatic parsing. The script is excluded from the
 * production image and is only copied into the dev application container.
 */

use OCA\MediCloud\Service\MediCloudService;
use OCP\Files\File;
use OCP\Files\Folder;
use OCP\Files\IRootFolder;
use OCP\IConfig;
use OCP\IGroupManager;
use OCP\IUser;
use OCP\IUserManager;
use OCP\Server;

const DEV_GROUP = 'dev-users';
const DEV_FOLDER = 'Лабораторные анализы';

const DEV_ALIASES = [
	'alanine aminotransferase alt' => 'АЛТ',
	'aspartate aminotransferase ast' => 'АСТ',
	'total bilirubin' => 'Билирубин общий',
	'direct bilirubin' => 'Билирубин прямой',
	'indirect bilirubin' => 'Билирубин непрямой',
	'leukocytes' => 'Лейкоциты',
	'platelets' => 'Тромбоциты',
	'erythrocytes' => 'Эритроциты',
	'tacrolimus' => 'Такролимус',
];

const DEV_SERIES = [
	['name' => 'Alanine aminotransferase (ALT)', 'unit' => 'U/L', 'range' => '0 - 41'],
	['name' => 'Aspartate aminotransferase (AST)', 'unit' => 'U/L', 'range' => '0 - 40'],
	['name' => 'Total bilirubin', 'unit' => 'umol/L', 'range' => '3.4 - 20.5'],
	['name' => 'Direct bilirubin', 'unit' => 'umol/L', 'range' => '0 - 5.1'],
	['name' => 'Indirect bilirubin', 'unit' => 'umol/L', 'range' => '1.7 - 17.1'],
	['name' => 'Leukocytes', 'unit' => '10^9/L', 'range' => '4.0 - 9.0'],
	['name' => 'Platelets', 'unit' => '10^9/L', 'range' => '150 - 400'],
	['name' => 'Erythrocytes', 'unit' => '10^12/L', 'range' => '3.8 - 5.1'],
	['name' => 'Tacrolimus', 'unit' => 'ng/mL', 'range' => '5.0 - 10.0'],
];

if (PHP_SAPI !== 'cli') {
	fwrite(STDERR, "This script must be run from the command line.\n");
	exit(1);
}

define('OC_CONSOLE', 1);
require '/opt/artiz/.cloud/lib/base.php';

/**
 * @param list<string> $lines
 */
function pdfDocument(array $lines): string {
	$content = "BT\n/F1 11 Tf\n14 TL\n40 780 Td\n";
	foreach ($lines as $line) {
		$escaped = str_replace(['\\', '(', ')'], ['\\\\', '\\(', '\\)'], $line);
		$content .= '(' . $escaped . ") Tj\nT*\n";
	}
	$content .= 'ET';

	$objects = [
		'<< /Type /Catalog /Pages 2 0 R >>',
		'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
		'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>',
		'<< /Length ' . strlen($content) . " >>\nstream\n" . $content . "\nendstream",
		'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
	];

	$pdf = "%PDF-1.4\n";
	$offsets = [];
	foreach ($objects as $index => $object) {
		$offsets[] = strlen($pdf);
		$pdf .= ($index + 1) . " 0 obj\n" . $object . "\nendobj\n";
	}

	$xref = strlen($pdf);
	$pdf .= "xref\n0 " . (count($objects) + 1) . "\n0000000000 65535 f \n";
	foreach ($offsets as $offset) {
		$pdf .= sprintf("%010d 00000 n \n", $offset);
	}
	$pdf .= 'trailer' . "\n<< /Size " . (count($objects) + 1) . " /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n";

	return $pdf;
}

/**
 * @param list<string> $dates ISO dates
 * @param array<string, list<string>> $values report values keyed by date
 * @return array<string, string> file name to PDF contents
 */
function buildReports(array $dates, array $values): array {
	$reports = [];
	foreach ($dates as $date) {
		$lines = [
			'Laboratory report',
			'Collection date: ' . (new DateTimeImmutable($date))->format('d.m.Y'),
			'Patient: development account',
		];
		foreach (DEV_SERIES as $item) {
			$lines[] = $item['name'] . ' ' . $values[$date][$item['name']] . ' ' . $item['unit'] . ' ' . $item['range'];
		}
		$reports['lab-report-' . $date . '.pdf'] = pdfDocument($lines);
	}

	return $reports;
}

function ensureUser(IUserManager $userManager, string $uid, string $displayName, string $password): IUser {
	$user = $userManager->get($uid);
	if ($user === null) {
		$user = $userManager->createUser($uid, $password);
		if ($user === false) {
			fwrite(STDERR, "Could not create the user $uid.\n");
			exit(1);
		}
	}
	$user->setDisplayName($displayName);

	return $user;
}

/**
 * Switch a fresh account to the Russian interface. An existing preference set
 * in the personal settings is left untouched.
 */
function ensureUserLanguage(IConfig $config, string $uid): void {
	if ($config->getUserValue($uid, 'core', 'lang', '') === '') {
		$config->setUserValue($uid, 'core', 'lang', 'ru');
	}
	if ($config->getUserValue($uid, 'core', 'locale', '') === '') {
		$config->setUserValue($uid, 'core', 'locale', 'ru_RU');
	}
}

function ensureFolder(Folder $parent, string $name): Folder {
	if ($parent->nodeExists($name)) {
		$node = $parent->get($name);
		if (!$node instanceof Folder) {
			fwrite(STDERR, "$name exists but is not a folder.\n");
			exit(1);
		}

		return $node;
	}

	return $parent->newFolder($name);
}

function ensureFile(Folder $folder, string $name, string $content): File {
	if ($folder->nodeExists($name)) {
		$node = $folder->get($name);
		if (!$node instanceof File) {
			fwrite(STDERR, "$name exists but is not a file.\n");
			exit(1);
		}

		return $node;
	}

	$node = $folder->newFile($name, $content);
	if (!$node instanceof File) {
		fwrite(STDERR, "Could not create $name.\n");
		exit(1);
	}

	return $node;
}

$password = getenv('ARTIZ_DEV_USER_PASSWORD');
if ($password === false || $password === '') {
	fwrite(STDERR, "ARTIZ_DEV_USER_PASSWORD is not set.\n");
	exit(1);
}

$accounts = [
	'dev1' => [
		'displayName' => 'Dev One',
		'dates' => ['2026-01-15', '2026-03-02', '2026-05-20'],
		'values' => [
			'2026-01-15' => [
				'Alanine aminotransferase (ALT)' => '35',
				'Aspartate aminotransferase (AST)' => '28',
				'Total bilirubin' => '12.4',
				'Direct bilirubin' => '3.1',
				'Indirect bilirubin' => '9.3',
				'Leukocytes' => '6.2',
				'Platelets' => '245',
				'Erythrocytes' => '4.8',
				'Tacrolimus' => '5.2',
			],
			'2026-03-02' => [
				'Alanine aminotransferase (ALT)' => '41',
				'Aspartate aminotransferase (AST)' => '33',
				'Total bilirubin' => '15.1',
				'Direct bilirubin' => '4.2',
				'Indirect bilirubin' => '10.9',
				'Leukocytes' => '7.1',
				'Platelets' => '232',
				'Erythrocytes' => '4.7',
				'Tacrolimus' => '6.4',
			],
			'2026-05-20' => [
				'Alanine aminotransferase (ALT)' => '28',
				'Aspartate aminotransferase (AST)' => '24',
				'Total bilirubin' => '10.8',
				'Direct bilirubin' => '2.6',
				'Indirect bilirubin' => '8.2',
				'Leukocytes' => '5.8',
				'Platelets' => '260',
				'Erythrocytes' => '4.9',
				'Tacrolimus' => '4.8',
			],
		],
	],
	'dev2' => [
		'displayName' => 'Dev Two',
		'dates' => ['2026-02-03', '2026-04-14'],
		'values' => [
			'2026-02-03' => [
				'Alanine aminotransferase (ALT)' => '22',
				'Aspartate aminotransferase (AST)' => '19',
				'Total bilirubin' => '9.8',
				'Direct bilirubin' => '2.2',
				'Indirect bilirubin' => '7.6',
				'Leukocytes' => '5.4',
				'Platelets' => '278',
				'Erythrocytes' => '4.5',
				'Tacrolimus' => '7.1',
			],
			'2026-04-14' => [
				'Alanine aminotransferase (ALT)' => '26',
				'Aspartate aminotransferase (AST)' => '21',
				'Total bilirubin' => '11.2',
				'Direct bilirubin' => '2.8',
				'Indirect bilirubin' => '8.4',
				'Leukocytes' => '6.0',
				'Platelets' => '266',
				'Erythrocytes' => '4.6',
				'Tacrolimus' => '6.3',
			],
		],
	],
];

/** @var IUserManager $userManager */
$userManager = Server::get(IUserManager::class);
/** @var IGroupManager $groupManager */
$groupManager = Server::get(IGroupManager::class);
/** @var IConfig $config */
$config = Server::get(IConfig::class);
/** @var MediCloudService $service */
$service = Server::get(MediCloudService::class);

$group = $groupManager->get(DEV_GROUP);
if ($group === null) {
	$group = $groupManager->createGroup(DEV_GROUP);
}
if ($group === null) {
	fwrite(STDERR, 'Could not create the ' . DEV_GROUP . " group.\n");
	exit(1);
}

foreach ($accounts as $uid => $account) {
	$user = ensureUser($userManager, $uid, $account['displayName'], $password);
	$group->addUser($user);
	ensureUserLanguage($config, $uid);

	$userFolder = Server::get(IRootFolder::class)->getUserFolder($uid);
	$folder = ensureFolder($userFolder, DEV_FOLDER);

	$fileIds = [];
	foreach (buildReports($account['dates'], $account['values']) as $name => $content) {
		$fileIds[$name] = ensureFile($folder, $name, $content)->getId();
	}

	$service->saveSourceFolder($uid, DEV_FOLDER);
	$service->ensureSeeds($uid);

	foreach ($fileIds as $name => $fileId) {
		$result = $service->parseFile($uid, $fileId);
		printf("%s: parsed %s (%d measurements, %s)\n", $uid, $name, $result['measurementCount'], $result['status']);
	}

	foreach (DEV_ALIASES as $normalizedName => $metricName) {
		$service->saveAlias($uid, $normalizedName, $metricName, $metricName);
	}
	$service->setAutoParse($uid, true);

	$state = $service->getState($uid);
	$mapped = count(array_filter($state['mapping'], static fn (array $row): bool => $row['aliasStatus'] !== 'unmapped'));
	printf(
		"Seeded %s (%s): %d reports, %d mapped indicators, %d measurements.\n",
		$uid,
		$account['displayName'],
		count($state['files']),
		$mapped,
		array_sum(array_column($state['mapping'], 'resultCount')),
	);
}

printf("Dev password for dev1/dev2: %s\n", $password);
