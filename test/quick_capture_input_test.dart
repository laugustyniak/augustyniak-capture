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

    test('markdown-special characters in a name are escaped', () {
      expect(
        QuickCaptureInput.parse('https://example.com', r'a]b [c] d\e')?.body,
        r'[a\]b \[c\] d\\e](https://example.com)',
      );
    });

    test('a URL with parentheses becomes an angle-bracket destination', () {
      expect(
        QuickCaptureInput.parse('https://example.com/a_(b)', 'Wiki')?.body,
        '[Wiki](<https://example.com/a_(b)>)',
      );
      expect(
        QuickCaptureInput.parse('https://example.com/a)', 'x')?.body,
        '[x](<https://example.com/a)>)',
      );
    });

    test('an unnamed URL with parentheses stays bare', () {
      expect(
        QuickCaptureInput.parse('https://example.com/a_(b)', null)?.body,
        'https://example.com/a_(b)',
      );
    });

    test('only a URL with parentheses is wrapped inside the link', () {
      expect(
        QuickCaptureInput.parse('https://example.com/a?b=(1', 'x')?.body,
        '[x](<https://example.com/a?b=(1>)',
      );
      expect(
        QuickCaptureInput.parse('https://example.com/a?b=1', 'x')?.body,
        '[x](https://example.com/a?b=1)',
      );
    });

    test('dangerous or foreign schemes are text', () {
      for (final String input in <String>['javascript:alert(1)', 'ftp://x']) {
        final QuickCaptureInput? parsed = QuickCaptureInput.parse(input, 'n');
        expect(parsed?.kind, QuickCaptureKind.text, reason: input);
        expect(parsed?.body, input);
      }
    });

    test('the scheme is case-insensitive and the input is kept verbatim', () {
      final QuickCaptureInput? parsed = QuickCaptureInput.parse(
        'HTTP://EXAMPLE.COM',
        null,
      );
      expect(parsed?.kind, QuickCaptureKind.link);
      expect(parsed?.body, 'HTTP://EXAMPLE.COM');
    });

    test('a scheme with no host is text', () {
      expect(
        QuickCaptureInput.parse('https://', null)?.kind,
        QuickCaptureKind.text,
      );
      expect(
        QuickCaptureInput.parse('https:///path', null)?.kind,
        QuickCaptureKind.text,
      );
    });

    test('a trailing dot stays part of the single URL, which is a link', () {
      // One whitespace-free token is a URL; no guessing about sentence
      // punctuation. `https://example.com.` is a valid absolute host anyway.
      final QuickCaptureInput? parsed = QuickCaptureInput.parse(
        'https://example.com/page.',
        null,
      );
      expect(parsed?.kind, QuickCaptureKind.link);
      expect(parsed?.body, 'https://example.com/page.');
    });
  });
}
