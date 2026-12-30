import SwiftUI

struct SettingsPage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @LocalState private var name = ""
    @LocalState private var editor = false
    @LocalState private var artist = ""
    @LocalState private var removal = ""
    var body:some View {
        Form {
            Section(t("device")) {
                HStack {
                    Button(t("refresh")) { s.launch(["config","show"]) }
                    if s.legacy { Button(t("migrate")) { s.launch(["config","migrate"]) }.buttonStyle(.borderedProminent) }
                    Spacer()
                    Button(t("addDevice")) { name = ""; editor = true }.disabled(s.legacy)
                }
                ForEach(s.config.obj("profiles").keys.sorted(),id:\.self) { key in
                    let p = s.config.obj("profiles").obj(key)
                    HStack {
                        VStack(alignment:.leading) {
                            Text(verbatim:key).fontWeight(.medium)
                            Text(verbatim:((p["formats"] as? [String]) ?? []).joined(separator:", ").uppercased()+"  "+t(p.str("order"))+"  "+t(p.str("layout")))
                            if p["needs_review"] as? Bool == true { Text(t("review")).foregroundStyle(.orange) }
                        }
                        Spacer()
                        if s.config.str("default_profile") == key { Text(t("default")).foregroundStyle(.secondary) }
                        else { Button(t("makeDefault")) { s.launch(["config","default",key]) } }
                        Button(t("edit")) { name = key; editor = true }
                        Button(t("remove"),role:.destructive) { removal = key }
                    }.disabled(s.legacy)
                }
            }.disabled(s.running)
            Section(t("volume")) {
                MediaPicker()
                Button(t("remember")) { s.launch(["config","register",s.volume]) }.disabled(s.volume.isEmpty)
                ForEach(s.config.obj("media").keys.sorted(),id:\.self) { key in
                    HStack {
                        Text(verbatim:key+" · "+s.config.obj("media").obj(key).str("uuid"))
                        Spacer()
                        Button(t("forget")) { s.launch(["config","unregister",key]) }
                    }
                }
            }.disabled(s.running || s.legacy)
            Section(t("storage")) {
                HStack {
                    TextField(t("selector"),text:$artist,prompt:Text(verbatim:s.config.str("playlist_album_artist")))
                    Button(t("save")) { s.launch(["config","set","playlist_album_artist",artist]) }.disabled(artist.isEmpty)
                    Button(t("restore")) { s.launch(["config","set","playlist_album_artist","unset"]); artist = "" }
                }
                ForEach(["work_dir","recording_cache_dir"],id:\.self) { key in
                    HStack {
                        VStack(alignment:.leading) {
                            Text(t(key))
                            let path = s.config.str(key)
                            Text(verbatim:path.isEmpty ? (key == "work_dir" ? s.work:s.recordings) : path)
                                .font(.caption).textSelection(.enabled)
                        }
                        Spacer()
                        Button(t("browse")) { if let path = pick() { s.launch(["config","set",key,path]) } }
                        Button(t("restore")) { s.launch(["config","set",key,"unset"]) }
                    }
                }
            }.disabled(s.running || s.legacy)
            Section(t("language")) {
                Text(verbatim:t.root.appendingPathComponent("locales").path).textSelection(.enabled)
                Button(t("reload")) { t.reload() }
                ForEach(t.issues.indices,id:\.self) { i in Text(verbatim:t.issues[i]).foregroundStyle(.orange) }
            }
            Section(t("technical")) { Raw(row:s.capabilities) }
        }.formStyle(.grouped)
        .sheet(isPresented:$editor) { ProfilePage(original:name,initial:s.config.obj("profiles").obj(name)) }
        .confirmationDialog(t("remove")+" "+removal,isPresented:Binding(get:{ !removal.isEmpty },set:{if !$0 { removal = "" }})) {
            Button(t("remove"),role:.destructive) { s.launch(["config","remove",removal]) }
        }
    }
}
private let codecs = ["mp3","aac","alac","flac"]
private let limits = ["max_sample_rate","max_bit_depth","max_channels","max_bitrate"]
struct ProfilePage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @Environment(\.dismiss) var dismiss
    let original:String
    let initial:Row
    @LocalState private var name = ""
    @LocalState private var formats = Set<String>()
    @LocalState private var preferred = ""
    @LocalState private var layout = ""
    @LocalState private var order = ""
    @LocalState private var quality = false
    @LocalState private var fields = [String:String]()
    @LocalState private var scope = ""
    @LocalState private var sending = false
    func field(_ k:String) -> Binding<String> {
        Binding(get:{ fields[k] ?? "" },set:{ fields[k] = $0 })
    }
    func submit() {
        var p = initial
        p["needs_review"] = nil
        p["formats"] = codecs.filter { formats.contains($0) }
        for (key,v) in [("preferred",preferred),("order",order),("layout",layout)] { p[key] = v.isEmpty ? nil : v }
        var specific = Row()
        for c in [""]+codecs {
            var values = Row()
            for k in limits {
                if let v = fields[c+k],!v.isEmpty { values[k] = Int(v) as Any? ?? v }
                if c.isEmpty { p[k] = values[k] }
            }
            if !c.isEmpty && formats.contains(c) && !values.isEmpty { specific[c] = values }
        }
        p["limits"] = specific.isEmpty ? nil : specific
        p["quality"] = quality ? "V0" : nil
        p["bitrate"] = nil
        if !quality,let rate = fields["bitrate"],!rate.isEmpty { p["bitrate"] = Int(rate) as Any? ?? rate }
        if let data = try? JSONSerialization.data(withJSONObject:p) {
            sending = true
            s.launch(["config","profile",name,String(decoding:data,as:UTF8.self)])
        }
    }
    var body:some View {
        VStack {
            Form {
                TextField(t("device"),text:$name).disabled(!original.isEmpty)
                HStack {
                    Text(t("formats"))
                    ForEach(codecs,id:\.self) { codec in
                        Toggle(codec.uppercased(),isOn:Binding(get:{formats.contains(codec)},set:{
                            if $0 { formats.insert(codec) }
                            else { formats.remove(codec); if preferred == codec { preferred = "" } }
                        })).toggleStyle(.checkbox)
                    }
                }
                Picker(t("preferred"),selection:$preferred) {
                    Text(t("choose")).tag("")
                    ForEach(formats.sorted(),id:\.self) { Text($0.uppercased()).tag($0) }
                }
                Picker(t("layout"),selection:$layout) {
                    ForEach(["","flat","album","artist"],id:\.self) { Text(t($0.isEmpty ? "default":"layout."+$0)).tag($0) }
                }
                Picker(t("order"),selection:$order) {
                    ForEach(["","ascending","descending","shuffle"],id:\.self) { Text(t($0.isEmpty ? "default":$0)).tag($0) }
                }
                DisclosureGroup(t("advanced")) {
                    Toggle("MP3 V0",isOn:$quality)
                    TextField(t("bitrate"),text:field("bitrate")).disabled(quality)
                    Picker(t("limits"),selection:$scope) {
                        Text(t("allFormats")).tag("")
                        ForEach(formats.sorted(),id:\.self) { Text($0.uppercased()).tag($0) }
                    }
                    ForEach(limits,id:\.self) { k in TextField(t(k),text:field(scope+k)) }
                }
            }.formStyle(.grouped).disabled(s.running)
            if sending && !s.running { Text(verbatim:s.last.str("message")).foregroundStyle(.orange) }
            HStack {
                Button(t("cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(t("save")) { submit() }.buttonStyle(.borderedProminent)
                    .disabled(s.running || name.isEmpty || formats.isEmpty || (original.isEmpty && s.config.obj("profiles")[name] != nil))
            }
        }.frame(width:530,height:510).padding()
        .onAppear {
            name = original; formats = Set(initial["formats"] as? [String] ?? [])
            preferred = initial.str("preferred"); order = initial.str("order"); layout = initial.str("layout")
            quality = initial.str("quality") == "V0"
            for c in [""]+codecs {
                let values = c.isEmpty ? initial : initial.obj("limits").obj(c)
                for key in limits+["bitrate"] where values[key] != nil { fields[c+key] = String(values.num(key)) }
            }
        }.onChange(of:s.running) { if !s.running && sending && s.last.str("status") == "ok" { dismiss() } }
    }
}
