import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/services/category_management_service.dart';
import 'product_providers.dart';

final categoryManagementServiceProvider = Provider<CategoryManagementService>((
  ref,
) {
  return CategoryManagementService(
    repository: ref.watch(categoryRepositoryProvider),
    productRepository: ref.watch(productRepositoryProvider),
  );
});
