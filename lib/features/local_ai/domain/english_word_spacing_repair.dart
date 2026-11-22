import 'package:english_words/english_words.dart' as english_words;

const int _minimumRepairLength = 4;
const int _maximumParts = 4;
const int _maximumPieceLength = 15;

final Set<String> _knownWords = english_words.all
    .map((word) => word.toLowerCase())
    .toSet();
final Map<String, int> _commonWordRanks = _buildCommonWordRanks();

Map<String, int> _buildCommonWordRanks() {
  final ranks = <String, int>{
    for (
      var index = 0;
      index < 1000 && index < english_words.all.length;
      index++
    )
      english_words.all[index].toLowerCase(): index,
  };
  for (final word in _boundaryWords) {
    ranks.putIfAbsent(word, () => 1000);
  }
  return ranks;
}

/// Repairs English words that a model occasionally emits without spaces.
///
/// The repair is deliberately conservative: the full token must be unknown,
/// every part must be a common English word, and at least one part must be a
/// sentence-boundary word such as "when", "you", or "some". Tags, URLs and
/// mixed-case identifiers are left untouched.
String repairEnglishWordSpacing(String text) {
  if (text.isEmpty || !text.contains(RegExp(r"[A-Za-z]+(?:'[A-Za-z]+)*"))) {
    return text;
  }

  final matches = RegExp(r"[A-Za-z]+(?:'[A-Za-z]+)*").allMatches(text);
  final buffer = StringBuffer();
  var cursor = 0;
  for (final match in matches) {
    final word = match.group(0)!;
    if (_shouldSkip(text, match.start, match.end, word)) {
      continue;
    }
    final repaired = _repairToken(word);
    if (repaired == null) {
      continue;
    }
    buffer
      ..write(text.substring(cursor, match.start))
      ..write(repaired);
    cursor = match.end;
  }
  if (cursor == 0) {
    return _stripOrphanTagFragments(text);
  }
  buffer.write(text.substring(cursor));
  return _stripOrphanTagFragments(buffer.toString());
}

String _stripOrphanTagFragments(String text) {
  var removed = false;
  final cleaned = text.replaceAllMapped(RegExp(r'[A-Za-z]{2,40}\]'), (match) {
    if (_insideSquareBrackets(text, match.start)) {
      return match.group(0)!;
    }
    removed = true;
    return '';
  });
  if (!removed) {
    return text;
  }
  return cleaned
      .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
      .replaceAll(RegExp(r'[ \t]+([,.;:!?])'), r'$1');
}

bool _shouldSkip(String text, int start, int end, String word) {
  if (_insideSquareBrackets(text, start) || _insideBackticks(text, start)) {
    return true;
  }
  if (word.toUpperCase() == word) {
    return true;
  }
  if (word.substring(1) != word.substring(1).toLowerCase()) {
    return true;
  }
  if (start > 0 && '<@./:_-'.contains(text[start - 1])) {
    return true;
  }
  if (end < text.length && '>@./:_-'.contains(text[end])) {
    return true;
  }
  return false;
}

bool _insideSquareBrackets(String text, int index) {
  if (index <= 0) {
    return false;
  }
  final opening = text.lastIndexOf('[', index - 1);
  if (opening < 0) {
    return false;
  }
  final closing = text.indexOf(']', opening + 1);
  return closing < 0 || closing >= index;
}

bool _insideBackticks(String text, int index) {
  var count = 0;
  for (var cursor = 0; cursor < index; cursor++) {
    if (text[cursor] == '`') {
      count++;
    }
  }
  return count.isOdd;
}

String? _repairToken(String token) {
  if (token.contains("'")) {
    final contraction = _repairContraction(token);
    if (contraction != null) {
      return contraction;
    }
  }
  return _repairWord(token);
}

