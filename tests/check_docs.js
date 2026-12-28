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
        var operations = ['tracks','export --dry-run','orphans','record --dry-run','record --test'];
        var columns = (rows[0] || '').split('|');
        requireThat(rows.length===operations.length+2 && columns.length===6 &&
                    (ja?/日本語OS.*英語CLI/:/Japanese OS.*English CLI/).test(columns[3]) &&
                    (ja?/英語OS.*英語CLI/:/English OS.*English CLI/).test(columns[4]),
                    f+' expected five operations in both OS languages');
        operations.forEach(function(op, i){
            var cells = rows[i+2].split('|');
            requireThat(cells.length===6 && cells[1].trim()==='`'+op+'`', f+' first-use row '+op);
        });
        ['8 + 1 = 9', 'NSAppleMusicUsageDescription', 'NSAppleEventsUsageDescription',
         'NSAudioCaptureUsageDescription', ja?'未確認':'unverified', ja?'表示回数':'dialog count'].forEach(function(term){
            requireThat(section.indexOf(term)>=0, f+' first-use checks lack '+term);
        });
        requireThat(section.split('\n').some(function(line){
            return line.indexOf('NSMicrophoneUsageDescription')>=0 &&
                   line.indexOf(ja?'マイク許可を要求しない':'no microphone prompt')>=0;
        }), f+' missing virtual-input exclusion');
    }
    // Check current contracts and quoted output, leaving migration notes and rejection cases intact.
    function currentCLI(file, f, s, ja) {
        function need(tokens, scope) {
            tokens.forEach(function(token){requireThat((scope || s).indexOf(token)>=0, f+' lacks '+token);});
        }
        function reject(pattern) {
            var stale = s.match(pattern);
            if (stale) throw Error(f+' obsolete CLI guidance: '+stale[0]);
        }
        if (file==='CLI-SPEC.md' || file==='EVENTS.md') {
            reject(/Inspect devices|音声キャプチャまたは入力|機器一覧は通常のみ|フルの英語表示|or shorthand/i);
            reject(/Existing names stay visible|(?:以前|既存)の該当名は一覧/i);
            var expected = file==='CLI-SPEC.md' ? '1' : '2';
            requireThat(s.split(/\n\s*\n/).some(function(paragraph) {
                var status = paragraph.match(ja?/終了コード\s*(\d+)/:/exit(?: code)?\s+(\d+)/i);
                return status && status[1]===expected && (ja?/バックアップ|退避/:/back\s*up/i).test(paragraph) &&
                       ['--list','--show','config.name','profiles','default_profile'].every(function(key){
                           return paragraph.indexOf(key)>=0;
                       });
            }), f+' missing profile recovery or wrong exit code');
            var record = s.match(/^\| (?:`boombox-record`|record) \|.*$/m);
            requireThat(record && (ja?/ミュージック.*(?:だけ|のみ).*直接録音/:/direct.*Music only|Music.only.*direct/i).test(record[0]),
                        f+' missing Music-only capture');
            if (file==='CLI-SPEC.md') {
                var format = s.match(/^\| format \|.*$/m);
                requireThat(format, f+' missing format row');
                need(['`--format mp3`','`--format aac`','`--format flac`','`--format alac`'],format[0]);
            } else {
                reject(/\[config\.name\] 名前を確認してください/);
                need(['[config.name] Check the name.']);
            }
        }
        if (file==='LIBRARY.md' || file==='tests/MANUAL.md') {
            reject(/INFO (?:コピー先|保存先|--resume の指定先)|`API側のみ`|「復旧確認」|\/ 整数PCM`|\/ 不明 \/ 不明`/);
            need(['`INFO Path for --resume`']);
            if (file==='LIBRARY.md') {
                need(['`INFO Destination`']);
                if (ja) need(['`Integer PCM`','`unknown`','`API only`','`INFO Recovery check`']);
            }
        }
        if (file==='SD-CARD.md') {
            reject(/画面の「超過」|成功・スキップ・失敗件数/);
            need(['`over`','`SAVED`','`EXISTING`','`EXCLUDED`','`FAILED`','`PENDING`']);
        }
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
        currentCLI(file,f,s,ja);
        if(file==='tests/MANUAL.md') firstUse(f,body,ja);
        if(file==='README.md'){
            contact(f,s);
            ['--preferences','--dry-run','--resume','--reset','--profile','Various Artists','SCR-B2','converted/','M3U8','brew install','brew upgrade','brew uninstall'].forEach(function(token){
                requireThat(s.indexOf(token)>=0,f+' lacks '+token);
            });
            s.split('\n').forEach(function(line){
                var match=line.match(/^boombox-([\w-]+)\s/);
                if(!match) return;
                var help=read('packaging/help/boombox-'+match[1]+'.txt');
                (line.match(/--[a-z][-a-z]*/g)||[]).forEach(function(opt) {
                    requireThat(help.indexOf(opt)>=0,f+' invalid example '+line);
                });
            });
        }
    }
    files.forEach(function(f){check(f,false);check(f,true);});
    ['bug','device'].forEach(function(name){var f='.github/ISSUE_TEMPLATE/'+name+'.md';contact(f,read(f));});
    return 'PASS '+files.length+' language pairs, '+links+' links, headings, examples and issue templates\n'+
           'PASS first-use manuals: 5 operations × 2 OS languages, 9 usage descriptions per language\n'+
           'PASS current CLI contracts, event examples and output labels in both languages';
}
