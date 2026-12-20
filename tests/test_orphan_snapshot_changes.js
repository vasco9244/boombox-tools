ObjC.import('Foundation');

function run(argv) {
    if (argv.length !== 1)
        throw Error('引数に src/orphan_snapshot.js を指定してください。');

    var source = ObjC.unwrap(
        $.NSString.stringWithContentsOfFileEncodingError(
            argv[0], $.NSUTF8StringEncoding, null));

    if (typeof source !== 'string')
        throw Error('照合スクリプトを読めません。');

    var snapshot = new Function(
        'Application',
        source + '\nreturn orphanSnapshot;'
    )(undefined);

    var total = 0;
    var failures = [];

    function simulate(mode, checkOnly, mixed) {
        var libID = '0000000000000001';
        var listID = '0000000000000002';
        var original = '0000000000000003';
        var replacement = '0000000000000004';
        var shared = '0000000000000005';
        var path = '/fixture/A.m4a';

        var pass = 0;
        var swapped = false;
        var locationReads = 0;
        var triggered = false;

        function makeList(id) {
            var extra = id === listID;
            var hasShared = extra && mixed;

            function currentID() {
                return extra && swapped ? replacement : original;
            }

            function column(a, b) {
                return function () {
                    return hasShared ? [a, b] : [a];
                };
            }

            var files = {
                length: 1,
                persistentID: function () {
                    return [currentID()];
                },
                databaseID: function () {
                    return [extra && swapped ? 8 : 7];
                },
                location: function () {
                    locationReads++;
                    return [path];
                }
            };

            var tracks = {
                length: hasShared ? 2 : 1,

                persistentID: function () {
                    return hasShared
                        ? [currentID(), shared]
                        : [currentID()];
                },

                class: function () {
                    if (extra && pass === 2 && mode === 'replaceID') {
                        swapped = true;
                        triggered = true;
                    }

                    return hasShared
                        ? ['fileTrack', 'sharedTrack']
                        : ['fileTrack'];
                },

                databaseID: files.databaseID,

                location: function () {
                    if (hasShared)
                        throw {errorNumber: -1728};

                    return files.location();
                },

                name: column('Song', 'Shared'),
                album: column('Demo', 'Demo'),
                trackNumber: column(1, 2),
                discNumber: column(1, 1),
                cloudStatus: column('unknown', 'subscription')
            };

            return {
                persistentID: function () {
                    if (extra && pass === 2 && mode === 'retarget') {
                        path = '/fixture/B.m4a';
                        triggered = true;
                    }

                    return id;
                },

                name: function () {
                    return 'List';
                },

                class: function () {
                    return 'userPlaylist';
                },

                specialKind: function () {
                    return 'none';
                },

                smart: function () {
                    return false;
                },

                tracks: tracks,
                fileTracks: files
            };
        }

        var library = makeList(libID);
        var other = makeList(listID);

        function playlists(a, b) {
            return [library, other];
        }

        playlists.persistentID = function () {
            return [libID, listID];
        };

        var reply = snapshot({
            libraryPlaylists: function () {
                pass++;
                return [library];
            },
            playlists: playlists
        }, checkOnly);

        var expected = mode === 'stable' ? 'ok' : 'changed';

        var ok =
            (reply.status === expected) &&
            (triggered === (mode !== 'stable'));

        if (ok && mode === 'stable') {
            var row = reply.groups[1].rows[0];
            ok = row.id === original && row.path === path;
        }

        var key = [
            checkOnly ? 'check' : 'full',
            mixed ? 'mixed' : 'file',
            mode
        ].join('/');

        total++;

        if (!ok)
            failures.push(key);

        console.log([
            ok ? 'PASS' : 'FAIL',
            key,
            'expected=' + expected,
            'actual=' + reply.status,
            'locationReads=' + locationReads
        ].join(' '));
    }

    [true, false].forEach(function (checkOnly) {
        [false, true].forEach(function (mixed) {
            ['stable', 'retarget', 'replaceID'].forEach(function (mode) {
                simulate(mode, checkOnly, mixed);
            });
        });
    });

    if (failures.length) {
        throw Error(
            failures.length + '/' + total +
            ' failed: ' + failures.join(', ')
        );
    }

    return 'PASS ' + total + '/' + total;
}
