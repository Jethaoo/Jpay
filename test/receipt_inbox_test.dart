import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/receipt_inbox.dart';

void main() {
  late Directory tempDir;
  late ReceiptInbox inbox;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('receipt_inbox_test');
    inbox = ReceiptInbox(directory: () async => tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('add, list, save state, and delete round-trip', () async {
    final source = File('${tempDir.path}/source.jpg');
    await source.writeAsBytes([1, 2, 3]);

    final draft = await inbox.add(
      sourcePath: source.path,
      extraction: const ReceiptExtraction(
        rawText: 'TOTAL 26.50',
        merchant: 'Mamak',
        total: 26.50,
        tax: 1.50,
        items: [ReceiptItem(description: 'Satay', amount: 9, quantity: 3)],
      ),
    );

    var drafts = await inbox.list();
    expect(drafts, hasLength(1));
    expect(drafts.single.extraction?.merchant, 'Mamak');
    expect(drafts.single.extraction?.tax, 1.50);
    expect(drafts.single.extraction?.items.single.quantity, 3);
    expect(await (await inbox.imageFile(draft)).exists(), isTrue);

    await inbox.save(
      draft.copyWith(
        groupId: 'group-1',
        mode: SplitMode.custom,
        participantIds: const ['me', 'friend-1'],
        assignments: const {
          0: ['me', 'friend-1'],
        },
        customAmountsCents: const {'me': 1750, 'friend-1': 900},
      ),
    );

    drafts = await inbox.list();
    expect(drafts.single.groupId, 'group-1');
    expect(drafts.single.mode, SplitMode.custom);
    expect(drafts.single.assignments[0], ['me', 'friend-1']);
    expect(drafts.single.customAmountsCents['friend-1'], 900);

    await inbox.delete(drafts.single);
    expect(await inbox.list(), isEmpty);
    expect(await (await inbox.imageFile(draft)).exists(), isFalse);
  });

  test('clear removes every draft and photo', () async {
    final source = File('${tempDir.path}/source.jpg');
    await source.writeAsBytes([1, 2, 3]);
    await inbox.add(sourcePath: source.path);
    await inbox.add(sourcePath: source.path);
    await source.delete();

    await inbox.clear();

    expect(await inbox.list(), isEmpty);
    expect(tempDir.listSync(), isEmpty);
  });

  test('unscanned draft has no extraction until scanned', () async {
    final source = File('${tempDir.path}/quick.jpg');
    await source.writeAsBytes([9]);
    await inbox.add(sourcePath: source.path);
    final drafts = await inbox.list();
    expect(drafts.single.extraction, isNull);
  });
}
