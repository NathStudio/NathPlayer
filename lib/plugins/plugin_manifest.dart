/*
 *     Copyright (C) 2026 Valeri Gokadze (original Musify code)
 *     Copyright (C) 2026 NathStudio (NathPlayer changes)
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

/// Thrown whenever a plugin package or manifest does not satisfy the
/// NathPlayer Plugin API. The message is safe to show to the user.
class PluginException implements Exception {
  const PluginException(this.message);
  final String message;

  @override
  String toString() => 'PluginException: $message';
}

/// The only plugin API version this build of the app understands.
const int supportedPluginApiVersion = 1;

/// Capabilities a plugin may declare. Anything else is rejected.
const Set<String> knownPluginCapabilities = {
  'search',
  'suggest',
  'stream',
  'lyrics',
};

final RegExp _idPattern = RegExp(r'^[a-z0-9]+(\.[a-z0-9][a-z0-9-]*)+$');
final RegExp _versionPattern = RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}$');
final RegExp _entryPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}\.js$');
final RegExp _hostPattern = RegExp(
  r'^(\*\.)?([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$',
);

const int _maxStringLength = 500;
const int _maxDescriptionLength = 2000;
const int _maxNetworkRules = 16;

/// A network permission such as `api.example.com` or `*.example.com`.
///
/// Rules are deliberately strict: no IP literals, no ports, no bare wildcard,
/// no single-label hosts (such as `localhost`) and no public-suffix guessing
/// beyond requiring at least a second-level domain.
class NetworkRule {
  const NetworkRule._(this.pattern);

  /// Parses and validates [raw]; throws [PluginException] if it is unsafe.
  factory NetworkRule.parse(String raw) {
    final value = raw.trim().toLowerCase();
    if (!_hostPattern.hasMatch(value)) {
      throw PluginException('Invalid network permission: "$raw"');
    }
    final bare = value.startsWith('*.') ? value.substring(2) : value;
    // `*.com` or `com` style rules are far too broad.
    if (!bare.contains('.')) {
      throw PluginException('Network permission too broad: "$raw"');
    }
    return NetworkRule._(value);
  }

  final String pattern;

  bool get isWildcard => pattern.startsWith('*.');

  /// Whether [host] (already lowercased, no trailing dot) is covered.
  bool matches(String host) {
    if (!isWildcard) return host == pattern;
    final suffix = pattern.substring(1); // ".example.com"
    return host.endsWith(suffix) && host.length > suffix.length;
  }

  @override
  String toString() => pattern;
}

/// Parsed and validated `manifest.json` of a `.mplugin` package.
class PluginManifest {
  const PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.author,
    required this.license,
    required this.description,
    required this.entry,
    required this.capabilities,
    required this.network,
    required this.storage,
    this.homepage,
  });

  /// Validates [json] strictly. Unknown top-level keys are rejected so that a
  /// future permission can never be silently ignored by an older app.
  factory PluginManifest.fromJson(Map<String, dynamic> json) {
    const allowedKeys = {
      'apiVersion',
      'id',
      'name',
      'version',
      'author',
      'license',
      'description',
      'homepage',
      'entry',
      'capabilities',
      'permissions',
    };
    for (final key in json.keys) {
      if (!allowedKeys.contains(key)) {
        throw PluginException('Unknown manifest field: "$key"');
      }
    }

    final apiVersion = json['apiVersion'];
    if (apiVersion != supportedPluginApiVersion) {
      throw PluginException(
        'Unsupported apiVersion "$apiVersion" '
        '(this app supports $supportedPluginApiVersion).',
      );
    }

    final id = _string(json, 'id', max: 100);
    if (!_idPattern.hasMatch(id)) {
      throw const PluginException(
        'id must be reverse-DNS like "com.example.plugin" '
        '(lowercase letters, digits, dots, dashes).',
      );
    }

    final version = _string(json, 'version', max: 20);
    if (!_versionPattern.hasMatch(version)) {
      throw const PluginException('version must look like 1.2.3.');
    }

    final entry = _string(json, 'entry', max: 70);
    if (!_entryPattern.hasMatch(entry)) {
      throw const PluginException(
        'entry must be a single .js file at the package root.',
      );
    }

    final capabilitiesRaw = json['capabilities'];
    if (capabilitiesRaw is! List || capabilitiesRaw.isEmpty) {
      throw const PluginException('capabilities must be a non-empty list.');
    }
    final capabilities = <String>{};
    for (final capability in capabilitiesRaw) {
      if (capability is! String ||
          !knownPluginCapabilities.contains(capability)) {
        throw PluginException('Unknown capability: "$capability"');
      }
      capabilities.add(capability);
    }

    final permissions = json['permissions'];
    if (permissions is! Map) {
      throw const PluginException('permissions must be an object.');
    }
    for (final key in permissions.keys) {
      if (key != 'network' && key != 'storage') {
        throw PluginException('Unknown permission: "$key"');
      }
    }

    final networkRaw = permissions['network'] ?? const <dynamic>[];
    if (networkRaw is! List || networkRaw.length > _maxNetworkRules) {
      throw const PluginException(
        'permissions.network must be a list of at most $_maxNetworkRules '
        'hosts.',
      );
    }
    final network = <NetworkRule>[
      for (final entry in networkRaw)
        if (entry is String)
          NetworkRule.parse(entry)
        else
          throw const PluginException('Network permissions must be strings.'),
    ];

    final storageRaw = permissions['storage'] ?? false;
    if (storageRaw is! bool) {
      throw const PluginException('permissions.storage must be true or false.');
    }

    final homepage = json['homepage'];
    if (homepage != null) {
      if (homepage is! String ||
          homepage.length > _maxStringLength ||
          Uri.tryParse(homepage)?.scheme != 'https') {
        throw const PluginException('homepage must be an https URL.');
      }
    }

    return PluginManifest(
      id: id,
      name: _string(json, 'name', max: 80),
      version: version,
      author: _string(json, 'author', max: 80),
      license: _string(json, 'license', max: 60),
      description: _string(json, 'description', max: _maxDescriptionLength),
      homepage: homepage as String?,
      entry: entry,
      capabilities: capabilities,
      network: network,
      storage: storageRaw,
    );
  }

  final String id;
  final String name;
  final String version;
  final String author;
  final String license;
  final String description;
  final String? homepage;
  final String entry;
  final Set<String> capabilities;
  final List<NetworkRule> network;
  final bool storage;

  /// Whether the plugin may contact [host].
  bool allowsHost(String host) {
    final normalized = host.toLowerCase().replaceAll(RegExp(r'\.$'), '');
    return network.any((rule) => rule.matches(normalized));
  }

  /// A stable text form of everything the user must consent to. If this string
  /// changes between versions, the user is asked again.
  String get permissionFingerprint {
    final hosts = network.map((rule) => rule.pattern).toList()..sort();
    final caps = capabilities.toList()..sort();
    return 'caps=${caps.join(",")};net=${hosts.join(",")};storage=$storage';
  }

  static String _string(
    Map<String, dynamic> json,
    String key, {
    required int max,
  }) {
    final value = json[key];
    if (value is! String || value.trim().isEmpty) {
      throw PluginException('"$key" is required and must be text.');
    }
    if (value.length > max) {
      throw PluginException('"$key" is too long (max $max characters).');
    }
    // Control characters could be used to spoof the consent screen.
    if (RegExp(r'[\u0000-\u0008\u000B-\u001F\u007F‪-‮⁦-⁩]')
        .hasMatch(value)) {
      throw PluginException('"$key" contains forbidden characters.');
    }
    return value.trim();
  }
}
