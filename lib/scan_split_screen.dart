import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import 'app_theme.dart';
import 'backend/backend_models.dart';
import 'backend/d1_jpay_repository.dart' show JpayApiException;
import 'backend/jpay_repository.dart';
import 'backend/split_engine.dart';
import 'network_status.dart';
import 'receipt_inbox.dart';
import 'services/receipt_scanner.dart';
import 'widgets/app_ui.dart';

const meParticipantId = 'me';

/// How to reopen a saved split that kept no per-item assignments (an
/// Equal or Custom split). The mode is not stored, so it is read back from
/// the saved amounts: Equal when I am in it and everyone's share is within
/// a cent of each other (Equal hands out leftover cents one by one),
/// otherwise Custom with each person's saved amount, which always
/// reproduces the saved split exactly.
({SplitMode mode, List<String> participantIds, Map<String, int> amountsCents})
reopenSavedSplit({
  required int totalCents,
  required Map<String, int> friendCents,
}) {
  final myCents = totalCents - friendCents.values.fold<int>(0, (a, b) => a + b);
  final amounts = <String, int>{
    meParticipantId: myCents < 0 ? 0 : myCents,
    ...friendCents,
  };
  final ids = [meParticipantId, ...friendCents.keys];
  final values = amounts.values;
  final spread =
      values.reduce((a, b) => a > b ? a : b) -
      values.reduce((a, b) => a < b ? a : b);
  final equal = myCents > 0 && spread <= 1;
  return (
    mode: equal ? SplitMode.equal : SplitMode.custom,
    participantIds: ids,
    amountsCents: equal ? const {} : amounts,
  );
}

String _rm(int cents) => 'RM ${(cents / 100).toStringAsFixed(2)}';

/// Capture entry: camera and gallery as equal options, because receipts
/// are often snapped quickly and split later.
Future<void> startScanSplit(
  BuildContext context, {
  required JpayRepository repository,
  required ReceiptInbox inbox,
  bool forLater = false,
  String? groupId,
}) async {
  final source = await showModalBottomSheet<ImageSource>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('Camera'),
            onTap: () => Navigator.pop(context, ImageSource.camera),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Gallery'),
            subtitle: const Text('Pick a receipt you snapped earlier'),
            onTap: () => Navigator.pop(context, ImageSource.gallery),
          ),
        ],
      ),
    ),
  );
  if (source == null || !context.mounted) return;
  final picked = await ImagePicker().pickImage(source: source);
  if (picked == null || !context.mounted) return;
  final mimeType = picked.mimeType ?? _mimeFromPath(picked.path);
  var draft = await inbox.add(sourcePath: picked.path, mimeType: mimeType);
  if (groupId != null) {
    // Started from a circle's page: split it in that circle.
    draft = draft.copyWith(groupId: groupId);
    await inbox.save(draft);
  }
  if (!context.mounted) return;
  if (forLater) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Saved to receipt inbox for later')),
    );
    return;
  }
  await Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) =>
          ScanSplitScreen(repository: repository, inbox: inbox, draft: draft),
    ),
  );
}

String _mimeFromPath(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.webp')) return 'image/webp';
  return 'image/jpeg';
}

/// Receipts waiting to be split.
class ReceiptInboxScreen extends StatefulWidget {
  final JpayRepository repository;
  final ReceiptInbox inbox;

  const ReceiptInboxScreen({
    super.key,
    required this.repository,
    required this.inbox,
  });

  @override
  State<ReceiptInboxScreen> createState() => _ReceiptInboxScreenState();
}

class _ReceiptInboxScreenState extends State<ReceiptInboxScreen> {
  late Future<List<ReceiptDraft>> _drafts;

  @override
  void initState() {
    super.initState();
    _drafts = widget.inbox.list();
  }

  void _reload() => setState(() => _drafts = widget.inbox.list());

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Receipt inbox')),
      body: FutureBuilder<List<ReceiptDraft>>(
        future: _drafts,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return AppErrorState(
              message: 'Could not open your receipt inbox.',
              onRetry: _reload,
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final drafts = snapshot.data!;
          if (drafts.isEmpty) {
            return const AppEmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'No receipts waiting',
              message: 'Snap a receipt now and split it when you are free.',
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: drafts.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final draft = drafts[index];
              final extraction = draft.extraction;
              return AppSectionCard(
                padding: EdgeInsets.zero,
                child: ListTile(
                  leading: FutureBuilder<File>(
                    future: widget.inbox.imageFile(draft),
                    builder: (context, fileSnapshot) {
                      final file = fileSnapshot.data;
                      return ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: file == null
                            ? const SizedBox(
                                width: 48,
                                height: 48,
                                child: Icon(Icons.receipt_outlined),
                              )
                            : Image.file(
                                file,
                                width: 48,
                                height: 48,
                                fit: BoxFit.cover,
                              ),
                      );
                    },
                  ),
                  title: Text(
                    extraction?.merchant.isNotEmpty == true
                        ? extraction!.merchant
                        : 'Unscanned receipt',
                  ),
                  subtitle: Text(
                    [
                      if (extraction?.total != null)
                        _rm(toCents(extraction!.total!)),
                      _dateLabel(draft.createdAt),
                      if (extraction == null) 'tap to scan',
                    ].join(' · '),
                  ),
                  trailing: IconButton(
                    tooltip: 'Delete draft',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      // The inbox holds the only copy of this photo.
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('Delete this receipt?'),
                          content: const Text(
                            'The photo is removed from this phone. '
                            'This cannot be undone.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              child: const Text('Keep'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(context, true),
                              style: FilledButton.styleFrom(
                                backgroundColor: AppPalette.red,
                              ),
                              child: const Text('Delete'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed != true) return;
                      await widget.inbox.delete(draft);
                      _reload();
                    },
                  ),
                  onTap: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ScanSplitScreen(
                          repository: widget.repository,
                          inbox: widget.inbox,
                          draft: draft,
                        ),
                      ),
                    );
                    _reload();
                  },
                ),
              );
            },
          );
        },
      ),
    );
  }
}

