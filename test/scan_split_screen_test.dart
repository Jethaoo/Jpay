import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/jpay_repository.dart';
import 'package:jpay/receipt_inbox.dart';
import 'package:jpay/scan_split_screen.dart';
import 'package:jpay/services/receipt_scanner.dart';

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

  ExpenseDraft? updatedExpense;

  @override
  Future<void> updateExpense(String expenseId, ExpenseDraft expense) async {
    updatedExpense = expense;
  }
}

/// The first create times out after the server may have stored it.
class _TimeoutOnceRepository extends _FakeRepository {
  final createdIds = <String>[];
  final deletedProofs = <String>[];

  @override
  Future<String> createExpense(String groupId, ExpenseDraft expense) async {
    createdIds.add(expense.id!);
    if (createdIds.length == 1) throw TimeoutException('no reply');
    return super.createExpense(groupId, expense);
  }

  @override
  Future<void> deleteExpenseProofs(List<String> paths) async {
    deletedProofs.addAll(paths);
  }
}

ExpenseRecord _savedExpense() => ExpenseRecord(
  id: 'expense-1',
  groupId: 'group-1',
  // Renamed with Edit details after the scan; the merchant stayed.
  title: 'Team lunch',
  merchant: 'Mamak',
  baseTotal: 15,
  taxPercent: 0,
  servicePercent: 0,
  taxAmount: 0,
  serviceAmount: 0,
  totalWithCharges: 15,
  receiptTotal: 30,
  expenseDate: DateTime.utc(2026, 12, 17, 16),
  revision: 3,
);

const _ahmadShare = ExpenseShareRecord(
  id: 'share-1',
  expenseId: 'expense-1',
  friendId: 'friend-1',
  friendName: 'Ahmad',
  description: '',
  baseAmount: 15,
  taxAmount: 0,
  serviceAmount: 0,
  amount: 15,
  paid: false,
  paidAt: null,
);

