import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/providers/database_provider.dart';
import '../../../businesses/presentation/providers/active_business_provider.dart';
import '../../domain/entities/inventory_movement.dart';
import 'product_providers.dart';

final stockQuantityProvider = StreamProvider.family<int, String>((
  ref,
  productId,
) {
  final database = ref.watch(databaseProvider);
  final repository = ref.watch(inventoryRepositoryProvider);
  final businessId = ref.watch(activeBusinessProvider);
  return database
      .customSelect(
        'SELECT 1 FROM inventory_movements '
        'WHERE product_id = ? AND business_id = ?',
        variables: [
          Variable.withString(productId),
          Variable.withString(businessId),
        ],
        readsFrom: {database.inventoryMovements},
      )
      .watch()
      .asyncMap((_) => repository.getStockQuantity(productId));
});

final inventoryMovementsProvider =
    StreamProvider.family<List<InventoryMovement>, String>((ref, productId) {
      final database = ref.watch(databaseProvider);
      final repository = ref.watch(inventoryRepositoryProvider);
      final businessId = ref.watch(activeBusinessProvider);
      return (database.select(database.inventoryMovements)..where(
            (movement) =>
                movement.productId.equals(productId) &
                movement.businessId.equals(businessId),
          ))
          .watch()
          .asyncMap((_) => repository.getMovements(productId));
    });

class InventoryReconciliationSnapshot {
  const InventoryReconciliationSnapshot({
    required this.productId,
    required this.onHandQuantity,
    required this.deficitQuantity,
    required this.status,
    required this.asOf,
  });

  final String productId;
  final int onHandQuantity;
  final int deficitQuantity;
  final String status;
  final int asOf;

  factory InventoryReconciliationSnapshot.fromJson(Map<String, dynamic> json) {
    return InventoryReconciliationSnapshot(
      productId: json['productId'] as String,
      onHandQuantity: json['onHandQuantity'] as int,
      deficitQuantity: json['deficitQuantity'] as int,
      status: json['status'] as String,
      asOf: json['asOf'] as int,
    );
  }
}

final inventoryReconciliationProvider =
    StreamProvider.family<InventoryReconciliationSnapshot?, String>((
      ref,
      productId,
    ) {
      final database = ref.watch(databaseProvider);
      final businessId = ref.watch(activeBusinessProvider);
      final key = 'inventory_reconciliation:$businessId:$productId';

      return (database.select(
        database.syncState,
      )..where((row) => row.key.equals(key))).watch().map((rows) {
        if (rows.isEmpty) return null;
        try {
          final decoded = jsonDecode(rows.first.value);
          if (decoded is! Map<String, dynamic>) return null;
          return InventoryReconciliationSnapshot.fromJson(decoded);
        } on FormatException {
          return null;
        } on TypeError {
          return null;
        }
      });
    });
