import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/widgets/app_ui.dart';

String typed(String before, String after) => MoneyInputFormatter()
    .formatEditUpdate(
      TextEditingValue(text: before),
      TextEditingValue(text: after),
    )
    .text;

void main() {
  test('a decimal comma is read as a point', () {
    expect(typed('12', '12,'), '12.');
    expect(typed('12,5', '12,50'), '12.50');
  });

  test('minus signs, a third decimal and letters are refused', () {
    expect(typed('', '-'), '');
    expect(typed('12.50', '12.505'), '12.50');
    expect(typed('12', '12a'), '12');
  });
}
