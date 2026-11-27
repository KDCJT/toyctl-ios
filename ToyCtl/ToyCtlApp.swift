// ToyCtl iOS — v3 美化版(深色霓虹主题 + 433 槽位实体按键 + 全功能)
// JSON over BLE, 分帧协议: [0x01][seqId][seqIdx][seqTotal][payload...]

import SwiftUI
import CoreBluetooth
import WebKit

let SVC_UUID = CBUUID(string: "B0B0C0DE-F00D-4A11-B1E5-5EED00000001")
let CMD_UUID = CBUUID(string: "B0B0C0DE-F00D-4A11-B1E5-5EED00000002")
let OUT_UUID = CBUUID(string: "B0B0C0DE-F00D-4A11-B1E5-5EED00000003")

// MARK: - 主题色
extension Color {
    static let tcBg    = Color(red: 0.04, green: 0.05, blue: 0.08)
    static let tcPanel = Color(red: 0.09, green: 0.11, blue: 0.15)
    static let tcLine  = Color(red: 0.16, green: 0.19, blue: 0.26)
    static let tcPink  = Color(red: 1.00, green: 0.30, blue: 0.55)
    static let tcCyan  = Color(red: 0.18, green: 0.83, blue: 0.88)
    static let tcDim   = Color(red: 0.49, green: 0.54, blue: 0.63)
}

func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
    UIImpactFeedbackGenerator(style: style).impactOccurred()
}

// MARK: - 数据模型
struct Toy: Identifiable {
    let addr: String; let name: String; let proto: Int; let vib: Int; let rot: Int
    var id: String { addr }
}

struct ScanItem: Identifiable {
    let addr: String; let name: String; let rssi: Int; let proto: Int; let mfg: String
    var id: String { addr }
}

struct SvcItem: Identifiable {
    let s: String; let u: String; let w: Int; let n: Int
    var id: String { s + u }
}

func protoName(_ p: Int) -> String {
    let names = ["未知", "Lovense", "通用", "MuSe连接型", "SiYu连接型", "Galaku", "Wetoy",
                 "MonsterPub", "Pretty Love", "TryFun", "Magic Motion", "MizzZee", "Youcups",
                 "Meese", "喜宝", "Ankni", "Svakom", "Hgod", "JoyHub", "Patoo",
                 "MizzZee2", "Magic Motion v1"]
    if p >= 0 && p < names.count { return names[p] }
    return "?"
}

