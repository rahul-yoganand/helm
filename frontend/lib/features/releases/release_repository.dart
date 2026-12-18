import '../../core/api_client.dart';
import 'release_model.dart';

/// Every call returns the project's releases as they are afterwards, or null when the
/// project doesn't use releases.
class ReleaseRepository {
  ReleaseRepository(this._api);

  final ApiClient _api;

  String _url(String project, [String rest = 'release']) =>
      '/api/v1/projects/${Uri.encodeComponent(project)}/$rest';

  ReleaseInfo? _parse(Map<String, dynamic>? data) {
    final release = data!['release'] as Map<String, dynamic>?;
    return release == null ? null : ReleaseInfo.fromJson(release);
  }

  Future<ReleaseInfo?> fetch(String project) async =>
      _parse((await _api.dio.get<Map<String, dynamic>>(_url(project))).data);

  Future<ReleaseInfo?> setTested(String project, String feature, {required bool tested}) async =>
      _parse((await _api.dio.put<Map<String, dynamic>>(
        _url(project, 'release/tested/${Uri.encodeComponent(feature)}'),
        data: {'tested': tested},
      ))
          .data);

  Future<ReleaseInfo?> setPlan(String project, String feature, String? version) async =>
      _parse((await _api.dio.put<Map<String, dynamic>>(
        _url(project, 'plan/${Uri.encodeComponent(feature)}'),
        data: {'version': version},
      ))
          .data);
}
