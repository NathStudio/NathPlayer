/*
 *     Copyright (C) 2026 Valeri Gokadze
 *     Copyright (C) 2026 NathStudio (modifications)
 *
 *     NathPlayer is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     NathPlayer is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 *
 *     You should have received a copy of the GNU General Public License
 *     along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 *
 *     For more information about NathPlayer, including how to contribute,
 *     please visit: https://github.com/NathStudio/NathPlayer
 *
 *     NathPlayer is a fork of Musify by Valeri Gokadze:
 *     https://github.com/gokadzev/Musify
 */

import 'dart:async';
import 'dart:convert';

import 'package:nathplayer/constants/artist_constants.dart';
import 'package:nathplayer/main.dart' show logger;
import 'package:nathplayer/plugins/plugin_manager.dart';
import 'package:nathplayer/services/data_manager.dart';
import 'package:nathplayer/utilities/formatter.dart';
import 'package:nathplayer/utilities/app_utils.dart';
import 'package:nathplayer/utilities/map_utils.dart';

// Plugins provide songs, not artist databases. An "artist" in NathPlayer is a
// name: its page is built from what the enabled plugins find for that name.

const String _artistIdPrefix = 'artist-';

/// Stable, file-name-safe id for an artist name.
String artistIdFromName(String name) =>
    '$_artistIdPrefix${base64Url.encode(utf8.encode(name.trim())).replaceAll('=', '')}';

/// Reverses [artistIdFromName]; null if [id] is not an artist id.
String? artistNameFromId(String id) {
  if (!id.startsWith(_artistIdPrefix)) return null;
  try {
    var encoded = id.substring(_artistIdPrefix.length);
    encoded = encoded.padRight((encoded.length + 3) ~/ 4 * 4, '=');
    return utf8.decode(base64Url.decode(encoded));
  } catch (_) {
    return null;
  }
}

String _artistProfileCacheKey(String artistId) =>
    'artist_profile_v${artistProfileCacheVersion}_$artistId';

Map<String, dynamic> _artistMap(String name, {String? image}) => {
  'ytid': artistIdFromName(name),
  'title': normalizeArtistDisplayTitle(name),
  'image': normalizeArtistThumbnailUrl(image),
  'source': 'plugin-artist',
  'isArtist': true,
  'isVerifiedArtist': false,
  'list': [],
};

/// Artists found in the results of every enabled plugin for [query].
Future<List<Map<String, dynamic>>> searchVerifiedArtists(
  String query, {
  int limit = 5,
}) async {
  final normalizedQuery = query.trim();
  if (normalizedQuery.isEmpty) return [];
  try {
    final results = await PluginManager.instance
        .search(normalizedQuery)
        .timeout(artistRequestTimeout);
    final seen = <String>{};
    final artists = <Map<String, dynamic>>[];
    for (final song in results) {
      final name = normalizeArtistDisplayTitle(song.artist);
      if (name.isEmpty || looksUnofficialArtistName(name)) continue;
      if (!seen.add(name.toLowerCase())) continue;
      artists.add(_artistMap(name, image: song.imageUrl));
      if (artists.length >= limit) break;
    }
    return artists;
  } catch (e, stackTrace) {
    logger.log('Error in searchVerifiedArtists', error: e, stackTrace: stackTrace);
    return [];
  }
}

