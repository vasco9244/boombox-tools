/* JSON requests over argv, JSON responses on stdout. No UI automation/settings changes. */
ObjC.import('Foundation');
ObjC.import('iTunesLibrary');

function isFileMarker(marker) { return /^boombox-tools:file:[a-f0-9]{64}$/.test(marker); }
function normalizedComment(value) { return String(value == null ? '' : value).replace(/\r\n?/g, '\n'); }
function matchesMarker(comment, marker) {
    if (!isFileMarker(marker)) return String(comment) === marker;
    var lines = normalizedComment(comment).split('\n');
    return lines[lines.length - 1] === marker;
}

// File imports append a hash to the comment. A video marker occupies the
// whole comment and contains the site and video ID.
function playlistMarkers(request) {
    var markers = request.videoMarkers;
    if (markers === undefined) {
        if (request.marker === undefined) return [];
        if (typeof request.marker !== 'string' || !isFileMarker(request.marker)) throw Error('Invalid file import ID');
        return [request.marker];
    }
    if (request.marker !== undefined || !Array.isArray(markers) || markers.length !== 1)
        throw Error('Invalid video import IDs');
    var canonical = markers[0];
    if (typeof canonical !== 'string' || !/^boombox-tools:[^:\r\n]+:.+$/.test(canonical) || isFileMarker(canonical))
        throw Error('Invalid video import ID');
    return markers;
}

function matchesAnyMarker(comment, markers) {
    return markers.some(function(marker) { return matchesMarker(comment, marker); });
}

