import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CoreText

private let registeredPlex: Bool = {
    guard let url = Bundle.main.url(forResource: "IBMPlexSans-Regular", withExtension: "ttf") else { return false }
    return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
}()
private let bg = Color(white: 0.067)
private let panel = Color(white: 0.09)
private let primary = Color(white: 0.92)
private let active = Color(white: 0.75)
private let idle = Color(white: 0.50)
private let faint = Color(white: 0.30)
private let grid = Color(white: 0.15)

private func plex(_ size: CGFloat) -> Font {
    _ = registeredPlex
    if NSFont(name: "IBMPlexSans", size: size) != nil {
        return .custom("IBMPlexSans", size: size)
    }
    return .system(size: size)
}
private func number(_ n: Double?, _ places: Int = 0) -> String {
    guard let n = n, n.isFinite else { return "—" }
    return String(format: "%.*f", places, n)
}
private func duration(_ value: Double) -> String {
    let s = max(0, Int(value))
    return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
}
struct SystemReading: Codable {
    let cpu: Double?, peak: Double, memory: Double?, ram: Double
    let pressure: String, thermal: String
    let ownCPU: Double, ownMemory: Double?
}
struct AudioReading: Codable, Identifiable {
    let id: String, name: String, connected: Bool, listener: Bool
    let rate: Double?, buffer: Int?, active: Int?, alive: Int?
    let overloads: Int, inputs: Int?, outputs: Int?, latency: Int?, safety: Int?
    var isActive: Bool { connected && active == 1 }
    var state: String {
        if !connected { return "Removed" }
        if alive == 0 { return "Unavailable" }
        if active == nil { return "Unknown" }
        return isActive ? "Running" : "Idle"
    }
}
struct MIDIReading: Codable, Identifiable {
    let id: String, name: String, connected: Bool, subscribed: Bool
    let rate: Double, bpm: Double?, jitter: Double?
    let messages: Int, clocks: Int, missingTimestamp: Int, coincident: Int
}
struct USBReading: Codable, Identifiable {
    let id: String, name: String, connected: Bool, parent: String, hub: Bool
    let speed: Int?, location: Int?, vendor: Int?, product: Int?, events: Int, lastEvent: Double?
    var speedLabel: String {
        switch speed {
        case 0: return "Low speed"
        case 1: return "Full speed"
        case 2: return "High speed"
        case 3: return "SuperSpeed"
        default: return "—"
        }
    }
}
struct DiagnosticEvent: Codable, Identifiable {
    let id: UInt64, time: Double, domain: String, device: String
    let kind: String, detail: String, warning: Bool
}
struct Snapshot: Codable {
    let time: Double, system: SystemReading
    let audio: [AudioReading], midi: [MIDIReading], usb: [USBReading], events: [DiagnosticEvent]
    let audioStatus: Int, midiStatus: Int, usbStatus: Int
}
struct Sample: Codable {
    let time: Double, cpu: Double?, memory: Double?, midi: Double
    let midiSources: [String: Double]
    let audio: Int, usb: Int
}

@MainActor final class MonitorModel: ObservableObject {
    @Published var current: Snapshot?
    @Published var history: [Sample] = []
    @Published var error: String?
    @Published var exportStatus: String?
    private var timer: Timer?
    private var inFlight = false
    private var lastAudio = 0
    private var lastUSB = 0
    private let queue = DispatchQueue(label: "signal.snapshot", qos: .utility)
    private let sessionStart = Date()
    private let capacity = 21600

