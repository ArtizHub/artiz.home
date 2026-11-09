<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OCA\LabResults\Settings;

use OCA\LabResults\AppInfo\Application;
use OCP\AppFramework\Http\TemplateResponse;
use OCP\IConfig;
use OCP\IUserSession;
use OCP\Settings\ISettings;
use OCP\Util;

class Personal implements ISettings {
	public function __construct(
		private IConfig $config,
		private IUserSession $userSession,
	) {
	}

	public function getForm(): TemplateResponse {
		$user = $this->userSession->getUser();
		$sourceFolder = $user === null ? 'Лабораторные анализы' : $this->config->getUserValue(
			$user->getUID(),
			Application::APP_ID,
			'source_folder',
			'Лабораторные анализы',
		);
		Util::addStyle(Application::APP_ID, 'settings-personal');
		Util::addScript(Application::APP_ID, 'settings-personal');

		return new TemplateResponse(Application::APP_ID, 'settings-personal', [
			'sourceFolder' => $sourceFolder,
		]);
	}

	public function getSection(): string {
		return Application::APP_ID;
	}

	public function getPriority(): int {
		return 10;
	}
}
