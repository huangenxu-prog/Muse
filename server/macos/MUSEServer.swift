import SwiftUI
import AppKit

struct Reply: Decodable {
    var ok: Bool
    var message: String?
    var managed: Bool?
    var autoStart: Bool?
    var occupied: Bool?
    var health: Bool?
    var musicReady: Bool?
    var lyricsReady: Bool?
    var lyricsConfigured: Bool?
    var busy: Bool?
    var adminUnavailable: Bool?
    var caddyReachable: Bool?
    var caddyRunning: Bool?
    var caddyRestartable: Bool?
    var caddyLabel: String?
    var caddyPid: Int?
    var caddyMessage: String?
    var caddyTLSVerified: Bool?
    var logText: String?
    var logPath: String?
    var logAvailable: Bool?
    var detected: [String:String]?
    var jobs: [String:Int]?
    var config: EngineConfig?
    var music_models: [String]?
    var lyrics_models: [String]?
}
struct EngineConfig: Codable {
    var music_model: String
    var lyrics_model: String
    var device: String
    var dtype: String
    var audio_format: String
    var steps: Int
}
struct Settings: Codable {
    var root = "~/Desktop/ACE-Step-1.5"
    var python = "~/Desktop/ACE-Step-1.5/python_embeded/bin/python3.11"
    var key = "~/.config/muse/api-key"
    var adminKeyFile: String?
    var llama = ""
    var model = ""
    var cert = ""
    var local = "192.168.1.108"
    var lanAdmin = false
    var logKind: String? = "engine"
}
@MainActor final class Controller: ObservableObject {
    @Published var settings: Settings
    @Published var status = Reply(ok: true, message: "正在检测…")
    @Published var note = "网关和 Caddy 独立运行，关闭窗口不会停止服务。"
    @Published var working = false
    @Published var engine: EngineConfig?
    @Published var music: [String] = []
    @Published var lyrics: [String] = []
    @Published var logText = "选择日志类型，点击刷新。"
    @Published var logPath: String?
    @Published var logAvailable = false
    @Published var logsWorking = false
    @Published var tlsResult: Bool?
    @Published var lastChecked: Date?
    init() {
        if let data = UserDefaults.standard.data(forKey: "MUSE.settings"),
           let saved = try? JSONDecoder().decode(Settings.self, from: data) { settings = saved }
        else { settings = Settings() }
    }
    func execute(_ action: String, edits: EngineConfig? = nil) async -> Reply {
        let input = settings
        guard let script = Bundle.main.url(forResource: "manager_backend", withExtension: "py") else {
            return Reply(ok: false, message: "管理器资源缺失")
        }
        return await Task.detached(priority: .utility) {
            do {
                let encoded = try JSONEncoder().encode(input)
                var body = try JSONSerialization.jsonObject(with: encoded) as? [String:Any] ?? [:]
                body["action"] = action
                if let edits { body["settings"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edits)) }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: (input.python as NSString).expandingTildeInPath)
                process.arguments = [script.path]
                let output = Pipe(), stdin = Pipe()
                process.standardOutput = output
                process.standardInput = stdin
                process.standardError = FileHandle.nullDevice
                let payload = try JSONSerialization.data(withJSONObject: body)
                try process.run()
                stdin.fileHandleForWriting.write(payload)
                stdin.fileHandleForWriting.closeFile()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { return Reply(ok: false, message: "本地管理程序执行失败，请检查 Python 路径") }
                return try JSONDecoder().decode(Reply.self, from: data)
            } catch { return Reply(ok: false, message: "本地管理程序无法运行，请检查路径及权限") }
        }.value
    }
    func refresh() async {
        guard !working else { return }
        working = true
        status = await execute("status")
        lastChecked = Date()
        working = false
    }
    func refreshLogs() async {
        guard !logsWorking, !working else { return }
        let kind = settings.logKind ?? "engine"
        logsWorking = true
        defer { logsWorking = false }
        let result = await execute("logs")
        guard kind == (settings.logKind ?? "engine") else { return }
        let text = result.logText ?? result.message ?? "无法读取日志"
        if logText != text { logText = text }
        logPath = result.logPath
        logAvailable = result.logAvailable == true
    }
    func perform(_ action: String) {
        guard !working else { return }
        working = true
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey:"MUSE.settings") }
        Task {
            if action == "restart" {
                let stopped = await execute("stop")
                if !stopped.ok { note = stopped.message ?? "停止失败"; working = false; return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if action == "restartCaddy" { tlsResult = nil }
            let result = await execute(action == "restart" ? "start" : action, edits: action == "saveModels" ? engine : nil)
            note = result.message ?? (result.ok ? "操作成功" : "操作失败")
            if action == "tls" { tlsResult = result.ok }
            if action == "restartCaddy" { tlsResult = result.caddyTLSVerified }
            if action == "logs" { logText = result.logText ?? note; logPath = result.logPath; logAvailable = result.logAvailable == true }
            if action == "detect", let found = result.detected {
                if let p = found["root"] { settings.root = p }
                if let p = found["python"] { settings.python = p }
                if let p = found["key"] { settings.key = p }
                if let p = found["adminKeyFile"] { settings.adminKeyFile = p }
                if let p = found["llama"] { settings.llama = p }
                if let p = found["model"] { settings.model = p }
                if let p = found["cert"] { settings.cert = p }
                if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey:"MUSE.settings") }
            }
            if action == "models", result.ok {
                engine = result.config
                music = result.music_models ?? []
                lyrics = result.lyrics_models ?? []
            }
            if action == "saveModels", result.ok { engine = result.config ?? engine }
            status = await execute("status")
            lastChecked = Date()
            working = false
        }
    }
    func pick(_ value: Binding<String>, folder: Bool = false) {
        let p = NSOpenPanel()
        p.canChooseDirectories = folder
        p.canChooseFiles = !folder
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let url = p.url { value.wrappedValue = url.path }
    }
    func openLogs() {
        guard logAvailable, let path=logPath else { note = "暂无可打开的日志"; return }
        NSWorkspace.shared.open(URL(fileURLWithPath:path))
    }
}
@MainActor struct Dashboard: View {
    @StateObject private var vm = Controller()
    @State private var tab = 0
    @State private var confirm: String?
    @State private var advanced = false
    @State private var followLogs = true
    @Environment(\.colorScheme) private var scheme
    private let purple = Color(red:0.45,green:0.25,blue:0.77)
    private var paper: Color { Color(nsColor:.windowBackgroundColor) }
    private var panel: Color { Color(nsColor:.controlBackgroundColor) }
    private var headings: [String] { ["运行概览","模型管理","运行日志","服务设置"] }
    private let symbols = ["square.grid.2x2","cpu","doc.text.magnifyingglass","gearshape"]
    var body: some View {
        HStack(spacing:0) {
            sidebar
            Divider()
            VStack(alignment:.leading,spacing:0) {
                HStack {
                    VStack(alignment:.leading,spacing:5) {
                        Text(headings[tab]).font(.system(size:28,weight:.semibold))
                        Text(["实时监测与控制本地创作服务","按需加载已安装的模型","查看最近的引擎及网关日志","复用当前运行环境及安全配置"][tab])
                            .foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer()
                    if vm.working {ProgressView().controlSize(.small)}
                    Button {Task {await vm.refresh()}} label: {Image(systemName:"arrow.clockwise").frame(width:20,height:20)}
                        .disabled(vm.working).help("刷新服务状态")
                }.padding(.horizontal,28).padding(.top,25).padding(.bottom,22)
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        if tab == 0 {service}
                        else if tab == 1 {modelPane}
                        else if tab == 2 {logsPane}
                        else {settingsPane}
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,28).padding(.bottom,24)
                }
                Divider()
                HStack(spacing:8) {
                    Image(systemName:"info.circle").foregroundStyle(.secondary)
                    Text(vm.note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer(minLength:4)
                }.padding(.horizontal,24).padding(.vertical,13)
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(paper)
        }.frame(minWidth:890,minHeight:650)
        .task {
            while !Task.isCancelled {
                await vm.refresh()
                try? await Task.sleep(nanoseconds:5_000_000_000)
            }
        }
        .alert("确认服务操作",isPresented:Binding(get:{confirm != nil},set:{if !$0 {confirm=nil}})) {
            Button("取消",role:.cancel){confirm=nil}
            Button("确认",role:.destructive){if let a=confirm {vm.perform(a)};confirm=nil}
        } message: {Text(confirm == "restartCaddy" ? "Caddy 重启会短暂中断 HTTPS，保持现有证书和配置不变。创作任务进行中将拒绝重启。" : "停止或重启可能中断当前创作。仅控制本管理器创建的后台服务。")}
    }
    var sidebar: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:11) {
                Image(nsImage:NSApp.applicationIconImage).resizable().interpolation(.high).frame(width:44,height:44)
                VStack(alignment:.leading,spacing:3) {
                    Text("MUSE").font(.system(size:23,weight:.bold,design:.rounded))
                    Text("SERVER STUDIO").font(.system(size:9,weight:.semibold)).tracking(1.3).foregroundStyle(.secondary)
                }
            }.padding(.bottom,28).padding(.leading,5)
            ForEach(0..<4,id:\.self){i in
                Button {
                    tab=i
                    if i==1 && vm.engine==nil && vm.status.health==true {vm.perform("models")}
                    if i==2 {Task {await vm.refreshLogs()}}
                } label: {
                    HStack(spacing:11){
                        Image(systemName:symbols[i]).font(.system(size:15,weight:.medium)).frame(width:20)
                        Text(headings[i]).font(.system(size:14,weight:tab==i ? .semibold:.regular))
                        Spacer()
                    }.foregroundStyle(tab==i ? purple : Color.primary)
                    .padding(.horizontal,13).padding(.vertical,12)
                    .background(tab==i ? purple.opacity(scheme == .dark ? 0.20:0.10):Color.clear,in:RoundedRectangle(cornerRadius:10))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Spacer()
            HStack(spacing:7){
                Circle().fill(vm.status.health==true ? Color.green:Color.secondary.opacity(0.45)).frame(width:7,height:7)
                Text(vm.status.health==true ? "网关在线":"尚未连接").font(.caption).foregroundStyle(.secondary)
            }.padding(.leading,8)
            Divider()
            Text("Apple Silicon").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading,8)
            Text("MUSE Server 0.1.4").font(.caption2).foregroundStyle(.secondary).padding(.leading,8)
        }.padding(18).frame(width:205).frame(maxHeight:.infinity).background(.regularMaterial)
    }
    func surface<Content:View>(@ViewBuilder _ content:()->Content)->some View {
        content().padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(panel,in:RoundedRectangle(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(Color.primary.opacity(0.07),lineWidth:1))
    }
    func section(_ name:String,_ subtitle:String?=nil)->some View {
        VStack(alignment:.leading,spacing:4){
            Text(name).font(.headline)
            if let subtitle {Text(subtitle).font(.caption).foregroundStyle(.secondary)}
        }
    }
    func metric(_ title:String,_ value:String,_ symbol:String)->some View {
        VStack(alignment:.leading,spacing:9){
            Image(systemName:symbol).font(.system(size:16,weight:.medium)).foregroundStyle(purple)
            Text(value).font(.system(size:27,weight:.semibold,design:.rounded)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(14)
        .background(panel,in:RoundedRectangle(cornerRadius:13))
        .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(Color.primary.opacity(0.07),lineWidth:1))
    }
    func engineTile(_ title:String,_ subtitle:String,_ ready:Bool,_ symbol:String)->some View {
        surface {
            VStack(alignment:.leading,spacing:11){
                HStack{
                    Image(systemName:symbol).foregroundStyle(purple).font(.system(size:18,weight:.medium))
                    Spacer()
                    Circle().fill(ready ? Color.green:Color.secondary.opacity(0.4)).frame(width:7,height:7)
                }
                Text(title).font(.system(size:15,weight:.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
    var service: some View {
        VStack(alignment:.leading,spacing:17) {
            ZStack(alignment:.trailing) {
                RoundedRectangle(cornerRadius:18).fill(LinearGradient(colors:[Color(red:0.24,green:0.12,blue:0.44),purple,Color(red:0.53,green:0.34,blue:0.83)],startPoint:.topLeading,endPoint:.bottomTrailing))
                Image(systemName:"waveform").font(.system(size:112,weight:.ultraLight)).foregroundStyle(.white.opacity(0.10)).padding(.trailing,24).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:13) {
                    HStack(spacing:8) {
                        Circle().fill(vm.status.health==true ? Color(red:0.46,green:0.95,blue:0.72):Color.white.opacity(0.6)).frame(width:8,height:8)
                        Text(vm.status.health==true ? "SERVICE ONLINE":"SERVICE STATUS").font(.system(size:10,weight:.semibold)).tracking(1.6)
                    }
                    Text(vm.status.health==true ? "服务运行中":vm.status.occupied==true ? "等待确认网关":"服务未就绪").font(.system(size:30,weight:.semibold))
                    Text(vm.status.message ?? "正在检测服务").font(.callout).foregroundStyle(.white.opacity(0.8))
                    HStack(spacing:8) {
                        Label(vm.status.managed==true ? "后台托管":"独立服务",systemImage:"server.rack")
                        Text("·")
                        Label(vm.status.autoStart==true ? "登录自启已启用":"未由本程序启用自启",systemImage:"power")
                    }.font(.caption).foregroundStyle(.white.opacity(0.85))
                }.frame(maxWidth:.infinity,alignment:.leading).padding(24).foregroundStyle(.white)
            }.frame(minHeight:174)
            HStack(spacing:10) {
                Button {vm.perform("start")} label:{Label("启动服务",systemImage:"play.fill")}.buttonStyle(.borderedProminent).tint(purple)
                    .disabled(vm.working || vm.status.ok==false || vm.status.managed==true || vm.status.occupied != false)
                Button {confirm="stop"} label:{Label("停止",systemImage:"stop.fill")}.disabled(vm.working || vm.status.autoStart != true)
                Button {confirm="restart"} label:{Label("重启",systemImage:"arrow.clockwise")}.disabled(vm.working || vm.status.managed != true)
                Spacer()
                if let date=vm.lastChecked {Text(date,style:.time).font(.caption).foregroundStyle(.secondary)}
            }
            HStack(spacing:12) {
                metric("正在执行",(vm.status.jobs?["running"]).map{String($0)} ?? "—","waveform.path")
                metric("等待任务",(vm.status.jobs?["queued"]).map{String($0)} ?? "—","clock")
                metric("累计完成",(vm.status.jobs?["succeeded"]).map{String($0)} ?? "—","checkmark.circle")
            }
            if vm.status.adminUnavailable==true {Text("管理员状态不可读，任务统计暂不可用。").font(.caption).foregroundStyle(.secondary)}
            section("创作引擎","单任务调度，模型按需加载。")
            HStack(spacing:12){
                engineTile("音乐生成",vm.status.musicReady==true ? "模型已加载":vm.status.health==true ? "按需加载":"未确认",vm.status.musicReady==true,"music.note")
                engineTile("AI 写歌词",vm.status.lyricsReady==true ? "模型已加载":vm.status.lyricsConfigured==true ? "已配置 · 按需加载":"未确认配置",vm.status.lyricsReady==true,"text.quote")
            }
            surface {
                VStack(alignment:.leading,spacing:12) {
                    HStack{
                        section("Caddy 安全网关","独立 HTTPS 服务 · 8443")
                        Spacer()
                        Label(vm.status.caddyReachable==true ? "端口可达":"未确认",systemImage:"lock.shield").font(.caption)
                            .foregroundStyle(vm.status.caddyReachable==true ? Color.green:Color.secondary)
                    }
                    Text(vm.status.caddyMessage ?? "正在识别 Caddy 服务").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text("Caddy 进程").foregroundStyle(.secondary)
                        Spacer()
                        Text(vm.status.caddyRunning == true ? "运行中" : "未确认").font(.callout)
                        if let pid=vm.status.caddyPid {Text("PID "+String(pid)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)}
                    }
                    if let label=vm.status.caddyLabel {
                        Text(label).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Divider()
                    HStack {
                        Text("证书与鉴权").foregroundStyle(.secondary)
                        Spacer()
                        Text(vm.tlsResult==true ? "上次检测通过":vm.tlsResult==false ? "上次检测未通过":"尚未检测").font(.callout)
                    }
                    HStack {
                        Button {confirm="restartCaddy"} label:{Label("重启 Caddy",systemImage:"arrow.clockwise")}.buttonStyle(.borderedProminent).tint(purple)
                            .disabled(vm.working || vm.status.caddyRestartable != true || vm.status.busy == true)
                        Button("验证 HTTPS 与鉴权"){vm.perform("tls")}.disabled(vm.working || vm.settings.cert.isEmpty)
                    }
                    Text(vm.settings.cert.isEmpty ? "请在服务设置选择现有 root.crt；重启不会更换证书。":"重启及检测均复用现有 Caddy 配置，不修改证书。").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
    func path(_ label:String,_ binding:Binding<String>,folder:Bool=false)->some View {
        VStack(alignment:.leading,spacing:6) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            HStack {
                TextField(label,text:binding).textFieldStyle(.roundedBorder)
                Button("选择…"){vm.pick(binding,folder:folder)}
            }
        }
    }
    var settingsPane: some View {
        VStack(alignment:.leading,spacing:16) {
            surface {
                VStack(alignment:.leading,spacing:12) {
                    section("自动识别现有服务","优先使用已有环境，仅检测和保存路径，不修改运行中的网关。")
                    Button {vm.perform("detect")} label:{Label("自动识别配置",systemImage:"sparkle.magnifyingglass")}.buttonStyle(.borderedProminent).tint(purple).disabled(vm.working)
                    if vm.status.adminUnavailable==true {
                        Text("管理员接口鉴权未通过，请核实实际密钥文件。").font(.caption).foregroundStyle(.orange)
                    }
                    path("管理员密钥文件（默认安装目录 / muse_data / admin_key.txt）",Binding(get:{vm.settings.adminKeyFile ?? ""},set:{vm.settings.adminKeyFile=$0.isEmpty ? nil:$0}))
                    Toggle("显示高级路径与连接设置",isOn:$advanced)
                }
            }
            if advanced {
            surface {
                VStack(alignment:.leading,spacing:13){
                    section("运行环境","沿用 ACE-Step 当前安装，不下载或替换模型。")
                    path("ACE-Step 安装目录",$vm.settings.root,folder:true)
                    path("Python 解释器",$vm.settings.python)
                    path("API Key 文件",$vm.settings.key)
                }
            }
            surface {
                VStack(alignment:.leading,spacing:13) {
                    section("歌词引擎","保留已有的 llama.cpp 和 GGUF 文件。")
                    path("llama-server",$vm.settings.llama)
                    path("GGUF 模型",$vm.settings.model)
                }
            }
            surface {
                VStack(alignment:.leading,spacing:13) {
                    section("连接与安全","仅记录本地路径，不保存密钥内容。")
                    path("公开根证书 root.crt",$vm.settings.cert)
                    Text("内网 IP").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    TextField("内网 IP",text:$vm.settings.local).textFieldStyle(.roundedBorder)
                    Toggle("允许可信内网管理员接口（HTTP）",isOn:$vm.settings.lanAdmin)
                    Text("如果仍在使用手机引擎管理，请在可信内网启用此项。禁止向公网映射 8001 或 8002。设置不会修改当前正在运行的网关。").font(.caption).foregroundStyle(.secondary)
                }
            }
            }
            Button("保存设置并检测"){vm.perform("status")}.buttonStyle(.borderedProminent).tint(purple).disabled(vm.working)
        }
    }
    var modelPane: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("已安装模型").font(.headline)
                Spacer()
                Button("读取当前配置"){vm.perform("models")}.disabled(vm.working || vm.status.health != true)
            }
            if let c=vm.engine {
                surface {
                    VStack(alignment:.leading,spacing:16) {
                        section("音乐模型","ACE-Step 音乐生成")
                        Picker("音乐模型",selection:Binding(get:{vm.engine?.music_model ?? c.music_model},set:{vm.engine?.music_model=$0})) {
                            ForEach(Array(Set(vm.music+[c.music_model])).sorted(),id:\.self){Text($0).tag($0)}
                        }
                        Divider()
                        section("歌词模型","本地语言模型")
                        Picker("歌词模型",selection:Binding(get:{vm.engine?.lyrics_model ?? c.lyrics_model},set:{vm.engine?.lyrics_model=$0})) {
                            ForEach(Array(Set(vm.lyrics+[c.lyrics_model])).sorted(),id:\.self){Text($0).tag($0)}
                        }
                    }
                }
                surface {
                    VStack(alignment:.leading,spacing:14) {
                        section("推理设置","Apple Silicon 建议使用自动设备与精度。")
                        Picker("设备",selection:Binding(get:{vm.engine?.device ?? c.device},set:{vm.engine?.device=$0})) {
                            Text("自动（Apple Silicon）").tag("auto");Text("CPU").tag("cpu")
                        }
                        Picker("精度",selection:Binding(get:{vm.engine?.dtype ?? c.dtype},set:{vm.engine?.dtype=$0})) {
                            ForEach(["auto","float32","float16","bfloat16"],id:\.self){Text($0).tag($0)}
                        }
                        Picker("音频格式",selection:Binding(get:{vm.engine?.audio_format ?? c.audio_format},set:{vm.engine?.audio_format=$0})) {
                            Text("WAV").tag("wav");Text("MP3").tag("mp3")
                        }
                        Stepper("推理步数：\(vm.engine?.steps ?? c.steps)",value:Binding(get:{vm.engine?.steps ?? c.steps},set:{vm.engine?.steps=$0}),in:1...100)
                    }
                }
                Button("保存模型配置"){vm.perform("saveModels")}.buttonStyle(.borderedProminent).tint(purple).disabled(vm.working || vm.status.busy==true || vm.status.health != true)
                Text("下一次任务加载新配置；任务运行期间网关拒绝修改。").font(.caption).foregroundStyle(.secondary)
            } else {
                surface {
                    VStack(alignment:.leading,spacing:10){
                        Image(systemName:"cpu").font(.system(size:30)).foregroundStyle(purple)
                        Text("尚未读取模型").font(.title3.weight(.medium))
                        Text(vm.status.adminUnavailable==true ? "网关在线，但管理员鉴权失败。请在服务设置中自动识别或选择管理员密钥文件。":"连接网关后读取配置，无需再次下载模型。").foregroundStyle(.secondary)
                        Button("打开服务设置"){tab=3}
                    }
                }
            }
        }
    }
    var logsPane: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("日志",selection:Binding(get:{vm.settings.logKind ?? "engine"},set:{
                vm.settings.logKind=$0
                vm.logText="正在读取…"
                vm.logPath=nil
                vm.logAvailable=false
            })) {
                Text("创作引擎").tag("engine")
                Text("网关输出").tag("gateway")
                Text("网关错误").tag("error")
                Text("Caddy 输出").tag("caddy")
                Text("Caddy 错误").tag("caddyError")
            }.pickerStyle(.segmented)
            HStack {
                Toggle("自动跟随最新日志",isOn:$followLogs).toggleStyle(.checkbox)
                Spacer()
                if vm.logsWorking {ProgressView().controlSize(.small)}
                Button("刷新"){Task {await vm.refreshLogs()}}.disabled(vm.logsWorking || vm.working)
                Button("打开原文件"){vm.openLogs()}.disabled(!vm.logAvailable)
            }
            if let path=vm.logPath {
                Text(path).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ScrollViewReader {proxy in
                ScrollView([.vertical,.horizontal]) {
                    VStack(alignment:.leading,spacing:0) {
                        Text(vm.logText).font(.system(size:12,design:.monospaced))
                            .foregroundStyle(Color(red:0.84,green:0.85,blue:0.9))
                            .textSelection(.enabled)
                            .frame(maxWidth:.infinity,alignment:.leading)
                        Color.clear.frame(height:1).id("log-end")
                    }.padding(16).frame(maxWidth:.infinity,alignment:.topLeading)
                }
                .onChange(of:vm.logText){_ in
                    if followLogs {proxy.scrollTo("log-end",anchor:.bottom)}
                }
            }.frame(minHeight:380).background(Color(red:0.095,green:0.085,blue:0.13),in:RoundedRectangle(cornerRadius:13))
            Text("每 2 秒刷新当前日志，最多显示最近 400 行。已知密钥自动遮盖；原始文件请勿直接分享。").font(.caption).foregroundStyle(.secondary)
        }
        .task(id:vm.settings.logKind ?? "engine"){
            while !Task.isCancelled {
                await vm.refreshLogs()
                try? await Task.sleep(nanoseconds:2_000_000_000)
            }
        }
    }
}
@main @MainActor struct MUSEServerApp:App {
    var body:some Scene { WindowGroup("MUSE Server"){Dashboard()}.defaultSize(width:1040,height:760) }
}
