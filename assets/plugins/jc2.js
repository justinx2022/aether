// JC2 plugin — wing.st (cinejoy) streams via the local jc2-sidecar helper.
// Catalogue/browse data comes from Cinemeta; stream resolution happens in the
// Node sidecar (jc2-sidecar.js) because the plugin engine has no WASM/WebCrypto.
var PluginModule = (() => {
  (function() {
    'use strict';

    var mt = typeof MultimediaItem !== 'undefined' ? MultimediaItem : class { constructor(t) { Object.assign(this, t); } };
    var gt = typeof Episode !== 'undefined' ? Episode : class { constructor(t) { Object.assign(this, t); } };
    var Nt = typeof StreamResult !== 'undefined' ? StreamResult : class {
      constructor(t) {
        this.url = t.url;
        this.source = t.source || t.name;
        this.name = t.name || t.source;
        this.providerName = t.providerName || '';
        this.headers = t.headers || {};
        this.protocol = t.protocol || 'hls';
        this.file_index = t.file_index;
        if (t.quality) this.quality = t.quality;
        if (t.size) this.size = t.size;
        if (t.type) this.type = t.type;
        if (t.isM3U8) this.isM3U8 = t.isM3U8;
      }
    };
    var Ht = typeof Actor !== 'undefined' ? Actor : class { constructor(t) { Object.assign(this, t); } };

    var CINEMETA_CATALOG = 'https://cinemeta-catalogs.strem.io/top/catalog';
    var CINEMETA_V3 = 'https://v3-cinemeta.strem.io';
    var SIDECAR_PORTS = [8791, 8792, 8793, 8794, 8795];

    var DEFAULT_HEADERS = {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
      'Accept': 'application/json, text/plain, */*'
    };

    var FEEDS = [
      { title: 'Popular Movies', url: CINEMETA_CATALOG + '/movie/top.json', type: 'movie' },
      { title: 'Popular Series', url: CINEMETA_CATALOG + '/series/top.json', type: 'series' },
      { title: 'Top Rated Movies', url: CINEMETA_CATALOG + '/movie/imdbRating.json', type: 'movie' },
      { title: 'Top Rated Series', url: CINEMETA_CATALOG + '/series/imdbRating.json', type: 'series' },
      { title: 'Action & Adventure', url: CINEMETA_CATALOG + '/movie/top/genre=Action.json', type: 'movie' },
      { title: 'Sci-Fi & Fantasy', url: CINEMETA_CATALOG + '/series/top/genre=Sci-Fi.json', type: 'series' }
    ];

    // NOTE: the Aether engine's http_get is Promise-based (await it), unlike
    // Stremio's synchronous callback variant. Calling it without await yields
    // a Promise whose `.body` is undefined, so every fetch would return null.
    async function fetchJson(url, headers) {
      try {
        var res = await http_get(url, headers || DEFAULT_HEADERS);
        if (!res) return null;
        var body = typeof res === 'string' ? res : (res.body || '');
        if (!body) return null;
        return JSON.parse(body);
      } catch (e) {
        return null;
      }
    }

    function metaToItem(m, type) {
      return new mt({
        title: m.name,
        url: JSON.stringify({ id: m.imdb_id || m.id, type: type, title: m.name, year: m.releaseInfo }),
        posterUrl: m.poster || '',
        bannerUrl: m.background || '',
        description: m.description || '',
        year: parseInt(m.releaseInfo, 10) || undefined,
        score: parseFloat(m.imdbRating) || undefined,
        type: type
      });
    }

    async function getHome(cb) {
      try {
        var data = {};
        for (var i = 0; i < FEEDS.length; i++) {
          var feed = FEEDS[i];
          var json = await fetchJson(feed.url);
          if (json && Array.isArray(json.metas)) {
            var items = [];
            var metas = json.metas.slice(0, 24);
            for (var j = 0; j < metas.length; j++) {
              items.push(metaToItem(metas[j], feed.type));
            }
            if (items.length > 0) data[feed.title] = items;
          }
        }
        cb({ success: true, data: data });
      } catch (err) {
        cb({ success: false, errorCode: 'SITE_OFFLINE', message: err.message || String(err) });
      }
    }

    async function getCategoryPage(category, page, offset) {
      var feed = null;
      for (var i = 0; i < FEEDS.length; i++) {
        if (FEEDS[i].title === category) { feed = FEEDS[i]; break; }
      }
      if (!feed) return [];
      var start = Math.max(0, Number(offset) || 0);
      var url = feed.url;
      // Unfiltered catalogs accept `skip`; genre catalogs do not paginate.
      if (url.indexOf('genre=') === -1) {
        url = url.replace('.json', (start > 0 ? '&skip=' + start : '') + '.json');
        if (start > 0 && url.indexOf('&skip=') === -1) {
          url = feed.url.replace('.json', '/skip=' + start + '.json');
        }
      }
      var json = await fetchJson(url);
      var items = [];
      if (json && Array.isArray(json.metas)) {
        for (var j = 0; j < json.metas.length; j++) {
          items.push(metaToItem(json.metas[j], feed.type));
        }
      }
      return items;
    }

    async function search(query, cb) {
      try {
        var q = encodeURIComponent(String(query || '').trim());
        var types = ['movie', 'series'];
        var resList = [
          await fetchJson(CINEMETA_V3 + '/catalog/movie/top/search=' + q + '.json'),
          await fetchJson(CINEMETA_V3 + '/catalog/series/top/search=' + q + '.json')
        ];
        var results = [];
        for (var i = 0; i < resList.length; i++) {
          var json = resList[i];
          if (json && Array.isArray(json.metas)) {
            for (var j = 0; j < json.metas.length; j++) {
              results.push(metaToItem(json.metas[j], types[i]));
            }
          }
        }
        cb({ success: true, data: results });
      } catch (err) {
        cb({ success: true, data: [] });
      }
    }

    async function load(rawUrl, cb) {
      try {
        var parsed = null;
        try {
          parsed = JSON.parse(rawUrl);
        } catch (e) {
          var parts = String(rawUrl).split('|');
          parsed = { id: parts[0], type: parts[1] || 'movie' };
        }

        var id = parsed.id || parsed.imdbId;
        var type = parsed.type || 'movie';
        var json = await fetchJson(CINEMETA_V3 + '/meta/' + type + '/' + id + '.json');
        if (!json || !json.meta) {
          return cb({ success: false, errorCode: 'NOT_FOUND', message: 'Title not found' });
        }

        var m = json.meta;
        var tmdbId = m.moviedb_id || undefined;
        var cast = [];
        if (Array.isArray(m.cast)) {
          for (var i = 0; i < Math.min(m.cast.length, 15); i++) {
            cast.push(new Ht({ name: m.cast[i] }));
          }
        }

        var episodes = [];
        if (type === 'movie') {
          episodes.push(new gt({
            name: 'Full Movie',
            season: 1,
            episode: 1,
            posterUrl: m.poster || '',
            description: m.description || '',
            url: JSON.stringify({ imdbId: id, tmdbId: tmdbId, type: 'movie', title: m.name, year: m.releaseInfo || m.year })
          }));
        } else if (Array.isArray(m.videos) && m.videos.length > 0) {
          for (var k = 0; k < m.videos.length; k++) {
            var v = m.videos[k];
            episodes.push(new gt({
              name: v.title || v.name || ('Episode ' + (v.episode || v.number || (k + 1))),
              season: v.season || 1,
              episode: v.episode || v.number || (k + 1),
              posterUrl: v.thumbnail || m.poster || '',
              description: v.overview || v.description || '',
              airDate: v.released || '',
              url: JSON.stringify({
                imdbId: id,
                tmdbId: tmdbId,
                type: 'series',
                season: v.season || 1,
                episode: v.episode || v.number || (k + 1),
                title: m.name,
                epTitle: v.title || v.name
              })
            }));
          }
        } else {
          episodes.push(new gt({
            name: 'Episode 1',
            season: 1,
            episode: 1,
            posterUrl: m.poster || '',
            url: JSON.stringify({ imdbId: id, tmdbId: tmdbId, type: 'series', season: 1, episode: 1, title: m.name })
          }));
        }

        var item = new mt({
          title: m.name,
          url: rawUrl,
          posterUrl: m.poster || '',
          bannerUrl: m.background || '',
          logoUrl: m.logo || '',
          description: m.description || '',
          year: parseInt(m.releaseInfo || m.year, 10) || undefined,
          score: parseFloat(m.imdbRating) || undefined,
          type: type,
          cast: cast,
          episodes: episodes
        });

        cb({ success: true, data: item });
      } catch (err) {
        cb({ success: false, errorCode: 'PARSE_ERROR', message: err.message || String(err) });
      }
    }

    // Ask the local sidecar to resolve wing.st playlists. Tries each port in
    // the fallback range; returns the parsed JSON ({ok, results:[...]}) or null.
    // Resolves to `fallback` if `promise` has not settled within `ms`.
    function within(promise, ms, fallback) {
      return new Promise(function (resolve) {
        var done = false;
        setTimeout(function () { if (!done) { done = true; resolve(fallback); } }, ms);
        promise.then(
          function (v) { if (!done) { done = true; resolve(v); } },
          function () { if (!done) { done = true; resolve(fallback); } }
        );
      });
    }

    // The ports in the order to try them: a current sidecar (one that reports
    // its version) first. A copy left by an older app run used to sit on the
    // first port and hold every resolve for the full 15 s request timeout.
    async function sidecarPorts() {
      var current = [], other = [];
      var checks = SIDECAR_PORTS.map(function (port) {
        return within(http_get('http://127.0.0.1:' + port + '/health', { 'Accept': 'application/json' }), 1500, null)
          .then(function (res) {
            if (!res) return;
            var body = typeof res === 'string' ? res : (res.body || '');
            try {
              var h = JSON.parse(body);
              if (h && h.ok && h.ready) {
                if (h.sidecar === 'jc2' && h.version >= 4) current.push(port); else other.push(port);
              }
            } catch (e) { /* not a sidecar */ }
          });
      });
      await Promise.all(checks);
      var byOrder = function (a, b) { return SIDECAR_PORTS.indexOf(a) - SIDECAR_PORTS.indexOf(b); };
      current.sort(byOrder);
      other.sort(byOrder);
      var ordered = current.concat(other);
      return ordered.length > 0 ? ordered : SIDECAR_PORTS;
    }

    // A current sidecar answers within its own 9 s deadline plus the server
    // list fetch; past this a port is treated as wedged and the next is tried.
    var SIDECAR_RESOLVE_TIMEOUT_MS = 13000;

    // The port that answered last time. Checking all five ports first cost
    // about 1.5 s per resolve: on Windows a refused localhost connection takes
    // seconds to fail. The remembered port is tried alone first; the full
    // check runs only when it does not answer.
    var lastGoodPort = null;

    async function sidecarResolve(kind, tmdb, season, episode, title) {
      if (lastGoodPort !== null) {
        var quick = await resolveOnPorts([lastGoodPort], kind, tmdb, season, episode, title);
        if (quick !== undefined) return quick;
        lastGoodPort = null;
      }
      var ports = await sidecarPorts();
      var answer = await resolveOnPorts(ports, kind, tmdb, season, episode, title);
      return answer === undefined ? null : answer;
    }

    // Results from the first port that answers; null when a sidecar answered
    // with nothing; undefined when no port answered at all.
    async function resolveOnPorts(ports, kind, tmdb, season, episode, title) {
      for (var i = 0; i < ports.length; i++) {
        var url = 'http://127.0.0.1:' + ports[i] + '/resolve'
          + '?kind=' + encodeURIComponent(kind)
          + '&tmdb=' + encodeURIComponent(String(tmdb));
        if (kind === 'series') {
          url += '&season=' + encodeURIComponent(String(season || 1))
               + '&episode=' + encodeURIComponent(String(episode || 1));
        }
        if (title) url += '&title=' + encodeURIComponent(String(title));
        try {
          var res = await within(http_get(url, { 'Accept': 'application/json' }), SIDECAR_RESOLVE_TIMEOUT_MS, null);
          if (!res) continue;
          var body = typeof res === 'string' ? res : (res.body || '');
          if (!body) continue;
          var json = JSON.parse(body);
          if (json) lastGoodPort = ports[i];
          if (json && json.ok === false && json.error) {
            // Sidecar answered with an error; no point trying other ports.
            return null;
          }
          if (json) {
            // New shape: {ok, results:[...]}. Old shape: {ok, result:{...}}.
            var results = Array.isArray(json.results) ? json.results : (json.result ? [json.result] : []);
            if (results.length > 0) return results;
            return null;
          }
        } catch (e) { /* port down, try next */ }
      }
      return undefined;
    }

    async function resolveTmdb(type, imdbId) {
      if (!imdbId) return null;
      try {
        var meta = await fetchJson(CINEMETA_V3 + '/meta/' + type + '/' + imdbId + '.json');
        if (meta && meta.meta && meta.meta.moviedb_id) return meta.meta.moviedb_id;
      } catch (e) {}
      return null;
    }

    async function loadStreams(rawUrl, cb) {
      try {
        var parsed = null;
        try {
          parsed = JSON.parse(rawUrl);
        } catch (e) {
          var parts = String(rawUrl).split('|');
          parsed = {
            imdbId: parts[0],
            type: parts[1] || 'movie',
            season: parseInt(parts[2], 10) || 1,
            episode: parseInt(parts[3], 10) || 1
          };
        }

        var imdbId = parsed.imdbId || parsed.id;
        var type = parsed.type === 'series' ? 'series' : 'movie';
        var season = parsed.season || 1;
        var episode = parsed.episode || 1;
        var title = parsed.title || imdbId;
        var tmdbId = parsed.tmdbId;

        if (!tmdbId && imdbId) {
          tmdbId = await resolveTmdb(type, imdbId);
        }
        if (!tmdbId) {
          return cb({ success: true, data: [] });
        }

        var results = await sidecarResolve(type, tmdbId, season, episode, title);
        if (!results || results.length === 0) {
          return cb({ success: true, data: [] });
        }

        var UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';
        var streams = [];
        for (var i = 0; i < results.length; i++) {
          var r = results[i];
          if (!r || !r.playlist) continue;
          streams.push(new Nt({
            url: r.playlist,
            source: 'JC2/' + (r.server || 'wing.st'),
            name: 'JC2 ' + (r.server || '') + (i === 0 ? ' (best)' : ''),
            providerName: 'JC2',
            // The sidecar says which headers its CDN needs (the site's
            // Origin/Referer); without them some CDNs answer 404.
            headers: Object.assign({ 'User-Agent': UA }, r.headers || {
              'Origin': 'https://cinejoy.pk',
              'Referer': 'https://cinejoy.pk/'
            }),
            protocol: 'hls',
            quality: 1080,
            type: 'hls',
            isM3U8: true
          }));
        }

        cb({ success: true, data: streams });
      } catch (err) {
        cb({ success: false, errorCode: 'RESOLVE_ERROR', message: err.message || String(err) });
      }
    }

    function getSettings() {
      return { settings: [] };
    }

    globalThis.getHome = getHome;
    globalThis.getCategoryPage = getCategoryPage;
    globalThis.search = search;
    globalThis.load = load;
    globalThis.loadStreams = loadStreams;
    globalThis.getSettings = getSettings;
  })();
})();
Object.assign(globalThis, PluginModule);
