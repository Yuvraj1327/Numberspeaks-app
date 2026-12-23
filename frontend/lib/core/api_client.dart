import 'package:dio/dio.dart';
import 'package:http_parser/http_parser.dart';

import 'api_exception.dart';
import 'app_config.dart';

/// Supplies an access token that is valid right now (refreshing it when it
/// has expired), or null when nobody is logged in. [rejectedToken] is the
/// token the backend just refused with a 401. Throws [ApiException]
/// (`unauthorized` = the session is genuinely over, `network` = could not
/// check right now).
typedef AccessTokenProvider = Future<String?> Function({String? rejectedToken});

/// Thin wrapper around Dio that talks to the Numberspeaks FastAPI backend.
///
/// Every method here maps whatever Dio/the server returns into a single
/// [ApiException], so nothing above this layer (repositories, screens) ever
/// has to know about Dio, HTTP status codes, or raw exception text. This is
/// the ONLY place HTTP calls to the backend are made.
class ApiClient {
  ApiClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: '${AppConfig.apiBaseUrl}/api/v1',
                connectTimeout: AppConfig.apiConnectTimeout,
                receiveTimeout: AppConfig.apiReceiveTimeout,
              ),
            );

  final Dio _dio;

  AccessTokenProvider? _tokenProvider;
  void Function()? _onSessionExpired;
  bool _interceptorInstalled = false;

  /// Marks a request the backend already refused once, so a second 401 is
  /// final instead of looping.
  static const _retriedKey = 'numberspeaks_auth_retried';
  static const _sentTokenKey = 'numberspeaks_auth_sent_token';

  /// Wires authentication so the LATEST valid token is attached to every
  /// request, instead of one token copied into the headers at login time
  /// (which silently goes stale when Supabase rotates/expires it):
  ///
  ///  * before each request, [provider] is asked for a currently valid token
  ///    (it refreshes an expired one first, sharing a single refresh between
  ///    concurrent requests);
  ///  * if the backend still answers 401, the token is refreshed once and the
  ///    request is replayed once;
  ///  * only if that fails too — the refresh token is rejected, or the fresh
  ///    token is refused — [onSessionExpired] fires so the app can send the
  ///    user to Login. Network failures never trigger it.
  void configureAuth({required AccessTokenProvider provider, void Function()? onSessionExpired}) {
    _tokenProvider = provider;
    _onSessionExpired = onSessionExpired;
    if (_interceptorInstalled) return;
    _interceptorInstalled = true;
    _dio.interceptors.add(
      InterceptorsWrapper(onRequest: _attachToken, onError: _retryOnceAfter401),
    );
  }

  Future<void> _attachToken(RequestOptions options, RequestInterceptorHandler handler) async {
    final provider = _tokenProvider;
    // A replay already carries the token we just refreshed for it.
    if (provider == null || options.extra[_retriedKey] == true) return handler.next(options);
    try {
      final token = await provider();
      if (token == null) {
        options.headers.remove('Authorization');
      } else {
        options.headers['Authorization'] = 'Bearer $token';
        options.extra[_sentTokenKey] = token;
      }
      handler.next(options);
    } on ApiException catch (e) {
      if (e.kind == ApiErrorKind.unauthorized) _onSessionExpired?.call();
      handler.reject(DioException(requestOptions: options, error: e, type: DioExceptionType.unknown));
    }
  }

  Future<void> _retryOnceAfter401(DioException error, ErrorInterceptorHandler handler) async {
    final provider = _tokenProvider;
    final request = error.requestOptions;
    final sentToken = request.extra[_sentTokenKey] as String?;
    if (provider == null || error.response?.statusCode != 401 || sentToken == null) {
      return handler.next(error);
    }
    if (request.extra[_retriedKey] == true) {
      // A freshly refreshed token was refused as well: the session is
      // genuinely invalid (revoked / user removed), not merely stale.
      _onSessionExpired?.call();
      return handler.next(error);
    }

    try {
      final fresh = await provider(rejectedToken: sentToken);
      if (fresh == null) return handler.next(error);

      final data = request.data;
      final retry = request.copyWith(
        // A FormData body can only be streamed once — send a copy.
        data: data is FormData ? data.clone() : data,
        headers: {...request.headers, 'Authorization': 'Bearer $fresh'},
        extra: {...request.extra, _retriedKey: true, _sentTokenKey: fresh},
      );
      handler.resolve(await _dio.fetch<dynamic>(retry));
    } on DioException catch (e) {
      handler.next(e);
    } on ApiException catch (e) {
      if (e.kind == ApiErrorKind.unauthorized) _onSessionExpired?.call();
      handler.next(e.kind == ApiErrorKind.unauthorized
          ? error
          : DioException(requestOptions: request, error: e, type: DioExceptionType.unknown));
    }
  }

  /// Bearer token of the logged-in admin, set by AuthRepository. The backend
  /// verifies it with Supabase on every request and derives *whose data this
  /// is* from it alone — this app never sends an owner id of any kind.
  void setAuthToken(String? token) {
    if (token == null) {
      _dio.options.headers.remove('Authorization');
    } else {
      _dio.options.headers['Authorization'] = 'Bearer $token';
    }
  }

  Future<Map<String, dynamic>> get(String path, {Map<String, dynamic>? query}) async {
    try {
      final response = await _dio.get<dynamic>(path, queryParameters: query);
      return _asMap(response.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<List<dynamic>> getList(String path, {Map<String, dynamic>? query}) async {
    try {
      final response = await _dio.get<dynamic>(path, queryParameters: query);
      final data = response.data;
      if (data is List) return data;
      throw const ApiException(
        kind: ApiErrorKind.unknown,
        message: 'Unexpected response shape from server.',
      );
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, dynamic>? body,
    Duration? receiveTimeout,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        path,
        data: body,
        options: receiveTimeout == null ? null : Options(receiveTimeout: receiveTimeout),
      );
      return _asMap(response.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> patch(String path, {required Map<String, dynamic> body}) async {
    try {
      final response = await _dio.patch<dynamic>(path, data: body);
      return _asMap(response.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> put(String path, {required Map<String, dynamic> body}) async {
    try {
      final response = await _dio.put<dynamic>(path, data: body);
      return _asMap(response.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  /// DELETE that returns no body (the backend answers 204).
  Future<void> delete(String path) async {
    try {
      await _dio.delete<dynamic>(path);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  /// Multipart PDF upload with progress reporting.
  Future<Map<String, dynamic>> uploadPdf(
    String path, {
    required List<int> fileBytes,
    required String fileName,
    Map<String, String>? fields,
    void Function(double progress)? onProgress,
  }) async {
    try {
      final formData = FormData.fromMap({
        ...?fields,
        'file': MultipartFile.fromBytes(
          fileBytes,
          filename: fileName,
          contentType: MediaType('application', 'pdf'),
        ),
      });

      final response = await _dio.post<dynamic>(
        path,
        data: formData,
        options: Options(
          sendTimeout: AppConfig.apiUploadTimeout,
          receiveTimeout: AppConfig.apiUploadTimeout,
        ),
        onSendProgress: (sent, total) {
          if (onProgress != null && total > 0) {
            onProgress(sent / total);
          }
        },
      );
      return _asMap(response.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  /// POST that returns raw bytes plus the response headers (a generated PDF and its export details).
  Future<({List<int> bytes, Map<String, String> headers})> postForBytes(String path) async {
    try {
      final response = await _dio.post<List<int>>(
        path,
        options: Options(responseType: ResponseType.bytes, receiveTimeout: AppConfig.apiUploadTimeout),
      );
      return (
        bytes: response.data ?? const <int>[],
        headers: {for (final e in response.headers.map.entries) e.key.toLowerCase(): e.value.join(',')},
      );
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  /// GET that returns raw bytes (CSV / JSON backup downloads).
  Future<List<int>> getBytes(String path) async {
    try {
      final response = await _dio.get<List<int>>(
        path,
        options: Options(responseType: ResponseType.bytes, receiveTimeout: AppConfig.apiUploadTimeout),
      );
      return response.data ?? const [];
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Map<String, dynamic> _asMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    throw const ApiException(
      kind: ApiErrorKind.unknown,
      message: 'Unexpected response shape from server.',
    );
  }

  ApiException _mapError(DioException e) {
    // Raised by our own auth interceptor (e.g. the token could not be
    // refreshed because the device is offline).
    final inner = e.error;
    if (inner is ApiException) return inner;

    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return const ApiException(
          kind: ApiErrorKind.timeout,
          message: 'The request timed out.',
        );
      case DioExceptionType.connectionError:
        return const ApiException(
          kind: ApiErrorKind.network,
          message: 'Could not connect to the server.',
        );
      case DioExceptionType.badCertificate:
        return const ApiException(
          kind: ApiErrorKind.network,
          message: 'Could not securely connect to the server.',
        );
      case DioExceptionType.cancel:
        return const ApiException(
          kind: ApiErrorKind.unknown,
          message: 'The request was cancelled.',
        );
      case DioExceptionType.badResponse:
        return _mapStatusError(e);
      case DioExceptionType.unknown:
        return ApiException(
          kind: ApiErrorKind.network,
          message: e.message ?? 'Could not reach the server.',
        );
    }
  }

  ApiException _mapStatusError(DioException e) {
    final statusCode = e.response?.statusCode;
    final detail = _extractDetail(e.response?.data);

    ApiErrorKind kind;
    switch (statusCode) {
      case 400:
      case 422:
        kind = ApiErrorKind.validation;
        break;
      case 401:
      case 403:
        kind = ApiErrorKind.unauthorized;
        break;
      case 404:
        kind = ApiErrorKind.notFound;
        break;
      case 409:
        kind = ApiErrorKind.conflict;
        break;
      case 501:
        kind = ApiErrorKind.notConfigured;
        break;
      default:
        if (statusCode != null && statusCode >= 500) {
          kind = ApiErrorKind.server;
        } else {
          kind = ApiErrorKind.unknown;
        }
    }

    return ApiException(
      kind: kind,
      message: detail,
      statusCode: statusCode,
      errorCode: e.response?.headers.value('x-error-code'),
    );
  }

  /// The backend uses two different error-body shapes depending on where
  /// the error is raised (see app/main.py):
  ///   1. Most endpoint code raises `HTTPException(detail=...)`, which
  ///      FastAPI serializes as `{"detail": "..."}` (or, for FastAPI's own
  ///      request-parsing errors, `{"detail": [{"msg": ..., ...}, ...]}`).
  ///   2. app/main.py's global handlers for `RequestValidationError` and
  ///      any unhandled `Exception` instead return
  ///      `{"success": false, "error": "...", "details": [...]}` (no
  ///      `detail` key at all).
  /// Both are handled here so a screen always gets a real message instead
  /// of silently falling back to a generic one.
  String _extractDetail(dynamic responseData) {
    if (responseData is! Map) return '';

    if (responseData['detail'] != null) {
      final detail = responseData['detail'];
      if (detail is String) return detail;
      if (detail is List) {
        return detail
            .map((e) => e is Map && e['msg'] != null ? e['msg'].toString() : e.toString())
            .join(' ');
      }
      return detail.toString();
    }

    if (responseData['error'] != null) {
      final parts = <String>[responseData['error'].toString()];
      final details = responseData['details'];
      if (details is List) {
        parts.addAll(
          details.map((e) => e is Map && e['msg'] != null ? e['msg'].toString() : e.toString()),
        );
      }
      return parts.join(' ');
    }

    return '';
  }
}
