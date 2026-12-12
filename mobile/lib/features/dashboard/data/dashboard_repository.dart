import '../../../core/models/dashboard_summary.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/response_data.dart';

abstract interface class DashboardRepository {
  Future<DashboardSummary> fetchSummary({required String timezone});
}

class HttpDashboardRepository implements DashboardRepository {
  HttpDashboardRepository(this._api);

  final ApiClient _api;

  @override
  Future<DashboardSummary> fetchSummary({required String timezone}) async {
    final payload = await _api.get('/dashboard', query: {'timezone': timezone});
    return DashboardSummary.fromJson(responseData(payload));
  }
}
