// JXA test client. Validate the schema subset used by the two local contracts.
// Cross-event invariants, hand-off checks and GUI state are separate.
ObjC.import("Foundation")
function read(path) {
    // Foundation can consume a leading BOM when decoding UTF-8.
    const bytes = $.NSData.dataWithContentsOfFile(path)
    if (Number(bytes.length)>=3)
        check(ObjC.unwrap(bytes.subdataWithRange($.NSMakeRange(0,3)).base64EncodedStringWithOptions(0))!=="77u/","leading BOM")
    const string = $.NSString.alloc.initWithDataEncoding(bytes, $.NSUTF8StringEncoding)
    if (!string.js) throw Error("missing " + path)
    return ObjC.unwrap(string)
}
function check(ok, label) { if (!ok) throw Error(label || "assertion failed") }
const is = (x,t) => t === "integer" ? Number.isInteger(x) :
    t === "array" ? Array.isArray(x) : t === "null" ? x === null :
    t === "object" ? x !== null && typeof x === "object" && !Array.isArray(x) : typeof x === t
function validate(schema, x, root = schema) {
    const v = (s,y) => validate(s,y,root)
    const same = equal
    if (typeof schema === "boolean") return schema
    if (schema.$ref && !v(schema.$ref.slice(2).split("/").reduce((s,k) => s[k],root),x)) return false
    if (schema.type && ![].concat(schema.type).some(t => is(x,t))) return false
    if ("const" in schema && !same(x,schema.const)) return false
    if (schema.enum && !schema.enum.some(y => same(x,y))) return false
    if (schema.if && !v((v(schema.if,x) ? schema.then : schema.else) || {},x)) return false
    if (schema.not && v(schema.not,x)) return false
    if (schema.allOf && !schema.allOf.every(s => v(s,x))) return false
    if (schema.oneOf && schema.oneOf.filter(s => v(s,x)).length !== 1) return false
    if (schema.anyOf && !schema.anyOf.some(s => v(s,x))) return false
    if (typeof x === "string") {
        if (schema.pattern && !new RegExp(schema.pattern).test(x)) return false
        if (schema.format === "uuid" && !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(x)) return false
        if (Array.from(x).length < schema.minLength) return false
    }
    if (typeof x === "number" && (!Number.isFinite(x) || x < schema.minimum || x <= schema.exclusiveMinimum)) return false
    if (Array.isArray(x)) {
        if (x.length < schema.minItems || x.length > schema.maxItems) return false
        if (schema.items && !x.every(y => v(schema.items,y))) return false
    }
    if (is(x,"object")) {
        if (schema.required && !schema.required.every(k => Object.prototype.hasOwnProperty.call(x,k))) return false
        const fields = schema.properties || {}
        for (const k of Object.keys(x)) {
            if (Object.prototype.hasOwnProperty.call(fields,k)) { if (!v(fields[k],x[k])) return false }
            else if ("additionalProperties" in schema && !v(schema.additionalProperties,x[k])) return false
        }
    }
    return true
}
function decode(text) {
    check(text.endsWith("\n") && !text.startsWith("\uFEFF") && !text.includes("\r"),"framing")
    return text.slice(0,-1).split("\n").map(s => JSON.parse(s))
}
const events = (rows,type) => rows.filter(x=>x.type === type).map(x=>x.data)
const items = rows => events(rows,"item_finished")
const final = rows => rows[rows.length-1].data
// JSON object keys are unordered. Array positions, including artifacts, matter.
function equal(a,b) {
    if (a===b) return true
    if (a===null || b===null || typeof a!=="object" || typeof b!=="object" || Array.isArray(a)!==Array.isArray(b)) return false
    return Object.keys(a).length===Object.keys(b).length &&
        Object.keys(a).every(k=>Object.prototype.hasOwnProperty.call(b,k) && equal(a[k],b[k]))
}
function checkOperation(rows,rc) {
    const command=rows[0].command.slice(8), op=rows[0].data.operation
    const allowed={config:["list","show","resolve","validate","check-medium"],convert:["plan","convert"],
        writesd:["plan"],tracks:["selection"],record:["plan","test","resume","record"],export:["plan","export"]}
    const end=final(rows), counts=end.counts, summary=end.summary, audio=end.artifacts
    const details=items(rows), stops=events(rows,"stop_requested")
    const stopped=rc===130 || rc===143
    check(allowed[command] && (allowed[command].includes(op) || (op==="invalid" && rc===2)),"operation")
    check(stopped===["sigint","sigterm","user_cancel"].includes(end.reason),"cancel reason")
    if (stopped && end.reason!=="user_cancel") {
        check(stops.length===1 && stops[0].signal===rc-128,"missing stop")
    } else check(!stops.length,"unexpected stop")
    check(!counts.cancelled || stopped,"unexpected cancelled item")
    if (rc && !stopped) {
        check(!["completed","planned","all_existing"].includes(end.reason) && events(rows,"error").length>0,"failure reason")
        check(end.status!=="failed" || !audio.length,"undisclosed partial")
    }
    if (rc===0 && !["convert","writesd"].includes(command)) check(end.reason==="completed","success reason")
    if (command==="writesd") {
        check(equal(end.effects,[{kind:"sd_write",state:"unchanged",deleted:0,copied:0}]) && !audio.length,"inspection changed media")
        checkCard(rows,rc)
    } else {
        check(!end.effects.some(x=>x.kind==="sd_write"),"unexpected media effect")
    }
    if (command==="convert" || command==="writesd") {
        if (!rc || "inputs" in summary) {
            check(summary.existing===(counts.existing||0) && summary.saved===(counts.saved||0) &&
                  summary.excluded===(counts.excluded||0),"summary totals")
            check(summary.inputs===details.length || (rc!==0 && command==="writesd" && summary.inputs>=details.length),"input count")
        }
        if (command==="convert") checkConversion(rows,rc)
    } else if (command==="config") {
        check(!details.length && !end.effects.length && !audio.length && events(rows,"settings").length===(rc?0:1),"settings operation")
    } else checkSelection(rows,rc,command,op)
}
// Selection.tracks describes the whole collection. A recording can legitimately
// plan a slice (--from/--limit), or stop before the last plan or detail arrives.
function checkSelection(rows,rc,command,op) {
    const {summary,counts,artifacts,effects}=final(rows)
    const plans=events(rows,"plan"), selected=plans[0], details=items(rows)
    if (op==="plan" || op==="selection") check(!artifacts.length && !effects.length,"preview changed audio")
    if (!selected) {
        check(rc!==0 && !details.length && !artifacts.length && !("recordable" in summary),"missing selection")
        return
    }
    check(selected.selection && selected.selection===summary.selection,"selection")
    const total=selected.tracks, targets=new Map()
    const recording=command==="record", preview=op==="plan"
    const sample=op==="test" || (preview && summary.sample_seconds!=null)
    let eligible=0
    for (const plan of plans.slice(1)) {
        const n=plan.ordinal
        check(command!=="tracks" && n<=total && plan.item_id===rows[0].run_id+":"+n &&
              plan.occurrence===selected.selection+":"+n && !targets.has(n),"invalid track plan")
        targets.set(n,plan)
        if (recording) {
            if (plan.action==="skip") check(plan.reason_code==="record.ineligible","record skip")
            else {
                check(plan.action===(sample?"sample":"record") && plan.reason_code==="audio.protected","record plan")
                eligible++
            }
        } else check(plan.action==="skip" || (plan.action==="export" && plan.reason_code==="audio.exportable"),"export plan")
    }
    const errors=new Map(events(rows,"error").map(e=>[e.item_id,e.code]))
    for (const item of details) {
        const {ordinal:n,state,reason_code:reason}=item
        check(n<=total && (state==="sample" && !("occurrence" in item) ||
              item.occurrence===selected.selection+":"+n),"occurrence")
        if (command==="tracks") {
            check(state==="planned","query item")
            continue
        }
        const plan=targets.get(n)
        check(plan && plan.item_id===item.item_id,"unplanned")
        if (state==="cancelled" || state==="failed") {
            check(rc!==0 && !preview,"unexpected failure")
            if (state==="failed") check(reason===errors.get(item.item_id),"failure reason")
            if (recording && state==="cancelled") check(reason==="record.interrupted","record cancellation")
        } else if (plan.action==="skip") {
            check(state==="skipped" && reason===plan.reason_code,"skip reason")
        } else if (preview) {
            if (recording && summary.resume && ["resume.matched","resume.pending"].includes(reason))
                check(state==="skipped","resume preview")
            else check(state==="planned" && reason===plan.reason_code,"preview reason")
        } else if (op==="resume" && state==="matched") {
            check(reason==="resume.matched","resume reason")
        } else if (sample) {
            check(state==="sample" && reason==="record.sample","sample reason")
        } else {
            check(state==="saved" && reason===(recording?"record.saved":plan.reason_code),"save reason")
        }
    }
    if (!rc) {
        check(details.length===(recording?targets.size:total),"incomplete result")
        if (command==="tracks") {
            const tally={record:0,export:0,review:0,excluded:0}
            for (const item of details) tally[item.action]++
            check(equal(tally,summary.actions),"query actions")
        }
    }
    if (recording && (!rc || targets.size || "recordable" in summary)) {
        const {recordable,remaining,resume}=summary
        check(typeof resume==="boolean" && (preview || resume===(op==="resume")),"resume mode")
        check(preview || (summary.sample_seconds!=null)===sample,"sample mode")
        check(Number.isInteger(recordable) && eligible<=recordable && recordable<=total &&
              (rc!==0 || (targets.size>0 && eligible===recordable)),"record targets")
        const matched=preview ? details.filter(i=>i.reason_code==="resume.matched").length : counts.matched||0
        const completed=matched+(counts.saved||0)
        check((summary.matched===undefined ? 0 : summary.matched)===matched && completed<=eligible &&
              remaining===recordable-completed,"record remaining")
        if (!rc && !preview && !sample) check(remaining===0,"unfinished recording")
    }
    if (summary.playlist_layout==="compilation")
        check(!effects.some(e=>e.kind==="m3u8") && !("playlist_path" in summary),"obsolete playlist publication")
    if ("playlist_ordinals" in summary)
        check(new Set(summary.playlist_ordinals).size===summary.playlist_count &&
              summary.playlist_ordinals.length===summary.playlist_count &&
              summary.playlist_ordinals.every(n=>Number.isInteger(n) && n>0 && n<=total),"playlist")
    if (effects.some(x=>x.kind==="settings_restore" && x.state==="failed")) check(rc!==0,"restore failure")
}
function checkConversion(rows,rc) {
    const end=final(rows), preview=rows[0].data.operation==="plan", details=items(rows)
    const plans=events(rows,"plan"), artifacts=new Map(end.artifacts.map(x=>[x.item_id,x]))
    check(!end.effects.length && (!preview || !artifacts.size),"conversion effects")
    if (!rc || plans.length) check(plans.length===1 && plans[0].settings.dry_run===preview,"conversion mode")
    if (!rc) {
        const s=end.summary
        const reason=!s.inputs?"empty":s.excluded===s.inputs?"all_excluded":s.existing===s.inputs?"all_existing":preview?"planned":"completed"
        check(reason===end.reason,"conversion result")
    }
    const settings=plans.length ? plans[0].settings : null
    const formats=["MP3","FLAC","AAC","ALAC"]
    for (const item of details) {
        const a=artifacts.get(item.item_id)
        if (item.state==="failed") { check(rc!==0 && (!a || !a.verified),"failed output"); continue }
        check(typeof item.source==="string" && item.source.length>0,"input path")
        if (item.state==="excluded") {
            check(item.action==="exclude" && item.reason_code===item.decision && !a,"exclusion")
            continue
        }
        check(["copy","encode"].includes(item.action) && typeof item.target==="string" && item.target.length>0 &&
              (item.action==="copy")===(item.decision==="audio.compatible"),"conversion action")
        const input=item.input_format, output=item.output_format
        check(settings && formats.includes(input) && formats.includes(output),"audio format")
        if (item.action==="copy") {
            check(input===output && (settings.copy_only===true || settings.format===input.toLowerCase() ||
                (Array.isArray(settings.passthrough) && settings.passthrough.includes(input.toLowerCase()))),"passthrough")
        } else {
            check(settings.copy_only===false && settings.format===output.toLowerCase(),"encoding target")
        }
        if (item.state==="saved") {
            check(!preview && item.reason_code==="audio.verified" && a && a.verified && a.sha256 && a.kind==="audio" &&
                  a.path===item.target && a.source===item.source,"saved target")
        } else {
            check(!a && ((item.state==="existing" && item.reason_code==="output.exists") ||
                  (preview && item.state==="planned" && item.reason_code===item.decision)),"unexpected conversion state")
        }
    }
    if (!rc) check((end.counts.saved||0)===artifacts.size,"unexpected output")
}
function checkCard(rows,rc) {
    const plans=events(rows,"plan"), end=final(rows)
    const cards=plans.filter(x=>x.plan_id), files=items(rows).filter(x=>x.state==="planned")
    if (rc===0) check(cards.length===1 && files.length>0 && end.reason==="planned","card result")
    if (!cards.length) { check(rc!==0 && !files.length,"no plan"); return }
    const card=cards[0], entries=events(rows,"entry")
    check(cards.length===1 && card.approval==="not_requested" && card.plan_id===rows[0].run_id,"approval")
    check(plans.length>=3 && card===plans[2] && equal(card.settings,plans[0].settings) &&
          equal(card.medium,plans[1].medium) && card.settings.dry_run===true && card.medium.volume===card.settings.volume,"media identity")
    check(card.tracks+(end.counts.excluded||0)===end.summary.inputs,"plan count")
    check(items(rows).every(i=>i.state==="planned" || (i.state==="excluded" && i.action==="exclude")),"card items")
    const formats={mp3:0,aac:0,alac:0,flac:0}, targets=new Set(), sources=new Set()
    let bytes=0
    for (const [i,f] of files.entries()) {
        check(f.action==="copy" && f.reason_code==="media.copy" && f.position===i+1 && f.sha256 &&
              f.source.startsWith("/") && f.target.startsWith("/Volumes/"+card.medium.volume+"/") &&
              !f.target.split("/").includes("..") && !sources.has(f.source),"copy plan")
        sources.add(f.source)
        if (!rc) check(!targets.has(f.target),"duplicate target")
        targets.add(f.target)
        formats[f.input_format.toLowerCase()]++
        bytes+=Number(f.identity.split(":")[2])
    }
    if (!rc || files.length===card.tracks) {
        check(files.length===card.tracks && bytes===card.bytes && equal(formats,card.formats),"card details")
    }
    if (rc) return
    const erase=plans.filter(x=>"erase_files" in x), capacity=plans.filter(x=>"required_bytes" in x)
    check(erase.length===1 && erase[0].other===0 && capacity.length===1 &&
          capacity[0].available_bytes>=capacity[0].required_bytes && capacity[0].required_bytes>=bytes,"capacity")
    const remove=entries.filter(x=>x.action==="erase")
    check(erase[0].retained===entries.length-remove.length &&
          erase[0].erase_directories===remove.filter(x=>x.kind==="d").length &&
          erase[0].erase_files===remove.length-erase[0].erase_directories,"erase count")
}
function receive(rows,rc) {
    const first = rows[0], end = final(rows), counts = {}, ids = new Set(), notices = []
    check(first.type === "started" && rows[rows.length-1].type === "result","incomplete")
    for (let i = 0; i < rows.length; ++i) {
        const {command,seq,run_id,type,data} = rows[i]
        check(seq === i+1 && first.command === command && first.run_id === run_id,"sequence")
        check((i===0) === (type==="started") && (i===rows.length-1) === (type==="result"),"terminal")
        if (type === "progress") check(data.total === null || data.completed <= data.total,"overflow")
        if (type === "item_finished") {
            check(data.item_id === run_id+":"+data.ordinal && !ids.has(data.item_id),"duplicate")
            ids.add(data.item_id)
            counts[data.state] = (counts[data.state]||0)+1
        }
        if (type === "warning" || type === "error") notices.push(data.code+" "+data.message)
    }
    check(new Set(Object.keys(counts).concat(Object.keys(end.counts))).size === Object.keys(counts).length &&
          Object.keys(counts).every(k=>counts[k]===end.counts[k]),"counts")
    check(end.exit_code===rc && (end.status==="success") === (rc===0),"status")
    check(!(!rc && (counts.failed || events(rows,"error").length)),"false success")
    check(equal(events(rows,"artifact").map(({display_key,...raw})=>raw),end.artifacts),"artifacts")
    checkOperation(rows,rc)
    check((rc===130 || rc===143)===(end.status==="cancelled"),"cancel status")
    if(rc===130) check(["user_cancel","sigint"].includes(end.reason),"interrupt reason")
    if(rc===143) check(end.reason==="sigterm","terminate reason")
    if(end.status==="partial") check(end.artifacts.length>0 || end.effects.some(e=>e.state==="changed"),"partial")
    const details=new Map(items(rows).map(item=>[item.item_id,item]))
    const artifacts=new Set(), paths=new Set()
    for (const a of end.artifacts) {
        const item=details.get(a.item_id)
        check(item && !artifacts.has(a.item_id),"duplicate or unplanned artifact")
        artifacts.add(a.item_id)
        // Files may no longer exist when replaying evidence. Compare absolute
        // destinations, never track IDs or hashes (repeated songs are valid).
        const parts=a.path.split("/").filter(p=>p && p!==".")
        const path=parts.join("/")
        check(a.path.startsWith("/") && path && !parts.includes("..") && !paths.has(path),"artifact path")
        paths.add(path)
        if (item.state==="sample") check(a.kind==="sample" && !a.verified,"sample artifact")
        else if (item.state==="failed" || item.state==="cancelled")
            check(rc!==0 && !a.verified,"failed artifact")
        else check(["saved","matched"].includes(item.state) && a.kind==="audio" && a.verified &&
              a.sha256 && a.occurrence===item.occurrence,"unverified or unrelated audio")
    }
    const done=items(rows).filter(i=>["matched","saved"].includes(i.state))
    check(items(rows).every(i=>!["matched","saved","sample"].includes(i.state) || artifacts.has(i.item_id)),"missing audio")
    const unknown = events(rows,"warning").some(w=>!["audio.peak","artwork.unavailable","artwork.invalid","artwork.write","artwork.unsupported"].includes(w.code))
    return {notices, ready:!unknown && rc===0 && done.length>0 && done.length===end.artifacts.length}
}
function compare(files, plan) {
    const expected = new Map(files.map(x=>[x.path,x.sha256]))
    const extra = []
    for (const row of plan) {
        if (!expected.has(row.source) || expected.get(row.source)!==row.sha256) extra.push(row.source)
        else expected.delete(row.source)
    }
    return {missing:Array.from(expected.keys()),extra,match:!expected.size && !extra.length &&
        files.length===plan.length && plan.length>0}
}
function run(argv) {
    const root=argv[0], base=argv[1]
    const schema = JSON.parse(read(root+"/CLI-v2.schema.json"))
    const load = name => {
        const rows=decode(read(base+"/"+name+".jsonl"))
        for(const row of rows) check(validate(schema,row),name+" schema "+row.seq+" "+row.type)
        receive(rows,Number(read(base+"/"+name+".rc")))
        return rows
    }
    if(argv[2]==="--handoff") return handoffChecks(schema,load)
    if(argv[2]==="--review") return reviewChecks(load,base)
    if(argv[2]==="--mutations") {
        mutationChecks(schema,load(argv[3]),argv[3]==="card")
        return "PASS mutations "+argv[3]
    }
    if(argv[2]==="--file") { load(argv[3]); return "PASS file "+argv[3] }
    if(argv[2]==="--faults") {
        const [disconnect,erase]=JSON.parse(read(base+"/faults.json"))
        const subjects=items(load("card")).length
        for (const effect of [disconnect,erase]) {
            check(validate(schema.$defs.result.properties.effects,[effect],schema))
            const remaining=subjects-effect.copied
            check(effect.state==="changed" && effect.deleted>0 && remaining>0,"reinspection needed")
            check(effect===erase ? remaining===201 && effect.deleted===5 : remaining===118 && effect.copied===83)
        }
        return "PASS partial media effects require reinspection"
    }
    for(const file of argv.slice(2)) load(file)
    if (argv[2] === "card") { mutationChecks(schema,load("card"),true); return cardChecks(load) }
    const compatible = caps=>caps.schemas.includes("2.0") && caps.events.includes("convert")
    check(!compatible({schemas:["1.0"],events:["convert"]}) && !compatible({schemas:["2.0"],events:[]}))
    const legacy = JSON.parse(read(root+"/CLI-v1.schema.json"))
    for(const name of ["query","error"]) {
        const row = JSON.parse(read(base+"/"+name+".json"))
        check(validate(legacy,row),"v1 "+name)
        delete row.data
        check(!validate(legacy,row),"v1 reject")
    }
    const good=load("copy")
    check(receive(good,0).ready,"verified handoff")
    const reject = f => { let caught=false; try{f()}catch(_){caught=true} check(caught,"invalid accepted") }
    reject(()=>decode("{broken}\n"))
    reject(()=>decode("{}"))
    for (const bad of [good.slice(0,-1),good.concat(good.slice(-1)),good.concat([good[1]]),good.slice().reverse()]) reject(()=>receive(bad,0))
    reject(()=>receive(good,1))
    for (const mutate of [r=>r[1].run_id="other",r=>r[1].seq++,r=>final(r).counts.saved++]) {
        const rows=JSON.parse(JSON.stringify(good)); mutate(rows); reject(()=>receive(rows,0))
    }
    for (const bad of [{type:"next"},{schema_version:"99.0"},{data:{}},{seq:-1}])
        check(!validate(schema,Object.assign({},good[0],bad)),"schema negative")
    const unfamiliar=load("copy")
    unfamiliar.splice(1,0,Object.assign({},good[0],{type:"warning",data:{code:"future.unknown",message:"Review",retryable:false,details:{}}}))
    unfamiliar.forEach((r,i)=>r.seq=i+1)
    const hold=receive(unfamiliar,0)
    check(!hold.ready && hold.notices.includes("future.unknown Review"),"unknown warning")
    const handoffs=handoffChecks(schema,load)
    const pending=load("pendingPreview")
    check(!receive(pending,0).ready,"pending preview advanced")
    const premature=JSON.parse(JSON.stringify(pending))
    Object.assign(final(premature).summary,{matched:2,remaining:0})
    check(premature.every(row=>validate(schema,row)),"pending preview schema")
    reject(()=>receive(premature,0))
    for (const name of ["limited","onlyMatched","passthrough"]) check(receive(load(name),0).ready,name+" handoff")
    mutationChecks(schema,good,false)
    const files=final(good).artifacts
    const mapped=files.map(a=>({source:a.path,sha256:a.sha256}))
    check(compare(files,mapped).match)
    const extra={source:"older.mp3",sha256:"different"}
    check(!compare(files,[extra]).match && !compare(files,mapped.concat(extra)).match)
    check(!compare(files,[Object.assign({},mapped[0],{sha256:"replaced"})]).match)
    const old=Array.from({length:200},(_,i)=>({path:"/"+i,sha256:"hash"+i}))
    check(compare(old.slice(0,199),old.map(a=>({source:a.path,sha256:a.sha256}))).extra[0]==="/199")
    const replaced=old.map(a=>({source:a.path,sha256:a.sha256}))
    replaced[198]=extra
    const delta=compare(old,replaced)
    check(delta.missing[0]==="/198" && delta.extra[0]===extra.source && !delta.match)
    const first=load("export"), second=load("record"), resumed=load("resume")
    const reversed=load("export")
    final(reversed).artifacts.reverse()
    reject(()=>receive(reversed,0))
    const combine = (...runs) => {
        const completed = new Set()
        for (const run of runs) {
            check(final(run).summary.selection===final(first).summary.selection,"selection changed")
            for (const a of final(run).artifacts) if(a.kind==="audio" && a.verified) completed.add(a.occurrence)
        }
        return completed.size
    }
    check(combine(first)===77 && combine(second)===124 && combine(first,second)===201,"reverse")
    const stopped=load("stopped")
    check(combine(first,stopped)===140 && final(stopped).summary.remaining===61,"stopped")
    check(combine(first,stopped,resumed)===201 && final(resumed).counts.matched===63,"resume")
    check(combine(load("sample"))===0,"sample")
    const warnings = events(first,"warning")
    check(warnings.length===1 && warnings[0].item_id===first[0].run_id+":13","artwork occurrence")
    check(warnings[0].details.ordinal===13 && receive(load("take"),0).ready,"typed recording and export warnings")
    check(!validate(schema.$defs.issue,Object.assign({},warnings[0],{details:{ordinal:"13"}}),schema),"typed detail rejection")
    warnings[0].message="Artwork not available"
    check(combine(first)===77 && receive(first,0).ready,"translated")
    // Replay only those states without a shipping writer (registration and UI).
    const ui=new Workflow()
    for(const x of first.concat(stopped,resumed)) {
        ui.update(x.command,x.type,x.data)
        if(x.command==="boombox-record" && x.type==="progress" && x.data.stage==="record" && x.data.completed===0)
            check((x.data.total===124 && ui.audio.size===77)||(x.data.total===61 && ui.audio.size===140),"stage denominator")
    }
    check(ui.audio.size===201 && ui.stages.get("boombox-record").state==="success")
    for(const x of load("sample")) ui.update(x.command,x.type,x.data)
    check(ui.audio.size===201)
    const fresh=Array.from({length:14},(_,i)=>({ordinal:i+1,state:i<2?"existing":"registered"}))
    const importUI=new Workflow()
    for(const item of fresh) importUI.update("import","item_finished",item)
    check(importUI.registered.length===12 && importUI.registered[0]===3)
    for (const start of [0,1,2,3]) {
        const stages=["import","export","convert","write"]
        const ui=new Workflow()
        for (const s of stages.slice(start)) {
            const step=(type,data)=>ui.update(s,type,data)
            step("started",{})
            check(ui.stages.get(s).state==="running")
            step("progress",{stage:s,completed:0,total:null})
            check(ui.stages.get(s).total===null)
            step("heartbeat",{})
            check(ui.stages.get(s).completed===0)
            step("progress",{stage:s,completed:0,total:0})
            check(ui.stages.get(s).total===0)
            step("progress",{stage:s,completed:77,total:201})
            step("stop_requested",{})
            check(ui.stages.get(s).state==="stopping" && ui.stages.get(s).completed===77)
            step("result",{status:"cancelled",exit_code:130,reason:"user_cancel"})
            check(ui.stages.get(s).state==="cancelled" && ui.stages.get(s).completed===77)
            step("started",{})
            step("progress",{stage:s,completed:201,total:201})
            check(ui.stages.get(s).state==="running")
            step("result",{status:"success"})
            check(ui.stages.get(s).state==="success")
        }
        check(stages.slice(0,start).every(s=>!ui.stages.has(s)) && !ui.approved)
    }
    const cancelled=[good[0],Object.assign({},good[1],{seq:2,type:"result",data:{
        status:"cancelled",reason:"user_cancel",exit_code:130,counts:{},artifacts:[],effects:[],summary:{}}})]
    check(validate(schema,cancelled[1]) && !receive(cancelled,130).ready)
    reject(()=>receive(cancelled,0))
    const signals=[load("sigint"),load("sigterm")]
    for(const r of signals) check(events(r,"stop_requested").length===1 && final(r).status==="cancelled")
    check(!receive(load("existing"),0).ready && !receive(load("sample"),0).ready)
    check(!receive(stopped,1).ready && !receive(load("partial"),1).ready)
    const labels={"warning.artwork.unavailable":["表紙なし","No cover"]}
    check(labels[warnings[0].display_key].length===2)
    return "PASS client T01 T04 T06 T07 T13 T16 T17 T18 T21\n"+handoffs
}

