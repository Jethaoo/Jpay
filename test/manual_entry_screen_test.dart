import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/jpay_repository.dart';
import 'package:jpay/manual_entry_screen.dart';

class _FakeRepository extends Fake implements JpayRepository {
  ExpenseDraft? createdExpense;

  @override
  Stream<List<GroupRecord>> watchGroups() => Stream.value([
    GroupRecord(
      id: 'group-1',
      name: 'Movie night',
      totalOwed: 0,
      createdAt: DateTime(2026, 12, 1),
    ),
    GroupRecord(
      id: 'group-2',
      name: 'Flatmates',
      totalOwed: 0,
      createdAt: DateTime(2026, 12, 2),
    ),
  ]);

  final addedFriends = <String>[];

  @override
  Future<GroupFriendRecord> addFriend(String groupId, String name) async {
    addedFriends.add('$groupId:$name');
    return GroupFriendRecord(id: 'friend-new', groupId: groupId, name: name);
  }

  @override
  Stream<List<GroupFriendRecord>> watchFriends(String groupId) =>
      Stream.value(const [
        GroupFriendRecord(id: 'friend-1', groupId: 'group-1', name: 'Ahmad'),
        GroupFriendRecord(id: 'friend-2', groupId: 'group-1', name: 'Siti'),
      ]);

  @override
  Stream<List<ExpenseCategoryRecord>> watchExpenseCategories() =>
      Stream.value(const []);

  @override
  Future<String> createExpense(String groupId, ExpenseDraft expense) async {
    createdExpense = expense;
    return expense.id!;
  }
}

void main() {
  testWidgets('equal split saves the full total, my part included', (
    tester,
  ) async {
    final repository = _FakeRepository();
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ManualEntryScreen(repository: repository),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'Title'),
      'Movie tickets',
    );
    // Typed with a decimal comma, as many phone keyboards offer.
    await tester.enterText(
      find.widgetWithText(TextField, 'Amount (RM)'),
      '90,00',
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save expense'));
    await tester.runAsync(() async {
      await tester.tap(find.text('Save expense'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    final expense = repository.createdExpense!;
    // My RM30 has no share row; it is receiptTotal minus the friends'.
    expect(expense.receiptTotal, 90);
    expect(expense.shares.map((s) => s.baseAmount), [30, 30]);
  });

  testWidgets('back after typing asks before discarding', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<Object?>(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    ManualEntryScreen(repository: _FakeRepository()),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Title'),
      'Movie tickets',
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Discard this expense?'), findsOneWidget);

    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Manual expense'), findsNothing);
  });

  testWidgets('from a circle page it starts there and can add a friend', (
    tester,
  ) async {
    final repository = _FakeRepository();
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ManualEntryScreen(
          repository: repository,
          initialGroupId: 'group-2',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Flatmates'), findsOneWidget);
    expect(find.text('Movie night'), findsNothing);

    await tester.tap(find.text('Add friend'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Raj Kumar');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    expect(repository.addedFriends, ['group-2:Raj Kumar']);
    final chip = tester.widget<FilterChip>(
      find.widgetWithText(FilterChip, 'Raj Kumar'),
    );
    expect(chip.selected, isTrue);
  });
}
