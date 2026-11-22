import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_knowledge.dart';
import 'package:idrici_ai/brain/knowledge_reader.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';

void main() {
  test('الثقة وتاريخ المصدر يُقرآن من metadata.extraction', () {
    final db = BrainDatabase.openInMemory();
    addTearDown(db.close);
    final repo = KnowledgeRepository(db.raw);

    final a = repo.create(title: 'يدوي', content: 'محتوى');
    final b = repo.create(
      title: 'مستخلص',
      content: 'محتوى آخر',
      source: KnowledgeSource.extracted,
      metadata: {
        'extraction': {'confidence': 0.8, 'sourceDate': '2026-11-01'},
      },
    );

    expect(KnowledgeReader.confidenceOf(a), isNull);
    expect(KnowledgeReader.sourceDateOf(a), isNull);
    expect(KnowledgeReader.confidenceOf(b), 0.8);
    expect(KnowledgeReader.sourceDateOf(b), '2026-11-01');
  });
}
