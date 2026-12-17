import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/content_codec.dart';
import '../domain/learning_models.dart';
import 'learning_content_sqlite_decoder.dart';
import 'learning_library_repository.dart';

/// One SQLite snapshot shipped inside the application package.
class BundledLearningResource {
  const BundledLearningResource({
    required this.assetPath,
    required this.packId,
    required this.title,
  });

  final String assetPath;
  final String packId;
  final String title;
}

/// The built-in resource batch.
///
/// The selection covers school and classic foundations plus the most common
/// Chinese and overseas exam vocabularies. Source databases come from
/// `WCCheng03/sqlite-lean` and are distributed under Apache-2.0.
const List<BundledLearningResource> bundledLearningResources = [
  BundledLearningResource(
    assetPath: 'assets/bundled_learning/pep_grade3_upper.db',
    packId: bundledPepGrade3UpperPackId,
    title: '人教版三年级起点三年级上',
  ),
  BundledLearningResource(
    assetPath: 'assets/bundled_learning/new_concept_1.db',
    packId: bundledNewConcept1PackId,
    title: '新概念英语第一册（新版）',
  ),
  BundledLearningResource(
    assetPath: 'assets/bundled_learning/gaokao_core_688.db',
    packId: bundledGaokaoCore688PackId,
    title: '高考历年真题核心高频688',
  ),
  BundledLearningResource(
    assetPath: 'assets/bundled_learning/cet4_high_frequency.db',
    packId: bundledCet4HighFrequencyPackId,
    title: '四级高频词汇2000',
  ),
  BundledLearningResource(
    assetPath: 'assets/bundled_learning/cet6_portable.db',
    packId: bundledCet6PortablePackId,
    title: '六级词汇便携版',
  ),
  BundledLearningResource(
    assetPath: 'assets/bundled_learning/ielts_true_vocabulary_5.db',
    packId: bundledIeltsTrueVocabulary5PackId,
    title: '雅思真词汇（第5版）',
  ),
  BundledLearningResource(
    assetPath: 'assets/bundled_learning/toefl_ibt_category.db',
    packId: bundledToeflIbtCategoryPackId,
    title: '新托福iBT词汇分类突破',
  ),
];

const bundledDistractorIndexAsset =
    'assets/bundled_learning/distractors-v1.json';

/// Installs bundled learning resources once without blocking advanced imports.
class BundledLearningResourcesService {
  BundledLearningResourcesService({
    required this.bundle,
    required this.library,
    required this.currentDatabaseSchemaVersion,
  });

  final AssetBundle bundle;
  final LearningLibraryRepository library;
  final int currentDatabaseSchemaVersion;

  Future<void> ensureInstalled() async {
    final existing = await library.listResourceMaterials();
    final occupiedIds = existing.map((material) => material.id).toSet();
    final dismissedIds = await library.dismissedBundledResourceIds();
    final missing = [
      for (final resource in bundledLearningResources)
        if (!occupiedIds.contains(resource.packId) &&
            !dismissedIds.contains(resource.packId))
          resource,
    ];
    if (missing.isEmpty) {
      if (!await library.hasBundledResourcesSeeded()) {
        await library.markBundledResourcesSeeded();
      }
      return;
    }

    final indexes = await _loadDistractorIndexes();
    final packs = <LearningPack>[];
    final distractorIndexesByPack = <String, List<List<int>>>{};
    for (final resource in missing) {
      final data = await bundle.load(resource.assetPath);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final index = indexes[resource.assetPath];
      if (index != null &&
          index['sha256'] == sha256.convert(bytes).toString()) {
        final rows = index['rows'];
        if (rows is List &&
            rows.every(
              (row) => row is List && row.every((item) => item is int),
            )) {
          distractorIndexesByPack[resource.packId] = [
            for (final row in rows) List<int>.from(row as List),
          ];
        }
      }
      final file = await decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: currentDatabaseSchemaVersion,
      );
      if (file.packs.length != 1) {
        throw StateError(
          'Bundled resource ${resource.assetPath} must contain one pack.',
        );
      }
      packs.add(_withStableId(file.packs.single, resource.packId));
    }

    await library.ensureBuiltinSamples(
      samplePacks: packs,
      distractorIndexesByPack: distractorIndexesByPack,
    );
    await library.markBundledResourcesSeeded();
  }

  Future<Map<String, Map<String, dynamic>>> _loadDistractorIndexes() async {
    try {
      final decoded = jsonDecode(
        await bundle.loadString(bundledDistractorIndexAsset),
      );
      if (decoded is Map<String, dynamic>) {
        return {
          for (final entry in decoded.entries)
            if (entry.value is Map<String, dynamic>)
              entry.key: entry.value as Map<String, dynamic>,
        };
      }
    } on FlutterError {
      // Older bundles can still generate their questions locally.
    } on FormatException {
      // A corrupt index falls back to regular question generation.
    }
    return const {};
  }

  /// Clears explicit deletions and reinstalls every missing bundled resource.
  Future<void> restoreDismissedResources() async {
    await library.clearBundledResourceDismissals();
    await ensureInstalled();
  }
}

LearningPack _withStableId(LearningPack source, String id) {
  final rewritten = LearningPack(
    id: id,
    version: source.version,
    title: source.title,
    description: source.description,
    language: source.language,
    words: source.words,
    source: source.source,
  );
  return LearningPack(
    id: rewritten.id,
    version: rewritten.version,
    title: rewritten.title,
    description: rewritten.description,
    language: rewritten.language,
    words: rewritten.words,
    source: rewritten.source,
    contentHash: computeContentHash(rewritten),
  );
}
