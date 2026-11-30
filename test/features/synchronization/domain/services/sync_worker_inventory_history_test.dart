import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:xinpos/core/database/app_database.dart';
import 'package:xinpos/features/synchronization/data/repositories/sync_outbox_repository.dart';
import 'package:xinpos/features/synchronization/data/services/sync_api_client.dart';
import 'package:xinpos/features/synchronization/data/services/sync_settings_service.dart';
import 'package:xinpos/features/synchronization/domain/services/sync_worker.dart';

void main() {
  late AppDatabase database;
  late SyncSettingsService settings;
  late HttpServer server;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    database = AppDatabase.forTesting(NativeDatabase.memory());
    settings = SyncSettingsService();

    await database
        .into(database.businessDatasets)
        .insert(
          BusinessDatasetsCompanion.insert(
            id: 'second-business',
            name: 'Second Business',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
    await _insertProduct(database, id: 'default-product');
    await _insertProduct(
      database,
      id: 'second-product',
      businessId: 'second-business',
    );
  });

  tearDown(() async {
    await server.close(force: true);
    await database.close();
  });

  Future<SyncWorker> createWorker() async {
    await settings.save(
      apiBaseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
      accessToken: 'test-token',
    );
    await settings.saveBusinessMapping(
      localBusinessId: 'default',
      remoteBusinessId: 'remote-business',
    );
    return SyncWorker(
      database: database,
      outbox: SyncOutboxRepository(database),
      settings: settings,
      apiClient: SyncApiClient(),
    );
  }

  test(
    'applies a valid remote inventory movement and advances its cursor',
    () async {
      server = await _startServer([
        _change(cursor: 1, entityId: 'movement-1', payload: _movementPayload()),
      ]);
      final result = await (await createWorker()).syncPending();

      expect(result.received, 1);
      expect(result.failed, 0);
      expect(result.errorMessage, isNull);

      final movement = await (database.select(
        database.inventoryMovements,
      )..where((row) => row.id.equals('movement-1'))).getSingle();
      expect(movement.businessId, 'default');
      expect(movement.productId, 'default-product');
      expect(movement.quantityDelta, 5);

      final cursor =
          await (database.select(database.syncState)
                ..where((row) => row.key.equals('sync_cursor:remote-business')))
              .getSingle();
      expect(cursor.value, '1');
    },
  );

  test('rejects a movement that references another business product', () async {
    server = await _startServer([
      _change(
        cursor: 1,
        entityId: 'cross-business-movement',
        payload: _movementPayload(productId: 'second-product'),
      ),
    ]);
    final result = await (await createWorker()).syncPending();

    expect(result.received, 0);
    expect(result.failed, 1);
    expect(result.errorMessage, contains('outside this business'));
    expect(await database.select(database.inventoryMovements).get(), isEmpty);
    expect(await database.select(database.syncState).get(), isEmpty);
  });

  test(
    'explicit null values clear nullable product fields from remote updates',
    () async {
      await database
          .into(database.categories)
          .insert(
            CategoriesCompanion.insert(
              businessId: const Value('default'),
              id: 'default-category',
              name: 'Beverages',
              description: const Value('Cold drinks'),
              createdAt: 1,
              updatedAt: 1,
            ),
          );
      await (database.update(
        database.products,
      )..where((row) => row.id.equals('default-product'))).write(
        const ProductsCompanion(
          categoryId: Value('default-category'),
          sku: Value('TEA-001'),
          description: Value('Original description'),
        ),
      );
      server = await _startServer([
        _change(
          cursor: 1,
          entityType: 'category',
          entityId: 'default-category',
          payload: {
            'name': 'Beverages',
            'description': null,
            'isActive': true,
            'createdAt': 1,
            'updatedAt': 2,
          },
        ),
        _change(
          cursor: 2,
          entityType: 'product',
          entityId: 'default-product',
          payload: {
            'categoryId': null,
            'sku': null,
            'description': null,
            'updatedAt': 2,
            'createdAt': 1,
          },
        ),
      ]);

      final result = await (await createWorker()).syncPending();

      expect(result.failed, 0);
      final category = await (database.select(
        database.categories,
      )..where((row) => row.id.equals('default-category'))).getSingle();
      expect(category.description, isNull);
      final product = await (database.select(
        database.products,
      )..where((row) => row.id.equals('default-product'))).getSingle();
      expect(product.categoryId, isNull);
      expect(product.sku, isNull);
      expect(product.description, isNull);
    },
  );

  test(
    'rejects a remote product linked to another business category',
    () async {
      await database
          .into(database.categories)
          .insert(
            CategoriesCompanion.insert(
              businessId: const Value('second-business'),
              id: 'second-category',
              name: 'Private Category',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
      server = await _startServer([
        _change(
          cursor: 1,
          entityType: 'product',
          entityId: 'remote-product',
          payload: {
            'categoryId': 'second-category',
            'name': 'Invalid Product',
            'costPriceCentavos': 500,
            'sellingPriceCentavos': 1500,
            'createdAt': 1,
            'updatedAt': 2,
          },
        ),
      ]);

      final result = await (await createWorker()).syncPending();

      expect(result.failed, 1);
      expect(result.errorMessage, contains('category outside this business'));
      expect(
        await (database.select(
          database.products,
        )..where((row) => row.id.equals('remote-product'))).get(),
        isEmpty,
      );
      expect(await database.select(database.syncState).get(), isEmpty);
    },
  );

  test(
    'rejects unsupported remote delete operations without advancing cursor',
    () async {
      server = await _startServer([
        _change(
          cursor: 1,
          entityId: 'unused-product',
          payload: const {},
          entityType: 'product',
          operation: 'delete',
        ),
      ]);

      final result = await (await createWorker()).syncPending();

      expect(result.failed, 1);
      expect(
        result.errorMessage,
        contains('Unsupported server sync operation'),
      );
      expect(await database.select(database.syncState).get(), isEmpty);
    },
  );

  test('rejects invalid movement directions and zero quantities', () async {
    server = await _startServer([
      _change(
        cursor: 1,
        entityId: 'invalid-stock-in',
        payload: _movementPayload(quantityDelta: -2),
      ),
    ]);
    final result = await (await createWorker()).syncPending();

    expect(result.failed, 1);
    expect(result.errorMessage, contains('invalid type or quantity direction'));
    expect(await database.select(database.inventoryMovements).get(), isEmpty);
  });

  test('replayed movement IDs do not duplicate inventory history', () async {
    final payload = _movementPayload();
    server = await _startServer([
      _change(cursor: 1, entityId: 'movement-replay', payload: payload),
      _change(cursor: 2, entityId: 'movement-replay', payload: payload),
    ]);
    final result = await (await createWorker()).syncPending();

    expect(result.received, 2);
    final movements = await database.select(database.inventoryMovements).get();
    expect(movements, hasLength(1));
    expect(movements.single.quantityDelta, 5);
  });

  test(
    'rejects a sale item linked to another business product atomically',
    () async {
      server = await _startServer([
        _change(
          cursor: 1,
          entityType: 'sale',
          entityId: 'remote-sale',
          payload: _salePayload(productId: 'second-product'),
        ),
      ]);
      final result = await (await createWorker()).syncPending();

      expect(result.failed, 1);
      expect(
        result.errorMessage,
        contains('sale item references a product outside this business'),
      );
      expect(await database.select(database.sales).get(), isEmpty);
      expect(await database.select(database.saleItems).get(), isEmpty);
      expect(await database.select(database.payments).get(), isEmpty);
      expect(await database.select(database.inventoryMovements).get(), isEmpty);
      expect(await database.select(database.syncState).get(), isEmpty);
    },
  );

  test('rejects sale movements with a mismatched sale reference', () async {
    server = await _startServer([
      _change(
        cursor: 1,
        entityType: 'sale',
        entityId: 'remote-sale',
        payload: _salePayload(
          inventoryMovements: [
            {
              'id': 'sale-movement-1',
              'productId': 'default-product',
              'productNameSnapshot': 'Test Product',
              'movementType': 'sale',
              'quantityDelta': -1,
              'referenceType': 'sale',
              'referenceId': 'different-sale',
              'createdAt': 1000,
            },
          ],
        ),
      ),
    ]);
    final result = await (await createWorker()).syncPending();

    expect(result.failed, 1);
    expect(result.errorMessage, contains('does not match its sale reference'));
    expect(await database.select(database.sales).get(), isEmpty);
    expect(await database.select(database.inventoryMovements).get(), isEmpty);
    expect(await database.select(database.syncState).get(), isEmpty);
  });

  test('clears stale reconciliation entries after the server reports no discrepancy', () async {
    await database
        .into(database.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: 'inventory_reconciliation:default:default-product',
            value: jsonEncode({
              'onHandQuantity': -2,
              'deficitQuantity': 2,
              'status': 'negative_stock',
            }),
          ),
        );
    server = await _startServer(const []);

    final result = await (await createWorker()).syncPending();

    expect(result.failed, 0);
    final cached =
        await (database.select(database.syncState)..where(
              (row) => row.key.equals(
                'inventory_reconciliation:default:default-product',
              ),
            ))
            .getSingleOrNull();
    expect(cached, isNull);
  });

  test('rejects a conflicting replay without overwriting history or advancing the cursor', () async {
    await database
        .into(database.inventoryMovements)
        .insert(
          InventoryMovementsCompanion.insert(
            businessId: const Value('default'),
            id: 'existing-movement',
            productId: const Value('default-product'),
            productNameSnapshot: 'Test Product',
            movementType: 'stock_in',
            quantityDelta: 5,
            referenceType: const Value('purchase'),
            referenceId: const Value('purchase-1'),
            note: const Value('Remote stock receipt'),
            createdAt: 1000,
          ),
        );
    server = await _startServer([
      _change(
        cursor: 1,
        entityId: 'existing-movement',
        payload: _movementPayload(quantityDelta: 8),
      ),
    ]);

    final result = await (await createWorker()).syncPending();

    expect(result.failed, 1);
    expect(
      result.errorMessage,
      contains('conflicts with an existing history record'),
    );
    final movement = await (database.select(
      database.inventoryMovements,
    )..where((row) => row.id.equals('existing-movement'))).getSingle();
    expect(movement.quantityDelta, 5);
    final cursor =
        await (database.select(database.syncState)
              ..where((row) => row.key.equals('sync_cursor:remote-business')))
            .getSingleOrNull();
    expect(cursor, isNull);
  });

  test('pulls multiple pages and commits the final cursor after applying each page', () async {
    server = await _startPagedServer();

    final result = await (await createWorker()).syncPending();

    expect(result.received, 2);
    expect(result.failed, 0);
    final movements = await database.select(database.inventoryMovements).get();
    expect(movements.map((movement) => movement.id).toSet(), {
      'paged-movement-1',
      'paged-movement-2',
    });
    final cursor =
        await (database.select(database.syncState)
              ..where((row) => row.key.equals('sync_cursor:remote-business')))
            .getSingle();
    expect(cursor.value, '2');
  });

  test(
    'caches shared negative stock reconciliation for the local business',
    () async {
      server = await _startServer(
        const [],
        reconciliationItems: [
          {
            'productId': 'default-product',
            'onHandQuantity': -2,
            'deficitQuantity': 2,
            'status': 'negative_stock',
          },
        ],
      );
      final result = await (await createWorker()).syncPending();

      expect(result.failed, 0);
      final cached =
          await (database.select(database.syncState)..where(
                (row) => row.key.equals(
                  'inventory_reconciliation:default:default-product',
                ),
              ))
              .getSingle();
      final value = jsonDecode(cached.value) as Map<String, dynamic>;
      expect(value['remoteBusinessId'], 'remote-business');
      expect(value['onHandQuantity'], -2);
      expect(value['deficitQuantity'], 2);
      expect(value['status'], 'negative_stock');
    },
  );
}

Future<HttpServer> _startPagedServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final pages = <int, List<Map<String, dynamic>>>{
    0: [
      _change(
        cursor: 1,
        entityId: 'paged-movement-1',
        payload: _movementPayload(quantityDelta: 2),
      ),
    ],
    1: [
      _change(
        cursor: 2,
        entityId: 'paged-movement-2',
        payload: _movementPayload(quantityDelta: 3),
      ),
    ],
  };
  server.listen((request) async {
    request.response.headers.contentType = ContentType.json;
    if (request.uri.path.endsWith('/sync/inventory-reconciliation')) {
      request.response.write(jsonEncode({'items': [], 'asOf': 1795860000000}));
      await request.response.close();
      return;
    }
    final cursor =
        int.tryParse(request.uri.queryParameters['cursor'] ?? '0') ?? 0;
    final page = pages[cursor] ?? const <Map<String, dynamic>>[];
    request.response.write(
      jsonEncode({
        'changes': page,
        'nextCursor': page.isEmpty ? cursor : page.last['cursor'],
      }),
    );
    await request.response.close();
  });
  return server;
}

