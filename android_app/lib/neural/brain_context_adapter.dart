import '../brain/brain_disable.dart';
import '../brain/experience_reader.dart';
import '../brain/memory_reader.dart';
import '../brain/skill_reader.dart';

class BrainContextSnapshot {
  const BrainContextSnapshot(this.textEntries);
  final List<String> textEntries;
}

/// C39: read-only adapter over the existing local Brain readers.
/// Nothing is read unless the caller explicitly grants per-call consent.
class BrainContextAdapter {
  const BrainContextAdapter({required this.memories, required this.experiences, required this.skills});
  final MemoryReader memories;
  final ExperienceReader experiences;
  final SkillReader skills;

  Future<BrainContextSnapshot> collect({required bool consent, bool brainEnabled = true}) async {
    if (!consent || !brainEnabled) return const BrainContextSnapshot([]);
    final out = <String>[];
    final memoryRows = await memories.loadManageable(limit: 30);
    for (final item in memoryRows.items) {
      if (!item.isDisabled && item.content.trim().isNotEmpty) out.add('Memory: ${item.content}');
    }
    final experienceRows = await experiences.loadRecent(limit: 20);
    for (final item in experienceRows.items) {
      if (!item.experience.isDisabled && item.experience.content.trim().isNotEmpty) {
        out.add('Experience: ${item.experience.title} — ${item.experience.content} — ${item.experience.outcome}');
      }
    }
    final skillRows = await skills.loadAll(limit: 30);
    for (final item in skillRows.items) {
      final skill = item.view.skill;
      if (!skill.isDisabled && skill.status.dbValue == 'active' &&
          skill.content.trim().isNotEmpty) out.add('Skill: ${skill.name} — ${skill.content}');
    }
    return BrainContextSnapshot(List.unmodifiable(out));
  }
}
