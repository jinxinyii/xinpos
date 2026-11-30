import 'package:flutter_test/flutter_test.dart';
import 'package:xinpos/features/reports/data/services/profit_report_pdf_service.dart';
import 'package:xinpos/features/reports/domain/entities/profit_report.dart';
import 'package:xinpos/features/reports/domain/entities/sales_report_filter.dart';

void main() {
  late ProfitReportPdfService service;
  late ProfitReport report;

  setUp(() {
    service = ProfitReportPdfService();
    report = ProfitReport(
      revenueCentavos: 125000,
      costOfGoodsSoldCentavos: 70000,
      grossProfitCentavos: 55000,
      operatingExpensesCentavos: 15000,
      netProfitCentavos: 40000,
      transactionCount: 8,
      itemsSold: 13,
      profitMarginPercent: 32,
      dailyProfit: [
        DailyProfitPoint(
          date: DateTime(2026, 11, 28),
          revenueCentavos: 125000,
          cogsCentavos: 70000,
          expensesCentavos: 15000,
          netProfitCentavos: 40000,
        ),
      ],
      expenseCategories: const [
        ExpenseCategoryTotal(category: 'Utilities', amountCentavos: 15000),
      ],
      topProducts: const [
        ProductProfit(
          productName: 'Sample Product',
          quantitySold: 13,
          revenueCentavos: 125000,
          cogsCentavos: 70000,
          grossProfitCentavos: 55000,
        ),
      ],
    );
  });

  group('ProfitReportPdfService', () {
    test('builds a valid non-empty PDF document', () async {
      final bytes = await service.build(
        report: report,
        filter: SalesReportFilter(
          startDate: DateTime(2026, 11, 28),
          endDate: DateTime(2026, 11, 28),
        ),
      );

      expect(bytes, isNotEmpty);
      expect(bytes.length, greaterThan(500));
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });

    test('uses a single-date filename for a one-day report', () {
      final filename = ProfitReportPdfService.filename(
        SalesReportFilter(
          startDate: DateTime(2026, 11, 28),
          endDate: DateTime(2026, 11, 28),
        ),
      );

      expect(filename, 'xinpos-profit-report-20261128.pdf');
    });

    test('uses a date-range filename for a multi-day report', () {
      final filename = ProfitReportPdfService.filename(
        SalesReportFilter(
          startDate: DateTime(2026, 11, 1),
          endDate: DateTime(2026, 11, 28),
        ),
      );

      expect(filename, 'xinpos-profit-report-20261101-to-20261128.pdf');
    });
  });
}