Future<HttpServer> _startServer(
  List<Map<String, dynamic>> changes, {
  List<Map<String, dynamic>> reconciliationItems = const [],
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    request.response.headers.contentType = ContentType.json;
    if (request.uri.path.endsWith('/sync/inventory-reconciliation')) {
      request.response.write(
        jsonEncode({'items': reconciliationItems, 'asOf': 1795860000000}),
      );
      await request.response.close();
      return;
    }

    final cursor =
        int.tryParse(request.uri.queryParameters['cursor'] ?? '0') ?? 0;
    final page = cursor == 0 ? changes : <Map<String, dynamic>>[];
    request.response.write(
      jsonEncode({
        'changes': page,
        'nextCursor': page.isEmpty ? cursor : page.last['cursor'],
      }),
    );
    await request.response.close();
  });
  return server;
}

Map<String, dynamic> _change({
  required int cursor,
  required String entityId,
  required Map<String, dynamic> payload,
  String entityType = 'inventory_movement',
  String operation = 'create',
}) {
  return {
    'cursor': cursor,
    'id': 'server-change-$cursor',
    'entityType': entityType,
    'entityId': entityId,
    'operation': operation,
    'payload': payload,
  };
}

Map<String, dynamic> _movementPayload({
  String productId = 'default-product',
  int quantityDelta = 5,
}) {
  return {
    'productId': productId,
    'productNameSnapshot': 'Test Product',
    'movementType': 'stock_in',
    'quantityDelta': quantityDelta,
    'referenceType': 'purchase',
    'referenceId': 'purchase-1',
    'note': 'Remote stock receipt',
    'createdAt': 1000,
  };
}