// MARK: - 蓝牙管理
final class BT: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var ready = false
    @Published var connected = false
    @Published var scanning = false
    @Published var toys: [Toy] = []
    @Published var scanResults: [ScanItem] = []
    @Published var services: [SvcItem] = []
    @Published var museLevel = 0
    @Published var museCh = 0
    @Published var fam = "muse"
    @Published var prefixText = ""
    @Published var radarOn = false
    @Published var radarAc = false
    @Published var rfEnabled = false
    @Published var rfCapturing = false
    @Published var rfHasFrame = false
    @Published var rfEdges = 0
    @Published var rfSlots: [Bool] = Array(repeating: false, count: 8)
    @Published var logs: [String] = []
    @Published var toast: String?

    private var central: CBCentralManager!
    private var peri: CBPeripheral?
    private var cmdChar: CBCharacteristic?
    private var outChar: CBCharacteristic?
    private var frag: [UInt8: [Int: Data]] = [:]

    override init() { super.init(); central = CBCentralManager(delegate: self, queue: nil) }

    // MARK: 操作
    func startScan() {
        guard central.state == .poweredOn else { showToast("蓝牙未开启/未授权"); return }
        scanning = true
        central.scanForPeripherals(withServices: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self = self, self.scanning else { return }
            self.scanning = false
            self.central.stopScan()
            self.showToast("8 秒未发现 ToyCtl —— 确认 ESP32 通电并靠近重试")
        }
    }
    func stopScan() { central.stopScan(); scanning = false }
    func disconnect() { if let p = peri { central.cancelPeripheralConnection(p) } }

    func showToast(_ s: String) {
        pushLog(s)
        toast = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.toast == s { self?.toast = nil }
        }
    }

    func send(_ cmd: [String: Any]) {
        guard let ch = cmdChar, connected else {
            showToast("⚠ 未连接 ToyCtl(蓝牙), 指令未执行")
            return
        }
        guard let d = try? JSONSerialization.data(withJSONObject: cmd) else { return }
        peri?.writeValue(d, for: ch, type: .withResponse)
    }

    func updateToy(_ addr: String, vib: Int? = nil, rot: Int? = nil) {
        toys = toys.map { t in
            Toy(addr: t.addr, name: t.name, proto: t.proto, vib: vib ?? t.vib, rot: rot ?? t.rot)
        }
    }

    func sendToyVib(_ addr: String) {
        let cur = toys.first { $0.addr == addr }?.vib ?? 0
        send(["t": "cmd", "addr": addr, "vib": cur, "rot": -1])
    }

    func sendToyRot(_ addr: String) {
        let cur = toys.first { $0.addr == addr }?.rot ?? 0
        send(["t": "cmd", "addr": addr, "vib": -1, "rot": cur])
    }

    func savePrefixes(_ list: [String]) { send(["t": "muse_prefixes", "list": list]) }
    func museRaw(_ prefix: String, _ cmd: String) { send(["t": "muse_raw", "prefix": prefix, "cmd": cmd]) }
    func setRadar(_ on: Bool, _ ac: Bool) { send(["t": "radar", "on": on, "autoconnect": ac]) }
    func rf(_ action: String, slot: Int? = nil) {
        var cmd: [String: Any] = ["t": "rf433", "a": action]
        if let s = slot { cmd["slot"] = s }
        send(cmd)
    }
    func requestServices(_ addr: String) { send(["t": "services", "addr": addr]) }
    func rawWrite(_ addr: String, _ cuuid: String, _ hex: String, _ wresp: Bool) {
        send(["t": "raw", "addr": addr, "cuuid": cuuid, "hex": hex, "wresp": wresp])
    }
    func saveWifi(_ ssid: String, _ pass: String) { send(["t": "wifi", "ssid": ssid, "pass": pass]) }
    func connectDevice(_ addr: String) { send(["t": "connect", "addr": addr]) }
    func disconnectDevice(_ addr: String) { send(["t": "disconnect", "addr": addr]) }

    // MARK: CBCentralManagerDelegate
    func centralManagerDidUpdateState(_ c: CBCentralManager) { ready = (c.state == .poweredOn) }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        guard name.contains("ToyCtl") else { return }
        stopScan()
        peri = p; p.delegate = self
        c.connect(p, options: nil)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([SVC_UUID])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        pushLog("连接失败: \(error?.localizedDescription ?? "?")")
    }

    // MARK: CBPeripheralDelegate
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == SVC_UUID }) else { return }
        p.discoverCharacteristics([CMD_UUID, OUT_UUID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for ch in s.characteristics ?? [] {
            if ch.uuid == CMD_UUID { cmdChar = ch }
            if ch.uuid == OUT_UUID { outChar = ch; p.setNotifyValue(true, for: ch) }
        }
        connected = true
        send(["t": "hello"])
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {}

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == OUT_UUID, let d = ch.value, d.count >= 4, d[0] == 1 else { return }
        let seq = d[1], idx = Int(d[2]), total = Int(d[3])
        frag[seq, default: [:]][idx] = d.subdata(in: 4..<d.count)
        guard let parts = frag[seq], parts.count == total,
              parts.keys.sorted() == Array(0..<total) else { return }
        frag[seq] = nil
        let full = parts.sorted { $0.key < $1.key }.reduce(Data()) { $0 + $1.value }
        handle(full)
    }

    // MARK: 消息处理
    private func pushLog(_ s: String) {
        DispatchQueue.main.async {
            self.logs.insert(s, at: 0)
            if self.logs.count > 80 { self.logs.removeLast(self.logs.count - 80) }
        }
    }

    private func handle(_ d: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        DispatchQueue.main.async { self.apply(obj) }
    }

    private func apply(_ m: [String: Any]) {
        switch m["t"] as? String {
        case "status":
            if let list = m["toys"] as? [[String: Any]] {
                toys = list.map {
                    Toy(addr: $0["addr"] as? String ?? "",
                        name: $0["name"] as? String ?? "",
                        proto: $0["proto"] as? Int ?? 0,
                        vib: $0["vib"] as? Int ?? 0,
                        rot: $0["rot"] as? Int ?? 0)
                }
            }
            if let mu = m["muse"] as? [String: Any] {
                museLevel = mu["level"] as? Int ?? 0
                museCh = mu["ch"] as? Int ?? 0
                fam = mu["family"] as? String ?? "muse"
                if let pl = mu["prefixes"] as? [String] { prefixText = pl.joined(separator: "\n") }
            }
            if let rd = m["radar"] as? [String: Any] {
                radarOn = (rd["on"] as? Bool) ?? false
                radarAc = (rd["ac"] as? Bool) ?? false
            }
            if let rf = m["rf433"] as? [String: Any] {
                rfEnabled = (rf["enabled"] as? Bool) ?? false
                rfCapturing = (rf["capturing"] as? Bool) ?? false
                rfHasFrame = (rf["hasFrame"] as? Bool) ?? false
                rfEdges = rf["edges"] as? Int ?? 0
                if let sl = rf["slots"] as? [[String: Any]] {
                    var flags = Array(repeating: false, count: 8)
                    for (i, item) in sl.enumerated() where i < 8 {
                        flags[i] = (item["h"] as? Bool) ?? false
                    }
                    rfSlots = flags
                }
            }
        case "scandone":
            if let list = m["list"] as? [[String: Any]] {
                scanResults = list.map {
                    ScanItem(addr: $0["addr"] as? String ?? "",
                             name: $0["name"] as? String ?? "",
                             rssi: $0["rssi"] as? Int ?? 0,
                             proto: $0["proto"] as? Int ?? 0,
                             mfg: $0["mfg"] as? String ?? "")
                }
                pushLog("扫描完成: \(scanResults.count) 台设备")
            }
        case "services":
            if let list = m["list"] as? [[String: Any]] {
                services = list.map {
                    SvcItem(s: $0["s"] as? String ?? "", u: $0["u"] as? String ?? "",
                            w: $0["w"] as? Int ?? 0, n: $0["n"] as? Int ?? 0)
                }
                pushLog("读取到 \(services.count) 个特征")
            }
        case "log":
            pushLog("· " + (m["msg"] as? String ?? ""))
        default:
            break
        }
    }
}