// The UI stores phase-local counters separately from verified full recordings.
// No user input, registration, media access or URL lookup on initialization.
class Workflow {
    constructor() {
        this.stages=new Map()
        this.audio=new Set()
        this.registered=[]
        this.approved=false
    }
    update(name,type,data) {
        if(type==="started") this.stages.set(name,{state:"running",completed:0,total:null})
        const phase=this.stages.get(name)
        if(type==="progress") Object.assign(phase,data)
        if(type==="stop_requested") phase.state="stopping"
        if(type==="result") phase.state=data.status
        if(type==="artifact" && data.kind==="audio" && data.verified && data.occurrence)
            this.audio.add(data.occurrence)
        if(type==="item_finished" && data.state==="registered") this.registered.push(data.ordinal)
    }
}

function cardChecks(load) {
    const card=load("card"), old=load("redraw"), next=load("again")
    const phase=events(card,"plan")
    const files=items(card).filter(x=>x.state==="planned")
    const erased=events(card,"entry").filter(x=>x.action==="erase")
    check(files.length===201 && phase.some(p=>p.erase_files===erased.length && p.other===0),"erase entry count")
    check(erased.filter(x=>!x.path.split("/").pop().startsWith("._")).length===200,"old songs")
    check(phase.some(p=>p.available_bytes>=p.required_bytes && p.required_bytes>0))
    const resolution=events(load("write-settings"),"settings")[0]
    check(resolution.resolution_target==="writesd" && equal(resolution.resolved,events(old,"plan")[0].settings),"card settings")
    const snapshot=JSON.stringify(files)
    const display=files.slice().sort((a,b)=>a.source.localeCompare(b.source))
    display.sort((a,b)=>a.position-b.position)
    check(JSON.stringify(display)===snapshot && files.every((x,i)=>x.target.split("/").pop().startsWith(String(i+1).padStart(3,"0")+" ")))
    const planID=rows=>events(rows,"plan").find(p=>p.plan_id).plan_id
    const signature = rows => JSON.stringify([planID(rows),events(rows,"plan"),events(rows,"entry"),items(rows)])
    check(planID(old)!==planID(next) && signature(old)!==signature(next))
    for(const [type,key] of [["plan","settings"],["plan","medium"],["entry","identity"],["item_finished","sha256"],["item_finished","position"],["item_finished","target"]]) {
        const changed=JSON.parse(JSON.stringify(card))
        const obj=events(changed,type).find(o=>key in o)
        check(obj,"plan field "+key)
        obj[key]="changed"
        check(signature(card)!==signature(changed),"expired "+key)
    }
    for (const r of [card,old,next,load("zero"),load("names"),load("other")])
        check(final(r).effects.every(e=>e.kind==="sd_write" && e.state==="unchanged" && !e.deleted && !e.copied))
    const saved=final(load("from")).artifacts
    check(compare(saved,items(load("same"))).match,"path/digest join")
    check(!compare(saved,items(load("extra"))).match)
    check(!compare(saved,items(load("different"))).match)
    return "PASS unchanged inspection, SHA reconciliation, frozen order, refreshed plan ID"
}


