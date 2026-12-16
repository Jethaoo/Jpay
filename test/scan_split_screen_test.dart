import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/jpay_repository.dart';
import 'package:jpay/receipt_inbox.dart';
import 'package:jpay/scan_split_screen.dart';

class _FakeRepository extends Fake implements JpayRepository {
  ExpenseDraft? createdExpense;
  String? createdGroupId;

  @override
  Stream<List<GroupRecord>> watchGroups() => Stream.value([
    GroupRecord(
      id: 'group-1',
      name: 'Steamboat gang',
      totalOwed: 0,
      createdAt: DateTime(2026, 12, 1),
    ),
  ]);

  @override
  Stream<List<GroupFriendRecord>> watchFriends(String groupId) =>
      Stream.value(const [
        GroupFriendRecord(id: 'friend-1', groupId: 'group-1', name: 'Ahmad'),
      ]);

  @override
  Stream<List<ExpenseCategoryRecord>> watchExpenseCategories() =>
      Stream.value(const [
        ExpenseCategoryRecord(
          id: 'cat-food',
          name: 'Food',
          iconName: 'restaurant',
          isPreset: true,
          isActive: true,
        ),
      ]);

  @override
  Future<String> uploadExpenseProof({
    required String expenseId,
    required String attachmentId,
    required String extension,
    required String mimeType,
    required Uint8List bytes,
  }) async => 'proofs/$expenseId/$attachmentId.$extension';

  @override
  Future<String> createExpense(String groupId, ExpenseDraft expense) async {
    createdGroupId = groupId;
    createdExpense = expense;
    return expense.id!;
  }
}

void main() {
  testWidgets('item split with proportional tax saves friend share', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync('scan_split_test');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final inbox = ReceiptInbox(directory: () async => tempDir);
    final source = File('${tempDir.path}/receipt.jpg');
    source.writeAsBytesSync([1, 2, 3]);
    final draft = await tester.runAsync(() => inbox.add(
      sourcePath: source.path,
      extraction: const ReceiptExtraction(
        rawText: 'TOTAL 26.50',
        merchant: 'Mamak',
        total: 26.50,
        tax: 1.50,
        items: [
          ReceiptItem(description: 'Nasi Lemak', amount: 12),
          ReceiptItem(description: 'Teh Ais', amount: 4),
          ReceiptItem(description: 'Satay', amount: 9),
        ],
        script: 'cloud',
      ),
    )) as ReceiptDraft;
    final repository = _FakeRepository();

    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ScanSplitScreen(
          repository: repository,
          inbox: inbox,
          draft: draft,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Review & split'), findsOneWidget);
    expect(find.text('3 item(s) not assigned yet'), findsOneWidget);

    // Paint mode: Me had Nasi Lemak and shared Satay.
    await tester.ensureVisible(find.text('Nasi Lemak'));
    await tester.tap(find.text('Nasi Lemak'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Satay'));
    await tester.tap(find.text('Satay'));
    await tester.pumpAndSettle();

    // Ahmad had Teh Ais and shared Satay.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Ahmad'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Teh Ais'));
    await tester.tap(find.text('Teh Ais'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Satay'));
    await tester.tap(find.text('Satay'));
    await tester.pumpAndSettle();

    // Subtotals Me 16.50 / Ahmad 8.50, tax 1.50 proportional:
    // Me 17.49, Ahmad 9.01.
    expect(find.text('Me RM 17.49'), findsOneWidget);
    expect(find.text('Ahmad RM 9.01'), findsOneWidget);
    expect(find.text('Save split'), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.text('Save split'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    expect(repository.createdGroupId, 'group-1');
    final expense = repository.createdExpense!;
    expect(expense.title, 'Mamak');
    expect(expense.receiptTotal, 26.50);
    expect(expense.categoryId, 'cat-food');
    expect(expense.shares, hasLength(1));
    expect(expense.shares.single.friendName, 'Ahmad');
    expect(expense.shares.single.baseAmount, 9.01);
    expect(expense.shares.single.description, 'Teh Ais, Satay');
    expect(
      expense.attachments.single.extraction?.itemAssignments[2],
      containsAll(['me', 'friend-1']),
    );
    expect(await tester.runAsync(() => inbox.list()), isEmpty);
  });
}