/// Opens the split editor the way Expense detail does and returns what it
/// pops with once "Save split" is tapped.
Future<Object?> _saveEditedSplit(
  WidgetTester tester, {
  required _FakeRepository repository,
  required ReceiptDraft draft,
}) async {
  final tempDir = Directory.systemTemp.createTempSync('scan_split_edit');
  addTearDown(() => tempDir.deleteSync(recursive: true));
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  Object? popped;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            popped = await Navigator.push<Object?>(
              context,
              MaterialPageRoute(
                builder: (_) => ScanSplitScreen(
                  repository: repository,
                  inbox: ReceiptInbox(directory: () async => tempDir),
                  draft: draft,
                  editingExpense: _savedExpense(),
                  existingShares: const [_ahmadShare],
                ),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Save split'));
  await tester.runAsync(() async {
    await tester.tap(find.text('Save split'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  await tester.pumpAndSettle();
  return popped;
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
    final draft =
        await tester.runAsync(
              () => inbox.add(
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
              ),
            )
            as ReceiptDraft;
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

  group('reopenSavedSplit', () {
    test('equal split with a leftover cent reopens as Equal', () {
      // RM10.00 three ways: 3.34 / 3.33 / 3.33.
      final reopen = reopenSavedSplit(
        totalCents: 1000,
        friendCents: {'friend-1': 333, 'friend-2': 333},
      );
      expect(reopen.mode, SplitMode.equal);
      expect(reopen.participantIds, ['me', 'friend-1', 'friend-2']);
    });

    test('uneven split reopens as Custom with every saved amount', () {
      final reopen = reopenSavedSplit(
        totalCents: 3000,
        friendCents: {'friend-1': 2000},
      );
      expect(reopen.mode, SplitMode.custom);
      expect(reopen.amountsCents, {'me': 1000, 'friend-1': 2000});
    });

    test('a split without me reopens as Custom so me stays at 0', () {
      final reopen = reopenSavedSplit(
        totalCents: 3000,
        friendCents: {'friend-1': 1500, 'friend-2': 1500},
      );
      expect(reopen.mode, SplitMode.custom);
      expect(reopen.amountsCents['me'], 0);
    });
  });

  testWidgets('edit split keeps the renamed title and reopens Equal', (
    tester,
  ) async {
    final repository = _FakeRepository();
    final popped = await _saveEditedSplit(
      tester,
      repository: repository,
      draft: ReceiptDraft(
        id: 'edit-expense-1',
        createdAt: DateTime(2026, 12, 18),
        imageFileName: '',
        // Seeded from the saved expense, as Expense detail now does.
        extraction: ReceiptExtraction(
          rawText: '',
          merchant: 'Mamak',
          total: 30,
          date: DateTime.utc(2026, 12, 17, 16).toLocal(),
          script: 'cloud',
        ),
        groupId: 'group-1',
        mode: SplitMode.equal,
        participantIds: const ['me', 'friend-1'],
      ),
    );

    final saved = repository.updatedExpense!;
    expect(saved.title, 'Team lunch');
    expect(saved.receiptTotal, 30);
    expect(saved.revision, 3);
    expect(saved.shares.single.friendId, 'friend-1');
    expect(saved.shares.single.baseAmount, 15);
    // The detail screen updates itself from this instead of a cached list.
    expect(popped, same(saved));
  });

  testWidgets('a reopened Custom split with no items stays Custom', (
    tester,
  ) async {
    final repository = _FakeRepository();
    await _saveEditedSplit(
      tester,
      repository: repository,
      draft: ReceiptDraft(
        id: 'edit-expense-1',
        createdAt: DateTime(2026, 12, 18),
        imageFileName: '',
        extraction: const ReceiptExtraction(
          rawText: '',
          merchant: 'Mamak',
          total: 30,
          script: 'cloud',
        ),
        groupId: 'group-1',
        mode: SplitMode.custom,
        participantIds: const ['me', 'friend-1'],
        customAmountsCents: const {'me': 1000, 'friend-1': 2000},
      ),
    );

    expect(repository.updatedExpense!.shares.single.baseAmount, 20);
  });

  testWidgets('saving again after a timeout reuses the expense id', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync('scan_split_retry');
    addTearDown(() {
      // Windows can still hold the photo open for a moment after saving.
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException catch (_) {}
    });
    final inbox = ReceiptInbox(directory: () async => tempDir);
    final source = File('${tempDir.path}/receipt.jpg')
      ..writeAsBytesSync([1, 2, 3]);
    final draft =
        await tester.runAsync(
              () => inbox.add(
                sourcePath: source.path,
                extraction: const ReceiptExtraction(
                  rawText: '',
                  merchant: 'Mamak',
                  total: 20,
                  script: 'cloud',
                ),
              ),
            )
            as ReceiptDraft;
    final repository = _TimeoutOnceRepository();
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

    for (var attempt = 0; attempt < 2; attempt++) {
      await tester.ensureVisible(find.text('Save split'));
      await tester.runAsync(() async {
        await tester.tap(find.text('Save split'));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
    }

    expect(repository.createdIds, hasLength(2));
    expect(repository.createdIds.toSet(), hasLength(1));
    // The timed-out try may have been stored, so its photo is kept.
    expect(repository.deletedProofs, isEmpty);
  });

  testWidgets('back with unsaved split changes asks first', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('scan_split_back');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<Object?>(
              context,
              MaterialPageRoute(
                builder: (_) => ScanSplitScreen(
                  repository: _FakeRepository(),
                  inbox: ReceiptInbox(directory: () async => tempDir),
                  draft: ReceiptDraft(
                    id: 'edit-expense-1',
                    createdAt: DateTime(2026, 12, 18),
                    imageFileName: '',
                    extraction: const ReceiptExtraction(
                      rawText: '',
                      merchant: 'Mamak',
                      total: 30,
                      script: 'cloud',
                    ),
                    groupId: 'group-1',
                    mode: SplitMode.equal,
                    participantIds: const ['me', 'friend-1'],
                  ),
                  editingExpense: _savedExpense(),
                  existingShares: const [_ahmadShare],
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // No changes: back leaves straight away.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Edit split'), findsNothing);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Merchant'),
      'Mamak Corner',
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Leave without saving?'), findsOneWidget);

    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Edit split'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Edit split'), findsNothing);
  });

  Future<ReceiptDraft> unscannedDraft(
    WidgetTester tester,
    Directory dir,
  ) async {
    final inbox = ReceiptInbox(directory: () async => dir);
    final source = File('${dir.path}/receipt.jpg')..writeAsBytesSync([1, 2]);
    return await tester.runAsync(() => inbox.add(sourcePath: source.path))
        as ReceiptDraft;
  }

  testWidgets('a failed scan offers try again and split without scan', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync('scan_split_fail');
    addTearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException catch (_) {}
    });
    final draft = await unscannedDraft(tester, tempDir);
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ScanSplitScreen(
          repository: _FakeRepository(),
          inbox: ReceiptInbox(directory: () async => tempDir),
          draft: draft,
          scanner: ReceiptScanner(
            onDevice: (_) async => throw Exception('camera roll unreadable'),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Could not read this receipt'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    await tester.tap(find.text('Split without scan'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();

    // No items read, so it opens an Equal split with the total typed in.
    expect(find.text('Review & split'), findsOneWidget);
    expect(find.text('Enter the receipt total'), findsWidgets);
  });

  testWidgets('a slow scan shows time and lets you split later', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync('scan_split_slow');
    addTearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException catch (_) {}
    });
    final draft = await unscannedDraft(tester, tempDir);
    final reading = Completer<ReceiptExtraction>();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<Object?>(
              context,
              MaterialPageRoute(
                builder: (_) => ScanSplitScreen(
                  repository: _FakeRepository(),
                  inbox: ReceiptInbox(directory: () async => tempDir),
                  draft: draft,
                  scanner: ReceiptScanner(onDevice: (_) => reading.future),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Reading your receipt… 3 s'), findsOneWidget);

    await tester.tap(find.text('Split later'));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    reading.complete(const ReceiptExtraction(rawText: '', script: 'cloud'));
  });

  testWidgets('deleting from the inbox asks first', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('inbox_delete');
    addTearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException catch (_) {}
    });
    final inbox = ReceiptInbox(directory: () async => tempDir);
    await unscannedDraft(tester, tempDir);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ReceiptInboxScreen(repository: _FakeRepository(), inbox: inbox),
      ),
    );
    // The inbox reads real files in several steps; give each one real time
    // and a frame.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    expect(find.text('Unscanned receipt'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete draft'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Delete this receipt?'), findsOneWidget);
    await tester.tap(find.text('Keep'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Unscanned receipt'), findsOneWidget);
    expect(await tester.runAsync(() => inbox.list()), hasLength(1));
  });
}
