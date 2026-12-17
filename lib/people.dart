import 'backend/backend_models.dart';
import 'backend/jpay_repository.dart';

/// A person merged across groups by normalized name.
///
/// Until the phase 5 migration creates global people rows, the same
/// friend in two groups is merged here by name, so balances are
/// per-person across everything.
class PersonSummary {
  final String key;
  final String name;
  final List<PersonShare> shares;

  /// Circle (group) names this person appears in.
  final List<String> circleNames;

  const PersonSummary({
    required this.key,
    required this.name,
    required this.shares,
    required this.circleNames,
  });

  List<PersonShare> get unpaidShares =>
      shares.where((share) => !share.share.paid).toList();

  List<PersonShare> get paidShares =>
      shares.where((share) => share.share.paid).toList();

  double get totalOwed =>
      unpaidShares.fold(0, (sum, share) => sum + share.share.amount);

  DateTime? get oldestUnpaidDate {
    DateTime? oldest;
    for (final share in unpaidShares) {
      final date = share.expense?.expenseDate;
      if (date != null && (oldest == null || date.isBefore(oldest))) {
        oldest = date;
      }
    }
    return oldest;
  }
}

class PersonShare {
  final ExpenseShareRecord share;
  final ExpenseRecord? expense;
  final String circleName;

  const PersonShare({
    required this.share,
    required this.expense,
    required this.circleName,
  });
}

String normalizePersonName(String name) =>
    name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Builds per-person summaries from all shares, with expense and circle
/// context. People with no shares at all (just group members) are
/// included with zero balance when [friendsByGroup] is given.
List<PersonSummary> buildPeople({
  required List<ExpenseShareRecord> shares,
  required Map<String, ExpenseRecord> expensesById,
  required Map<String, String> circleNameByGroupId,
  Map<String, List<GroupFriendRecord>> friendsByGroup = const {},
}) {
  final names = <String, String>{};
  final sharesByKey = <String, List<PersonShare>>{};
  final circlesByKey = <String, Set<String>>{};

  void notePerson(String name, String circleName) {
    final key = normalizePersonName(name);
    if (key.isEmpty) return;
    names.putIfAbsent(key, () => name.trim());
    sharesByKey.putIfAbsent(key, () => []);
    if (circleName.isNotEmpty) {
      circlesByKey.putIfAbsent(key, () => {}).add(circleName);
    }
  }

  for (final entry in friendsByGroup.entries) {
    final circleName = circleNameByGroupId[entry.key] ?? '';
    for (final friend in entry.value) {
      notePerson(friend.name, circleName);
    }
  }

  for (final share in shares) {
    final expense = expensesById[share.expenseId];
    final circleName = expense == null
        ? ''
        : circleNameByGroupId[expense.groupId] ?? '';
    notePerson(share.friendName, circleName);
    final key = normalizePersonName(share.friendName);
    if (key.isEmpty) continue;
    sharesByKey[key]!.add(
      PersonShare(share: share, expense: expense, circleName: circleName),
    );
  }

  final people = [
    for (final entry in names.entries)
      PersonSummary(
        key: entry.key,
        name: entry.value,
        shares: sharesByKey[entry.key]!
          ..sort((a, b) {
            final aDate = a.expense?.expenseDate;
            final bDate = b.expense?.expenseDate;
            if (aDate == null && bDate == null) return 0;
            if (aDate == null) return 1;
            if (bDate == null) return -1;
            return bDate.compareTo(aDate);
          }),
        circleNames: (circlesByKey[entry.key] ?? const <String>{}).toList()
          ..sort(),
      ),
  ];

  people.sort((a, b) {
    final byOwed = b.totalOwed.compareTo(a.totalOwed);
    return byOwed != 0
        ? byOwed
        : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return people;
}

/// Loads everything needed for people-first surfaces in one snapshot.
class PeopleSnapshot {
  final List<GroupRecord> groups;
  final List<PersonSummary> people;
  final List<ExpenseRecord> recentExpenses;
  final Map<String, String> circleNameByGroupId;

  const PeopleSnapshot({
    required this.groups,
    required this.people,
    required this.recentExpenses,
    required this.circleNameByGroupId,
  });

  double get totalOwed =>
      people.fold(0, (sum, person) => sum + person.totalOwed);
}

Future<PeopleSnapshot> loadPeopleSnapshot(JpayRepository repository) async {
  final groups = await repository.watchGroups().first;
  final circleNameByGroupId = {
    for (final group in groups) group.id: group.name,
  };
  final friendsByGroup = <String, List<GroupFriendRecord>>{};
  final expensesById = <String, ExpenseRecord>{};
  for (final group in groups) {
    friendsByGroup[group.id] = await repository.watchFriends(group.id).first;
    for (final expense in await repository.watchExpenses(group.id).first) {
      expensesById[expense.id] = expense;
    }
  }
  final shares = await repository.watchAllExpenseShares().first;
  // Recent means recently saved, not receipt date: an old receipt
  // scanned today must appear at the top after saving.
  final recentExpenses = expensesById.values.toList()
    ..sort(
      (a, b) => (b.createdAt ?? b.expenseDate).compareTo(
        a.createdAt ?? a.expenseDate,
      ),
    );
  return PeopleSnapshot(
    groups: groups,
    people: buildPeople(
      shares: shares,
      expensesById: expensesById,
      circleNameByGroupId: circleNameByGroupId,
      friendsByGroup: friendsByGroup,
    ),
    recentExpenses: recentExpenses,
    circleNameByGroupId: circleNameByGroupId,
  );
}

/// Friendly reminder text listing unpaid expenses. The app never sends
/// this itself; Jpay copies/shares it where he likes.
String buildReminderText(PersonSummary person) {
  final unpaid = person.unpaidShares;
  if (unpaid.isEmpty) return '';
  final lines = <String>[
    'Hey ${person.name}, friendly reminder 🙏',
    for (final share in unpaid)
      '• ${share.expense?.title ?? 'Expense'}'
          '${share.circleName.isEmpty ? '' : ' (${share.circleName})'}'
          ' — RM ${share.share.amount.toStringAsFixed(2)}',
    'Total: RM ${person.totalOwed.toStringAsFixed(2)}. Thanks!',
  ];
  return lines.join('\n');
}
