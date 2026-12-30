/* JSON requests over argv, JSON responses on stdout. No UI automation/settings changes. */
ObjC.import('Foundation');
ObjC.import('iTunesLibrary');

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
        if (libraries.length !== 1 || String(libraries[0].persistentID()).toUpperCase() !== request.libraryID)
            throw Error('Music library changed or unavailable');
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
    function lookup(id) {
        if (!/^[0-9A-F]{16}$/i.test(id)) throw Error('Invalid Music track ID');
        var rows = library().tracks.whose({persistentID:id})();
        if (!Array.isArray(rows) || rows.length > 1) throw Error('Cannot verify registration');
        if (!rows.length) return [];
        // A cloud or inaccessible track is not a confirmed deletion.
        return [findTrack(id)];
    }
    function findTrack(id) {
        required(id, 'Track ID');
        var found = library().fileTracks.whose({persistentID: id})();
        if (found.length !== 1) throw Error('Expected a unique track ID. ' + id + ' (' + found.length + ' matches)');
        if (String(found[0].persistentID()) !== id) throw Error('Music returned another track');
        return found[0];
    }
    function removeStaleMembers(playlist, id, prior) {
        if (!prior || prior === id) return;
        var stale = playlist.fileTracks.whose({persistentID:prior})();
        while (stale.length) {
            if (String(stale[0].persistentID()) !== prior || lookup(prior).length ||
                !playlist.fileTracks.whose({persistentID:id})().length) throw Error('Playlist changed');
            findTrack(id);
            music.delete(stale[0]);
            var next = playlist.fileTracks.whose({persistentID:prior})();
            if (next.length >= stale.length) throw Error('Cannot verify playlist change');
            stale = next;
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
        library();
        var matches = request.previous ? lookup(request.previous) : [];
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
        // Cleanup after an uncertain add only. Never use locations for deduplication.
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
        if (request.previous && lookup(request.previous).length) throw Error('Previous registration returned');
        var added = step('Add to Music', function() { return music.add([Path(path)], {to: library()}); });
        var track = Array.isArray(added) ? added[0] : added;
        if (!track) throw Error('Music returned no registered track');
        var id = step('Read registered track ID', function() { return String(track.persistentID()); });
        var verified = step('Find registered track again', function() { return findTrack(id); });
        if (request.title && String(verified.name()) !== request.title) throw Error('Cannot confirm imported title');
        return JSON.stringify(info(verified));
    }
    if (request.action === 'playlist') return step('Add to playlist', function() {
        var track = step('Locate track', function() { return findTrack(required(request.id, 'Track ID')); });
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
        if (request.previous) step('Remove superseded entries', function() { removeStaleMembers(playlist, id, request.previous); });
        return step('Verify membership', function() {
            if (playlist.fileTracks.whose({persistentID: id})().length === 0) throw Error('Cannot verify addition to playlist');
            return JSON.stringify({id: String(playlist.persistentID()), name: String(playlist.name()), trackID: id, added: members.length === 0});
        });
    });
    throw Error('Unsupported Music operation. ' + request.action);
}
