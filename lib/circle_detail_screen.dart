import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'backend/backend_models.dart';
import 'backend/jpay_repository.dart';
import 'expense_detail_screen.dart';
import 'network_status.dart';
import 'people.dart';
import 'person_detail_screen.dart';
import 'widgets/app_ui.dart';
import 'widgets/group_name_dialog.dart';

/// New circle page: members, what they owe in this circle, and the
/// circle's expense history. Circles are participant shortcuts, so
/// balances here are a view; settling lives on Person Detail.
class CircleDetailScreen extends StatefulWidget {
  final JpayRepository repository;
  final GroupRecord circle;

  const CircleDetailScreen({
    super.key,
    required this.repository,
    required this.circle,
  });

  @override
  State<CircleDetailScreen> createState() => _CircleDetailScreenState();
}

class _CircleDetailScreenState extends State<CircleDetailScreen> {
  late String _name = widget.circle.name;
  bool _busy = false;

  String get _groupId => widget.circle.id;

  Future<void> _addMember() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add member'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    try {
      await widget.repository.addFriend(_groupId, name);
    } catch (error) {
      if (mounted) _showError(error, 'add this member');
    }
  }

  Future<void> _removeMember(GroupFriendRecord friend) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${friend.name}?'),
        content: const Text(
          'They leave this circle. Past expenses and balances stay.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.repository.removeFriend(friend.id);
    } catch (error) {
      if (mounted) _showError(error, 'remove this member');
    }
  }

  Future<void> _rename() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) =>
          GroupNameDialog(title: 'Rename circle', initialValue: _name),
    );
    if (name == null || name == _name || !mounted) return;
    try {
      await widget.repository.renameGroup(_groupId, name);
      if (mounted) setState(() => _name = name);
    } catch (error) {
      if (mounted) _showError(error, 'rename this circle');
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete circle?'),
        content: Text(
          'Delete “$_name” and all of its expense history? '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.repository.deleteGroup(_groupId);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        _showError(error, 'delete this circle');
      }
    }
  }

  Future<void> _openPerson(String name) async {
    final snapshot = await loadPeopleSnapshot(widget.repository);
    if (!mounted) return;
    final person = snapshot.people
        .where((p) => p.name.toLowerCase() == name.toLowerCase())
        .firstOrNull;
    if (person == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            PersonDetailScreen(repository: widget.repository, person: person),
      ),
    );
  }

  void _showError(Object error, String action) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(networkAwareErrorMessage(error, action: action))),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_name),
        actions: [
          IconButton(
            tooltip: 'Add member',
            icon: const Icon(Icons.person_add_alt_outlined),
            onPressed: _busy ? null : _addMember,
          ),
          PopupMenuButton<String>(
            onSelected: (value) => switch (value) {
              'rename' => _rename(),
              'delete' => _delete(),
              _ => null,
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: Text('Rename circle')),
              PopupMenuItem(value: 'delete', child: Text('Delete circle')),
            ],
          ),
        ],
      ),
      body: StreamBuilder<List<GroupFriendRecord>>(
        stream: widget.repository.watchFriends(_groupId),
        builder: (context, friendSnapshot) {
          if (friendSnapshot.hasError) {
            return _error(friendSnapshot.error!, 'load members');
          }
          if (!friendSnapshot.hasData) return const AppLoadingList();
          final friends = friendSnapshot.data!;
          return StreamBuilder<List<ExpenseRecord>>(
            stream: widget.repository.watchExpenses(_groupId),
            builder: (context, expenseSnapshot) {
              if (expenseSnapshot.hasError) {
                return _error(expenseSnapshot.error!, 'load expenses');
              }
              if (!expenseSnapshot.hasData) return const AppLoadingList();
              final expenses = [...expenseSnapshot.data!]
                ..sort(
                  (a, b) => (b.createdAt ?? b.expenseDate).compareTo(
                    a.createdAt ?? a.expenseDate,
                  ),
                );
              return StreamBuilder<List<ExpenseShareRecord>>(
                stream: widget.repository.watchSharesForGroup(_groupId),
                builder: (context, shareSnapshot) {
                  if (shareSnapshot.hasError) {
                    return _error(shareSnapshot.error!, 'load shares');
                  }
                  if (!shareSnapshot.hasData) return const AppLoadingList();
                  return _content(friends, expenses, shareSnapshot.data!);
                },
              );
            },
          );
        },
      ),
    );
  }

  Widget _error(Object error, String action) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(networkAwareErrorMessage(error, action: action)),
    ),
  );

  Widget _content(
    List<GroupFriendRecord> friends,
    List<ExpenseRecord> expenses,
    List<ExpenseShareRecord> shares,
  ) {
    final owedByFriend = <String, double>{};
    for (final share in shares.where((s) => !s.paid)) {
      final key = share.friendName.trim().toLowerCase();
      owedByFriend[key] = (owedByFriend[key] ?? 0) + share.amount;
    }
    final outstanding = owedByFriend.values.fold(0.0, (a, b) => a + b);
    final owingCount = owedByFriend.values.where((v) => v > 0).length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        AppSectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Outstanding in this circle',
                style: TextStyle(color: AppPalette.secondaryLabel),
              ),
              const SizedBox(height: 6),
              Text(
                'RM ${outstanding.toStringAsFixed(2)}',
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                outstanding <= 0
                    ? 'All settled 🎉'
                    : '$owingCount member${owingCount == 1 ? '' : 's'} owing',
                style: const TextStyle(color: AppPalette.secondaryLabel),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Members',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ),
            TextButton.icon(
              onPressed: _addMember,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Add member'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (friends.isEmpty)
          const AppSectionCard(
            child: Text(
              'No members yet. Add the people in this gang.',
              style: TextStyle(color: AppPalette.secondaryLabel),
            ),
          )
        else
          AppSectionCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < friends.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 16),
                  ListTile(
                    leading: CircleAvatar(
                      child: Text(
                        friends[i].name.isEmpty
                            ? '?'
                            : friends[i].name[0].toUpperCase(),
                      ),
                    ),
                    title: Text(friends[i].name),
                    subtitle: Text(
                      (owedByFriend[friends[i].name.trim().toLowerCase()] ??
                                  0) >
                              0
                          ? 'Owes RM ${(owedByFriend[friends[i].name.trim().toLowerCase()]!).toStringAsFixed(2)} here'
                          : 'Settled here',
                    ),
                    trailing: IconButton(
                      tooltip: 'Remove from circle',
                      icon: const Icon(Icons.person_remove_outlined),
                      onPressed: () => _removeMember(friends[i]),
                    ),
                    onTap: () => _openPerson(friends[i].name),
                  ),
                ],
              ],
            ),
          ),
        const SizedBox(height: 24),
        const Text(
          'Expense history',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        if (expenses.isEmpty)
          const AppSectionCard(
            child: Text(
              'No expenses yet. Scan a receipt from Home.',
              style: TextStyle(color: AppPalette.secondaryLabel),
            ),
          )
        else
          for (final expense in expenses)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: AppSectionCard(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ExpenseDetailScreen(
                      repository: widget.repository,
                      expense: expense,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.receipt_long_outlined),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            expense.title,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${_dateLabel(expense.expenseDate)} · '
                            '${expense.categoryName}',
                            style: const TextStyle(
                              color: AppPalette.secondaryLabel,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      'RM ${(expense.receiptTotal ?? expense.totalWithCharges).toStringAsFixed(2)}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const Icon(Icons.chevron_right_rounded),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  String _dateLabel(DateTime date) {
    final local = date.toLocal();
    return '${local.day}/${local.month}/${local.year}';
  }
}
