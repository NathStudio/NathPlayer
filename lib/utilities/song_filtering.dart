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

List<dynamic> filterSongsByQuery(List<dynamic> songsList, String searchQuery) {
  if (searchQuery.isEmpty) return songsList;

  final q = searchQuery.toLowerCase();
  return songsList.where((s) {
    final title = (s['title'] ?? '').toString().toLowerCase();
    final artist = (s['artist'] ?? '').toString().toLowerCase();
    return title.contains(q) || artist.contains(q);
  }).toList();
}
