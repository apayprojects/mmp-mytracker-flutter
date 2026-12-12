import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mytracker_sdk/mytracker_sdk.dart';
import 'package:path_provider/path_provider.dart';

export 'package:mytracker_sdk/mytracker_sdk.dart'
    show
        MyTrackerAttributionListener,
        MyTrackerConfig,
        MyTrackerGender,
        MyTrackerParams;

/// Initializes MyTracker after the MMP service approves an install.
class MmpMyTracker {
  MmpMyTracker({
    required this.sdkKey,
    required this.backendOrigin,
    this.backendHeaders,
  }) {
    if (backendOrigin.scheme != 'https' || backendOrigin.host.isEmpty) {
      throw ArgumentError.value(backendOrigin, 'backendOrigin', 'Use HTTPS');
    }
    if (sdkKey.trim().isEmpty) throw ArgumentError('SDK key is required');
  }

  factory MmpMyTracker.direct({
    required String sdkKey,
    required String apiKey,
  }) {
    if (apiKey.trim().isEmpty) {
      throw ArgumentError('MMP API key is required');
    }
    return MmpMyTracker(
      sdkKey: sdkKey,
      backendOrigin: Uri.https('mmp.earnok.site'),
      backendHeaders: () async => {'Authorization': 'Bearer ${apiKey.trim()}'},
    );
  }

  final String sdkKey;
  final Uri backendOrigin;
  final Future<Map<String, String>> Function()? backendHeaders;
  Future<bool>? _inFlight;
  bool _sdkInitialized = false;
  bool _approved = false;

  /// Whether tracking calls can be forwarded in the current process.
  bool get isTrackingEnabled => _approved && _sdkInitialized;

  /// Configure the native SDK before calling [initialize].
  MyTrackerConfig get trackerConfig => MyTracker.trackerConfig;

  MyTrackerParams get trackerParams => MyTracker.trackerParams;

  Future<bool> isDebugMode() => MyTracker.isDebugMode();

  Future<void> setDebugMode(bool enabled) async {
    await MyTracker.setDebugMode(enabled);
  }

  Future<void> trackEvent(String name, {Map<String, String>? params}) =>
      _forwardEvent(() => MyTracker.trackEvent(name, params));

  Future<void> trackInviteEvent({Map<String, String>? params}) =>
      _forwardEvent(() => MyTracker.trackInviteEvent(params));

  Future<void> trackLevelEvent(int level, {Map<String, String>? params}) =>
      _forwardEvent(() => MyTracker.trackLevelEvent(level, params));

  Future<void> trackLoginEvent(String userId,
          {String? vkConnectId, Map<String, String>? params}) =>
      _forwardEvent(
          () => MyTracker.trackLoginEvent(userId, vkConnectId, params));

  Future<void> trackRegistrationEvent(String userId,
          {String? vkConnectId, Map<String, String>? params}) =>
      _forwardEvent(
        () => MyTracker.trackRegistrationEvent(userId, vkConnectId, params),
      );

  Future<void> flush() => _forwardEvent(MyTracker.flush);

  Future<String?> getInstanceId() async =>
      isTrackingEnabled ? await MyTracker.getInstanceId() : null;

  Future<String?> handleDeeplink(String uri) async =>
      isTrackingEnabled ? await MyTracker.handleDeeplink(uri) : null;

  void setAttributionListener(MyTrackerAttributionListener? listener) {
    if (isTrackingEnabled) MyTracker.setAttributionListener(listener);
  }

  Future<void> _forwardEvent(Future<dynamic> Function() send) async {
    if (isTrackingEnabled) await send();
  }

  /// Returns the cached or newly finalized install decision.
  /// Transport failures throw and can be retried on a later call.
  Future<bool> initialize({String? installReferrerString}) =>
      _inFlight ??= _initialize(installReferrerString).then((approved) {
        _approved = approved;
        return approved;
      }).whenComplete(() => _inFlight = null);

