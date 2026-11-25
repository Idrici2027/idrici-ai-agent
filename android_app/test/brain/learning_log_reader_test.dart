import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/learning_log_reader.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

void main() {
  test('الأحداث تُشتق من الصفوف الفعلية بترتيب الأحدث أولاً وتُصفّى بالنوع', () {
    final db = BrainDatabase.openInMemory();
    addTearDown(db.close);

    var t = DateTime.utc(2026, 11, 1);
    DateTime clock() => t = t.add(const Duration(hours: 1));

    final knowledge = KnowledgeRepository(db.raw, clock: clock);
    final experiences = ExperienceRepository(db.raw, clock: clock);
    final skills = SkillRepository(db.raw, clock: clock);

    knowledge.create(title: 'معلومة', content: 'نص المعلومة');
    experiences.create(title: 'تجربة', content: 'نص التجربة');
    skills.create(name: 'مهارة', description: 'وصف', content: 'محتوى');

    final events = LearningLogReader.buildEvents(
      knowledge: knowledge.list(),
      experiences: experiences.list(),
      skills: skills.list(),
    );

    expect(events.map((e) => e.kind).toList(), [
      LearningEventKind.newSkill,
      LearningEventKind.experience,
      LearningEventKind.newInfo,
    ]);

    final onlyExperiences = LearningLogReader.filter(
      events,
      kind: LearningEventKind.experience,
    );
    expect(onlyExperiences, hasLength(1));
    expect(LearningLogReader.filter(events, query: 'مهارة'), hasLength(1));
  });
}