function reviewChecks(load,base) {
    function test(name,code) {
        const rows=load(name)
        check(final(rows).exit_code===code,name+" exit")
        return rows
    }
    function interrupted(name,sig) {
        const rows=test(name+sig,128+sig)
        const stops=events(rows,"stop_requested")
        check(stops.length===1 && stops[0].signal===sig && !receive(rows,128+sig).ready,"stop "+name)
        check(final(rows).reason===(sig===2?"sigint":"sigterm") && final(rows).status==="cancelled","cancel "+name)
        return rows
    }
    function cause(rows,code) {
        const failures=items(rows).filter(i=>i.state==="failed"), errors=events(rows,"error")
        check(failures.length===1 && failures[0].reason_code===code && errors.length===1 &&
              errors[0].item_id===failures[0].item_id && errors[0].code===code &&
              final(rows).reason==="record.failed","specific cause "+code)
    }
    for (const sig of [2,15]) {
        const skip=final(interrupted("skip",sig)), matched=final(interrupted("resume",sig))
        const active=final(interrupted("active",sig))
        check(equal(skip.counts,{skipped:200}) && skip.summary.remaining===1 && !skip.artifacts.length,"skip")
        check(equal(matched.counts,{matched:2,skipped:38}) && matched.summary.remaining===1 &&
              matched.artifacts.length===2 && matched.summary.playlist_count===2,"matched")
        check(equal(active.counts,{cancelled:1}) && active.summary.remaining===1 && !active.artifacts.length,"active")
        for (const r of [skip,matched,active])
            check(r.effects.some(e=>e.kind==="settings_restore" && e.state==="not_required"),"restore outcome")
        cause(test("seed"+sig,1),"playback.range_mismatch")
    }
    for (const name of ["tracks","record","export"]) {
        check(items(test(name,0)).length===5001,"control "+name)
        for (const sig of [2,15]) {
            const reported=items(interrupted(name,sig)).length
            check(reported>=1000 && reported<5001,"late stop "+name)
        }
    }
    cause(test("silent",1),"capture.silent")
    check(final(test("implicit",2)).reason==="config.invalid","encoder conflict")
    for (const mode of ["standard","explicit","override"]) {
        const code=mode==="override"?0:2
        const resolved=test("resolve-"+mode,code), plan=test("plan-"+mode,code)
        const write=events(test("write-"+mode,0),"settings")[0]
        if (code) check(final(resolved).reason===final(plan).reason && final(plan).reason==="config.invalid","reject "+mode)
        else {
            const config=events(resolved,"settings")[0]
            check(config.resolution_target==="convert" && equal(config.resolved,events(plan,"plan")[0].settings),"resolve convert")
        }
        check(write.resolution_target==="writesd" && equal(write.resolved,JSON.parse(read(base+"/"+mode+".json"))),"resolve writesd")
    }
    function progress(rows,done,total) {
        for(const stage of ["verify","convert"]) {
            const changes=events(rows,"progress").filter(p=>p.stage===stage)
            check(changes.length && changes[0].completed===0 && changes[changes.length-1].completed===done &&
                  changes.every((p,i)=>p.total===total && (!i || p.completed>=changes[i-1].completed)),"progress "+stage)
        }
    }
    check(events(test("dash",0),"settings")[0].resolution_target==="convert","profile is a value")
    check(equal(events(test("aac-settings",0),"settings")[0].resolved,events(test("aac-preview",0),"plan")[0].settings),"AAC settings")
    const mixed=test("mixed",0)
    check(equal(final(mixed).counts,{existing:1,saved:1}) && final(mixed).artifacts.length===1,"mixed")
    progress(mixed,1,1)
    for (const name of ["existing","excluded"]) {
        const rows=test(name,0)
        check(!final(rows).artifacts.length && !receive(rows,0).ready,"no verified output")
        progress(rows,0,0)
    }
    const broken=test("broken",1)
    check(equal(final(broken).counts,{saved:1,failed:1}) && !receive(broken,1).ready,"partial")
    progress(broken,1,1)
    progress(test("runtime",1),0,1)
    progress(interrupted("convert",15),0,1)
    check(final(test("unsafe",2)).reason==="config.name","unsafe profile")
    test("allowed",0)
    test("legacy",2)
    check(events(test("legacyList",0),"settings")[0].profiles["--Demo"].format==="flac","legacy preserved")
    check(events(test("legacyShow",0),"settings")[0].resolved.profile==="--Demo","legacy readable")
    const path=final(test("name",0)).artifacts[0].path
    check(path.endsWith("/x\uFEFFy.m4a"),"embedded FEFF")
    let refused=false
    try { decode("\uFEFF"+read(base+"/name.jsonl")) } catch (_) { refused=true }
    check(refused,"leading BOM")
    for (const suffix of ["","Preview"]) {
        check(items(test("locked"+suffix,1))[0].reason_code==="output.unavailable","read only")
        check(items(test("keep"+suffix,0))[0].state==="existing","read only skip")
    }
    for (const name of ["rootPreview","rootRun","tempFailed","previewTempFailed"]) {
        const rows=test(name,1), code=name.startsWith("root")?"workspace.permission":"workspace.create"
        check(final(rows).reason===code && !items(rows).length && !final(rows).artifacts.length &&
            equal(events(rows,"error").map(e=>e.code),[code]),"workspace "+name)
    }
    check(final(test("nestedTemp",0)).counts.planned===1,"external staging")
    check(items(test("conflict",1)).filter(x=>x.reason_code==="output.conflict").length===2,"real collision")
    return "PASS A B D E F G H: synchronized stops, settings, progress, error identity, names and permissions including workspace"
}