Map<String, dynamic> _salePayload({
  String productId = 'default-product',
  List<Map<String, dynamic>> inventoryMovements = const [],
}) {
  return {
    'receiptNumber': 'XPOS-REMOTE-001',
    'status': 'completed',
    'subtotalCentavos': 1500,
    'discountCentavos': 0,
    'totalCentavos': 1500,
    'soldAt': 1000,
    'createdAt': 1000,
    'updatedAt': 1000,
    'items': [
      {
        'id': 'remote-sale-item',
        'productId': productId,
        'productName': 'Test Product',
        'sku': 'TEST-001',
        'quantity': 1,
        'unitPriceCentavos': 1500,
        'unitCostCentavos': 500,
        'lineTotalCentavos': 1500,
      },
    ],
    'payment': {
      'id': 'remote-payment',
      'method': 'cash',
      'amountCentavos': 1500,
      'amountTenderedCentavos': 1500,
      'paidAt': 1000,
    },
    'inventoryMovements': inventoryMovements,
  };
}

Future<void> _insertProduct(
  AppDatabase database, {
  required String id,
  String businessId = 'default',
}) async {
  await database
      .into(database.products)
      .insert(
        ProductsCompanion.insert(
          businessId: Value(businessId),
          id: id,
          name: 'Test Product',
          sku: const Value('TEST-001'),
          costPriceCentavos: 500,
          sellingPriceCentavos: 1500,
          createdAt: 1,
          updatedAt: 1,
        ),
      );
}