    func start() {
        guard timer == nil else { return }
        SignalStart()
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        if let timer = timer { RunLoop.main.add(timer, forMode: .common) }
    }
    func stop() {
        timer?.invalidate()
        timer = nil
        SignalStop()
    }
    private func sample() {
        guard !inFlight else { return }
        inFlight = true
        queue.async { [weak self] in
            let data = Data(SignalSnapshot().utf8)
            let reading = Result { try JSONDecoder().decode(Snapshot.self, from: data) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.inFlight = false
                switch reading {
                case .success(let s):
                    self.error = nil
                    let a = s.audio.reduce(0) { $0 + $1.overloads }
                    let u = s.usb.reduce(0) { $0 + $1.events }
                    self.history.append(Sample(time: s.time, cpu: s.system.cpu, memory: s.system.memory,
                        midi: s.midi.reduce(0) { $0 + $1.rate },
                        midiSources: Dictionary(uniqueKeysWithValues: s.midi.map { ($0.id, $0.rate) }),
                        audio: max(0, a - self.lastAudio), usb: max(0, u - self.lastUSB)))
                    self.lastAudio = a
                    self.lastUSB = u
                    if self.history.count > self.capacity { self.history.removeFirst(self.history.count - self.capacity) }
                    self.current = s
                case .failure(let e):
                    self.error = "Unable to decode observation: \(String(describing: e))"
                }
            }
        }
    }
    func capture() {
        guard let s = current else { return }
        struct Incident: Codable {
            let version: String, captured: Date, sessionStarted: Date
            let historyCapacity: Int, eventCapacity: Int
            let snapshot: Snapshot, samples: [Sample]
            let limitations: [String]
        }
        let recent = history
        let record = Incident(version: "0.1.0", captured: Date(), sessionStarted: sessionStart,
                              historyCapacity: capacity, eventCapacity: 5000, snapshot: s, samples: recent,
                              limitations: ["Passive monitoring only; no audio is opened or recorded.",
                                            "Overload notifications are driver-dependent; accepted registration does not prove delivery.",
                                            "USB connection events do not measure packet loss or electrical faults.",
                                            "MIDI jitter is mean absolute timestamp interval deviation, not end-to-end latency.",
                                            "Sampling history is bounded to 21600 observations; events to 5000.",
                                            "Memory is an approximate active + wired + compressed estimate; pressure is event-reported.",
                                            "Device and endpoint names may contain personal information."])
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.json]
        dialog.nameFieldStringValue = "SIGNAL-incident-\(Int(Date().timeIntervalSince1970)).json"
        dialog.canCreateDirectories = true
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(record).write(to: url, options: .atomic)
            exportStatus = "Captured \(url.lastPathComponent)"
        } catch { exportStatus = "Capture failed: \(error.localizedDescription)" }
    }
}
enum Domain: String, CaseIterable {
    case system = "System", audio = "Audio", midi = "MIDI", usb = "USB"
    var icon: String {
        switch self {
        case .system: return "cpu"
        case .audio: return "waveform"
        case .midi: return "pianokeys"
        case .usb: return "cable.connector"
        }
    }
}

struct Sparkline: View {
    let values: [Double?]
    var discrete = false
    var maxValue: Double? = nil
    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            var guides = Path()
            guides.move(to: CGPoint(x: 0, y: mid))
            guides.addLine(to: CGPoint(x: size.width, y: mid))
            guides.move(to: CGPoint(x: 0, y: size.height - 1))
            guides.addLine(to: CGPoint(x: size.width, y: size.height - 1))
            context.stroke(guides, with: .color(grid), lineWidth: 1)
            let maximum = max(1, maxValue ?? values.compactMap { $0 }.max() ?? 1)
            let count = max(1, values.count - 1)
            var p = Path()
            var started = false
            for (i, value) in values.enumerated() {
                guard let value = value else { started = false; continue }
                let x = size.width * CGFloat(i) / CGFloat(count)
                let y = size.height - 2 - (size.height - 4) * CGFloat(min(max(0, value) / maximum, 1))
                if discrete {
                    if value > 0 { p.move(to: CGPoint(x: x, y: size.height - 1)); p.addLine(to: CGPoint(x: x, y: y)) }
                } else {
                    if started { p.addLine(to: CGPoint(x: x, y: y)) }
                    else { p.move(to: CGPoint(x: x, y: y)); started = true }
                }
            }
            context.stroke(p, with: .color(active), lineWidth: 1.2)
        }
        .accessibilityHidden(true)
    }
}

