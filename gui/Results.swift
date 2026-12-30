import SwiftUI

struct Metrics:View {
    @EnvironmentObject var t:Words
    let row:Row
    var body:some View {
        HStack(spacing:22) {
            if row["selected"] != nil {
                metric(t.count(row.num("selected")),t.duration(row["total_duration_seconds"]))
                metric(t("record")+" · "+(row["new_recording_count"] is NSNull ? "—":String(row.num("new_recording_count"))),t.duration(row["recording_duration_seconds"]))
                metric(t("totalETA"),t.duration(row["estimated_seconds"]))
                if row["verified"] != nil {
                    metric(t("new"),"\(row.num("new"))")
                    metric(t("existing"),"\(row.num("existing"))")
                    metric(t("verified"),"\(row.num("verified"))")
                } else {
                    ForEach(["reuse","review","unavailable"],id:\.self) { key in
                        let count = row.rows().filter { $0.str("action") == key }.count
                        if count != 0 { metric(t(key),"\(count)") }
                    }
                }
            } else if row.str("command") == "import" {
                Text(t(row.str("input_kind"))).bold()
                ForEach(["planned","imported","existing","skipped","failed"],id:\.self) { k in
                    if row[k] != nil { metric(t(k),String(row.num(k))) }
                }
            }
            Spacer(minLength:0)
        }.padding(12).background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
    }
    func metric(_ name:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
    }
}
struct TracksView:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    var rows:[Row]
    var editable = false
    var notices = [Row]()
    @LocalState private var sortTitle = false
    @LocalState private var detail = -1
    var body:some View {
        let ordered = sortTitle ? rows.sorted { $0.str("title").localizedStandardCompare($1.str("title")) == .orderedAscending } : rows
        VStack(spacing:4) {
            HStack {
                if editable {
                    Button(t("all")) { s.marked = [] }.disabled(s.running)
                    Text(s.marked.isEmpty ? t("allTracks"):t.count(s.marked.count))
                }
                Spacer()
                Button { sortTitle.toggle() } label:{
                    Label(t(sortTitle ? "originalOrder":"sortTitle"),systemImage:"arrow.up.arrow.down")
                }.buttonStyle(.borderless)
            }.font(.caption)
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(ordered,id:\.position) { row in
                        let i = row.position
                        let warnings = notices.filter { $0.refers(to:row) }
                        HStack(spacing:10) {
                            if editable {
                                Toggle(t("choose")+" \(i)",isOn:Binding(get:{s.marked.contains(i)},set:{
                                    if $0 { s.marked.insert(i) } else { s.marked.remove(i) }
                                })).labelsHidden().toggleStyle(.checkbox).disabled(s.running).accessibilityIdentifier("row.select.\(i)")
                            }
                            Text(String(format:"%03d",row["write_ordinal"] as? Int ?? i)).monospacedDigit().foregroundStyle(.secondary)
                            VStack(alignment:.leading,spacing:4) {
                                Text(verbatim:row.str("title")).lineLimit(2).help(row.str("title")).fontWeight(.medium)
                                let path = row.str("relative_path")
                                Text(verbatim:path.isEmpty ? [row.str("artist"),row.obj("collection").str("name")].filter{!$0.isEmpty}.joined(separator:" · ") : path)
                                    .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary).help(path)
                            }
                            Spacer()
                            if !warnings.isEmpty {
                                VStack(alignment:.leading) {
                                    ForEach(warnings.indices,id:\.self) { index in
                                        let warning = warnings[index]
                                        Button { detail = i } label:{
                                            Label(t.warning(warning),systemImage:"exclamationmark.triangle")
                                        }.buttonStyle(.plain).foregroundStyle(.orange).help(warning.str("message"))
                                            .accessibilityIdentifier("row.warning.\(i)")
                                    }
                                }
                            }
                            if row["duration_seconds"] != nil { Text(t.duration(row["duration_seconds"])).monospacedDigit().font(.callout) }
                            VStack(alignment:.trailing,spacing:3) {
                                Text(t(row.str("action"))).fontWeight(.medium)
                                let op = row.str("operation")
                                let key = op.isEmpty ? row.str("reason") : op
                                Text(t.reason(key)).font(.caption).foregroundStyle(.secondary)
                                if row.str("action") == "record" {
                                    Text(t("range")+" "+t.duration(row["start"])+" – "+t.duration(row["end"])).font(.caption)
                                }
                                if !row.str("state").isEmpty { Text(t(row.str("state"))).font(.caption) }
                            }.foregroundStyle(["failed","review","unavailable"].contains(row.str("action")) || ["unavailable","conflict"].contains(row.str("state")) ? Color.orange : Color.primary)
                            Button { detail = i == detail ? -1 : i } label: { Image(systemName:"chevron.down.circle") }
                                .accessibilityLabel(t("details")).buttonStyle(.plain).accessibilityIdentifier("row.detail.\(i)")
                        }.padding(.vertical,8).padding(.horizontal,5)
                        if detail == i {
                            VStack(alignment:.leading,spacing:5) {
                                if row["start"] != nil {
                                    Text(t("range")+" "+t.duration(row["start"])+" – "+t.duration(row["end"]))
                                }
                                if editable {
                                    Button(t("info")) { s.info(i) }.disabled(s.running).accessibilityIdentifier("row.info.\(i)")
                                }
                                ForEach(warnings.indices,id:\.self) { index in
                                    WarningDetail(warning:warnings[index])
                                }
                                Raw(row:row)
                            }.padding(6)
                        }
                        Divider()
                    }
                }
            }
        }
    }
}
extension Dictionary where Key == String,Value == Any {
    var position:Int { num("ordinal") }
    var notices:[Row] {
        let run = str("run_id")
        return rows("gui_warnings").filter { !run.isEmpty && $0.str("run_id") == run }
    }
    func refers(to item:Row) -> Bool {
        let track = str("id").isEmpty ? str("track_id") : str("id")
        return !track.isEmpty && track == item.str("id") && position > 0 && position == item.position
    }
    var warningCode:String { str("code").isEmpty ? str("reason") : str("code") }
}
extension Words {
    func warning(_ event:Row) -> String {
        let key = event.warningCode
        return key.isEmpty || self(key) == key ? self("unknownWarning") : self(key)
    }
}
struct WarningDetail:View {
    @EnvironmentObject var t:Words
    let warning:Row
    var body:some View {
        VStack(alignment:.leading,spacing:3) {
            Text(t.warning(warning)).fontWeight(.medium)
            Text(verbatim:[warning.warningCode,warning.str("reason"),warning.str("message")]
                .filter { !$0.isEmpty }.joined(separator:" · ")).textSelection(.enabled)
        }.foregroundStyle(.orange)
    }
}
struct Raw:View {
    let row:Row
    var body:some View {
        if let d = try? JSONSerialization.data(withJSONObject:row,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) {
            Text(verbatim:String(decoding:d,as:UTF8.self)).font(.caption.monospaced()).textSelection(.enabled)
                .frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}
struct ResultView:View {
    @EnvironmentObject var t:Words
    let row:Row
    @LocalState private var expanded = false
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            if !row.str("status").isEmpty && row.str("status") != "ok" {
                Text(t(row.str("status"))+" · "+t.recovery(row)).foregroundStyle(.orange)
                Text(verbatim:row.str("reason")+"  "+row.str("message")).lineLimit(3).textSelection(.enabled)
            }
            if row["media_state"] != nil { Text(t(row.str("media_state"))).fontWeight(.medium) }
            if row["sample"] != nil { Text(verbatim:row.str("sample")).textSelection(.enabled) }
            if !row.rows().isEmpty { Metrics(row:row) }
            if row["estimated_bytes"] != nil && row["required_bytes"] == nil {
                HStack {
                    Text(t("capacityEstimate")+" "+(row["estimated_bytes"] is NSNull ? t("unknown"):bytesText(row["estimated_bytes"])))
                    Text(verbatim:row.str("profile")).bold()
                    Text(verbatim:row.str("destination")).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            DisclosureGroup(t("technical"),isExpanded:$expanded) {
                ScrollView { Raw(row:row.filter{$0.key != "items"}) }.frame(maxHeight:180)
            }
            if !row.notices.isEmpty {
                DisclosureGroup(t("warnings")+" \(row.notices.count)") {
                    ScrollView { VStack(alignment:.leading) {
                        ForEach(row.notices.indices,id:\.self) { i in WarningDetail(warning:row.notices[i]) }
                    }.frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:96)
                }
            }
            if !row.rows().isEmpty { TracksView(rows:row.rows(),notices:row.notices) }
            else { Spacer() }
        }
    }
}
struct ApprovalPage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    var body:some View {
        let request = s.approval, plan = request.obj("plan"), kind = request.str("kind")
        let disk = plan.obj("volume"), label = disk.str("volume")
        let entries = plan["erase"] as? [String] ?? []
        VStack(alignment:.leading,spacing:12) {
            Label(t.safe("confirm."+kind),systemImage:kind=="erase" ? "exclamationmark.triangle.fill":"checkmark.circle")
                .foregroundStyle(kind=="erase" ? Color.red : Color.primary).font(.title.bold())
            if kind == "record" {
                Text(t.safe("recordHint"))
            }
            if kind == "erase" {
                Text(t.safe("eraseWarning")).fontWeight(.semibold)
                Text(verbatim:plan.str("profile")+"   /   "+label+"   ·   "+bytesText(disk["capacity"])+"   ·   "+disk.str("uuid"))
                Text(t.safe("eraseCount")+" \(entries.count)   ·   "+t.safe("capacityNeed")+" "+bytesText(plan["required_bytes"]))
                DisclosureGroup(t.safe("entries")) {
                    ScrollView { LazyVStack(alignment:.leading) {
                        ForEach(entries,id:\.self) { Text(verbatim:$0).textSelection(.enabled) }
                    }}.frame(maxHeight:85)
                }
            }
            ResultView(row:plan)
            if kind == "erase" {
                Text(t.safe("typeVolume")).fontWeight(.semibold)
                HStack { Text(verbatim:label).font(.title3.monospaced().bold()); TextField("",text:$s.token).accessibilityLabel(t.safe("typeVolume")).autocorrectionDisabled() }
            }
            HStack {
                Button(t.safe("cancel")) { s.stop() }.keyboardShortcut(.cancelAction)
                Spacer()
                if kind == "erase" {
                    Button(t.safe("execute.erase"),role:.destructive) { s.confirm(s.token) }
                        .buttonStyle(.borderedProminent).tint(.red)
                        .disabled(label.isEmpty || !s.token.utf8.elementsEqual(label.utf8))
                } else {
                    Button(t.safe("execute."+kind)) { s.confirm("yes") }.buttonStyle(.borderedProminent)
                }
            }
        }.frame(width:790,height:565).padding(24)
    }
}