// These are single-field or coordinated changes to independent deep copies.
// Every mutated line must remain schema-valid: only the run can expose the fault.
function handoffChecks(schema,load) {
    const take=load("take"), copy=load("copy"), exported=load("export")
    const resume=load("resume"), plan=load("checkResume")
    for(const run of [take,copy,exported,resume]) check(receive(run,0).ready,"valid handoff")
    for(const run of [plan,load("preview"),load("sample"),load("mix")])
        check(!receive(run,0).ready,"preview or sample advanced")
    const songs=r=>events(r,"plan").filter(p=>p.item_id)
    const selection=r=>events(r,"plan").find(p=>p.selection)
    const alterFile=(rows,index,key,value)=>{
        events(rows,"artifact")[index][key]=value
        final(rows).artifacts[index][key]=value
    }
    const first=final(exported).artifacts
    check(songs(exported)[0].id===songs(exported)[1].id && first[0].sha256!==first[1].sha256 &&
        first[0].path!==first[1].path,"distinct outputs for repeated track")
    const faults=[
        ["selection-zero",take,r=>selection(r).tracks=0],
        ["recordable",take,r=>Object.assign(final(r).summary,{recordable:2,remaining:1})],
        ["saved-reason",take,r=>items(r)[0].reason_code="record.failed"],
        ["copy-format",copy,r=>items(r)[0].output_format="MP3"],
        ["shared-file",exported,r=>alterFile(r,1,"path",final(r).artifacts[0].path)],
        ["plan-out-of-range",resume,r=>selection(r).tracks--],
        ["duplicate-plan",exported,r=>Object.assign(songs(r)[1],songs(r)[0])],
        ["missing-occurrence",take,r=>{delete items(r)[0].occurrence; delete events(r,"artifact")[0].occurrence; delete final(r).artifacts[0].occurrence}],
        ["wrong-occurrence",exported,r=>alterFile(r,1,"occurrence",first[0].occurrence)],
        ["export-reason",exported,r=>items(r)[0].reason_code="export.failed"],
        ["resume-reason",resume,r=>items(r).find(i=>i.state==="matched").reason_code="record.saved"],
        ["missing-total",take,r=>delete final(r).summary.recordable],
        ["pretend-preview",take,r=>r[0].data.operation="test"],
        ["not-allowed",copy,r=>events(r,"plan")[0].settings.format="mp3"],
        ["encode-target",load("mix"),r=>items(r).find(i=>i.action==="encode").output_format="MP3"]
    ]
    const missed=[]
    for(const [label,original,change] of faults) {
        const rows=JSON.parse(JSON.stringify(original))
        change(rows)
        check(rows.every(row=>validate(schema,row)),label+" schema")
        let result
        try { result=receive(rows,0) } catch (e) {
            if (!(e instanceof Error) || e.name!=="Error") throw e
            continue
        }
        missed.push(label+" ready="+result.ready)
    }
    check(!missed.length,"inconsistencies accepted: "+missed.join(", "))
    return "PASS "+faults.length+" handoff contradictions rejected; valid take, copy, export, resume and previews"
}

