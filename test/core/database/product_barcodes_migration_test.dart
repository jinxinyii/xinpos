import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:xinpos/core/database/app_database.dart';

void main() {
  group('Product barcode schema migration v10', () {
    test('preserves business-scoped barcodes from the v9 schema', () async {
      final directory = await Directory.systemTemp.createTemp(
        'xinpos_barcode_migration_v9_',
      );
      addTearDown(() => directory.delete(recursive: true));

      final database = await _openVersion9Database(
        '${directory.path}${Platform.pathSeparator}xinpos_test.sqlite',
        includeBusinessId: true,
      );
      addTearDown(database.close);

      final barcodes = await (database.select(
        database.productBarcodes,
      )..orderBy([(row) => OrderingTerm.asc(row.id)])).get();

      expect(barcodes, hasLength(2));
      expect(barcodes.map((row) => (row.id, row.businessId, row.barcode)), [
        ('barcode-default', 'default', '890100000001'),
        ('barcode-second', 'second-business', '890100000001'),
      ]);

      final foreignKeyViolations = await database
          .customSelect('PRAGMA foreign_key_check')
          .get();
      expect(foreignKeyViolations, isEmpty);
    });

    test('derives business ownership from products when the legacy table lacks business_id', () async {
      final directory = await Directory.systemTemp.createTemp(
        'xinpos_barcode_migration_legacy_',
      );
      addTearDown(() => directory.delete(recursive: true));

      final database = await _openVersion9Database(
        '${directory.path}${Platform.pathSeparator}xinpos_test.sqlite',
        includeBusinessId: false,
      );
      addTearDown(database.close);

      final barcodes = await (database.select(
        database.productBarcodes,
      )..orderBy([(row) => OrderingTerm.asc(row.id)])).get();

      expect(barcodes, hasLength(2));
      expect(barcodes.map((row) => (row.id, row.businessId, row.barcode)), [
        ('barcode-default', 'default', '890100000001'),
        ('barcode-second', 'second-business', '890100000001'),
      ]);

      final foreignKeyViolations = await database
          .customSelect('PRAGMA foreign_key_check')
          .get();
      expect(foreignKeyViolations, isEmpty);
    });
  });
}

Future<AppDatabase> _openVersion9Database(
  String databasePath, {
  required bool includeBusinessId,
}) async {
  var database = AppDatabase.forTesting(NativeDatabase(File(databasePath)));

  await database.customSelect('SELECT 1').get();

  await database
      .into(database.products)
      .insert(
        ProductsCompanion.insert(
          businessId: const Value('default'),
          id: 'product-default',
          name: 'Default business product',
          costPriceCentavos: 1000,
          sellingPriceCentavos: 1500,
          createdAt: 1,
          updatedAt: 1,
        ),
      );

  await database
      .into(database.products)
      .insert(
        ProductsCompanion.insert(
          businessId: const Value('second-business'),
          id: 'product-second',
          name: 'Second business product',
          costPriceCentavos: 1000,
          sellingPriceCentavos: 1500,
          createdAt: 1,
          updatedAt: 1,
        ),
      );

  await database.close();

  final legacyDatabase = sqlite.sqlite3.open(databasePath);

  legacyDatabase.execute('DROP TABLE product_barcodes');

  if (includeBusinessId) {
    legacyDatabase.execute(
      'CREATE TABLE product_barcodes ('
      'business_id TEXT NOT NULL DEFAULT \'default\', '
      'id TEXT NOT NULL PRIMARY KEY, '
      'product_id TEXT NOT NULL REFERENCES products(id) ON DELETE CASCADE, '
      'barcode TEXT NOT NULL, '
      'created_at INTEGER NOT NULL, '
      'UNIQUE(business_id, barcode)'
      ')',
    );

    legacyDatabase.execute(
      'INSERT INTO product_barcodes '
      '(business_id, id, product_id, barcode, created_at) VALUES '
      '(\'default\', \'barcode-default\', \'product-default\', '
      '\'890100000001\', 1), '
      '(\'second-business\', \'barcode-second\', \'product-second\', '
      '\'890100000001\', 1)',
    );
  } else {
    legacyDatabase.execute(
      'CREATE TABLE product_barcodes ('
      'id TEXT NOT NULL PRIMARY KEY, '
      'product_id TEXT NOT NULL REFERENCES products(id) ON DELETE CASCADE, '
      'barcode TEXT NOT NULL, '
      'created_at INTEGER NOT NULL'
      ')',
    );

    legacyDatabase.execute(
      'INSERT INTO product_barcodes '
      '(id, product_id, barcode, created_at) VALUES '
      '(\'barcode-default\', \'product-default\', '
      '\'890100000001\', 1), '
      '(\'barcode-second\', \'product-second\', '
      '\'890100000001\', 1)',
    );
  }

  legacyDatabase.execute('PRAGMA user_version = 9');
  legacyDatabase.close();

  database = AppDatabase.forTesting(NativeDatabase(File(databasePath)));

  await database.customSelect('SELECT 1').get();

  return database;
}