// MARK: - 界面组件

@main
struct ToyCtlApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

func cardBg() -> some View { Color.tcPanel }

struct Panel<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundColor(.tcPink)
                Text(title).font(.headline).foregroundColor(.white)
                Spacer()
            }
            content
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.tcPanel))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.tcLine, lineWidth: 1))
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}

struct ContentView: View {
    @StateObject private var bt = BT()

    var body: some View {
        NavigationView {
            ZStack {
                Color.tcBg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        header
                        if let t = bt.toast {
                            Text(t).font(.footnote).foregroundColor(.white)
                                .padding(8).frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red))
                        }
                        ConnCard(bt: bt)
                        BcastCard(bt: bt)
                        RfCard(bt: bt)
                        RadarCard(bt: bt)
                        ScanCard(bt: bt)
                        ToysCard(bt: bt)
                        RawCard(bt: bt)
                        WebConsoleCard()
                        WifiCard(bt: bt)
                        LogCard(bt: bt)
                    }
                    .padding(.horizontal)
                }
            }
            .navigationBarHidden(true)
            .preferredColorScheme(.dark)
        }
        .onAppear { if bt.ready && !bt.connected && !bt.scanning { bt.startScan() } }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("ToyCtl").font(.system(size: 26, weight: .heavy)).foregroundColor(.white)
                Text("多协议玩具控制器").font(.caption).foregroundColor(.tcDim)
            }
            Spacer()
            Image(systemName: "heart.fill")
                .font(.system(size: 24))
                .foregroundColor(.tcPink)
        }
        .padding(.top, 4)
    }
}

