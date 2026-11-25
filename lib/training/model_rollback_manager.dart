import 'dart:io';
import 'dart:convert';

import '../neural/text_generator.dart';
import 'model_release_evaluator.dart';
import 'model_weights.dart';

/// C53: versioned stable/candidate checkpoints and explicit rollback.
/// Files are local to the caller-selected directory; no network/Git actions.
class ModelRollbackManager {
  const ModelRollbackManager({this.weights = const ModelWeights()});
  final ModelWeights weights;

  File stableFile(Directory directory) => File('${directory.path}/idrici_model_stable.json');
  File previousFile(Directory directory) => File('${directory.path}/idrici_model_previous.json');
  File candidateFile(Directory directory) => File('${directory.path}/idrici_model_candidate.json');

  Future<void> saveCandidate(Directory directory, TextGenerator candidate) async {
    await directory.create(recursive: true);
    await weights.saveGenerator(candidateFile(directory), candidate);
  }

  Future<void> promoteCandidate({required Directory directory,
      required TextGenerator stableModel, required TextGenerator candidate, required ModelReleaseEvaluation evaluation,
      required bool userApproved}) async {
    if (!userApproved) throw StateError('Stable model promotion requires explicit user approval.');
    if (!evaluation.accepted) throw StateError('Candidate failed the release evaluation gate.');
    if (evaluation.baselineFingerprint != ModelReleaseEvaluator.fingerprint(stableModel)) {
      throw StateError('Stable weights changed after evaluation; evaluate candidate again.');
    }
    if (evaluation.candidateFingerprint != ModelReleaseEvaluator.fingerprint(candidate)) {
      throw StateError('Candidate weights changed after evaluation; evaluate again before promotion.');
    }
    await directory.create(recursive: true);
    final stablePath = stableFile(directory);
    final previous = previousFile(directory);
    if (await stablePath.exists()) {
      final storedStable = await weights.load(stablePath); // verify checksum before backing it up
      if (jsonEncode(storedStable) != jsonEncode(stableModel.exportState())) {
        throw StateError('On-disk stable checkpoint differs from the evaluated stable model.');
      }
      final tempPrevious = File('${previous.path}.tmp');
      await stablePath.copy(tempPrevious.path);
      if (await previous.exists()) await previous.delete();
      await tempPrevious.rename(previous.path);
    }
    await weights.saveGenerator(stablePath, candidate);
  }

  Future<void> loadStable(Directory directory, TextGenerator target) async {
    final stable = stableFile(directory);
    if (!await stable.exists()) throw FileSystemException('No stable checkpoint exists.', stable.path);
    await weights.loadGenerator(stable, target);
  }

  Future<void> rollback({required Directory directory, required TextGenerator target,
      required bool userApproved}) async {
    if (!userApproved) throw StateError('Rollback requires explicit user approval.');
    final previous = previousFile(directory);
    if (!await previous.exists()) throw FileSystemException('No previous stable checkpoint exists.', previous.path);
    await weights.loadGenerator(previous, target);
    // Restore the stable file from the last known-good previous checkpoint;
    // retain that previous checkpoint as a recovery source if interrupted.
    final stable = stableFile(directory);
    final temp = File('${stable.path}.rollback.tmp');
    await previous.copy(temp.path);
    if (await stable.exists()) await stable.delete();
    await temp.rename(stable.path);
  }
}
