// Read-only Music queries. The selected album name only scopes the search.
// Its membership and order are resolved by the shared Swift selector.
ObjC.import('Foundation');

function albumSnapshot(music, request) {
    function requireResponse(valid) {
        if (!valid) throw {invalidResponse: true};
    }
    function idsFrom(group) {
        var ids = group.persistentID();
        requireResponse(Array.isArray(ids));
        return ids.map(function (id) {
            requireResponse(typeof id === 'string' && /^[0-9A-Fa-f]{16}$/.test(id));
            return id.toUpperCase();
        });
    }
    try {
        var libraries = music.libraryPlaylists();
        requireResponse(Array.isArray(libraries) && libraries.length === 1);
        var library = libraries[0].tracks;
        var group = library.whose({album: request.album});
        var ids = idsFrom(group);
        var rows = ids.map(function (id) { return {id: id}; });
        function column(field, property, convert) {
            if (!ids.length) return;
            var values = group[property]();
            requireResponse(Array.isArray(values) && values.length === ids.length);
            rows.forEach(function (row, i) {
                requireResponse(values[i] !== undefined);
                row[field] = convert ? convert(values[i]) : values[i];
            });
        }
        function blank(value) { return value === null ? '' : value; }
        function zero(value) { return value === null ? 0 : value; }
        column('album', 'album');
        column('title', 'name');
        column('artist', 'artist', blank);
        column('albumArtist', 'albumArtist', blank);
        column('compilation', 'compilation', function (value) {
            requireResponse(typeof value === 'boolean');
            return value;
        });
        column('disc', 'discNumber', zero);
        column('track', 'trackNumber', zero);
        column('sampleRate', 'sampleRate', zero);
        column('start', 'start', zero);
        column('finish', 'finish', zero);
        column('duration', 'duration');
        column('mediaKind', 'mediaKind');
        column('location', 'location', function (value) {
            requireResponse(!Array.isArray(value));
            return value === null ? '' : String(value);
        });

        var found = new Set(ids);
        var checks = [];
        request.ids.forEach(function (id) {
            if (found.has(id)) return;
            // Never substitute an empty array for a failed Apple Event.
            var matches = library.whose({persistentID: id})();
            requireResponse(Array.isArray(matches));
            checks.push({id: id, count: matches.length});
        });
        // Bulk property reads must describe the same rows, in the same order.
        var end = idsFrom(group);
        if (end.length !== ids.length || end.some(function (id, i) { return id !== ids[i]; }))
            return {status: 'changed'};
        return {status: 'ok', rows: rows, checks: checks};
    } catch (error) {
        if (error.invalidResponse) return {status: 'invalid'};
        var number = Number(error.errorNumber);
        if (number === -1743 || number === -1744) return {status: 'denied'};
        if (number === -1712) return {status: 'timeout'};
        return {status: 'failed'};
    }
}

function run() {
    var bytes = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
    var request = JSON.parse(ObjC.unwrap($.NSString.alloc.initWithDataEncoding(bytes, $.NSUTF8StringEncoding)));
    return JSON.stringify(albumSnapshot(Application('Music'), request));
}