/// The artist page: top songs found by the plugins for the artist name.
Future<Map<String, dynamic>?> getArtistProfile(
  String artistId, {
  bool forceRefresh = false,
  bool cacheResult = true,
  String? sourceSongId,
  String? sourceVideoAuthor,
  String? preferredName,
  String? preferredImage,
  bool preferredVerified = false,
}) async {
  try {
    final name = (preferredName?.trim().isNotEmpty ?? false)
        ? preferredName!.trim()
        : (artistNameFromId(artistId) ?? sourceVideoAuthor ?? '');
    if (name.isEmpty) return null;
    final id = artistIdFromName(name);

    if (!forceRefresh) {
      final cached = await getData('cache', _artistProfileCacheKey(id));
      if (cached is Map) return Map<String, dynamic>.from(cached);
    }

    final results = await PluginManager.instance
        .search(name)
        .timeout(artistProfileTimeout);
    final target = normalizeArtistDisplayTitle(name).toLowerCase();
    final songs = <Map<String, dynamic>>[
      for (final (index, song) in results.indexed)
        if (normalizeArtistDisplayTitle(song.artist).toLowerCase() == target)
          songLayout(index, song),
    ];
    if (songs.isEmpty) return null;

    final profile = {
      ..._artistMap(
        name,
        image: preferredImage ?? songs.first['image']?.toString(),
      ),
      'description': null,
      'monthlyListeners': null,
      'topSongs': [
        for (final song in songs.take(10)) {'song': song, 'playCount': null},
      ],
      'releases': <Map<String, dynamic>>[],
      'relatedArtists': <Map<String, dynamic>>[],
      '_songs': songs,
    };
    if (cacheResult) cacheArtistProfileInBackground(profile);
    return profile;
  } catch (e, stackTrace) {
    logger.log('Error in getArtistProfile', error: e, stackTrace: stackTrace);
    return null;
  }
}

Future<void> cacheArtistProfile(Map artist) async {
  final artistId = artist['ytid']?.toString();
  if (artistId == null || artistId.isEmpty) return;
  await addOrUpdateData<Map>(
    'cache',
    _artistProfileCacheKey(artistId),
    Map<String, dynamic>.from(artist),
  );
}

void cacheArtistProfileInBackground(Map artist) {
  unawaited(
    cacheArtistProfile(artist).catchError((error, stackTrace) {
      logger.log(
        'Failed to cache artist profile',
        error: error,
        stackTrace: stackTrace,
      );
    }),
  );
}

/// Artist catalog: every song the plugins found for the artist, as a playlist.
Future<Map<String, dynamic>?> getArtistCatalog(
  String artistId, {
  bool forceRefresh = false,
  String? sourceSongId,
  String? sourceVideoAuthor,
  String? preferredName,
  String? preferredImage,
  bool preferredVerified = false,
}) async {
  final artist = await getArtistProfile(
    artistId,
    forceRefresh: forceRefresh,
    cacheResult: !forceRefresh,
    preferredName: preferredName,
    preferredImage: preferredImage,
    sourceSongId: sourceSongId,
    sourceVideoAuthor: sourceVideoAuthor,
    preferredVerified: preferredVerified,
  );
  if (artist == null) return null;
  return getArtistCatalogFromProfile(artist, forceRebuild: forceRefresh);
}

Future<Map<String, dynamic>?> getArtistCatalogFromProfile(
  Map artist, {
  bool forceRebuild = false,
}) async {
  final artistId = artist['ytid']?.toString();
  if (artistId == null || artistId.isEmpty) return null;
  final songs = asMapList(artist['_songs']);
  return artistPlaylistData(artist, songs: dedupeArtistCatalogSongs(songs));
}

Map<String, dynamic> artistPlaylistData(Map artist, {List? songs}) {
  return {
    'ytid': artist['ytid']?.toString(),
    'title': artist['title']?.toString() ?? '',
    'image': artist['image'],
    'source': 'plugin-artist',
    'isArtist': true,
    'isVerifiedArtist': false,
    'list': songs,
  };
}

/// Plugins have no albums; releases are never available.
Future<Map<String, dynamic>?> getArtistAlbum(
  String albumId, {
  bool forceRefresh = false,
}) async => null;

bool isSingleOrEpRelease(Map release) {
  final type = release['releaseType']?.toString();
  return type == 'single' || type == 'ep';
}

String? normalizeArtistThumbnailUrl(String? value) {
  final thumbnail = value?.trim();
  if (thumbnail == null || thumbnail.isEmpty) return null;

  final String normalized;
  if (thumbnail.startsWith('//')) {
    normalized = 'https:$thumbnail';
  } else if (thumbnail.startsWith('https:') &&
      !thumbnail.startsWith('https://')) {
    normalized =
        'https://${thumbnail.substring(6).replaceFirst(RegExp('^/+'), '')}';
  } else if (thumbnail.startsWith('http:') &&
      !thumbnail.startsWith('http://')) {
    normalized =
        'https://${thumbnail.substring(5).replaceFirst(RegExp('^/+'), '')}';
  } else if (thumbnail.startsWith('http://') ||
      thumbnail.startsWith('https://')) {
    normalized = thumbnail;
  } else if (thumbnail.startsWith('/')) {
    return null;
  } else {
    normalized = 'https://$thumbnail';
  }

  return _upgradeArtistThumbnailResolution(normalized);
}

