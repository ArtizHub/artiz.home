/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

(() => {
	'use strict'

	const content = document.getElementById('lab-results-content')
	const status = document.getElementById('lab-results-status')
	const preview = document.getElementById('lab-preview-modal')
	const workspace = document.querySelector('.lab-results__workspace')
	const sidebarToggle = document.querySelector('.lab-results__sidebar-toggle')
	const API = OC.generateUrl('/apps/lab_results/api/v1')
	const sidebarPreferenceKey = 'lab-results-sidebar-collapsed'
	let state = null
	let files = []
	let fileFilter = 'all'
	const selectedFileIds = new Set()
	let currentView = 'files'
	let previewUrl = null
	let sidebarCollapsed = window.matchMedia('(max-width: 700px)').matches
		|| localStorage.getItem(sidebarPreferenceKey) === 'true'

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

	const getVisibleFiles = () => files.filter((file) => {
		if (fileFilter === 'new') {
			return !file.status
		}
		if (fileFilter === 'parsed') {
			return Boolean(file.status)
		}
		return true
	})

	const updateSelectAllCheckbox = () => {
		const selectAll = content.querySelector('[data-select-all-files]')
		if (!(selectAll instanceof HTMLInputElement)) {
			return
		}
		const visibleFiles = getVisibleFiles()
		const selectedCount = visibleFiles.filter((file) => selectedFileIds.has(file.id)).length
		selectAll.checked = visibleFiles.length > 0 && selectedCount === visibleFiles.length
		selectAll.indeterminate = selectedCount > 0 && selectedCount < visibleFiles.length
	}

	const renderFiles = () => {
		if (files.length === 0) {
			return empty(`В папке «${state.sourceFolder || 'Все файлы'}» пока нет PDF-файлов.`)
		}
		const visibleFiles = getVisibleFiles()
		const allVisibleSelected = visibleFiles.length > 0 && visibleFiles.every((file) => selectedFileIds.has(file.id))
		return `
			<div class="lab-results__actions">
				<button type="button" class="primary" data-action="parse-selected">Запустить разбор выбранных</button>
				<span class="lab-results__muted">Максимальный размер файла — 50 МБ.</span>
			</div>
			<div class="lab-results__file-controls">
				<label class="lab-results__select-all">
					<input type="checkbox" data-select-all-files ${allVisibleSelected ? 'checked' : ''} ${visibleFiles.length === 0 ? 'disabled' : ''}>
					<span>Выбрать все ${visibleFiles.length === 0 ? '' : `(${visibleFiles.length})`}</span>
				</label>
				<label class="lab-results__filter">
					<span>Показать</span>
					<select data-file-filter aria-label="Фильтр PDF-файлов">
						<option value="all" ${fileFilter === 'all' ? 'selected' : ''}>Все файлы (${files.length})</option>
						<option value="new" ${fileFilter === 'new' ? 'selected' : ''}>Новые (${files.filter((file) => !file.status).length})</option>
						<option value="parsed" ${fileFilter === 'parsed' ? 'selected' : ''}>Разобранные (${files.filter((file) => Boolean(file.status)).length})</option>
					</select>
				</label>
			</div>
			<div class="lab-results__file-list">
				${visibleFiles.length === 0
		? empty(fileFilter === 'new' ? 'Новых PDF-файлов нет.' : 'Разобранных PDF-файлов нет.')
		: visibleFiles.map((file) => `
					<div class="lab-results__file">
						<label class="lab-results__file-details">
							<input type="checkbox" data-file-id="${file.id}" ${selectedFileIds.has(file.id) ? 'checked' : ''}>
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
						<input type="text" maxlength="128" value="${escapeHtml(item.rawName)}" placeholder="Название нового показателя" aria-label="Название показателя">
						<button type="button" class="primary" data-action="save-alias"
							data-normalized="${escapeHtml(item.normalizedName)}" data-original="${escapeHtml(item.rawName)}">Сопоставить</button>
						<button type="button" class="secondary" data-action="exclude"
							data-normalized="${escapeHtml(item.normalizedName)}" data-original="${escapeHtml(item.rawName)}">Исключить</button>
					</div>
				</section>`
		}).join('')
		const exclusions = `
			<details class="lab-results__exclusions" ${state.unmapped.length === 0 && state.excluded.length > 0 ? 'open' : ''}>
				<summary>Исключённые названия (${state.excluded.length})</summary>
				${state.excluded.length === 0
		? empty('Исключённых названий нет.')
		: state.excluded.map((item) => `
					<div class="lab-results__file">
						<span class="lab-results__excluded-name">${escapeHtml(item.originalName)}</span>
						<button type="button" class="secondary" data-action="restore-exclusion"
							data-normalized="${escapeHtml(item.normalizedName)}">Вернуть в очередь</button>
					</div>`).join('')}
			</details>`
		return `${exclusions}${cards || empty('Новых названий для сопоставления нет.')}`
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
		const height = 280
		const margin = { top: 20, right: 24, bottom: 48, left: 76 }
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
		const gridLines = 5
		for (let index = 0; index <= gridLines; index++) {
			const value = high - (high - low) * index / gridLines
			const position = y(value)
			svg.append(svgElement('line', {
				x1: margin.left,
				y1: position,
				x2: width - margin.right,
				y2: position,
				class: 'lab-results__chart-grid',
			}))
			const label = svgElement('text', {
				x: margin.left - 10,
				y: position + 4,
				'text-anchor': 'end',
				class: 'lab-results__chart-axis-label',
			})
			label.textContent = new Intl.NumberFormat(undefined, { maximumSignificantDigits: 4 }).format(value)
			svg.append(label)
		}
		const yAxisLabel = svgElement('text', {
			x: 18,
			y: height / 2,
			'text-anchor': 'middle',
			class: 'lab-results__chart-axis-title',
			transform: `rotate(-90 18 ${height / 2})`,
		})
		yAxisLabel.textContent = series.unit
		svg.append(yAxisLabel)
		svg.append(svgElement('path', { d: path, class: 'lab-results__chart-line' }))
		const tickCount = Math.min(points.length, 6)
		const tickIndexes = new Set(Array.from({ length: tickCount }, (_, tick) => Math.round(tick * (points.length - 1) / Math.max(tickCount - 1, 1))))
		points.forEach((point, index) => {
			const circle = svgElement('circle', {
				cx: x(index),
				cy: y(point.value),
				r: 5,
				class: 'lab-results__chart-dot',
				tabindex: 0,
				role: 'button',
				'aria-label': `Открыть источник: ${point.date || 'дата не указана'}, ${point.valueRaw} ${series.unit}`,
				'data-preview-file': point.fileId,
				'data-preview-page': point.page,
			})
			const tooltip = svgElement('title')
			tooltip.textContent = `${point.date || 'Дата не указана'}: ${point.valueRaw} ${series.unit}`
			circle.append(tooltip)
			svg.append(circle)
			if (!tickIndexes.has(index)) {
				return
			}
			const label = svgElement('text', { x: x(index), y: height - 12, 'text-anchor': 'middle', class: 'lab-results__chart-axis-label' })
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
	}

	const render = () => {
		document.querySelectorAll('.lab-results__navigation-item').forEach((item) => {
			const selected = item.dataset.view === currentView
			item.classList.toggle('is-active', selected)
			if (selected) {
				item.setAttribute('aria-current', 'page')
			} else {
				item.removeAttribute('aria-current')
			}
		})
		if (currentView === 'files') {
			content.innerHTML = renderFiles()
			updateSelectAllCheckbox()
		} else if (currentView === 'review') {
			content.innerHTML = renderReview()
		} else {
			void renderCharts().catch((error) => showStatus(error.message, true))
		}
	}

	const updateSidebar = () => {
		workspace.classList.toggle('sidebar-collapsed', sidebarCollapsed)
		sidebarToggle.setAttribute('aria-expanded', String(!sidebarCollapsed))
		sidebarToggle.setAttribute('aria-label', sidebarCollapsed ? 'Показать меню' : 'Скрыть меню')
		sidebarToggle.title = sidebarCollapsed ? 'Показать меню' : 'Скрыть меню'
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

	document.querySelectorAll('.lab-results__navigation-item').forEach((item) => {
		item.addEventListener('click', () => {
			currentView = item.dataset.view
			render()
			if (window.matchMedia('(max-width: 700px)').matches) {
				sidebarCollapsed = true
				localStorage.setItem(sidebarPreferenceKey, 'true')
				updateSidebar()
			}
		})
	})

	sidebarToggle.addEventListener('click', () => {
		sidebarCollapsed = !sidebarCollapsed
		localStorage.setItem(sidebarPreferenceKey, String(sidebarCollapsed))
		updateSidebar()
	})
	updateSidebar()

	content.addEventListener('click', async (event) => {
		const previewButton = event.target instanceof Element
			? event.target.closest('[data-preview-file]')
			: null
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
				const selected = [...selectedFileIds]
				if (selected.length === 0) {
					showStatus('Выберите один или несколько PDF-файлов.')
					return
				}
				for (let index = 0; index < selected.length; index++) {
					showStatus(`Разбираем файл ${index + 1} из ${selected.length}…`)
					await request('/parse', { method: 'POST', body: { fileId: selected[index] } })
					selectedFileIds.delete(selected[index])
				}
				showStatus(`Обработано файлов: ${selected.length}.`)
				await refresh()
			} else if (action === 'save-alias') {
				const card = button.closest('.lab-results__review-card')
				const selectedMetric = card.querySelector('select').value
				const newMetric = card.querySelector('input').value.trim()
				const metricName = selectedMetric || newMetric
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
				await request('/exclusions', { method: 'DELETE', body: { normalizedName: button.dataset.normalized } })
				showStatus('Название возвращено в очередь.')
				await refresh()
			}
		} catch (error) {
			showStatus(error.message, true)
		}
	})

	content.addEventListener('keydown', async (event) => {
		if (!(event.target instanceof SVGElement)
			|| !event.target.matches('.lab-results__chart-dot')
			|| !['Enter', ' '].includes(event.key)) {
			return
		}
		event.preventDefault()
		try {
			await openPreview(event.target.dataset.previewFile, event.target.dataset.previewPage)
		} catch (error) {
			showStatus(error.message, true)
		}
	})

	content.addEventListener('change', (event) => {
		if (!(event.target instanceof HTMLInputElement || event.target instanceof HTMLSelectElement)) {
			return
		}
		if (event.target.matches('[data-file-filter]')) {
			fileFilter = event.target.value
			content.innerHTML = renderFiles()
			updateSelectAllCheckbox()
		} else if (event.target.matches('[data-select-all-files]')) {
			for (const file of getVisibleFiles()) {
				if (event.target.checked) {
					selectedFileIds.add(file.id)
				} else {
					selectedFileIds.delete(file.id)
				}
			}
			content.innerHTML = renderFiles()
			updateSelectAllCheckbox()
		} else if (event.target.matches('[data-file-id]')) {
			const fileId = Number(event.target.dataset.fileId)
			if (event.target.checked) {
				selectedFileIds.add(fileId)
			} else {
				selectedFileIds.delete(fileId)
			}
			updateSelectAllCheckbox()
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
