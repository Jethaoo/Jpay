import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/jpay_repository.dart';
import 'package:jpay/expense_detail_screen.dart';

class _FailingRepository extends Fake implements JpayRepository {
  @override
  Stream<List<ExpenseShareRecord>> watchExpenseShares(String expenseId) =>
      Stream.error(Exception('offline'));
}

void main() {
  testWidgets('edit actions stay off when the expense fails to load', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ExpenseDetailScreen(
          repository: _FailingRepository(),
          expense: ExpenseRecord(
            id: 'expense-1',
            groupId: 'group-1',
            title: 'Team lunch',
            baseTotal: 15,
            taxPercent: 0,
            servicePercent: 0,
            taxAmount: 0,
            serviceAmount: 0,
            totalWithCharges: 15,
            expenseDate: DateTime(2026, 12, 18),
            revision: 1,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Saving now would send empty shares and wipe them on the server.
    final editDetails = tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip('Edit details'),
        matching: find.byType(IconButton),
      ),
    );
    expect(editDetails.onPressed, isNull);
  });
}
