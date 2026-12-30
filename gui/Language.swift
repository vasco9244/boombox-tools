import SwiftUI

@MainActor final class Words:ObservableObject {
    @Published var languages = [String]()
    @Published var issues = [String]()
    @Published var chosen = ""
    let root:URL
    private var builtin = [String:[String:String]](), external = [String:[String:String]]()
    private var automatic = "en"
    var active:String {
        if !chosen.isEmpty && languages.contains(chosen) { return chosen }
        return automatic
    }
    init() {
        let env = childEnvironment()
        let dir = env["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? (env["HOME"] ?? NSHomeDirectory())+"/.config"
        root = URL(fileURLWithPath:dir).appendingPathComponent("boombox-tools")
        reload()
        if let raw = try? Data(contentsOf:root.appendingPathComponent("gui.json")),
           let choice = try? JSONDecoder().decode([String:String].self,from:raw)["language"],
           languages.contains(choice) { chosen = choice }
    }
    func choose(_ tag:String) {
        guard tag == "" || languages.contains(tag) else { return }
        chosen = tag
        do {
            guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path else { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let url = root.appendingPathComponent("gui.json")
            try JSONEncoder().encode(["language":tag]).write(to:url,options:.atomic)
        } catch { issues.append(error.localizedDescription) }
    }
    func reload() {
        let dir = Bundle.main.resourceURL!.appendingPathComponent("Locales")
        let en = Catalog(dir.appendingPathComponent("en.json"))
        issues = []
        func read(_ dir:URL) -> [String:[String:String]] {
            var table = [String:[String:String]]()
            for f in (try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)) ?? [] where f.pathExtension == "json" {
                let data = Catalog(f,base:en.values)
                if !data.values.isEmpty { table[f.deletingPathExtension().lastPathComponent] = data.values }
                issues += data.errors.map { f.lastPathComponent+" · "+$0 }
            }
            return table
        }
        builtin = read(dir); external = read(root.appendingPathComponent("locales"))
        languages = Set(builtin.keys).union(external.keys).sorted()
        let preferences = UserDefaults.standard.stringArray(forKey:"AppleLanguages") ?? Locale.preferredLanguages
        automatic = Bundle.preferredLocalizations(from:languages,forPreferences:preferences).first ?? "en"
        if !languages.contains(chosen) { chosen = "" }
    }
    func callAsFunction(_ key:String) -> String {
        let tag = active
        return external[tag]?[key] ?? builtin[tag]?[key] ?? builtin["en"]?[key] ?? key
    }
    func reason(_ key:String) -> String {
        if key.isEmpty { return "" }
        if builtin["en"]?[key] == nil { return self("seeDetails") }
        return self(key)
    }
    func safe(_ key:String) -> String {
        builtin[active]?[key] ?? builtin["en"]?[key] ?? key
    }
    func count(_ n:Int) -> String {
        let one = active.split(separator:"-").first == "fr" ? n == 0 || n == 1 : n == 1
        return self(one ? "tracks.one":"tracks.other").replacingOccurrences(of:"{count}",with:String(n))
    }
    func duration(_ n:Any?) -> String {
        guard let x = n as? Double,x.isFinite,x >= 0,x < 1e12 else { return self("unknown") }
        let t = Int(x.rounded(.up))
        return String(format:"%d:%02d:%02d",t/3600,t/60%60,t%60)
    }
}
