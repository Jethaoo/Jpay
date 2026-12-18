import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'expense_detail_screen.dart';
import 'backend/jpay_repository.dart';
import 'network_status.dart';
import 'people.dart';
import 'widgets/app_ui.dart';

String _rm(double amount) => 'RM ${amount.toStringAsFixed(2)}';
String _date(DateTime date) => formatDate(date);

/// One person, one balance across all circles. Friends pay in full:
/// settle per expense or settle all, no partial payments.
class PersonDetailScreen extends StatefulWidget {
  final JpayRepository repository;
  final PersonSummary person;

  const PersonDetailScreen({
    super.key,
    required this.repository,
    required this.person,
  });

  @override
  State<PersonDetailScreen> createState() => _PersonDetailScreenState();
}

class _PersonDetailScreenState extends State<PersonDetailScreen> {
  late PersonSummary _person;
  final Set<String> _selectedShareIds = {};
  bool _settling = false;

  @override
  void initState() {
    super.initState();
    _person = widget.person;
  }

  Future<void> _reload() async {
    final snapshot = await loadPeopleSnapshot(widget.repository);
    if (!mounted) return;
    for (final person in snapshot.people) {
      if (person.key == _person.key) {
        setState(() {
          _person = person;
          _selectedShareIds.removeWhere(
            (id) => !person.unpaidShares.any((s) => s.share.id == id),
          );
        });
        return;
      }
    }
  }

  Future<void> _settle(List<PersonShare> shares) async {
    if (shares.isEmpty || _settling) return;
    final total = shares.fold(0.0, (sum, s) => sum + s.share.amount);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Mark as paid?'),
        content: Text(
          '${_person.name} paid ${_rm(total)} for '
          '${shares.length} expense${shares.length == 1 ? '' : 's'}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Paid'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _settling = true);
    try {
      for (final share in shares) {
        await widget.repository.markExpenseSharePaid(share.share.id);
      }
      await _reload();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${_rm(total)} settled 🎉')));
    } catch (error) {
      // Shares before the failure are paid; show what actually saved.
      try {
        await _reload();
      } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            networkAwareErrorMessage(error, action: 'settle this payment'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _settling = false);
    }
  }

  Future<void> _openExpense(PersonShare share) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseDetailScreen(
          repository: widget.repository,
          expense: share.expense!,
          circleName: share.circleName,
        ),
      ),
    );
    await _reload();
  }

  Future<void> _showReminder() async {
    final text = buildReminderText(_person);
    if (text.isEmpty) return;
    final copied = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reminder message'),
        content: SelectableText(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Close'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) Navigator.pop(context, true);
            },
            icon: const Icon(Icons.copy_outlined),
            label: const Text('Copy'),
          ),
        ],
      ),
    );
    // Only after Copy; Close or tapping outside copies nothing.
    if (copied != true || !mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Copied — paste it anywhere')));
  }

  @override
  Widget build(BuildContext context) {
    final unpaid = _person.unpaidShares;
    final paid = _person.paidShares;
    final selected = unpaid
        .where((s) => _selectedShareIds.contains(s.share.id))
        .toList();

    return Scaffold(
      appBar: AppBar(title: Text(_person.name)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          AppSectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Owes you',
                  style: TextStyle(color: AppPalette.secondaryLabel),
                ),
                const SizedBox(height: 4),
                Text(
                  _rm(_person.totalOwed),
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                    color: _person.totalOwed > 0
                        ? AppPalette.orange
                        : AppPalette.green,
                  ),
                ),
                if (_person.circleNames.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final circle in _person.circleNames)
                        Chip(
                          label: Text(circle),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                ],
                if (unpaid.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _settling ? null : () => _settle(unpaid),
                          icon: const Icon(Icons.check_circle_outline),
                          label: const Text('Settle all'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _showReminder,
                          icon: const Icon(Icons.chat_bubble_outline),
                          label: const Text('Remind'),
                        ),
                      ),
                    ],
                  ),
                  if (selected.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: _settling ? null : () => _settle(selected),
                        child: Text(
                          'Settle selected (${_rm(selected.fold(0.0, (sum, s) => sum + s.share.amount))})',
                        ),
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text(
            unpaid.isEmpty ? 'All settled 🎉' : 'Unpaid',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          for (final share in unpaid)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppSectionCard(
                padding: EdgeInsets.zero,
                child: ListTile(
                  onTap: share.expense == null
                      ? null
                      : () => _openExpense(share),
                  leading: Checkbox(
                    value: _selectedShareIds.contains(share.share.id),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        _selectedShareIds.add(share.share.id);
                      } else {
                        _selectedShareIds.remove(share.share.id);
                      }
                    }),
                  ),
                  title: Text(share.expense?.title ?? 'Expense'),
                  subtitle: Text(
                    [
                      if (share.expense != null)
                        _date(share.expense!.expenseDate),
                      if (share.circleName.isNotEmpty) share.circleName,
                      if (share.share.description.isNotEmpty)
                        share.share.description,
                    ].join(' · '),
                  ),
                  trailing: Text(
                    _rm(share.share.amount),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          if (paid.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text(
              'Paid history',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            for (final share in paid)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: AppSectionCard(
                  padding: EdgeInsets.zero,
                  child: ListTile(
                    onTap: share.expense == null
                        ? null
                        : () => _openExpense(share),
                    leading: Icon(Icons.check_circle, color: AppPalette.green),
                    title: Text(share.expense?.title ?? 'Expense'),
                    subtitle: Text(
                      [
                        if (share.expense != null)
                          _date(share.expense!.expenseDate),
                        if (share.circleName.isNotEmpty) share.circleName,
                        if (share.share.paidAt != null)
                          'paid ${_date(share.share.paidAt!)}',
                      ].join(' · '),
                    ),
                    trailing: Text(_rm(share.share.amount)),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