String _upgradeArtistThumbnailResolution(String thumbnail) {
  final uri = Uri.tryParse(thumbnail);
  final host = uri?.host.toLowerCase() ?? '';
  if (!host.endsWith('googleusercontent.com') && !host.endsWith('ggpht.com')) {
    return thumbnail;
  }

  return thumbnail
      .replaceFirst(RegExp(r'=w\d+-h\d+'), '=w544-h544')
      .replaceFirst(RegExp(r'=s\d+'), '=s544');
}

String normalizeArtistDisplayTitle(String value) =>
    _cleanArtistSearchTerm(value).replaceAll(RegExp(r'\s+'), ' ').trim();

bool looksUnofficialArtistName(String name) {
  final lowerName = name.toLowerCase();
  return lowerName.contains('cover') ||
      lowerName.contains('lyrics') ||
      lowerName.contains('lyric') ||
      lowerName.contains('reaction') ||
      lowerName.contains('fan') ||
      lowerName.contains('tribute') ||
      lowerName.contains('karaoke') ||
      lowerName.contains('parody') ||
      lowerName.contains('nightcore') ||
      lowerName.contains('sped up') ||
      lowerName.contains('slowed');
}

List<Map<String, dynamic>> dedupeArtistCatalogSongs(
  List<Map<String, dynamic>> songs,
) {
  final seenIds = <String>{};
  final seenTitles = <String>{};
  final unique = <Map<String, dynamic>>[];
  for (final song in songs) {
    final id = song['ytid']?.toString();
    if (id == null || id.isEmpty || !seenIds.add(id)) continue;

    final title = formatSongTitle(song['title']?.toString() ?? '');
    final artist = song['artist']?.toString() ?? '';
    if (title.trim().isEmpty || _sameArtistPageSongTitle(title, artist)) {
      continue;
    }

    final titleKey =
        '${_canonicalArtistName(artist)}:${_canonicalSongTitle(title)}';
    if (!seenTitles.add(titleKey)) {
      continue;
    }

    unique.add({...song, 'id': unique.length, 'title': title});
  }
  return unique;
}

bool _sameArtistPageSongTitle(String title, String artist) {
  final canonicalTitle = _canonicalSongTitle(title);
  final canonicalArtist = _canonicalArtistName(artist);
  return canonicalTitle.isNotEmpty && canonicalTitle == canonicalArtist;
}

String _artistNameFromVideoTitle(String title) {
  final sep = title.indexOf(' - ');
  if (sep <= 0) return '';
  return title.substring(0, sep).trim();
}

Set<String> _artistSearchAliases(String value) {
  final cleaned = _cleanArtistSearchTerm(value);
  if (cleaned.isEmpty) return {};

  final aliases = <String>{cleaned, _spaceCamelCaseArtistTitle(cleaned)};

  void _addAlias(String term) {
    final trimmed = term.trim();
    if (trimmed.isNotEmpty) {
      aliases
        ..add(trimmed)
        ..add(_spaceCamelCaseArtistTitle(trimmed));
    }
  }

  // Handle featuring artists
  final featureSplit = cleaned.split(ArtistPatterns.feature);
  if (featureSplit.isNotEmpty) {
    _addAlias(featureSplit.first);
  }

  // Handle collaborations (featured artists joined with &, x, +)
  final joinedArtists = cleaned.split(ArtistPatterns.collaboration);
  if (joinedArtists.isNotEmpty) {
    _addAlias(joinedArtists.first);
  }

  // Handle comma-separated artists
  final commaParts = cleaned.split(',');
  if (commaParts.length > 1 && commaParts.first.trim().length > 3) {
    _addAlias(commaParts.first);
  }

  return aliases;
}

