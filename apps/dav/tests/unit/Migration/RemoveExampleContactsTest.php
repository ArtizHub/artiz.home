<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OCA\DAV\Tests\unit\Migration;

use OCA\DAV\CardDAV\CardDavBackend;
use OCA\DAV\Migration\RemoveExampleContacts;
use OCA\DAV\Service\ExampleContactService;
use OCP\DB\IResult;
use OCP\DB\QueryBuilder\IExpressionBuilder;
use OCP\DB\QueryBuilder\IQueryBuilder;
use OCP\Files\AppData\IAppDataFactory;
use OCP\Files\IAppData;
use OCP\Files\NotFoundException;
use OCP\Files\SimpleFS\ISimpleFolder;
use OCP\IAppConfig;
use OCP\IDBConnection;
use OCP\Migration\IOutput;
use PHPUnit\Framework\MockObject\MockObject;
use Psr\Log\LoggerInterface;
use Test\TestCase;

class RemoveExampleContactsTest extends TestCase {
	private IDBConnection&MockObject $db;
	private CardDavBackend&MockObject $cardDav;
	private ExampleContactService&MockObject $exampleContactService;
	private IAppConfig&MockObject $appConfig;
	private IAppDataFactory&MockObject $appDataFactory;
	private LoggerInterface&MockObject $logger;
	private IOutput&MockObject $output;

	private RemoveExampleContacts $step;

	protected function setUp(): void {
		parent::setUp();

		$this->db = $this->createMock(IDBConnection::class);
		$this->cardDav = $this->createMock(CardDavBackend::class);
		$this->exampleContactService = $this->createMock(ExampleContactService::class);
		$this->appConfig = $this->createMock(IAppConfig::class);
		$this->appDataFactory = $this->createMock(IAppDataFactory::class);
		$this->logger = $this->createMock(LoggerInterface::class);
		$this->output = $this->createMock(IOutput::class);

		$this->step = new RemoveExampleContacts(
			$this->db,
			$this->cardDav,
			$this->exampleContactService,
			$this->appConfig,
			$this->appDataFactory,
			$this->logger,
		);
	}

	public function testGetName(): void {
		self::assertEquals(
			'Remove example contacts and disable their creation',
			$this->step->getName(),
		);
	}

	public function testRunRemovesExampleContacts(): void {
		$this->exampleContactService->expects($this->once())
			->method('setDefaultContactEnabled')
			->with(false);

		$qb = $this->createMock(IQueryBuilder::class);
		$expr = $this->createMock(IExpressionBuilder::class);
		$result = $this->createMock(IResult::class);

		$this->db->method('getQueryBuilder')->willReturn($qb);
		$qb->method('select')->willReturn($qb);
		$qb->method('from')->with('addressbooks')->willReturn($qb);
		$qb->method('expr')->willReturn($expr);
		$qb->method('createNamedParameter')->willReturn('parameter');
		$qb->method('where')->willReturn($qb);
		$qb->method('executeQuery')->willReturn($result);

		$result->method('fetchOne')
			->willReturnOnConsecutiveCalls(5, 6, false);
		$result->expects($this->once())->method('closeCursor');

		$this->cardDav->expects($this->exactly(2))
			->method('deleteCard')
			->with(
				$this->anything(),
				ExampleContactService::DEFAULT_CONTACT_URI,
			)
			->willReturnOnConsecutiveCalls(true, false);

		$this->appConfig->method('hasKey')
			->with('dav', 'hasCustomDefaultContact')
			->willReturn(true);
		$this->appConfig->expects($this->once())
			->method('deleteKey')
			->with('dav', 'hasCustomDefaultContact');

		$folder = $this->createMock(ISimpleFolder::class);
		$folder->expects($this->once())->method('delete');
		$appData = $this->createMock(IAppData::class);
		$appData->method('getFolder')->with('defaultContact')->willReturn($folder);
		$this->appDataFactory->method('get')->with('dav')->willReturn($appData);

		$this->logger->expects($this->never())->method('error');

		$this->output->expects($this->once())
			->method('info')
			->with('1 example contact(s) have been removed');

		$this->step->run($this->output);
	}

	public function testRunWithoutStoredTemplate(): void {
		$qb = $this->createMock(IQueryBuilder::class);
		$expr = $this->createMock(IExpressionBuilder::class);
		$result = $this->createMock(IResult::class);

		$this->db->method('getQueryBuilder')->willReturn($qb);
		$qb->method('select')->willReturn($qb);
		$qb->method('from')->willReturn($qb);
		$qb->method('expr')->willReturn($expr);
		$qb->method('createNamedParameter')->willReturn('parameter');
		$qb->method('where')->willReturn($qb);
		$qb->method('executeQuery')->willReturn($result);
		$result->method('fetchOne')->willReturn(false);

		$this->cardDav->expects($this->never())->method('deleteCard');

		$this->appConfig->method('hasKey')->willReturn(false);
		$this->appConfig->expects($this->never())->method('deleteKey');

		$appData = $this->createMock(IAppData::class);
		$appData->method('getFolder')->willThrowException(new NotFoundException());
		$this->appDataFactory->method('get')->willReturn($appData);

		$this->logger->expects($this->never())->method('error');

		$this->output->expects($this->once())
			->method('info')
			->with('0 example contact(s) have been removed');

		$this->step->run($this->output);
	}
}
