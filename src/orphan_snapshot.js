function orphanSnapshot(music, checkOnly) {
    var step = 'playlists', timing = {}, lastNotice = Date.now();
    function measure(key, work) {
        var begin = Date.now();
        try { return work(); } finally {
            var stat = timing[key] || {calls: 0, milliseconds: 0};
            stat.calls++;
            stat.milliseconds += Math.max(0, Date.now() - begin);
            timing[key] = stat;
        }
    }
    function requireValue(ok) { if (!ok) throw {status: 'invalid'}; }
    function unchanged(ok) { if (!ok) throw {status: 'changed'}; }
    function identifier(value) {
        requireValue(typeof value === 'string' && /^[0-9a-fA-F]{16}$/.test(value) && value !== '0000000000000000');
        return value.toUpperCase();
    }
    function text(value) {
        requireValue(typeof value === 'string');
        return value;
    }
    function location(value) {
        if (value === null) return '';
        requireValue(value !== undefined && !Array.isArray(value));
        var path = String(value);
        requireValue(path[0] === '/' && path.indexOf('\u0000') === -1);
        return path;
    }
    function number(value) {
        if (value === null) return 0;
        requireValue(Number.isSafeInteger(value) && value >= 0);
        return value;
    }
    function column(group, property, count) {
        step = property;
        var values = group[property]();
        requireValue(Array.isArray(values) && values.length === count);
        return values;
    }
    function inventory() {
        step = 'playlists';
        var libraries = music.libraryPlaylists();
        requireValue(Array.isArray(libraries) && libraries.length === 1);
        var libraryID = identifier(libraries[0].persistentID());
        var playlists = music.playlists();
        requireValue(Array.isArray(playlists) && playlists.length > 0 && playlists.length === music.playlists.length);
        var ids = column(music.playlists, 'persistentID', playlists.length).map(identifier);
        requireValue(new Set(ids).size === ids.length && ids.indexOf(libraryID) !== -1);
        return {libraryID: libraryID, playlists: playlists, ids: ids};
    }
    function fileLocations(playlist, ids, indices, cache) {
        // Only the first pass can use the original all-file collection.
        // During verification a track may have changed after tracks.class().
        var direct = !cache || indices.length !== ids.length;
        var files = direct ? playlist.fileTracks : playlist.tracks;
        if (cache) requireValue(files.length === indices.length);
        else unchanged(files.length === indices.length);
        if (!indices.length) return [];
        var fileIDs = direct ? column(files, 'persistentID', indices.length).map(identifier) : ids;
        if (direct) indices.forEach(function (index, j) { unchanged(fileIDs[j] === ids[index]); });
        function readPaths() {
            return measure('fileColumn', function () { return column(files, 'location', indices.length).map(location); });
        }
        // A shared track can be retargeted between two playlists even
        // when both identifiers stay unchanged. Verify each occurrence.
        if (!cache) return readPaths();
        var keys = column(files, 'databaseID', indices.length);
        keys.forEach(function (db) { requireValue(Number.isSafeInteger(db) && db > 0); });
        // Music's dictionary defines database ID as the shared track data
        // across playlists. Never infer a location from a persistent ID alone.
        // Only reuse a direct read in this pass. Any new key (including a
        // playlist-only track) requires a fresh column for the entire list.
        if (keys.every(function (db) { return cache.has(db); })) {
            return keys.map(function (db, i) {
                unchanged(cache.get(db).id === fileIDs[i]);
                return cache.get(db).path;
            });
        }
        var paths = readPaths();
        keys.forEach(function (db, j) {
            var prior = cache.get(db);
            if (prior) unchanged(prior.id === fileIDs[j] && prior.path === paths[j]);
            cache.set(db, {id: fileIDs[j], path: paths[j]});
        });
        return paths;
    }
    function members(playlist, id, expected, cache) {
        unchanged(identifier(playlist.persistentID()) === id);
        var tracks = playlist.tracks, count = tracks.length;
        requireValue(Number.isSafeInteger(count) && count >= 0);
        var ids = count ? column(tracks, 'persistentID', count).map(identifier) : [];
        // A shared track has no location property. Asking for that column on
        // the whole mixed collection fails (-1728), including every file row.
        // Account for each occurrence before matching the typed collection.
        var types = count ? column(tracks, 'class', count) : [];
        var fileRows = [], paths = ids.map(function () { return ''; });
        types.forEach(function (type, i) {
            if (type === 'fileTrack') fileRows.push(i);
            else requireValue(type === 'sharedTrack' || type === 'URLTrack' || type === 'urlTrack');
        });
        if (fileRows.length || expected) {
            var locations = measure('locations', function () { return fileLocations(playlist, ids, fileRows, cache); });
            fileRows.forEach(function (index, j) {
                paths[index] = locations[j];
            });
        }
        if (expected) {
            unchanged(expected.count === count);
            expected.rows.forEach(function (row, i) {
                unchanged(row.id === ids[i] && row.path === paths[i]);
            });
            return;
        }
        var rows = ids.map(function (item, i) { return {id: item, path: paths[i]}; });
        var group = {id: id, count: count, rows: rows};
        if (!checkOnly) {
            group.name = text(playlist.name());
            step = 'playlistKind';
            group.kind = text(playlist.class());
            var special = playlist.specialKind();
            if (special !== null && special !== 'none') group.kind += '/' + text(special);
            if (group.kind === 'userPlaylist' && playlist.smart()) group.kind += '/smart';
            if (count) {
                var titles = column(tracks, 'name', count);
                var albums = column(tracks, 'album', count);
                var discs = column(tracks, 'discNumber', count);
                var numbers = column(tracks, 'trackNumber', count);
                var clouds = column(tracks, 'cloudStatus', count);
                rows.forEach(function (row, i) {
                    row.title = text(titles[i]);
                    row.album = albums[i] === null ? '' : text(albums[i]);
                    row.disc = number(discs[i]);
                    row.track = number(numbers[i]);
                    row.cloud = clouds[i] !== null && text(clouds[i]) !== 'unknown';
                });
            }
        }
        return group;
    }
    function pass(previous) {
        var current = inventory();
        if (previous) unchanged(current.libraryID === previous.libraryID && current.ids.length === previous.ids.length);
        var cache = previous ? null : new Map();
        current.groups = current.playlists.map(function (p, i) {
            if (previous) unchanged(current.ids[i] === previous.ids[i]);
            if (Date.now() - lastNotice >= 10000) {
                var english = false;
                try { english = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey('BOOMBOX_UI')) === 'en'; } catch (_) {}
                console.log((english ? 'INFO Checking playlists ' : 'INFO プレイリスト照合 ') + (previous ? '2' : '1') + '/2（' + (i+1) + '/' + current.ids.length + '）');
                lastNotice = Date.now();
            }
            return members(p, current.ids[i], previous && previous.groups[i], cache);
        });
        return current;
    }
    try {
        var start = measure('playlistPass', function () { return pass(null); });
        // The verification pass never uses a location cache. Check
        // the inventory once more after the last playlist has been read.
        measure('playlistPass', function () { pass(start); });
        var end = inventory();
        unchanged(end.libraryID === start.libraryID && end.ids.length === start.ids.length &&
            end.ids.every(function (id, i) { return id === start.ids[i]; }));
        return {status: 'ok', libraryID: start.libraryID, count: start.groups.length, groups: start.groups, timing: timing};
    } catch (error) {
        if (error.status === 'invalid' || error.status === 'changed') return {status: error.status, step: step, timing: timing};
        if (error.errorNumber === -1743 || error.errorNumber === -1744) return {status: 'denied', timing: timing};
        if (error.errorNumber === -1712) return {status: 'timeout', timing: timing};
        return {status: 'failed', step: step, code: Number.isInteger(error.errorNumber) ? error.errorNumber : null, timing: timing};
    }
}

function run(argv) {
    return JSON.stringify(orphanSnapshot(Application('Music'), argv[0] === 'check'));
}