struct MetricCard: View {
    let domain: Domain, value: String, sub: String, selected: Bool
    let series: [Double?], discrete: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: domain.icon).font(.system(size: 12))
                    Text(domain.rawValue.uppercased()).tracking(1.8).font(plex(12))
                    Spacer(minLength: 0)
                }.foregroundStyle(active)
                Text(value).font(plex(25)).monospacedDigit().foregroundStyle(primary)
                    .lineLimit(1).minimumScaleFactor(0.65)
                Text(sub).font(plex(12)).foregroundStyle(idle).lineLimit(1).minimumScaleFactor(0.7)
                Sparkline(values: series, discrete: discrete, maxValue: domain == .system ? 100 : nil).frame(height: 20)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hover ? Color(white: 0.13) : panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? active : hover ? idle : faint, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("\(domain.rawValue), \(value), \(sub)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
struct ColumnCell: View {
    let value: String, width: CGFloat?, tint: Color
    var body: some View {
        Text(value).font(plex(13)).monospacedDigit().foregroundStyle(value == "—" ? faint : tint)
            .lineLimit(1).truncationMode(.middle)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .help(value)
    }
}
private struct SectionOpenKey: EnvironmentKey {
    static let defaultValue: Binding<Bool>? = nil
}
private extension EnvironmentValues {
    var sectionOpen: Binding<Bool>? {
        get { self[SectionOpenKey.self] }
        set { self[SectionOpenKey.self] = newValue }
    }
}
struct TableHeader: View {
    @Environment(\.sectionOpen) private var open
    let columns: [(String, CGFloat?)]
    var body: some View {
        HStack(spacing: 15) {
            ForEach(columns.indices, id: \.self) { i in
                HStack(spacing:5) {
                    if i == 0, let open = open {
                        Button { open.wrappedValue.toggle() } label: {
                            HStack(spacing:5) {
                                Image(systemName:open.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size:9))
                                Text(columns[i].0.uppercased()).font(plex(10)).tracking(1.2)
                            }.foregroundStyle(idle)
                        }.buttonStyle(.plain)
                    } else {
                        Text(columns[i].0.uppercased()).font(plex(10)).tracking(1.2).foregroundStyle(idle)
                    }
                }
                    .lineLimit(1).frame(width: columns[i].1, alignment: .leading)
                    .frame(maxWidth: columns[i].1 == nil ? .infinity : nil, alignment: .leading)
            }
        }.padding(.bottom, 8)
    }
}
struct DeviceName: View {
    let name: String, icon: String, tint: Color
    var depth = 0
    var body: some View {
        HStack(spacing: 9) {
            if depth > 0 { Color.clear.frame(width: CGFloat(depth) * 14, height: 1) }
            Image(systemName: icon).font(.system(size: 13)).frame(width: 18)
            Text(name).font(plex(14)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }.foregroundStyle(tint).frame(maxWidth: .infinity, alignment: .leading).help(name)
    }
}

struct Details: View {
    @Environment(\.sectionOpen) private var sectionOpen
    private var expanded: Bool { sectionOpen?.wrappedValue ?? true }
    @AppStorage("signal.hiddenMIDISources") private var hiddenJSON = "[]"
    private var hiddenIDs: Set<String> {
        Set((try? JSONDecoder().decode([String].self, from: Data(hiddenJSON.utf8))) ?? [])
    }
    private func setHidden(_ id: String, _ hidden: Bool) {
        var ids = hiddenIDs
        if hidden { ids.insert(id) } else { ids.remove(id) }
        if let data = try? JSONEncoder().encode(ids.sorted()), let value = String(data:data, encoding:.utf8) {
            hiddenJSON = value
        }
    }
    private func recentlyActive(_ id: String) -> Bool {
        history.suffix(5).contains { ($0.midiSources[id] ?? 0) > 0 }
    }
    let domain: Domain, snapshot: Snapshot?, history: [Sample]
    private var audioRows: [AudioReading] {
        (snapshot?.audio ?? []).sorted { a,b in
            if a.connected != b.connected { return a.connected }
            if a.isActive != b.isActive { return a.isActive }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    private var midiRows: [MIDIReading] {
        (snapshot?.midi ?? []).sorted { a,b in
            if a.connected != b.connected { return a.connected }
            let aa = recentlyActive(a.id), ba = recentlyActive(b.id)
            if aa != ba { return aa }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
    struct USBRow: Identifiable {
        let device: USBReading, depth: Int
        var id: String { device.id }
    }
    private var usbRows: [USBRow] {
        let devices = snapshot?.usb ?? []
        let ids = Set(devices.map(\.id))
        var seen = Set<String>(), result: [USBRow] = []
        func visit(_ r: USBReading, depth: Int) {
            guard seen.insert(r.id).inserted else { return }
            result.append(USBRow(device: r, depth: min(depth, 5)))
            for child in devices.filter({ $0.parent == r.id }).sorted(by: { $0.name < $1.name }) {
                visit(child, depth: depth + 1)
            }
        }
        for r in devices.filter({ !ids.contains($0.parent) }).sorted(by: { $0.name < $1.name }) { visit(r, depth: 0) }
        for r in devices where !seen.contains(r.id) { visit(r, depth: 0) }
        return result
    }
    private func row(_ name: String, _ icon: String, _ values: [String], _ widths: [CGFloat], tint: Color = active) -> some View {
        HStack(spacing: 15) {
            DeviceName(name: name, icon: icon, tint: tint)
            ForEach(values.indices, id: \.self) { i in ColumnCell(value: values[i], width: widths[i], tint: tint) }
        }.frame(height: 28)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let s = snapshot {
                switch domain {
                case .system:
                    TableHeader(columns: [("Metric",nil),("Current",150),("Peak / capacity",150),("Status",140)])
                    if expanded {
                    row("Processor", "cpu", [s.system.cpu.map{number($0,1)+" %"} ?? "—",number(s.system.peak,1)+" %",s.system.cpu == nil ? "Unavailable" : "Observed"], [150,150,140])
                    row("Memory (estimate)", "memorychip", [s.system.memory.map{number($0,1)+" GiB"} ?? "—",number(s.system.ram,0)+" GiB",s.system.pressure], [150,150,140])
                    row("Thermal state", "thermometer", [s.system.thermal,"—","Observed"], [150,150,140])
                    row("SIGNAL", "waveform.path", [number(s.system.ownCPU,1)+" % CPU",number(s.system.ownMemory,0)+" MiB","Process"], [150,150,140])

                    }

                case .audio:
                    TableHeader(columns: [("Audio device",nil),("Rate",72),("Buffer",65),("Period",70),("I / O",65),("Overloads",80),("State",96)])
                    ForEach(expanded ? audioRows : []) { r in
                        let tint = r.isActive ? active : idle
                        let period = r.rate.flatMap { rate in r.buffer.map { 1000 * Double($0) / max(rate,1) } }
                        HStack(spacing: 15) {
                            DeviceName(name: r.name, icon: r.outputs == 0 ? "mic" : r.name.lowercased().contains("speaker") ? "speaker.wave.2" : "hifispeaker", tint: tint)
                            ColumnCell(value: r.connected ? (r.rate == nil ? "—" : number(r.rate.map{$0/1000},1)+" kHz") : "—", width:72, tint:tint)
                            ColumnCell(value: r.connected ? r.buffer.map(String.init) ?? "—" : "—", width:65,tint:tint)
                            ColumnCell(value: r.connected && period != nil ? number(period,2)+" ms" : "—",width:70,tint:tint)
                            ColumnCell(value: "\(r.inputs.map(String.init) ?? "—") / \(r.outputs.map(String.init) ?? "—")",width:65,tint:tint)
                            ColumnCell(value: r.listener || r.overloads > 0 ? String(r.overloads) : "—",width:80,tint:r.overloads > 0 ? primary : tint)
                            ColumnCell(value:r.state,width:96,tint:tint)
                        }.frame(height:28)
                            .help("Reported device output latency: \(r.latency.map(String.init) ?? "—") frames; safety offset: \(r.safety.map(String.init) ?? "—") frames. Overload listener: \(r.listener ? "accepted, delivery unverified" : "unavailable").")
                    }
                    if s.audioStatus != 0 {
                        Text("CoreAudio inventory unavailable (\(s.audioStatus)).")
                            .font(plex(11)).foregroundStyle(active).padding(.top,4)
                    }
                case .midi:
                    HStack(spacing: 8) {
                        TableHeader(columns: [("MIDI source",nil),("Activity",110),("Msg/s",70),("BPM",80),("Jitter",90),("State",95)])
                        Menu {
                            ForEach(midiRows) { r in
                                Toggle(r.name, isOn: Binding(get: { !hiddenIDs.contains(r.id) }, set: { setHidden(r.id, !$0) }))
                            }
                            if !hiddenIDs.isEmpty {
                                Button("Show all sources") { hiddenJSON = "[]" }
                            }
                        } label: {
                            Image(systemName:"line.3.horizontal.decrease.circle")
                        }.menuStyle(.borderlessButton).fixedSize().help("Show or hide MIDI sources")
                    }
                    ForEach(expanded ? midiRows.filter { !hiddenIDs.contains($0.id) } : []) { r in
                        let tint = r.connected && r.subscribed ? active : idle
                        HStack(spacing:15) {
                            DeviceName(name:r.name,icon:"pianokeys",tint:tint)
                            Sparkline(values:history.suffix(30).map{$0.midiSources[r.id]},discrete:true).frame(width:110,height:21)
                            ColumnCell(value:r.connected && r.subscribed ? number(r.rate) : "—",width:70,tint:tint)
                            ColumnCell(value:number(r.bpm,2),width:80,tint:tint)
                            ColumnCell(value:r.jitter == nil ? "—" : number(r.jitter,3)+" ms",width:90,tint:tint)
                            ColumnCell(value:!r.connected ? "Removed" : !r.subscribed ? "Unavailable" : r.rate > 0 ? "Receiving" : "Idle",width:95,tint:tint)
                        }.frame(height:28)
                        .contextMenu {
                            Button("Hide MIDI source") { setHidden(r.id, true) }
                        }
                        .help("Clock bytes: \(r.clocks). Unstamped: \(r.missingTimestamp). Coincident or non-increasing timestamps: \(r.coincident).")
                    }
                    if s.midiStatus != 0 {
                        Text("CoreMIDI subscription unavailable (\(s.midiStatus)).")
                            .font(plex(11)).foregroundStyle(active).padding(.top,4)
                    }
                case .usb:
                    TableHeader(columns:[("USB topology",nil),("Link speed",120),("Events",70),("Last event",100),("State",100)])
                    ForEach(expanded ? usbRows : []) { entry in
                        let r = entry.device
                        let tint = r.connected ? active : idle
                        HStack(spacing:15) {
                            DeviceName(name:r.name,icon:r.hub ? "point.3.connected.trianglepath.dotted" : "cable.connector",tint:tint,depth:entry.depth)
                            ColumnCell(value:r.speedLabel,width:120,tint:tint)
                            ColumnCell(value:String(r.events),width:70,tint:r.events > 0 ? primary : tint)
                            ColumnCell(value:r.lastEvent.map(duration) ?? "—",width:100,tint:tint)
                            ColumnCell(value:r.connected ? "Connected" : "Removed",width:100,tint:tint)
                        }.frame(height:28)
                    }
                    if s.usbStatus != 0 {
                        Text("USB notifications unavailable (\(s.usbStatus)).")
                            .font(plex(11)).foregroundStyle(active).padding(.top,4)
                    }
                }
            } else {
                Text("Waiting for observations").font(plex(13)).foregroundStyle(idle)
            }
        }.padding(.vertical, 12).frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct Timeline: View {
    var chartHeight: CGFloat = 128
    let history: [Sample], events: [DiagnosticEvent]
    @State private var span = 60
    @State private var hover: CGFloat?
    private var latest: Double { history.last?.time ?? 0 }
    private var window: Double { span == 0 ? max(1, latest - (history.first?.time ?? 0)) : Double(span) }
    private var start: Double { max(0, latest - window) }
    private var end: Double { max(latest, start + 1) }
    private var visible: [Sample] { history.filter { $0.time >= start } }
    private var selected: Sample? {
        guard let hover = hover else { return nil }
        let target = start + Double(hover) * (end - start)
        return visible.min { abs($0.time-target) < abs($1.time-target) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                EmptyView()
                Spacer()
                ForEach([60,300,600,0], id:\.self) { choice in
                    Button(choice == 0 ? "Session" : "\(choice/60)m") { span = choice }
                        .buttonStyle(.plain).font(plex(12)).foregroundStyle(span == choice ? primary : idle)
                        .padding(.horizontal,8).padding(.vertical,4)
                        .background(span == choice ? panel : Color.clear,in:RoundedRectangle(cornerRadius:4))
                }
            }
            HStack(alignment:.top,spacing:14) {
                VStack(alignment:.leading,spacing:0) {
                    ForEach(0..<4) { index in
                        let values = [selected?.cpu.map{number($0,1)+" %"} ?? "100 %",
                                      selected.map{String($0.audio)} ?? "Overloads",
                                      selected.map{number($0.midi)+" msg/s"} ?? "msg/s",
                                      selected.map{String($0.usb)} ?? "Events"]
                        VStack(alignment:.leading,spacing:4) {
                            Text(["CPU","Audio","MIDI","USB"][index]).font(plex(13)).foregroundStyle(active)
                            Text(values[index]).font(plex(11)).foregroundStyle(idle).monospacedDigit()
                        }.frame(height:chartHeight / 4,alignment:.center)
                    }
                }.frame(width:110,alignment:.leading)
                VStack(spacing:6) {
                    GeometryReader { geo in
                        Canvas { context,size in
                            let h = size.height / 4
                            func x(_ t:Double)->CGFloat { size.width * CGFloat((t-start)/(end-start)) }
                            var guides = Path()
                            for i in 0...4 {
                                let y = CGFloat(i)*h
                                guides.move(to:CGPoint(x:0,y:y)); guides.addLine(to:CGPoint(x:size.width,y:y))
                            }
                            for i in 0...6 {
                                let p = size.width * CGFloat(i)/6
                                guides.move(to:CGPoint(x:p,y:0)); guides.addLine(to:CGPoint(x:p,y:size.height))
                            }
                            context.stroke(guides,with:.color(grid),lineWidth:1)
                            let midiMax = max(1,visible.map(\.midi).max() ?? 1)
                            for lane in [0] {
                                var path = Path(), started = false
                                for sample in visible {
                                    let v = sample.cpu
                                    guard let v = v else { started=false;continue }
                                    let maxV = 100.0
                                    let p = CGPoint(x:x(sample.time),y:CGFloat(lane+1)*h-4-CGFloat(min(1,max(0,v/maxV)))*(h-8))
                                    if started {path.addLine(to:p)}else{path.move(to:p);started=true}
                                }
                                context.stroke(path,with:.color(active),lineWidth:1.2)
                            }
                            // Each observation contains the mean MIDI message rate for its sampling interval.
                            // Draw one bar per sample in the MIDI lane using the same time axis as CPU.
                            let midiBottom = 3 * h - 3
                            let midiHeight = max(1, h - 6)
                            for (index, sample) in visible.enumerated() where sample.midi > 0 {
                                let previousTime = index > 0 ? visible[index - 1].time : max(start, sample.time - 1)
                                let left = max(0, x(previousTime))
                                let right = min(size.width, x(sample.time))
                                let width = max(1, right - left - 1)
                                let height = CGFloat(min(1, sample.midi / midiMax)) * midiHeight
                                let bar = CGRect(x:left, y:midiBottom-height, width:width, height:height)
                                context.fill(Path(bar), with:.color(active))
                            }
                            for event in events where event.time>=start && event.time<=end {
                                let px=x(event.time)
                                if event.domain=="Audio" && event.kind=="Overload" {
                                    var p=Path();p.move(to:CGPoint(x:px,y:2*h-4));p.addLine(to:CGPoint(x:px,y:h+7))
                                    context.stroke(p,with:.color(primary),lineWidth:1.3)
                                }
                                if event.domain=="USB" {
                                    let y=3.5*h
                                    var p=Path();p.move(to:CGPoint(x:px,y:y-4));p.addLine(to:CGPoint(x:px+4,y:y));p.addLine(to:CGPoint(x:px,y:y+4));p.addLine(to:CGPoint(x:px-4,y:y));p.closeSubpath()
                                    context.fill(p,with:.color(event.warning ? primary : idle))
                                }
                            }
                            if let hover = hover {
                                let px=hover*size.width
                                var cursor=Path();cursor.move(to:CGPoint(x:px,y:0));cursor.addLine(to:CGPoint(x:px,y:size.height))
                                context.stroke(cursor,with:.color(primary.opacity(0.7)),style:StrokeStyle(lineWidth:1,dash:[3,3]))
                            }
                        }
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let p): hover = max(0,min(1,p.x/max(1,geo.size.width)))
                            case .ended: hover=nil
                            }
                        }
                    }.frame(height:chartHeight)
                    HStack {
                        Text(duration(start));Spacer()
                        if let s=selected { Text(duration(s.time)).foregroundStyle(primary);Spacer() }
                        Text(duration(end))
                    }.font(plex(10)).foregroundStyle(idle).monospacedDigit()
                }
            }
        }
    }
}

struct Dashboard: View {
    @StateObject private var model = MonitorModel()
    @State private var selected: Domain? = .audio
    @AppStorage("signal.detailsOpen") private var detailsOpen = true
    @AppStorage("signal.timelineOpen") private var timelineOpen = false
    @AppStorage("signal.eventsOpen") private var showEvents = false
    @AppStorage("signal.detailsHeight") private var detailsHeight = 150.0
    @AppStorage("signal.timelineHeight") private var timelineHeight = 128.0
    @State private var dragStart: Double? = nil
    private func sectionHeader(_ title: String, open: Binding<Bool>) -> some View {
        Button { open.wrappedValue.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size: 9))
                Text(title).font(plex(12))
                Spacer()
            }.foregroundStyle(active).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    @State private var handleHovered = false
    private func resizeHandle(_ height: Binding<Double>, limits: ClosedRange<Double>) -> some View {
        Rectangle().fill(Color.clear).frame(height: 18)
            .overlay(Capsule().fill(handleHovered || dragStart != nil ? active : faint)
                .frame(width: 36, height: 3))
            .contentShape(Rectangle())
            .onHover { inside in
                handleHovered = inside
                if inside || dragStart != nil { NSCursor.resizeUpDown.set() }
                else { NSCursor.arrow.set() }
            }
            .onDisappear { handleHovered = false; NSCursor.arrow.set() }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if dragStart == nil { dragStart = height.wrappedValue }
                    NSCursor.resizeUpDown.set()
                    height.wrappedValue = min(limits.upperBound, max(limits.lowerBound, (dragStart ?? height.wrappedValue) + Double(value.translation.height)))
                }
                .onEnded { _ in
                    dragStart = nil
                    if handleHovered { NSCursor.resizeUpDown.set() }
                    else { NSCursor.arrow.set() }
                })
            .help("Drag to resize this section")
    }
    private func card(_ domain:Domain) -> MetricCard {
        let s=model.current
        let recent=Array(model.history.suffix(60))
        var value="—", sub="Waiting for data", series:[Double?]=[]
        switch domain {
        case .system:
            if let s=s { value=s.system.cpu.map{number($0,1)+"% CPU"} ?? "—";sub=s.system.pressure=="Unknown" ? "Pressure not reported" : "Memory "+s.system.pressure.lowercased() }
            series=recent.map(\.cpu)
        case .audio:
            if let s=s {
                let count=s.audio.reduce(0){$0+$1.overloads}
                let listeners=s.audio.filter{$0.connected && $0.listener}.count
                value=s.audioStatus != 0 ? "Unavailable" : listeners==0 && count==0 ? "— overloads" : "\(count) overloads"
                sub="\(s.audio.filter(\.connected).count) devices · \(s.audio.filter(\.isActive).count) running"
            }
            series=recent.map{Double($0.audio)}
        case .midi:
            if let s=s {
                value=s.midiStatus != 0 ? "Unavailable" : number(s.midi.reduce(0){$0+$1.rate})+" msg/s"
                sub="\(s.midi.filter(\.connected).count) sources · \(s.midi.filter{$0.bpm != nil}.count) clocks"
            }
            series=recent.map(\.midi)
        case .usb:
            if let s=s {
                value=s.usbStatus != 0 ? "Unavailable" : "\(s.usb.reduce(0){$0+$1.events}) events"
                sub="\(s.usb.filter{$0.connected && !$0.hub}.count) devices · \(s.usb.filter{$0.connected && $0.hub}.count) hubs"
            }
            series=recent.map{Double($0.usb)}
        }
        return MetricCard(domain:domain,value:value,sub:sub,selected:selected==domain,series:series,
                          discrete:domain == .audio || domain == .usb) {
            if selected == domain && detailsOpen { detailsOpen = false }
            else { selected = domain; detailsOpen = true }
        }
    }
    private var logPane: some View {
        VStack(alignment:.leading,spacing:0) {
            Button { showEvents.toggle() } label: {
                HStack(spacing:8) {
                    Image(systemName:showEvents ? "chevron.down" : "chevron.right").font(.system(size:10))
                    Text("EVENT LOG").font(plex(12)).tracking(1.2)
                    Text("\(model.current?.events.count ?? 0)").font(plex(11)).foregroundStyle(idle)
                    Spacer()
                }.foregroundStyle(active).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(10)
            if showEvents {
                ScrollViewReader { proxy in
                    ScrollView {
                      VStack(alignment:.leading,spacing:9) {
                        ForEach(Array((model.current?.events ?? []).reversed())) { e in
                            HStack(alignment:.top,spacing:16) {
                                Text(duration(e.time)).frame(width:72,alignment:.leading).foregroundStyle(idle)
                                Text(e.domain).frame(width:62,alignment:.leading).foregroundStyle(active)
                                VStack(alignment:.leading,spacing:2) {
                                    Text(e.device+" · "+e.kind).foregroundStyle(e.warning ? primary : active)
                                    Text(e.detail).foregroundStyle(idle)
                                }
                                Spacer()
                            }.font(plex(12)).monospacedDigit().id(e.id)
                        }
                      }
                    }
                    .onAppear {
                        if let id = model.current?.events.last?.id { proxy.scrollTo(id, anchor: .top) }
                    }
                    .onChange(of: model.current?.events.last?.id) { id in
                        if let id = id { proxy.scrollTo(id, anchor: .top) }
                    }
                }.frame(maxHeight:.infinity)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(bg)
    }
    private var detailPane: some View {
        VStack(alignment:.leading,spacing:0) {
            if let selected=selected {
                ScrollView([.horizontal,.vertical]) {
                    Details(domain:selected,snapshot:model.current,history:model.history)
                        .environment(\.sectionOpen, $detailsOpen)
                        .padding(.horizontal,12)
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(bg)
    }
    private var timelinePane: some View {
        VStack(alignment:.leading,spacing:0) {
            sectionHeader("SESSION TIMELINE", open:$timelineOpen).padding(10)
            if timelineOpen {
                GeometryReader { geo in
                    Timeline(chartHeight:max(72,geo.size.height-42),history:model.history,events:model.current?.events ?? [])
                        .padding(.horizontal,12)
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(bg)
    }
    var body: some View {
        VStack(spacing:0) {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:8) { ForEach(Domain.allCases,id:\.self) { domain in card(domain).frame(minWidth:145) } }
                LazyVGrid(columns:[GridItem(.flexible(),spacing:8),GridItem(.flexible(),spacing:8)],spacing:8) {
                    ForEach(Domain.allCases,id:\.self) { domain in card(domain) }
                }
            }.padding(12)
            if let e=model.error { Text(e).font(plex(12)).foregroundStyle(primary) }
            NativePanes(top:AnyView(detailPane),middle:AnyView(timelinePane),bottom:AnyView(logPane))
        }
        .frame(minWidth:360,minHeight:240)
        .background(bg)
        .preferredColorScheme(.dark)
        .toolbar {
            ToolbarItem(placement:.navigation) {
                Text("SIGNAL").font(plex(15)).tracking(2)
            }
            ToolbarItem(placement:.automatic) {
                Text(model.current == nil ? "Starting" : "Monitoring  "+duration(model.current?.time ?? 0))
                    .font(plex(12)).monospacedDigit().foregroundStyle(active)
            }
            ToolbarItem(placement:.primaryAction) {
                Button("Capture incident") { model.capture() }.disabled(model.current == nil)
            }
        }
        .onAppear { model.start() }
    }
}

// AppKit owns divider tracking, cursor regions and persisted pane positions.
struct NativePanes: NSViewRepresentable {
    let top: AnyView, middle: AnyView, bottom: AnyView
    final class Coordinator {
        let split = NSSplitView()
        let hosts = [NSHostingView(rootView:AnyView(EmptyView())),
                     NSHostingView(rootView:AnyView(EmptyView())),
                     NSHostingView(rootView:AnyView(EmptyView()))]
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context:Context) -> NSSplitView {
        let c=context.coordinator
        c.split.isVertical=false
        c.split.dividerStyle = .thin
        c.split.autosaveName = "SIGNAL.NativePanes"
        let views=[top,middle,bottom]
        let heights:[CGFloat]=[150,160,120]
        for i in 0..<3 {
            c.hosts[i].rootView=views[i]
            c.hosts[i].setFrameSize(NSSize(width:600,height:heights[i]))
            c.hosts[i].setContentHuggingPriority(.defaultLow,for:.vertical)
            c.hosts[i].setContentCompressionResistancePriority(.defaultLow,for:.vertical)
            c.split.addArrangedSubview(c.hosts[i])
        }
        return c.split
    }
    func updateNSView(_ view:NSSplitView,context:Context) {
        let c=context.coordinator
        c.hosts[0].rootView=top
        c.hosts[1].rootView=middle
        c.hosts[2].rootView=bottom
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { SignalStop() }
}
@main struct SIGNALApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        WindowGroup("SIGNAL") {
            Dashboard().background(bg)
        }
        .defaultSize(width:800,height:560)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing:.newItem) {} }
    }
}
