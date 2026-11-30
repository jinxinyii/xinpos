import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/services/product_management_service.dart';
import 'product_providers.dart';

final productManagementServiceProvider = Provider<ProductManagementService>((
  ref,
) {
  return ProductManagementService(
    productRepository: ref.watch(productRepositoryProvider),
    categoryRepository: ref.watch(categoryRepositoryProvider),
    inventoryRepository: ref.watch(inventoryRepositoryProvider),
  );
});