String _dateLabel(DateTime date) => '${date.day}/${date.month}/${date.year}';

/// Review a scanned receipt and split it: Items | Equal | Custom.
class ScanSplitScreen extends StatefulWidget {
  final JpayRepository repository;
  final ReceiptInbox inbox;
  final ReceiptDraft draft;
  final ReceiptScanner? scanner;

  /// Edit mode: reopen a saved expense's split and update it in place.
  final ExpenseRecord? editingExpense;
  final List<ExpenseShareRecord> existingShares;
  final List<ExpenseAttachmentRecord> existingAttachments;
  final String? proofUrl;

  const ScanSplitScreen({
    super.key,
    required this.repository,
    required this.inbox,
    required this.draft,
    this.scanner,
    this.editingExpense,
    this.existingShares = const [],
    this.existingAttachments = const [],
    this.proofUrl,
  });

  bool get isEditing => editingExpense != null;

  @override
  State<ScanSplitScreen> createState() => _ScanSplitScreenState();
}

class _ScanSplitScreenState extends State<ScanSplitScreen> {
  ReceiptExtraction? _extraction;
  List<ReceiptItem> _items = const [];
  List<GroupRecord> _groups = const [];
  List<GroupFriendRecord> _friends = const [];
  String? _groupId;
  SplitMode _mode = SplitMode.items;
  final Set<String> _participantIds = {meParticipantId};
  Map<int, List<String>> _assignments = {};
  Map<int, Map<String, double>> _assignmentUnits = {};
  String _paintId = meParticipantId;
  final Map<String, TextEditingController> _customControllers = {};
  final _merchantController = TextEditingController();
  final _totalController = TextEditingController();
  DateTime _date = DateTime.now();
  bool _loading = true;
  bool _scanning = false;
  bool _saving = false;
  String? _error;

  /// Ids for a new expense, kept across save attempts: if a save timed out
  /// after the server stored it, trying again cannot create a second one.
  final String _newExpenseId = const Uuid().v4();
  final String _newAttachmentId = const Uuid().v4();

  /// Seconds spent reading the receipt, shown so a 15–45 s cloud scan
  /// does not look like a hang.
  int _scanSeconds = 0;
  Timer? _scanTimer;

