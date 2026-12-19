import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'backend/backend_models.dart';
import 'backend/jpay_repository.dart';
import 'backend/split_engine.dart';
import 'network_status.dart';
import 'receipt_inbox.dart';
import 'scan_split_screen.dart';
import 'widgets/app_ui.dart';
import 'widgets/receipt_viewer.dart';

String _rm(double amount) => 'RM ${amount.toStringAsFixed(2)}';
String _date(DateTime date) => formatDate(date);

/// One expense explained: receipt, items with who shared them, shares
/// with paid status. Edit details and delete live here; re-assigning
/// items reuses the group editor until the scan screen gains edit mode.
class ExpenseDetailScreen extends StatefulWidget {
  final JpayRepository repository;
  final ExpenseRecord expense;
  final String circleName;

  const ExpenseDetailScreen({
    super.key,
    required this.repository,
    required this.expense,
    this.circleName = '',
  });

  @override
  State<ExpenseDetailScreen> createState() => _ExpenseDetailScreenState();
}

class _ExpenseDetailScreenState extends State<ExpenseDetailScreen> {
  late ExpenseRecord _expense;
  List<ExpenseShareRecord> _shares = const [];
  List<ExpenseAttachmentRecord> _attachments = const [];
  String? _proofUrl;
  bool _loading = true;
  bool _busy = false;

  /// Shares and attachments failed to load. Editing would save them as
  /// empty, so the edit actions stay off until a reload works.
  bool _loadFailed = false;

  bool get _canEdit => !_busy && !_loading && !_loadFailed;

  @override
  void initState() {
    super.initState();
    _expense = widget.expense;
    _load();
  }

