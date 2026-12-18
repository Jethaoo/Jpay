import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app_theme.dart';
import 'backend/backend_config.dart';
import 'backend/backend_models.dart';
import 'backend/d1_jpay_repository.dart';
import 'backend/jpay_repository.dart';
import 'circle_detail_screen.dart';
import 'expense_detail_screen.dart';
import 'manual_entry_screen.dart';
import 'network_status.dart';
import 'people.dart';
import 'person_detail_screen.dart';
import 'receipt_inbox.dart';
import 'scan_split_screen.dart';
import 'services/jpay_auth_service.dart';
import 'supabase_profile_screen.dart';
import 'widgets/app_ui.dart';
import 'widgets/group_name_dialog.dart';

class SupabaseHomeScreen extends StatefulWidget {
  final JpayRepository? repository;
  final JpayAuthService? authService;
  final String? userEmail;

  const SupabaseHomeScreen({
    super.key,
    this.repository,
    this.authService,
    this.userEmail,
  });

  @override
  State<SupabaseHomeScreen> createState() => _SupabaseHomeScreenState();
}

class _SupabaseHomeScreenState extends State<SupabaseHomeScreen> {
  late final JpayRepository _repository;
  final _searchController = TextEditingController();
  final Set<String> _hiddenGroupIds = {};
  String _query = '';
  String? _profilePhotoUrl;
  int _inboxCount = 0;
  PeopleSnapshot? _peopleSnapshot;

  /// Set when people/expenses fail to load and nothing is shown yet, so the
  /// tab shows an error with Try again instead of "nobody owes you".
  Object? _peopleError;
  int _tab = 0;
  bool _circlesShowExpenses = false;

  @override
  void initState() {
    super.initState();
    _repository = widget.repository ?? _createRepository();
    _loadProfilePicture();
    _loadInboxCount();
    _loadPeople();
  }

  JpayRepository _createRepository() {
    final authService = widget.authService;
    if (authService == null) {
      throw StateError('Jpay requires an auth service.');
    }
    return D1JpayRepository(authService, Uri.parse(BackendConfig.d1ApiUrl));
  }

  @override
  void dispose() {
    final repository = _repository;
    if (widget.repository == null && repository is D1JpayRepository) {
      repository.dispose();
    }
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadInboxCount() async {
    try {
      final drafts = await ReceiptInbox.shared.list();
      if (mounted) setState(() => _inboxCount = drafts.length);
    } catch (_) {
      // Inbox is best-effort on home; the inbox screen surfaces errors.
    }
  }

  Future<void> _loadPeople() async {
    try {
      final snapshot = await loadPeopleSnapshot(_repository);
      if (mounted) {
        setState(() {
          _peopleSnapshot = snapshot;
          _peopleError = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _peopleError = error);
    }
  }

  /// Pull-to-refresh: drop cached lists, then reload everything shown.
  Future<void> _refresh() async {
    _repository.refreshCache();
    await Future.wait([_loadPeople(), _loadInboxCount()]);
  }

  /// Shown in place of people/expenses when they failed to load.
  List<Widget> _peopleErrorState() => [
    AppErrorState(
      message: networkAwareErrorMessage(
        _peopleError!,
        action: 'load your people and expenses',
      ),
      onRetry: () {
        setState(() => _peopleError = null);
        _loadPeople();
      },
    ),
  ];

  Future<void> _openPerson(PersonSummary person) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            PersonDetailScreen(repository: _repository, person: person),
      ),
    );
    await _loadPeople();
  }

  Future<void> _scanReceipt({bool forLater = false}) async {
    await startScanSplit(
      context,
      repository: _repository,
      inbox: ReceiptInbox.shared,
      forLater: forLater,
    );
    await _loadInboxCount();
    await _loadPeople();
  }

