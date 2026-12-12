Map<String, dynamic> responseData(Map<String, dynamic> payload) {
  final data = payload['data'];
  if (data is Map<String, dynamic>) return data;
  if (data is Map) return Map<String, dynamic>.from(data);
  return const {};
}
