import 'dart:convert';
import 'dart:math';

import 'package:test/test.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

void main() {
  group('convertMessageForOpReturn', () {
    test('null and empty message give null', () {
      expect(convertMessageForOpReturn(null), isNull);
      expect(convertMessageForOpReturn(''), isNull);
    });

    test('a message up to 80 bytes is returned as is', () {
      final message = 'a' * 80;
      expect(convertMessageForOpReturn(message), message);
      expect(convertMessageForOpReturn('hello'), 'hello');
    });

    test('ASCII longer than 80 bytes is truncated to 80', () {
      expect(convertMessageForOpReturn('a' * 81), 'a' * 80);
    });

    test('a 2 byte character on the boundary is dropped whole', () {
      // NBSP (C2 A0) occupies bytes 79-80
      final res = convertMessageForOpReturn('${'a' * 41}${' ' * 39}')!;
      expect(res, '${'a' * 41}${' ' * 19}');
      expect(utf8.encode(res), hasLength(79));
      expect(res, isNot(contains('�')));
    });

    test('a 3 byte character on the boundary is dropped whole', () {
      // U+3000 (E3 80 80) occupies bytes 79-81
      final res = convertMessageForOpReturn('${'a' * 79}　')!;
      expect(res, 'a' * 79);
    });

    test('a 4 byte character on the boundary is dropped whole', () {
      // U+1F600 (F0 9F 98 80) occupies bytes 78-81
      final res = convertMessageForOpReturn('${'a' * 78}\u{1F600}b')!;
      expect(res, 'a' * 78);
    });

    test('the result never exceeds 80 bytes and is a prefix', () {
      const alphabet = ['a', ' ', '　', '\u{1F600}'];
      final random = Random(1190);
      for (var i = 0; i < 2000; i++) {
        final message = List.generate(
          1 + random.nextInt(60),
          (_) => alphabet[random.nextInt(alphabet.length)],
        ).join();
        final res = convertMessageForOpReturn(message)!;
        final bytes = utf8.encode(res).length;
        expect(bytes, lessThanOrEqualTo(80), reason: message);
        expect(message.startsWith(res), isTrue, reason: message);
        // Truncation drops at most one character (up to 4 bytes)
        if (utf8.encode(message).length > 80) {
          expect(bytes, greaterThanOrEqualTo(77), reason: message);
        }
      }
    });
  });
}
