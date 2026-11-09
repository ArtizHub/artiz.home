<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OCA\LabResults\Tests\Service;

use OCA\LabResults\Service\LabResultsService;
use OCP\Files\Folder;
use OCP\Files\IRootFolder;
use OCP\Files\IUserFolder;
use OCP\Http\Client\IClientService;
use OCP\IConfig;
use OCP\IDBConnection;
use PHPUnit\Framework\MockObject\MockObject;
use RuntimeException;
use Test\TestCase;

class LabResultsServiceTest extends TestCase {
	private IConfig&MockObject $config;
	private IRootFolder&MockObject $rootFolder;
	private LabResultsService $service;

	protected function setUp(): void {
		parent::setUp();
		$this->config = $this->createMock(IConfig::class);
		$this->rootFolder = $this->createMock(IRootFolder::class);
		$this->service = new LabResultsService(
			$this->config,
			$this->rootFolder,
			$this->createMock(IDBConnection::class),
			$this->createMock(IClientService::class),
		);
	}

	public function testSourceFolderPreferenceIsReadPerUser(): void {
		$this->config->expects($this->once())
			->method('getUserValue')
			->with('alice', 'lab_results', 'source_folder', 'Лабораторные анализы')
			->willReturn('Personal/Reports');

		$this->assertSame('Personal/Reports', $this->service->getSourceFolder('alice'));
	}

	public function testSourceFolderCannotEscapeTheUserFiles(): void {
		$this->rootFolder->expects($this->never())->method('getUserFolder');
		$this->config->expects($this->never())->method('setUserValue');

		$this->expectException(RuntimeException::class);
		$this->service->saveSourceFolder('alice', '../bob/Reports');
	}

	public function testSourceFolderMustReferToAFolderInTheCurrentUsersFiles(): void {
		$userFolder = $this->createMock(IUserFolder::class);
		$selectedFolder = $this->createMock(Folder::class);
		$this->rootFolder->expects($this->once())
			->method('getUserFolder')
			->with('alice')
			->willReturn($userFolder);
		$userFolder->expects($this->once())
			->method('get')
			->with('Reports')
			->willReturn($selectedFolder);
		$this->config->expects($this->once())
			->method('setUserValue')
			->with('alice', 'lab_results', 'source_folder', 'Reports');

		$this->assertSame(['sourceFolder' => 'Reports'], $this->service->saveSourceFolder('alice', '/Reports/'));
	}
}