struct ConnCard: View {
    @ObservedObject var bt: BT
    var body: some View {
        Panel(title: "连接", icon: "link") {
            HStack {
                Circle().fill(bt.connected ? Color.green : Color.red)
                    .frame(width: 10, height: 10)
                    .shadow(color: bt.connected ? .green : .red, radius: 4)
                Text(bt.connected ? "已连接 ToyCtl" : (bt.ready ? "未连接" : "蓝牙未就绪"))
                    .font(.subheadline).foregroundColor(.white)
                Spacer()
                if bt.connected {
                    Button("断开") { haptic(.light); bt.disconnect() }.font(.footnote)
                        .foregroundColor(.tcDim)
                } else {
                    Button(bt.scanning ? "扫描中…" : "扫描连接") { haptic(); bt.startScan() }
                        .font(.footnote).foregroundColor(.tcPink).disabled(bt.scanning)
                }
            }
            Button(action: { haptic(.heavy); bt.send(["t": "stopall"]) }) {
                Label("全部停止", systemImage: "stop.fill")
                    .font(.headline).foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.red))
        }
    }
}

struct BcastCard: View {
    @ObservedObject var bt: BT
    @State private var rawPrefix = ""
    @State private var rawCmd = ""
    @State private var siyuMotor = 1
    @State private var siyuDir = 1
    @State private var siyuLevel = 0

    private func sendSiyu() {
        haptic(.light)
        bt.send(["t": "siyu", "motor": siyuMotor, "dir": siyuDir, "speed": siyuLevel])
    }

    var body: some View {
        Panel(title: "广播控制(无连接 · 一对多)", icon: "dot.radiowaves.left.and.right") {
            Picker("家族", selection: $bt.fam) {
                Text("暮瑟").tag("muse")
                Text("SiYu(姬欲)").tag("siyu")
                Text("大广播").tag("omni")
            }
            .pickerStyle(.segmented)
            .onChange(of: bt.fam) { f in haptic(.light); bt.send(["t": "bcast_fam", "fam": f]) }

            if bt.fam != "siyu" {
                Picker("通道", selection: $bt.museCh) {
                    Text("全通道").tag(0); Text("通道1").tag(1); Text("通道2").tag(2)
                }
                .pickerStyle(.segmented)
                .onChange(of: bt.museCh) { ch in bt.send(["t": "muse", "level": bt.museLevel, "ch": ch]) }
                HStack {
                    Slider(value: Binding(get: { Double(bt.museLevel) },
                                          set: { v in bt.museLevel = Int(v) }),
                           in: 0...9, step: 1,
                           onEditingChanged: { e in if !e { haptic(); bt.send(["t": "muse", "level": bt.museLevel, "ch": bt.museCh]) } })
                    Text(bt.museLevel == 0 ? "停" : "\(bt.museLevel)")
                        .font(.system(size: 18, weight: .bold)).foregroundColor(.tcPink)
                        .frame(width: 30)
                }
                Button("MuSe 停止广播") { haptic(); bt.send(["t": "muse", "level": 0, "ch": bt.museCh]) }
                    .font(.footnote).foregroundColor(.tcCyan)

                Text("前缀(每行一个):").font(.caption).foregroundColor(.tcDim)
                TextEditor(text: $bt.prefixText)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(height: 60)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.tcLine))
                Button("保存前缀") { haptic(); bt.savePrefixes(bt.prefixText.components(separatedBy: .newlines)) }
                    .font(.footnote).foregroundColor(.tcPink)

                HStack {
                    TextField("前缀", text: $rawPrefix)
                        .font(.system(.footnote, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                    TextField("命令", text: $rawCmd)
                        .font(.system(.footnote, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                    Button("发送") { haptic(); bt.museRaw(rawPrefix, rawCmd) }.font(.footnote)
                }
            }

            if bt.fam == "siyu" || bt.fam == "omni" {
                HStack {
                    Picker("马达", selection: $siyuMotor) {
                        Text("马达1").tag(1); Text("马达2").tag(2)
                    }
                    .pickerStyle(.segmented).frame(width: 150)
                    .onChange(of: siyuMotor) { _ in sendSiyu() }
                    Picker("方向", selection: $siyuDir) {
                        Text("停").tag(0); Text("正转").tag(1); Text("反向").tag(2)
                    }
                    .pickerStyle(.segmented).frame(width: 170)
                    .onChange(of: siyuDir) { _ in sendSiyu() }
                }
                HStack {
                    Slider(value: Binding(get: { Double(siyuLevel) },
                                          set: { v in siyuLevel = Int(v) }),
                           in: 0...10, step: 1,
                           onEditingChanged: { e in if !e { sendSiyu() } })
                    Text(siyuLevel == 0 ? "停" : "速\(siyuLevel)")
                        .font(.system(size: 16, weight: .bold)).foregroundColor(.tcPink)
                        .frame(width: 36)
                }
            }
        }
    }
}

struct RadarCard: View {
    @ObservedObject var bt: BT
    var body: some View {
        Panel(title: "玩具雷达", icon: "antenna.radiowaves.left.and.right") {
            Toggle("雷达模式(周期扫描)", isOn: Binding(
                get: { bt.radarOn },
                set: { v in haptic(.light); bt.radarOn = v; bt.setRadar(v, bt.radarAc) }))
                .foregroundColor(.white)
            Toggle("自动连接已知玩具", isOn: Binding(
                get: { bt.radarAc },
                set: { v in haptic(.light); bt.radarAc = v; bt.setRadar(bt.radarOn, v) }))
                .foregroundColor(.white)
            Text("GATT 型玩具自动发现; 纯广播型只听不发射, 用广播面板控制。")
                .font(.caption2).foregroundColor(.tcDim)
        }
    }
}

struct ScanCard: View {
    @ObservedObject var bt: BT
    var body: some View {
        Panel(title: "BLE 设备", icon: "magnifyingglass") {
            HStack {
                Text("先连接 ToyCtl, 再扫描(约 5 秒)").font(.caption2).foregroundColor(.tcDim)
                Spacer()
                Button("扫描") { haptic(); bt.send(["t": "scan"]) }.font(.footnote).foregroundColor(.tcPink)
            }
            ForEach(bt.scanResults) { e in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.name.isEmpty ? "(未命名)" : e.name).font(.subheadline).foregroundColor(.white)
                        Text("\(e.addr) · \(e.rssi)dBm").font(.caption2).foregroundColor(.tcDim)
                    }
                    Spacer()
                    Text(protoName(e.proto)).font(.caption2).foregroundColor(.tcCyan)
                    Button("连接") { haptic(); bt.connectDevice(e.addr) }
                        .font(.caption).foregroundColor(.tcPink)
                }
                .padding(.vertical, 3)
            }
        }
    }
}

