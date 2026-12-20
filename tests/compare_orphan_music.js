// Opt-in, read-only. Only counts/timings leave this process. No Trash API.
ObjC.import('Foundation');
function run(argv) {
    function snapshot(path) {
        var code = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null));
        // Count the existing column calls without changing queries or replies.
        var needle = 'var values = group[property]();';
        if (code.split(needle).length !== 2) throw Error('Unexpected JXA column reader');
        var stats = {columns: 0, locationColumns: 0, fileRows: 0};
        code = code.replace(needle, 'stats.columns++; if (property === "location") { stats.locationColumns++; stats.fileRows += count; } ' + needle);
        var start = Date.now(), reply = JSON.parse(new Function('argv', 'stats', code + '\nreturn run(argv);')(['check'], stats));
        var ms = Date.now() - start;
        console.log(JSON.stringify({ms: ms, status: reply.status, timing: reply.timing, reads: stats}));
        if (reply.status !== 'ok') throw Error('Incomplete Music snapshot');
        return reply;
    }
    var before = snapshot(argv[0]), after = snapshot(argv[1]), total = 0, changed = 0, spelling = 0;
    if (before.libraryID !== after.libraryID || before.count !== after.count) throw Error('Inventory changed');
    before.groups.forEach(function (a, i) {
        var b = after.groups[i];
        if (a.id !== b.id || a.rows.length !== b.rows.length) throw Error('Playlist changed');
        a.rows.forEach(function (row, j) {
            total++;
            var now = b.rows[j];
            if (row.id !== now.id || row.path.normalize('NFC') !== now.path.normalize('NFC')) changed++;
            else if (row.path !== now.path) spelling++;
        });
    });
    console.log(JSON.stringify({rows: total, differences: changed, normalizationOnly: spelling}));
    if (changed) throw Error('Music references differ');
    return 'PASS Music reference comparison';
}
