import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xinpos/core/database/app_database.dart';
import 'package:xinpos/features/products/data/repositories/category_repository_impl.dart';
import 'package:xinpos/features/products/data/repositories/inventory_repository_impl.dart';
import 'package:xinpos/features/products/data/repositories/product_repository_impl.dart';
import 'package:xinpos/features/products/domain/entities/category.dart'
    as domain_category;
import 'package:xinpos/features/products/domain/entities/product.dart'
    as domain_product;
import 'package:xinpos/features/products/domain/services/category_management_service.dart';
import 'package:xinpos/features/products/domain/services/product_management_service.dart';

void main() {
  late AppDatabase database;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() => database.close());

  test('a business cannot edit or archive another business product', () async {
    final ownerProducts = ProductRepositoryImpl(database, 'default');
    final otherProducts = ProductRepositoryImpl(database, 'other-business');
    final ownerCategories = CategoryRepositoryImpl(database, 'default');
    final otherCategories = CategoryRepositoryImpl(database, 'other-business');

    await ownerCategories.saveCategory(_category('owner-category'));
    await ownerProducts.saveProduct(
      _product(
        'owner-product',
        categoryId: 'owner-category',
        name: 'Owner item',
      ),
    );

    final service = ProductManagementService(
      productRepository: otherProducts,
      categoryRepository: otherCategories,
      inventoryRepository: InventoryRepositoryImpl(database, 'other-business'),
    );

    await expectLater(
      service.updateProduct(
        productId: 'owner-product',
        name: 'Changed by another business',
        costPriceCentavos: 100,
        sellingPriceCentavos: 150,
        reorderLevel: 0,
        trackInventory: true,
      ),
      throwsA(isA<StateError>()),
    );

    await expectLater(
      service.archiveProduct('owner-product'),
      throwsA(isA<StateError>()),
    );

    expect(
      (await ownerProducts.getProductById('owner-product'))?.name,
      'Owner item',
    );
    expect(
      (await ownerProducts.getProductById('owner-product'))?.isActive,
      isTrue,
    );
  });

  test(
    'a product cannot be assigned a category from another business',
    () async {
      final ownerCategories = CategoryRepositoryImpl(database, 'default');
      final otherCategories = CategoryRepositoryImpl(
        database,
        'other-business',
      );
      final otherProducts = ProductRepositoryImpl(database, 'other-business');

      await ownerCategories.saveCategory(_category('owner-category'));
      await otherProducts.saveProduct(
        _product('other-product', name: 'Other item'),
      );

      final service = ProductManagementService(
        productRepository: otherProducts,
        categoryRepository: otherCategories,
        inventoryRepository: InventoryRepositoryImpl(
          database,
          'other-business',
        ),
      );

      await expectLater(
        service.updateProduct(
          productId: 'other-product',
          name: 'Other item',
          categoryId: 'owner-category',
          costPriceCentavos: 100,
          sellingPriceCentavos: 150,
          reorderLevel: 0,
          trackInventory: true,
        ),
        throwsA(isA<StateError>()),
      );

      expect(
        (await otherProducts.getProductById('other-product'))?.categoryId,
        isNull,
      );
    },
  );

  test(
    'category management cannot archive another business category',
    () async {
      final ownerCategories = CategoryRepositoryImpl(database, 'default');
      final otherCategories = CategoryRepositoryImpl(
        database,
        'other-business',
      );

      await otherCategories.saveCategory(_category('other-category'));

      final service = CategoryManagementService(
        repository: ownerCategories,
        productRepository: ProductRepositoryImpl(database, 'default'),
      );

      await expectLater(
        service.archiveCategory('other-category'),
        throwsA(isA<StateError>()),
      );

      expect(
        (await otherCategories.getCategoryById('other-category'))?.isActive,
        isTrue,
      );
    },
  );

  test(
    'category archive checks products only in the active business',
    () async {
      final categories = CategoryRepositoryImpl(database, 'default');
      final products = ProductRepositoryImpl(database, 'default');

      await categories.saveCategory(_category('used-category'));
      await products.saveProduct(
        _product(
          'assigned-product',
          categoryId: 'used-category',
          name: 'Assigned item',
        ),
      );

      final service = CategoryManagementService(
        repository: categories,
        productRepository: products,
      );

      await expectLater(
        service.archiveCategory('used-category'),
        throwsA(isA<StateError>()),
      );

      expect(
        (await categories.getCategoryById('used-category'))?.isActive,
        isTrue,
      );
    },
  );

  test('the same SKU remains available to different businesses', () async {
    final ownerProducts = ProductRepositoryImpl(database, 'default');
    final otherProducts = ProductRepositoryImpl(database, 'other-business');

    await ownerProducts.saveProduct(
      _product('owner-product', name: 'Owner item', sku: 'ITEM-001'),
    );
    await otherProducts.saveProduct(
      _product('other-product', name: 'Other item', sku: 'ITEM-001'),
    );

    final service = ProductManagementService(
      productRepository: otherProducts,
      categoryRepository: CategoryRepositoryImpl(database, 'other-business'),
      inventoryRepository: InventoryRepositoryImpl(database, 'other-business'),
    );

    await service.updateProduct(
      productId: 'other-product',
      name: 'Other item updated',
      sku: 'ITEM-001',
      costPriceCentavos: 100,
      sellingPriceCentavos: 150,
      reorderLevel: 0,
      trackInventory: true,
    );

    expect(
      (await ownerProducts.getProductById('owner-product'))?.name,
      'Owner item',
    );
    expect(
      (await otherProducts.getProductById('other-product'))?.name,
      'Other item updated',
    );
  });
}

domain_category.Category _category(String id) => domain_category.Category(
  id: id,
  name: 'Category $id',
  isActive: true,
  createdAt: 1,
  updatedAt: 1,
);

domain_product.Product _product(
  String id, {
  String? categoryId,
  required String name,
  String? sku,
}) => domain_product.Product(
  id: id,
  categoryId: categoryId,
  name: name,
  sku: sku,
  costPriceCentavos: 100,
  sellingPriceCentavos: 150,
  reorderLevel: 0,
  trackInventory: true,
  isActive: true,
  createdAt: 1,
  updatedAt: 1,
);
