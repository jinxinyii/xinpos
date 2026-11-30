import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xinpos/core/database/app_database.dart' hide InventoryMovement;
import 'package:xinpos/features/products/data/repositories/inventory_repository_impl.dart';
import 'package:xinpos/features/products/domain/entities/inventory_movement.dart';

void main() {
  late AppDatabase database;
  late InventoryRepositoryImpl repository;

  setUp(() async {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    repository = InventoryRepositoryImpl(database, 'default');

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

    await _insertProduct(database, id: 'product-default');
    await _insertProduct(
      database,
      id: 'product-second',
      businessId: 'second-business',
    );
    await _insertProduct(
      database,
      id: 'product-untracked',
      trackInventory: false,
    );

    await _insertMovement(
      database,
      id: 'opening-default',
      productId: 'product-default',
      movementType: 'opening_stock',
      quantityDelta: 10,
    );
  });

  tearDown(() => database.close());

  test(
    'records stock movements and queues them in the same operation',
    () async {
      await repository.recordMovement(
        _movement(
          id: 'stock-in-1',
          productId: 'product-default',
          movementType: 'stock_in',
          quantityDelta: 5,
        ),
      );

      expect(await repository.getStockQuantity('product-default'), 15);

      final outbox = await database.select(database.syncOutbox).get();
      expect(outbox, hasLength(1));
      expect(outbox.single.entityType, 'inventory_movement');
      expect(outbox.single.entityId, 'stock-in-1');

      final payload =
          jsonDecode(outbox.single.payloadJson) as Map<String, dynamic>;
      expect(payload['businessId'], 'default');
      expect(payload['quantityDelta'], 5);
    },
  );

  test('rejects movement types with an invalid quantity direction', () async {
    await expectLater(
      repository.recordMovement(
        _movement(
          id: 'invalid-stock-in',
          productId: 'product-default',
          movementType: 'stock_in',
          quantityDelta: -2,
        ),
      ),
      throwsArgumentError,
    );

    await expectLater(
      repository.recordMovement(
        _movement(
          id: 'invalid-sale',
          productId: 'product-default',
          movementType: 'sale',
          quantityDelta: 2,
        ),
      ),
      throwsArgumentError,
    );

    expect(await repository.getStockQuantity('product-default'), 10);
    expect(await database.select(database.syncOutbox).get(), isEmpty);
  });

  test('rejects unknown movement types and zero quantity', () async {
    await expectLater(
      repository.recordMovement(
        _movement(
          id: 'unknown-type',
          productId: 'product-default',
          movementType: 'correction',
          quantityDelta: 1,
        ),
      ),
      throwsArgumentError,
    );

    await expectLater(
      repository.recordMovement(
        _movement(
          id: 'zero-quantity',
          productId: 'product-default',
          movementType: 'stock_in',
          quantityDelta: 0,
        ),
      ),
      throwsArgumentError,
    );

    expect(await repository.getStockQuantity('product-default'), 10);
  });

  test('does not allow a movement that would make stock negative', () async {
    await expectLater(
      repository.recordMovement(
        _movement(
          id: 'stock-out-too-large',
          productId: 'product-default',
          movementType: 'stock_out',
          quantityDelta: -11,
        ),
      ),
      throwsStateError,
    );

    expect(await repository.getStockQuantity('product-default'), 10);
    expect(await database.select(database.syncOutbox).get(), isEmpty);
  });

  test('adjusts stock using the count read inside the transaction', () async {
    await repository.recordStockAdjustment(
      productId: 'product-default',
      countedQuantity: 6,
      movementId: 'adjustment-1',
      note: 'Physical count',
      createdAt: 2,
    );

    expect(await repository.getStockQuantity('product-default'), 6);

    final movements = await repository.getMovements('product-default');
    final adjustment = movements.firstWhere((row) => row.id == 'adjustment-1');
    expect(adjustment.movementType, 'stock_adjustment');
    expect(adjustment.quantityDelta, -4);
    expect(adjustment.referenceType, 'manual_adjustment');
    expect(adjustment.note, 'Physical count');

    final outbox = await database.select(database.syncOutbox).get();
    expect(outbox, hasLength(1));
    final payload =
        jsonDecode(outbox.single.payloadJson) as Map<String, dynamic>;
    expect(payload['quantityDelta'], -4);
    expect(payload['movementType'], 'stock_adjustment');
  });

  test(
    'rejects unchanged or negative physical counts without creating records',
    () async {
      await expectLater(
        repository.recordStockAdjustment(
          productId: 'product-default',
          countedQuantity: 10,
          movementId: 'unchanged-adjustment',
          createdAt: 2,
        ),
        throwsStateError,
      );

      await expectLater(
        repository.recordStockAdjustment(
          productId: 'product-default',
          countedQuantity: -1,
          movementId: 'negative-adjustment',
          createdAt: 3,
        ),
        throwsArgumentError,
      );

      expect(await repository.getStockQuantity('product-default'), 10);
      expect(await database.select(database.syncOutbox).get(), isEmpty);
    },
  );

  test('scopes movements to the repository business', () async {
    await expectLater(
      repository.recordMovement(
        _movement(
          id: 'cross-business',
          productId: 'product-second',
          movementType: 'stock_in',
          quantityDelta: 1,
        ),
      ),
      throwsStateError,
    );

    expect(await repository.getStockQuantity('product-second'), 0);
    expect(await database.select(database.syncOutbox).get(), isEmpty);
  });

  test('rejects movements for products without inventory tracking', () async {
    await expectLater(
      repository.recordMovement(
        _movement(
          id: 'untracked-movement',
          productId: 'product-untracked',
          movementType: 'stock_in',
          quantityDelta: 1,
        ),
      ),
      throwsStateError,
    );

    await expectLater(
      repository.recordStockAdjustment(
        productId: 'product-untracked',
        countedQuantity: 3,
        movementId: 'untracked-adjustment',
        createdAt: 2,
      ),
      throwsStateError,
    );

    expect(await database.select(database.syncOutbox).get(), isEmpty);
  });

  test('serializes concurrent physical count adjustments', () async {
    await Future.wait([
      repository.recordStockAdjustment(
        productId: 'product-default',
        countedQuantity: 7,
        movementId: 'concurrent-adjustment-1',
        createdAt: 2,
      ),
      repository.recordStockAdjustment(
        productId: 'product-default',
        countedQuantity: 3,
        movementId: 'concurrent-adjustment-2',
        createdAt: 3,
      ),
    ]);

    final stock = await repository.getStockQuantity('product-default');
    expect([3, 7], contains(stock));

    final movements = await repository.getMovements('product-default');
    final adjustments = movements
        .where((row) => row.movementType == 'stock_adjustment')
        .toList();
    expect(adjustments, hasLength(2));
    expect(
      adjustments.fold<int>(0, (sum, row) => sum + row.quantityDelta),
      stock - 10,
    );

    final outbox = await database.select(database.syncOutbox).get();
    expect(outbox, hasLength(2));
  });
}

Future<void> _insertProduct(
  AppDatabase database, {
  required String id,
  String businessId = 'default',
  bool trackInventory = true,
}) async {
  await database
      .into(database.products)
      .insert(
        ProductsCompanion.insert(
          businessId: Value(businessId),
          id: id,
          name: id,
          costPriceCentavos: 100,
          sellingPriceCentavos: 150,
          trackInventory: Value(trackInventory),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
}

Future<void> _insertMovement(
  AppDatabase database, {
  required String id,
  required String productId,
  required String movementType,
  required int quantityDelta,
}) async {
  await database
      .into(database.inventoryMovements)
      .insert(
        InventoryMovementsCompanion.insert(
          id: id,
          productId: Value(productId),
          productNameSnapshot: productId,
          movementType: movementType,
          quantityDelta: quantityDelta,
          createdAt: 1,
        ),
      );
}

InventoryMovement _movement({
  required String id,
  required String productId,
  required String movementType,
  required int quantityDelta,
}) {
  return InventoryMovement(
    id: id,
    productId: productId,
    productNameSnapshot: productId,
    movementType: movementType,
    quantityDelta: quantityDelta,
    createdAt: 2,
  );
}
