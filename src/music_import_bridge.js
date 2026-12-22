/* JSON requests over argv, JSON responses on stdout. No UI automation/settings changes. */
ObjC.import('Foundation');
ObjC.import('iTunesLibrary');

function bridgeText(ja, en) {
    try { return ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey('BOOMBOX_UI')) === 'en' ? en : ja; }
    catch (_) { return ja; }
}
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
        if (typeof request.marker !== 'string' || !isFileMarker(request.marker)) throw Error(bridgeText('ファイルの取り込み識別子が不正です', 'Invalid file import ID'));
        return [request.marker];
    }
    if (request.marker !== undefined || !Array.isArray(markers) || markers.length !== 1)
        throw Error(bridgeText('動画の取り込み識別子の指定が不正です', 'Invalid video import IDs'));
    var canonical = markers[0];
    if (typeof canonical !== 'string' || !/^boombox-tools:[^:\r\n]+:.+$/.test(canonical) || isFileMarker(canonical))
        throw Error(bridgeText('動画の取り込み識別子が不正です', 'Invalid video import ID'));
    return markers;
}

function matchesAnyMarker(comment, markers) {
    return markers.some(function(marker) { return matchesMarker(comment, marker); });
}

function run(argv) {
    if (argv.length !== 1) throw Error(bridgeText('JSONリクエストを1つ指定してください', 'Supply a single JSON request'));
    var request = JSON.parse(argv[0]);
    var music = Application('Music');

    function text(value) {
        if (value === null || value === undefined) return null;
        return String(value);
    }
    function required(value, name) {
        if (typeof value !== 'string' || value.length === 0) throw Error(name + bridgeText('が空です', ' is empty'));
        return value;
    }
    function library() {
        var libraries = music.libraryPlaylists();
        if (libraries.length === 0) throw Error(bridgeText('Musicのライブラリが見つかりません', 'Music library unavailable'));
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
        return step(bridgeText('識別子検索', 'Lookup by import ID'), function() {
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
        required(id, bridgeText('曲ID', 'Track ID'));
        var found = library().fileTracks.whose({persistentID: id})();
        if (found.length !== 1) throw Error(bridgeText('曲IDを一意に確認できません: ', 'Expected a unique track ID. ') + id + ' (' + found.length + bridgeText('件)', ' matches)'));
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
                throw Error(bridgeText('再登録前の項目を整理するには通常のプレイリストが必要です', 'A standard playlist is required to remove superseded entries'));
            var oldID = String(stale[0].persistentID());
            var member = playlist.fileTracks.byId(stale[0].id());
            if (String(member.persistentID()) !== oldID || !matchesAnyMarker(member.comment(), markers) ||
                library().tracks.whose({persistentID: oldID})().length !== 0)
                throw Error(bridgeText('再登録前の項目を一意に確認できません', 'Ambiguous superseded entry'));
            var current = playlist.fileTracks.whose({persistentID: id})();
            if (!current.length || !matchesAnyMarker(current[0].comment(), markers) ||
                !matchesAnyMarker(findTrack(id).comment(), markers))
                throw Error(bridgeText('登録済みの曲をプレイリスト内で確認できません', 'Cannot verify the registered track in the playlist'));
            music.delete(member);
            var remaining = staleMembers();
            if (remaining.length >= stale.length) throw Error(bridgeText('プレイリストから再登録前の項目を削除できたか確認できません', 'Cannot verify removal of the superseded entry from the playlist'));
            stale = remaining;
        }
    }
    function playlistByName(name) {
        required(name, bridgeText('プレイリスト名', 'Playlist name'));
        var found = music.userPlaylists.whose({name: name})().filter(function(p) { return String(p.name()) === name; });
        if (found.length > 1) throw Error(bridgeText('同名プレイリストが複数あります: ', 'Ambiguous playlist name. ') + name);
        if (found.length === 0) return null;
        var playlist = found[0];
        // user playlists includes folder playlists. Class names in JXA are camelCase.
        var kind = String(playlist.class());
        if (kind === 'folderPlaylist' || kind === 'folder playlist') throw Error(bridgeText('フォルダには曲を追加できません: ', 'Cannot add tracks to a folder. ') + name);
        if (playlist.smart()) throw Error(bridgeText('スマートプレイリストには曲を追加できません: ', 'Cannot add tracks to a smart playlist. ') + name);
        if (playlist.genius()) throw Error(bridgeText('Geniusプレイリストには曲を追加できません: ', 'Cannot add tracks to a Genius playlist. ') + name);
        return playlist;
    }
    function mediaFolder() {
        var lib = $.ITLibrary.libraryWithAPIVersionError('1.0', null);
        if (!lib || lib.isNil()) throw Error(bridgeText('MusicライブラリAPIを開けません', 'Cannot open Music library API'));
        var url = lib.mediaFolderLocation;
        if (!url || url.isNil()) {
            var preferences = $.NSUserDefaults.alloc.initWithSuiteName('com.apple.Music');
            var configured = preferences.stringForKey('media-folder-url');
            if (!configured || configured.isNil()) throw Error(bridgeText('Musicメディアフォルダを取得できません', 'Cannot find the Music media folder'));
            url = $.NSURL.URLWithString(configured);
        }
        if (!url || url.isNil() || !url.isFileURL) throw Error(bridgeText('Musicメディアフォルダを取得できません', 'Cannot find the Music media folder'));
        return ObjC.unwrap(url.path);
    }

    if (request.action === 'inspect') {
        var marker = required(request.marker, bridgeText('取り込み識別マーカー', 'Import marker'));
        var matches = findMarker(marker);
        var playlist = request.playlist ? step(bridgeText('プレイリスト検索', 'Playlist lookup'), function() { return playlistByName(request.playlist); }) : null;
        return JSON.stringify({
            mediaFolder: step(bridgeText('メディアフォルダ取得', 'Read media folder'), mediaFolder),
            tracks: step(bridgeText('登録済み曲情報取得', 'Read registered track'), function() { return matches.map(info); }),
            playlist: playlist ? step(bridgeText('プレイリスト情報取得', 'Read playlist'), function() { return {id: String(playlist.persistentID()), name: String(playlist.name())}; }) : null
        });
    }
    if (request.action === 'references') return step(bridgeText('参照先検索', 'Location lookup'), function() {
        function canonical(path) { return ObjC.unwrap($(path).stringByResolvingSymlinksInPath.precomposedStringWithCanonicalMapping); }
        var desired = canonical(required(request.path, bridgeText('参照先', 'Location')));
        // Pathの等値によるwhoseはMusicの版により不安定なため、位置をまとめて取得して照合する。
        var all = library().fileTracks();
        var result = [];
        for (var i = 0; i < all.length; i++) {
            var location = text(all[i].location());
            if (location && canonical(location) === desired) result.push(info(all[i]));
        }
        return JSON.stringify(result);
    });
    if (request.action === 'status') return step(bridgeText('登録状態確認', 'Verify registration'), function() { return JSON.stringify(info(findTrack(required(request.id, bridgeText('曲ID', 'Track ID'))))); });
    if (request.action === 'add') {
        var path = required(request.path, bridgeText('音声ファイル', 'Audio file'));
        var marker = required(request.marker, bridgeText('取り込み識別マーカー', 'Import marker'));
        // Recheck immediately before add. The calling command also holds an interprocess lock.
        var existing = findMarker(marker);
        if (existing.length > 1) throw Error(bridgeText('同じ取り込み識別子が複数登録されています', 'Duplicate import IDs'));
        if (existing.length === 1) return JSON.stringify(info(existing[0]));
        var fileComment = isFileMarker(marker) ? required(request.comment, bridgeText('登録コメント', 'Registration comment')) : marker;
        var fileTitle = isFileMarker(marker) ? required(request.title, bridgeText('曲名', 'Track title')) : null;
        if (!matchesMarker(fileComment, marker)) throw Error(bridgeText('登録コメントの識別子が一致しません', 'Incorrect ID in registration comment'));
        var added = step(bridgeText('Musicへの追加', 'Add to Music'), function() { return music.add([Path(path)], {to: library()}); });
        var track = Array.isArray(added) ? added[0] : added;
        if (!track) throw Error(bridgeText('Musicが登録した曲を返しませんでした', 'Music returned no registered track'));
        step(bridgeText('登録曲タグ設定', 'Tag registered track'), function() {
            if (normalizedComment(track.comment()) !== normalizedComment(fileComment)) track.comment = fileComment;
            if (fileTitle !== null && String(track.name()) !== fileTitle) track.name = fileTitle;
        });
        var id = step(bridgeText('登録曲ID取得', 'Read registered track ID'), function() { return String(track.persistentID()); });
        var verified = step(bridgeText('登録曲再検索', 'Find registered track again'), function() { return findTrack(id); });
        return step(bridgeText('登録結果確認', 'Verify result'), function() {
            if (!matchesMarker(verified.comment(), marker)) throw Error(bridgeText('登録後の識別子を確認できません', 'Cannot verify ID after import'));
            if (fileTitle !== null && (normalizedComment(verified.comment()) !== normalizedComment(fileComment) || String(verified.name()) !== fileTitle)) throw Error(bridgeText('登録後の曲名・コメントを確認できません', 'Cannot verify title or comment after import'));
            return JSON.stringify(info(verified));
        });
    }
    if (request.action === 'playlist') return step(bridgeText('プレイリスト追加処理', 'Add to playlist'), function() {
        var track = step(bridgeText('対象曲検索', 'Locate track'), function() { return findTrack(required(request.id, bridgeText('曲ID', 'Track ID'))); });
        var markers = playlistMarkers(request);
        if (markers.length && !matchesAnyMarker(track.comment(), markers))
            throw Error(bridgeText('対象曲と取り込み識別子が一致しません', 'Track and import ID disagree'));
        var name = required(request.name, bridgeText('プレイリスト名', 'Playlist name'));
        var playlist = step(bridgeText('追加先プレイリスト検索', 'Find destination playlist'), function() { return playlistByName(name); });
        if (!playlist) {
            // Use the object's make command rather than inserting it into
            // the application-level userPlaylists collection.
            step(bridgeText('プレイリスト作成', 'Create playlist'), function() {
                music.UserPlaylist({name: name}).make();
            });
            playlist = step(bridgeText('作成済みプレイリスト再検索', 'Find new playlist'), function() { return playlistByName(name); });
            if (!playlist) throw Error(bridgeText('プレイリストの作成を確認できません: ', 'Cannot verify playlist creation. ') + name);
        }
        var id = String(track.persistentID());
        var members = step(bridgeText('所属曲検索', 'Check membership'), function() { return playlist.fileTracks.whose({persistentID: id})(); });
        if (members.length === 0) step(bridgeText('所属曲追加', 'Add member'), function() { track.duplicate({to: playlist}); });
        if (markers.length) step(bridgeText('再登録前の項目の整理', 'Remove superseded entries'), function() { removeStaleMembers(playlist, id, markers); });
        return step(bridgeText('所属曲追加確認', 'Verify membership'), function() {
            if (playlist.fileTracks.whose({persistentID: id})().length === 0) throw Error(bridgeText('プレイリストへの追加を確認できません', 'Cannot verify addition to playlist'));
            return JSON.stringify({id: String(playlist.persistentID()), name: String(playlist.name()), trackID: id, added: members.length === 0});
        });
    });
    throw Error(bridgeText('未対応のMusic操作: ', 'Unsupported Music operation. ') + request.action);
}
