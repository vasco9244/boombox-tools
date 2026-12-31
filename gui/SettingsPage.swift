import SwiftUI

struct SettingsPage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @LocalState private var editor:ProfileRequest?
    @LocalState private var artist = ""
    @LocalState private var removal = ""
    var body:some View {
        Form {
            Section(t("destination")) {
                Text(verbatim:s.config.str("output")).textSelection(.enabled)
                Button(t("browse")) { if let path = pick() { s.launch(["config","output",path]) } }.disabled(s.running)
            }
            Section(t("device")) {
                HStack {
                    Button(t("refresh")) { s.launch(["config","show"]) }
                    Spacer()
                    Button(t("addDevice")) { editor = ProfileRequest() }
                }
                ForEach(s.config.obj("profiles").keys.sorted(),id:\.self) { key in
                    let p = s.config.obj("profiles").obj(key)
                    HStack {
                        VStack(alignment:.leading) {
                            Text(verbatim:key).fontWeight(.medium)
                            Text(verbatim:((p["formats"] as? [String]) ?? []).joined(separator:", ").uppercased()+"  "+t(p.str("order"))+"  "+t("layout."+p.str("layout"))+" · "+p.str("preferred").uppercased())
                            if p["needs_review"] as? Bool == true { Text(t("review")).foregroundStyle(.orange) }
                        }
                        Spacer()
                        if s.config.str("default_profile") == key { Text(t("default")).foregroundStyle(.secondary) }
                        else { Button(t("makeDefault")) { s.launch(["config","default",key]) } }
                        Button(t("edit")) { editor = ProfileRequest(name:key,profiles:s.config.obj("profiles")) }
                        Button(t("remove"),role:.destructive) { removal = key }
                    }
                }
            }.disabled(s.running)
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
            }.disabled(s.running)
            Section(t("language")) {
                LanguagePicker()
                Text(verbatim:t.root.appendingPathComponent("locales").path).textSelection(.enabled)
                Button(t("reload")) { t.reload() }
                ForEach(t.issues.indices,id:\.self) { i in Text(verbatim:t.issues[i]).foregroundStyle(.orange) }
            }
            Section(t("technical")) { Raw(row:s.capabilities) }
        }.formStyle(.grouped)
        .sheet(item:$editor) { request in ProfilePage(original:request.name,initial:request.values) }
        .confirmationDialog(t("remove")+" "+removal,isPresented:Binding(get:{ !removal.isEmpty },set:{if !$0 { removal = "" }})) {
            Button(t("remove"),role:.destructive) { s.launch(["config","remove",removal]) }
        }
    }
}
private let codecs = ["mp3","aac","alac","flac"]

struct LanguagePicker:View {
    @EnvironmentObject var t:Words
    var body:some View {
        Picker(t("language"),selection:Binding(get:{t.chosen},set:{t.choose($0)})) {
            Text(t("automatic")).tag("")
            ForEach(t.languages,id:\.self) { lang in
                Text(verbatim:Locale(identifier:lang).localizedString(forIdentifier:lang) ?? lang).tag(lang)
            }
        }
    }
}

struct DestinationSetup:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @LocalState private var path = ""
    @LocalState private var editor = false
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Label(t("setup"),systemImage:"folder").font(.title.bold())
            Text(t("setupHint")).foregroundStyle(.secondary)
            HStack {
                TextField(t("destination"),text:$path)
                Button(t("browse")) { if let url = pick() { path = url } }
            }
            HStack {
                Picker(t("device"),selection:Binding(get:{s.config.str("default_profile")},set:{s.launch(["config","default",$0])})) {
                    Text(t("later")).tag("")
                    ForEach(s.config.obj("profiles").keys.sorted(),id:\.self) { Text(verbatim:$0).tag($0) }
                }
                Button(t("addDevice")) { editor = true }
            }
            if s.last.str("status") == "failed" { Text(verbatim:s.last.str("message")).foregroundStyle(.orange) }
            HStack {
                Button(t("cancel")) { s.abandonSetup() }.disabled(s.running).keyboardShortcut(.cancelAction)
                Spacer()
                Button(t("save")) { s.launch(["config","output",path]) }
                    .buttonStyle(.borderedProminent).disabled(!path.hasPrefix("/"))
            }
        }.frame(width:510).padding(26).disabled(s.running)
        .sheet(isPresented:$editor) { ProfilePage(original:"",initial:[:]) }
    }
}

struct ProfilePage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @Environment(\.dismiss) var dismiss
    let original:String, initial:Row
    @LocalState private var name = ""
    @LocalState private var formats = Set(codecs)
    @LocalState private var preferred = ""
    @LocalState private var layout = "album"
    @LocalState private var order = "ascending"
    @LocalState private var sending = false
    var valid:Bool { !formats.isEmpty && (formats.count == 1 || formats.contains(preferred)) }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Form {
                TextField(t("device"),text:$name).disabled(!original.isEmpty)
                Section(t("formats")) {
                    HStack {
                        ForEach(codecs,id:\.self) { codec in
                            Toggle(codec.uppercased(),isOn:Binding(get:{formats.contains(codec)},set:{ on in
                                if on { formats.insert(codec) } else { formats.remove(codec) }
                                if !formats.contains(preferred) { preferred = "" }
                                if formats.count == 1 { preferred = formats.first! }
                            })).toggleStyle(.checkbox)
                        }
                    }
                    if formats.count > 1 {
                        Picker(t("preferred"),selection:$preferred) {
                            Text(t("choose")).tag("")
                            ForEach(formats.sorted(),id:\.self) { Text($0.uppercased()).tag($0) }
                        }
                    }
                    if !valid { Text(t(formats.isEmpty ? "needFormat":"needTarget")).foregroundStyle(.orange) }
                }
                Picker(t("layout"),selection:Binding(get:{order == "shuffle" ? "flat" : layout},set:{layout = $0})) {
                    ForEach(["album","artist","flat"],id:\.self) { Text(t("layout."+$0)).tag($0) }
                }.disabled(order == "shuffle")
                Picker(t("order"),selection:$order) {
                    ForEach(["ascending","descending","shuffle"],id:\.self) { Text(t($0)).tag($0) }
                }
            }.formStyle(.grouped).disabled(s.running)
            if sending && !s.running { Text(verbatim:s.last.str("message")).foregroundStyle(.orange) }
            HStack {
                Button(t("cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(t("save")) {
                    sending = true
                    s.launch(["config","profile",name,formats.sorted().joined(separator:","),formats.count == 1 ? "-" : preferred,layout,order])
                }.buttonStyle(.borderedProminent)
                    .disabled(s.running || name.isEmpty || !valid || (original.isEmpty && s.config.obj("profiles")[name] != nil))
            }
        }.frame(width:545,height:380).padding()
        .onAppear {
            name = original
            if !initial.isEmpty {
                formats = Set(initial["formats"] as? [String] ?? [])
                preferred = initial.str("preferred"); order = initial.str("order"); layout = initial.str("layout")
            }
        }.onChange(of:s.running) { if !s.running && sending && s.last.str("status") == "ok" { dismiss() } }
    }
}
