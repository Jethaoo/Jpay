import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'app_theme.dart';
import 'backend/backend_models.dart';
import 'backend/jpay_repository.dart';
import 'backend/split_engine.dart';
import 'network_status.dart';
import 'receipt_inbox.dart';
import 'widgets/app_ui.dart';

const _meId = 'me';
String _rm(int cents) => 'RM ${(cents / 100).toStringAsFixed(2)}';

/// Slim manual expense entry for non-receipt expenses.
/// Equal | Custom split, reusing the scan-first split engine.
class ManualEntryScreen extends StatefulWidget {
  final JpayRepository repository;

  /// Circle to start in, e.g. when opened from that circle's page.
  final String? initialGroupId;

  const ManualEntryScreen({
    super.key,
    required this.repository,
    this.initialGroupId,
  });

  @override
  State<ManualEntryScreen> createState() => _ManualEntryScreenState();
}

class _ManualEntryScreenState extends State<ManualEntryScreen> {
  final _titleController = TextEditingController();
  final _amountController = TextEditingController();
  final Map<String, TextEditingController> _customControllers = {};
  List<GroupRecord> _groups = const [];
  List<GroupFriendRecord> _friends = const [];
  List<ExpenseCategoryRecord> _categories = const [];
  String? _groupId;
  String? _categoryId;
  DateTime _date = DateTime.now();
  SplitMode _mode = SplitMode.equal;
  final Set<String> _participantIds = {_meId};
  bool _loading = true;
  bool _saving = false;
  bool _leaving = false;

  bool get _hasInput =>
      _titleController.text.trim().isNotEmpty ||
      _amountController.text.trim().isNotEmpty ||
      _customControllers.values.any((c) => c.text.trim().isNotEmpty);

  /// Back is intercepted once the form is open; saving and Discard set a
  /// flag first, so their own pop goes through.
  bool get _guardsBack => !_loading && !_saving && !_leaving;

