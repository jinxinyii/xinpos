import '../entities/product.dart' as domain;
import '../repositories/category_repository.dart';
import '../repositories/inventory_repository.dart';
import '../repositories/product_repository.dart';

class ProductManagementService {
  final ProductRepository productRepository;
  final CategoryRepository categoryRepository;
  final InventoryRepository inventoryRepository;

  ProductManagementService({
    required this.productRepository,
    required this.categoryRepository,
    required this.inventoryRepository,
  });

  Future<void> updateProduct({
    required String productId,
    required String name,
    String? sku,
    String? description,
    String? categoryId,
    required int costPriceCentavos,
    required int sellingPriceCentavos,
    required int reorderLevel,
    required bool trackInventory,
  }) async {
    final normalizedName = name.trim();
    final normalizedSku = sku?.trim();
    final normalizedDescription = description?.trim();
    final normalizedCategoryId = categoryId?.trim();

    if (normalizedName.isEmpty) {
      throw ArgumentError('Product name is required.');
    }

    if (costPriceCentavos < 0 || sellingPriceCentavos < 0) {
      throw ArgumentError('Product prices cannot be negative.');
    }

    if (reorderLevel < 0) {
      throw ArgumentError('Reorder level cannot be negative.');
    }

    final existingProduct = await productRepository.getProductById(productId);

    if (existingProduct == null) {
      throw StateError('Product could not be found in the active business.');
    }

    if (!existingProduct.isActive) {
      throw StateError('Archived products cannot be edited.');
    }

    final resolvedCategoryId =
        normalizedCategoryId == null || normalizedCategoryId.isEmpty
        ? null
        : normalizedCategoryId;

    if (resolvedCategoryId != null) {
      final category = await categoryRepository.getCategoryById(
        resolvedCategoryId,
      );

      if (category == null || !category.isActive) {
        throw StateError(
          'Selected category does not exist in the active business or is archived.',
        );
      }
    }

    final normalizedSkuValue = normalizedSku == null || normalizedSku.isEmpty
        ? null
        : normalizedSku;

    if (normalizedSkuValue != null) {
      final products = await productRepository.getProducts(activeOnly: false);
      final duplicateSku = products.any(
        (product) =>
            product.id != productId && product.sku == normalizedSkuValue,
      );

      if (duplicateSku) {
        throw StateError('This SKU is already assigned to another product.');
      }
    }

    if (!trackInventory && existingProduct.trackInventory) {
      final currentStock = await inventoryRepository.getStockQuantity(
        productId,
      );

      if (currentStock != 0) {
        throw StateError(
          'Inventory tracking cannot be disabled while this product has stock. Adjust its stock to zero first.',
        );
      }
    }

    await productRepository.saveProduct(
      domain.Product(
        id: existingProduct.id,
        categoryId: resolvedCategoryId,
        name: normalizedName,
        sku: normalizedSkuValue,
        description:
            normalizedDescription == null || normalizedDescription.isEmpty
            ? null
            : normalizedDescription,
        costPriceCentavos: costPriceCentavos,
        sellingPriceCentavos: sellingPriceCentavos,
        reorderLevel: reorderLevel,
        trackInventory: trackInventory,
        isActive: existingProduct.isActive,
        createdAt: existingProduct.createdAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> archiveProduct(String productId) async {
    final product = await productRepository.getProductById(productId);

    if (product == null) {
      throw StateError('Product could not be found in the active business.');
    }

    if (!product.isActive) {
      throw StateError('This product is already archived.');
    }

    await productRepository.archiveProduct(productId);
  }
}