// Mutate copies only. An invalid result must not get as far as a hand-off.
function mutationChecks(schema, good, card) {
    const failures=[]
    const cardPlan=r=>events(r,"plan").find(x=>x.plan_id)
    const invalid = card ? [
        r=>cardPlan(r).tracks--, r=>cardPlan(r).approval="invalid",
        r=>delete cardPlan(r).approval, r=>cardPlan(r).formats.mp3--,
        r=>items(r)[0].position=2, r=>items(r)[0].action="unknown",
        r=>items(r)[0].target=items(r)[1].target, r=>final(r).effects[0].copied++,
        r=>cardPlan(r).plan_id="00000000-0000-0000-0000-000000000000",
        r=>events(r,"plan").find(p=>p.erase_files!==undefined).erase_files++
    ] : [
        r=>final(r).summary.saved=0, r=>final(r).reason="user_cancel",
        r=>items(r)[0].target+="-changed", r=>items(r)[0].action="unknown",
        r=>items(r)[0].source+="-changed", r=>final(r).summary.existing++,
        r=>final(r).summary.inputs++, r=>r[0].data.operation="plan",
        r=>items(r)[0].reason_code="output.exists"
    ]
    const valid = rows=>rows.every(r=>validate(schema,r)) && (receive(rows,0).ready || card)
    const copy=()=>JSON.parse(JSON.stringify(good))
    check(valid(copy()),"valid original")
    for (const [i,change] of invalid.concat([rows=>invalid.forEach(f=>f(rows))]).entries()) {
        const rows=copy()
        change(rows)
        if (card && (i===1 || i===2)) check(!validate(schema,rows.find(r=>r.data.plan_id)),"schema approval")
        try { if (valid(rows)) failures.push(i) } catch (_) {}
    }
    if (!card) {
        const rows=copy(), value=final(rows).artifacts[0], swapped={}
        Object.keys(value).reverse().forEach(k=>swapped[k]=value[k])
        final(rows).artifacts[0]=swapped
        try { if (!valid(rows)) failures.push("order") } catch (_) { failures.push("order") }
    }
    check(!failures.length,"mutation "+(card?"card":"copy")+" "+failures.join(","))
}