  void _leave([Object? result]) {
    setState(() => _leaving = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context, result);
    });
  }

  Future<void> _onBack(bool didPop, Object? result) async {
    if (didPop) return;
    if (!_hasInput) {
      _leave(result);
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard this expense?'),
        content: const Text('What you entered is not saved yet.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) _leave(result);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _titleController.dispose();
    _amountController.dispose();
    for (final controller in _customControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final groups = await widget.repository.watchGroups().first;
      final categories = await widget.repository.watchExpenseCategories().first;
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _categories = categories.where((c) => c.isActive).toList();
        _loading = false;
      });
      if (groups.isNotEmpty) {
        final start = groups.any((g) => g.id == widget.initialGroupId)
            ? widget.initialGroupId!
            : groups.first.id;
        await _selectGroup(start);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'load your circles'),
          ),
        ),
      );
    }
  }

  Future<void> _selectGroup(String groupId) async {
    final friends = await widget.repository.watchFriends(groupId).first;
    if (!mounted) return;
    setState(() {
      _groupId = groupId;
      _friends = friends;
      _participantIds
        ..removeWhere(
          (id) => id != _meId && !friends.any((friend) => friend.id == id),
        )
        ..addAll(friends.map((friend) => friend.id));
    });
  }

  /// Adds someone to the chosen circle without leaving this screen.
  Future<void> _addFriend() async {
    final groupId = _groupId;
    if (groupId == null) return;
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add friend'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Name'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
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
    // Not disposed here: the dialog still reads it while animating closed.
    if (name == null || name.isEmpty || !mounted) return;
    try {
      final friend = await widget.repository.addFriend(groupId, name);
      if (!mounted || _groupId != groupId) return;
      setState(() {
        _friends = [..._friends, friend];
        _participantIds.add(friend.id);
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'add this friend'),
          ),
        ),
      );
    }
  }

  List<String> get _orderedParticipantIds => [
    if (_participantIds.contains(_meId)) _meId,
    for (final friend in _friends)
      if (_participantIds.contains(friend.id)) friend.id,
  ];

  String _nameOf(String id) {
    if (id == _meId) return 'Me';
    for (final friend in _friends) {
      if (friend.id == id) return friend.name;
    }
    return id;
  }

  int get _totalCents =>
      toCents(double.tryParse(_amountController.text.trim()) ?? 0);

  SplitResult get _result => switch (_mode) {
    SplitMode.custom => SplitEngine.custom(
      totalCents: _totalCents,
      participantIds: _orderedParticipantIds,
      amountsCents: {
        for (final id in _orderedParticipantIds)
          id: toCents(
            double.tryParse(_customControllers[id]?.text.trim() ?? '') ?? 0,
          ),
      },
    ),
    _ => SplitEngine.equal(
      totalCents: _totalCents,
      participantIds: _orderedParticipantIds,
    ),
  };

  String? get _saveBlocker {
    if (_titleController.text.trim().isEmpty) return 'Enter a title';
    if (_groupId == null) return 'Pick a circle first';
    if (_totalCents <= 0) return 'Enter the amount';
    final result = _result;
    if (result.remainingCents != 0) {
      return result.remainingCents > 0
          ? '${_rm(result.remainingCents)} still to allocate'
          : '${_rm(-result.remainingCents)} over the total';
    }
    final friendShares = result.sharesCents.entries.where(
      (entry) => entry.key != _meId && entry.value > 0,
    );
    if (friendShares.isEmpty) return 'Add at least one friend to the split';
    return null;
  }

  Future<void> _save() async {
    final blocker = _saveBlocker;
    if (blocker != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(blocker)));
      return;
    }
    setState(() => _saving = true);
    try {
      final result = _result;
      await widget.repository.createExpense(
        _groupId!,
        ExpenseDraft(
          id: const Uuid().v4(),
          title: _titleController.text.trim(),
          categoryId: _categoryId,
          // My share is receiptTotal minus the friends' shares, so the
          // total must include my part even though it has no share row.
          receiptTotal: _totalCents / 100,
          expenseDate: _date,
          shares: [
            for (final entry in result.sharesCents.entries)
              if (entry.key != _meId && entry.value > 0)
                ExpenseShareDraft(
                  friendId: entry.key,
                  friendName: _nameOf(entry.key),
                  baseAmount: entry.value / 100,
                ),
          ],
        ),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Expense saved')));
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'save this expense'),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: !_guardsBack,
    onPopInvokedWithResult: _onBack,
    child: _buildScreen(context),
  );

  Widget _buildScreen(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('Manual expense')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final result = _result;
    final blocker = _saveBlocker;
    return Scaffold(
      appBar: AppBar(title: const Text('Manual expense')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          AppSectionCard(
            child: Column(
              children: [
                TextField(
                  controller: _titleController,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Title',
                    hintText: 'e.g. Movie tickets',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _amountController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [MoneyInputFormatter()],
                        decoration: const InputDecoration(
                          labelText: 'Amount (RM)',
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: _date,
                            firstDate: DateTime(2020),
                            lastDate: DateTime.now().add(
                              const Duration(days: 1),
                            ),
                          );
                          if (picked != null && mounted) {
                            setState(() => _date = picked);
                          }
                        },
                        icon: const Icon(Icons.calendar_today_outlined),
                        label: Text(
                          '${_date.day}/${_date.month}/${_date.year}',
                        ),
                      ),
                    ),
                  ],
                ),
                if (_categories.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    initialValue: _categoryId,
                    decoration: const InputDecoration(labelText: 'Category'),
                    items: [
                      const DropdownMenuItem(
                        value: null,
                        child: Text('No category'),
                      ),
                      for (final category in _categories)
                        DropdownMenuItem(
                          value: category.id,
                          child: Text(category.name),
                        ),
                    ],
                    onChanged: (value) => setState(() => _categoryId = value),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (_groups.isEmpty)
            const AppSectionCard(
              child: Text(
                'Create a circle on the Circles tab first, then add '
                'friends to it.',
              ),
            )
          else
            AppSectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.group_outlined, size: 20),
                      const SizedBox(width: 12),
                      const Text('Circle'),
                      const SizedBox(width: 16),
                      Expanded(
                        child: DropdownButton<String>(
                          value: _groupId,
                          isExpanded: true,
                          underline: const SizedBox.shrink(),
                          items: [
                            for (final group in _groups)
                              DropdownMenuItem(
                                value: group.id,
                                child: Text(group.name),
                              ),
                          ],
                          onChanged: (groupId) {
                            if (groupId != null) _selectGroup(groupId);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Who is splitting?',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _participantChip(_meId, 'Me'),
                      for (final friend in _friends)
                        _participantChip(friend.id, friend.name),
                      ActionChip(
                        avatar: const Icon(Icons.person_add_alt_outlined),
                        label: const Text('Add friend'),
                        onPressed: _addFriend,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          SegmentedButton<SplitMode>(
            segments: const [
              ButtonSegment(value: SplitMode.equal, label: Text('Equal')),
              ButtonSegment(value: SplitMode.custom, label: Text('Custom')),
            ],
            selected: {_mode},
            onSelectionChanged: (selection) =>
                setState(() => _mode = selection.first),
          ),
          const SizedBox(height: 16),
          AppSectionCard(
            child: Column(
              children: [
                for (final id in _orderedParticipantIds)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        Expanded(child: Text(_nameOf(id))),
                        if (_mode == SplitMode.custom)
                          SizedBox(
                            width: 130,
                            child: TextField(
                              controller: _customControllers.putIfAbsent(
                                id,
                                TextEditingController.new,
                              ),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              inputFormatters: [MoneyInputFormatter()],
                              decoration: const InputDecoration(
                                labelText: 'RM',
                                isDense: true,
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                          )
                        else
                          Text(_rm(result.sharesCents[id] ?? 0)),
                      ],
                    ),
                  ),
                if (_mode == SplitMode.custom)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      result.remainingCents == 0
                          ? 'Fully allocated'
                          : result.remainingCents > 0
                          ? '${_rm(result.remainingCents)} remaining to allocate'
                          : '${_rm(-result.remainingCents)} over the total',
                      style: TextStyle(
                        color: result.remainingCents == 0
                            ? AppPalette.green
                            : AppPalette.orange,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Saving…' : blocker ?? 'Save expense'),
          ),
        ),
      ),
    );
  }

  Widget _participantChip(String id, String name) {
    return FilterChip(
      label: Text(name),
      selected: _participantIds.contains(id),
      onSelected: (value) => setState(() {
        if (value) {
          _participantIds.add(id);
        } else if (id != _meId) {
          _participantIds.remove(id);
        }
      }),
    );
  }
}
