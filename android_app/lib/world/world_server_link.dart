import 'dart:async';

import '../chat_api.dart' show WorldFileDownload;

/// وصلة العالم بالخادم الدائم (world_server.py). مجرد دوال تُحقن من الشاشة الرئيسية
/// (ChatApi.worldServerState ... إلخ) كي لا يعتمد WorldController على ChatApi مباشرة،
/// وكي يمكن اختباره بوصلة وهمية.
///
/// مصدر الحقيقة: الخادم للساعة والرواتب ومهام المخبر والمنتجات؛ الهاتف يعرض ما جلبه
/// ويحفظ نسخاً محلية متحققاً منها، ولا يُسقط أي ملف محلي قديم.
class WorldServerLink {
  const WorldServerLink({
    required this.state,
    required this.salaries,
    required this.jobs,
    required this.library,
    required this.startJob,
    required this.jobAction,
    required this.upload,
    required this.download,
  });

  final Future<Map<String, dynamic>> Function() state;
  final Future<Map<String, dynamic>> Function() salaries;
  final Future<Map<String, dynamic>> Function() jobs;
  final Future<Map<String, dynamic>> Function(double since) library;
  final Future<Map<String, dynamic>> Function(String agentId, String key)
      startJob;
  final Future<Map<String, dynamic>> Function(String jobId, String action)
      jobAction;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> product)
      upload;
  final Future<WorldFileDownload> Function(String productId, String name)
      download;
}
