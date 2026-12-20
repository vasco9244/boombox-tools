// Run the actual JXA bridge against a deterministic Music model; no Apple Events.
ObjC.import('Foundation');
function run(argv) {
    var source = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null));
    var tracks = [], playlists = [], addCount = 0, duplicates = 0, queryFailure = false, lostDuplicate = false;
    var nextDatabaseID = 1, lostDelete = false;
    function check(ok, label) { if (!ok) throw Error('FAIL ' + label); console.log('PASS ' + label); }
    function reject(label, fn) { var failed = false; try { fn(); } catch (_) { failed = true; } check(failed, label); }
    function collection(get) {
        var result = function () { if (queryFailure) throw Error('query failed'); return get(); };
        result.whose = function (query) { return function () {
            return result().filter(function (item) {
                return Object.keys(query).every(function (key) {
                    var value = item[key](), wanted = query[key];
                    return typeof wanted === 'object' ? value.indexOf(wanted._contains) !== -1 : value === wanted;
                });
            });
        }; };
        return result;
    }
    function track(id, path, comment, title) {
        var dbID = nextDatabaseID++;
        var t = {persistentID: function () { return id; }, id: function () { return dbID; }, location: function () { return path; }};
        Object.defineProperty(t, 'comment', {get: function () { return function () { return comment; }; }, set: function(v) { comment = v; }});
        Object.defineProperty(t, 'name', {get: function () { return function () { return title; }; }, set: function(v) { title = v; }});
        t.duplicate = function (request) { duplicates++; request.to.members.push(t); if (lostDuplicate) throw Error('lost response'); };
        return t;
    }
    function playlist(name, kind, smart, genius) {
        var p = {members: [], persistentID: function () { return 'P' + name; }, name: function () { return name; },
            class: function () { return kind || 'userPlaylist'; }, specialKind: function () { return 'none'; },
            smart: function () { return !!smart; }, genius: function () { return !!genius; }};
        p.fileTracks = collection(function () { return p.members; });
        // Model a specifier bound to this playlist. The same track may also belong to other lists.
        p.fileTracks.byId = function (id) {
            var found = p.members.filter(function (t) { return t.id() === id; })[0];
            if (!found) throw Error('missing playlist member');
            var ref = Object.create(found);
            ref.removeMembership = function () {
                var pos = p.members.indexOf(found);
                if (pos < 0) throw Error('missing playlist member');
                p.members.splice(pos, 1);
            };
            return ref;
        };
        return p;
    }
    var library = {fileTracks: collection(function () { return tracks; })};
    library.tracks = library.fileTracks;
    var music = {libraryPlaylists: function () { return [library]; }, userPlaylists: collection(function () { return playlists; }),
        add: function (paths) { addCount++; var t = track('T' + addCount, paths[0], '', 'untitled'); tracks.push(t); return [t]; },
        delete: function (ref) {
            if (!ref.removeMembership) throw Error('refusing to delete outside a playlist');
            ref.removeMembership();
            if (lostDelete) throw Error('lost deletion response');
        },
        UserPlaylist: function (values) { return {make: function () { playlists.push(playlist(values.name)); }}; }};
    var fakeDollar = function (value) { return {stringByResolvingSymlinksInPath: {precomposedStringWithCanonicalMapping: value.normalize('NFC')}}; };
    fakeDollar.ITLibrary = {libraryWithAPIVersionError: function () { return {isNil: function () { return false; },
        mediaFolderLocation: {isNil: function () { return false; }, isFileURL: true, path: '/media'}}; }};
    var bridge = new Function('Application', 'ObjC', '$', 'Path', source + '\nreturn run;')(
        function (name) { check(name === 'Music', 'Music application selection'); return music; },
        {import: function () {}, unwrap: function (value) { return value; }}, fakeDollar, function (path) { return path; });
    function request(action, values) { values.action = action; return JSON.parse(bridge([JSON.stringify(values)])); }
    var marker = 'boombox-tools:file:' + 'a'.repeat(64);
    tracks.push(track('OLD', '/media/old.m4a', 'original\r\n\r\n' + marker, 'Old'));
    tracks.push(track('FALSE', '/media/unrelated.m4a', marker + '\nother text', 'Other'));
    check(request('inspect', {marker: marker}).tracks.length === 1, 'only final marker line matches; legacy blank line retained');
    check(request('add', {path: '/media/new.m4a', marker: marker}).id === 'OLD' && addCount === 0, 'registered file not duplicated');
    queryFailure = true;
    reject('failed lookup never becomes absent', function () { request('add', {path: '/media/new.m4a', marker: marker}); });
    queryFailure = false;
    var second = 'boombox-tools:file:' + 'b'.repeat(64);
    var added = request('add', {path: '/media/new.m4a', marker: second, comment: 'original\n' + second, title: '日本語'});
    check(added.title === '日本語' && tracks[2].comment() === 'original\n' + second, 'file title and comment verified after registration');
    check(request('playlist', {id: added.id, name: 'Test'}).added, 'playlist created and track added');
    check(!request('playlist', {id: added.id, name: 'Test'}).added && duplicates === 1, 'playlist retry idempotent');
    lostDuplicate = true;
    reject('playlist result lost', function () { request('playlist', {id: added.id, name: 'Lost'}); });
    lostDuplicate = false;
    check(!request('playlist', {id: added.id, name: 'Lost'}).added && duplicates === 2, 'playlist recovery after lost response');

    // Music can retain the old, playlist-only track after its library entry is removed.
    var current = tracks[2];
    var stale = track('STALE', '/media/old-copy.m4a', 'old comment\r\n' + second, current.name());
    var nearMatch = track('OTHER', '/media/same-title.m4a', second + '\nother text', current.name());
    var left = tracks[0], right = tracks[1];
    function withMembers(name, members) {
        var p = playlist(name);
        p.members = members.slice();
        playlists.push(p);
        return p;
    }
    function ids(items) { return items.map(function (t) { return t.persistentID(); }).join(','); }
    function attach(p) { return request('playlist', {id: current.persistentID(), name: p.name(), marker: second}); }
    var untouched = withMembers('Unrelated list', [stale, nearMatch]);
    var retained = withMembers('Retained old ID', [left, stale, nearMatch, right]);
    attach(retained);
    var expectedOrder = ids([left, nearMatch, right, current]);
    check(ids(retained.members) === expectedOrder, 'append current track once, removing only stale memberships');
    attach(retained);
    check(ids(retained.members) === expectedOrder, 'repeat import after replacement keeps the same membership');
    var legacy = withMembers('Previously duplicated', [left, stale, nearMatch, right, current]);
    attach(legacy);
    check(ids(legacy.members) === expectedOrder, 'repair an old and a current entry without moving current or unrelated tracks');
    var repeated = withMembers('Intentional current repeats', [current, nearMatch, current, stale]);
    attach(repeated);
    check(ids(repeated.members) === ids([current, nearMatch, current]), 'keep intentional repeats of the current library track');
    var retry = withMembers('Lost deletion result', [left, stale, right, current]);
    lostDelete = true;
    reject('lost deletion response reported', function () { attach(retry); });
    lostDelete = false;
    attach(retry);
    check(ids(retry.members) === ids([left, right, current]), 'retry after lost deletion response is idempotent');
    var lostAdd = withMembers('Lost insertion result', [stale, right]);
    lostDuplicate = true;
    reject('lost insertion response reported during reconciliation', function () { attach(lostAdd); });
    lostDuplicate = false;
    check(lostAdd.members.indexOf(stale) !== -1, 'retain stale membership until insertion is confirmed');
    attach(lostAdd);
    check(ids(lostAdd.members) === ids([right, current]), 'retry after lost insertion result retains one current entry');
    var wrongMarker = withMembers('Wrong requested marker', [left, current]);
    reject('mismatched current track and requested file marker rejected', function () {
        request('playlist', {id: current.persistentID(), name: wrongMarker.name(), marker: marker});
    });
    check(ids(wrongMarker.members) === ids([left, current]), 'wrong file marker leaves playlist unchanged');
    var live = withMembers('Conflicting library tracks', [stale, current]);
    tracks.push(stale);
    reject('old ID still in library rejected', function () { attach(live); });
    check(ids(live.members) === ids([stale, current]), 'both live library tracks retained');
    tracks.pop();
    var special = withMembers('Special playlist', [stale, current]);
    special.specialKind = function () { return 'purchasedMusic'; };
    reject('refuse stale removal from a special playlist', function () { attach(special); });
    check(ids(special.members) === ids([stale, current]), 'preserve special playlist members');
    var byID = withMembers('ID-only importer', [stale]);
    request('playlist', {id: current.persistentID(), name: byID.name()});
    check(ids(byID.members) === ids([stale, current]), 'ID-only imports retain existing membership semantics');
    check(ids(untouched.members) === 'STALE,OTHER' && tracks.indexOf(current) !== -1 && tracks.length === 3,
        'membership repair is scoped to one playlist and leaves the library intact');

    playlists.push(playlist('Test'));
    reject('duplicate playlist names rejected', function () { request('playlist', {id: added.id, name: 'Test'}); });
    [['Folder', 'folderPlaylist', false, false], ['Smart', 'userPlaylist', true, false], ['Genius', 'userPlaylist', false, true]].forEach(function (v) {
        playlists.push(playlist.apply(null, v));
        reject(v[0] + ' rejected before adding', function () { request('playlist', {id: added.id, name: v[0]}); });
    });
    var videoMarker = 'boombox-tools:niconico:sample';
    var editedComment = track('VIDEO', '/media/video.m4a', videoMarker + '\nextra', 'Video');
    tracks.push(editedComment);
    check(request('inspect', {marker: videoMarker}).tracks.length === 0, 'video comment requires exact match');
    var videoMarkers = [videoMarker];
    var oldVideo = track('PREVIOUS', '/media/previous.m4a', videoMarker, 'Video');
    var anotherVideo = track('PRIOR', '/media/prior.m4a', videoMarker, 'Video');
    var sameIDOtherSite = track('OTHER_SITE', '/media/elsewhere.m4a', 'boombox-tools:bilibili:sample', 'Video');
    var otherVideoList = withMembers('Other video list', [oldVideo, anotherVideo]);
    var videoList = withMembers('Retained video entries', [oldVideo, sameIDOtherSite, anotherVideo, editedComment]);
    var registeredVideo = request('add', {path: '/media/reimport.m4a', marker: videoMarker});
    function attachVideo() { return request('playlist', {id: registeredVideo.id, name: videoList.name(), videoMarkers: videoMarkers}); }
    check(attachVideo().added && ids(videoList.members) === 'OTHER_SITE,VIDEO,' + registeredVideo.id,
        'video reimport appends current ID once and removes stale entries with the same marker');
    check(!attachVideo().added && ids(videoList.members) === 'OTHER_SITE,VIDEO,' + registeredVideo.id, 'repeated video URL keeps membership and order');
    reject('a second video identity cannot be supplied', function () {
        request('playlist', {id: registeredVideo.id, name: videoList.name(), videoMarkers: [videoMarker, 'boombox-tools:other:sample']});
    });
    var registeredTrack = tracks.filter(function(t) { return t.persistentID() === registeredVideo.id; })[0];
    videoList.members = [oldVideo, registeredTrack, sameIDOtherSite, anotherVideo, editedComment];
    check(!attachVideo().added && ids(videoList.members) === registeredVideo.id + ',OTHER_SITE,VIDEO',
        'repair existing video duplicates in place using the same exact marker');
    check(ids(otherVideoList.members) === 'PREVIOUS,PRIOR', 'other video playlists retain their own entries');
    var singleMarker = 'boombox-tools:youtube:Ab_0CD-EFG9';
    var oldEntry = track('OLD_ENTRY', '/media/old-entry.m4a', singleMarker, 'Video');
    var newEntry = request('add', {path: '/media/new-entry.m4a', marker: singleMarker});
    var singleMarkerList = withMembers('Existing video duplicate', [oldEntry, tracks[tracks.length - 1], right]);
    request('playlist', {id: newEntry.id, name: singleMarkerList.name(), videoMarkers: [singleMarker]});
    check(ids(singleMarkerList.members) === newEntry.id + ',' + right.persistentID(), 'single video marker repairs an existing duplicate');
    reject('mismatched video identity rejected', function () {
        request('playlist', {id: newEntry.id, name: otherVideoList.name(), videoMarkers: videoMarkers});
    });
    check(ids(otherVideoList.members) === 'PREVIOUS,PRIOR', 'mismatched video identity leaves playlist intact');
    reject('file and video marker modes are mutually exclusive', function () {
        request('playlist', {id: current.persistentID(), name: retained.name(), marker: second, videoMarkers: videoMarkers});
    });
    tracks.push(track('REF', '/media/ガ.m4a', '', 'Reference'));
    check(request('references', {path: '/media/ガ.m4a'}).length === 1, 'reference Unicode normalization');
    queryFailure = true;
    reject('reference lookup failure propagated', function () { request('references', {path: '/media/ガ.m4a'}); });
    return 'Music bridge tests passed (mock only)';
}
