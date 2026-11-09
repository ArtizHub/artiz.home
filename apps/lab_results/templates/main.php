<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

?>
<div id="lab-results-app" class="lab-results">
	<div class="lab-results__workspace">
		<aside id="lab-results-sidebar" class="lab-results__sidebar">
			<nav class="lab-results__navigation" aria-label="Разделы приложения">
				<button type="button" class="lab-results__navigation-item is-active" data-view="files">Выбор PDF</button>
				<button type="button" class="lab-results__navigation-item" data-view="review">Сопоставление</button>
				<button type="button" class="lab-results__navigation-item" data-view="charts">Графики</button>
			</nav>
		</aside>
		<section class="lab-results__main">
			<header class="lab-results__toolbar">
				<button type="button" class="lab-results__sidebar-toggle" aria-controls="lab-results-sidebar">
					<svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true">
						<path fill="currentColor" d="M20 4H4A2 2 0 0 0 2 6V18A2 2 0 0 0 4 20H20A2 2 0 0 0 22 18V6A2 2 0 0 0 20 4M20 18H9V6H20Z"/>
					</svg>
				</button>
				<div id="lab-results-status" class="lab-results__status" role="status" aria-live="polite"></div>
			</header>
			<main id="lab-results-content" class="lab-results__content"></main>
		</section>
	</div>
	<dialog id="lab-preview-modal" class="lab-results__preview">
		<form method="dialog"><button class="lab-results__close" aria-label="Закрыть">×</button></form>
		<img alt="Страница исходного лабораторного отчёта">
	</dialog>
</div>
