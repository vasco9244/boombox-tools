// Synthetic Music collections for the real orphanSnapshot() function. The
// caller creates a fresh JavaScriptCore context without an Application bridge.
function benchmarkMusic(data) {
    const fixture = JSON.parse(data);
    let rows = 0;
    const lists = fixture.lists.map(function (id, index) {
        const items = fixture.rows.filter(t => (t.playlistID || fixture.lists[0]) === id);
        const tracks = {
            length: items.length,
            persistentID: function () {
                rows += items.length; // Each membership once per pass, including duplicates.
                return items.map(t => t.id);
            },
            class: () => items.map(() => 'fileTrack'),
            databaseID: () => items.map(t => t.track),
            location: () => items.map(t => t.path),
            name: () => items.map(t => t.title),
            album: () => items.map(t => t.album),
            discNumber: () => items.map(t => t.disc),
            trackNumber: () => items.map(t => t.track),
            cloudStatus: () => items.map(() => 'unknown')
        };
        return {
            persistentID: () => id, name: () => id,
            class: () => index === 0 ? 'libraryPlaylist' : 'userPlaylist',
            specialKind: () => 'none', smart: () => false, tracks: tracks,
            fileTracks: {
                length: items.length, persistentID: () => items.map(t => t.id),
                location: tracks.location, databaseID: tracks.databaseID
            }
        };
    });
    function playlists() { return lists; }
    Object.defineProperty(playlists, 'length', {value: lists.length});
    playlists.persistentID = () => lists.map(p => p.persistentID());
    const music = {libraryPlaylists: () => [lists[0]], playlists: playlists};
    function query(checkOnly) {
        rows = 0;
        const reply = orphanSnapshot(music, checkOnly);
        if (reply.status !== 'ok' || rows !== 2 * fixture.rows.length)
            throw Error('Incomplete mock Music traversal');
        query.scanned += rows;
        return JSON.stringify(reply);
    }
    query.scanned = 0;
    return query;
}