struct ToysCard: View {
    @ObservedObject var bt: BT
    var body: some View {
        Panel(title: "已连接玩具", icon: "heart") {
            if bt.toys.isEmpty {
                Text("(无 — 扫描连接或开雷达)").font(.caption).foregroundColor(.tcDim)
            }
            ForEach(bt.toys) { t in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(t.name.isEmpty ? t.addr : t.name).font(.subheadline).foregroundColor(.white)
                        Text(protoName(t.proto)).font(.caption2).foregroundColor(.tcCyan)
                        Spacer()
                        Button("断开") { haptic(.light); bt.disconnectDevice(t.addr) }.font(.caption2).foregroundColor(.tcDim)
                        Button("停") { haptic(); bt.send(["t": "cmd", "addr": t.addr, "vib": 0, "rot": 0]) }
                            .font(.caption2).foregroundColor(.red)
                    }
                    Slider(value: Binding(get: { Double(t.vib) },
                                          set: { v in bt.updateToy(t.addr, vib: Int(v)) }),
                           in: 0...100,
                           onEditingChanged: { e in if !e { haptic(); bt.sendToyVib(t.addr) } })
                        .accentColor(.tcPink)
                    if t.proto == 1 || t.proto == 4 || t.proto == 10 {
                        Slider(value: Binding(get: { Double(t.rot) },
                                              set: { v in bt.updateToy(t.addr, rot: Int(v)) }),
                               in: 0...100,
                               onEditingChanged: { e in if !e { haptic(); bt.sendToyRot(t.addr) } })
                            .accentColor(.tcCyan)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.3)))
            }
        }
    }
}

struct RawCard: View {
    @ObservedObject var bt: BT
    @State private var hex = ""
    @State private var wresp = false
    @State private var selAddr = ""
    @State private var selChar = ""

