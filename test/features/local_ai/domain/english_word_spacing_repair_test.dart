import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/english_word_spacing_repair.dart';

void main() {
  group('repairEnglishWordSpacing', () {
    test('repairs the reported English word concatenations', () {
      expect(
        repairEnglishWordSpacing('whatdo you liketo do whenyou arefree'),
        'what do you like to do when you are free',
      );
      expect(
        repairEnglishWordSpacing(
          'Hey what do you usually like to do whenyou have somefree time?',
        ),
        'Hey what do you usually like to do when you have some free time?',
      );
    });

    test('leaves valid English words unchanged', () {
      const text =
          'The notebook is already together because someone said hello.';
      expect(repairEnglishWordSpacing(text), text);
    });

    test('does not alter tags, URLs, acronyms, or mixed-case identifiers', () {
      const text =
          '[somefree] https://example.com/whenyou NASA userName whenYou';
      expect(repairEnglishWordSpacing(text), text);
    });

    test('repairs words glued after contractions and possessives', () {
      expect(
        repairEnglishWordSpacing("you'refree and don'tknow why"),
        "you're free and don't know why",
      );
      expect(
        repairEnglishWordSpacing("I'mfree and John'shere"),
        "I'm free and John's here",
      );
    });

    test('repairs inflected words and contractions inside a token', () {
      expect(
        repairEnglishWordSpacing('I waswondering whenyou\'vegot time'),
        "I was wondering when you've got time",
      );
    });

    test('repairs common content words joined without spaces', () {
      expect(
        repairEnglishWordSpacing(
          'something activelikesports and favoriteway to unwind',
        ),
        'something active like sports and favorite way to unwind',
      );
    });

    test('repairs two common content words without breaking names', () {
      expect(
        repairEnglishWordSpacing('thingsmake you feelrelaxed and holdback'),
        'things make you feel relaxed and hold back',
      );
      expect(repairEnglishWordSpacing('Goodman Johnson'), 'Goodman Johnson');
    });

    test('removes an orphan closing performance-tag fragment', () {
      expect(repairEnglishWordSpacing('Hey ious] there'), 'Hey there');
      expect(
        repairEnglishWordSpacing('Hey [warm tone] ious] there'),
        'Hey [warm tone] there',
      );
    });

    test('does not let a malformed nested tag hide following words', () {
      expect(
        repairEnglishWordSpacing(
          "Hey [sm[clears throat] what doyou like todo when you'refree?",
        ),
        contains("what do you like to do when you're free?"),
      );
    });

    test('repairs a capitalized concatenation safely', () {
      expect(
        repairEnglishWordSpacing('Whenyou are free?'),
        'When you are free?',
      );
    });
  });
}
