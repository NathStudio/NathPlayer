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
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:hive_ce/hive_ce.dart';
import 'package:nathplayer/main.dart' show logger;
import 'package:nathplayer/plugins/plugin_instance.dart';
import 'package:nathplayer/plugins/plugin_manifest.dart';
import 'package:nathplayer/plugins/plugin_models.dart';
import 'package:nathplayer/plugins/plugin_network.dart';
import 'package:nathplayer/plugins/plugin_package.dart';
import 'package:path_provider/path_provider.dart';

/// Why a plugin cannot run right now.
enum PluginStatus {
  /// Installed, consented and intact.
  ready,

  /// The stored file no longer matches what the user approved.
  tampered,

  /// The file is missing or no longer valid.
  broken,
}

/// What the app remembers about an installed plugin.
class PluginRecord {
  const PluginRecord({
    required this.id,
    required this.name,
    required this.version,
    required this.author,
    required this.sha256,
    required this.consent,
    required this.enabled,
    this.status = PluginStatus.ready,
  });

  factory PluginRecord.fromMap(Map map) => PluginRecord(
    id: map['id'] as String,
    name: map['name'] as String,
    version: map['version'] as String,
    author: map['author'] as String,
    sha256: map['sha256'] as String,
    consent: map['consent'] as String,
    enabled: map['enabled'] as bool? ?? false,
  );

  final String id;
  final String name;
  final String version;
  final String author;

  /// SHA-256 of the exact `.mplugin` file the user approved.
  final String sha256;

  /// Permission fingerprint the user approved.
  final String consent;
  final bool enabled;
  final PluginStatus status;

  PluginRecord copyWith({bool? enabled, PluginStatus? status}) => PluginRecord(
    id: id,
    name: name,
    version: version,
    author: author,
    sha256: sha256,
    consent: consent,
    enabled: enabled ?? this.enabled,
    status: status ?? this.status,
  );

  Map<String, Object> toMap() => {
    'id': id,
    'name': name,
    'version': version,
    'author': author,
    'sha256': sha256,
    'consent': consent,
    'enabled': enabled,
  };
}

/// A parsed package waiting for the user's decision. Nothing has been stored
/// or executed at this point.
class PluginInstallPreview {
  const PluginInstallPreview._(this.package, this.bytes, this.existing);

  final PluginPackage package;
  final Uint8List bytes;

  /// The currently installed version of the same plugin, if any.
  final PluginRecord? existing;

  PluginManifest get manifest => package.manifest;
  bool get isUpdate => existing != null;
}

/// [PluginStorage] backed by a Hive box with a per-plugin quota.
class HivePluginStorage implements PluginStorage {
  static const int maxValueBytes = 64 * 1024;
  static const int maxTotalBytes = 1024 * 1024;

  Future<Box> get _box => Hive.openBox('plugin_storage');

  String _k(String pluginId, String key) => '$pluginId\u0000$key';

  @override
  Future<String?> get(String pluginId, String key) async =>
      (await _box).get(_k(pluginId, key)) as String?;

  @override
  Future<void> set(String pluginId, String key, String value) async {
    if (value.length > maxValueBytes) {
      throw const PluginException('Stored value is too large.');
    }
    final box = await _box;
    final prefix = '$pluginId\u0000';
    var total = value.length;
    for (final k in box.keys) {
      if (k is String && k.startsWith(prefix) && k != _k(pluginId, key)) {
        total += (box.get(k) as String? ?? '').length;
      }
    }
    if (total > maxTotalBytes) {
      throw const PluginException('Plugin storage quota exceeded.');
    }
    await box.put(_k(pluginId, key), value);
  }

  @override
  Future<void> remove(String pluginId, String key) async =>
      (await _box).delete(_k(pluginId, key));

  Future<void> clear(String pluginId) async {
    final box = await _box;
    final prefix = '$pluginId\u0000';
    final keys = box.keys.where((k) => k is String && k.startsWith(prefix));
    await box.deleteAll(keys.toList());
  }
}

