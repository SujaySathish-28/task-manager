import '../../../core/models/assistant_profile.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/response_data.dart';

abstract interface class AssistantRepository {
  Future<AssistantProfile> fetchProfile();
  Future<AssistantProfile> updateProfile(Map<String, dynamic> changes);
}

class HttpAssistantRepository implements AssistantRepository {
  HttpAssistantRepository(this._api);

  final ApiClient _api;

  @override
  Future<AssistantProfile> fetchProfile() async {
    final payload = await _api.get('/assistant/profile');
    return _profileFrom(payload);
  }

  @override
  Future<AssistantProfile> updateProfile(Map<String, dynamic> changes) async {
    final payload = await _api.patch('/assistant/profile', body: changes);
    return _profileFrom(payload);
  }

  AssistantProfile _profileFrom(Map<String, dynamic> payload) {
    final profileJson = responseData(payload)['profile'];
    if (profileJson is! Map) {
      throw const FormatException('Assistant profile was missing.');
    }
    return AssistantProfile.fromJson(Map<String, dynamic>.from(profileJson));
  }
}