  Future<void> _openInbox() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReceiptInboxScreen(
          repository: _repository,
          inbox: ReceiptInbox.shared,
        ),
      ),
    );
    await _loadInboxCount();
    await _loadPeople();
  }

  Future<void> _createGroup() async {
    final name = await _showNameDialog(title: 'New circle');
    if (name == null) return;
    try {
      await _repository.createGroup(name);
    } catch (error) {
      _showError(error, 'create this circle');
    }
  }

  Future<void> _loadProfilePicture() async {
    try {
      final profile = await _repository.getProfile();
      final photoUrl = await _repository.createProfilePictureUrl(
        profile.photoPath,
      );
      if (!mounted) return;
      setState(() => _profilePhotoUrl = photoUrl);
    } catch (_) {
      // Keep the initial fallback when the profile or image is unavailable.
    }
  }

  Future<void> _openProfile() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SupabaseProfileScreen(
          repository: _repository,
          authService: widget.authService,
        ),
      ),
    );
    if (!mounted) return;
    await _loadProfilePicture();
  }

  Future<void> _renameGroup(GroupRecord group) async {
    final name = await _showNameDialog(
      title: 'Rename circle',
      initialValue: group.name,
    );
    if (name == null || name == group.name) return;
    try {
      await _repository.renameGroup(group.id, name);
    } catch (error) {
      _showError(error, 'rename this circle');
    }
  }

  Future<void> _deleteGroup(GroupRecord group) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete circle?'),
        content: Text(
          'Delete “${group.name}” and all of its expense history? '
          'This cannot be undone.',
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
    if (confirmed != true) return;
    setState(() => _hiddenGroupIds.add(group.id));
    try {
      await _repository.deleteGroup(group.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${group.name} deleted')));
    } catch (error) {
      if (mounted) setState(() => _hiddenGroupIds.remove(group.id));
      _showError(error, 'delete this circle');
    }
  }

  Future<String?> _showNameDialog({
    required String title,
    String initialValue = '',
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => GroupNameDialog(
        title: title,
        initialValue: initialValue,
        actionLabel: initialValue.isEmpty ? 'Create' : 'Save',
      ),
    );
  }

  Future<void> _openGroup(GroupRecord group) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            CircleDetailScreen(repository: _repository, circle: group),
      ),
    );
    await _loadPeople();
  }

  void _showError(Object error, String action) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(networkAwareErrorMessage(error, action: action))),
    );
  }

  Future<void> _openScanSheet() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.document_scanner_outlined),
              title: const Text('Scan receipt'),
              onTap: () => Navigator.pop(context, 'scan'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Snap for later'),
              onTap: () => Navigator.pop(context, 'later'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_note_outlined),
              title: const Text('Manual expense (no receipt)'),
              onTap: () => Navigator.pop(context, 'manual'),
            ),
            if (_inboxCount > 0)
              ListTile(
                leading: const Icon(Icons.receipt_long_outlined),
                title: Text('Receipt inbox ($_inboxCount waiting)'),
                onTap: () => Navigator.pop(context, 'inbox'),
              ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'scan':
        await _scanReceipt();
      case 'later':
        await _scanReceipt(forLater: true);
      case 'inbox':
        await _openInbox();
      case 'manual':
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ManualEntryScreen(repository: _repository),
          ),
        );
        await _loadPeople();
    }
  }

  @override
  Widget build(BuildContext context) {
    final email = widget.userEmail ?? widget.authService?.currentEmail ?? '';
    final now = DateTime.now();
    final monthYear = '${_monthName(now.month)} ${now.year}';
    final profilePhotoUrl = _profilePhotoUrl;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: AppSpacing.md,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Jpay',
              style: GoogleFonts.inter(
                fontWeight: FontWeight.w800,
                fontSize: 22,
                letterSpacing: -0.5,
              ),
            ),
            Text(
              monthYear,
              style: TextStyle(
                color: AppPalette.secondaryLabel,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.7,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Profile',
            onPressed: _openProfile,
            icon: Semantics(
              label: 'Open profile',
              child: CircleAvatar(
                radius: 18,
                backgroundColor: AppPalette.surfaceElevated,
                foregroundImage: profilePhotoUrl == null
                    ? null
                    : NetworkImage(profilePhotoUrl),
                onForegroundImageError: profilePhotoUrl == null
                    ? null
                    : (_, _) {
                        if (mounted && _profilePhotoUrl == profilePhotoUrl) {
                          setState(() => _profilePhotoUrl = null);
                        }
                      },
                child: Text(
                  email.isEmpty ? 'J' : email[0].toUpperCase(),
                  style: const TextStyle(
                    color: AppPalette.blue,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _openScanSheet,
        tooltip: 'Scan',
        child: const Icon(Icons.document_scanner_outlined),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      bottomNavigationBar: BottomAppBar(
        height: 76,
        padding: EdgeInsets.zero,
        shape: const CircularNotchedRectangle(),
        notchMargin: 8,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _navItem(0, Icons.home_outlined, 'Home'),
            _navItem(1, Icons.group_outlined, 'Circles'),
            const SizedBox(width: 56),
            _navItem(2, Icons.people_outline, 'People'),
            _navItem(3, Icons.settings_outlined, 'Settings'),
          ],
        ),
      ),
      body: _tab == 3
          ? SupabaseProfileScreen(
              repository: _repository,
              authService: widget.authService,
              embedded: true,
            )
          : RefreshIndicator(
              onRefresh: _refresh,
              child: StreamBuilder<List<GroupRecord>>(
                stream: _repository.watchGroups(),
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return AppErrorState(
                      message: networkAwareErrorMessage(
                        snapshot.error!,
                        action: 'load your circles',
                      ),
                    );
                  }
                  if (!snapshot.hasData) {
                    return const AppLoadingList(itemCount: 4);
                  }

                  final serverGroups = snapshot.data!;
                  _hiddenGroupIds.removeWhere(
                    (id) => !serverGroups.any((group) => group.id == id),
                  );
                  final groups = serverGroups
                      .where((group) => !_hiddenGroupIds.contains(group.id))
                      .toList();
                  final query = _query.toLowerCase();
                  final visible = groups
                      .where(
                        (group) => group.name.toLowerCase().contains(query),
                      )
                      .toList();
                  final totalOwed = groups.fold<double>(
                    0,
                    (total, group) => total + group.totalOwed,
                  );

                  if (_tab == 1) return _circlesTab(groups, visible, query);
                  if (_tab == 2) {
                    return ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 104),
                      children: [
                        _SearchField(
                          controller: _searchController,
                          query: _query,
                          onChanged: (value) =>
                              setState(() => _query = value.trim()),
                          onClear: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                        const SizedBox(height: 20),
                        ..._peopleSection(query),
                      ],
                    );
                  }
                  return ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 104),
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () => _scanReceipt(),
                              icon: const Icon(Icons.document_scanner_outlined),
                              label: const Text('Scan receipt'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _scanReceipt(forLater: true),
                              icon: const Icon(Icons.photo_camera_outlined),
                              label: const Text('Snap for later'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: TextButton.icon(
                          onPressed: () async {
                            await Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) =>
                                    ManualEntryScreen(repository: _repository),
                              ),
                            );
                            await _loadPeople();
                          },
                          icon: const Icon(Icons.edit_note_outlined),
                          label: const Text('Manual expense (no receipt)'),
                        ),
                      ),
                      if (_inboxCount > 0) ...[
                        const SizedBox(height: 12),
                        AppSectionCard(
                          onTap: _openInbox,
                          child: Row(
                            children: [
                              Icon(
                                Icons.receipt_long_outlined,
                                color: AppPalette.orange,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  '$_inboxCount receipt${_inboxCount == 1 ? '' : 's'} waiting to split',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const Icon(Icons.chevron_right_rounded),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: _SummaryCard(
                              title: 'Outstanding to you',
                              value: 'RM ${totalOwed.toStringAsFixed(2)}',
                              icon: Icons.account_balance_wallet_outlined,
                              color: AppPalette.orange,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _SummaryCard(
                              title: 'People owing you',
                              value:
                                  (_peopleSnapshot?.people
                                              .where((p) => p.totalOwed > 0)
                                              .length ??
                                          0)
                                      .toString(),
                              icon: Icons.people_outline,
                              color: AppPalette.green,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      ..._peopleSection('', limit: 3),
                      ..._recentExpensesSection(),
                    ],
                  );
                },
              ),
            ),
    );
  }

  Widget _navItem(int index, IconData icon, String label) {
    final selected = _tab == index;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: '$label tab',
        excludeSemantics: true,
        onTap: () => setState(() => _tab = index),
        child: InkWell(
          onTap: () => setState(() => _tab = index),
          child: ConstrainedBox(
            // 48 dp is the smallest comfortable touch target.
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    color: selected
                        ? AppPalette.blue
                        : AppPalette.secondaryLabel,
                  ),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: selected
                          ? AppPalette.blue
                          : AppPalette.secondaryLabel,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _circlesTab(
    List<GroupRecord> groups,
    List<GroupRecord> visible,
    String query,
  ) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 104),
      children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Circles')),
            ButtonSegment(value: true, label: Text('All expenses')),
          ],
          selected: {_circlesShowExpenses},
          onSelectionChanged: (value) =>
              setState(() => _circlesShowExpenses = value.first),
        ),
        const SizedBox(height: 16),
        _SearchField(
          controller: _searchController,
          query: _query,
          onChanged: (value) => setState(() => _query = value.trim()),
          onClear: () {
            _searchController.clear();
            setState(() => _query = '');
          },
        ),
        const SizedBox(height: 20),
        if (!_circlesShowExpenses) ...[
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Your circles',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
              TextButton.icon(
                onPressed: _createGroup,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('New circle'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (groups.isEmpty)
            _EmptyGroupsState(searching: false, onCreate: _createGroup)
          else if (visible.isEmpty)
            const _EmptyGroupsState(searching: true)
          else
            ...visible.map(
              (group) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _GroupCard(
                  group: group,
                  repository: _repository,
                  onTap: () => _openGroup(group),
                  onRename: () => _renameGroup(group),
                  onDelete: () => _deleteGroup(group),
                ),
              ),
            ),
        ] else
          ..._allExpensesSection(query),
      ],
    );
  }

  List<Widget> _allExpensesSection(String query) {
    final snapshot = _peopleSnapshot;
    if (snapshot == null) {
      return _peopleError != null
          ? _peopleErrorState()
          : const [AppLoadingList(itemCount: 4)];
    }
    final expenses = snapshot.recentExpenses
        .where(
          (e) =>
              e.title.toLowerCase().contains(query) ||
              e.merchant.toLowerCase().contains(query),
        )
        .toList();
    if (expenses.isEmpty) {
      return const [AppSectionCard(child: Text('No expenses match.'))];
    }
    return [
      for (final expense in expenses)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: AppSectionCard(
            padding: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: Text(expense.title),
              subtitle: Text(
                [
                  formatDate(expense.expenseDate),
                  if ((snapshot.circleNameByGroupId[expense.groupId] ?? '')
                      .isNotEmpty)
                    snapshot.circleNameByGroupId[expense.groupId]!,
                ].join(' · '),
              ),
              trailing: Text(
                'RM ${(expense.receiptTotal ?? expense.totalWithCharges).toStringAsFixed(2)}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ExpenseDetailScreen(
                      repository: _repository,
                      expense: expense,
                      circleName:
                          snapshot.circleNameByGroupId[expense.groupId] ?? '',
                    ),
                  ),
                );
                await _loadPeople();
              },
            ),
          ),
        ),
    ];
  }

  List<Widget> _peopleSection(String query, {int? limit}) {
    final snapshot = _peopleSnapshot;
    if (snapshot == null) {
      return _peopleError != null ? _peopleErrorState() : const [];
    }
    final people = snapshot.people
        .where((person) => person.name.toLowerCase().contains(query))
        .toList();
    final allOwing = people.where((person) => person.totalOwed > 0).toList();
    final owing = limit == null ? allOwing : allOwing.take(limit).toList();
    final settledCount = people.length - allOwing.length;
    return [
      Row(
        children: [
          Expanded(
            child: Text(
              'People who owe you',
              style: GoogleFonts.inter(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (settledCount > 0)
            Text(
              '$settledCount settled',
              style: TextStyle(color: AppPalette.secondaryLabel, fontSize: 12),
            ),
        ],
      ),
      const SizedBox(height: 12),
      if (owing.isEmpty)
        AppSectionCard(
          child: Row(
            children: [
              Icon(Icons.check_circle, color: AppPalette.green),
              SizedBox(width: 12),
              Text('Everyone is settled 🎉'),
            ],
          ),
        )
      else
        for (final person in owing)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: AppSectionCard(
              padding: EdgeInsets.zero,
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppPalette.blueContainer,
                  child: Text(
                    person.name.isEmpty ? '?' : person.name[0].toUpperCase(),
                    style: const TextStyle(
                      color: AppPalette.blue,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                title: Text(
                  person.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  [
                    if (person.oldestUnpaidDate != null)
                      'since ${formatDayMonth(person.oldestUnpaidDate!)}',
                    ...person.circleNames,
                  ].join(' · '),
                ),
                trailing: Text(
                  'RM ${person.totalOwed.toStringAsFixed(2)}',
                  style: TextStyle(
                    color: AppPalette.orange,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                onTap: () => _openPerson(person),
              ),
            ),
          ),
      if (settledCount > 0 && limit == null)
        ExpansionTile(
          title: Text('Settled ($settledCount)'),
          children: [
            for (final person in people.where((p) => p.totalOwed <= 0))
              ListTile(
                leading: Icon(Icons.check_circle, color: AppPalette.green),
                title: Text(person.name),
                subtitle: Text(person.circleNames.join(' · ')),
                onTap: () => _openPerson(person),
              ),
          ],
        ),
    ];
  }

  List<Widget> _recentExpensesSection({
    int limit = 5,
    String title = 'Recent expenses',
  }) {
    final snapshot = _peopleSnapshot;
    if (snapshot == null || snapshot.recentExpenses.isEmpty) return const [];
    final recent = snapshot.recentExpenses.take(limit).toList();
    return [
      const SizedBox(height: 24),
      Text(
        title,
        style: GoogleFonts.inter(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.3,
        ),
      ),
      const SizedBox(height: 12),
      for (final expense in recent)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: AppSectionCard(
            padding: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: Text(expense.title),
              subtitle: Text(
                [
                  formatDate(expense.expenseDate),
                  if ((snapshot.circleNameByGroupId[expense.groupId] ?? '')
                      .isNotEmpty)
                    snapshot.circleNameByGroupId[expense.groupId]!,
                ].join(' · '),
              ),
              trailing: Text(
                'RM ${(expense.receiptTotal ?? expense.totalWithCharges).toStringAsFixed(2)}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ExpenseDetailScreen(
                      repository: _repository,
                      expense: expense,
                      circleName:
                          snapshot.circleNameByGroupId[expense.groupId] ?? '',
                    ),
                  ),
                );
                await _loadPeople();
              },
            ),
          ),
        ),
    ];
  }

  String _monthName(int month) {
    const months = [
      'JANUARY',
      'FEBRUARY',
      'MARCH',
      'APRIL',
      'MAY',
      'JUNE',
      'JULY',
      'AUGUST',
      'SEPTEMBER',
      'OCTOBER',
      'NOVEMBER',
      'DECEMBER',
    ];
    return months[month - 1];
  }
}

