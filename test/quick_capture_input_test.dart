import 'package:augustyniak_capture/features/shortcuts/domain/quick_capture_input.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('QuickCaptureInput.parse', () {
    test('plain text is stored as typed, trimmed', () {
      final QuickCaptureInput? parsed = QuickCaptureInput.parse(
        '  buy milk\nand bread  ',
        null,
      );
      expect(parsed?.kind, QuickCaptureKind.text);
      expect(parsed?.body, 'buy milk\nand bread');
    });

    test('a bare URL is stored as the bare URL', () {
      final QuickCaptureInput? parsed = QuickCaptureInput.parse(
        ' https://example.com/a?b=1 ',
        '',
      );
      expect(parsed?.kind, QuickCaptureKind.link);
      expect(parsed?.body, 'https://example.com/a?b=1');
    });

    test('a blank name leaves the URL bare', () {
      expect(
        QuickCaptureInput.parse('http://example.com', '   ')?.body,
        'http://example.com',
      );
    });

    test('a URL with a name becomes a markdown link', () {
      final QuickCaptureInput? parsed = QuickCaptureInput.parse(
        'https://example.com',
        ' Example site ',
      );
      expect(parsed?.kind, QuickCaptureKind.link);
      expect(parsed?.body, '[Example site](https://example.com)');
    });

    test('a URL with surrounding text is plain text, name ignored', () {
      final QuickCaptureInput? parsed = QuickCaptureInput.parse(
        'see https://example.com later',
        'ignored',
      );
      expect(parsed?.kind, QuickCaptureKind.text);
      expect(parsed?.body, 'see https://example.com later');
    });

    test('two URLs are text, not a link', () {
      expect(
        QuickCaptureInput.parse(
          'https://a.example https://b.example',
          null,
        )?.kind,
        QuickCaptureKind.text,
      );
    });

    test('a non-http scheme is text', () {
      expect(
        QuickCaptureInput.parse('ftp://example.com', 'x')?.kind,
        QuickCaptureKind.text,
      );
    });

    test('whitespace-only input is rejected', () {
      expect(QuickCaptureInput.parse('   \n\t', 'name'), isNull);
      expect(QuickCaptureInput.parse('', null), isNull);
    });

    test('isLink reports a single http(s) URL only', () {
      expect(QuickCaptureInput.isLink(' https://example.com '), isTrue);
      expect(QuickCaptureInput.isLink('https://example.com x'), isFalse);
      expect(QuickCaptureInput.isLink('example.com'), isFalse);
      expect(QuickCaptureInput.isLink(''), isFalse);
    });
  });
}
