import 'dart:typed_data';

/// C45: adapter to an existing image-analysis capability supplied by caller.
/// The app's current server image path is not replaced. No image is uploaded
/// here unless the caller explicitly grants network consent.
class VisionResult {
  const VisionResult({required this.available, this.description, this.source = 'unavailable'});
  final bool available;
  final String? description;
  final String source;
}

typedef ImageAnalysisCallback = Future<String?> Function(Uint8List imageBytes);

class VisionAdapter {
  const VisionAdapter({this.localAnalyzer, this.remoteAnalyzer});
  final ImageAnalysisCallback? localAnalyzer;
  final ImageAnalysisCallback? remoteAnalyzer;

  Future<VisionResult> analyze(Uint8List imageBytes, {required bool networkConsent}) async {
    if (imageBytes.isEmpty) throw ArgumentError('Image bytes are empty.');
    if (imageBytes.length > 8 * 1024 * 1024) throw ArgumentError('Image exceeds the 8 MiB safety limit.');
    final local = localAnalyzer;
    if (local != null) {
      final description = await local(imageBytes);
      if (description != null && description.trim().isNotEmpty) {
        return VisionResult(available: true, description: description.trim(), source: 'local');
      }
    }
    if (!networkConsent) {
      return const VisionResult(available: false, source: 'consent_required_or_no_local_model');
    }
    final remote = remoteAnalyzer;
    if (remote == null) return const VisionResult(available: false, source: 'no_analyzer_configured');
    final description = await remote(imageBytes);
    if (description == null || description.trim().isEmpty) {
      return const VisionResult(available: false, source: 'analysis_empty');
    }
    return VisionResult(available: true, description: description.trim(), source: 'consented_remote');
  }
}
