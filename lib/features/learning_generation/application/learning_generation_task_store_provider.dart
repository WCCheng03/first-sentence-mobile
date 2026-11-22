import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../local_ai/data/mimo_key_store.dart';
import '../background/learning_generation_task_store.dart';

final learningGenerationTaskStoreProvider =
    Provider<LearningGenerationTaskStore>((ref) {
      final secure = FlutterSecureValueStore();
      return EncryptedLearningGenerationTaskStore(
        files: FileLearningGenerationTaskFileStore(),
        cipher: AesGcmLearningGenerationTaskCipher(
          keys: SecureLearningGenerationTaskKeyStore(secure),
        ),
      );
    });
