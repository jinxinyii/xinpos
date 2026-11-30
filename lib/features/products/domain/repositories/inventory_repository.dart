import '../entities/inventory_movement.dart';

abstract class InventoryRepository {
  Future<int> getStockQuantity(String productId);

  Future<List<InventoryMovement>> getMovements(String productId);

  Future<void> recordMovement(InventoryMovement movement);

  Future<void> recordStockAdjustment({
    required String productId,
    required int countedQuantity,
    required String movementId,
    String? note,
    required int createdAt,
  });
}
