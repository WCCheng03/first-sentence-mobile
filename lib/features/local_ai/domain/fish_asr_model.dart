enum FishAsrModel {
  transcribe2Pro('transcribe-2-pro'),
  transcribe1Pro('transcribe-1-pro');

  const FishAsrModel(this.wire);

  final String wire;

  static FishAsrModel? tryParse(String? value) {
    final normalized = value?.trim();
    for (final model in values) {
      if (model.wire == normalized) {
        return model;
      }
    }
    return null;
  }
}
