import '../nasiyah/nasiyah_method_suggester.dart';
import 'method_directory.dart';
import 'method_entry.dart';

/// C27: استكشاف اقتراحات الكتالوج المعتمدة فقط؛ لا يولّد خوارزميات ولا يثبتها.
class MethodDiscoveryResult {
  const MethodDiscoveryResult({required this.gapId, required this.suggestions, required this.reason});
  final String gapId;
  final List<MethodEntry> suggestions;
  final String reason;
}

class MethodDiscovery {
  const MethodDiscovery({this.directory = const MethodDirectory()});
  final MethodDirectory directory;

  Future<MethodDiscoveryResult> discover({required String gapId, List<String> libraryMethodNames = const []}) async {
    if (gapId.trim().isEmpty) throw ArgumentError.value(gapId, 'gapId', 'لا يمكن أن يكون فارغاً');
    final existing = await directory.existing();
    final names = <String>{
      ...libraryMethodNames.map(normalizeMethodName),
      ...existing.map((e) => normalizeMethodName(e.name)),
    };
    final alreadyCovered = directory.builtInMethods.any((m) => m.solvesGapIds.contains(gapId));
    if (alreadyCovered) return MethodDiscoveryResult(gapId: gapId, suggestions: const [], reason: 'القدرة مغطاة بأسلوب منفّذ؛ لا اقتراح إضافي.');
    final candidates = directory.catalog[gapId] ?? const <MethodSuggestion>[];
    final selected = candidates.where((s) => s.hasAllRequiredFields &&
      !s.nameKeys.any(names.contains)).map(MethodEntry.fromSuggestion).toList(growable: false);
    return MethodDiscoveryResult(
      gapId: gapId,
      suggestions: List.unmodifiable(selected),
      reason: selected.isEmpty ? 'لا يوجد اقتراح موثّق غير مكرر في الكتالوج الحالي.' : 'اقتراحات استشارية من الكتالوج؛ لم تُنفّذ ولم تُثبّت.',
    );
  }
}