String? _repairContraction(String token) {
  final lower = token.toLowerCase();
  final prefixes = _contractionPrefixes.toList(growable: false)
    ..sort((left, right) => right.length.compareTo(left.length));
  for (final prefix in prefixes) {
    var index = lower.indexOf(prefix);
    while (index >= 0) {
      final leading = index == 0 ? null : token.substring(0, index);
      final suffixStart = index + prefix.length;
      final trailing = suffixStart >= token.length
          ? null
          : token.substring(suffixStart);
      if (leading != null || trailing != null) {
        final repairedLeading = leading == null
            ? null
            : _repairWordFragment(leading);
        final repairedTrailing = trailing == null
            ? null
            : _repairWordFragment(trailing);
        final leadingValid = leading == null || repairedLeading != null;
        final trailingValid = trailing == null || repairedTrailing != null;
        if (leadingValid && trailingValid) {
          return <String>[
            if (repairedLeading != null) repairedLeading,
            token.substring(index, suffixStart),
            if (repairedTrailing != null) repairedTrailing,
          ].join(' ');
        }
      }
      index = lower.indexOf(prefix, index + 1);
    }
  }

  final possessive = lower.indexOf("'s");
  if (possessive > 0 && lower.length > possessive + 2) {
    final suffix = token.substring(possessive + 2);
    final repairedSuffix = _repairWordFragment(suffix);
    if (repairedSuffix != null) {
      return '${token.substring(0, possessive + 2)} $repairedSuffix';
    }
  }
  return null;
}

String? _repairWordFragment(String word) {
  final lower = word.toLowerCase();
  if (_isCommonEnglishWord(lower)) {
    return word;
  }
  return _repairWord(word);
}

String? _repairWord(String word) {
  final lower = word.toLowerCase();
  if (lower.length < _minimumRepairLength || _isCommonEnglishWord(lower)) {
    return null;
  }
  final parts = _bestSegmentation(lower);
  if (parts == null || parts.length < 2 || parts.length > _maximumParts) {
    return null;
  }
  final hasBoundaryWord = parts.any(_boundaryWords.contains);
  final canSplitTwoCommonWords =
      parts.length == 2 &&
      word == word.toLowerCase() &&
      parts.every((part) => part.length >= 3) &&
      parts.any((part) => (_commonWordRank(part) ?? 6000) <= 2000);
  if (!hasBoundaryWord && !canSplitTwoCommonWords) {
    return null;
  }
  if (word[0] == word[0].toUpperCase()) {
    return '${_capitalize(parts.first)} ${parts.skip(1).join(' ')}';
  }
  return parts.join(' ');
}

List<String>? _bestSegmentation(String word) {
  final memo = <int, _Segmentation?>{};
  _Segmentation? search(int start) {
    if (memo.containsKey(start)) {
      return memo[start];
    }
    if (start == word.length) {
      return const _Segmentation(parts: <String>[], score: 0);
    }

    _Segmentation? best;
    final remaining = word.length - start;
    final maxPiece = remaining < _maximumPieceLength
        ? remaining
        : _maximumPieceLength;
    for (var length = 2; length <= maxPiece; length++) {
      final part = word.substring(start, start + length);
      final rank = _commonWordRank(part);
      if (rank == null) {
        continue;
      }
      final tail = search(start + length);
      if (tail == null) {
        continue;
      }
      final parts = <String>[part, ...tail.parts];
      if (parts.length > _maximumParts) {
        continue;
      }
      final candidate = _Segmentation(
        parts: parts,
        score: (rank + 1) + tail.score,
      );
      if (best == null ||
          candidate.parts.length < best.parts.length ||
          (candidate.parts.length == best.parts.length &&
              candidate.score < best.score)) {
        best = candidate;
      }
    }
    memo[start] = best;
    return best;
  }

  return search(0)?.parts;
}

bool _isCommonEnglishWord(String word) {
  return _knownWords.contains(word) ||
      _commonWordRanks.containsKey(word) ||
      _supplementalCommonWords.contains(word) ||
      _inflectedBase(word) != null;
}

int? _commonWordRank(String word) {
  final rank = _commonWordRanks[word];
  if (rank != null) {
    return rank;
  }
  if (_supplementalCommonWords.contains(word) || _inflectedBase(word) != null) {
    return 1200;
  }
  if (_knownWords.contains(word)) {
    return 5000;
  }
  return null;
}

