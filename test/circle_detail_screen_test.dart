import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/jpay_repository.dart';
import 'package:jpay/circle_detail_screen.dart';

ExpenseShareRecord _share(String id, String name, double amount) =>
    ExpenseShareRecord(
      id: id,
      expenseId: 'expense-1',
      friendId: null,
      friendName: name,
      description: '',
      baseAmount: amount,
      taxAmount: 0,
      serviceAmount: 0,
      amount: amount,
      paid: false,
      paidAt: null,
    );

class _CircleRepository extends Fake implements JpayRepository {
  @override
  Stream<List<GroupFriendRecord>> watchFriends(String groupId) =>
      Stream.value(const [
        // Typed with a double space when the member was added.
        GroupFriendRecord(id: 'f1', groupId: 'g1', name: 'Mary  Jane'),
        GroupFriendRecord(id: 'f2', groupId: 'g1', name: 'Raj Kumar'),
      ]);

  @override
  Stream<List<ExpenseRecord>> watchExpenses(String groupId) => Stream.value([
    ExpenseRecord(
      id: 'expense-1',
      groupId: 'g1',
      title: 'Dinner',
      baseTotal: 30,
      taxPercent: 0,
      servicePercent: 0,
      taxAmount: 0,
      serviceAmount: 0,
      totalWithCharges: 30,
      expenseDate: DateTime(2026, 12, 10),
    ),
  ]);

  @override
  Stream<List<ExpenseShareRecord>> watchAllExpenseShares() =>
      Stream.value([_share('s1', 'Mary Jane', 12)]);

  @override
  Future<String?> createCirclePhotoUrl(String groupId) async => null;
}

void main() {
  testWidgets('a member owes here even if their name has extra spaces', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: CircleDetailScreen(
          repository: _CircleRepository(),
          circle: GroupRecord(
            id: 'g1',
            name: 'Flatmates',
            totalOwed: 12,
            createdAt: DateTime(2026),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Owes RM 12.00 here'), findsOneWidget);
    expect(find.text('Settled here'), findsOneWidget);
  });
}
