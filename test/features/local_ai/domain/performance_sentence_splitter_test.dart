import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/performance_sentence_splitter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/sentence_splitter.dart';

List<SpeechTextSegment> _collectTagged(
  PerformanceSentenceSplitter splitter,
  Iterable<String> deltas,
) {
  final segments = <SpeechTextSegment>[];
  for (final delta in deltas) {
    segments.addAll(splitter.addSegments(delta));
  }
  segments.addAll(splitter.finishSegments());
  return segments;
}

void main() {
  group('PerformanceSentenceSplitter', () {
    test('hides a Fish cue from display while preserving it for speech', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, ['[soft tone]你好。']);

      expect(segments.single.rawText, '你好。');
      expect(segments.single.speechText, '[soft tone]你好。');
    });

    test('buffers a performance tag split across deltas', () {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('[表演:低'), isEmpty);
      expect(splitter.addSegments('声]Hello.'), isEmpty);

      final segment = splitter.finishSegments().single;
      expect(segment.rawText, 'Hello.');
      expect(segment.speechText, '[低声]Hello.');
      expect(splitter.finishSegments(), isEmpty);
    });

    test('keeps a pending tag when it arrives in an earlier delta', () {
      final splitter = PerformanceSentenceSplitter();
      expect(splitter.addSegments('[表演:低声]'), isEmpty);
      expect(splitter.addSegments('Hello.'), isEmpty);

      final segment = splitter.finishSegments().single;

      expect(segment.rawText, 'Hello.');
      expect(segment.speechText, '[低声]Hello.');
    });

    test('keeps an inline tag at its position', () {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('Hello [表演:轻笑]there.'), isEmpty);

      final segment = splitter.finishSegments().single;

      expect(segment.rawText, 'Hello there.');
      expect(segment.speechText, 'Hello [轻笑]there.');
    });

    test('preserves a word boundary when removing an inline tag', () {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('random[表演:轻声]thoughts.'), isEmpty);

      final segment = splitter.finishSegments().single;
      expect(segment.rawText, 'random thoughts.');
      expect(segment.speechText, 'random[轻声]thoughts.');
    });

    test('does not add a space for Chinese text around a removed tag', () {
      final splitter = PerformanceSentenceSplitter();

      final segments = splitter.addSegments('你好[表演:轻声]世界。');

      final segment = segments.single;
      expect(segment.rawText, '你好世界。');
      expect(segment.speechText, '你好[轻声]世界。');
    });

    test('inserts a display-only space after punctuation', () async {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('Hello,[表演:轻声]world.'), isEmpty);
      final segment = splitter.finishSegments().single;

      expect(segment.rawText, 'Hello, world.');
      expect(segment.speechText, 'Hello,[轻声]world.');
    });

    test('stripPerformanceTags preserves converted-tag boundaries', () {
      expect(stripPerformanceTags('Hello.[停顿]Next.'), 'Hello. Next.');
      expect(stripPerformanceTags('Hello[停顿]World'), 'Hello World');
      expect(stripPerformanceTags('你好[停顿]世界。'), '你好世界。');
    });

    test('preserves special display boundaries around converted TTS tags', () {
      expect(stripPerformanceTags('Hello."[停顿]Next'), 'Hello." Next');
      expect(stripPerformanceTags('He said[停顿]"hello"'), 'He said "hello"');
      expect(stripPerformanceTags('He said "[停顿]hello"'), 'He said "hello"');
      expect(stripPerformanceTags('One)[停顿]Two'), 'One) Two');
      expect(stripPerformanceTags('One…[停顿]Two'), 'One… Two');
      expect(stripPerformanceTags('One[停顿](Two)'), 'One (Two)');
      expect(stripPerformanceTags('“你好”[停顿]Next'), '“你好” Next');
      expect(stripPerformanceTags('你好。[停顿]世界'), '你好。世界');
    });

    test('keeps display spaces for the reported multi-tag phrase', () {
      const source =
          'what[表演:好奇]do you like[表演:轻松]to do when[表演:温和]you are[表演:愉快]free.';
      final deltas = <String>[];
      for (var start = 0; start < source.length; start += 3) {
        final end = start + 3 < source.length ? start + 3 : source.length;
        deltas.add(source.substring(start, end));
      }
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, deltas);

      expect(
        segments.map((segment) => segment.rawText).join(),
        'what do you like to do when you are free.',
      );
      expect(
        segments.single.speechText,
        'what[好奇]do you like[轻松]to do when you are free.',
      );
    });

    test(
      'hides model-emitted English performance tags and restores spaces',
      () {
        const source =
            '[smiles] [warmly] What [curiously] do[cheerfully] you '
            '[softly] like [brightly] to [expectantly]do [giggles] when '
            '[playfully] you\'re[happily] free[curious] ?';
        final deltas = <String>[];
        for (var start = 0; start < source.length; start += 2) {
          final end = start + 2 < source.length ? start + 2 : source.length;
          deltas.add(source.substring(start, end));
        }
        final splitter = PerformanceSentenceSplitter();
        final segments = _collectTagged(splitter, deltas);

        expect(
          segments.map((segment) => segment.rawText).join(),
          "What do you like to do when you're free?",
        );
        expect(
          segments.single.speechText,
          "[smiles] [warmly] What do you like to do when you're free?",
        );
      },
    );

    test('hides parenthetical performance tags and repairs their words', () {
      const source =
          'Hey (smiling), what (tilts head)do you (leansforward) like to '
          'do (eyes lightingup) when you(gestures invitingly) have free '
          'time (pausesexpectantly)?';
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        for (var start = 0; start < source.length; start += 3)
          source.substring(
            start,
            start + 3 < source.length ? start + 3 : source.length,
          ),
      ]);

      expect(
        segments.map((segment) => segment.rawText).join(),
        'Hey, what do you like to do when you have free time?',
      );
      expect(
        segments.single.speechText,
        'Hey [smiling], what [tilts head]do you like to do when you have '
        'free time?',
      );
    });

    test('normalizes streamed SSML tags into hidden performance labels', () {
      const source =
          '<prosody rate="slow">Hey</prosody>'
          '<break time="0.3s"/>'
          '<emphasis level="moderate">there</emphasis>'
          '<break time="0.25s"/>—<break time="0.2s"/>'
          '<emphasis level="strong">tell</emphasis>'
          '<break time="0.3s"/>me<break time="0.25s"/>:'
          '<break time="0.2s"/>what<break time="0.3s"/>do'
          '<break time="0.25s"/>you<break time="0.2s"/>'
          '<emphasis level="strong">like</emphasis>'
          '<break time="0.35s"/>to<break time="0.25s"/>do'
          '<break time="0.3s"/>when<break time="0.35s"/>you'
          '<break time="0.25s"/>are<break time="0.3s"/>'
          '<prosody rate="slow">free</prosody>?'
          '<break time="0.4s"/>';
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        for (var start = 0; start < source.length; start += 2)
          source.substring(
            start,
            start + 2 < source.length ? start + 2 : source.length,
          ),
      ]);

      expect(
        segments.map((segment) => segment.rawText).join(),
        'Hey there — tell me: what do you like to do when you are free?',
      );
      expect(segments.single.speechText, isNot(contains('<')));
      expect(segments.single.speechText, contains('[语速slow]'));
      expect(segments.single.speechText, contains('[停顿0.3s]'));
    });

    test('drops malformed nested tags without breaking spacing repair', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        'Hey [sm[clears throat] what doyou like todo '
            "when you'refree?",
      ]);
      final text = segments.map((segment) => segment.rawText).join();

      expect(text, isNot(contains('[')));
      expect(text, contains("what do you like to do when you're free?"));
    });

    test('hides adverb parenthetical tags used by the live model', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        'Hey there! I waswondering — what do you (usually) like to do '
            "whenyou'vegot some free time?",
      ]);

      expect(
        segments.map((segment) => segment.rawText).join(),
        "Hey there! I was wondering — what do you like to do when you've "
        'got some free time?',
      );
    });

    test('hides star-wrapped action tags from the live model', () {
      const source =
          '*waves* Hey*smiles*there *leansforward* what *curious look*do '
          '*tiltshead* you *pauses briefly* like *softgrin* to '
          '*glances around*do *raises eyebrow* when *smiles warmly* '
          'you*eye contact*are *nods* free *expectant look*';
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        for (var start = 0; start < source.length; start += 2)
          source.substring(
            start,
            start + 2 < source.length ? start + 2 : source.length,
          ),
      ]);

      expect(
        segments.map((segment) => segment.rawText).join().trimRight(),
        'Hey there what do you like to do when you are free',
      );
      expect(segments.single.speechText, isNot(contains('*')));
      expect(segments.single.speechText, contains('[waves]'));
      expect(segments.single.speechText, contains('[smiles]'));
    });

    test('hides a malformed performance tag with stray punctuation', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, ['Hello [soft"well?"] there.']);

      expect(segments.single.rawText, 'Hello there.');
      expect(segments.single.speechText, 'Hello [soft well] there.');
    });

    test('keeps ordinary parenthetical text visible', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        'I saw it (yesterday) and left.',
      ]);

      expect(segments.single.rawText, 'I saw it (yesterday) and left.');
      expect(segments.single.speechText, 'I saw it (yesterday) and left.');
    });

    test('repairs punctuation and contractions without tags', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        "Hey,what do you usually like to do when you'refree?",
      ]);

      expect(
        segments.map((segment) => segment.rawText).join(),
        "Hey, what do you usually like to do when you're free?",
      );
      expect(
        segments.single.speechText,
        "Hey, what do you usually like to do when you're free?",
      );
    });

    test('repairs model-originated English concatenation without tags', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        'Hey what do you usually like to do whenyou have somefree time?',
      ]);

      expect(
        segments.map((segment) => segment.rawText).join(),
        'Hey what do you usually like to do when you have some free time?',
      );
      expect(
        segments.single.speechText,
        'Hey what do you usually like to do when you have some free time?',
      );
    });

    test('repairs a missing space between adjacent sentences', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        'Hey, what do you do when you are free?Do you have any hobbies?',
      ]);

      expect(
        segments.map((segment) => segment.rawText).join(),
        'Hey, what do you do when you are free? Do you have any hobbies?',
      );
    });

    test('inserts a display space after a tagged sentence boundary', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, ['Hello![表演:低声]Next.']);

      expect(segments.map((segment) => segment.rawText).toList(), [
        'Hello!',
        ' Next.',
      ]);
      expect(segments.map((segment) => segment.speechText).toList(), [
        'Hello!',
        '[低声]Next.',
      ]);
    });

    test('stripPerformanceTags preserves English word boundaries', () {
      expect(
        stripPerformanceTags('random[表演:轻声]thoughts.'),
        'random thoughts.',
      );
      expect(stripPerformanceTags('Hello (softly)world.'), 'Hello world.');
    });

    test('attaches a tag after a sentence boundary to the next segment', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, [
        '[表演:低声]I am tired. [表演:轻笑]',
        'But okay.',
      ]);

      expect(segments.map((segment) => segment.rawText).toList(), [
        'I am tired.',
        ' But okay.',
      ]);
      expect(segments.map((segment) => segment.speechText).toList(), [
        '[低声]I am tired.',
        '[轻笑]But okay.',
      ]);
    });

    test('attaches tags between Chinese sentences to the next segment', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, ['[表演:低声]你好。[表演:轻笑]再见。']);

      expect(segments.map((segment) => segment.rawText).toList(), [
        '你好。',
        '再见。',
      ]);
      expect(segments.map((segment) => segment.speechText).toList(), [
        '[低声]你好。',
        '[轻笑]再见。',
      ]);
    });

    test('keeps only the first two tags before a segment', () {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('[表演:低声][表演:轻笑][表演:停半拍]Hello.'), isEmpty);

      final segment = splitter.finishSegments().single;

      expect(segment.rawText, 'Hello.');
      expect(segment.speechText, '[低声][轻笑]Hello.');
    });

    test('drops invalid tags without hiding visible text', () {
      final splitter = PerformanceSentenceSplitter();
      final tooLong = List.filled(41, '声').join();
      final segments = _collectTagged(splitter, [
        'A[表演:低]B',
        'C[表演:$tooLong]D',
        'E[表演:低声。]F',
        'G[表演:低\n声]H',
        'I[表演:低[声]J.',
      ]);

      expect(segments.single.rawText, 'ABCDEFGHIJ.');
      expect(segments.single.speechText, 'ABCDEFGHIJ.');
    });

    test('drops an unclosed tag without leaking it into visible text', () {
      final splitter = PerformanceSentenceSplitter();
      expect(splitter.addSegments('Hello [表演:低声'), isEmpty);

      final segment = splitter.finishSegments().single;

      expect(segment.rawText, 'Hello ');
      expect(segment.speechText, 'Hello');
    });

    test('drops an incomplete tag prefix at end of stream', () {
      final splitter = PerformanceSentenceSplitter();
      expect(splitter.addSegments('[表演'), isEmpty);
      expect(splitter.finishSegments(), isEmpty);
    });

    test('treats valid generic bracketed labels as performance tags', () {
      final splitter = PerformanceSentenceSplitter();
      expect(splitter.addSegments('[表'), isEmpty);

      final segments = _collectTagged(splitter, [
        'note] [note] Hello.',
        ' Next',
      ]);

      expect(segments.first.rawText, 'Hello.');
      expect(segments.first.speechText, '[表note] [note] Hello.');
      expect(segments.last.rawText, ' Next');
    });

    test('carries a tag followed only by whitespace to the next segment', () {
      final splitter = PerformanceSentenceSplitter();
      final segments = _collectTagged(splitter, ['Hello [表演:低声]\nNext.']);

      expect(segments.map((segment) => segment.rawText).toList(), [
        'Hello \n',
        'Next.',
      ]);
      expect(segments.map((segment) => segment.speechText).toList(), [
        'Hello',
        '[低声]Next.',
      ]);
    });

    test('drops a trailing tag with no following visible text', () {
      final splitter = PerformanceSentenceSplitter();
      expect(splitter.addSegments('Hello [表演:低声] '), isEmpty);

      final segment = splitter.finishSegments().single;

      expect(segment.rawText, 'Hello  ');
      expect(segment.speechText, 'Hello');
    });

    test('preserves tag content through speech cleanup', () {
      final splitter = PerformanceSentenceSplitter();

      final segment = splitter.addSegments('[表演:轻*声_尾]Hi. ').single;

      expect(segment.rawText, 'Hi.');
      expect(segment.speechText, '[轻*声_尾]Hi.');
    });

    test('accepts tag content at the forty-rune limit', () {
      final splitter = PerformanceSentenceSplitter();
      final content = List.filled(40, '声').join();

      final segment = splitter.addSegments('[表演:$content]Hi. ').single;

      expect(segment.rawText, 'Hi.');
      expect(segment.speechText, '[$content]Hi.');
    });

    test('counts tag length in Unicode runes', () {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('[表演:😊😊]Hi.'), isEmpty);

      final segment = splitter.finishSegments().single;

      expect(segment.rawText, 'Hi.');
      expect(segment.speechText, '[😊😊]Hi.');
    });

    test('no tags produces the same segments as StreamingSentenceSplitter', () {
      final expected = StreamingSentenceSplitter();
      final actual = PerformanceSentenceSplitter();
      const deltas = ['First.', ' Next\nThird！', ' Tail', ' with `code`.'];

      for (final delta in deltas) {
        final expectedSegments = expected.addSegments(delta);
        final actualSegments = actual.addSegments(delta);
        expect(
          actualSegments.map((segment) => segment.rawText).toList(),
          expectedSegments.map((segment) => segment.rawText).toList(),
        );
        expect(
          actualSegments.map((segment) => segment.speechText).toList(),
          expectedSegments.map((segment) => segment.speechText).toList(),
        );
      }

      final expectedTail = expected.finishSegments();
      final actualTail = actual.finishSegments();
      expect(
        actualTail.map((segment) => segment.rawText).toList(),
        expectedTail.map((segment) => segment.rawText).toList(),
      );
      expect(
        actualTail.map((segment) => segment.speechText).toList(),
        expectedTail.map((segment) => segment.speechText).toList(),
      );
    });

    test('does not let tags change sentence boundaries', () {
      final splitter = PerformanceSentenceSplitter();

      final segments = _collectTagged(splitter, ['Hello.[表演:低声]Next.']);

      expect(segments.single.rawText, 'Hello. Next.');
      expect(segments.single.speechText, 'Hello.[低声]Next.');
    });

    test('does not split a tagged English period before more text arrives', () {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('[表演:低声]Hello.'), isEmpty);
      expect(splitter.addSegments('World'), isEmpty);

      final segment = splitter.finishSegments().single;

      expect(segment.rawText, 'Hello.World');
      expect(segment.speechText, '[低声]Hello.World');
    });

    test('defers a tagged period until a following closing quote arrives', () {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('[表演:低声]Hello.'), isEmpty);
      final segment = splitter.addSegments('"').single;

      expect(segment.rawText, 'Hello."');
      expect(segment.speechText, '[低声]Hello."');
    });

    test('tagged and tag-free English-period boundaries are equivalent', () {
      for (final suffix in ['World', '"', ' Next']) {
        final tagged = PerformanceSentenceSplitter();
        final plain = StreamingSentenceSplitter();
        final taggedSegments = <SpeechTextSegment>[
          ...tagged.addSegments('[表演:低声]Hello.'),
          ...tagged.addSegments(suffix),
          ...tagged.finishSegments(),
        ];
        final plainSegments = <SpeechTextSegment>[
          ...plain.addSegments('Hello.'),
          ...plain.addSegments(suffix),
          ...plain.finishSegments(),
        ];

        expect(
          taggedSegments.map((segment) => segment.rawText).toList(),
          plainSegments.map((segment) => segment.rawText).toList(),
        );
      }
    });

    test('a tag after a period waits for the following visible text', () {
      final splitter = PerformanceSentenceSplitter();

      expect(splitter.addSegments('Hello.[表演:低声]'), isEmpty);
      final segment = splitter.addSegments('Next. ').single;

      expect(segment.rawText, 'Hello. Next.');
      expect(segment.speechText, 'Hello.[低声]Next.');
    });

    test(
      'keeps an abbreviation intact when its word is split across deltas',
      () {
        final splitter = PerformanceSentenceSplitter();

        expect(splitter.addSegments('[表演:低声]M'), isEmpty);
        expect(splitter.addSegments('r.'), isEmpty);
        final segment = splitter.addSegments(' Smith is here. ').single;

        expect(segment.rawText, 'Mr. Smith is here.');
        expect(segment.speechText, '[低声]Mr. Smith is here.');
      },
    );

    test('tagged abbreviations and decimals keep streaming boundaries', () {
      final abbreviations = PerformanceSentenceSplitter();
      expect(abbreviations.addSegments('[表演:低声]Mr.'), isEmpty);
      final abbreviation = abbreviations.addSegments(' Smith is here. ').single;
      expect(abbreviation.rawText, 'Mr. Smith is here.');
      expect(abbreviation.speechText, '[低声]Mr. Smith is here.');

      final decimal = PerformanceSentenceSplitter();
      expect(decimal.addSegments('[表演:低声]Pi is 3.'), isEmpty);
      final number = decimal.addSegments('14. ').single;
      expect(number.rawText, 'Pi is 3.14.');
      expect(number.speechText, '[低声]Pi is 3.14.');
    });
  });

  group('stripPerformanceTags', () {
    test('removes source performance tags', () {
      expect(stripPerformanceTags('Hi [表演:低声]there.'), 'Hi there.');
    });

    test('removes converted MiMo tags for the tagless retry', () {
      expect(stripPerformanceTags('[低声]Hello [轻笑]there.'), 'Hello there.');
    });

    test('keeps ordinary invalid bracket text', () {
      expect(
        stripPerformanceTags('Keep [x] and [低声!].'),
        'Keep [x] and [低声!].',
      );
    });

    test('drops malformed and unclosed source tags', () {
      expect(stripPerformanceTags('A[表演:!]B[表演:低声C'), 'AB');
    });
  });
}
