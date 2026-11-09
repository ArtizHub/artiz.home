<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

?>
<div id="lab-results-app" class="lab-results">
	<header class="lab-results__header">
		<div>
			<h1>Результаты анализов</h1>
			<p>Личные результаты из ваших PDF-файлов</p>
		</div>
		<div id="lab-results-status" class="lab-results__status" role="status" aria-live="polite"></div>
	</header>
	<nav class="lab-results__tabs" aria-label="Разделы приложения">
		<button type="button" class="lab-results__tab is-active" data-view="files">PDF-файлы</button>
		<button type="button" class="lab-results__tab" data-view="review">Сопоставление</button>
		<button type="button" class="lab-results__tab" data-view="charts">Результаты и графики</button>
		<button type="button" class="lab-results__tab" data-view="settings">Настройки</button>
	</nav>
	<main id="lab-results-content" class="lab-results__content"></main>
	<dialog id="lab-preview-modal" class="lab-results__preview">
		<form method="dialog"><button class="lab-results__close" aria-label="Закрыть">×</button></form>
		<img alt="Страница исходного лабораторного отчёта">
	</dialog>
</div>
