// Example NathPlayer plugin (Plugin API v1): Internet Archive audio search.
// See docs/PLUGIN_API.md for the full contract.
'use strict';

var BASE = 'https://archive.org';

async function getJson(url) {
  var response = await host.http.get(url);
  if (response.status !== 200) throw new Error('HTTP ' + response.status);
  return JSON.parse(response.body);
}

function first(value) {
  return Array.isArray(value) ? value[0] : value;
}

host.register({
  // search(query) -> list of songs
  async search(query) {
    var q = encodeURIComponent('(' + query + ') AND mediatype:audio');
    var url = BASE + '/advancedsearch.php?q=' + q +
      '&fl%5B%5D=identifier&fl%5B%5D=title&fl%5B%5D=creator' +
      '&sort%5B%5D=downloads+desc&rows=25&output=json';
    var data = await getJson(url);
    return data.response.docs.map(function (doc) {
      return {
        id: doc.identifier,
        title: first(doc.title) || doc.identifier,
        artist: first(doc.creator) || '',
        image: BASE + '/services/img/' + doc.identifier,
      };
    });
  },

  // getStream(id, quality) -> { url, mimeType?, bitrate? }
  // `quality` is "low", "medium" or "high"; this plugin ignores it.
  async getStream(id, quality) {
    var meta = await getJson(BASE + '/metadata/' + encodeURIComponent(id));
    var files = (meta.files || []).filter(function (file) {
      return /\.mp3$/i.test(file.name);
    });
    if (files.length === 0) throw new Error('No MP3 file in this item');
    var file = files[0];
    return {
      url: BASE + '/download/' + encodeURIComponent(id) + '/' +
        encodeURIComponent(file.name),
      mimeType: 'audio/mpeg',
      bitrate: parseInt(file.bitrate, 10) || undefined,
    };
  },
});
