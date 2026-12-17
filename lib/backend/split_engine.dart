/// Cent-exact bill splitting for the scan-first flow.
///
/// All money is integer cents. Every split mode guarantees the shares sum
/// exactly to the receipt total (when a total is given), distributing
/// remainder cents deterministically in participant order.
library;

int toCents(double amount) => (amount * 100).round();

double fromCents(int cents) => cents / 100;

class SplitItem {
  final int amountCents;

  /// Participant ids who shared this line. Empty means unassigned.
  final List<String> assigneeIds;

  /// Optional per-assignee weights, e.g. units of a quantity line:
  /// 3 drinks where Ahmad had 2 and Me had 1 -> {ahmad: 2, me: 1}.
  /// Assignees without a weight count as 1.
  final Map<String, num> assigneeWeights;

  const SplitItem({
    required this.amountCents,
    this.assigneeIds = const [],
    this.assigneeWeights = const {},
  });
}

class SplitResult {
  /// Participant id -> share in cents, in participant order.
  final Map<String, int> sharesCents;

  /// Indexes of items with no assignees (item mode only).
  final List<int> unassignedItemIndexes;

  /// Total minus allocated shares; zero when fully allocated.
  final int remainingCents;

  const SplitResult({
    required this.sharesCents,
    this.unassignedItemIndexes = const [],
    this.remainingCents = 0,
  });

  bool get isComplete => unassignedItemIndexes.isEmpty && remainingCents == 0;

  int get allocatedCents =>
      sharesCents.values.fold(0, (sum, cents) => sum + cents);
}

abstract final class SplitEngine {
  /// Split [totalCents] equally; remainder cents go to the first
  /// participants in [participantIds] order.
  static SplitResult equal({
    required int totalCents,
    required List<String> participantIds,
  }) {
    if (participantIds.isEmpty) {
      return SplitResult(sharesCents: const {}, remainingCents: totalCents);
    }
    final shares = _allocate(totalCents, {
      for (final id in participantIds) id: 1,
    }, participantIds);
    return SplitResult(sharesCents: shares);
  }

  /// Item-level split.
  ///
  /// Each item is split equally among its assignees. [extrasCents]
  /// (tax + service - discount + rounding) is distributed proportionally
  /// to each participant's item subtotal. When [totalCents] is given and
  /// items + extras do not add up to it (misread subtotal, unlisted
  /// charges), the difference is distributed proportionally too, so the
  /// shares always sum to the receipt total.
  static SplitResult items({
    required List<SplitItem> items,
    required List<String> participantIds,
    int extrasCents = 0,
    int? totalCents,
  }) {
    final subtotals = {for (final id in participantIds) id: 0};
    final unassigned = <int>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final assignees = participantIds
          .where(item.assigneeIds.contains)
          .toList();
      if (assignees.isEmpty) {
        unassigned.add(i);
        continue;
      }
      final shares = _allocate(item.amountCents, {
        for (final id in assignees) id: item.assigneeWeights[id] ?? 1,
      }, assignees);
      shares.forEach((id, cents) => subtotals[id] = subtotals[id]! + cents);
    }

    final shares = Map<String, int>.of(subtotals);
    // Whole-bill extras (tax/service/discount) follow assigned food only:
    // before anything is assigned nobody gets a share of the discount.
    final assignedSubtotal = subtotals.values.fold(
      0,
      (sum, cents) => sum + cents,
    );
    if (extrasCents != 0 && participantIds.isNotEmpty && assignedSubtotal > 0) {
      final extras = _allocate(
        extrasCents,
        _weights(subtotals, participantIds),
        participantIds,
      );
      extras.forEach((id, cents) => shares[id] = shares[id]! + cents);
    }

    var remaining = 0;
    if (totalCents != null) {
      final allocated = shares.values.fold(0, (sum, cents) => sum + cents);
      final difference = totalCents - allocated;
      if (difference != 0 && unassigned.isEmpty && participantIds.isNotEmpty) {
        final adjustment = _allocate(
          difference,
          _weights(shares, participantIds),
          participantIds,
        );
        adjustment.forEach((id, cents) => shares[id] = shares[id]! + cents);
      } else {
        remaining = difference;
      }
    }

    return SplitResult(
      sharesCents: shares,
      unassignedItemIndexes: unassigned,
      remainingCents: remaining,
    );
  }

  /// Custom amounts per participant. [remainingCents] reports how much of
  /// the total is still unallocated (negative when over-allocated).
  static SplitResult custom({
    required int totalCents,
    required Map<String, int> amountsCents,
    required List<String> participantIds,
  }) {
    final shares = {for (final id in participantIds) id: amountsCents[id] ?? 0};
    final allocated = shares.values.fold(0, (sum, cents) => sum + cents);
    return SplitResult(
      sharesCents: shares,
      remainingCents: totalCents - allocated,
    );
  }

  /// Proportional weights from current amounts; falls back to equal
  /// weights when everyone is at zero (e.g. extras on a free meal).
  static Map<String, num> _weights(
    Map<String, int> amounts,
    List<String> participantIds,
  ) {
    final total = amounts.values.fold(0, (sum, cents) => sum + cents.abs());
    if (total == 0) return {for (final id in participantIds) id: 1};
    return {for (final id in participantIds) id: (amounts[id] ?? 0).abs()};
  }

  /// Largest-remainder allocation of [amountCents] by [weights].
  /// Handles negative amounts (discounts/rounding) symmetrically.
  static Map<String, int> _allocate(
    int amountCents,
    Map<String, num> weights,
    List<String> order,
  ) {
    final result = {for (final id in order) id: 0};
    if (order.isEmpty || amountCents == 0) return result;
    final sign = amountCents < 0 ? -1 : 1;
    final amount = amountCents.abs();
    final totalWeight = order.fold<num>(
      0,
      (sum, id) => sum + (weights[id] ?? 0),
    );
    if (totalWeight == 0) {
      // No weights at all: split equally.
      return _allocate(amountCents, {for (final id in order) id: 1}, order);
    }
    final remainders = <String, double>{};
    var allocated = 0;
    for (final id in order) {
      final exact = amount * (weights[id] ?? 0) / totalWeight;
      final base = exact.floor();
      result[id] = base;
      remainders[id] = exact - base;
      allocated += base;
    }
    var leftover = amount - allocated;
    final byRemainder = [...order]
      ..sort((a, b) {
        final byFraction = remainders[b]!.compareTo(remainders[a]!);
        return byFraction != 0
            ? byFraction
            : order.indexOf(a).compareTo(order.indexOf(b));
      });
    for (final id in byRemainder) {
      if (leftover <= 0) break;
      // Only participants with weight receive remainder cents, unless
      // every weight is zero (handled by the equal fallback above).
      if ((weights[id] ?? 0) == 0) continue;
      result[id] = result[id]! + 1;
      leftover--;
    }
    if (sign < 0) {
      for (final id in order) {
        result[id] = -result[id]!;
      }
    }
    return result;
  }
}
