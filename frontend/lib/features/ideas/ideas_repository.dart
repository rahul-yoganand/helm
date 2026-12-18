import '../../core/api_client.dart';
import 'ideas_model.dart';

class IdeasRepository {
  IdeasRepository(this._api);

  final ApiClient _api;

  Future<IdeasInfo> fetchIdeas() async {
    final r = await _api.dio.get<Map<String, dynamic>>('/api/v1/features');
    return IdeasInfo.fromJson(r.data!);
  }

  /// Returns the stored tick date, or null when cleared.
  Future<String?> setTested(Idea idea, {required bool tested}) async {
    final r = await _api.dio.put<Map<String, dynamic>>(
      '/api/v1/projects/${Uri.encodeComponent(idea.project)}'
      '/features/${Uri.encodeComponent(idea.id)}/tested',
      data: {'tested': tested},
    );
    return r.data!['tested_on'] as String?;
  }
}
