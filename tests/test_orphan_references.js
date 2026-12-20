// Exercise the shipped JXA with fabricated Apple Event replies. No Music access.
ObjC.import('Foundation');
function run(argv) {
    var source = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null));
    var read = new Function('Application', source + '\nreturn orphanSnapshot;')(undefined);
    function simulate(fault, checkOnly, trace) {
        var start = '0000000000000001', list = '0000000000000002', reads = 0, inventories = 0;
        var common = ['sharedData','retarget','deniedLater','deniedList'].includes(fault);
        function stub(id, track, where) {
            function single(value) { return function () { return [value]; }; }
            function mark(property) {
                if (trace) trace.push(inventories + (id === start ? '/library/' : '/list/') + property);
            }
            var tracks = {
                length: 1,
                class: single('fileTrack'), persistentID: single(track),
                databaseID: single(fault === 'invalidDB' ? null : (id === start || common || fault === 'conflict' ? 7 : 8)),
                location: function () {
                    if (common && id !== start && inventories === 1) throw Error('duplicate first-pass location read');
                    if (fault === 'deniedList' && id === list && inventories === 2) throw {errorNumber: -1743};
                    if (fault === 'retarget' && ++reads > 1) return ['/changed'];
                    if (fault === 'deniedLater' && ++reads > 1) throw {errorNumber: -1743};
                    if (fault === 'denied') throw {errorNumber: -1743};
                    if (fault === 'timeout') throw {errorNumber: -1712};
                    if (fault === 'missing') return [];
                    if (fault === 'failed') throw {errorNumber: -600};
                    if (fault === 'changed' && ++reads > 2) return ['/changed'];
                    return [where];
                },
                name: single('曲\n名'), album: single('Album'), discNumber: single(null), trackNumber: single(2),
                cloudStatus: single('unknown')
            };
            // Distinguish a read of the original collection from an
            // independent read of fileTracks after fetching class.
            var location = tracks.location;
            var files = {
                length: 1,
                persistentID: function () { mark('fileID'); return [track]; },
                location: function () { mark('fileLocation'); return location(); }
            };
            tracks.location = function () { mark('location'); return location(); };
            return {persistentID: function () { return id; }, name: function () { return 'List'; },
                class: function () { return 'userPlaylist'; }, smart: function () { return false; },
                specialKind: function () { return 'none'; }, tracks: tracks, fileTracks: files};
        }
        var base = stub(start, 'ffffffffffffffff', '/fixture/音\n源.m4a');
        var extra = stub(list, common || fault === 'sameID' ? 'FFFFFFFFFFFFFFFF' : 'FFFFFFFFFFFFFFFE',
                         common ? '/fixture/音\n源.m4a' : '/fixture/another.mp3');
        if (fault === 'mixed' || fault === 'mismatch' || fault === 'partial') {
            var shared = 'FFFFFFFFFFFFFFFC', last = 'FFFFFFFFFFFFFFFB';
            var multi = function (values) { return function () { return values; }; };
            extra.tracks = {length: 3, class: multi(['fileTrack','sharedTrack','fileTrack']),
                persistentID: multi(['FFFFFFFFFFFFFFFE', shared, last]),
                location: function () { throw {errorNumber: -1728}; },
                name: multi(['曲','曲','曲']), album: multi(['','','']), discNumber: multi([1,1,1]),
                trackNumber: multi([1,2,3]), cloudStatus: multi(['unknown','subscription','unknown'])};
            extra.fileTracks = {length: fault === 'partial' ? 1 : 2,
                databaseID: multi([8,9]),
                persistentID: multi(['FFFFFFFFFFFFFFFE', fault === 'mismatch' ? shared : last]),
                location: multi(['/fixture/a.mp3','/fixture/b.mp3'])};
        }
        if (fault === 'remote' || fault === 'newFile') {
            extra.tracks.class = function () { return ['sharedTrack']; };
            extra.tracks.location = function () { throw {errorNumber:-1728}; };
            extra.fileTracks = {length: fault === 'remote' ? 0 : 1,
                location: function () { throw Error('unexpected location read'); }};
        }
        function playlists(a, b) { return [base, extra]; }
        playlists.persistentID = function () {
            inventories++;
            return [start, fault === 'lateList' && inventories === 3 ? '0000000000000003' : list];
        };
        return read({libraryPlaylists: function () { return [base]; }, playlists: playlists}, checkOnly);
    }
    function check(ok) { if (!ok) throw Error('Music location reuse check failed'); }
    [true, false].forEach(function (light) {
        var trace = [];
        var shared = simulate('sharedData', light, trace);
        check(shared.status === 'ok' && shared.timing.playlistPass.calls === 2);
        check(shared.timing.locations.calls === 4 && shared.timing.fileColumn.calls === 3);
        check(trace.join(',') === ['1/library/location',
            '2/library/fileID','2/library/fileLocation',
            '2/list/fileID','2/list/fileLocation'].join(','));
        check(shared.groups[1].rows[0].path === '/fixture/音\n源.m4a');
        var separate = simulate('sameID', light);
        check(separate.status === 'ok' && separate.timing.fileColumn.calls === 4);
        check(separate.groups[1].rows[0].path === '/fixture/another.mp3');
        ['conflict', 'retarget', 'lateList', 'newFile'].forEach(function (mode) {
            check(simulate(mode, light).status === 'changed');
        });
        check(simulate('invalidDB', light).status === 'invalid');
        check(simulate('deniedLater', light).status === 'denied');
        check(simulate('deniedList', light).status === 'denied');
    });
    console.log('PASS first-pass reuse, independent file IDs and locations on verification, playlist-only data, late changes and errors');
    var cases = {full: simulate('', false), light: simulate('', true)};
    ['denied', 'timeout', 'missing', 'failed', 'changed', 'mixed', 'mismatch', 'partial', 'remote'].forEach(function (f) { cases[f] = simulate(f, false); });
    return JSON.stringify(cases);
}
