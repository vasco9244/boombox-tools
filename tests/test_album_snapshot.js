// Exercise the shipped read-only JXA against a library model, never Music.
ObjC.import('Foundation');
function run(argv) {
    var source = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null));
    var snapshot = new Function('ObjC', 'Application', source + '\nreturn albumSnapshot;')(ObjC, undefined);
    var a = '00000000000000A1', b = '00000000000000B2';
    var request = {album: '同名 "A"\nB', ids: [a, b]};
    var properties = {name: 'タイトル', album: request.album, artist: null, albumArtist: '',
        discNumber: null, trackNumber: 1, duration: 12.5, start: null, finish: 12.5,
        mediaKind: 'song', sampleRate: 44100, location: null, compilation: false};
    var reads, checks, fault, globalResult, fieldError;
    function check(ok, label) { if (!ok) throw Error('FAIL ' + label); console.log('PASS ' + label); }
    function query(property) {
        if (property.album === request.album) {
            var album = {persistentID: function () { return [reads++ === 0 || !fault ? a : b]; }};
            Object.keys(properties).forEach(function (key) {
                album[key] = function () {
                    if (key === 'location' && fieldError) return [];
                    return [properties[key]];
                };
            });
            return album;
        }
        if (!property.persistentID) throw Error('unexpected search');
        checks.push(property.persistentID);
        return function () { return globalResult(); };
    }
    var music = {libraryPlaylists: function () { return [{tracks: {whose: query}}]; }};
    function runQuery(get) {
        reads = 0; checks = []; globalResult = get;
        return snapshot(music, request);
    }
    var none = function () { return []; };
    var good = runQuery(none);
    check(good.status === 'ok' && reads === 2 && checks.join() === b && good.checks.length === 1 &&
          good.checks[0].id === b && good.checks[0].count === 0, 'whole-library search only for missing media ID');
    var row = good.rows[0];
    check(row.compilation === false, 'preserve compilation false');
    properties.compilation = true;
    check(runQuery(none).rows[0].compilation === true, 'preserve compilation true');
    [undefined, null, 0, 1, 'false', []].forEach(function (value) {
        properties.compilation = value;
        check(runQuery(none).status === 'invalid', 'invalid compilation: ' + JSON.stringify(value));
    });
    properties.compilation = false;
    check(row.id === a && row.album === request.album && row.disc === 0 && row.location === '' &&
          row.artist === '' && row.start === 0 && row.finish === 12.5, 'explicit blanks, units and literal album name');
    check(runQuery(function () { return [{}]; }).checks[0].count === 1, 'ID still present in library');
    check(runQuery(function () { return null; }).status === 'invalid', 'missing library reply is not zero');
    [[-1743, 'denied'], [-1712, 'timeout'], [-1728, 'failed']].forEach(function (pair) {
        check(runQuery(function () { throw {errorNumber: pair[0]}; }).status === pair[1], 'Apple Event ' + pair[0]);
    });
    fault = true;
    check(runQuery(none).status === 'changed', 'membership changed during property reads');
    fault = false; fieldError = true;
    check(runQuery(none).status === 'invalid', 'incomplete position column');
    fieldError = false; properties.location = [];
    check(runQuery(none).status === 'invalid', 'invalid location is not a missing file');
}
