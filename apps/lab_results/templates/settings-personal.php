<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

?>
<div id="lab-results-personal-settings" class="lab-results-settings">
	<h2>Папка с лабораторными PDF</h2>
	<p>Укажите путь относительно корня ваших файлов. По умолчанию используется папка «Лабораторные анализы».</p>
	<form id="lab-results-folder-form">
		<label for="lab-results-source-folder">Папка с анализами</label>
		<input id="lab-results-source-folder" type="text" maxlength="1024" value="<?php p($_['sourceFolder']); ?>">
		<button type="submit" class="primary">Сохранить</button>
		<span id="lab-results-settings-status" role="status" aria-live="polite"></span>
	</form>
</div>
