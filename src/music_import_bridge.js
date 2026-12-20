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
        if (typeof request.marker !== 'string' || !isFileMarker(request.marker)) throw Error('ファイルの取り込み識別子が不正です');
        return [request.marker];
    }
    if (request.marker !== undefined || !Array.isArray(markers) || markers.length !== 1)
        throw Error('動画の取り込み識別子の指定が不正です');
    var canonical = markers[0];
    if (typeof canonical !== 'string' || !/^boombox-tools:[^:\r\n]+:.+$/.test(canonical) || isFileMarker(canonical))
        throw Error('動画の取り込み識別子が不正です');
    return markers;
}

function matchesAnyMarker(comment, markers) {
    return markers.some(function(marker) { return matchesMarker(comment, marker); });
}

function run(argv) {
    if (argv.length !== 1) throw Error('JSONリクエストを1つ指定してください');
    var request = JSON.parse(argv[0]);
    var music = Application('Music');

    function text(value) {
        if (value === null || value === undefined) return null;
        return String(value);
    }
    function required(value, name) {
        if (typeof value !== 'string' || value.length === 0) throw Error(name + 'が空です');
        return value;
    }
    function library() {
        var libraries = music.libraryPlaylists();
        if (libraries.length === 0) throw Error('Musicのライブラリが見つかりません');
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
        return step('識別子検索', function() {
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
        required(id, '曲ID');
        var found = library().fileTracks.whose({persistentID: id})();
        if (found.length !== 1) throw Error('曲IDを一意に確認できません: ' + id + ' (' + found.length + '件)');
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
                throw Error('再登録前の項目を整理するには通常のプレイリストが必要です');
            var oldID = String(stale[0].persistentID());
            var member = playlist.fileTracks.byId(stale[0].id());
            if (String(member.persistentID()) !== oldID || !matchesAnyMarker(member.comment(), markers) ||
                library().tracks.whose({persistentID: oldID})().length !== 0)
                throw Error('再登録前の項目を一意に確認できません');
            var current = playlist.fileTracks.whose({persistentID: id})();
            if (!current.length || !matchesAnyMarker(current[0].comment(), markers) ||
                !matchesAnyMarker(findTrack(id).comment(), markers))
                throw Error('登録済みの曲をプレイリスト内で確認できません');
            music.delete(member);
            var remaining = staleMembers();
            if (remaining.length >= stale.length) throw Error('プレイリストから再登録前の項目を削除できたか確認できません');
            stale = remaining;
        }
    }
    function playlistByName(name) {
        required(name, 'プレイリスト名');
        var found = music.userPlaylists.whose({name: name})().filter(function(p) { return String(p.name()) === name; });
        if (found.length > 1) throw Error('同名プレイリストが複数あります: ' + name);
        if (found.length === 0) return null;
        var playlist = found[0];
        // user playlists includes folder playlists. Class names in JXA are camelCase.
        var kind = String(playlist.class());
        if (kind === 'folderPlaylist' || kind === 'folder playlist') throw Error('フォルダには曲を追加できません: ' + name);
        if (playlist.smart()) throw Error('スマートプレイリストには曲を追加できません: ' + name);
        if (playlist.genius()) throw Error('Geniusプレイリストには曲を追加できません: ' + name);
        return playlist;
    }
    function mediaFolder() {
        var lib = $.ITLibrary.libraryWithAPIVersionError('1.0', null);
        if (!lib || lib.isNil()) throw Error('MusicライブラリAPIを開けません');
        var url = lib.mediaFolderLocation;
        if (!url || url.isNil()) {
            var preferences = $.NSUserDefaults.alloc.initWithSuiteName('com.apple.Music');
            var configured = preferences.stringForKey('media-folder-url');
            if (!configured || configured.isNil()) throw Error('Musicメディアフォルダを取得できません');
            url = $.NSURL.URLWithString(configured);
        }
        if (!url || url.isNil() || !url.isFileURL) throw Error('Musicメディアフォルダを取得できません');
        return ObjC.unwrap(url.path);
    }

    if (request.action === 'inspect') {
        var marker = required(request.marker, '取り込み識別マーカー');
        var matches = findMarker(marker);
        var playlist = request.playlist ? step('プレイリスト検索', function() { return playlistByName(request.playlist); }) : null;
        return JSON.stringify({
            mediaFolder: step('メディアフォルダ取得', mediaFolder),
            tracks: step('登録済み曲情報取得', function() { return matches.map(info); }),
            playlist: playlist ? step('プレイリスト情報取得', function() { return {id: String(playlist.persistentID()), name: String(playlist.name())}; }) : null
        });
    }
    if (request.action === 'references') return step('参照先検索', function() {
        function canonical(path) { return ObjC.unwrap($(path).stringByResolvingSymlinksInPath.precomposedStringWithCanonicalMapping); }
        var desired = canonical(required(request.path, '参照先'));
        // Pathの等値によるwhoseはMusicの版により不安定なため、位置をまとめて取得して照合する。
        var all = library().fileTracks();
        var result = [];
        for (var i = 0; i < all.length; i++) {
            var location = text(all[i].location());
            if (location && canonical(location) === desired) result.push(info(all[i]));
        }
        return JSON.stringify(result);
    });
    if (request.action === 'status') return step('登録状態確認', function() { return JSON.stringify(info(findTrack(required(request.id, '曲ID')))); });
    if (request.action === 'add') {
        var path = required(request.path, '音声ファイル');
        var marker = required(request.marker, '取り込み識別マーカー');
        // Recheck immediately before add. The calling command also holds an interprocess lock.
        var existing = findMarker(marker);
        if (existing.length > 1) throw Error('同じ取り込み識別子が複数登録されています');
        if (existing.length === 1) return JSON.stringify(info(existing[0]));
        var fileComment = isFileMarker(marker) ? required(request.comment, '登録コメント') : marker;
        var fileTitle = isFileMarker(marker) ? required(request.title, '曲名') : null;
        if (!matchesMarker(fileComment, marker)) throw Error('登録コメントの識別子が一致しません');
        var added = step('Musicへの追加', function() { return music.add([Path(path)], {to: library()}); });
        var track = Array.isArray(added) ? added[0] : added;
        if (!track) throw Error('Musicが登録した曲を返しませんでした');
        step('登録曲タグ設定', function() {
            if (normalizedComment(track.comment()) !== normalizedComment(fileComment)) track.comment = fileComment;
            if (fileTitle !== null && String(track.name()) !== fileTitle) track.name = fileTitle;
        });
        var id = step('登録曲ID取得', function() { return String(track.persistentID()); });
        var verified = step('登録曲再検索', function() { return findTrack(id); });
        return step('登録結果確認', function() {
            if (!matchesMarker(verified.comment(), marker)) throw Error('登録後の識別子を確認できません');
            if (fileTitle !== null && (normalizedComment(verified.comment()) !== normalizedComment(fileComment) || String(verified.name()) !== fileTitle)) throw Error('登録後の曲名・コメントを確認できません');
            return JSON.stringify(info(verified));
        });
    }
    if (request.action === 'playlist') return step('プレイリスト追加処理', function() {
        var track = step('対象曲検索', function() { return findTrack(required(request.id, '曲ID')); });
        var markers = playlistMarkers(request);
        if (markers.length && !matchesAnyMarker(track.comment(), markers))
            throw Error('対象曲と取り込み識別子が一致しません');
        var name = required(request.name, 'プレイリスト名');
        var playlist = step('追加先プレイリスト検索', function() { return playlistByName(name); });
        if (!playlist) {
            // Use the object's make command rather than inserting it into
            // the application-level userPlaylists collection.
            step('プレイリスト作成', function() {
                music.UserPlaylist({name: name}).make();
            });
            playlist = step('作成済みプレイリスト再検索', function() { return playlistByName(name); });
            if (!playlist) throw Error('プレイリストの作成を確認できません: ' + name);
        }
        var id = String(track.persistentID());
        var members = step('所属曲検索', function() { return playlist.fileTracks.whose({persistentID: id})(); });
        if (members.length === 0) step('所属曲追加', function() { track.duplicate({to: playlist}); });
        if (markers.length) step('再登録前の項目の整理', function() { removeStaleMembers(playlist, id, markers); });
        return step('所属曲追加確認', function() {
            if (playlist.fileTracks.whose({persistentID: id})().length === 0) throw Error('プレイリストへの追加を確認できません');
            return JSON.stringify({id: String(playlist.persistentID()), name: String(playlist.name()), trackID: id, added: members.length === 0});
        });
    });
    throw Error('未対応のMusic操作: ' + request.action);
}
