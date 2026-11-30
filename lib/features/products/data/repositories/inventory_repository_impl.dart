import 'package:drift/drift.dart';

import '../../../../core/database/app_database.dart';
import '../../../synchronization/data/repositories/sync_outbox_repository.dart';
import '../../domain/entities/inventory_movement.dart' as domain;
import '../../domain/repositories/inventory_repository.dart';

class InventoryRepositoryImpl implements InventoryRepository {
  final AppDatabase database;
  final String businessId;

  InventoryRepositoryImpl(this.database, this.businessId);

  @override
  Future<int> getStockQuantity(String productId) async {
    final result = await database
        .customSelect(
          'SELECT COALESCE(SUM(quantity_delta), 0) AS stock '
          'FROM inventory_movements WHERE product_id = ? AND business_id = ?',
          variables: [
            Variable.withString(productId),
            Variable.withString(businessId),
          ],
          readsFrom: {database.inventoryMovements},
        )
        .getSingle();

    return result.read<int>('stock');
  }

  @override
  Future<List<domain.InventoryMovement>> getMovements(String productId) async {
    final query = database.select(database.inventoryMovements)
      ..where((movement) => movement.productId.equals(productId))
      ..where((movement) => movement.businessId.equals(businessId))
      ..orderBy([
        (movement) => OrderingTerm.desc(movement.createdAt),
        (movement) => OrderingTerm.desc(movement.id),
      ]);

    final rows = await query.get();

    return rows
        .map(
          (row) => domain.InventoryMovement(
            id: row.id,
            productId: row.productId!,
            productNameSnapshot: row.productNameSnapshot,
            movementType: row.movementType,
            quantityDelta: row.quantityDelta,
            referenceType: row.referenceType,
            referenceId: row.referenceId,
            note: row.note,
            createdAt: row.createdAt,
          ),
        )
        .toList();
  }

  @override
  Future<void> recordMovement(domain.InventoryMovement movement) async {
    _validateMovement(movement);

    await database.transaction(() async {
      final product = await _getTrackableProduct(movement.productId);
      final currentStock = await getStockQuantity(movement.productId);
      final resultingStock = currentStock + movement.quantityDelta;

      if (resultingStock < 0) {
        throw StateError('Insufficient stock for this movement.');
      }

      await _insertMovementAndEnqueue(
        movement.copyWithProductName(product.name),
      );
    });
  }

  @override
  Future<void> recordStockAdjustment({
    required String productId,
    required int countedQuantity,
    required String movementId,
    String? note,
    required int createdAt,
  }) async {
    if (countedQuantity < 0) {
      throw ArgumentError('Counted stock cannot be negative.');
    }

    await database.transaction(() async {
      final product = await _getTrackableProduct(productId);
      final currentStock = await getStockQuantity(productId);
      final difference = countedQuantity - currentStock;

      if (difference == 0) {
        throw StateError('The counted stock matches the current stock.');
      }

      final movement = domain.InventoryMovement(
        id: movementId,
        productId: productId,
        productNameSnapshot: product.name,
        movementType: 'stock_adjustment',
        quantityDelta: difference,
        referenceType: 'manual_adjustment',
        referenceId: null,
        note: _normalizeNote(note),
        createdAt: createdAt,
      );

      await _insertMovementAndEnqueue(movement);
    });
  }

  Future<Product> _getTrackableProduct(String productId) async {
    final product =
        await (database.select(database.products)
              ..where((row) => row.id.equals(productId))
              ..where((row) => row.businessId.equals(businessId)))
            .getSingleOrNull();

    if (product == null || !product.isActive) {
      throw StateError('Active product could not be found.');
    }

    if (!product.trackInventory) {
      throw StateError('Inventory tracking is disabled for this product.');
    }

    return product;
  }

  Future<void> _insertMovementAndEnqueue(
    domain.InventoryMovement movement,
  ) async {
    await database
        .into(database.inventoryMovements)
        .insert(
          InventoryMovementsCompanion.insert(
            businessId: Value(businessId),
            id: movement.id,
            productId: Value(movement.productId),
            productNameSnapshot: movement.productNameSnapshot,
            movementType: movement.movementType,
            quantityDelta: movement.quantityDelta,
            referenceType: Value(movement.referenceType),
            referenceId: Value(movement.referenceId),
            note: Value(movement.note),
            createdAt: movement.createdAt,
          ),
        );

    await SyncOutboxRepository(database).enqueue(
      entityType: 'inventory_movement',
      entityId: movement.id,
      operation: 'create',
      payload: {
        'id': movement.id,
        'businessId': businessId,
        'productId': movement.productId,
        'productNameSnapshot': movement.productNameSnapshot,
        'movementType': movement.movementType,
        'quantityDelta': movement.quantityDelta,
        'referenceType': movement.referenceType,
        'referenceId': movement.referenceId,
        'note': movement.note,
        'createdAt': movement.createdAt,
      },
    );
  }

  void _validateMovement(domain.InventoryMovement movement) {
    if (movement.quantityDelta == 0) {
      throw ArgumentError('Movement quantity cannot be zero.');
    }

    if (movement.productId.trim().isEmpty ||
        movement.productNameSnapshot.trim().isEmpty) {
      throw ArgumentError('Movement product details are required.');
    }

    final validDirection = switch (movement.movementType) {
      'opening_stock' || 'stock_in' => movement.quantityDelta > 0,
      'stock_out' || 'sale' => movement.quantityDelta < 0,
      'stock_adjustment' => true,
      _ => false,
    };

    if (!validDirection) {
      throw ArgumentError(
        'Movement type is invalid or its quantity direction is incorrect.',
      );
    }
  }

  String? _normalizeNote(String? note) {
    final normalized = note?.trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }
}

extension on domain.InventoryMovement {
  domain.InventoryMovement copyWithProductName(String productName) {
    return domain.InventoryMovement(
      id: id,
      productId: productId,
      productNameSnapshot: productName,
      movementType: movementType,
      quantityDelta: quantityDelta,
      referenceType: referenceType,
      referenceId: referenceId,
      note: note,
      createdAt: createdAt,
    );
  }
}
