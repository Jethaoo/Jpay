import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/jpay_repository.dart';
import 'package:jpay/expense_detail_screen.dart';
import 'package:jpay/widgets/receipt_viewer.dart';

class _FailingRepository extends Fake implements JpayRepository {
  @override
  Stream<List<ExpenseShareRecord>> watchExpenseShares(String expenseId) =>
      Stream.error(Exception('offline'));
}

class _ReceiptRepository extends Fake implements JpayRepository {
  @override
  Stream<List<ExpenseShareRecord>> watchExpenseShares(String expenseId) =>
      Stream.value(const []);

  @override
  Stream<List<ExpenseAttachmentRecord>> watchExpenseAttachments(
    String expenseId,
  ) => Stream.value(const [
    ExpenseAttachmentRecord(
      id: 'attachment-1',
      expenseId: 'expense-1',
      storagePath: 'proofs/receipt.jpg',
      originalFilename: 'receipt.jpg',
      mimeType: 'image/jpeg',
      sizeBytes: 1,
      sortOrder: 0,
      ocrStatus: 'done',
    ),
  ]);

  @override
  Future<String> createExpenseProofUrl(String path) async =>
      'https://example.com/receipt.jpg';
}

ExpenseRecord _expense() => ExpenseRecord(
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
);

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

  testWidgets('tapping the receipt opens it full screen to zoom', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ExpenseDetailScreen(
          repository: _ReceiptRepository(),
          expense: _expense(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tap to view'));
    await tester.pumpAndSettle();

    expect(find.byType(ReceiptViewerScreen), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  testWidgets('double-tap zooms in on the receipt, again zooms back out', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ReceiptViewerScreen(
          image: const NetworkImage('https://example.com/receipt.jpg'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    double scale() => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value
        .getMaxScaleOnAxis();

    Future<void> doubleTap() async {
      final centre = tester.getCenter(find.byType(InteractiveViewer));
      await tester.tapAt(centre);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(centre);
      await tester.pumpAndSettle();
    }

    expect(scale(), 1);
    await doubleTap();
    expect(scale(), ReceiptViewerScreen.doubleTapScale);
    await doubleTap();
    expect(scale(), 1);
  });
}
