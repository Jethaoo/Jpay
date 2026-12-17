import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/people.dart';

ExpenseRecord _expense(String id, String groupId, String title, int day) =>
    ExpenseRecord(
      id: id,
      groupId: groupId,
      title: title,
      baseTotal: 0,
      taxPercent: 0,
      servicePercent: 0,
      taxAmount: 0,
      serviceAmount: 0,
      totalWithCharges: 0,
      expenseDate: DateTime(2026, 12, day),
    );

ExpenseShareRecord _share(
  String id,
  String expenseId,
  String name,
  double amount, {
  bool paid = false,
}) => ExpenseShareRecord(
  id: id,
  expenseId: expenseId,
  friendId: null,
  friendName: name,
  description: '',
  baseAmount: amount,
  taxAmount: 0,
  serviceAmount: 0,
  amount: amount,
  paid: paid,
  paidAt: paid ? DateTime(2026, 12, 15) : null,
);

void main() {
  test('merges same friend across groups into one balance', () {
    final people = buildPeople(
      shares: [
        _share('s1', 'e1', 'Ahmad', 20),
        _share('s2', 'e2', ' ahmad ', 15),
        _share('s3', 'e1', 'Bala', 10, paid: true),
        _share('s4', 'e2', 'Bala', 5),
      ],
      expensesById: {
        'e1': _expense('e1', 'g1', 'Steamboat', 10),
        'e2': _expense('e2', 'g2', 'Office lunch', 12),
      },
      circleNameByGroupId: {'g1': 'Steamboat gang', 'g2': 'Office'},
      friendsByGroup: {
        'g1': const [
          GroupFriendRecord(id: 'f1', groupId: 'g1', name: 'Ahmad'),
          GroupFriendRecord(id: 'f2', groupId: 'g1', name: 'Chong'),
        ],
      },
    );

    expect(people.map((p) => p.name), ['Ahmad', 'Bala', 'Chong']);
    final ahmad = people.first;
    expect(ahmad.totalOwed, 35);
    expect(ahmad.circleNames, ['Office', 'Steamboat gang']);
    expect(ahmad.oldestUnpaidDate, DateTime(2026, 12, 10));
    expect(people[1].totalOwed, 5);
    expect(people[1].paidShares, hasLength(1));
    expect(people[2].totalOwed, 0);
  });

  test('reminder text lists unpaid expenses and total', () {
    final people = buildPeople(
      shares: [_share('s1', 'e1', 'Ahmad', 23.50)],
      expensesById: {'e1': _expense('e1', 'g1', 'Mamak dinner', 10)},
      circleNameByGroupId: {'g1': 'Steamboat gang'},
    );
    final text = buildReminderText(people.single);
    expect(text, contains('Mamak dinner (Steamboat gang) — RM 23.50'));
    expect(text, contains('Total: RM 23.50'));
  });
}
