export 'package:http/http.dart' hide get, post, put, delete, patch;

import 'dart:convert';
import 'package:http/http.dart' as original_http;
import 'package:http_certificate_pinning/http_certificate_pinning.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'auth_service.dart';

import 'dart:async';
import 'dart:io';

// SHA-256 fingerprints for api.ishinadwelly.com
final List<String> _allowedSHAFingerprints = [
  // Current active Cloudflare / Google Trust Services cert (Oct 19, 2026 - Jan 17, 2027)
  '0F D4 97 6A 3E 2A F6 EF C4 BF A5 4A 2E CE 39 02 77 79 EB 35 A1 22 7E 10 81 AC BF 29 2E 09 7F 1B',
  '0FD4976A3E2AF6EFC4BFA54A2ECE39027779EB35A1227E1081ACBF292E097F1B',
  // Previous certs
  '6A 74 C0 EC 8F 2A B5 8B 0E EF E2 4E 3F F2 28 C3 9D FC F5 6E C1 C3 CA 2C D7 FF 78 9B F2 27 F2 09',
  '6A74C0EC8F2AB58B0EEFE24E3FF228C39DFCF56EC1C3CA2CD7FF789BF227F209',
];

// Reusable secure client
final original_http.Client _secureClient = SecureHttpClient.build(
  _allowedSHAFingerprints,
);

// Fallback client using standard system CA validation
final original_http.Client _fallbackClient = original_http.Client();

String? _cachedAppCheckToken;
DateTime? _appCheckTokenExpiry;
Future<String?>? _inFlightAppCheckToken;

Future<String?> getCachedAppCheckToken() async {
  final now = DateTime.now();
  if (_cachedAppCheckToken != null &&
      _appCheckTokenExpiry != null &&
      now.isBefore(_appCheckTokenExpiry!)) {
    return _cachedAppCheckToken;
  }

  if (_inFlightAppCheckToken != null) {
    return _inFlightAppCheckToken;
  }

  _inFlightAppCheckToken = () async {
    try {
      final token = await FirebaseAppCheck.instance.getToken();
      if (token != null && token.isNotEmpty) {
        _cachedAppCheckToken = token;
        _appCheckTokenExpiry = DateTime.now().add(const Duration(minutes: 30));
        return token;
      }
    } catch (e) {
      if (_cachedAppCheckToken != null) {
        return _cachedAppCheckToken;
      }
      // Suppress spammy log if rate limited
    } finally {
      _inFlightAppCheckToken = null;
    }
    return _cachedAppCheckToken;
  }();

  return _inFlightAppCheckToken;
}

Future<original_http.Response> _executeWithRetry(
  Uri url,
  Future<original_http.Response> Function(original_http.Client client, Map<String, String>? headers) requestFn,
  Map<String, String>? originalHeaders,
) async {
  original_http.Response response;
  
  final enhancedHeaders = Map<String, String>.from(originalHeaders ?? {});
  
  try {
    // Append Firebase AppCheck token to all outbound requests from cache
    final appCheckToken = await getCachedAppCheckToken();
    if (appCheckToken != null && appCheckToken.isNotEmpty) {
      enhancedHeaders['X-Firebase-AppCheck'] = appCheckToken;
    }
  } catch (_) {}

  try {
    response = await requestFn(_secureClient, enhancedHeaders);
  } catch (e, stack) {
    print('[API ERROR] Request failed: ${url.toString()}');
    print('[API ERROR] Exception: $e');
    print('[API ERROR] Stack: $stack');
    final errorStr = e.toString().toLowerCase();

    // If certificate pinning fails or handshake error occurs, fallback to standard client with platform CA validation
    if (errorStr.contains('certificate') ||
        errorStr.contains('pinning') ||
        errorStr.contains('handshake') ||
        errorStr.contains('security_error') ||
        errorStr.contains('cert_mismatch')) {
      print('[API PINNING FALLBACK] Retrying ${url.toString()} with standard HTTPS client...');
      try {
        response = await requestFn(_fallbackClient, enhancedHeaders);
      } catch (fallbackError) {
        print('[API FALLBACK ERROR] $fallbackError');
        rethrow;
      }
    } else if (e is SocketException ||
        e is TimeoutException ||
        errorStr.contains('connection refused') ||
        errorStr.contains('clientexception') ||
        errorStr.contains('failed host lookup')) {
      // Automatically retry once for common network/connection hiccups (e.g. emulator waking up)
      print('[API RETRY] Retrying ${url.toString()} in 1s...');
      await Future.delayed(const Duration(milliseconds: 1000));
      try {
        response = await requestFn(_secureClient, enhancedHeaders);
      } catch (_) {
        response = await requestFn(_fallbackClient, enhancedHeaders);
      }
    } else {
      rethrow;
    }
  }

  final isAuthPath =
      url.path.endsWith('/auth/refresh') ||
      url.path.endsWith('/auth/logout') ||
      url.path.endsWith('/auth/login') ||
      url.path.endsWith('/auth/login/init') ||
      url.path.endsWith('/auth/register');

  if (response.statusCode == 401 && AuthService.token != null && !isAuthPath) {
    // Try to refresh token
    final success = await AuthService.refreshAuthToken();
    if (success && AuthService.token != null) {
      // Retry request with new token
      if (enhancedHeaders.containsKey('Authorization') ||
          enhancedHeaders.containsKey('authorization')) {
        enhancedHeaders.remove('Authorization');
        enhancedHeaders.remove('authorization');
        enhancedHeaders['Authorization'] = 'Bearer ${AuthService.token}';
      }
      try {
        response = await requestFn(_secureClient, enhancedHeaders);
      } catch (_) {
        response = await requestFn(_fallbackClient, enhancedHeaders);
      }
    }
  }
  return response;
}

Future<original_http.Response> get(
  Uri url, {
  Map<String, String>? headers,
}) async {
  return _executeWithRetry(
    url,
    (client, h) => client.get(url, headers: h),
    headers,
  );
}

Future<original_http.Response> post(
  Uri url, {
  Map<String, String>? headers,
  Object? body,
  Encoding? encoding,
}) async {
  return _executeWithRetry(
    url,
    (client, h) => client.post(url, headers: h, body: body, encoding: encoding),
    headers,
  );
}

Future<original_http.Response> put(
  Uri url, {
  Map<String, String>? headers,
  Object? body,
  Encoding? encoding,
}) async {
  return _executeWithRetry(
    url,
    (client, h) => client.put(url, headers: h, body: body, encoding: encoding),
    headers,
  );
}

Future<original_http.Response> delete(
  Uri url, {
  Map<String, String>? headers,
  Object? body,
  Encoding? encoding,
}) async {
  return _executeWithRetry(
    url,
    (client, h) => client.delete(url, headers: h, body: body, encoding: encoding),
    headers,
  );
}

Future<original_http.Response> patch(
  Uri url, {
  Map<String, String>? headers,
  Object? body,
  Encoding? encoding,
}) async {
  return _executeWithRetry(
    url,
    (client, h) => client.patch(url, headers: h, body: body, encoding: encoding),
    headers,
  );
}
