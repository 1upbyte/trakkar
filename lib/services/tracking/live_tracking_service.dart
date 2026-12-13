import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../models/battery_status.dart';
import '../credential_store.dart';
import '../traccar_api.dart';

/// Foreground viewer leases. Position collection and uploads remain native SDK work.
class LiveTrackingService {
  LiveTrackingService({
    required this.sessionCookie,
    required this.uniqueId,
    required this.endpoint,
    this.onBatterySavers,
    http.Client? client,
    CredentialStore? credentialStore,
    this.channel = const MethodChannel('trakkar/live_tracking'),
  }) : _client = client ?? http.Client(),
       _credentialStore = credentialStore ?? CredentialStore(),
       _viewId = List.generate(
         24,
         (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
       ).join();

  final String sessionCookie;
  final String uniqueId;
  final String endpoint;
  final ValueChanged<Map<int, BatterySaverReport>>? onBatterySavers;
  final http.Client _client;
  final CredentialStore _credentialStore;
  final MethodChannel channel;
  final String _viewId;
  Timer? _timer;
  Set<int> _devices = {};
  bool _visible = false;
  bool _disposed = false;
  bool _resetting = false;
  bool _busy = false;
  bool _renewAgain = false;
  Future<void>? _registering;
  int? _registeredDeviceId;
  String? _registeredPushToken;
  Future<String>? _installation;

  Future<String> _installationToken() =>
      _installation ??= _loadInstallationToken();

  Future<String> _loadInstallationToken() async {
    final saved = await _credentialStore.readInstallationToken(
      endpoint,
      uniqueId,
    );
    if (saved != null) return saved;
    final random = Random.secure();
    final token = base64Url
        .encode(List.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    await _credentialStore.saveInstallationToken(endpoint, uniqueId, token);
    return token;
  }

  /// Onboarding alone can replace another installation after confirmation.
  Future<void> claim({bool replace = false}) async {
    if (!enabled) return;
    final response = await _client
        .post(
          _uri('/v1/devices/claim'),
          headers: _headers,
          body: jsonEncode({
            'uniqueId': uniqueId,
            'installationToken': await _installationToken(),
            'replace': replace,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw TraccarApiException(
        response.statusCode == 409
            ? 'This username is already connected to another phone. '
                  'Go back and confirm using it on this phone.'
            : 'Could not connect this phone to live tracking. Please try again.',
        statusCode: response.statusCode,
      );
    }
  }

  bool get enabled => endpoint.isNotEmpty;

  Uri _uri(String path) {
    final base = Uri.parse(endpoint);
    if (base.scheme != 'https' || base.host.isEmpty) {
      throw const FormatException('Live tracking URL must use HTTPS');
    }
    return base.replace(
      path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}$path',
    );
  }

  Map<String, String> get _headers => {
    'X-Traccar-Session': sessionCookie,
    'Content-Type': 'application/json',
  };

  Future<void> register() {
    final pending = _registering;
    if (pending != null) return pending;
    final operation = _register();
    _registering = operation;
    return operation.whenComplete(() => _registering = null);
  }

  Future<void> _register() async {
    if (!enabled || _disposed || _resetting) return;
    try {
      final token = await channel
          .invokeMethod<String>('pushToken')
          .timeout(const Duration(seconds: 10));
      if (token == null || token.isEmpty || token == _registeredPushToken) {
        return;
      }
      final response = await _client
          .post(
            _uri('/v1/devices'),
            headers: _headers,
            body: jsonEncode({
              'uniqueId': uniqueId,
              'platform': defaultTargetPlatform == TargetPlatform.iOS
                  ? 'ios'
                  : 'android',
              'pushToken': token,
              'installationToken': await _installationToken(),
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200 || _disposed || _resetting) return;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      await channel.invokeMethod<void>('register', {
        'endpoint': endpoint,
        'deviceToken': data['deviceToken'],
      });
      _registeredDeviceId = data['deviceId'] as int;
      _registeredPushToken = token;
    } on Object {
      // Optional service failure must not interrupt ordinary SDK tracking.
      debugPrint('Live tracking registration unavailable.');
    }
  }

  void setDevices(Iterable<int> ids) {
    final next = ids.where((id) => id > 0).toSet();
    if (setEquals(next, _devices)) return;
    _devices = next;
    if (_visible) unawaited(_renew());
  }

  void setVisible(bool visible) {
    if (_disposed || !enabled || visible == _visible) return;
    _visible = visible;
    _timer?.cancel();
    _timer = null;
    if (visible) {
      // Startup can precede the initial Traccar device list. setDevices
      // requests the first view as soon as that list arrives.
      if (_devices.isNotEmpty) unawaited(_renew());
      _timer = Timer.periodic(
        const Duration(seconds: 15),
        (_) => unawaited(_renew()),
      );
    } else {
      unawaited(_release());
    }
  }

  void _readBatterySavers(http.Response response) {
    if (onBatterySavers == null) return;
    try {
      final body = jsonDecode(response.body);
      if (body is! Map || body['batterySavers'] is! Map) return;
      final statuses = body['batterySavers'] as Map;
      final reports = <int, BatterySaverReport>{};
      for (final id in _devices) {
        final status = statuses['$id'];
        if (status case {'enabled': bool enabled, 'observedAt': int time}
            when time > 0) {
          reports[id] = (enabled: enabled, observedAt: time);
        }
      }
      onBatterySavers!(reports);
    } on FormatException {
      // An older or malformed response must not block lease reconciliation.
    }
  }

  Future<void> _renew() async {
    if (!_visible || _disposed || _resetting) return;
    if (_busy) {
      _renewAgain = true;
      return;
    }
    _busy = true;
    try {
      // A viewer can fetch status even if local push registration stalls.
      final registration = register();
      _renewAgain = false;
      final response = await _client
          .put(
            _uri('/v1/views/$_viewId'),
            headers: _headers,
            body: jsonEncode({'deviceIds': _devices.toList()}),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200 || !_visible || _disposed || _resetting) {
        return;
      }
      if (!_renewAgain) _readBatterySavers(response);
      await registration;
      if (!_visible || _disposed || _resetting) return;
      // An open phone can recover a missed/delayed activation push by
      // reading its own authorized lease after the viewer lease exists.
      if ((defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS) &&
          _registeredDeviceId != null) {
        await channel.invokeMethod<void>('reconcile');
      }
    } on Object {
      debugPrint('Live tracking session renewal unavailable.');
    } finally {
      _busy = false;
      if (_renewAgain && _visible) unawaited(_renew());
      // A renewal already in flight can finish after the app goes into the background.
      if (!_visible && !_disposed) await _release();
    }
  }

  Future<void> _release() async {
    try {
      await _client
          .delete(_uri('/v1/views/$_viewId'), headers: _headers)
          .timeout(const Duration(seconds: 5));
    } on Object {
      // The server also expires the lease after 30 seconds without renewals.
    }
  }

  Future<void> unregister() async {
    _resetting = true;
    setVisible(false);
    if (_registeredDeviceId != null) {
      try {
        await _client
            .delete(
              _uri('/v1/devices'),
              headers: _headers,
              body: jsonEncode({
                'deviceId': _registeredDeviceId,
                'installationToken': await _installationToken(),
              }),
            )
            .timeout(const Duration(seconds: 5));
      } on Object {
        /* Locally clearing registration rejects later pushes. */
      }
    }
    _registeredPushToken = null;
    _registeredDeviceId = null;
    try {
      await channel.invokeMethod<void>('clear');
    } on Object {
      /* no native setup */
    }
  }

  void dispose() {
    _disposed = true;
    _visible = false;
    _timer?.cancel();
    // No DELETE is required for correctness: leases have a bounded lifetime.
    _client.close();
  }
}
