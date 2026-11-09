<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OCA\LabResults\Settings;

use OCA\LabResults\AppInfo\Application;
use OCP\IL10N;
use OCP\IURLGenerator;
use OCP\Settings\IIconSection;

class PersonalSection implements IIconSection {
	public function __construct(
		private IURLGenerator $urlGenerator,
		private IL10N $l10n,
	) {
	}

	public function getIcon(): string {
		return $this->urlGenerator->imagePath(Application::APP_ID, 'lab.svg');
	}

	public function getID(): string {
		return Application::APP_ID;
	}

	public function getName(): string {
		return $this->l10n->t('Результаты анализов');
	}

	public function getPriority(): int {
		return 80;
	}
}
