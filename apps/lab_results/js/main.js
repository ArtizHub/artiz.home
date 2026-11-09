/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

(() => {
	'use strict'

	const content = document.getElementById('lab-results-content')
	const status = document.getElementById('lab-results-status')
	const preview = document.getElementById('lab-preview-modal')
	const API = OC.generateUrl('/apps/lab_results/api/v1')
	let state = null
	let files = []
	let currentView = 'files'
	let previewUrl = null

	const escapeHtml = (value) => String(value ?? '').replace(/[&<>"']/g, (character) => ({
		'&': '&amp;',
		'<': '&lt;',
		'>': '&gt;',
		'"': '&quot;',
		"'": '&#039;',
	})[character])

	const showStatus = (message, isError = false) => {
		status.textContent = message
		status.dataset.error = String(isError)
	}

	const request = async (path, options = {}) => {
		const headers = {
			'Accept': 'application/json',
			'requesttoken': OC.requestToken,
			...options.headers,
		}
		if (options.body && typeof options.body !== 'string') {
			headers['Content-Type'] = 'application/json'
			options.body = JSON.stringify(options.body)
		}
		const response = await fetch(`${API}${path}`, {
			credentials: 'same-origin',
			...options,
			headers,
		})
		const data = await response.json()
		if (!response.ok) {
			throw new Error(data.error || `Ошибка запроса (${response.status})`)
		}
		return data
	}

	const refresh = async () => {
		;[state, files] = await Promise.all([
			request('/state'),
			request('/files'),
		])
		render()
	}

	const empty = (message) => `<p class="lab-results__empty">${escapeHtml(message)}</p>`

	const renderFiles = () => {
		if (files.length === 0) {
			return empty(`В папке «${state.sourceFolder || 'Все файлы'}» пока нет PDF-файлов.`)
		}
		return `
			<div class="lab-results__actions">
				<button type="button" class="primary" data-action="parse-selected">Запустить разбор выбранных</button>
				<span class="lab-results__muted">Максимальный размер файла — 50 МБ.</span>
			</div>
			<div class="lab-results__file-list">
				${files.map((file) => `
					<div class="lab-results__file">
						<label class="lab-results__file-details">
							<input type="checkbox" data-file-id="${file.id}">
							<span class="lab-results__file-name">${escapeHtml(file.name)}</span>
							<span class="lab-results__muted">${(file.size / 1024 / 1024).toFixed(2)} МБ</span>
						</label>
						<span class="lab-results__muted">${file.status === 'parsed'
		? `Разобран: ${file.measurementCount} показателей`
		: file.status === 'no-results' ? 'Показатели не найдены' : 'Не разбирался'}</span>
					</div>
				`).join('')}
			</div>`
	}

	const renderReview = () => {
		const cards = state.unmapped.map((item) => {
			const options = state.metrics.map((metric) => `<option value="${escapeHtml(metric.name)}">${escapeHtml(metric.name)}</option>`).join('')
			const sources = item.sources.map((source) => `
				<button type="button" class="secondary lab-results__source-button"
					data-preview-file="${source.fileId}" data-preview-page="${source.page}">
					${escapeHtml(source.fileName)}, стр. ${source.page}
				</button>`).join('')
			return `
				<section class="lab-results__review-card">
					<div class="lab-results__review-name">
						<strong>${escapeHtml(item.rawName)}</strong>
						<div class="lab-results__muted">${item.resultCount} результатов · ${escapeHtml(item.units || 'единицы не указаны')}</div>
						<details class="lab-results__sources">
							<summary>Исходные PDF (${item.sources.length})</summary>
							${sources || '<span class="lab-results__muted">Источник недоступен</span>'}
						</details>
					</div>
					<div class="lab-results__mapping">
						<select aria-label="Существующий показатель">
							<option value="">Выберите показатель</option>${options}
						</select>
						<span class="lab-results__muted">или</span>
						<input type="text" maxlength="128" placeholder="Название нового показателя" aria-label="Название показателя">
						<button type="button" class="primary" data-action="save-alias"
							data-normalized="${escapeHtml(item.normalizedName)}" data-original="${escapeHtml(item.rawName)}">Сопоставить</button>
						<button type="button" class="secondary" data-action="exclude"
							data-normalized="${escapeHtml(item.normalizedName)}" data-original="${escapeHtml(item.rawName)}">Исключить</button>
					</div>
				</section>`
		}).join('')
		const exclusions = state.excluded.length === 0 ? '' : `
			<h2>Исключённые названия</h2>
			${state.excluded.map((item) => `
				<div class="lab-results__file">
					<span>${escapeHtml(item.originalName)}</span>
					<button type="button" class="secondary" data-action="restore-exclusion"
						data-normalized="${escapeHtml(item.normalizedName)}">Вернуть в очередь</button>
				</div>`).join('')}`
		return `${cards || empty('Новых названий для сопоставления нет.')}${exclusions}`
	}

	const svgElement = (name, attributes = {}) => {
		const element = document.createElementNS('http://www.w3.org/2000/svg', name)
		for (const [key, value] of Object.entries(attributes)) {
			element.setAttribute(key, value)
		}
		return element
	}

	const buildChartSvg = (metric, series) => {
		const points = series.results.filter((item) => Number.isFinite(item.value))
		const width = 900
		const height = 220
		const margin = { top: 16, right: 24, bottom: 42, left: 52 }
		const values = points.map((point) => point.value)
		const minimum = Math.min(...values)
		const maximum = Math.max(...values)
		const spread = maximum - minimum || Math.abs(maximum) * 0.1 || 1
		const low = minimum - spread * 0.1
		const high = maximum + spread * 0.1
		const x = (index) => margin.left + (points.length === 1 ? (width - margin.left - margin.right) / 2 : index * (width - margin.left - margin.right) / (points.length - 1))
		const y = (value) => margin.top + (high - value) * (height - margin.top - margin.bottom) / (high - low)
		const path = points.map((point, index) => `${index === 0 ? 'M' : 'L'} ${x(index)} ${y(point.value)}`).join(' ')
		const svg = svgElement('svg', { viewBox: `0 0 ${width} ${height}`, role: 'img', 'aria-label': `${metric.name}, ${series.unit}` })
		svg.append(svgElement('path', { d: path, class: 'lab-results__chart-line' }))
		points.forEach((point, index) => {
			const circle = svgElement('circle', {
				cx: x(index),
				cy: y(point.value),
				r: 5,
				class: 'lab-results__chart-dot',
				tabindex: 0,
			})
			const tooltip = svgElement('title')
			tooltip.textContent = `${point.date || 'Дата не указана'}: ${point.valueRaw} ${series.unit}`
			circle.append(tooltip)
			svg.append(circle)
			const label = svgElement('text', { x: x(index), y: height - 12, 'text-anchor': 'middle', fill: 'currentColor', 'font-size': 12 })
			label.textContent = point.date || '—'
			svg.append(label)
		})
		return svg
	}

	const renderCharts = async () => {
		if (state.metrics.length === 0) {
			content.innerHTML = empty('Сначала сопоставьте названия анализов с показателями.')
			return
		}
		content.innerHTML = '<p class="lab-results__muted">Загружаем результаты…</p>'
		const charts = await Promise.all(state.metrics.map(async (metric) => {
			const chart = await request(`/metrics/${metric.id}`)
			return { metric, chart }
		}))
		content.innerHTML = charts.map(({ metric, chart }) => `
			<section class="lab-results__metric">
				<div>
					<h2>${escapeHtml(metric.name)}</h2>
					${chart.units.map((series, index) => `
						<section class="lab-results__chart">
							<h3>${escapeHtml(metric.name)} · ${escapeHtml(series.unit)}</h3>
							${series.results.some((item) => Number.isFinite(item.value))
		? `<div class="lab-results__chart-mount" data-chart="${metric.id}-${index}"></div>`
		: empty('Нет числовых значений для графика.')}
						</section>`).join('')}
				</div>
			</section>`).join('')
		for (const { metric, chart } of charts) {
			for (const [index, series] of chart.units.entries()) {
				const mount = content.querySelector(`[data-chart="${metric.id}-${index}"]`)
				if (mount) {
					const points = series.results.filter((item) => Number.isFinite(item.value))
					if (points.length > 0) {
						mount.replaceWith(buildChartSvg(metric, series))
					}
				}
			}
		}
		const tables = document.createElement('div')
		tables.innerHTML = charts.map(({ chart }) => chart.units.map((series) => `
			<section class="lab-results__table-wrap">
				<h3>${escapeHtml(chart.name)} · ${escapeHtml(series.unit)}</h3>
				<table class="lab-results__table">
					<thead><tr><th>Дата</th><th>Значение</th><th>Референс</th><th>Исходный PDF</th></tr></thead>
					<tbody>${series.results.map((item) => `
						<tr>
							<td>${escapeHtml(item.date || '—')}</td>
							<td>${escapeHtml(item.valueRaw)} ${escapeHtml(series.unit)}</td>
							<td>${escapeHtml(item.referenceRange || '—')}</td>
							<td><button type="button" class="secondary lab-results__source-button"
								data-preview-file="${item.fileId}" data-preview-page="${item.page}">
								${escapeHtml(item.fileName)}, стр. ${item.page}
							</button></td>
						</tr>`).join('')}</tbody>
				</table>
			</section>`).join('')).join('')
		content.append(tables)
	}

	const renderSettings = () => `
		<section class="lab-results__setting">
			<div>
				<h2>Папка с лабораторными PDF</h2>
				<p class="lab-results__muted">Путь относительно корня ваших файлов. По умолчанию используется папка «Лабораторные анализы».</p>
			</div>
			<div class="lab-results__setting-controls">
				<input id="lab-source-folder" type="text" maxlength="1024" value="${escapeHtml(state.sourceFolder)}" aria-label="Путь к папке с PDF">
				<button type="button" class="primary" data-action="save-folder">Сохранить</button>
			</div>
		</section>`

	const render = () => {
		document.querySelectorAll('.lab-results__tab').forEach((tab) => tab.classList.toggle('is-active', tab.dataset.view === currentView))
		if (currentView === 'files') {
			content.innerHTML = renderFiles()
		} else if (currentView === 'review') {
			content.innerHTML = renderReview()
		} else if (currentView === 'settings') {
			content.innerHTML = renderSettings()
		} else {
			void renderCharts().catch((error) => showStatus(error.message, true))
		}
	}

	const openPreview = async (fileId, page) => {
		const response = await fetch(OC.generateUrl(`/apps/lab_results/api/v1/preview/${fileId}/${page}`), {
			credentials: 'same-origin',
			headers: { 'requesttoken': OC.requestToken },
		})
		if (!response.ok) {
			throw new Error('Не удалось открыть страницу исходного PDF.')
		}
		if (previewUrl) {
			URL.revokeObjectURL(previewUrl)
		}
		previewUrl = URL.createObjectURL(await response.blob())
		preview.querySelector('img').src = previewUrl
		preview.showModal()
	}

	document.querySelectorAll('.lab-results__tab').forEach((tab) => {
		tab.addEventListener('click', () => {
			currentView = tab.dataset.view
			render()
		})
	})

	content.addEventListener('click', async (event) => {
		const previewButton = event.target.closest('[data-preview-file]')
		if (previewButton) {
			try {
				await openPreview(previewButton.dataset.previewFile, previewButton.dataset.previewPage)
			} catch (error) {
				showStatus(error.message, true)
			}
			return
		}
		const button = event.target.closest('[data-action]')
		if (!button) {
			return
		}
		try {
			const action = button.dataset.action
			if (action === 'parse-selected') {
				const selected = [...content.querySelectorAll('[data-file-id]:checked')].map((input) => Number(input.dataset.fileId))
				if (selected.length === 0) {
					showStatus('Выберите один или несколько PDF-файлов.')
					return
				}
				for (let index = 0; index < selected.length; index++) {
					showStatus(`Разбираем файл ${index + 1} из ${selected.length}…`)
					await request('/parse', { method: 'POST', body: { fileId: selected[index] } })
				}
				showStatus(`Обработано файлов: ${selected.length}.`)
				await refresh()
			} else if (action === 'save-alias') {
				const card = button.closest('.lab-results__review-card')
				const selectedMetric = card.querySelector('select').value
				const newMetric = card.querySelector('input').value.trim()
				const metricName = newMetric || selectedMetric
				if (!metricName) {
					throw new Error('Выберите существующий показатель или укажите название нового.')
				}
				await request('/aliases', {
					method: 'POST',
					body: {
						normalizedName: button.dataset.normalized,
						originalName: button.dataset.original,
						metricName,
					},
				})
				showStatus('Сопоставление сохранено.')
				await refresh()
			} else if (action === 'exclude') {
				await request('/exclusions', {
					method: 'POST',
					body: { normalizedName: button.dataset.normalized, originalName: button.dataset.original },
				})
				showStatus('Название исключено из очереди.')
				await refresh()
			} else if (action === 'restore-exclusion') {
				await request(`/exclusions/${encodeURIComponent(button.dataset.normalized)}`, { method: 'DELETE' })
				showStatus('Название возвращено в очередь.')
				await refresh()
			} else if (action === 'save-folder') {
				const sourceFolder = content.querySelector('#lab-source-folder').value
				await request('/source-folder', { method: 'PUT', body: { sourceFolder } })
				showStatus('Папка сохранена.')
				await refresh()
			}
		} catch (error) {
			showStatus(error.message, true)
		}
	})

	preview.addEventListener('click', (event) => {
		if (event.target === preview) {
			preview.close()
		}
	})
	preview.addEventListener('close', () => {
		if (previewUrl) {
			URL.revokeObjectURL(previewUrl)
			previewUrl = null
		}
	})

	refresh().catch((error) => {
		showStatus(error.message, true)
		content.innerHTML = empty('Не удалось загрузить данные приложения.')
	})
})()
