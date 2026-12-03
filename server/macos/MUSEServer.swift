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
    var llama = ""
    var model = ""
    var cert = ""
    var local = "192.168.1.108"
    var lanAdmin = false
}
@MainActor final class Controller: ObservableObject {
    @Published var settings: Settings
    @Published var status = Reply(ok: true, message: "正在检测…")
    @Published var note = "网关和 Caddy 独立运行，关闭窗口不会停止服务。"
    @Published var working = false
    @Published var engine: EngineConfig?
    @Published var music: [String] = []
    @Published var lyrics: [String] = []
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
        working = false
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
            let result = await execute(action == "restart" ? "start" : action, edits: action == "saveModels" ? engine : nil)
            note = result.message ?? (result.ok ? "操作成功" : "操作失败")
            if action == "models", result.ok {
                engine = result.config
                music = result.music_models ?? []
                lyrics = result.lyrics_models ?? []
            }
            if action == "saveModels", result.ok { engine = result.config ?? engine }
            status = await execute("status")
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
        let root = URL(fileURLWithPath: (settings.root as NSString).expandingTildeInPath).appendingPathComponent("muse_data")
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MUSE Server/logs")
        let log = root.appendingPathComponent("engine.log")
        if FileManager.default.fileExists(atPath: log.path) { NSWorkspace.shared.open(log) }
        else if FileManager.default.fileExists(atPath: dir.path) { NSWorkspace.shared.open(dir) }
        else if FileManager.default.fileExists(atPath: root.path) { NSWorkspace.shared.open(root) }
        else { note = "暂无日志" }
    }
}
@MainActor struct Dashboard: View {
    @StateObject private var vm = Controller()
    @State private var tab = 0
    @State private var confirm: String?
    private let purple = Color(red:0.44,green:0.25,blue:0.75)
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Image(systemName:"waveform").font(.system(size:27,weight:.semibold)).foregroundStyle(.white)
                    .frame(width:50,height:50).background(purple,in:RoundedRectangle(cornerRadius:12))
                VStack(alignment:.leading) {
                    Text("MUSE Server").font(.system(size:25,weight:.semibold))
                    Text("Apple Silicon · 本地音乐创作服务").foregroundStyle(.secondary)
                }
                Spacer()
                if vm.working { ProgressView().controlSize(.small) }
                Button { Task { await vm.refresh() } } label: { Image(systemName:"arrow.clockwise") }.disabled(vm.working)
            }
            Picker("",selection:$tab) {
                Text("服务").tag(0); Text("模型").tag(1); Text("设置").tag(2)
            }.pickerStyle(.segmented)
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    if tab == 0 { service }
                    else if tab == 1 { modelPane }
                    else { settingsPane }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            Text(vm.note).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }.padding(22).frame(minWidth:650,minHeight:530)
        .task {
            while !Task.isCancelled {
                await vm.refresh()
                try? await Task.sleep(nanoseconds:5_000_000_000)
            }
        }
        .alert("确认服务操作",isPresented:Binding(get:{confirm != nil},set:{if !$0 {confirm=nil}})) {
            Button("取消",role:.cancel) { confirm=nil }
            Button("确认",role:.destructive) { if let a=confirm {vm.perform(a)};confirm=nil }
        } message: {Text("停止或重启可能中断当前创作。仅管理本程序创建的后台服务。")}
    }
    var service: some View {
        VStack(alignment:.leading,spacing:14) {
            GroupBox {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Circle().fill(vm.status.health == true ? Color.green : Color.gray).frame(width:9,height:9)
                        Text(vm.status.message ?? "状态未知").font(.headline)
                        Spacer()
                    }
                    row("音乐模型",vm.status.musicReady == true ? "已加载" : "按需加载 / 未就绪")
                    row("歌词模型",vm.status.lyricsReady == true ? "已加载" : vm.status.lyricsConfigured == true ? "按需加载" : "未确认配置")
                    row("登录自动启动",vm.status.autoStart == true ? "已启用" : "未由本管理器启用")
                    row("任务", vm.status.jobs == nil ? "未确认" : "执行 \(vm.status.jobs?["running"] ?? 0)  ·  排队 \(vm.status.jobs?["queued"] ?? 0)")
                    if vm.status.adminUnavailable == true { Text("管理员状态不可读，任务数量未确认").foregroundStyle(.secondary) }
                }.padding(8)
            }
            HStack {
                Button("启动服务"){vm.perform("start")}.buttonStyle(.borderedProminent).tint(purple)
                    .disabled(vm.working || vm.status.managed == true || vm.status.occupied == true)
                Button("停止"){confirm="stop"}.disabled(vm.working || vm.status.autoStart != true)
                Button("重启"){confirm="restart"}.disabled(vm.working || vm.status.managed != true)
                Button("查看日志"){vm.openLogs()}
            }
            GroupBox("HTTPS 检查") {
                VStack(alignment:.leading,spacing:10) {
                    Text("Caddy 独立运行，本程序不修改证书或配置。").foregroundStyle(.secondary)
                    Button("验证 HTTPS 与鉴权"){vm.perform("tls")}.disabled(vm.working || vm.settings.cert.isEmpty)
                    if vm.settings.cert.isEmpty {Text("请先在设置中选择现有公开根证书 root.crt。").font(.caption)}
                }.frame(maxWidth:.infinity,alignment:.leading).padding(6)
            }
        }
    }
    func row(_ label:String,_ value:String) -> some View {
        HStack {Text(label).foregroundStyle(.secondary);Spacer();Text(value)}
    }
    func path(_ label:String,_ binding:Binding<String>,folder:Bool=false) -> some View {
        HStack {
            Text(label).frame(width:110,alignment:.leading)
            TextField(label,text:binding).textFieldStyle(.roundedBorder)
            Button("选择…"){vm.pick(binding,folder:folder)}
        }
    }
    var settingsPane: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("运行环境").font(.headline)
            path("ACE-Step 目录",$vm.settings.root,folder:true)
            path("Python",$vm.settings.python)
            path("API Key 文件",$vm.settings.key)
            path("llama-server",$vm.settings.llama)
            path("GGUF 模型",$vm.settings.model)
            Divider()
            path("公开根证书",$vm.settings.cert)
            HStack { Text("内网 IP").frame(width:110,alignment:.leading);TextField("内网 IP",text:$vm.settings.local)}
            Toggle("允许可信内网管理员接口（HTTP，仅私有网络）",isOn:$vm.settings.lanAdmin)
            Text("默认仅绑定 127.0.0.1；不开放 8001 或 8002 到公网。路径设置在操作时保存，不保存密钥内容。").font(.caption).foregroundStyle(.secondary)
            Button("保存并检测"){vm.perform("status")}.disabled(vm.working)
        }
    }
    var modelPane: some View {
        VStack(alignment:.leading,spacing:12) {
            Button("读取当前模型配置"){vm.perform("models")}.disabled(vm.working)
            if let c=vm.engine {
                Picker("音乐模型",selection:Binding(get:{vm.engine?.music_model ?? c.music_model},set:{vm.engine?.music_model=$0})) {
                    ForEach(Array(Set(vm.music+[c.music_model])).sorted(),id:\.self){Text($0).tag($0)}
                }
                Picker("歌词模型",selection:Binding(get:{vm.engine?.lyrics_model ?? c.lyrics_model},set:{vm.engine?.lyrics_model=$0})) {
                    ForEach(Array(Set(vm.lyrics+[c.lyrics_model])).sorted(),id:\.self){Text($0).tag($0)}
                }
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
                Button("保存模型配置"){vm.perform("saveModels")}.buttonStyle(.borderedProminent).tint(purple).disabled(vm.working || vm.status.busy == true)
                Text("保存后由网关在下一任务加载模型；任务执行中禁止修改。").font(.caption).foregroundStyle(.secondary)
            } else {Text("先读取正在运行的网关配置。").foregroundStyle(.secondary)}
        }
    }
}
@main @MainActor struct MUSEServerApp: App {
    var body: some Scene {WindowGroup("MUSE Server"){Dashboard()}.defaultSize(width:720,height:600)}
}