  Future<void> _load() async {
    try {
      final shares = await widget.repository
          .watchExpenseShares(_expense.id)
          .first;
      final attachments = await widget.repository
          .watchExpenseAttachments(_expense.id)
          .first;
      String? proofUrl;
      if (attachments.isNotEmpty) {
        proofUrl = await widget.repository.createExpenseProofUrl(
          attachments.first.storagePath,
        );
      }
      if (!mounted) return;
      setState(() {
        _shares = shares;
        _attachments = attachments;
        _proofUrl = proofUrl;
        _loading = false;
        _loadFailed = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'load this expense'),
          ),
        ),
      );
    }
  }

  ReceiptExtraction? get _extraction =>
      _attachments.isEmpty ? null : _attachments.first.extraction;

  String _participantName(String id, Map<String, String> friendNames) {
    if (id == 'me') return 'Me';
    return friendNames[id] ?? id;
  }

  Future<void> _editDetails() async {
    final titleController = TextEditingController(text: _expense.title);
    final merchantController = TextEditingController(text: _expense.merchant);
    var date = _expense.expenseDate.toLocal();
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Edit details'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleController,
                decoration: InputDecoration(
                  labelText: 'Title',
                  errorText: titleController.text.trim().isEmpty
                      ? 'Enter a title'
                      : null,
                ),
                onChanged: (_) => setDialogState(() {}),
              ),
              TextField(
                controller: merchantController,
                decoration: const InputDecoration(labelText: 'Merchant'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: date,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now().add(const Duration(days: 1)),
                  );
                  if (picked != null) setDialogState(() => date = picked);
                },
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text(_date(date)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              // An empty title would save an expense with no name.
              onPressed: titleController.text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !mounted) return;
    if (_expense.revision == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Reload this expense from the circle to edit it.'),
        ),
      );
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.repository.updateExpense(
        _expense.id,
        ExpenseDraft(
          id: _expense.id,
          title: titleController.text.trim(),
          merchant: merchantController.text.trim(),
          notes: _expense.notes,
          categoryId: _expense.categoryId,
          receiptTotal: _expense.receiptTotal,
          location: _expense.location,
          attachments: [
            for (var i = 0; i < _attachments.length; i++)
              ExpenseAttachmentDraft(
                id: _attachments[i].id,
                storagePath: _attachments[i].storagePath,
                originalFilename: _attachments[i].originalFilename,
                mimeType: _attachments[i].mimeType,
                sizeBytes: _attachments[i].sizeBytes,
                sortOrder: i,
                extraction: _attachments[i].extraction,
              ),
          ],
          taxPercent: _expense.taxPercent,
          servicePercent: _expense.servicePercent,
          expenseDate: date,
          shares: [
            for (final share in _shares)
              ExpenseShareDraft(
                shareId: share.id,
                friendId: share.friendId,
                friendName: share.friendName,
                description: share.description,
                baseAmount: share.baseAmount,
              ),
          ],
          revision: _expense.revision,
        ),
      );
      if (!mounted) return;
      setState(() {
        _expense = ExpenseRecord(
          id: _expense.id,
          groupId: _expense.groupId,
          title: titleController.text.trim(),
          baseTotal: _expense.baseTotal,
          taxPercent: _expense.taxPercent,
          servicePercent: _expense.servicePercent,
          taxAmount: _expense.taxAmount,
          serviceAmount: _expense.serviceAmount,
          totalWithCharges: _expense.totalWithCharges,
          expenseDate: date,
          merchant: merchantController.text.trim(),
          notes: _expense.notes,
          categoryId: _expense.categoryId,
          categoryName: _expense.categoryName,
          receiptTotal: _expense.receiptTotal,
          location: _expense.location,
          attachmentCount: _expense.attachmentCount,
          revision: (_expense.revision ?? 0) + 1,
          createdAt: _expense.createdAt,
        );
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Details updated')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'edit this expense'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete expense?'),
        content: Text(
          'Delete "${_expense.title}" and its shares? Balances update '
          'immediately. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: AppPalette.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.repository.deleteExpense(_expense.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Expense deleted')));
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'delete this expense'),
          ),
        ),
      );
    }
  }

  Future<void> _editSplit() async {
    final scanned = _extraction;
    if (scanned == null) return;
    // Start from the expense as saved, not as first scanned, so edits made
    // with Edit details are not put back to the scanned values.
    final extraction = scanned.copyWith(
      merchant: _expense.merchant,
      date: _expense.expenseDate.toLocal(),
      total: _expense.receiptTotal ?? scanned.total,
    );
    // Item splits reopen from their saved assignments. Equal and Custom
    // splits keep none, so rebuild them from the saved shares.
    final reopen = extraction.itemAssignments.isEmpty
        ? reopenSavedSplit(
            totalCents: toCents(extraction.total ?? 0),
            friendCents: {
              for (final share in _shares)
                if (share.friendId != null)
                  share.friendId!: toCents(share.amount),
            },
          )
        : null;
    final saved = await Navigator.push<ExpenseDraft>(
      context,
      MaterialPageRoute(
        builder: (_) => ScanSplitScreen(
          repository: widget.repository,
          inbox: ReceiptInbox.shared,
          draft: ReceiptDraft(
            id: 'edit-${_expense.id}',
            createdAt: DateTime.now(),
            imageFileName: '',
            mimeType: 'image/jpeg',
            extraction: extraction,
            groupId: _expense.groupId,
            mode: reopen?.mode ?? SplitMode.items,
            participantIds: reopen?.participantIds ?? const ['me'],
            customAmountsCents: reopen?.amountsCents ?? const {},
          ),
          editingExpense: _expense,
          existingShares: _shares,
          existingAttachments: _attachments,
          proofUrl: _proofUrl,
        ),
      ),
    );
    if (saved != null && mounted) {
      // Show what was saved, bump the revision, then reload the shares.
      setState(() {
        _expense = ExpenseRecord(
          id: _expense.id,
          groupId: _expense.groupId,
          title: saved.title,
          baseTotal: _expense.baseTotal,
          taxPercent: _expense.taxPercent,
          servicePercent: _expense.servicePercent,
          taxAmount: _expense.taxAmount,
          serviceAmount: _expense.serviceAmount,
          totalWithCharges: _expense.totalWithCharges,
          expenseDate: saved.expenseDate ?? _expense.expenseDate,
          merchant: saved.merchant,
          notes: _expense.notes,
          categoryId: _expense.categoryId,
          categoryName: _expense.categoryName,
          receiptTotal: saved.receiptTotal,
          location: _expense.location,
          attachmentCount: _expense.attachmentCount,
          revision: (_expense.revision ?? 0) + 1,
          createdAt: _expense.createdAt,
        );
        _loading = true;
      });
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final extraction = _extraction;
    final friendNames = {
      for (final share in _shares)
        if (share.friendId != null) share.friendId!: share.friendName,
    };
    final sharesTotal = _shares.fold(0.0, (sum, s) => sum + s.amount);
    final total = _expense.receiptTotal ?? _expense.totalWithCharges;
    final myShare = total - sharesTotal;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Expense'),
        actions: [
          if (extraction != null && extraction.items.isNotEmpty)
            IconButton(
              tooltip: 'Edit split',
              icon: const Icon(Icons.call_split_outlined),
              onPressed: _canEdit ? _editSplit : null,
            ),
          IconButton(
            tooltip: 'Edit details',
            icon: const Icon(Icons.edit_outlined),
            onPressed: _canEdit ? _editDetails : null,
          ),
          IconButton(
            tooltip: 'Delete expense',
            icon: const Icon(Icons.delete_outline),
            onPressed: _busy ? null : _delete,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                AppSectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _expense.title,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        [
                          _date(_expense.expenseDate),
                          if (widget.circleName.isNotEmpty) widget.circleName,
                          if (_expense.categoryName.isNotEmpty)
                            _expense.categoryName,
                          if (_expense.merchant.isNotEmpty &&
                              _expense.merchant != _expense.title)
                            _expense.merchant,
                        ].join(' · '),
                        style: TextStyle(color: AppPalette.secondaryLabel),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _rm(total),
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (_expense.notes.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(_expense.notes),
                      ],
                    ],
                  ),
                ),
                if (_proofUrl != null) ...[
                  const SizedBox(height: 16),
                  _ReceiptPhoto(url: _proofUrl!),
                ],
                if (extraction != null && extraction.items.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  const Text(
                    'Items',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  for (var i = 0; i < extraction.items.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: AppSectionCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    [
                                      if (extraction.items[i].quantity !=
                                              null &&
                                          extraction.items[i].quantity != 1)
                                        '${extraction.items[i].quantity!.toInt()}×',
                                      extraction.items[i].description,
                                    ].join(' '),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(_rm(extraction.items[i].amount ?? 0)),
                              ],
                            ),
                            if ((extraction.itemAssignments[i] ?? const [])
                                .isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                children: [
                                  for (final id
                                      in extraction.itemAssignments[i]!)
                                    Chip(
                                      label: Text(
                                        _participantName(id, friendNames) +
                                            ((extraction.itemAssignmentUnits[i]?[id] ??
                                                        1) >
                                                    1
                                                ? ' ×${extraction.itemAssignmentUnits[i]![id]!.toInt()}'
                                                : ''),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                ],
                const SizedBox(height: 20),
                const Text(
                  'Shares',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                for (final share in _shares)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: AppSectionCard(
                      padding: EdgeInsets.zero,
                      child: ListTile(
                        leading: Icon(
                          share.paid
                              ? Icons.check_circle
                              : Icons.schedule_rounded,
                          color: share.paid
                              ? AppPalette.green
                              : AppPalette.orange,
                        ),
                        title: Text(share.friendName),
                        subtitle: Text(
                          [
                            share.paid ? 'Paid' : 'Unpaid',
                            if (share.description.isNotEmpty) share.description,
                          ].join(' · '),
                        ),
                        trailing: Text(
                          _rm(share.amount),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                if (myShare > 0.004)
                  AppSectionCard(
                    padding: EdgeInsets.zero,
                    child: ListTile(
                      leading: const Icon(Icons.person_outline),
                      title: const Text('Me'),
                      subtitle: const Text('Your share'),
                      trailing: Text(
                        _rm(myShare),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// The receipt photo on the detail page: tap to view it full screen and
/// zoom in. A tall receipt is shown from the top, cropped to a preview.
class _ReceiptPhoto extends StatelessWidget {
  final String url;

  const _ReceiptPhoto({required this.url});

  @override
  Widget build(BuildContext context) {
    final image = NetworkImage(url);
    return Semantics(
      button: true,
      label: 'Receipt photo. Open full screen to zoom',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Material(
          color: AppPalette.surfaceElevated,
          child: InkWell(
            onTap: () => showReceiptViewer(context, image),
            child: Stack(
              children: [
                SizedBox(
                  height: 280,
                  width: double.infinity,
                  child: Image(
                    image: image,
                    fit: BoxFit.cover,
                    alignment: Alignment.topCenter,
                    errorBuilder: (_, _, _) => Center(
                      child: Text(
                        "Couldn't load the receipt photo.",
                        style: TextStyle(color: AppPalette.secondaryLabel),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.zoom_in, size: 18, color: Colors.white),
                          SizedBox(width: 6),
                          Text(
                            'Tap to view',
                            style: TextStyle(color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