    var body: some View {
        Panel(title: "原始 GATT 测试器", icon: "wrench.and.screwdriver") {
            Picker("设备", selection: $selAddr) {
                if bt.toys.isEmpty { Text("(无)").tag("") }
                ForEach(bt.toys) { t in Text(t.name.isEmpty ? t.addr : t.name).tag(t.addr) }
            }
            .frame(maxWidth: .infinity)
            Button("读取服务") { haptic(); bt.requestServices(selAddr) }.font(.footnote).foregroundColor(.tcCyan)
            Picker("特征", selection: $selChar) {
                if bt.services.isEmpty { Text("(未读取)").tag("") }
                ForEach(bt.services) { s in
                    Text("\(String(s.s.prefix(8))) → \(s.u) [\((s.w == 1 ? "可写" : "") + (s.n == 1 ? "通知" : ""))]")
                        .tag(s.u)
                }
            }
            .frame(maxWidth: .infinity)
            HStack {
                TextField("HEX 如 AA55", text: $hex)
                    .font(.system(.footnote, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                Toggle("响应", isOn: $wresp).font(.caption)
                Button("写入") { haptic(); bt.rawWrite(selAddr, selChar, hex, wresp) }.font(.footnote).foregroundColor(.tcPink)
            }
        }
    }
}

struct RfCard: View {
    @ObservedObject var bt: BT

    var body: some View {
        if bt.rfEnabled {
            Panel(title: "433MHz 抓放(8 槽位)", icon: "dot.radiowaves.left.and.right") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(0..<8, id: \.self) { i in SlotTile(bt: bt, i: i) }
                }
                Text("● 捕获(按住遥控器发 2-3 次) · ▶ 重放 · 噪声自动过滤")
                    .font(.caption2).foregroundColor(.tcDim)
            }
        }
    }
}

struct SlotTile: View {
    @ObservedObject var bt: BT
    let i: Int

    var body: some View {
        let has = bt.rfSlots.count > i && bt.rfSlots[i]
        VStack(spacing: 8) {
            HStack {
                Text("槽\(i + 1)").font(.subheadline).fontWeight(.bold).foregroundColor(.white)
                Spacer()
                if has {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16)).foregroundColor(.tcPink)
                } else {
                    Text("空").font(.caption2).foregroundColor(.tcDim)
                }
            }
            Button { haptic(); bt.rf("cap", slot: i) } label: {
                Label("捕获", systemImage: "record.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.tcPink))
            }
            .buttonStyle(PressStyle())
            Button { haptic(); bt.rf("send", slot: i) } label: {
                Label("重放", systemImage: "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(has ? Color.tcCyan : Color.gray.opacity(0.3)))
            }
            .buttonStyle(PressStyle())
            .disabled(!has)
            if has {
                Button { haptic(.light); bt.rf("del", slot: i) } label: {
                    Label("删除", systemImage: "trash")
                        .font(.caption).foregroundColor(.tcDim)
                        .frame(maxWidth: .infinity).frame(height: 24)
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(has ? Color.tcPink.opacity(0.6) : Color.tcLine, lineWidth: 1))
    }
}

struct WebConsoleCard: View {
    @State private var urlText = "http://192.168.4.1"
    @State private var open = false

    var body: some View {
        Panel(title: "网页控制台(全功能)", icon: "globe") {
            Text("需连 ESP32 热点 ToyCtl-xxx 或同一路由器; 蓝牙直连模式下不可达。")
                .font(.caption).foregroundColor(.tcDim)
            HStack {
                TextField("URL", text: $urlText)
                    .font(.system(.footnote, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                Button(open ? "收起" : "打开") { haptic(); open.toggle() }.font(.footnote)
            }
            if open {
                WebView(url: URL(string: urlText) ?? URL(string: "http://192.168.4.1")!)
                    .frame(height: 460)
                    .border(Color.tcLine)
            }
        }
    }
}

struct WebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.load(URLRequest(url: url))
        return wv
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct WifiCard: View {
    @ObservedObject var bt: BT
    @State private var ssid = ""
    @State private var pass = ""

    var body: some View {
        Panel(title: "WiFi(可选)", icon: "wifi") {
            HStack {
                TextField("SSID", text: $ssid)
                SecureField("密码", text: $pass)
                Button("保存") { haptic(); bt.saveWifi(ssid, pass) }.font(.footnote)
            }
        }
    }
}

struct LogCard: View {
    @ObservedObject var bt: BT
    var body: some View {
        Panel(title: "日志", icon: "doc.text.magnifyingglass") {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(bt.logs.prefix(20), id: \.self) {
                    Text($0).font(.system(.caption2, design: .monospaced)).foregroundColor(.tcDim)
                }
            }
        }
    }
}
