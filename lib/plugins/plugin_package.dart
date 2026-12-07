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

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:nathplayer/plugins/plugin_manifest.dart';

/// Hard limits applied while reading a `.mplugin` package. They are checked
/// against the *declared* and the *actual* decompressed sizes so a "zip bomb"
/// cannot exhaust memory.
class PluginPackageLimits {
  const PluginPackageLimits._();

  static const int maxPackageBytes = 2 * 1024 * 1024;
  static const int maxFiles = 16;
  static const int maxManifestBytes = 32 * 1024;
  static const int maxScriptBytes = 512 * 1024;
  static const int maxTotalUncompressedBytes = 4 * 1024 * 1024;
}

/// Files that may appear in a package. Everything else is rejected.
const Set<String> _allowedAuxiliaryFiles = {
  'README.md',
  'LICENSE',
  'icon.png',
};

/// A validated, in-memory plugin package.
class PluginPackage {
  const PluginPackage._({
    required this.manifest,
    required this.script,
    required this.sha256Hex,
    required this.icon,
  });

  final PluginManifest manifest;

  /// JavaScript source of the entry file.
  final String script;

  /// SHA-256 of the *whole* `.mplugin` file. Used to pin the exact code the
  /// user consented to; any change forces a new consent.
  final String sha256Hex;

  final Uint8List? icon;

  /// Reads and validates [bytes]. Never executes anything.
  static PluginPackage parse(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > PluginPackageLimits.maxPackageBytes) {
      throw const PluginException(
        'Plugin file is empty or larger than 2 MiB.',
      );
    }

    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const PluginException('Plugin file is not a valid ZIP archive.');
    }

    if (archive.length > PluginPackageLimits.maxFiles) {
      throw const PluginException('Plugin contains too many files.');
    }

    var total = 0;
    final files = <String, List<int>>{};
    for (final entry in archive) {
      if (!entry.isFile) {
        // Directories are not allowed: the package layout is flat.
        throw const PluginException('Plugin must not contain folders.');
      }
      final name = entry.name;
      _checkFileName(name);
      if (files.containsKey(name)) {
        throw PluginException('Duplicate file in plugin: "$name"');
      }
      if (entry.size > PluginPackageLimits.maxScriptBytes) {
        throw PluginException('File "$name" is too large.');
      }
      final content = entry.content;
      if (content is! List<int>) {
        throw PluginException('File "$name" could not be read.');
      }
      if (content.length != entry.size) {
        throw PluginException('File "$name" has an inconsistent size.');
      }
      total += content.length;
      if (total > PluginPackageLimits.maxTotalUncompressedBytes) {
        throw const PluginException('Plugin is too large once unpacked.');
      }
      files[name] = content;
    }

    final manifestBytes = files['manifest.json'];
    if (manifestBytes == null) {
      throw const PluginException('manifest.json is missing.');
    }
    if (manifestBytes.length > PluginPackageLimits.maxManifestBytes) {
      throw const PluginException('manifest.json is too large.');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(manifestBytes));
    } catch (_) {
      throw const PluginException('manifest.json is not valid UTF-8 JSON.');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const PluginException('manifest.json must be a JSON object.');
    }
    final manifest = PluginManifest.fromJson(decoded);

    final scriptBytes = files[manifest.entry];
    if (scriptBytes == null) {
      throw PluginException('Entry file "${manifest.entry}" is missing.');
    }
    final String script;
    try {
      script = utf8.decode(scriptBytes);
    } catch (_) {
      throw PluginException('"${manifest.entry}" is not valid UTF-8.');
    }

    for (final name in files.keys) {
      if (name == 'manifest.json' || name == manifest.entry) continue;
      if (!_allowedAuxiliaryFiles.contains(name)) {
        throw PluginException('Unexpected file in plugin: "$name"');
      }
    }

    final icon = files['icon.png'];
    return PluginPackage._(
      manifest: manifest,
      script: script,
      sha256Hex: sha256.convert(bytes).toString(),
      icon: icon == null ? null : Uint8List.fromList(icon),
    );
  }

  static void _checkFileName(String name) {
    final safe = RegExp(r'^[A-Za-z0-9._-]{1,64}$');
    if (!safe.hasMatch(name) || name.startsWith('.') || name.contains('..')) {
      throw PluginException('Unsafe file name in plugin: "$name"');
    }
  }
}