  Future<bool> _initialize(String? installReferrerString) async {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    final file = File('${directory.path}/mmp_mytracker_install.json');
    final state = await file.exists()
        ? (jsonDecode(await file.readAsString()) as Map<String, dynamic>)
        : <String, dynamic>{'id': _newInstallId()};
    final id = state['id'] as String;
    state.putIfAbsent('installReferrerString', () => installReferrerString);
    final referrer = state['installReferrerString'] as String?;
    var decision = (state['decision'] ?? state['permission']) as bool?;
    if (decision == null) {
      await _save(file, state);
      decision = await _request('GET', id, installReferrerString: referrer);
      state['decision'] = decision;
      await _save(file, state);
    }

    if (!decision) return false;

    final previouslyInitialized = state['initialized'] == true;
    // Older cache files only saved a final decision after POST succeeded.
    final alreadyReported = state['reported'] == true ||
        (state['reported'] == null && previouslyInitialized &&
            state['decision'] == true);
    Object? startupError;
    StackTrace? startupStack;
    try {
      // Native SDK state belongs to the running process, never to the cache.
      await _initSdk();
    } catch (error, stack) {
      startupError = error;
      startupStack = stack;
    }

    if (!alreadyReported || (!previouslyInitialized && _sdkInitialized)) {
      state['decision'] = decision;
      state['initialized'] = _sdkInitialized;
      state['reported'] = false;
      await _save(file, state);
      try {
        final confirmed = await _request('POST', id,
            initialized: _sdkInitialized, installReferrerString: referrer);
        if (_sdkInitialized && !confirmed) {
          throw StateError('MMP did not confirm SDK initialization');
        }
        state['reported'] = true;
        await _save(file, state);
      } catch (_) {
        if (startupError == null) rethrow;
      }
    }
    if (startupError != null) {
      Error.throwWithStackTrace(startupError, startupStack!);
    }
    if (_sdkInitialized) {
      await _trackInstallOnce(file, state, id);
    }
    return true;
  }

  Future<void> _trackInstallOnce(
      File file, Map<String, dynamic> state, String id) async {
    if (state['installEventAttempted'] == true) return;
    // Reserve the event before the native call so an interrupted launch
    // cannot enqueue the same event again. The SDK owns upload retries.
    state['installEventAttempted'] = true;
    try {
      await _save(file, state);
      await MyTracker.trackEvent('install', {'mmp_install_id': id});
      await MyTracker.flush();
    } catch (_) {
      // Telemetry failure must not disable tracking for an approved install.
    }
  }

  Future<void> _initSdk() async {
    if (_sdkInitialized) return;
    await MyTracker.init(sdkKey);
    _sdkInitialized = true;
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
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      headers?.forEach((name, value) => request.headers.set(name, value));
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

/// Process-wide MyTracker integration for apps using one MMP credential.
abstract final class MmpTracker {
  static MmpMyTracker? _tracker;
  static (String, String)? _credentials;

  /// Checks the install decision and starts the SDK if allowed.
  /// Request failures propagate so the app can retry with the same keys.
  static Future<void> init({
    required String sdkKey,
    required String apiKey,
    String? installReferrerString,
  }) async {
    final credentials = (sdkKey, apiKey.trim());
    if (_credentials != null && _credentials != credentials) {
      throw StateError(
          'MmpTracker already uses different keys in this process');
    }
    final tracker = _tracker ??= MmpMyTracker.direct(
      sdkKey: credentials.$1,
      apiKey: credentials.$2,
    );
    _credentials = credentials;
    await tracker.initialize(installReferrerString: installReferrerString);
  }

  static bool get isTrackingEnabled => _tracker?.isTrackingEnabled ?? false;

  static MyTrackerConfig get trackerConfig => MyTracker.trackerConfig;
  static MyTrackerParams get trackerParams => MyTracker.trackerParams;

  static Future<bool> isDebugMode() => MyTracker.isDebugMode();

  static Future<void> setDebugMode(bool enabled) async {
    await MyTracker.setDebugMode(enabled);
  }

  static Future<void> trackEvent(String name,
      {Map<String, String>? params}) async {
    await _tracker?.trackEvent(name, params: params);
  }

  static Future<void> trackInviteEvent({Map<String, String>? params}) async {
    await _tracker?.trackInviteEvent(params: params);
  }

  static Future<void> trackLevelEvent(int level,
      {Map<String, String>? params}) async {
    await _tracker?.trackLevelEvent(level, params: params);
  }

  static Future<void> trackLoginEvent(String userId,
      {String? vkConnectId, Map<String, String>? params}) async {
    await _tracker?.trackLoginEvent(userId,
        vkConnectId: vkConnectId, params: params);
  }

  static Future<void> trackRegistrationEvent(String userId,
      {String? vkConnectId, Map<String, String>? params}) async {
    await _tracker?.trackRegistrationEvent(userId,
        vkConnectId: vkConnectId, params: params);
  }

  static Future<void> flush() async {
    await _tracker?.flush();
  }

  static Future<String?> getInstanceId() async =>
      await _tracker?.getInstanceId();

  static Future<String?> handleDeeplink(String uri) async =>
      await _tracker?.handleDeeplink(uri);

  static void setAttributionListener(MyTrackerAttributionListener? listener) {
    _tracker?.setAttributionListener(listener);
  }
}