/// Installs, verifies and runs plugins.
///
/// Rules enforced here, regardless of what a plugin does:
///  * a plugin runs only after the user approved its exact permissions;
///  * the stored file is re-hashed before every start, so a modified file is
///    refused;
///  * a plugin whose permissions change must be approved again;
///  * a plugin that times out is quarantined until the app restarts.
class PluginManager {
  PluginManager._();
  static final PluginManager instance = PluginManager._();

  final HivePluginStorage _storage = HivePluginStorage();
  final Map<String, PluginInstance> _running = {};
  final ValueNotifier<List<PluginRecord>> plugins = ValueNotifier(const []);
  String? _bootstrap;
  Directory? _dir;

  Future<Box> get _records => Hive.openBox('plugins');

  Future<Directory> _pluginDir() async {
    final existing = _dir;
    if (existing != null) return existing;
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}plugins');
    await dir.create(recursive: true);
    return _dir = dir;
  }

  File _fileFor(Directory dir, String id) =>
      File('${dir.path}${Platform.pathSeparator}$id.mplugin');

  /// Loads the list of installed plugins and checks each one's integrity.
  Future<void> init() async {
    final box = await _records;
    final dir = await _pluginDir();
    final list = <PluginRecord>[];
    for (final value in box.values) {
      if (value is! Map) continue;
      try {
        var record = PluginRecord.fromMap(value);
        record = record.copyWith(status: await _verify(dir, record));
        list.add(record);
      } catch (_) {
        // A corrupt record is ignored rather than trusted.
      }
    }
    list.sort((a, b) => a.name.compareTo(b.name));
    plugins.value = list;
  }

  Future<PluginStatus> _verify(Directory dir, PluginRecord record) async {
    final file = _fileFor(dir, record.id);
    if (!await file.exists()) return PluginStatus.broken;
    final bytes = await file.readAsBytes();
    if (sha256.convert(bytes).toString() != record.sha256) {
      return PluginStatus.tampered;
    }
    try {
      final package = PluginPackage.parse(bytes);
      if (package.manifest.id != record.id ||
          package.manifest.permissionFingerprint != record.consent) {
        return PluginStatus.tampered;
      }
    } on PluginException {
      return PluginStatus.broken;
    }
    return PluginStatus.ready;
  }

  /// Step 1 of installing: validate the file. Executes nothing, stores
  /// nothing. Show [PluginInstallPreview.manifest] to the user, then call
  /// [install] only if they accept.
  PluginInstallPreview preview(Uint8List bytes) {
    final package = PluginPackage.parse(bytes);
    final existing = plugins.value
        .where((p) => p.id == package.manifest.id)
        .firstOrNull;
    return PluginInstallPreview._(package, bytes, existing);
  }

  /// Step 2: the user accepted [preview]'s permissions.
  Future<void> install(PluginInstallPreview preview) async {
    final manifest = preview.manifest;
    final dir = await _pluginDir();
    _stop(manifest.id);
    await _fileFor(dir, manifest.id).writeAsBytes(preview.bytes, flush: true);
    final record = PluginRecord(
      id: manifest.id,
      name: manifest.name,
      version: manifest.version,
      author: manifest.author,
      sha256: preview.package.sha256Hex,
      consent: manifest.permissionFingerprint,
      enabled: true,
    );
    await (await _records).put(manifest.id, record.toMap());
    _replace(record);
  }

  Future<void> setEnabled(String id, {required bool enabled}) async {
    final record = plugins.value.where((p) => p.id == id).firstOrNull;
    if (record == null) return;
    final updated = record.copyWith(enabled: enabled);
    await (await _records).put(id, updated.toMap());
    if (!enabled) _stop(id);
    _replace(updated);
  }

  Future<void> uninstall(String id) async {
    _stop(id);
    await (await _records).delete(id);
    final file = _fileFor(await _pluginDir(), id);
    if (await file.exists()) await file.delete();
    await _storage.clear(id);
    plugins.value = [
      for (final p in plugins.value)
        if (p.id != id) p,
    ];
  }

  void _replace(PluginRecord record) {
    final list = [
      for (final p in plugins.value)
        if (p.id != record.id) p,
      record,
    ]..sort((a, b) => a.name.compareTo(b.name));
    plugins.value = list;
  }

  void _stop(String id) => _running.remove(id)?.dispose();

  Future<PluginInstance?> _instance(PluginRecord record) async {
    if (!record.enabled) return null;
    final running = _running[record.id];
    if (running != null) return running.quarantined ? null : running;

    // Re-verify right before running: files can change on disk at any time.
    final dir = await _pluginDir();
    if (await _verify(dir, record) != PluginStatus.ready) {
      _replace(record.copyWith(status: PluginStatus.tampered));
      return null;
    }
    final package = PluginPackage.parse(
      await _fileFor(dir, record.id).readAsBytes(),
    );
    _bootstrap ??= await rootBundle.loadString('assets/plugins/bootstrap.js');
    final instance = PluginInstance(
      package: package,
      bootstrapSource: _bootstrap!,
      storage: _storage,
      log: (id, level, message) =>
          logger.log('[plugin $id] $level: $message'),
    );
    _running[record.id] = instance;
    return instance;
  }

  Iterable<PluginRecord> _active(String capability) =>
      plugins.value.where((p) => p.enabled && p.status == PluginStatus.ready);

  Future<Object?> _callPlugin(
    PluginRecord record,
    String function,
    List<Object?> args, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    try {
      final instance = await _instance(record);
      if (instance == null) return null;
      if (!instance.manifest.capabilities.contains(_capabilityOf(function))) {
        return null;
      }
      return await instance.call(function, args, timeout: timeout);
    } catch (e, st) {
      logger.log(
        'Plugin ${record.id} failed in $function',
        error: e,
        stackTrace: st,
      );
      return null;
    }
  }

  String _capabilityOf(String function) => switch (function) {
    'getStream' => 'stream',
    _ => function.replaceFirst('get', '').toLowerCase(),
  };

  /// Searches every enabled plugin and merges the validated results.
  Future<List<PluginSong>> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || trimmed.length > 200) return const [];
    final results = await Future.wait([
      for (final record in _active('search'))
        () async {
          final raw = await _callPlugin(record, 'search', [trimmed]);
          final instance = _running[record.id];
          if (raw is! List || instance == null) return <PluginSong>[];
          return [
            for (final item in raw.take(50))
              ?PluginSong.fromJson(item, instance.manifest),
          ];
        }(),
    ]);
    return [for (final list in results) ...list];
  }

  Future<List<String>> suggest(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || trimmed.length > 200) return const [];
    final results = await Future.wait([
      for (final record in _active('suggest'))
        _callPlugin(record, 'suggest', [trimmed], timeout: const Duration(seconds: 5)),
    ]);
    return [for (final r in results) ...cleanSuggestions(r)];
  }

  /// Asks the plugin that owns [songId] for a playable stream.
  Future<PluginStream?> resolveStream(String songId, String quality) async {
    final parts = splitSongId(songId);
    if (parts == null) return null;
    final record = plugins.value
        .where((p) => p.id == parts.pluginId && p.status == PluginStatus.ready)
        .firstOrNull;
    if (record == null) return null;
    final raw = await _callPlugin(
      record,
      'getStream',
      [parts.rawId, quality],
      timeout: const Duration(seconds: 20),
    );
    final instance = _running[record.id];
    if (instance == null) return null;
    final stream = PluginStream.fromJson(raw, instance.manifest);
    if (stream == null) return null;
    try {
      // The native player cannot pin DNS answers, so at least refuse streams
      // whose host points at the local network right now.
      await PluginHttp(instance.manifest).assertPublicHost(
        Uri.parse(stream.url).host,
      );
    } on Object catch (e) {
      logger.log('Refused stream for $songId: $e');
      return null;
    }
    return stream;
  }

  /// Downloads the audio of [songId] into [sink] under the plugin's network
  /// rules. Returns the number of bytes written.
  Future<int> download(
    String songId,
    String quality,
    StreamConsumer<List<int>> sink,
  ) async {
    final stream = await resolveStream(songId, quality);
    final parts = splitSongId(songId);
    final instance = parts == null ? null : _running[parts.pluginId];
    if (stream == null || instance == null) {
      throw const PluginException('No stream available.');
    }
    return PluginHttp(instance.manifest).download(
      url: stream.url,
      sink: sink,
      headers: stream.headers,
    );
  }
}
