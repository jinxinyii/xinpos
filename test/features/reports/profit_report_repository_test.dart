import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xinpos/core/database/app_database.dart';
import 'package:xinpos/features/reports/data/repositories/profit_report_repository.dart';
import 'package:xinpos/features/reports/domain/entities/sales_report_filter.dart';

void main() {
  late AppDatabase database;

  setUp(() async {
    database = AppDatabase.forTesting(NativeDatabase.memory());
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
  });

  tearDown(() => database.close());

  test(
    'calculates profit from completed sales and operating expenses',
    () async {
      final saleDate = DateTime(2026, 11, 15, 12);
      await _insertSale(
        database,
        id: 'sale-1',
        receiptNumber: 'R-001',
        soldAt: saleDate,
        subtotalCentavos: 10000,
        totalCentavos: 10000,
      );
      await _insertSaleItem(
        database,
        id: 'item-1',
        saleId: 'sale-1',
        productName: 'Iced Tea',
        quantity: 2,
        unitCostCentavos: 2000,
        lineTotalCentavos: 10000,
      );
      await database
          .into(database.expenses)
          .insert(
            ExpensesCompanion.insert(
              id: 'expense-1',
              description: 'Packaging',
              category: 'Supplies',
              amountCentavos: 1000,
              expenseDate: saleDate.millisecondsSinceEpoch,
              createdAt: saleDate.millisecondsSinceEpoch,
            ),
          );

      final report = await ProfitReportRepository(
        database,
        businessId: 'default',
      ).getReport(SalesReportFilter(startDate: saleDate, endDate: saleDate));

      expect(report.revenueCentavos, 10000);
      expect(report.costOfGoodsSoldCentavos, 4000);
      expect(report.grossProfitCentavos, 6000);
      expect(report.operatingExpensesCentavos, 1000);
      expect(report.netProfitCentavos, 5000);
      expect(report.transactionCount, 1);
      expect(report.itemsSold, 2);
      expect(report.profitMarginPercent, 50);
      expect(report.dailyProfit, hasLength(1));
      expect(report.dailyProfit.single.netProfitCentavos, 5000);
      expect(report.expenseCategories.single.amountCentavos, 1000);
      expect(report.topProducts.single.productName, 'Iced Tea');
      expect(report.topProducts.single.grossProfitCentavos, 6000);
    },
  );

  test(
    'excludes pending sales and records belonging to another business',
    () async {
      final saleDate = DateTime(2026, 11, 15, 12);

      await _insertSale(
        database,
        id: 'completed-default',
        receiptNumber: 'R-001',
        soldAt: saleDate,
        subtotalCentavos: 5000,
        totalCentavos: 5000,
      );
      await _insertSaleItem(
        database,
        id: 'item-default',
        saleId: 'completed-default',
        productName: 'Coffee',
        quantity: 1,
        unitCostCentavos: 2000,
        lineTotalCentavos: 5000,
      );

      await _insertSale(
        database,
        id: 'pending-default',
        receiptNumber: 'R-002',
        soldAt: saleDate,
        subtotalCentavos: 9000,
        totalCentavos: 9000,
        status: 'pending',
      );
      await _insertSaleItem(
        database,
        id: 'item-pending',
        saleId: 'pending-default',
        productName: 'Pending item',
        quantity: 9,
        unitCostCentavos: 1000,
        lineTotalCentavos: 9000,
      );

      await _insertSale(
        database,
        id: 'completed-second',
        receiptNumber: 'R-003',
        soldAt: saleDate,
        subtotalCentavos: 7000,
        totalCentavos: 7000,
        businessId: 'second-business',
      );
      await _insertSaleItem(
        database,
        id: 'item-second',
        saleId: 'completed-second',
        productName: 'Other business item',
        quantity: 7,
        unitCostCentavos: 1000,
        lineTotalCentavos: 7000,
        businessId: 'second-business',
      );

      final report = await ProfitReportRepository(
        database,
        businessId: 'default',
      ).getReport(SalesReportFilter(startDate: saleDate, endDate: saleDate));

      expect(report.revenueCentavos, 5000);
      expect(report.costOfGoodsSoldCentavos, 2000);
      expect(report.transactionCount, 1);
      expect(report.itemsSold, 1);
      expect(report.topProducts.map((item) => item.productName), ['Coffee']);
    },
  );

  test(
    'date range includes its end date and excludes the following day',
    () async {
      final endDate = DateTime(2026, 11, 15);

      await _insertSale(
        database,
        id: 'sale-on-end-date',
        receiptNumber: 'R-001',
        soldAt: DateTime(2026, 11, 15, 23, 59, 59),
        subtotalCentavos: 3000,
        totalCentavos: 3000,
      );
      await _insertSale(
        database,
        id: 'sale-next-day',
        receiptNumber: 'R-002',
        soldAt: DateTime(2026, 11, 16),
        subtotalCentavos: 8000,
        totalCentavos: 8000,
      );

      final report = await ProfitReportRepository(
        database,
        businessId: 'default',
      ).getReport(SalesReportFilter(startDate: endDate, endDate: endDate));

      expect(report.revenueCentavos, 3000);
      expect(report.transactionCount, 1);
    },
  );
}

Future<void> _insertSale(
  AppDatabase database, {
  required String id,
  required String receiptNumber,
  required DateTime soldAt,
  required int subtotalCentavos,
  required int totalCentavos,
  String businessId = 'default',
  String status = 'completed',
}) async {
  final timestamp = soldAt.millisecondsSinceEpoch;
  await database
      .into(database.sales)
      .insert(
        SalesCompanion.insert(
          id: id,
          receiptNumber: receiptNumber,
          status: Value(status),
          subtotalCentavos: subtotalCentavos,
          totalCentavos: totalCentavos,
          soldAt: timestamp,
          createdAt: timestamp,
          updatedAt: timestamp,
          businessId: Value(businessId),
        ),
      );
}

Future<void> _insertSaleItem(
  AppDatabase database, {
  required String id,
  required String saleId,
  required String productName,
  required int quantity,
  required int unitCostCentavos,
  required int lineTotalCentavos,
  String businessId = 'default',
}) async {
  await database
      .into(database.saleItems)
      .insert(
        SaleItemsCompanion.insert(
          id: id,
          saleId: saleId,
          productName: productName,
          quantity: quantity,
          unitPriceCentavos: lineTotalCentavos ~/ quantity,
          unitCostCentavos: unitCostCentavos,
          lineTotalCentavos: lineTotalCentavos,
          businessId: Value(businessId),
        ),
      );
}
