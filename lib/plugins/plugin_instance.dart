/*
 *     Copyright (C) 2026 NathStudio
 *
 *     NathPlayer is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     This program is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:nathplayer/plugins/plugin_manifest.dart';
import 'package:nathplayer/plugins/plugin_network.dart';
import 'package:nathplayer/plugins/plugin_package.dart';
import 'package:nathplayer/plugins/plugin_worker.dart';

/// Where a plugin's private key/value data lives. The app implements this on
/// top of its database and enforces the quota there.
abstract interface class PluginStorage {
  Future<String?> get(String pluginId, String key);
  Future<void> set(String pluginId, String key, String value);
  Future<void> remove(String pluginId, String key);
}

/// Maps each callable function to the capability it needs.
const Map<String, String> _functionCapability = {
  'search': 'search',
  'suggest': 'suggest',
  'getStream': 'stream',
  'getLyrics': 'lyrics',
};

/// Limits applied to every running plugin.
class PluginRuntimeLimits {
  const PluginRuntimeLimits._();

  static const Duration startTimeout = Duration(seconds: 10);
  static const Duration callTimeout = Duration(seconds: 30);
  static const int maxPendingCalls = 4;
  static const int maxLogMessages = 200;
}

/// One running plugin: its sandbox plus the app-side policy around it.
class PluginInstance {
  PluginInstance({
    required this.package,
    required this.bootstrapSource,
    required this.storage,
    required this.log,
    PluginHttp? http,
  }) : _http = http ?? PluginHttp(package.manifest);

  final PluginPackage package;
  final String bootstrapSource;
  final PluginStorage storage;
  final void Function(String pluginId, String level, String message) log;
  final PluginHttp _http;

  PluginManifest get manifest => package.manifest;

  Isolate? _isolate;
  SendPort? _worker;
  ReceivePort? _fromWorker;
  final Map<int, Completer<String>> _calls = {};
  int _nextCallId = 1;
  int _logCount = 0;
  bool _disposed = false;

  /// Set when the plugin timed out or crashed; the app stops using it until
  /// it is restarted, so one bad plugin cannot slow everything down.
  bool quarantined = false;

  /// Starts the sandbox and loads the plugin code.
  Future<void> start() async {
    if (_isolate != null) return;
    final fromWorker = ReceivePort();
    _fromWorker = fromWorker;
    final ready = Completer<void>();
    final workerPort = Completer<SendPort>();

    fromWorker.listen((dynamic message) {
      if (message is SendPort) {
        workerPort.complete(message);
        return;
      }
      final m = message as Map;
      switch (m['t']) {
        case 'ready':
          if (!ready.isCompleted) ready.complete();
        case 'initError':
          if (!ready.isCompleted) {
            ready.completeError(PluginException('Plugin failed to load.'));
          }
        case 'workerError':
          _failCall(m['callId'], 'Plugin error.');
        case 'js':
          unawaited(_onJsMessage(m['data'] as String));
      }
    });

    _isolate = await Isolate.spawn(
      pluginWorkerMain,
      fromWorker.sendPort,
      errorsAreFatal: true,
      debugName: 'plugin:${manifest.id}',
    );
    _worker = await workerPort.future.timeout(
      PluginRuntimeLimits.startTimeout,
    );
    _worker!.send({
      't': 'init',
      'bootstrap': bootstrapSource,
      'script': package.script,
    });
    try {
      await ready.future.timeout(PluginRuntimeLimits.startTimeout);
    } catch (_) {
      _kill();
      rethrow;
    }
  }

  /// Calls [function] in the plugin and returns the decoded JSON result.
  Future<Object?> call(
    String function,
    List<Object?> args, {
    Duration timeout = PluginRuntimeLimits.callTimeout,
  }) async {
    final capability = _functionCapability[function];
    if (capability == null || !manifest.capabilities.contains(capability)) {
      throw PluginException('Plugin does not declare "$function".');
    }
    if (quarantined || _disposed) {
      throw const PluginException('Plugin is not running.');
    }
    if (_calls.length >= PluginRuntimeLimits.maxPendingCalls) {
      throw const PluginException('Plugin is busy.');
    }
    await start();

    final id = _nextCallId++;
    final completer = Completer<String>();
    _calls[id] = completer;
    _worker!.send({
      't': 'call',
      'callId': id,
      'fn': function,
      'args': jsonEncode(args),
    });

    try {
      final raw = await completer.future.timeout(timeout);
      return jsonDecode(raw);
    } on TimeoutException {
      // A plugin that does not answer in time is stopped, not waited for.
      quarantined = true;
      _kill();
      throw const PluginException('Plugin took too long and was stopped.');
    } finally {
      _calls.remove(id);
    }
  }

  void _failCall(Object? callId, String message) {
    final completer = _calls[callId];
    if (completer != null && !completer.isCompleted) {
      completer.completeError(PluginException(message));
    }
  }

  Future<void> _onJsMessage(String data) async {
    final Map m;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map) return;
      m = decoded;
    } catch (_) {
      return;
    }

    switch (m['t']) {
      case 'done':
        final completer = _calls[m['callId']];
        if (completer == null || completer.isCompleted) return;
        if (m['ok'] == true && m['value'] is String) {
          completer.complete(m['value'] as String);
        } else {
          completer.completeError(
            PluginException(_safeMessage(m['error']) ?? 'Plugin error.'),
          );
        }
      case 'log':
        if (_logCount++ < PluginRuntimeLimits.maxLogMessages) {
          log(
            manifest.id,
            _safeMessage(m['level']) ?? 'info',
            _safeMessage(m['message']) ?? '',
          );
        }
      case 'req':
        await _answerRequest(m);
    }
  }

  Future<void> _answerRequest(Map m) async {
    final id = m['id'];
    if (id is! int) return;
    Object? value;
    String? error;
    try {
      value = await _runRequest(
        m['kind'] as String? ?? '',
        (m['payload'] as Map?) ?? const {},
      );
    } on PluginException catch (e) {
      error = e.message;
    } catch (_) {
      // Never leak internal details (paths, addresses) to the plugin.
      error = 'Request failed.';
    }
    if (_disposed || quarantined) return;
    _worker?.send({
      't': 'resolve',
      'json': jsonEncode({
        'id': id,
        'ok': error == null,
        if (error == null) 'value': value else 'error': error,
      }),
    });
  }

  Future<Object?> _runRequest(String kind, Map payload) async {
    switch (kind) {
      case 'http':
        final headers = <String, String>{
          for (final e in ((payload['headers'] as Map?) ?? const {}).entries)
            e.key.toString(): e.value.toString(),
        };
        final response = await _http.request(
          method: payload['method']?.toString() ?? 'GET',
          url: payload['url']?.toString() ?? '',
          headers: headers,
          body: payload['body'] as String?,
        );
        return {
          'status': response.status,
          'contentType': response.contentType,
          'body': response.body,
        };
      case 'storage.get':
        _requireStorage();
        return storage.get(manifest.id, _storageKey(payload['key']));
      case 'storage.set':
        _requireStorage();
        await storage.set(
          manifest.id,
          _storageKey(payload['key']),
          payload['value']?.toString() ?? '',
        );
        return null;
      case 'storage.remove':
        _requireStorage();
        await storage.remove(manifest.id, _storageKey(payload['key']));
        return null;
    }
    throw const PluginException('Unknown request.');
  }

  void _requireStorage() {
    if (!manifest.storage) {
      throw const PluginException('Storage permission was not granted.');
    }
  }

  String _storageKey(Object? key) {
    final text = key?.toString() ?? '';
    if (text.isEmpty || text.length > 100) {
      throw const PluginException('Invalid storage key.');
    }
    return text;
  }

  String? _safeMessage(Object? value) {
    if (value == null) return null;
    final text = value.toString().replaceAll(
      RegExp(r'[\u0000-\u0008\u000B-\u001F\u007F]'),
      ' ',
    );
    return text.length > 500 ? text.substring(0, 500) : text;
  }

  void _kill() {
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _worker = null;
    _fromWorker?.close();
    _fromWorker = null;
    for (final completer in _calls.values) {
      if (!completer.isCompleted) {
        completer.completeError(const PluginException('Plugin stopped.'));
      }
    }
  }

  /// Stops the sandbox for good.
  void dispose() {
    _disposed = true;
    _kill();
  }
}
