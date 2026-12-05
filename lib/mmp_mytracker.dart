import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mytracker_sdk/mytracker_sdk.dart';
import 'package:path_provider/path_provider.dart';

/// Initializes MyTracker after the MMP service approves an install.
class MmpMyTracker {
  MmpMyTracker({
    required this.sdkKey,
    required this.backendOrigin,
    this.backendHeaders,
  })  : _appId = null,
        _appCheckToken = null {
    if (backendOrigin.scheme != 'https' || backendOrigin.host.isEmpty) {
      throw ArgumentError.value(backendOrigin, 'backendOrigin', 'Use HTTPS');
    }
    if (sdkKey.trim().isEmpty) throw ArgumentError('SDK key is required');
  }

  MmpMyTracker.direct({
    required this.sdkKey,
    required String appId,
    required Future<String?> Function() appCheckToken,
  })  : backendOrigin = Uri.https('mmp.earnok.site'),
        backendHeaders = null,
        _appId = appId,
        _appCheckToken = appCheckToken {
    if (!RegExp(r'^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$')
        .hasMatch(appId)) {
      throw ArgumentError.value(appId, 'appId', 'Use the MMP dashboard app ID');
    }
    if (sdkKey.trim().isEmpty) throw ArgumentError('SDK key is required');
  }

  final String sdkKey;
  final Uri backendOrigin;
  final Future<Map<String, String>> Function()? backendHeaders;
  final String? _appId;
  final Future<String?> Function()? _appCheckToken;
  String? _installToken;
  DateTime? _installTokenExpiry;

  Future<bool>? _inFlight;
  bool _sdkInitialized = false;

  /// Returns the cached or newly finalized install decision.
  /// Transport failures throw and can be retried on a later call.
  Future<bool> initialize({String? installReferrerString}) => _inFlight ??=
      _initialize(installReferrerString).whenComplete(() => _inFlight = null);

  Future<bool> _initialize(String? installReferrerString) async {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    final suffix = _appId == null ? '' : '_${_appId.toLowerCase()}';
    final file = File('${directory.path}/mmp_mytracker_install$suffix.json');
    final state = await file.exists()
        ? (jsonDecode(await file.readAsString()) as Map<String, dynamic>)
        : <String, dynamic>{'id': _newInstallId()};
    final id = state['id'] as String;
    final decision = state['decision'] as bool?;
    if (decision != null) {
      if (decision) await _initSdk();
      return decision;
    }

    state.putIfAbsent('installReferrerString', () => installReferrerString);
    final referrer = state['installReferrerString'] as String?;
    if (state['preview'] == null) {
      await _save(file, state);
      final allowed =
          await _request('GET', id, installReferrerString: referrer);
      state['preview'] = allowed;
      if (!allowed) state['initialized'] = false;
      await _save(file, state);
    }

    if (state['initialized'] == null) {
      var initialized = false;
      try {
        await _initSdk();
        initialized = true;
      } catch (_) {
        // Report the failed initialization attempt before returning a decision.
      }
      state['initialized'] = initialized;
      await _save(file, state);
    }

    final approved = await _request(
      'POST',
      id,
      initialized: state['initialized'] as bool,
      installReferrerString: referrer,
    );
    state['decision'] = state['preview'] == true && approved;
    await _save(file, state);
    return state['decision'] as bool;
  }

  Future<void> _initSdk() async {
    if (_sdkInitialized) return;
    await MyTracker.init(sdkKey);
    _sdkInitialized = true;
  }

  Future<String> _getInstallToken(HttpClient client, String installId) async {
    if (_installToken != null && _installTokenExpiry!.isAfter(DateTime.now())) {
      return _installToken!;
    }
    final attestation = await _appCheckToken!();
    if (attestation == null || attestation.isEmpty) {
      throw StateError('Firebase App Check did not return a token');
    }
    final uri = backendOrigin.resolve('/v1/mobile/session');
    final request = await client.postUrl(uri);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.headers.set('X-Firebase-AppCheck', attestation);
    request.write(jsonEncode({
      'app_id': _appId,
      'provider_install_id': installId,
    }));
    final response = await request.close().timeout(const Duration(seconds: 10));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('MMP session returned HTTP ${response.statusCode}',
          uri: uri);
    }
    final body = await utf8.decoder.bind(response).join().timeout(
          const Duration(seconds: 10),
        );
    final session = jsonDecode(body);
    if (session is! Map<String, dynamic> || session['token'] is! String) {
      throw const FormatException('Expected an MMP install token');
    }
    _installToken = session['token'] as String;
    _installTokenExpiry = DateTime.now().add(const Duration(minutes: 4));
    return _installToken!;
  }

  Future<bool> _request(String method, String id,
      {bool? initialized, String? installReferrerString}) async {
    final uri = backendOrigin.resolve('/v1/mytracker/init').replace(
          queryParameters: method == 'GET'
              ? {
                  'provider_install_id': id,
                  if (installReferrerString != null)
                    'installReferrerString': installReferrerString,
                }
              : null,
        );
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final headers = await backendHeaders?.call();
      final installToken =
          _appId == null ? null : await _getInstallToken(client, id);
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      headers?.forEach((name, value) => request.headers.set(name, value));
      if (installToken != null) {
        request.headers.set('X-MMP-Install-Token', installToken);
      }
      if (initialized != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode({
          'provider_install_id': id,
          'initialized': initialized,
          if (installReferrerString != null)
            'installReferrerString': installReferrerString,
        }));
      }
      final response =
          await request.close().timeout(const Duration(seconds: 10));
      if (response.statusCode != HttpStatus.ok) {
        if (response.statusCode == HttpStatus.unauthorized) {
          _installToken = null;
        }
        throw HttpException('MMP request returned HTTP ${response.statusCode}',
            uri: uri);
      }
      final body = await utf8.decoder.bind(response).join().timeout(
            const Duration(seconds: 10),
          );
      final decision = jsonDecode(body);
      if (decision is! bool)
        throw const FormatException('Expected a boolean MMP decision');
      return decision;
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _save(File file, Map<String, dynamic> state) async {
    final pending = File('${file.path}.tmp');
    await pending.writeAsString(jsonEncode(state), flush: true);
    await pending.rename(file.path);
  }

  static String _newInstallId() {
    final random = Random.secure();
    return base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
  }
}
