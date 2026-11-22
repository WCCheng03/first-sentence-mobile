import 'package:flutter/material.dart';

import '../domain/enums.dart';
import '../theme.dart';

/// Chinese copy for the shared enums, plus the structural color mapping.
///
/// Copy follows one vocabulary across the whole flow so an action keeps its
/// name from button to result ("开始学习" -> "学习完成").

extension CardStateLabel on CardState {
  String get label => switch (this) {
    CardState.newCard => '新词',
    CardState.learning => '学习中',
    CardState.review => '复习中',
    CardState.relearning => '重学中',
    CardState.unknown => '未知状态',
  };
}

/// Which question a rating button answers.
///
/// A review card asks "did you recall it?" and a new word card asks "have you
/// got it?", so the same grade reads differently on each. `Easy` is not in
/// either scale — see [Rating].
enum RatingScale {
  /// Two grades: the learner has only just seen the word.
  newWord,

  /// Three grades: the learner had a chance to recall it first.
  review,
}

/// The grades a card of this kind offers.
List<Rating> ratingsFor(RatingScale scale) => switch (scale) {
  RatingScale.newWord => const [Rating.again, Rating.good],
  RatingScale.review => const [Rating.again, Rating.hard, Rating.good],
};

extension RatingLabel on Rating {
  /// Neutral record copy, used where a rating is displayed as data (history
  /// chips, word detail) rather than offered as a button.
  String get label => switch (this) {
    Rating.again => '忘记',
    Rating.hard => '模糊',
    Rating.good => '记得',
    Rating.unknown => '未知',
  };

  /// Button copy for the given card kind.
  String labelOn(RatingScale scale) => switch (this) {
    Rating.again => scale == RatingScale.newWord ? '没记住' : '忘记',
    Rating.hard => '模糊',
    Rating.good => scale == RatingScale.newWord ? '记住了' : '记得',
    Rating.unknown => '未知',
  };

  /// The smaller line under a button.
  String hintOn(RatingScale scale) => switch (this) {
    Rating.again => scale == RatingScale.newWord ? '没进脑子' : '完全想不起来',
    Rating.hard => '想起来很吃力',
    Rating.good => scale == RatingScale.newWord ? '看过就记住了' : '顺利想起来',
    Rating.unknown => '',
  };
}

/// Memory state color — encodes the real FSRS state, not decoration.
Color cardStateColor(CardState state, AppTokens tokens) => switch (state) {
  CardState.newCard => tokens.inkSoft,
  CardState.learning || CardState.relearning => tokens.amber,
  CardState.review => tokens.primary,
  CardState.unknown => tokens.inkSoft,
};

/// Rating color — mirrors the FSRS grading order from hard to easy.
Color ratingColor(Rating rating, AppTokens tokens) => switch (rating) {
  Rating.again => tokens.red,
  Rating.hard => tokens.amber,
  Rating.good => tokens.primary,
  Rating.unknown => tokens.inkSoft,
};
