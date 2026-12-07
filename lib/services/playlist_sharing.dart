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

import 'dart:convert';

import 'package:nathplayer/main.dart';
import 'package:nathplayer/utilities/formatter.dart';

class PlaylistSharingService {
  static Map<String, dynamic> createCompactPlaylist(Map fullPlaylist) {
    return {
      'title': fullPlaylist['title'],
      if (fullPlaylist['image'] != null) 'image': fullPlaylist['image'],
      'source': 'user-created',
      'list': [
        for (final song in fullPlaylist['list'] as List)
          {
            'ytid': song['ytid'],
            'title': song['title'],
            'artist': song['artist'],
            if (song['duration'] != null) 'duration': song['duration'],
            if (song['image'] != null) 'image': song['image'],
          },
      ],
    };
  }

  /// Rebuilds the playlist from the song data it carries. A song can only be
  /// played if the plugin it came from is installed.
  static Future<Map<String, dynamic>> expandCompactPlaylist(
    Map<String, dynamic> compactPlaylist,
  ) async {
    final entries = (compactPlaylist['list'] as List).whereType<Map>();
    final expandedSongs = <Map<String, dynamic>>[];
    for (final entry in entries) {
      final id = entry['ytid']?.toString();
      final title = entry['title']?.toString();
      if (id == null || id.isEmpty || title == null || title.isEmpty) continue;
      final image = entry['image']?.toString();
      expandedSongs.add({
        'id': expandedSongs.length,
        'ytid': id,
        'title': title,
        'artist': entry['artist']?.toString() ?? '',
        'artistId': '',
        'videoAuthor': entry['artist']?.toString() ?? '',
        'image': image,
        'lowResImage': image,
        'highResImage': image,
        'duration': entry['duration'],
        'isLive': false,
      });
    }
    return {...compactPlaylist, 'list': expandedSongs};
  }

  static String encodePlaylist(Map playlist) {
    final compactPlaylist = createCompactPlaylist(playlist);
    return base64Url.encode(utf8.encode(json.encode(compactPlaylist)));
  }

  static Future<Map<String, dynamic>?> decodeAndExpandPlaylist(
    String encodedPlaylist,
  ) async {
    try {
      final jsonString = utf8.decode(base64Url.decode(encodedPlaylist));
      final compactPlaylist = json.decode(jsonString) as Map<String, dynamic>;
      return await expandCompactPlaylist(compactPlaylist);
    } catch (e, stackTrace) {
      logger.log('Failed to decode playlist', error: e, stackTrace: stackTrace);
      return null;
    }
  }
}
