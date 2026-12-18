import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'app_theme.dart';
import 'backend/backend_models.dart';
import 'backend/jpay_repository.dart';
import 'expense_detail_screen.dart';
import 'manual_entry_screen.dart';
import 'network_status.dart';
import 'people.dart';
import 'person_detail_screen.dart';
import 'receipt_inbox.dart';
import 'scan_split_screen.dart';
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
  late String? _photoPath = widget.circle.photoPath;
  bool _busy = false;

  String get _groupId => widget.circle.id;

  Future<void> _changePhoto() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose circle photo'),
              onTap: () => Navigator.pop(context, 'choose'),
            ),
            if (_photoPath != null)
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: const Text('Remove photo'),
                onTap: () => Navigator.pop(context, 'remove'),
              ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    try {
      if (action == 'remove') {
        await widget.repository.setCirclePhoto(_groupId, null);
        if (mounted) setState(() => _photoPath = null);
        return;
      }
      final image = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 82,
        maxWidth: 1200,
        maxHeight: 1200,
      );
      if (image == null || !mounted) return;
      final bytes = await image.readAsBytes();
      final path = await widget.repository.uploadProfilePicture(bytes);
      await widget.repository.setCirclePhoto(_groupId, path);
      if (mounted) setState(() => _photoPath = path);
    } catch (error) {
      if (mounted) _showError(error, 'update the circle photo');
    }
  }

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

  /// Name of the member whose page is loading, shown as a spinner on the
  /// row: building their totals reads every circle and can take seconds.
  String? _openingName;

  Future<void> _openPerson(String name) async {
    if (_openingName != null) return;
    setState(() => _openingName = name);
    PeopleSnapshot snapshot;
    try {
      snapshot = await loadPeopleSnapshot(widget.repository);
    } catch (error) {
      if (mounted) _showError(error, 'open this member');
      return;
    } finally {
      if (mounted) setState(() => _openingName = null);
    }
    if (!mounted) return;
    final person = snapshot.people
        .where((p) => normalizePersonName(p.name) == normalizePersonName(name))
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

  /// Add an expense already set to this circle: scan or type it in.
  Future<void> _addExpense() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.document_scanner_outlined),
              title: const Text('Scan a receipt'),
              onTap: () => Navigator.pop(context, 'scan'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_note_outlined),
              title: const Text('Enter manually'),
              subtitle: const Text('For expenses without a receipt'),
              onTap: () => Navigator.pop(context, 'manual'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'scan') {
      await startScanSplit(
        context,
        repository: widget.repository,
        inbox: ReceiptInbox.shared,
        groupId: _groupId,
      );
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ManualEntryScreen(
            repository: widget.repository,
            initialGroupId: _groupId,
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : _addExpense,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add expense'),
      ),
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
      // Same name rule as Home, so both count the same people.
      final key = normalizePersonName(share.friendName);
      owedByFriend[key] = (owedByFriend[key] ?? 0) + share.amount;
    }
    final outstanding = owedByFriend.values.fold(0.0, (a, b) => a + b);
    final owingCount = owedByFriend.values.where((v) => v > 0).length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        Row(
          children: [
            InkWell(
              onTap: _changePhoto,
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                alignment: Alignment.bottomRight,
                children: [
                  CirclePhotoAvatar(
                    repository: widget.repository,
                    group: GroupRecord(
                      id: widget.circle.id,
                      name: _name,
                      totalOwed: widget.circle.totalOwed,
                      createdAt: widget.circle.createdAt,
                      photoPath: _photoPath,
                    ),
                    size: 72,
                  ),
                  const CircleAvatar(
                    radius: 13,
                    backgroundColor: AppPalette.blue,
                    child: Icon(
                      Icons.photo_camera_outlined,
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _name,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${friends.length} member${friends.length == 1 ? '' : 's'} · tap photo to change',
                    style: TextStyle(color: AppPalette.secondaryLabel),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        AppSectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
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
                style: TextStyle(color: AppPalette.secondaryLabel),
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
          AppSectionCard(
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
                    trailing: _openingName == friends[i].name
                        ? const SizedBox(
                            width: 48,
                            height: 48,
                            child: Padding(
                              padding: EdgeInsets.all(14),
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : IconButton(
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
          AppSectionCard(
            child: Text(
              'No expenses yet. Tap Add expense to record one.',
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
                            style: TextStyle(color: AppPalette.secondaryLabel),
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

/// Circle photo with initials fallback; loads a signed URL when set.
class CirclePhotoAvatar extends StatelessWidget {
  final JpayRepository repository;
  final GroupRecord group;
  final double size;

  const CirclePhotoAvatar({
    super.key,
    required this.repository,
    required this.group,
    this.size = 56,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppPalette.blue,
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child: Text(
        group.name.isEmpty ? '?' : group.name[0].toUpperCase(),
        style: TextStyle(
          color: Colors.white,
          fontSize: size * 0.43,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    if (group.photoPath == null) return fallback;
    return FutureBuilder<String?>(
      future: repository.createCirclePhotoUrl(group.id),
      builder: (context, snapshot) {
        final url = snapshot.data;
        if (url == null) return fallback;
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.network(
            url,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback,
          ),
        );
      },
    );
  }
}
