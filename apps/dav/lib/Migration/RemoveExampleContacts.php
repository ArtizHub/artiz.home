<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OCA\DAV\Migration;

use OCA\DAV\CardDAV\CardDavBackend;
use OCA\DAV\Service\ExampleContactService;
use OCP\Files\AppData\IAppDataFactory;
use OCP\Files\NotFoundException;
use OCP\IAppConfig;
use OCP\IDBConnection;
use OCP\Migration\IOutput;
use OCP\Migration\IRepairStep;
use Psr\Log\LoggerInterface;

class RemoveExampleContacts implements IRepairStep {
	public function __construct(
		private readonly IDBConnection $db,
		private readonly CardDavBackend $cardDav,
		private readonly ExampleContactService $exampleContactService,
		private readonly IAppConfig $appConfig,
		private readonly IAppDataFactory $appDataFactory,
		private readonly LoggerInterface $logger,
	) {
	}

	#[\Override]
	public function getName(): string {
		return 'Remove example contacts and disable their creation';
	}

	#[\Override]
	public function run(IOutput $output): void {
		$this->exampleContactService->setDefaultContactEnabled(false);

		$query = $this->db->getQueryBuilder();
		$query->select('id')
			->from('addressbooks')
			->where($query->expr()->like(
				'principaluri',
				$query->createNamedParameter('principals/users/%'),
			));
		$result = $query->executeQuery();

		$removed = 0;
		while (($addressBookId = $result->fetchOne()) !== false) {
			try {
				if ($this->cardDav->deleteCard((int)$addressBookId, ExampleContactService::DEFAULT_CONTACT_URI)) {
					$removed++;
				}
			} catch (\Exception $e) {
				$this->logger->error('Could not remove example contact', ['exception' => $e]);
			}
		}
		$result->closeCursor();

		if ($this->appConfig->hasKey('dav', 'hasCustomDefaultContact')) {
			$this->appConfig->deleteKey('dav', 'hasCustomDefaultContact');
		}

		try {
			$this->appDataFactory->get('dav')
				->getFolder('defaultContact')
				->delete();
		} catch (NotFoundException) {
			// No template was ever stored
		} catch (\Exception $e) {
			$this->logger->error('Could not remove default contact template', ['exception' => $e]);
		}

		$output->info(sprintf('%d example contact(s) have been removed', $removed));
	}
}
