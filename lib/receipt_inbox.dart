import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'backend/backend_models.dart';

enum SplitMode { items, equal, custom }

/// A receipt captured now and split later.
///
/// Drafts live only on the phone until the split is saved: the photo, the
/// extraction (once scanned), and the in-progress assignment state.
class ReceiptDraft {
  final String id;
  final DateTime createdAt;

  /// Image file name inside the inbox directory.
  final String imageFileName;
  final String mimeType;
  final ReceiptExtraction? extraction;
  final String? groupId;
  final SplitMode mode;

  /// Participant ids taking part, including the `me` sentinel.
  final List<String> participantIds;

  /// Item index -> participant ids who shared that line.
  final Map<int, List<String>> assignments;

  /// Item index -> participant id -> units, for quantity lines.
  final Map<int, Map<String, double>> assignmentUnits;

  /// Custom mode amounts, participant id -> cents.
  final Map<String, int> customAmountsCents;

  const ReceiptDraft({
    required this.id,
    required this.createdAt,
    required this.imageFileName,
    this.mimeType = 'image/jpeg',
    this.extraction,
    this.groupId,
    this.mode = SplitMode.items,
    this.participantIds = const ['me'],
    this.assignments = const {},
    this.assignmentUnits = const {},
    this.customAmountsCents = const {},
  });

  ReceiptDraft copyWith({
    ReceiptExtraction? extraction,
    String? groupId,
    SplitMode? mode,
    List<String>? participantIds,
    Map<int, List<String>>? assignments,
    Map<int, Map<String, double>>? assignmentUnits,
    Map<String, int>? customAmountsCents,
  }) => ReceiptDraft(
    id: id,
    createdAt: createdAt,
    imageFileName: imageFileName,
    mimeType: mimeType,
    extraction: extraction ?? this.extraction,
    groupId: groupId ?? this.groupId,
    mode: mode ?? this.mode,
    participantIds: participantIds ?? this.participantIds,
    assignments: assignments ?? this.assignments,
    assignmentUnits: assignmentUnits ?? this.assignmentUnits,
    customAmountsCents: customAmountsCents ?? this.customAmountsCents,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'created_at': createdAt.toIso8601String(),
    'image_file_name': imageFileName,
    'mime_type': mimeType,
    if (extraction != null)
      'extraction': {...extraction!.toJson(), 'raw_text': extraction!.rawText},
    if (groupId != null) 'group_id': groupId,
    'mode': mode.name,
    'participant_ids': participantIds,
    'assignments': [
      for (final entry in assignments.entries)
        {
          'item_index': entry.key,
          'participant_ids': entry.value,
          if ((assignmentUnits[entry.key] ?? const {}).isNotEmpty)
            'units': assignmentUnits[entry.key],
        },
    ],
    'custom_amounts_cents': customAmountsCents,
  };

  factory ReceiptDraft.fromJson(Map<String, dynamic> json) {
    final extracted = json['extraction'];
    final assignments = <int, List<String>>{};
    final assignmentUnits = <int, Map<String, double>>{};
    for (final raw in json['assignments'] as List<dynamic>? ?? const []) {
      if (raw is! Map<String, dynamic>) continue;
      final index = (raw['item_index'] as num?)?.toInt();
      if (index == null) continue;
      assignments[index] =
          (raw['participant_ids'] as List<dynamic>? ?? const [])
              .whereType<String>()
              .toList();
      final units = raw['units'];
      if (units is Map<String, dynamic>) {
        assignmentUnits[index] = units.map(
          (key, value) => MapEntry(key, (value as num).toDouble()),
        );
      }
    }
    return ReceiptDraft(
      id: json['id'] as String,
      createdAt: DateTime.parse(json['created_at'] as String),
      imageFileName: json['image_file_name'] as String,
      mimeType: json['mime_type'] as String? ?? 'image/jpeg',
      extraction: extracted is Map<String, dynamic>
          ? ReceiptExtraction.fromJson(
              extracted['raw_text'] as String? ?? '',
              extracted,
            )
          : null,
      groupId: json['group_id'] as String?,
      mode: SplitMode.values.firstWhere(
        (mode) => mode.name == json['mode'],
        orElse: () => SplitMode.items,
      ),
      participantIds:
          (json['participant_ids'] as List<dynamic>? ?? const ['me'])
              .whereType<String>()
              .toList(),
      assignments: assignments,
      assignmentUnits: assignmentUnits,
      customAmountsCents:
          (json['custom_amounts_cents'] as Map<String, dynamic>? ?? const {})
              .map((key, value) => MapEntry(key, (value as num).toInt())),
    );
  }
}

/// File-backed receipt inbox. One JSON + one image per draft.
class ReceiptInbox {
  final Future<Directory> Function() _directory;

  ReceiptInbox({Future<Directory> Function()? directory})
    : _directory = directory ?? _defaultDirectory;

  static final ReceiptInbox shared = ReceiptInbox();

  static Future<Directory> _defaultDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    final inbox = Directory('${documents.path}/receipt_inbox');
    await inbox.create(recursive: true);
    return inbox;
  }

  Future<File> imageFile(ReceiptDraft draft) async {
    final directory = await _directory();
    return File('${directory.path}/${draft.imageFileName}');
  }

  Future<List<ReceiptDraft>> list() async {
    final directory = await _directory();
    if (!await directory.exists()) return const [];
    final drafts = <ReceiptDraft>[];
    await for (final entity in directory.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final decoded = jsonDecode(await entity.readAsString());
        if (decoded is Map<String, dynamic>) {
          drafts.add(ReceiptDraft.fromJson(decoded));
        }
      } catch (_) {
        // Skip a corrupt draft file rather than hiding the whole inbox.
      }
    }
    drafts.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return drafts;
  }

  /// Copies [sourcePath] into the inbox as a new draft.
  Future<ReceiptDraft> add({
    required String sourcePath,
    String mimeType = 'image/jpeg',
    ReceiptExtraction? extraction,
  }) async {
    final directory = await _directory();
    await directory.create(recursive: true);
    final id = const Uuid().v4();
    final extension = switch (mimeType) {
      'image/png' => 'png',
      'image/webp' => 'webp',
      _ => 'jpg',
    };
    final imageFileName = '$id.$extension';
    await File(sourcePath).copy('${directory.path}/$imageFileName');
    final draft = ReceiptDraft(
      id: id,
      createdAt: DateTime.now(),
      imageFileName: imageFileName,
      mimeType: mimeType,
      extraction: extraction,
    );
    await save(draft);
    return draft;
  }

  Future<void> save(ReceiptDraft draft) async {
    final directory = await _directory();
    await directory.create(recursive: true);
    await File(
      '${directory.path}/${draft.id}.json',
    ).writeAsString(jsonEncode(draft.toJson()));
  }

  /// Removes every draft and its photo, e.g. on sign-out so the next
  /// account on this phone does not see them.
  Future<void> clear() async {
    final directory = await _directory();
    if (!await directory.exists()) return;
    await for (final entity in directory.list()) {
      if (entity is File) await entity.delete();
    }
  }

  Future<void> delete(ReceiptDraft draft) async {
    final directory = await _directory();
    final json = File('${directory.path}/${draft.id}.json');
    if (await json.exists()) await json.delete();
    final image = File('${directory.path}/${draft.imageFileName}');
    if (await image.exists()) await image.delete();
  }
}
