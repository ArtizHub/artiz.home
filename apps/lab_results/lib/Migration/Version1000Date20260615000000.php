<?php

declare(strict_types=1);

/**
 * SPDX-FileCopyrightText: 2026 ArtizHub contributors
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

namespace OCA\LabResults\Migration;

use Closure;
use OCP\DB\ISchemaWrapper;
use OCP\DB\Types;
use OCP\Migration\IOutput;
use OCP\Migration\SimpleMigrationStep;

class Version1000Date20260615000000 extends SimpleMigrationStep {
	public function changeSchema(IOutput $output, Closure $schemaClosure, array $options): ?ISchemaWrapper {
		$schema = $schemaClosure();

		$this->createTable($schema, 'lab_metrics', [
			'id' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true, 'autoincrement' => true],
			'user_id' => ['type' => Types::STRING, 'length' => 64],
			'name' => ['type' => Types::STRING, 'length' => 128],
		], [['user_id', 'name']]);

		$this->createTable($schema, 'lab_aliases', [
			'id' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true, 'autoincrement' => true],
			'user_id' => ['type' => Types::STRING, 'length' => 64],
			'normalized_name' => ['type' => Types::STRING, 'length' => 255],
			'original_name' => ['type' => Types::STRING, 'length' => 255],
			'metric_id' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true],
		], [['user_id', 'normalized_name']]);

		$this->createTable($schema, 'lab_excluded', [
			'id' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true, 'autoincrement' => true],
			'user_id' => ['type' => Types::STRING, 'length' => 64],
			'normalized_name' => ['type' => Types::STRING, 'length' => 255],
			'original_name' => ['type' => Types::STRING, 'length' => 255],
		], [['user_id', 'normalized_name']]);

		$this->createTable($schema, 'lab_files', [
			'id' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true, 'autoincrement' => true],
			'user_id' => ['type' => Types::STRING, 'length' => 64],
			'file_id' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true],
			'name' => ['type' => Types::STRING, 'length' => 255],
			'etag' => ['type' => Types::STRING, 'length' => 255],
			'mtime' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true],
			'size' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true],
			'imported_at' => ['type' => Types::DATETIME],
			'measurement_count' => ['type' => Types::INTEGER],
			'status' => ['type' => Types::STRING, 'length' => 20],
		], [['user_id', 'file_id']]);

		$this->createTable($schema, 'lab_measurements', [
			'id' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true, 'autoincrement' => true],
			'user_id' => ['type' => Types::STRING, 'length' => 64],
			'file_id' => ['type' => Types::BIGINT, 'length' => 20, 'unsigned' => true],
			'page' => ['type' => Types::INTEGER],
			'row_index' => ['type' => Types::INTEGER],
			'raw_name' => ['type' => Types::STRING, 'length' => 255],
			'normalized_name' => ['type' => Types::STRING, 'length' => 255],
			'value_raw' => ['type' => Types::STRING, 'length' => 64],
			'value' => ['type' => Types::FLOAT, 'notnull' => false],
			'unit' => ['type' => Types::STRING, 'length' => 64],
			'reference_range' => ['type' => Types::STRING, 'length' => 128],
			'flag' => ['type' => Types::STRING, 'length' => 32],
			'observed_date' => ['type' => Types::DATE, 'notnull' => false],
		], [['user_id', 'file_id', 'page', 'row_index']]);

		return $schema;
	}

	/**
	 * @param array<string, array<string, mixed>> $columns
	 * @param list<list<string>> $uniqueIndexes
	 */
	private function createTable(ISchemaWrapper $schema, string $name, array $columns, array $uniqueIndexes): void {
		if ($schema->hasTable($name)) {
			return;
		}

		$table = $schema->createTable($name);
		foreach ($columns as $columnName => $definition) {
			$type = $definition['type'];
			unset($definition['type']);
			$table->addColumn($columnName, $type, array_merge([
				'notnull' => true,
			], $definition));
		}
		$table->setPrimaryKey(['id']);
		foreach ($uniqueIndexes as $index => $columns) {
			$table->addUniqueIndex($columns, substr($name . '_uniq_' . $index, 0, 30));
		}
	}
}
