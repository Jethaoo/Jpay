import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/backend/date_serialization.dart';
import 'package:jpay/widgets/app_ui.dart';

void main() {
  test('a date sent to the server as UTC shows as the same local day', () {
    final picked = DateTime(2026, 12, 18);
    // What the server sends back: the same moment, in UTC.
    final fromServer = DateTime.parse(serializeTimestamptz(picked)!);
    expect(fromServer.isUtc, isTrue);
    expect(formatDate(fromServer), '18/12/2026');
    expect(formatDayMonth(fromServer), '18/12');
  });
}
