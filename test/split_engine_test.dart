import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/split_engine.dart';

void main() {
  group('SplitEngine.equal', () {
    test('splits evenly with remainder cents to first participants', () {
      final result = SplitEngine.equal(
        totalCents: 1000,
        participantIds: ['me', 'ahmad', 'bala'],
      );
      expect(result.sharesCents, {'me': 334, 'ahmad': 333, 'bala': 333});
      expect(result.isComplete, isTrue);
    });

    test('no participants leaves everything remaining', () {
      final result = SplitEngine.equal(totalCents: 500, participantIds: []);
      expect(result.remainingCents, 500);
      expect(result.isComplete, isFalse);
    });
  });

  group('SplitEngine.items', () {
    test('assigns lines and splits shared lines', () {
      final result = SplitEngine.items(
        participantIds: ['me', 'ahmad', 'bala'],
        items: const [
          SplitItem(amountCents: 1200, assigneeIds: ['me']),
          SplitItem(amountCents: 1000, assigneeIds: ['ahmad']),
          SplitItem(amountCents: 900, assigneeIds: ['me', 'ahmad', 'bala']),
        ],
        totalCents: 3100,
      );
      expect(result.sharesCents, {'me': 1500, 'ahmad': 1300, 'bala': 300});
      expect(result.isComplete, isTrue);
    });

    test('distributes tax proportionally to item subtotals', () {
      // Subtotals 6000/3000/1000, 6% tax = 600 -> 360/180/60.
      final result = SplitEngine.items(
        participantIds: ['me', 'ahmad', 'bala'],
        items: const [
          SplitItem(amountCents: 6000, assigneeIds: ['me']),
          SplitItem(amountCents: 3000, assigneeIds: ['ahmad']),
          SplitItem(amountCents: 1000, assigneeIds: ['bala']),
        ],
        extrasCents: 600,
        totalCents: 10600,
      );
      expect(result.sharesCents, {'me': 6360, 'ahmad': 3180, 'bala': 1060});
      expect(result.allocatedCents, 10600);
    });

    test('discount and rounding reduce shares proportionally', () {
      final result = SplitEngine.items(
        participantIds: ['me', 'ahmad'],
        items: const [
          SplitItem(amountCents: 5000, assigneeIds: ['me']),
          SplitItem(amountCents: 5000, assigneeIds: ['ahmad']),
        ],
        extrasCents: -1002, // RM10 discount + 2 sen rounding down
        totalCents: 8998,
      );
      expect(result.sharesCents, {'me': 4499, 'ahmad': 4499});
      expect(result.allocatedCents, 8998);
    });

    test('reconciles to receipt total when items do not add up', () {
      // Items sum to 9900 but receipt total is 10000 (unlisted charge).
      final result = SplitEngine.items(
        participantIds: ['me', 'ahmad'],
        items: const [
          SplitItem(amountCents: 6600, assigneeIds: ['me']),
          SplitItem(amountCents: 3300, assigneeIds: ['ahmad']),
        ],
        totalCents: 10000,
      );
      expect(result.allocatedCents, 10000);
      expect(result.sharesCents, {'me': 6667, 'ahmad': 3333});
      expect(result.isComplete, isTrue);
    });

    test('reports unassigned items and does not force the total', () {
      final result = SplitEngine.items(
        participantIds: ['me', 'ahmad'],
        items: const [
          SplitItem(amountCents: 1000, assigneeIds: ['me']),
          SplitItem(amountCents: 500),
        ],
        totalCents: 1500,
      );
      expect(result.unassignedItemIndexes, [1]);
      expect(result.remainingCents, 500);
      expect(result.isComplete, isFalse);
    });

    test('shared line remainder cents are deterministic', () {
      final result = SplitEngine.items(
        participantIds: ['me', 'ahmad', 'bala'],
        items: const [
          SplitItem(amountCents: 100, assigneeIds: ['bala', 'me', 'ahmad']),
        ],
        totalCents: 100,
      );
      // Participant order decides remainder, not assignee list order.
      expect(result.sharesCents, {'me': 34, 'ahmad': 33, 'bala': 33});
    });

    test('extras on a zero subtotal split equally', () {
      final result = SplitEngine.items(
        participantIds: ['me', 'ahmad'],
        items: const [
          SplitItem(amountCents: 0, assigneeIds: ['me', 'ahmad']),
        ],
        extrasCents: 101,
        totalCents: 101,
      );
      expect(result.sharesCents, {'me': 51, 'ahmad': 50});
    });

    test('quantity line splits by units per person', () {
      // 3 drinks RM12: Me 1, Ahmad 2.
      final result = SplitEngine.items(
        participantIds: ['me', 'ahmad'],
        items: const [
          SplitItem(
            amountCents: 1200,
            assigneeIds: ['me', 'ahmad'],
            assigneeWeights: {'me': 1, 'ahmad': 2},
          ),
        ],
        totalCents: 1200,
      );
      expect(result.sharesCents, {'me': 400, 'ahmad': 800});
    });
  });

  group('SplitEngine.custom', () {
    test('reports remaining until fully allocated', () {
      final partial = SplitEngine.custom(
        totalCents: 5000,
        participantIds: ['me', 'ahmad'],
        amountsCents: {'me': 3000, 'ahmad': 1500},
      );
      expect(partial.remainingCents, 500);
      expect(partial.isComplete, isFalse);

      final full = SplitEngine.custom(
        totalCents: 5000,
        participantIds: ['me', 'ahmad'],
        amountsCents: {'me': 3000, 'ahmad': 2000},
      );
      expect(full.remainingCents, 0);
      expect(full.isComplete, isTrue);
    });

    test('over-allocation is negative remaining', () {
      final result = SplitEngine.custom(
        totalCents: 5000,
        participantIds: ['me'],
        amountsCents: {'me': 5100},
      );
      expect(result.remainingCents, -100);
      expect(result.isComplete, isFalse);
    });
  });

  test('whole-bill discount follows assigned food only', () {
    // RM55.10 of food, RM5.50 whole-bill discount, total RM49.60.
    final items = [
      const SplitItem(amountCents: 4010, assigneeIds: []),
      const SplitItem(amountCents: 1500, assigneeIds: []),
    ];
    final none = SplitEngine.items(
      items: items,
      participantIds: ['me', 'friend'],
      extrasCents: -550,
      totalCents: 4960,
    );
    expect(none.sharesCents, {'me': 0, 'friend': 0});
    expect(none.remainingCents, 4960);

    final assigned = SplitEngine.items(
      items: [
        const SplitItem(amountCents: 4010, assigneeIds: ['me']),
        const SplitItem(amountCents: 1500, assigneeIds: ['friend']),
      ],
      participantIds: ['me', 'friend'],
      extrasCents: -550,
      totalCents: 4960,
    );
    // Discount proportional to food: me bears most of it.
    expect(assigned.sharesCents['me'], lessThan(4010 - 275));
    expect(assigned.sharesCents['friend'], greaterThan(1500 - 275));
    expect(assigned.allocatedCents, 4960);
    expect(assigned.isComplete, isTrue);
  });

  test('money helpers round-trip', () {
    expect(toCents(23.50), 2350);
    expect(toCents(0.1 + 0.2), 30);
    expect(fromCents(2350), 23.50);
  });
}
