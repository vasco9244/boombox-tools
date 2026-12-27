// Run with osascript -l JavaScript. Foundation file reads only.
ObjC.import('Foundation');
function run(args) {
    var root = args[0], files = ["README.md","CLI-SPEC.md","EVENTS.md","ENVIRONMENT.md","LIBRARY.md","PLAYLIST-SPEC.md","ORPHANS-SPEC.md","SD-CARD.md","BUILD-SPEC.md","distribution/README.md","tests/MANUAL.md"];
    function read(f) {
        var value = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(root+'/'+f, $.NSUTF8StringEncoding, null));
        if (!value) throw Error('Missing text: '+f);
        return value;
    }
    function requireThat(condition, msg) { if (!condition) throw Error(msg); }
    var links = 0, issue = 'https://github.com/vasco9244/boombox-tools/issues';
    function contact(f,s) {
        requireThat(s.indexOf(issue)>=0 && !/mailto:|[\w.+-]+@[\w.-]+\.\w+|\bDM\b/i.test(s), f+' issue destination');
    }
    function firstUse(f, body, ja) {
        // Each row is one operation in two fresh environments, regardless of prompt count.
        var section = body.split(/^### .*\(#9\)$/m)[1];
        requireThat(section, f+' missing first-use checks (#9)');
        section = section.split(/^#+ /m)[0];
        var rows = section.split('\n').filter(function(line){return /^\|/.test(line);});
        var operations = ['tracks','export --dry-run','orphans','record --dry-run','record --direct --test'];
        var columns = (rows[0] || '').split('|');
        requireThat(rows.length===operations.length+2 && columns.length===6 &&
                    (ja?/日本語OS.*--language en/:/Japanese OS.*--language en/).test(columns[3]) &&
                    (ja?/英語OS.*--language ja/:/English OS.*--language ja/).test(columns[4]),
                    f+' expected five operations in both CLI languages');
        operations.forEach(function(op, i){
            var cells = rows[i+2].split('|');
            requireThat(cells.length===6 && cells[1].trim()==='`'+op+'`', f+' first-use row '+op);
        });
        ['8 + 1 = 9', 'NSAppleMusicUsageDescription', 'NSAppleEventsUsageDescription',
         'NSAudioCaptureUsageDescription', ja?'未確認':'unverified', ja?'表示回数':'dialog count'].forEach(function(term){
            requireThat(section.indexOf(term)>=0, f+' first-use checks lack '+term);
        });
        requireThat(section.split('\n').some(function(line){
            return line.indexOf('BlackHole')>=0 && line.indexOf('NSMicrophoneUsageDescription')>=0 &&
                   line.indexOf(ja?'対象外':'out of scope')>=0;
        }), f+' missing virtual-input exclusion');
    }
    function check(file,ja) {
        var name = file.split('/').pop(), jp = name.replace('.md','.ja.md');
        var f = ja ? file.replace('.md','.ja.md') : file, s = read(f);
        requireThat(s.split('\n')[0]==='[English]('+name+') / [日本語]('+jp+')', f+' language switch');
        var body=s.slice(s.indexOf('\n')).replace(/```[\s\S]*?```/g,'');
        body.replace(/\]\(([^)\s]+)\)/g,function(_,link){
            if (/^https?:/.test(link)) return _;
            var pair=link.split('#'), dest=f;
            if (pair[0]) {
                var path=f.split('/'); path.pop();
                pair[0].split('/').forEach(function(p){if (p==='..') {requireThat(path.length>0,f); path.pop();} else if (p!=='.') path.push(p);});
                dest=path.join('/');
            }
            requireThat($.NSFileManager.defaultManager.fileExistsAtPath(root+'/'+dest), f+' -> '+dest);
            if(files.indexOf(dest.replace('.ja.md','.md'))>=0)
                requireThat(ja===/\.ja\.md$/.test(dest),f+' language mismatch '+link);
            if(pair[1]){
                var headers=read(dest).split('\n').filter(function(l){return /^#+ /.test(l);}).map(function(l){
                    return l.replace(/^#+ /,'').toLowerCase().replace(/[^\w\u3040-\u9fff -]/g,'').replace(/ /g,'-');
                });
                requireThat(headers.indexOf(decodeURIComponent(pair[1]))>=0,f+' -> heading '+link);
            }
            links++; return _;
        });
        if(file==='tests/MANUAL.md') firstUse(f,body,ja);
        if(file==='README.md'){
            contact(f,s);
            ['--language','--dry-run','--resume','--reset','--profile','Various Artists','SCR-B2','converted/','M3U8','brew install','brew upgrade','brew uninstall'].forEach(function(token){
                requireThat(s.indexOf(token)>=0,f+' lacks '+token);
            });
            s.split('\n').forEach(function(line){
                var match=line.match(/^boombox-([\w-]+)\s/);
                if(!match) return;
                var both=['.txt','.en.txt'].map(function(suffix){return read('packaging/help/boombox-'+match[1]+suffix);});
                (line.match(/--[a-z][-a-z]*/g)||[]).forEach(function(opt) {
                    requireThat(both.every(function(t){return t.indexOf(opt)>=0;}),f+' invalid example '+line);
                });
            });
        }
    }
    files.forEach(function(f){check(f,false);check(f,true);});
    ['bug','device'].forEach(function(name){var f='.github/ISSUE_TEMPLATE/'+name+'.md';contact(f,read(f));});
    return 'PASS '+files.length+' language pairs, '+links+' links, headings, examples and issue templates\n'+
           'PASS first-use manuals: 5 operations × 2 OS languages, 9 usage descriptions per language';
}
