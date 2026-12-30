#!/bin/bash
# Execute the bundled JXA with local stand-ins for every Music and OS binding.
set -euo pipefail
umask 077
[[ $1 == /* && $2 == /* && ! -e $2 && ! -L $2 ]] || exit 2
"$1/bin/boombox" --capabilities | jq -e '.internal and .version=="1.9.0-dev"' >/dev/null
mkdir "$2"
{
    echo 'function bridge(Application, Path, ObjC, $) {'
    cat "$1/Resources/music_import_bridge.js"
    cat <<'JS'
    return run;
}
function run() {
    var libraryID='ABCDE01234567890', previous='A000000000000001', current='A000000000000002';
    var stored=[], playlist=[], calls=0;
    function demand(ok) { if(!ok) throw Error('Unexpected bridge behavior'); }
    function members(array) {
        return {whose:function(q) {
            demand(Object.keys(q).join()==='persistentID');
            return function(){ return array.filter(function(t){return t.persistentID()===q.persistentID;}); };
        }};
    }
    var collection={persistentID:function(){return libraryID;},tracks:members(stored),fileTracks:members(stored)};
    var list={name:function(){return 'List';},persistentID:function(){return 'P';},class:function(){return 'userPlaylist';},
              smart:function(){return false;}, genius:function(){return false;},fileTracks:members(playlist)};
    function track(id) {
        return Object.freeze({name:function(){return 'Song';},persistentID:function(){return id;},
            location:function(){return '/media/track';},duplicate:function(){playlist.push(this);}});
    }
    var app={libraryPlaylists:function(){return [collection];},userPlaylists:{whose:function(){return function(){return [list];};}},
        add:function(){calls++; stored.push(track(current));return stored;},
        delete:function(t){demand(playlist.indexOf(t)>=0 && stored.indexOf(t)<0);playlist.splice(playlist.indexOf(t),1);}};
    var url={isNil:function(){return false;},isFileURL:true,path:'/media'};
    var api={ITLibrary:{libraryWithAPIVersionError:function(){return {isNil:url.isNil,mediaFolderLocation:url};}}};
    var route=bridge(function(){return app;},String,{import:function(){},unwrap:String},api);
    function call(action,args) {args.action=action;args.libraryID=libraryID;return JSON.parse(route([JSON.stringify(args)]));}
    function refused(fn) {try {fn();} catch(e) {return;} throw Error('Accepted an unsafe lookup');}
    demand(call('inspect',{}).tracks.length===0);
    var old=track(previous);
    playlist.push(old);
    stored.push(old);
    demand(call('inspect',{previous:previous}).tracks[0].id===previous);
    refused(function(){call('add',{previous:previous,path:'/media/track'});});
    stored.pop();
    demand(call('inspect',{previous:previous}).tracks.length===0);
    demand(call('add',{previous:previous,path:'/media/track',title:'Song'}).id===current);
    demand(call('status',{id:current}).id===current);
    for(var n=0;n<2;n++) call('playlist',{id:current,previous:previous,name:'List'});
    demand(calls===1 && playlist.length===1 && playlist[0]===stored[0]);
    collection.tracks={whose:function(){throw Error('unavailable');}};
    refused(function(){call('inspect',{previous:previous});});
    collection.persistentID=function(){return 'OTHER';};
    refused(function(){call('inspect',{});});
    return 'PASS JXA lookups, library switch, deletion, playlist replacement and retry';
}
JS
} >"$2/mock.js"
/usr/bin/osascript -l JavaScript "$2/mock.js" | grep '^PASS JXA'
