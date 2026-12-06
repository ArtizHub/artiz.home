-- SPDX-FileCopyrightText: 2026 ArtizHub contributors
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Exports the medi_cloud data of one account as a single JSON document for
-- ./artiz-dev.sh seed. Run with psql -tA and pass the schema and the account:
--
--   psql -v schema=medicloud -v user_id=izotov-a -tA -f extract-dev-fixtures.sql
--
-- Only reports that produced measurements are exported: the files without
-- results are mail attachments and other documents that were never parsed.

SET search_path TO :"schema", public;

SELECT json_build_object(
	'source', json_build_object(
		'user', :'user_id',
		'generatedAt', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
		'folder', (
			SELECT configvalue
			FROM oc_preferences
			WHERE userid = :'user_id' AND appid = 'medi_cloud' AND configkey = 'source_folder'
		)
	),
	'metrics', (
		SELECT coalesce(json_agg(json_build_object(
			'name', m.name,
			'description', m.description,
			'descriptionLow', m.description_low,
			'descriptionHigh', m.description_high,
			'seeded', m.seeded
		) ORDER BY m.name), '[]'::json)
		FROM oc_medi_metrics m
	),
	'aliases', (
		SELECT coalesce(json_agg(json_build_object(
			'normalizedName', a.normalized_name,
			'originalName', a.original_name,
			'metricName', met.name,
			'source', a.source
		) ORDER BY a.normalized_name), '[]'::json)
		FROM oc_medi_aliases a
		JOIN oc_medi_metrics met ON met.id = a.metric_id
		WHERE a.user_id = :'user_id'
	),
	'excluded', (
		SELECT coalesce(json_agg(json_build_object(
			'normalizedName', e.normalized_name,
			'originalName', e.original_name
		) ORDER BY e.normalized_name), '[]'::json)
		FROM oc_medi_excluded e
		WHERE e.user_id = :'user_id'
	),
	'groups', (
		SELECT coalesce(json_agg(json_build_object(
			'name', g.name,
			'description', g.description,
			'metrics', (
				SELECT coalesce(json_agg(met.name ORDER BY met.name), '[]'::json)
				FROM oc_medi_group_metrics gm
				JOIN oc_medi_metrics met ON met.id = gm.metric_id
				WHERE gm.group_id = g.id AND gm.user_id = g.user_id
			)
		) ORDER BY g.name), '[]'::json)
		FROM oc_medi_groups g
		WHERE g.user_id = :'user_id'
	),
	'metricSettings', (
		SELECT coalesce(json_agg(json_build_object(
			'metricName', met.name,
			'favorite', s.favorite,
			'referenceLow', s.reference_low,
			'referenceHigh', s.reference_high,
			'referenceUnit', s.reference_unit
		) ORDER BY met.name), '[]'::json)
		FROM oc_medi_metric_settings s
		JOIN oc_medi_metrics met ON met.id = s.metric_id
		WHERE s.user_id = :'user_id'
	),
	'unitMerges', (
		SELECT coalesce(json_agg(json_build_object(
			'metricName', met.name,
			'sourceUnit', u.source_unit,
			'targetUnit', u.target_unit
		) ORDER BY met.name, u.source_unit), '[]'::json)
		FROM oc_medi_unit_merges u
		JOIN oc_medi_metrics met ON met.id = u.metric_id
		WHERE u.user_id = :'user_id'
	),
	'files', (
		SELECT coalesce(json_agg(json_build_object(
			'name', f.name,
			'etag', f.etag,
			'mtime', f.mtime,
			'size', f.size,
			'importedAt', to_char(f.imported_at, 'YYYY-MM-DD"T"HH24:MI:SS'),
			'measurementCount', f.measurement_count,
			'status', f.status,
			'observedDate', (
				SELECT max(m.observed_date)
				FROM oc_medi_measurements m
				WHERE m.user_id = f.user_id AND m.file_id = f.file_id
			),
			'measurements', (
				SELECT coalesce(json_agg(json_build_object(
					'page', m.page,
					'rowIndex', m.row_index,
					'rawName', m.raw_name,
					'normalizedName', m.normalized_name,
					'valueRaw', m.value_raw,
					'value', m.value,
					'valueNormalized', m.value_normalized,
					'unit', m.unit,
					'unitNormalized', m.unit_normalized,
					'referenceRange', m.reference_range,
					'referenceLow', m.reference_low,
					'referenceHigh', m.reference_high,
					'flag', m.flag,
					'observedDate', m.observed_date,
					'editedAt', to_char(m.edited_at, 'YYYY-MM-DD"T"HH24:MI:SS'),
					'deletedAt', to_char(m.deleted_at, 'YYYY-MM-DD"T"HH24:MI:SS')
				) ORDER BY m.page, m.row_index), '[]'::json)
				FROM oc_medi_measurements m
				WHERE m.user_id = f.user_id AND m.file_id = f.file_id
			)
		) ORDER BY f.name), '[]'::json)
		FROM oc_medi_files f
		WHERE f.user_id = :'user_id' AND f.measurement_count > 0
	)
) AS snapshot;