String _spaceCamelCaseArtistTitle(String value) {
  final trimmed = value.trim();
  if (trimmed.length < 2) return trimmed;

  final buffer = StringBuffer(trimmed[0]);
  for (var index = 1; index < trimmed.length; index++) {
    final previous = trimmed.codeUnitAt(index - 1);
    final current = trimmed.codeUnitAt(index);
    final previousIsLower = previous >= 97 && previous <= 122;
    final currentIsUpper = current >= 65 && current <= 90;
    if (previousIsLower && currentIsUpper) {
      buffer.write(' ');
    }
    buffer.writeCharCode(current);
  }

  return buffer.toString().trim();
}

String _cleanArtistSearchTerm(String value) {
  return _normalizeArtistText(value)
      .replaceAll(ArtistPatterns.topicChannel, '')
      .replaceAll(ArtistPatterns.topicSuffix, '')
      .replaceAll(ArtistPatterns.vevo, '')
      .replaceAll(ArtistPatterns.officialArtistChannel, '')
      .trim();
}

bool _strictSameArtistTitle(String left, String right) {
  final leftKey = _strictArtistTitleKey(left);
  final rightKey = _strictArtistTitleKey(right);

  return leftKey.isNotEmpty && leftKey == rightKey;
}

String _strictArtistTitleKey(String value) {
  return _cleanArtistSearchTerm(value)
      .toLowerCase()
      .replaceAll('&amp;', '&')
      .replaceAll(ArtistPatterns.officialChannel, '')
      .replaceAll(ArtistPatterns.musicChannel, '')
      .replaceAll(ArtistPatterns.official, '')
      .replaceAll(ArtistPatterns.vevoWord, '')
      .replaceAll(ArtistPatterns.nonAlphanumeric, ' ')
      .replaceAll(ArtistPatterns.multipleSpaces, ' ')
      .trim();
}

String _normalizeArtistText(String value) {
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    buffer.writeCharCode(_normalizeStyledRune(rune) ?? rune);
  }
  return buffer.toString();
}

int? _normalizeStyledRune(int rune) {
  int? mapLetters(int upperStart, int lowerStart) {
    if (rune >= upperStart && rune <= upperStart + 25) {
      return 0x41 + rune - upperStart;
    }
    if (rune >= lowerStart && rune <= lowerStart + 25) {
      return 0x61 + rune - lowerStart;
    }
    return null;
  }

  int? mapDigits(int digitStart) {
    if (rune >= digitStart && rune <= digitStart + 9) {
      return 0x30 + rune - digitStart;
    }
    return null;
  }

  for (final (upperStart, lowerStart) in StyledCharacterRanges.charRanges) {
    final mapped = mapLetters(upperStart, lowerStart);
    if (mapped != null) return mapped;
  }

  for (final digitStart in StyledCharacterRanges.digitStarts) {
    final mapped = mapDigits(digitStart);
    if (mapped != null) return mapped;
  }

  return null;
}

String _canonicalSongTitle(String value) {
  return formatSongTitle(value)
      .toLowerCase()
      .replaceAll('&amp;', '&')
      .replaceAll(ArtistPatterns.audioVideoLyrics, '')
      .replaceAll(ArtistPatterns.nonAlphanumeric, '');
}

String _canonicalArtistName(String value) {
  final lower = _normalizeArtistText(value)
      .toLowerCase()
      .replaceAll('&amp;', '&')
      .replaceAll(ArtistPatterns.topicSuffix, '')
      .replaceAll(ArtistPatterns.officialChannel, '')
      .replaceAll(ArtistPatterns.musicChannel, '')
      .replaceAll(ArtistPatterns.official, '')
      .trim();

  var cleaned = lower.replaceAll(ArtistPatterns.nonAlphanumeric, '');
  var previous = '';
  while (cleaned != previous) {
    previous = cleaned;
    cleaned = cleaned.replaceAll(
      RegExp(r'(official|music|channel|topic|vevo)$'),
      '',
    );
  }

  if (cleaned.isNotEmpty) return cleaned;

  return lower.replaceAll(ArtistPatterns.multipleSpaces, '');
}