class _SearchField extends StatelessWidget {
  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  const _SearchField({
    required this.controller,
    required this.query,
    required this.onChanged,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return AppSectionCard(
      padding: EdgeInsets.zero,
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Search people or circles',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  onPressed: onClear,
                  icon: const Icon(Icons.close_rounded),
                  tooltip: 'Clear search',
                ),
          fillColor: Colors.transparent,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color color;

  const _SummaryCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return AppSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppPalette.secondaryLabel,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                color: color,
                fontSize: 20,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupCard extends StatelessWidget {
  final GroupRecord group;
  final JpayRepository repository;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  const _GroupCard({
    required this.group,
    required this.repository,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return AppSectionCard(
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
            child: Row(
              children: [
                CirclePhotoAvatar(
                  repository: repository,
                  group: group,
                  size: 56,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        group.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 6),
                      StreamBuilder<List<GroupFriendRecord>>(
                        stream: repository.watchFriends(group.id),
                        builder: (context, snapshot) {
                          final count = snapshot.data?.length;
                          return Row(
                            children: [
                              Icon(
                                Icons.people_outline,
                                size: 14,
                                color: AppPalette.secondaryLabel,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  count == null
                                      ? 'Loading friends…'
                                      : '$count ${count == 1 ? 'friend' : 'friends'}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AppPalette.secondaryLabel,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: group.totalOwed > 0
                            ? AppStatusPill(
                                label:
                                    'RM ${group.totalOwed.toStringAsFixed(2)}',
                                foreground: AppPalette.orange,
                                background: AppPalette.orange.withValues(
                                  alpha: 0.13,
                                ),
                                icon: Icons.schedule_rounded,
                              )
                            : AppStatusPill(
                                label: 'Settled',
                                foreground: AppPalette.green,
                                background: AppPalette.greenContainer,
                                icon: Icons.check_rounded,
                              ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Circle actions',
                  onSelected: (value) {
                    if (value == 'rename') onRename();
                    if (value == 'delete') onDelete();
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'rename',
                      child: Text('Rename circle'),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(
                        'Delete circle',
                        style: TextStyle(color: AppPalette.red),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyGroupsState extends StatelessWidget {
  final bool searching;
  final VoidCallback? onCreate;

  const _EmptyGroupsState({required this.searching, this.onCreate});

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: searching
          ? Icons.search_off_outlined
          : Icons.account_balance_wallet_outlined,
      title: searching ? 'No matching circles' : 'No circles yet',
      message: searching
          ? 'Try a different name or clear your search.'
          : 'Create your first circle to start tracking expenses.',
      actionLabel: searching ? null : 'Create first circle',
      onAction: searching ? null : onCreate,
    );
  }
}
