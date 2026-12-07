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

import 'package:nathplayer/plugins/plugin_manifest.dart';

/// Separator between a plugin id and a plugin-local song id in the app-wide
/// song id. Valid in file names on every supported platform.
const String pluginSongIdSeparator = '~';

final RegExp _rawIdPattern = RegExp(r'^[A-Za-z0-9._-]{1,128}$');
final RegExp _controlChars = RegExp(
  r'[\u0000-\u001F\u007F‪-‮⁦-⁩]',
);

/// Builds the app-wide id of a song provided by [pluginId].
String composeSongId(String pluginId, String rawId) =>
    '$pluginId$pluginSongIdSeparator$rawId';

/// Splits an app-wide song id; returns null if it is not a plugin song id.
({String pluginId, String rawId})? splitSongId(String songId) {
  final index = songId.indexOf(pluginSongIdSeparator);
  if (index <= 0 || index == songId.length - 1) return null;
  return (
    pluginId: songId.substring(0, index),
    rawId: songId.substring(index + 1),
  );
}

String? _cleanText(Object? value, {int max = 300}) {
  if (value is! String) return null;
  final cleaned = value.replaceAll(_controlChars, '').trim();
  if (cleaned.isEmpty) return null;
  return cleaned.length > max ? cleaned.substring(0, max) : cleaned;
}

/// Accepts only `https` URLs whose host the plugin declared in its manifest.
/// Everything the app fetches on behalf of a plugin (covers, audio) must be
/// covered by a permission the user has seen.
String? _cleanUrl(Object? value, PluginManifest manifest) {
  if (value is! String || value.length > 2000) return null;
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.hasPort && uri.port != 443)) {
    return null;
  }
  return manifest.allowsHost(uri.host) ? uri.toString() : null;
}

/// A song returned by a plugin, after validation by the app.
class PluginSong {
  const PluginSong({
    required this.pluginId,
    required this.rawId,
    required this.title,
    required this.artist,
    this.album,
    this.durationSeconds,
    this.imageUrl,
    this.isLive = false,
  });

  /// Validates one raw object coming out of the sandbox. Returns null for
  /// entries that are malformed, so a buggy plugin cannot crash the UI.
  static PluginSong? fromJson(Object? json, PluginManifest manifest) {
    if (json is! Map) return null;
    final rawId = json['id'];
    if (rawId is! String || !_rawIdPattern.hasMatch(rawId)) return null;
    final title = _cleanText(json['title']);
    if (title == null) return null;

    final duration = json['duration'];
    final seconds = duration is num && duration >= 0 && duration < 86400
        ? duration.toInt()
        : null;

    return PluginSong(
      pluginId: manifest.id,
      rawId: rawId,
      title: title,
      artist: _cleanText(json['artist'], max: 200) ?? '',
      album: _cleanText(json['album'], max: 200),
      durationSeconds: seconds,
      imageUrl: _cleanUrl(json['image'], manifest),
      isLive: json['isLive'] == true,
    );
  }

  final String pluginId;
  final String rawId;
  final String title;
  final String artist;
  final String? album;
  final int? durationSeconds;
  final String? imageUrl;
  final bool isLive;

  String get songId => composeSongId(pluginId, rawId);
}

/// Request headers a plugin is allowed to attach to its audio stream.
const Set<String> allowedStreamHeaders = {'user-agent', 'referer', 'origin'};

/// A playable stream returned by a plugin, after validation.
class PluginStream {
  const PluginStream({
    required this.url,
    this.headers = const {},
    this.mimeType,
    this.bitrate,
    this.isLive = false,
  });

  static PluginStream? fromJson(Object? json, PluginManifest manifest) {
    if (json is! Map) return null;
    final url = _cleanUrl(json['url'], manifest);
    if (url == null) return null;

    final headers = <String, String>{};
    final rawHeaders = json['headers'];
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        final name = entry.key.toString().toLowerCase();
        final value = _cleanText(entry.value, max: 500);
        if (allowedStreamHeaders.contains(name) && value != null) {
          headers[name] = value;
        }
      }
    }

    final bitrate = json['bitrate'];
    return PluginStream(
      url: url,
      headers: headers,
      mimeType: _cleanText(json['mimeType'], max: 100),
      bitrate: bitrate is num && bitrate > 0 && bitrate < 10000
          ? bitrate.toInt()
          : null,
      isLive: json['isLive'] == true,
    );
  }

  final String url;
  final Map<String, String> headers;
  final String? mimeType;
  final int? bitrate;
  final bool isLive;
}

/// Plain-text suggestion list returned by a plugin.
List<String> cleanSuggestions(Object? json, {int max = 10}) {
  if (json is! List) return const [];
  final out = <String>[];
  for (final item in json) {
    final text = _cleanText(item, max: 120);
    if (text != null) out.add(text);
    if (out.length >= max) break;
  }
  return out;
}
