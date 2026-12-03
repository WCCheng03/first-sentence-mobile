enum TtsProviderKind { mimo, fish }

enum FishTtsModel {
  s3Pro(wireId: 's3-pro', label: 'S3 Pro', isFree: false, isLegacy: false),
  s3ProFree(
    wireId: 's3-pro-free',
    label: 'S3 Pro Free',
    isFree: true,
    isLegacy: false,
  ),
  s21Pro(wireId: 's2.1-pro', label: 'S2.1 Pro', isFree: false, isLegacy: true),
  s21ProFree(
    wireId: 's2.1-pro-free',
    label: 'S2.1 Pro Free',
    isFree: true,
    isLegacy: true,
  ),
  s2Pro(wireId: 's2-pro', label: 'S2 Pro', isFree: false, isLegacy: true),
  drama3(wireId: 'drama-3', label: 'Drama 3', isFree: false, isLegacy: true);

  const FishTtsModel({
    required this.wireId,
    required this.label,
    required this.isFree,
    required this.isLegacy,
  });

  final String wireId;
  final String label;
  final bool isFree;
  final bool isLegacy;

  static FishTtsModel? tryParse(String? value) {
    final normalized = value?.trim();
    if (normalized == null || normalized.isEmpty) {
      return null;
    }
    for (final model in values) {
      if (model.wireId == normalized) {
        return model;
      }
    }
    return null;
  }
}

class TtsExecutionContext {
  const TtsExecutionContext.mimo()
    : this._(
        provider: TtsProviderKind.mimo,
        fishModel: null,
        fishReferenceId: null,
      );

  const TtsExecutionContext.fish({
    required FishTtsModel model,
    required String referenceId,
  }) : this._(
         provider: TtsProviderKind.fish,
         fishModel: model,
         fishReferenceId: referenceId,
       );

  const TtsExecutionContext._({
    required this.provider,
    required this.fishModel,
    required this.fishReferenceId,
  });

  final TtsProviderKind provider;
  final FishTtsModel? fishModel;
  final String? fishReferenceId;

  /// Reads a persisted session context. An explicit Fish provider remains Fish
  /// even when its model or reference ID is incomplete, so the gateway can
  /// report a Fish configuration error instead of silently using MiMo.
  static TtsExecutionContext fromStored({
    required String? provider,
    required String? fishModel,
    required String? fishReferenceId,
  }) {
    if (provider?.trim() != TtsProviderKind.fish.name) {
      return const TtsExecutionContext.mimo();
    }
    final referenceId = fishReferenceId?.trim();
    return TtsExecutionContext._(
      provider: TtsProviderKind.fish,
      fishModel: FishTtsModel.tryParse(fishModel),
      fishReferenceId: referenceId == null || referenceId.isEmpty
          ? null
          : referenceId,
    );
  }
}

class FishTtsSettings {
  const FishTtsSettings({required this.referenceId, required this.model});

  final String referenceId;
  final FishTtsModel model;
}