String? _inflectedBase(String word) {
  for (final suffix in const ['ing', 'ed', 'er', 'est', 'ly', 'es', 's']) {
    if (!word.endsWith(suffix) || word.length <= suffix.length + 2) {
      continue;
    }
    final stem = word.substring(0, word.length - suffix.length);
    final candidates = <String>{
      stem,
      '${stem}e',
      if (stem.length > 2 && stem[stem.length - 1] == stem[stem.length - 2])
        stem.substring(0, stem.length - 1),
    };
    if (candidates.any(
      (candidate) =>
          _knownWords.contains(candidate) ||
          _commonWordRanks.containsKey(candidate) ||
          _supplementalCommonWords.contains(candidate),
    )) {
      return stem;
    }
  }
  return null;
}

String _capitalize(String value) {
  if (value.isEmpty) {
    return value;
  }
  return '${value[0].toUpperCase()}${value.substring(1)}';
}

const Set<String> _supplementalCommonWords = <String>{
  'am',
  'are',
  'been',
  'being',
  'came',
  'come',
  'did',
  'done',
  'felt',
  'found',
  'gave',
  'given',
  'gone',
  'got',
  'gotten',
  'had',
  'has',
  'have',
  'heard',
  'kept',
  'knew',
  'known',
  'left',
  'made',
  'ran',
  'said',
  'saw',
  'seen',
  'sent',
  'stood',
  'taken',
  'told',
  'took',
  'understood',
  'was',
  'went',
  'were',
  'written',
  'wrote',
};

const Set<String> _contractionPrefixes = <String>{
  "aren't",
  "can't",
  "couldn't",
  "didn't",
  "doesn't",
  "don't",
  "hadn't",
  "hasn't",
  "haven't",
  "he'd",
  "he'll",
  "he's",
  "i'd",
  "i'll",
  "i'm",
  "i've",
  "isn't",
  "it's",
  "let's",
  "mustn't",
  "needn't",
  "shan't",
  "she'd",
  "she'll",
  "she's",
  "shouldn't",
  "that's",
  "there's",
  "they'd",
  "they'll",
  "they're",
  "they've",
  "wasn't",
  "we'd",
  "we'll",
  "we're",
  "we've",
  "weren't",
  "what's",
  "where's",
  "who's",
  "won't",
  "wouldn't",
  "you'd",
  "you'll",
  "you're",
  "you've",
};

const Set<String> _boundaryWords = <String>{
  'a',
  'about',
  'after',
  'again',
  'all',
  'also',
  'am',
  'an',
  'and',
  'any',
  'are',
  'around',
  'as',
  'at',
  'be',
  'because',
  'before',
  'but',
  'by',
  'can',
  'could',
  'did',
  'do',
  'does',
  'for',
  'from',
  'had',
  'has',
  'have',
  'he',
  'her',
  'here',
  'him',
  'his',
  'how',
  'i',
  'if',
  'in',
  'is',
  'it',
  'its',
  'just',
  'like',
  'may',
  'me',
  'might',
  'more',
  'most',
  'must',
  'my',
  'need',
  'never',
  'no',
  'not',
  'now',
  'of',
  'often',
  'on',
  'only',
  'or',
  'our',
  'out',
  'over',
  'should',
  'so',
  'some',
  'sometimes',
  'still',
  'than',
  'that',
  'the',
  'their',
  'them',
  'then',
  'there',
  'these',
  'they',
  'this',
  'those',
  'through',
  'time',
  'to',
  'too',
  'under',
  'up',
  'us',
  'usually',
  'very',
  'want',
  'was',
  'way',
  'we',
  'were',
  'what',
  'when',
  'where',
  'which',
  'while',
  'who',
  'why',
  'will',
  'with',
  'without',
  'would',
  'yes',
  'yet',
  'you',
  'your',
};

class _Segmentation {
  const _Segmentation({required this.parts, required this.score});

  final List<String> parts;
  final int score;
}