function run(argv) {
    if (argv.length !== 1) throw Error('Supply a single JSON request');
    var request = JSON.parse(argv[0]);
    var music = Application('Music');

    function text(value) {
        if (value === null || value === undefined) return null;
        return String(value);
    }
    function required(value, name) {
        if (typeof value !== 'string' || value.length === 0) throw Error(name + ' is empty');
        return value;
    }
    function library() {
        var libraries = music.libraryPlaylists();
        if (libraries.length === 0) throw Error('Music library unavailable');
        return libraries[0];
    }
    function info(track) {
        var location = track.location();
        return {id: String(track.persistentID()), location: text(location), title: String(track.name())};
    }
    function step(label, fn) {
        try { return fn(); }
        catch (error) { throw Error(label + ': ' + String(error)); }
    }
    function findMarker(marker, playlist) {
        // Ask Music to select only candidates before reading individual comments.
        // Do not enumerate every file track or treat a failed query as zero matches.
        return step('Lookup by import ID', function() {
            var candidates;
            var files = (playlist || library()).fileTracks;
            if (isFileMarker(marker)) {
                candidates = files.whose({comment: {_contains: marker}})();
            } else {
                candidates = files.whose({comment: marker})();
            }
            return candidates.filter(function(t) { return matchesMarker(t.comment(), marker); });
        });
    }
    function findTrack(id) {
        required(id, 'Track ID');
        var found = library().fileTracks.whose({persistentID: id})();
        if (found.length !== 1) throw Error('Expected a unique track ID. ' + id + ' (' + found.length + ' matches)');
        return found[0];
    }
    function removeStaleMembers(playlist, id, markers) {
        function staleMembers() {
            var matches = [];
            markers.forEach(function(marker) { matches = matches.concat(findMarker(marker, playlist)); });
            return matches.filter(function(t) { return String(t.persistentID()) !== id; });
        }
        var stale = staleMembers();
        while (stale.length) {
            // Address the occurrence inside the ordinary destination playlist.
            // Re-read after each delete: Music may have changed the collection.
            if (String(playlist.class()) !== 'userPlaylist' || String(playlist.specialKind()) !== 'none')
                throw Error('A standard playlist is required to remove superseded entries');
            var oldID = String(stale[0].persistentID());
            var member = playlist.fileTracks.byId(stale[0].id());
            if (String(member.persistentID()) !== oldID || !matchesAnyMarker(member.comment(), markers) ||
                library().tracks.whose({persistentID: oldID})().length !== 0)
                throw Error('Ambiguous superseded entry');
            var current = playlist.fileTracks.whose({persistentID: id})();
            if (!current.length || !matchesAnyMarker(current[0].comment(), markers) ||
                !matchesAnyMarker(findTrack(id).comment(), markers))
                throw Error('Cannot verify the registered track in the playlist');
            music.delete(member);
            var remaining = staleMembers();
            if (remaining.length >= stale.length) throw Error('Cannot verify removal of the superseded entry from the playlist');
            stale = remaining;
        }
    }
    function playlistByName(name) {
        required(name, 'Playlist name');
        var found = music.userPlaylists.whose({name: name})().filter(function(p) { return String(p.name()) === name; });
        if (found.length > 1) throw Error('Ambiguous playlist name. ' + name);
        if (found.length === 0) return null;
        var playlist = found[0];
        // user playlists includes folder playlists. Class names in JXA are camelCase.
        var kind = String(playlist.class());
        if (kind === 'folderPlaylist' || kind === 'folder playlist') throw Error('Cannot add tracks to a folder. ' + name);
        if (playlist.smart()) throw Error('Cannot add tracks to a smart playlist. ' + name);
        if (playlist.genius()) throw Error('Cannot add tracks to a Genius playlist. ' + name);
        return playlist;
    }
    function mediaFolder() {
        var lib = $.ITLibrary.libraryWithAPIVersionError('1.0', null);
        if (!lib || lib.isNil()) throw Error('Cannot open Music library API');
        var url = lib.mediaFolderLocation;
        if (!url || url.isNil()) {
            var preferences = $.NSUserDefaults.alloc.initWithSuiteName('com.apple.Music');
            var configured = preferences.stringForKey('media-folder-url');
            if (!configured || configured.isNil()) throw Error('Cannot find the Music media folder');
            url = $.NSURL.URLWithString(configured);
        }
        if (!url || url.isNil() || !url.isFileURL) throw Error('Cannot find the Music media folder');
        return ObjC.unwrap(url.path);
    }

    if (request.action === 'inspect') {
        var marker = required(request.marker, 'Import marker');
        var matches = findMarker(marker);
        var playlist = request.playlist ? step('Playlist lookup', function() { return playlistByName(request.playlist); }) : null;
        return JSON.stringify({
            mediaFolder: step('Read media folder', mediaFolder),
            tracks: step('Read registered track', function() { return matches.map(info); }),
            playlist: playlist ? step('Read playlist', function() { return {id: String(playlist.persistentID()), name: String(playlist.name())}; }) : null
        });
    }
    if (request.action === 'references') return step('Location lookup', function() {
        function canonical(path) { return ObjC.unwrap($(path).stringByResolvingSymlinksInPath.precomposedStringWithCanonicalMapping); }
        var desired = canonical(required(request.path, 'Location'));
        // Pathの等値によるwhoseはMusicの版により不安定なため、位置をまとめて取得して照合する。
        var all = library().fileTracks();
        var result = [];
        for (var i = 0; i < all.length; i++) {
            var location = text(all[i].location());
            if (location && canonical(location) === desired) result.push(info(all[i]));
        }
        return JSON.stringify(result);
    });
    if (request.action === 'status') return step('Verify registration', function() { return JSON.stringify(info(findTrack(required(request.id, 'Track ID')))); });
    if (request.action === 'add') {
        var path = required(request.path, 'Audio file');
        var marker = required(request.marker, 'Import marker');
        // Recheck immediately before add. The calling command also holds an interprocess lock.
        var existing = findMarker(marker);
        if (existing.length > 1) throw Error('Duplicate import IDs');
        if (existing.length === 1) return JSON.stringify(info(existing[0]));
        var fileComment = isFileMarker(marker) ? required(request.comment, 'Registration comment') : marker;
        var fileTitle = isFileMarker(marker) ? required(request.title, 'Track title') : null;
        if (!matchesMarker(fileComment, marker)) throw Error('Incorrect ID in registration comment');
        var added = step('Add to Music', function() { return music.add([Path(path)], {to: library()}); });
        var track = Array.isArray(added) ? added[0] : added;
        if (!track) throw Error('Music returned no registered track');
        step('Tag registered track', function() {
            if (normalizedComment(track.comment()) !== normalizedComment(fileComment)) track.comment = fileComment;
            if (fileTitle !== null && String(track.name()) !== fileTitle) track.name = fileTitle;
        });
        var id = step('Read registered track ID', function() { return String(track.persistentID()); });
        var verified = step('Find registered track again', function() { return findTrack(id); });
        return step('Verify result', function() {
            if (!matchesMarker(verified.comment(), marker)) throw Error('Cannot verify ID after import');
            if (fileTitle !== null && (normalizedComment(verified.comment()) !== normalizedComment(fileComment) || String(verified.name()) !== fileTitle)) throw Error('Cannot verify title or comment after import');
            return JSON.stringify(info(verified));
        });
    }
    if (request.action === 'playlist') return step('Add to playlist', function() {
        var track = step('Locate track', function() { return findTrack(required(request.id, 'Track ID')); });
        var markers = playlistMarkers(request);
        if (markers.length && !matchesAnyMarker(track.comment(), markers))
            throw Error('Track and import ID disagree');
        var name = required(request.name, 'Playlist name');
        var playlist = step('Find destination playlist', function() { return playlistByName(name); });
        if (!playlist) {
            // Use the object's make command rather than inserting it into
            // the application-level userPlaylists collection.
            step('Create playlist', function() {
                music.UserPlaylist({name: name}).make();
            });
            playlist = step('Find new playlist', function() { return playlistByName(name); });
            if (!playlist) throw Error('Cannot verify playlist creation. ' + name);
        }
        var id = String(track.persistentID());
        var members = step('Check membership', function() { return playlist.fileTracks.whose({persistentID: id})(); });
        if (members.length === 0) step('Add member', function() { track.duplicate({to: playlist}); });
        if (markers.length) step('Remove superseded entries', function() { removeStaleMembers(playlist, id, markers); });
        return step('Verify membership', function() {
            if (playlist.fileTracks.whose({persistentID: id})().length === 0) throw Error('Cannot verify addition to playlist');
            return JSON.stringify({id: String(playlist.persistentID()), name: String(playlist.name()), trackID: id, added: members.length === 0});
        });
    });
    throw Error('Unsupported Music operation. ' + request.action);
}
