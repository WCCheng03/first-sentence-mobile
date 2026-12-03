import 'package:first_sentence_mobile/features/local_ai/data/fish_cue_validator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('fishCueAllowlist', () {
    test('contains exactly the approved Fish cues', () {
      expect(fishCueAllowlist, {
        '[happy]',
        '[sad]',
        '[angry]',
        '[excited]',
        '[calm]',
        '[nervous]',
        '[confident]',
        '[surprised]',
        '[whispering]',
        '[soft tone]',
        '[emphasis]',
        '[speak slowly]',
        '[speak quickly]',
        '[laughing]',
        '[chuckling]',
        '[sighing]',
        '[break]',
        '[long-break]',
      });
    });
  });

  group('sanitizeFishCues', () {
    test('keeps every approved cue and its original position', () {
      for (final cue in fishCueAllowlist) {
        expect(
          sanitizeFishCues('Hello${cue}world.'),
          'Hello${cue}world.',
          reason: cue,
        );
      }
    });

    test('keeps a valid cue at the start of adjacent Chinese text', () {
      expect(sanitizeFishCues('[soft tone]你好'), '[soft tone]你好');
      expect(sanitizeFishCues('你好[break]世界。'), '你好[break]世界。');
    });

    test('removes unsupported Fish cues from speech', () {
      expect(sanitizeFishCues('[smile]你好'), '你好');
      expect(sanitizeFishCues('Hello [smile]there.'), 'Hello there.');
      expect(sanitizeFishCues('random[smile]thoughts.'), 'random thoughts.');
      expect(sanitizeFishCues('[smile][happy]Hi.'), '[happy]Hi.');
    });

    test('never leaves unknown bracket text in speech', () {
      expect(sanitizeFishCues('Hello [not a cue]there.'), 'Hello there.');
      expect(
        sanitizeFishCues('Hello [unknown [nested]]there.'),
        'Hello there.',
      );
      expect(sanitizeFishCues('Hello [unclosed'), 'Hello');
    });

    test('preserves punctuation and English word boundaries', () {
      expect(sanitizeFishCues('Hello.[smile]World.'), 'Hello. World.');
      expect(sanitizeFishCues('Hello[smile], world.'), 'Hello, world.');
    });
  });

  group('stripBracketDirectives', () {
    test('removes approved, short, invalid, nested, and unclosed brackets', () {
      expect(
        stripBracketDirectives(
          '[happy]Hello [x] [not a cue] [unknown [nested]]world.[unclosed',
        ),
        'Hello world.',
      );
    });
  });
}
