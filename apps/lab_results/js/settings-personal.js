/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

(() => {
	'use strict'

	const form = document.getElementById('lab-results-folder-form')
	if (!form) {
		return
	}

	const status = document.getElementById('lab-results-settings-status')
	form.addEventListener('submit', async (event) => {
		event.preventDefault()
		status.textContent = ''
		try {
			const response = await fetch(OC.generateUrl('/apps/lab_results/api/v1/source-folder'), {
				method: 'PUT',
				credentials: 'same-origin',
				headers: {
					'Accept': 'application/json',
					'Content-Type': 'application/json',
					'requesttoken': OC.requestToken,
				},
				body: JSON.stringify({
					sourceFolder: document.getElementById('lab-results-source-folder').value,
				}),
			})
			const result = await response.json()
			if (!response.ok) {
				throw new Error(result.error || `Ошибка запроса (${response.status})`)
			}
			status.textContent = 'Папка сохранена.'
		} catch (error) {
			status.textContent = error.message
		}
	})
})()
