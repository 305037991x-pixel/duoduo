import 'dart:math';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

String newId() {
  final r = Random.secure();
  final b = List.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 15) | 64;
  b[8] = (b[8] & 63) | 128;
  return [
    for (final i in [0, 4, 6, 8, 10])
      b
          .skip(i)
          .take(i == 0
              ? 4
              : i == 10
                  ? 6
                  : 2)
          .map((v) => v.toRadixString(16).padLeft(2, '0'))
          .join()
  ].join('-');
}

typedef Json = Map<String, dynamic>;

class GatewayClient {
  static const maxAnswerLength = 240;
  static const defaultUrl = 'https://43.142.245.139/duoduo-api';
  final Dio _dio;
  GatewayClient({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(minutes: 2),
                followRedirects: false));
  Future<Json> _request(String path, [Json? data]) async {
    final prefs = await SharedPreferences.getInstance();
    final base = (prefs.getString('gateway_url') ?? defaultUrl)
        .trim()
        .replaceFirst(RegExp(r'/+$'), '');
    final token = prefs.getString('gateway_token')?.trim() ?? '';
    final uri = Uri.tryParse(base);
    if (token.isEmpty ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('请先在设置中填写 HTTPS 网关地址和设备口令');
    }
    try {
      final res = await _dio.request<Json>('$base/api/v1/$path',
          data: data,
          options: Options(
              method: data == null ? 'GET' : 'POST',
              headers: {'Authorization': 'Bearer $token'},
              contentType: 'application/json'));
      final result = res.data!;
      if (result['rules_version'] is String &&
          prefs.getString('gateway_token')?.trim() == token) {
        await prefs.setString('active_rules_version', result['rules_version']);
      }
      return result;
    } on DioException catch (e) {
      final body = e.response?.data;
      throw FormatException(body is Map && body['error'] is String
          ? body['error']
          : '网关连接失败，请检查网络和地址');
    }
  }

  Future<Json> health() => _request('health');
  Future<Json> generate(Json request) => _request('quiz/generate', request);
  Future<Json> judge(Json request) {
    if ((request['user_answer'] as String? ?? '').length > maxAnswerLength) {
      throw const FormatException('长回答请在本机自评');
    }
    return _request('quiz/judge', request);
  }

  Future<Json> events(List<Json> events) =>
      _request('telemetry/events', {'events': events});
  Future<Json> delete(Json request) => _request('telemetry/delete', request);
  Future<Json> parsePages(String hash, List<Json> pages) {
    if (pages.isEmpty || pages.length > 10) {
      throw const FormatException('每次请选择 1–10 页');
    }
    return _request('pdf/parse-pages',
        {'material_hash': hash.substring(0, 16), 'pages': pages});
  }
}
