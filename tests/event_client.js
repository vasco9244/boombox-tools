// JXA test client. Validate the schema subset used by the two local contracts.
// Cross-event invariants, hand-off checks and GUI state are separate.
ObjC.import("Foundation")
function read(path) {
    const string = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null)
    if (!string.js) throw Error("missing " + path)
    return ObjC.unwrap(string)
}
function check(ok, label) { if (!ok) throw Error(label || "assertion failed") }
const is = (x,t) => t === "integer" ? Number.isInteger(x) :
    t === "array" ? Array.isArray(x) : t === "null" ? x === null :
    t === "object" ? x !== null && typeof x === "object" && !Array.isArray(x) : typeof x === t
function validate(schema, x, root = schema) {
    const v = (s,y) => validate(s,y,root)
    const same = (a,b) => JSON.stringify(a) === JSON.stringify(b)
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
    check(text.endsWith("\n") && !/[\r\uFEFF]/.test(text),"framing")
    return text.slice(0,-1).split("\n").map(s => JSON.parse(s))
}
const events = (rows,type) => rows.filter(x=>x.type === type).map(x=>x.data)
const items = rows => events(rows,"item_finished")
const final = rows => rows[rows.length-1].data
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
    check(JSON.stringify(events(rows,"artifact").map(({display_key,...raw})=>raw))===JSON.stringify(end.artifacts),"artifacts")
    check((rc===130 || rc===143)===(end.status==="cancelled"),"cancel status")
    if(rc===130) check(["user_cancel","sigint"].includes(end.reason),"interrupt reason")
    if(rc===143) check(end.reason==="sigterm","terminate reason")
    if(end.status==="partial") check(end.artifacts.length>0 || end.effects.some(e=>e.state==="changed"),"partial")
    const artifacts=new Set()
    for (const a of end.artifacts) {
        check(!artifacts.has(a.item_id),"duplicate artifact")
        artifacts.add(a.item_id)
    }
    const done=items(rows).filter(i=>["matched","saved"].includes(i.state))
    check(done.every(i=>artifacts.has(i.item_id)),"missing audio")
    const unknown = events(rows,"warning").some(w=>!["audio.peak","artwork.unavailable","artwork.invalid","artwork.write","artwork.unsupported"].includes(w.code))
    return {notices, ready:!unknown && rc===0 && done.length>0 && done.length===end.artifacts.length &&
        end.artifacts.every(a=>a.verified && a.kind==="audio" && a.sha256 && done.some(i=>i.item_id===a.item_id && i.occurrence===a.occurrence))}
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
    if (argv[2] === "card") return cardChecks(load)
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
    return "PASS client T01 T04 T06 T07 T13 T16 T17 T18 T21"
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
