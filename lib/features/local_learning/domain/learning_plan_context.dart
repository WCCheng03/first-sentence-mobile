import 'learning_models.dart';

/// The current plan together with its selected resource-material metadata.
class LearningPlanContext {
  const LearningPlanContext({
    required this.plan,
    required this.materials,
    required this.hasValidMaterials,
  });

  final LearningPlan plan;
  final List<ResourceMaterialSummary> materials;
  final bool hasValidMaterials;
}