  /// Snapshot of the split once loaded; back compares against it.
  String? _baseline;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.draft.mode;
    _assignments = {
      for (final entry in widget.draft.assignments.entries)
        entry.key: [...entry.value],
    };
    _assignmentUnits = {
      for (final entry in widget.draft.assignmentUnits.entries)
        entry.key: {...entry.value},
    };
    _participantIds.addAll(widget.draft.participantIds);
    if (widget.isEditing) {
      final extraction = widget.draft.extraction;
      if (extraction != null) {
        _assignments = {
          for (final entry in extraction.itemAssignments.entries)
            entry.key: [...entry.value],
        };
        _assignmentUnits = {
          for (final entry in extraction.itemAssignmentUnits.entries)
            entry.key: {...entry.value},
        };
        for (final ids in _assignments.values) {
          _participantIds.addAll(ids);
        }
      }
      for (final share in widget.existingShares) {
        if (share.friendId != null) _participantIds.add(share.friendId!);
      }
    }
    _load();
  }

  @override
  void dispose() {
    _scanTimer?.cancel();
    _merchantController.dispose();
    _totalController.dispose();
    for (final controller in _customControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// [skipScan]: split without reading the photo; amounts are typed in.
  Future<void> _load({bool skipScan = false}) async {
    try {
      var extraction =
          widget.draft.extraction ??
          (skipScan
              ? const ReceiptExtraction(rawText: '', script: 'manual')
              : null);
      if (extraction == null) {
        setState(() {
          _scanning = true;
          _scanSeconds = 0;
        });
        _scanTimer?.cancel();
        _scanTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted) setState(() => _scanSeconds++);
        });
        final image = await widget.inbox.imageFile(widget.draft);
        try {
          extraction = await (widget.scanner ?? ReceiptScanner.shared).scan(
            image.path,
          );
        } finally {
          _scanTimer?.cancel();
        }
        // Saved even if the user already left with "Split later".
        await widget.inbox.save(widget.draft.copyWith(extraction: extraction));
      }
      final groups = await widget.repository.watchGroups().first;
      if (!mounted) return;
      setState(() {
        _extraction = extraction;
        _items = [...extraction!.items];
        _groups = groups;
        _merchantController.text = extraction.merchant;
        _totalController.text = extraction.total?.toStringAsFixed(2) ?? '';
        _date = extraction.date ?? DateTime.now();
        if (_items.isEmpty && _mode == SplitMode.items) {
          _mode = SplitMode.equal;
        }
        _scanning = false;
      });
      final initialGroup =
          widget.editingExpense?.groupId ??
          (groups.any((g) => g.id == widget.draft.groupId)
              ? widget.draft.groupId
              : (groups.isEmpty ? null : groups.first.id));
      if (initialGroup != null) await _selectGroup(initialGroup);
      if (mounted) {
        setState(() => _loading = false);
        _baseline = _snapshot();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _scanning = false;
        _error = networkAwareErrorMessage(error, action: 'scan this receipt');
      });
    }
  }

  Future<void> _selectGroup(String groupId) async {
    final friends = await widget.repository.watchFriends(groupId).first;
    if (!mounted) return;
    setState(() {
      _groupId = groupId;
      _friends = friends;
      final validIds = {meParticipantId, ...friends.map((f) => f.id)};
      _participantIds.removeWhere((id) => !validIds.contains(id));
      if (_participantIds.length == 1 && friends.isNotEmpty) {
        _participantIds.addAll(friends.map((f) => f.id));
      }
      _assignments = {
        for (final entry in _assignments.entries)
          entry.key: entry.value.where(validIds.contains).toList(),
      };
      _assignmentUnits = {
        for (final entry in _assignmentUnits.entries)
          entry.key: {
            for (final unit in entry.value.entries)
              if (validIds.contains(unit.key)) unit.key: unit.value,
          },
      };
      if (!_participantIds.contains(_paintId)) _paintId = meParticipantId;
    });
  }

  List<String> get _orderedParticipantIds => [
    if (_participantIds.contains(meParticipantId)) meParticipantId,
    for (final friend in _friends)
      if (_participantIds.contains(friend.id)) friend.id,
  ];

  String _nameOf(String participantId) {
    if (participantId == meParticipantId) return 'Me';
    for (final friend in _friends) {
      if (friend.id == participantId) return friend.name;
    }
    return participantId;
  }

  int get _totalCents =>
      toCents(double.tryParse(_totalController.text.trim()) ?? 0);

  int get _extrasCents => toCents(_extraction?.extrasTotal ?? 0);

  SplitResult get _result {
    final participants = _orderedParticipantIds;
    return switch (_mode) {
      SplitMode.items => SplitEngine.items(
        participantIds: participants,
        items: [
          for (var i = 0; i < _items.length; i++)
            SplitItem(
              amountCents: toCents(_items[i].amount ?? 0),
              assigneeIds: _assignments[i] ?? const [],
              assigneeWeights: _assignmentUnits[i] ?? const {},
            ),
        ],
        extrasCents: _extrasCents,
        totalCents: _totalCents,
      ),
      SplitMode.equal => SplitEngine.equal(
        totalCents: _totalCents,
        participantIds: participants,
      ),
      SplitMode.custom => SplitEngine.custom(
        totalCents: _totalCents,
        participantIds: participants,
        amountsCents: {
          for (final id in participants)
            id: toCents(
              double.tryParse(_customControllers[id]?.text.trim() ?? '') ?? 0,
            ),
        },
      ),
    };
  }

  String? get _saveBlocker {
    if (_groupId == null) return 'Pick a circle first';
    if (_totalCents <= 0) return 'Enter the receipt total';
    final result = _result;
    if (_mode == SplitMode.items && result.unassignedItemIndexes.isNotEmpty) {
      return '${result.unassignedItemIndexes.length} item(s) not assigned yet';
    }
    if (_mode == SplitMode.items) {
      for (var i = 0; i < _items.length; i++) {
        if (!_isQuantityLine(i)) continue;
        final assigned = _unitsAssigned(i);
        final quantity = _items[i].quantity!;
        if (assigned != quantity) {
          return 'Assign all units: ${_qtyLabel(assigned)}/${_qtyLabel(quantity)} '
              'on ${_items[i].description}';
        }
      }
    }
    if (result.remainingCents != 0) {
      return result.remainingCents > 0
          ? '${_rm(result.remainingCents)} still to allocate'
          : '${_rm(-result.remainingCents)} over the total';
    }
    final friendShares = result.sharesCents.entries.where(
      (entry) => entry.key != meParticipantId && entry.value > 0,
    );
    if (friendShares.isEmpty) return 'Add at least one friend to the split';
    return null;
  }

  ReceiptExtraction _currentExtraction() => _extraction!.copyWith(
    merchant: _merchantController.text.trim(),
    total: _totalCents / 100,
    date: _date,
    items: _items,
    itemAssignments: _mode == SplitMode.items ? _assignments : const {},
    itemAssignmentUnits: _mode == SplitMode.items ? _assignmentUnits : const {},
  );

  /// Everything the user can change on this screen, for spotting unsaved
  /// edits. Custom amounts not shown yet count as their saved value.
  String _snapshot() => jsonEncode([
    _currentExtraction().toJson(),
    _mode.name,
    _groupId,
    _orderedParticipantIds,
    {
      for (final id in _orderedParticipantIds)
        id: _customControllers[id] == null
            ? widget.draft.customAmountsCents[id] ?? 0
            : toCents(
                double.tryParse(_customControllers[id]!.text.trim()) ?? 0,
              ),
    },
  ]);

  /// Back is intercepted while the split is open; saves and the choices
  /// below set [_leaving] or [_saving] first, so their own pop goes through.
  bool get _guardsBack => _baseline != null && !_leaving && !_saving;

  void _leave([Object? result]) {
    setState(() => _leaving = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context, result);
    });
  }

  Future<void> _onBack(bool didPop, Object? result) async {
    if (didPop) return;
    if (_snapshot() == _baseline) {
      _leave(result);
      return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Leave without saving?'),
        content: Text(
          widget.isEditing
              ? 'Your changes to this split are not saved yet.'
              : 'Your split is not saved yet. The receipt stays in your inbox.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'stay'),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'discard'),
            child: const Text('Discard'),
          ),
          if (!widget.isEditing)
            FilledButton(
              onPressed: () => Navigator.pop(context, 'later'),
              child: const Text('Save for later'),
            ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'discard') _leave(result);
    if (choice == 'later') await _saveForLater();
  }

  Future<void> _saveForLater() async {
    setState(() => _leaving = true);
    await widget.inbox.save(
      widget.draft.copyWith(
        extraction: _extraction == null ? null : _currentExtraction(),
        groupId: _groupId,
        mode: _mode,
        participantIds: _orderedParticipantIds,
        assignments: _assignments,
        assignmentUnits: _assignmentUnits,
        customAmountsCents: {
          for (final entry in _customControllers.entries)
            entry.key: toCents(double.tryParse(entry.value.text.trim()) ?? 0),
        },
      ),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Saved to receipt inbox')));
    Navigator.pop(context);
  }

  Future<void> _save() async {
    final blocker = _saveBlocker;
    if (blocker != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(blocker)));
      return;
    }
    if (widget.isEditing) {
      await _saveEdit();
      return;
    }
    setState(() => _saving = true);
    final expenseId = _newExpenseId;
    final attachmentId = _newAttachmentId;
    String? uploadedPath;
    try {
      final image = await widget.inbox.imageFile(widget.draft);
      final bytes = await image.readAsBytes();
      final extension = switch (widget.draft.mimeType) {
        'image/png' => 'png',
        'image/webp' => 'webp',
        _ => 'jpg',
      };
      uploadedPath = await widget.repository.uploadExpenseProof(
        expenseId: expenseId,
        attachmentId: attachmentId,
        extension: extension,
        mimeType: widget.draft.mimeType,
        bytes: bytes,
      );
      final extraction = _currentExtraction();
      final result = _result;
      final shares = <ExpenseShareDraft>[];
      for (final entry in result.sharesCents.entries) {
        if (entry.key == meParticipantId || entry.value <= 0) continue;
        final sharedItems = <String>[
          for (var i = 0; i < _items.length; i++)
            if ((_assignments[i] ?? const []).contains(entry.key))
              (_assignmentUnits[i]?[entry.key] ?? 1) > 1
                  ? '${_items[i].description} ×${_qtyLabel(_assignmentUnits[i]![entry.key]!)}'
                  : _items[i].description,
        ];
        shares.add(
          ExpenseShareDraft(
            friendId: entry.key,
            friendName: _nameOf(entry.key),
            description: _mode == SplitMode.items ? sharedItems.join(', ') : '',
            baseAmount: entry.value / 100,
          ),
        );
      }
      final categories = await widget.repository.watchExpenseCategories().first;
      String? categoryId;
      for (final category in categories) {
        final name = category.name.toLowerCase();
        if (name.contains('food') || name.contains('dining')) {
          categoryId = category.id;
          break;
        }
      }
      final merchant = _merchantController.text.trim();
      await widget.repository.createExpense(
        _groupId!,
        ExpenseDraft(
          id: expenseId,
          title: merchant.isEmpty ? 'Receipt ${_dateLabel(_date)}' : merchant,
          merchant: merchant,
          categoryId: categoryId,
          receiptTotal: _totalCents / 100,
          attachments: [
            ExpenseAttachmentDraft(
              id: attachmentId,
              storagePath: uploadedPath,
              originalFilename: widget.draft.imageFileName,
              mimeType: widget.draft.mimeType,
              sizeBytes: bytes.length,
              sortOrder: 0,
              extraction: extraction,
            ),
          ],
          expenseDate: _date,
          shares: shares,
        ),
      );
      await widget.inbox.delete(widget.draft);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Split saved · ${shares.length} friend(s) owe ${_rm(shares.fold(0, (sum, s) => sum + toCents(s.baseAmount)))}',
          ),
        ),
      );
      Navigator.pop(context, true);
    } catch (error) {
      // Only drop the photo when the server clearly refused the expense.
      // After a timeout (or 409) the expense may exist and need its photo.
      final rejected =
          error is JpayApiException &&
          (error.status == 400 || error.status == 422);
      if (uploadedPath != null && rejected) {
        try {
          await widget.repository.deleteExpenseProofs([uploadedPath]);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'save this split'),
          ),
        ),
      );
    }
  }

  Future<void> _saveEdit() async {
    final expense = widget.editingExpense!;
    if (expense.revision == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Reload this expense before editing.')),
      );
      return;
    }
    final result = _result;
    final existingByFriend = {
      for (final share in widget.existingShares)
        if (share.friendId != null) share.friendId!: share,
    };
    // Paid-share guard: changing or removing a paid share returns it to
    // unpaid (new share id), only after explicit confirmation.
    final changedPaid = <String>[];
    for (final share in widget.existingShares.where((s) => s.paid)) {
      final newCents = share.friendId == null
          ? 0
          : result.sharesCents[share.friendId] ?? 0;
      if (newCents != toCents(share.amount)) {
        changedPaid.add(
          '${share.friendName}: ${_rm(toCents(share.amount))} paid'
          ' -> ${_rm(newCents)}',
        );
      }
    }
    if (changedPaid.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Paid shares will change'),
          content: Text(
            '${changedPaid.join('\n')}\n\n'
            'These shares were already paid. Saving returns them to '
            'unpaid at the new amount.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Save anyway'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _saving = true);
    try {
      final extraction = _currentExtraction();
      final shares = <ExpenseShareDraft>[];
      for (final entry in result.sharesCents.entries) {
        if (entry.key == meParticipantId || entry.value <= 0) continue;
        final existing = existingByFriend[entry.key];
        final keepId =
            existing != null &&
            (!existing.paid || toCents(existing.amount) == entry.value);
        final sharedItems = <String>[
          for (var i = 0; i < _items.length; i++)
            if ((_assignments[i] ?? const []).contains(entry.key))
              (_assignmentUnits[i]?[entry.key] ?? 1) > 1
                  ? '${_items[i].description} ×${_qtyLabel(_assignmentUnits[i]![entry.key]!)}'
                  : _items[i].description,
        ];
        shares.add(
          ExpenseShareDraft(
            shareId: keepId ? existing.id : null,
            friendId: entry.key,
            friendName: _nameOf(entry.key),
            description: _mode == SplitMode.items ? sharedItems.join(', ') : '',
            baseAmount: entry.value / 100,
          ),
        );
      }
      final merchant = _merchantController.text.trim();
      // This screen has no title field, so keep the saved title. Only a
      // title that was just the merchant name follows a merchant fix.
      final title = merchant.isNotEmpty && expense.title == expense.merchant
          ? merchant
          : expense.title;
      final saved = ExpenseDraft(
        id: expense.id,
        title: title,
        merchant: merchant,
        notes: expense.notes,
        categoryId: expense.categoryId,
        receiptTotal: _totalCents / 100,
        location: expense.location,
        attachments: [
          for (var i = 0; i < widget.existingAttachments.length; i++)
            ExpenseAttachmentDraft(
              id: widget.existingAttachments[i].id,
              storagePath: widget.existingAttachments[i].storagePath,
              originalFilename: widget.existingAttachments[i].originalFilename,
              mimeType: widget.existingAttachments[i].mimeType,
              sizeBytes: widget.existingAttachments[i].sizeBytes,
              sortOrder: i,
              extraction: i == 0
                  ? extraction
                  : widget.existingAttachments[i].extraction,
            ),
        ],
        expenseDate: _date,
        shares: shares,
        revision: expense.revision,
      );
      await widget.repository.updateExpense(expense.id, saved);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Split updated')));
      // Hand back what was saved, so the detail screen shows it without
      // re-reading a list that may still be cached.
      Navigator.pop(context, saved);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'update this split'),
          ),
        ),
      );
    }
  }

  Future<void> _addFriend() async {
    if (_groupId == null) return;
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
      final friend = await widget.repository.addFriend(_groupId!, name);
      await _selectGroup(_groupId!);
      if (mounted) setState(() => _participantIds.add(friend.id));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(networkAwareErrorMessage(error, action: 'add friend')),
        ),
      );
    }
  }

  Future<void> _editItem(int index) async {
    final item = _items[index];
    final nameController = TextEditingController(text: item.description);
    final amountController = TextEditingController(
      text: item.amount?.toStringAsFixed(2) ?? '',
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit item'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: const InputDecoration(labelText: 'Item'),
            ),
            TextField(
              controller: amountController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [MoneyInputFormatter()],
              decoration: const InputDecoration(labelText: 'Amount (RM)'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (saved != true || !mounted) return;
    setState(() {
      _items = [..._items];
      _items[index] = ReceiptItem(
        description: nameController.text.trim(),
        amount: double.tryParse(amountController.text.trim()),
        quantity: item.quantity,
      );
    });
  }

  bool _isQuantityLine(int index) {
    final quantity = _items[index].quantity;
    return quantity != null &&
        quantity > 1 &&
        quantity == quantity.roundToDouble();
  }

  double _unitsAssigned(int index) =>
      (_assignmentUnits[index] ?? const {}).values.fold(0, (a, b) => a + b);

  void _changeUnits(int itemIndex, String participantId, double delta) {
    setState(() {
      final units = {
        ...(_assignmentUnits[itemIndex] ?? const <String, double>{}),
      };
      final next = (units[participantId] ?? 0) + delta;
      if (next <= 0) {
        units.remove(participantId);
      } else {
        units[participantId] = next;
      }
      _assignmentUnits = {..._assignmentUnits, itemIndex: units};
      _assignments = {..._assignments, itemIndex: units.keys.toList()};
    });
  }

  void _toggleAssignment(int itemIndex, String participantId) {
    if (_isQuantityLine(itemIndex)) {
      // Tapping a quantity line gives one more unit to the paint person.
      if (_unitsAssigned(itemIndex) < _items[itemIndex].quantity!) {
        _changeUnits(itemIndex, participantId, 1);
      }
      return;
    }
    setState(() {
      final current = [...(_assignments[itemIndex] ?? const <String>[])];
      if (current.contains(participantId)) {
        current.remove(participantId);
      } else {
        current.add(participantId);
      }
      _assignments = {..._assignments, itemIndex: current};
    });
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: !_guardsBack,
    onPopInvokedWithResult: _onBack,
    child: _buildScreen(context),
  );

  void _retry({bool skipScan = false}) {
    setState(() {
      _error = null;
      _loading = true;
    });
    _load(skipScan: skipScan);
  }

  Widget _buildScreen(BuildContext context) {
    if (_scanning) {
      return Scaffold(
        appBar: AppBar(title: const Text('Scan & split')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text('Reading your receipt… $_scanSeconds s'),
                const SizedBox(height: 8),
                Text(
                  'This usually takes 15–45 seconds. The photo is already '
                  'in your receipt inbox, so you can leave and split later.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppPalette.secondaryLabel),
                ),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Split later'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('Scan & split')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null || _extraction == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Scan & split')),
        body: AppEmptyState(
          icon: Icons.receipt_long_outlined,
          title: 'Could not read this receipt',
          message:
              '${_error ?? 'Something went wrong.'} '
              'The photo is safe in your receipt inbox.',
          actionLabel: 'Try again',
          actionIcon: Icons.refresh_rounded,
          onAction: _retry,
          secondaryActionLabel: widget.draft.extraction == null
              ? 'Split without scan'
              : null,
          onSecondaryAction: () => _retry(skipScan: true),
        ),
      );
    }

    final extraction = _extraction!;
    final result = _result;
    final itemsTotalCents = _items.fold(
      0,
      (sum, item) => sum + toCents(item.amount ?? 0),
    );
    final reconciliationGap = _totalCents - itemsTotalCents - _extrasCents;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isEditing ? 'Edit split' : 'Review & split'),
        actions: [
          if (!widget.isEditing)
            TextButton(
              onPressed: _saving ? null : _saveForLater,
              child: const Text('Save for later'),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          if (extraction.issues.isNotEmpty)
            _Banner(
              icon: Icons.warning_amber_rounded,
              color: AppPalette.orange,
              text: extraction.issues.join('\n'),
            ),
          if (_mode == SplitMode.items &&
              _items.isNotEmpty &&
              reconciliationGap.abs() > 1)
            _Banner(
              icon: Icons.info_outline,
              color: AppPalette.cyan,
              text:
                  'Items + extras differ from the total by ${_rm(reconciliationGap.abs())}. '
                  'The difference is spread proportionally so shares still add up.',
            ),
          _ReceiptPreview(
            imageFile: widget.isEditing
                ? null
                : widget.inbox.imageFile(widget.draft),
            proofUrl: widget.proofUrl,
          ),
          const SizedBox(height: 16),
          AppSectionCard(
            child: Column(
              children: [
                TextField(
                  controller: _merchantController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Merchant'),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _totalController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [MoneyInputFormatter()],
                        decoration: const InputDecoration(
                          labelText: 'Total (RM)',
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
                        label: Text(_dateLabel(_date)),
                      ),
                    ),
                  ],
                ),
                if (extraction.extrasTotal != 0) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Extras: ${_extrasLabel(extraction)} — spread proportionally',
                      style: TextStyle(
                        color: AppPalette.secondaryLabel,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          _groupPicker(),
          const SizedBox(height: 16),
          _participantsSection(),
          const SizedBox(height: 16),
          SegmentedButton<SplitMode>(
            segments: const [
              ButtonSegment(value: SplitMode.items, label: Text('Items')),
              ButtonSegment(value: SplitMode.equal, label: Text('Equal')),
              ButtonSegment(value: SplitMode.custom, label: Text('Custom')),
            ],
            selected: {_mode},
            onSelectionChanged: (selection) =>
                setState(() => _mode = selection.first),
          ),
          const SizedBox(height: 16),
          if (_mode == SplitMode.items) _itemsSection(result),
          if (_mode == SplitMode.equal) _equalSection(result),
          if (_mode == SplitMode.custom) _customSection(result),
        ],
      ),
      bottomNavigationBar: _summaryBar(result),
    );
  }

  String _extrasLabel(ReceiptExtraction extraction) {
    final parts = <String>[
      if ((extraction.tax ?? 0) != 0) 'tax ${_rm(toCents(extraction.tax!))}',
      if ((extraction.serviceCharge ?? 0) != 0)
        'service ${_rm(toCents(extraction.serviceCharge!))}',
      if ((extraction.discount ?? 0) != 0)
        'discount -${_rm(toCents(extraction.discount!))}',
      if ((extraction.rounding ?? 0) != 0)
        'rounding ${_rm(toCents(extraction.rounding!))}',
    ];
    return parts.join(' · ');
  }

  Widget _groupPicker() {
    if (_groups.isEmpty) {
      return _Banner(
        icon: Icons.group_outlined,
        color: AppPalette.orange,
        text:
            'Create a circle on the Circles tab first, then come back — '
            'this receipt stays in your inbox.',
      );
    }
    return AppSectionCard(
      child: Row(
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
                  DropdownMenuItem(value: group.id, child: Text(group.name)),
              ],
              onChanged: (groupId) {
                if (groupId != null) _selectGroup(groupId);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _participantsSection() {
    return AppSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Who is splitting?',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _participantChip(meParticipantId, 'Me'),
              for (final friend in _friends)
                _participantChip(friend.id, friend.name),
              ActionChip(
                avatar: const Icon(Icons.add, size: 16),
                label: const Text('Add friend'),
                onPressed: _groupId == null ? null : _addFriend,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _participantChip(String id, String name) {
    final selected = _participantIds.contains(id);
    return FilterChip(
      label: Text(name),
      selected: selected,
      onSelected: (value) {
        setState(() {
          if (value) {
            _participantIds.add(id);
          } else if (id != meParticipantId) {
            _participantIds.remove(id);
            _assignments = {
              for (final entry in _assignments.entries)
                entry.key: entry.value.where((p) => p != id).toList(),
            };
            _assignmentUnits = {
              for (final entry in _assignmentUnits.entries)
                entry.key: {...entry.value}..remove(id),
            };
            if (_paintId == id) _paintId = meParticipantId;
          }
        });
      },
    );
  }

  Widget _itemsSection(SplitResult result) {
    if (_items.isEmpty) {
      return const AppEmptyState(
        icon: Icons.receipt_outlined,
        title: 'No items read',
        message: 'Use Equal or Custom mode for this receipt.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Tap items for:',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final id in _orderedParticipantIds)
              ChoiceChip(
                label: Text(_nameOf(id)),
                selected: _paintId == id,
                onSelected: (_) => setState(() => _paintId = id),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            TextButton(
              onPressed: () => setState(() {
                final participants = _orderedParticipantIds;
                _assignments = {
                  for (var i = 0; i < _items.length; i++) i: participants,
                };
                _assignmentUnits = {
                  for (var i = 0; i < _items.length; i++)
                    if (_isQuantityLine(i))
                      i: {
                        for (var p = 0; p < participants.length; p++)
                          participants[p]:
                              (_items[i].quantity! ~/ participants.length) +
                              (p < _items[i].quantity! % participants.length
                                  ? 1
                                  : 0),
                      },
                };
              }),
              child: const Text('Everything shared'),
            ),
            TextButton(
              onPressed: () => setState(() {
                _assignments = {};
                _assignmentUnits = {};
              }),
              child: const Text('Clear'),
            ),
          ],
        ),
        for (var i = 0; i < _items.length; i++) _itemRow(i, result),
      ],
    );
  }

  Widget _itemRow(int index, SplitResult result) {
    final item = _items[index];
    final assignees = _assignments[index] ?? const <String>[];
    final unassigned = assignees.isEmpty;
    final incomplete =
        unassigned ||
        (_isQuantityLine(index) && _unitsAssigned(index) != item.quantity);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppSectionCard(
        color: incomplete ? AppPalette.redContainer : null,
        onTap: () => _toggleAssignment(index, _paintId),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    [
                      if (item.quantity != null && item.quantity != 1)
                        '${_qtyLabel(item.quantity!)}×',
                      item.description,
                    ].join(' '),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(_rm(toCents(item.amount ?? 0))),
                IconButton(
                  tooltip: 'Edit item',
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  onPressed: () => _editItem(index),
                ),
              ],
            ),
            if (_isQuantityLine(index)) ...[
              Text(
                '${_qtyLabel(_unitsAssigned(index))} of '
                '${_qtyLabel(item.quantity!)} assigned — tap the item to '
                'give one to ${_nameOf(_paintId)}, or use steppers',
                style: TextStyle(
                  color: _unitsAssigned(index) == item.quantity
                      ? AppPalette.green
                      : AppPalette.orange,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final id in _orderedParticipantIds)
                    _unitStepper(index, id),
                ],
              ),
            ] else if (unassigned)
              Text(
                'Not assigned yet',
                style: TextStyle(color: AppPalette.red, fontSize: 12),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final id in assignees)
                    InputChip(
                      label: Text(_nameOf(id)),
                      onDeleted: () => _toggleAssignment(index, id),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _unitStepper(int itemIndex, String participantId) {
    final units = _assignmentUnits[itemIndex]?[participantId] ?? 0;
    return Container(
      decoration: BoxDecoration(
        color: units > 0 ? AppPalette.blueContainer : AppPalette.surfaceMuted,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Default density keeps the 48 dp touch target.
          IconButton(
            tooltip: 'One less for ${_nameOf(participantId)}',
            icon: const Icon(Icons.remove, size: 16),
            onPressed: units > 0
                ? () => _changeUnits(itemIndex, participantId, -1)
                : null,
          ),
          Text('${_nameOf(participantId)} ×${_qtyLabel(units)}'),
          IconButton(
            tooltip: 'One more for ${_nameOf(participantId)}',
            icon: const Icon(Icons.add, size: 16),
            onPressed: _unitsAssigned(itemIndex) < _items[itemIndex].quantity!
                ? () => _changeUnits(itemIndex, participantId, 1)
                : null,
          ),
        ],
      ),
    );
  }

  String _qtyLabel(double quantity) => quantity == quantity.roundToDouble()
      ? quantity.toInt().toString()
      : quantity.toString();

  Widget _equalSection(SplitResult result) {
    return AppSectionCard(
      child: Column(
        children: [
          for (final id in _orderedParticipantIds)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_nameOf(id)),
              trailing: Text(_rm(result.sharesCents[id] ?? 0)),
            ),
        ],
      ),
    );
  }

  Widget _customSection(SplitResult result) {
    for (final id in _orderedParticipantIds) {
      _customControllers.putIfAbsent(id, () {
        final saved = widget.draft.customAmountsCents[id];
        return TextEditingController(
          text: saved == null ? '' : (saved / 100).toStringAsFixed(2),
        );
      });
    }
    return AppSectionCard(
      child: Column(
        children: [
          for (final id in _orderedParticipantIds)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  Expanded(child: Text(_nameOf(id))),
                  SizedBox(
                    width: 130,
                    child: TextField(
                      controller: _customControllers[id],
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [MoneyInputFormatter()],
                      decoration: const InputDecoration(
                        labelText: 'RM',
                        isDense: true,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
            ),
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
    );
  }

  Widget _summaryBar(SplitResult result) {
    final blocker = _saveBlocker;
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        decoration: BoxDecoration(
          color: AppPalette.surface,
          border: Border(top: BorderSide(color: AppPalette.separator)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                for (final id in _orderedParticipantIds)
                  Text(
                    '${_nameOf(id)} ${_rm(result.sharesCents[id] ?? 0)}',
                    style: const TextStyle(fontSize: 13),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? 'Saving…' : blocker ?? 'Save split'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;

  const _Banner({required this.icon, required this.color, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
        ],
      ),
    );
  }
}

/// Receipt thumbnail pinned above the split form; tap for full-screen
/// pinch-zoom so extracted items can be checked against the photo.
class _ReceiptPreview extends StatelessWidget {
  final Future<File>? imageFile;
  final String? proofUrl;

  const _ReceiptPreview({this.imageFile, this.proofUrl});

  Widget _image(ImageProvider provider, {double? width, double? height}) {
    return Image(
      image: provider,
      width: width,
      height: height,
      fit: width == null ? BoxFit.contain : BoxFit.cover,
      errorBuilder: (_, _, _) => SizedBox(
        width: width,
        height: height,
        child: const Icon(Icons.receipt_outlined),
      ),
    );
  }

  Widget _card(BuildContext context, ImageProvider provider) {
    return AppSectionCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => showDialog<void>(
          context: context,
          builder: (context) => Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(title: const Text('Receipt')),
              body: InteractiveViewer(
                minScale: 0.5,
                maxScale: 5,
                child: Center(child: _image(provider)),
              ),
            ),
          ),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: const BorderRadius.horizontal(
                left: Radius.circular(16),
              ),
              child: _image(provider, width: 72, height: 96),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Receipt photo',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Tap to zoom and check items',
                    style: TextStyle(color: AppPalette.secondaryLabel),
                  ),
                ],
              ),
            ),
            const Icon(Icons.zoom_in_outlined),
            const SizedBox(width: 16),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (proofUrl != null) return _card(context, NetworkImage(proofUrl!));
    if (imageFile == null) return const SizedBox.shrink();
    return FutureBuilder<File>(
      future: imageFile,
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null) return const SizedBox.shrink();
        return _card(context, FileImage(file));
      },
    );
  }
}
