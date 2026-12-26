import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CoreText

private let bg = Color(white: 0.067)
private let panel = Color(white: 0.09)
private let primary = Color(white: 0.92)
private let active = Color(white: 0.75)
private let idle = Color(white: 0.50)
private let faint = Color(white: 0.30)
private let grid = Color(white: 0.15)

private func plex(_ size: CGFloat) -> Font {
    if NSFont(name:"IBMPlexMono",size:size) != nil { return .custom("IBMPlexMono",size:size) }
    return .system(size:size,design:.monospaced)
}
private let appVersion = (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String) ?? "—"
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
    let bcdUSB: Int?, disconnects: Int?, portKey: String?
    let observedSince: Double?, removedAt: Double?, observedSeconds: Double?, disconnectsPerHour: Double?
    var specification: String {
        guard let n = bcdUSB, n > 0, n <= 65535 else { return "—" }
        let digits = [12,8,4,0].map { (n >> $0) & 15 }
        guard digits.allSatisfy({ $0 < 10 }) else { return "—" }
        let suffix = digits[3] == 0 ? "" : String(digits[3])
        return "\(digits[0]*10 + digits[1]).\(digits[2])\(suffix)"
    }
    var identifiers: String {
        guard let v = vendor, let p = product else { return "—" }
        return String(format:"%04X:%04X",Int32(v & 65535),Int32(p & 65535))
    }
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
        let record = Incident(version: appVersion, captured: Date(), sessionStarted: sessionStart,
                              historyCapacity: capacity, eventCapacity: 5000, snapshot: s, samples: recent,
                              limitations: ["Passive monitoring only; no audio is opened or recorded.",
                                            "Overload notifications are driver-dependent; accepted registration does not prove delivery.",
                                            "USB connection events do not measure packet loss or electrical faults.",
                                            "USB disconnects are session totals per portKey repeated on each registry instance. Hourly rates use session time. Duration is observed time per connection.",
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

private enum LayoutMode: String, CaseIterable {
    case monitor, compact, full
    static func forWidth(_ width: CGFloat) -> Self {
        width < 460 ? .monitor : width < 750 ? .compact : .full
    }
    var size: NSSize {
        switch self {
        case .monitor: return NSSize(width:210,height:394)
        case .compact: return NSSize(width:590,height:425)
        case .full: return NSSize(width:890,height:555)
        }
    }
    var symbol: String {
        switch self {
        case .monitor: return "rectangle.portrait"
        case .compact: return "sidebar.left"
        case .full: return "arrow.up.left.and.arrow.down.right"
        }
    }
}

private struct MetricCard: View {
    let domain: Domain, value: String, sub: String, selected: Bool
    let mode: LayoutMode
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        let key = String((Domain.allCases.firstIndex(of:domain) ?? 0)+1)
        let highlighted = selected && mode != .monitor
        Button(action:action) {
            HStack(spacing:0) {
                Rectangle().fill(highlighted ? primary : Color.clear).frame(width:2)
                if mode == .compact {
                    Image(systemName:domain.icon).font(.system(size:16))
                        .frame(maxWidth:.infinity)
                } else {
                    VStack(alignment:.leading,spacing:4) {
                        Label(domain.rawValue.uppercased(),systemImage:domain.icon)
                            .font(plex(11).bold()).foregroundStyle(active)
                        Text(value).font(plex(16)).lineLimit(1).minimumScaleFactor(0.72)
                        Text(sub).font(plex(10)).foregroundStyle(idle).lineLimit(1).minimumScaleFactor(0.8)
                    }.padding(.horizontal,10).frame(maxWidth:.infinity,alignment:.leading)
                }
            }.frame(height:mode == .compact ? 44 : 75)
                .foregroundStyle(highlighted || hover ? primary : active)
                .background(highlighted ? grid : hover ? faint.opacity(0.25) : Color.clear)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
            .keyboardShortcut(KeyEquivalent(Character(key)),modifiers:[])
            .accessibilityLabel(Text(domain.rawValue + ", " + value))
            .help(domain.rawValue + " · " + value + " · " + sub)
            .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

struct ColumnCell: View {
    let value: String, width: CGFloat?, tint: Color
    var body: some View {
        Text(value).font(plex(12)).monospacedDigit().foregroundStyle(value == "—" ? faint : tint)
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
            Group {
                if icon == "pedal" {
                    RoundedRectangle(cornerRadius:2).stroke(tint,lineWidth:1)
                        .frame(width:17,height:12).overlay(
                            HStack(spacing:2) { ForEach(0..<3) { _ in Circle().fill(tint).frame(width:2,height:2) } }
                            .padding(.top,5))
                } else { Image(systemName: icon).font(.system(size: 13)) }
            }.frame(width:18)
            Text(name).font(plex(12)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }.foregroundStyle(tint).frame(maxWidth: .infinity, alignment: .leading).help(name)
    }
}

struct Details: View {
    var narrow = false
    @AppStorage("signal.hideIdle") private var hideIdle = false
    private func sourceIcon(_ name:String) -> String {
        let n = name.lowercased()
        if n.contains("stomp") { return "pedal" }
        if n.contains("din") { return "circle.grid.2x2" }
        if n.contains("daw") || n.contains("mcu") { return "slider.horizontal.3" }
        return "pianokeys"
    }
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
        let all = snapshot?.usb ?? []
        var devices: [USBReading] = Dictionary(grouping:all, by:{ $0.portKey ?? $0.id }).values.compactMap { group in
            group.max { a,b in
                if a.connected != b.connected { return b.connected }
                return (a.removedAt ?? a.observedSince ?? 0) < (b.removedAt ?? b.observedSince ?? 0)
            }
        }
        // Dictionary iteration order can change on every sample. Sort once
        // before traversal so identically named hubs keep their subtrees.
        devices.sort { a, b in
            if a.name != b.name { return a.name < b.name }
            let left = a.portKey ?? a.id
            let right = b.portKey ?? b.id
            return left == right ? a.id < b.id : left < right
        }
        let ids = Set(devices.map(\.id))
        var seen = Set<String>(), result: [USBRow] = []
        func visit(_ r: USBReading, depth: Int) {
            guard seen.insert(r.id).inserted else { return }
            result.append(USBRow(device: r, depth: min(depth, 5)))
            for child in devices.filter({ $0.parent == r.id }) {
                visit(child, depth: depth + 1)
            }
        }
        for r in devices.filter({ !ids.contains($0.parent) }) { visit(r, depth: 0) }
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
                    ForEach(expanded ? audioRows.filter { !hideIdle || $0.isActive || $0.overloads > 0 } : []) { r in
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
                        TableHeader(columns: narrow
                            ? [("MIDI source",nil),("Msg/s",48),("BPM",56),("Jitter",78)]
                            : [("MIDI source",nil),("Msg/s",48),("BPM",56),("Jitter",78),("State",95)])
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
                    ForEach(expanded ? midiRows.filter { !hiddenIDs.contains($0.id) && (!hideIdle || recentlyActive($0.id)) } : []) { r in
                        let tint = r.connected && r.subscribed && recentlyActive(r.id) ? active : idle
                        HStack(spacing:15) {
                            DeviceName(name:r.name,icon:sourceIcon(r.name),tint:tint)
                            ColumnCell(value:r.connected && r.subscribed ? number(r.rate) : "—",width:48,tint:tint)
                            ColumnCell(value:number(r.bpm,2),width:56,tint:tint)
                            ColumnCell(value:r.jitter == nil ? "—" : number(r.jitter,3)+" ms",width:78,tint:tint)
                            if !narrow {
                                ColumnCell(value:!r.connected ? "Removed" : !r.subscribed ? "Unavailable" : r.rate > 0 ? "Receiving" : "Idle",width:95,tint:tint)
                            }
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
                    TableHeader(columns:[("USB topology",nil),("Speed",91),("USB",40),("VID:PID",83),("Removals",72),("Per hr",59),("Duration",79),("State",84)])
                    ForEach(expanded ? usbRows : []) { entry in
                        let r = entry.device
                        let tint = r.connected ? active : idle
                        HStack(spacing:15) {
                            DeviceName(name:r.name,icon:r.hub ? "point.3.connected.trianglepath.dotted" : "cable.connector",tint:tint,depth:entry.depth)
                            ColumnCell(value:r.speedLabel,width:91,tint:tint)
                            ColumnCell(value:r.specification,width:40,tint:tint)
                            ColumnCell(value:r.identifiers,width:83,tint:tint)
                            ColumnCell(value:s.usbStatus == 0 ? (r.disconnects.map(String.init) ?? "—") : "—",width:72,tint:(r.disconnects ?? 0) > 0 ? primary : tint)
                            ColumnCell(value:number(r.disconnectsPerHour,1),width:59,tint:tint)
                            ColumnCell(value:r.observedSeconds.map(duration) ?? "—",width:79,tint:tint)
                            ColumnCell(value:r.connected ? "Connected" : "Removed",width:84,tint:tint)
                        }.frame(height:28)
                        .help("Registry events for this connection: \(r.events). Last event: \(r.lastEvent.map(duration) ?? "—"). Removals count registry disconnects of this model at this port. Hourly rate uses session time after 60 seconds. Duration starts at connection or monitoring start.")
                    }
                    if s.usbStatus != 0 {
                        Text("USB notifications unavailable (\(s.usbStatus)).")
                            .font(plex(11)).foregroundStyle(active).padding(.top,4)
                    }
                }
            } else {
                Text("Waiting for observations").font(plex(13)).foregroundStyle(idle)
            }
        }.padding(.vertical, 7).frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct Timeline: View {
    var chartHeight: CGFloat = 128
    let history: [Sample], events: [DiagnosticEvent]
    @Binding var open: Bool
    init(chartHeight:CGFloat, history:[Sample], events:[DiagnosticEvent], open:Binding<Bool>) {
        self.chartHeight = chartHeight
        self.history = history
        self.events = events
        self._open = open
    }
    @State private var span = 60
    @State private var hover: CGFloat?
    private var latest: Double { history.last?.time ?? 0 }
    private var window: Double { span == 0 ? max(1, latest - (history.first?.time ?? 0)) : Double(span) }
    private var start: Double { max(0, latest - window) }
    private var end: Double { max(latest, start + 1) }
    private var visible: [Sample] { let cutoff = start; return history.filter { $0.time >= cutoff } }
    private var selected: Sample? {
        guard let hover = hover else { return nil }
        let target = start + Double(hover) * (end - start)
        return visible.min { abs($0.time-target) < abs($1.time-target) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Button { open.toggle() } label: {
                    Text("▼ SESSION TIMELINE").font(plex(12).bold()).foregroundStyle(primary)
                }.buttonStyle(.plain)
                Spacer()
                ForEach([60,300,600,0], id:\.self) { choice in
                    Button(choice == 0 ? "Session" : "\(choice/60)m") { span = choice }
                        .buttonStyle(.plain).font(plex(12)).foregroundStyle(span == choice ? primary : idle)
                        .padding(.horizontal,4).padding(.vertical,2)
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
                        VStack(alignment:.leading,spacing:1) {
                            Text(["CPU","Audio","MIDI","USB"][index]).font(plex(13)).foregroundStyle(active)
                            if chartHeight >= 120 { Text(values[index]).font(plex(11)).foregroundStyle(idle).monospacedDigit() }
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
                            let samples = visible
                            let midiMax = max(1,samples.map(\.midi).max() ?? 1)
                            // Plot timestamps directly. Empty display bins are not missing observations.
                            for lane in [0, 2] {
                                var trace = Path()
                                var lastTime: Double?
                                let base = CGFloat(lane + 1) * h - 3
                                let scale: Double = lane == 0 ? 100 : midiMax
                                for sample in samples {
                                    let reading: Double? = lane == 0 ? sample.cpu : sample.midi
                                    guard let value = reading, value.isFinite else {
                                        lastTime = nil
                                        continue
                                    }
                                    let height = CGFloat(min(1, max(0, value / scale))) * max(0, h - 6)
                                    let point = CGPoint(x: x(sample.time), y: base - height)
                                    if let t = lastTime, sample.time - t <= 2.5 {
                                        trace.addLine(to: point)
                                    } else {
                                        trace.move(to: point)
                                        context.fill(Path(ellipseIn: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)), with: .color(active))
                                    }
                                    lastTime = sample.time
                                }
                                context.stroke(trace, with: .color(active), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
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
    @AppStorage("signal.selectedDomain") private var selected = Domain.midi
    @AppStorage("signal.detailsOpen") private var detailsOpen = true
    @AppStorage("signal.timelineOpen") private var timelineOpen = true
    @AppStorage("signal.eventsOpen") private var showEvents = true
    @AppStorage("signal.hideIdle") private var hideIdle = false
    @AppStorage("signal.compactLog") private var compactLog = false
    private func card(_ domain:Domain, mode: LayoutMode) -> MetricCard {
        let s=model.current

        var value="—", sub="Waiting for data"
        switch domain {
        case .system:
            if let s=s { value=s.system.cpu.map{number($0,1)+"% CPU"} ?? "—";sub=s.system.pressure=="Unknown" ? "Pressure not reported" : "Memory "+s.system.pressure.lowercased() }

        case .audio:
            if let s=s {
                let count=s.audio.reduce(0){$0+$1.overloads}
                let listeners=s.audio.filter{$0.connected && $0.listener}.count
                value=s.audioStatus != 0 ? "Unavailable" : listeners==0 && count==0 ? "— overloads" : "\(count) overloads"
                sub="\(s.audio.filter(\.connected).count) devices · \(s.audio.filter(\.isActive).count) running"
            }

        case .midi:
            if let s=s {
                value=s.midiStatus != 0 ? "Unavailable" : number(s.midi.reduce(0){$0+$1.rate})+" msg/s"
                sub="\(s.midi.filter(\.connected).count) sources · \(s.midi.filter{$0.bpm != nil}.count) clocks"
            }

        case .usb:
            if let s=s {
                value=s.usbStatus != 0 ? "Unavailable" : "\(s.usb.reduce(0){$0+$1.events}) events"
                sub="\(s.usb.filter{$0.connected && !$0.hub}.count) devices · \(s.usb.filter{$0.connected && $0.hub}.count) hubs"
            }

        }
        return MetricCard(domain:domain,value:value,sub:sub,selected:selected==domain,mode:mode) {
            if mode == .monitor { selected = domain; detailsOpen = true; resize(to:.compact); return }
            if selected == domain && detailsOpen { detailsOpen = false }
            else { selected = domain; detailsOpen = true }
        }
    }
    private func logPane(_ showEvents: Binding<Bool>) -> some View {
        let visible = showEvents.wrappedValue
        return VStack(alignment:.leading,spacing:0) {
            Button { showEvents.wrappedValue.toggle() } label: {
                HStack(spacing:8) {
                    Image(systemName:visible ? "chevron.down" : "chevron.right").font(.system(size:10))
                    Text("EVENT LOG").font(plex(12).bold())
                    Text("\(model.current?.events.count ?? 0)").font(plex(11)).foregroundStyle(idle)
                    Spacer()
                }.foregroundStyle(active).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(10)
            if visible {
                ScrollViewReader { proxy in
                    ScrollView {
                      LazyVStack(alignment:.leading,spacing:6) {
                        ForEach(Array((model.current?.events ?? []).reversed())) { e in
                            HStack(alignment:.top,spacing:16) {
                                Text(duration(e.time)).frame(width:72,alignment:.leading).foregroundStyle(idle)
                                Text(e.domain).frame(width:62,alignment:.leading).foregroundStyle(active)
                                VStack(alignment:.leading,spacing:2) {
                                    Text(e.device+" · "+e.kind).foregroundStyle(e.warning ? primary : active)
                                    Text(e.detail).foregroundStyle(idle).lineLimit(2)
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
                }.frame(maxHeight:.infinity).padding(.horizontal,10)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(bg)
    }
    private var detailPane: some View {
        GeometryReader { geo in
            ScrollView([.horizontal,.vertical]) {
                Details(narrow:geo.size.width < 580,domain:selected,snapshot:model.current,history:model.history)
                    .environment(\.sectionOpen, $detailsOpen)
                    .frame(width:max(geo.size.width-24,detailsOpen ? (selected == .midi ? 380 : selected == .usb ? 856 : 740) : 320),alignment:.leading)
                    .padding(.horizontal,12)
                    .frame(minHeight: geo.size.height, alignment: .topLeading)
            }.id(selected.rawValue + String(detailsOpen))
        }.background(bg)
    }
    @ViewBuilder private var timelinePane: some View {
        if timelineOpen {
            GeometryReader { geo in
                Timeline(chartHeight:max(76,geo.size.height-56),history:model.history,
                         events:model.current?.events ?? [],open:$timelineOpen)
                    .padding(.horizontal,10).padding(.top,5)
            }.background(bg)
        } else {
            Button("▶ SESSION TIMELINE") { timelineOpen=true }
                .buttonStyle(.plain).font(plex(12).bold()).foregroundStyle(primary)
                .padding(.horizontal,10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading).background(bg)
        }
    }
    private func shortcut(_ key:String,_ title:String,_ action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(spacing:5) {
                Text(key).font(plex(12).bold()).padding(.horizontal,4).foregroundStyle(bg).background(primary)
                Text(title).lineLimit(1)
            }
        }.buttonStyle(.plain).keyboardShortcut(KeyEquivalent(Character(key.lowercased())),modifiers:[])
    }
    private func resize(to mode: LayoutMode) {
        guard let window = NSApp.mainWindow, !window.styleMask.contains(.fullScreen) else { return }
        var frame = window.frameRect(forContentRect:NSRect(origin:.zero,size:mode.size))
        frame.origin = NSPoint(x:window.frame.minX,y:window.frame.maxY-frame.height)
        if let screen = window.screen {
            let area = screen.visibleFrame
            frame.origin.x = max(area.minX,min(area.maxX-frame.width,frame.minX))
            frame.origin.y = max(area.minY,min(area.maxY-frame.height,frame.minY))
        }
        window.setFrame(frame,display:true)
    }

    private func layoutButtons(_ mode: LayoutMode) -> some View {
        HStack(spacing:2) {
            ForEach(LayoutMode.allCases,id:\.self) { choice in
                Button { resize(to:choice) } label: {
                    Image(systemName:choice.symbol).frame(width:26,height:24)
                        .foregroundStyle(choice == mode ? primary : idle)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help(choice.rawValue.capitalized + " view")
            }
        }
    }

    private var capture: some View {
        Button("[C] Capture") { model.capture() }.buttonStyle(.plain)
            .keyboardShortcut("c",modifiers:[]).disabled(model.current == nil)
    }

    private var live: some View {
        Text(model.current == nil ? "STARTING" : "● LIVE " + duration(model.current?.time ?? 0))
            .monospacedDigit()
    }

    private func sidebar(_ mode: LayoutMode) -> some View {
        VStack(spacing:2) {
            ForEach(Domain.allCases,id:\.self) { domain in
                card(domain,mode:mode)
            }
        }.padding(.vertical,4)
    }

    private func workspace(_ mode: LayoutMode) -> some View {
        let log = mode == .compact ? $compactLog : $showEvents
        return VStack(spacing:0) {
            HStack(spacing:10) {
                Text("SIGNAL").font(plex(15).bold())
                Text("v\(appVersion)").foregroundStyle(active)
                layoutButtons(mode)
                Spacer()
                live
                capture
            }.padding(.horizontal,10).frame(height:34)
            Divider()
            HStack(spacing:0) {
                ScrollView(.vertical,showsIndicators:false) {
                    sidebar(mode)
                }.frame(width:mode == .compact ? 42 : 162).background(panel)
                Divider()
                NativePanes(top:AnyView(detailPane),middle:AnyView(timelinePane),
                            bottom:AnyView(logPane(log)),expanded:[detailsOpen,timelineOpen,log.wrappedValue])
            }
            HStack(spacing:8) {
                Text("1–4 View").foregroundStyle(active)
                Spacer()
                shortcut("H",hideIdle ? "Show idle" : "Hide idle") { hideIdle.toggle() }
                Spacer()
                shortcut("T","Timeline") { timelineOpen.toggle() }
                Spacer()
                shortcut("E","Events") { log.wrappedValue.toggle() }
                Spacer()
                shortcut("Q","Quit") { NSApp.terminate(nil) }
            }.font(plex(11)).padding(.horizontal,9).frame(height:26).background(grid)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let mode = LayoutMode.forWidth(geo.size.width)
            VStack(spacing:0) {
                if let message = model.error ?? model.exportStatus {
                    Text(message).font(plex(11)).lineLimit(1).help(message)
                }
                if mode == .monitor {
                    HStack {
                        Text("SIGNAL").font(plex(14).bold())
                        Text("v\(appVersion)").foregroundStyle(active)
                        Spacer()
                        layoutButtons(mode)
                    }.padding(.horizontal,8).frame(height:32)
                    Divider()
                    ScrollView { sidebar(mode) }
                    Divider()
                    HStack { live; Spacer(); capture }.font(plex(10)).padding(8)
                } else {
                    workspace(mode)
                }
            }.font(plex(12)).foregroundStyle(primary).background(bg)
        }.frame(minWidth:190,minHeight:370)
        .preferredColorScheme(.dark)
        .onAppear { model.start() }
        .background(WindowRegistration())
    }
}

private struct WindowRegistration: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            _ = view.window?.setFrameUsingName("SIGNAL.SidebarWindow")
            _ = view.window?.setFrameAutosaveName("SIGNAL.SidebarWindow")
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

// Keep native divider tracking and independently hosted scroll views.
@MainActor struct NativePanes: NSViewRepresentable {
    let top: AnyView, middle: AnyView, bottom: AnyView
    let expanded: [Bool]
    @MainActor final class Coordinator: NSObject, NSSplitViewDelegate {
        let hosts = (0..<3).map { _ in NSHostingView(rootView:AnyView(EmptyView())) }
        var states = [true,true,true]
        var preferred: [CGFloat] = [160,180,120]
        var adjusting = false
        let minima: [CGFloat] = [72,134,76]
        let header: CGFloat = 36
        override init() {
            super.init()
            for i in 0..<3 {
                let v = UserDefaults.standard.double(forKey:"signal.terminalPane.\(i)")
                if v >= Double(minima[i]) { preferred[i] = CGFloat(v) }
            }
        }
        func layout(_ split:NSSplitView) {
            guard !adjusting, split.bounds.height > 0 else { return }
            adjusting = true
            defer { adjusting = false }
            let room = split.bounds.height - 2 * split.dividerThickness
            let last = states.lastIndex(of:true) ?? 2
            var sizes = states.indices.map { states[$0] ? minima[$0] : header }
            var extra = max(0,room - sizes.reduce(0,+))
            for i in 0..<last where states[i] {
                let add = min(extra,max(0,preferred[i]-sizes[i]))
                sizes[i] += add
                extra -= add
            }
            sizes[last] += extra
            var y: CGFloat = 0
            for i in 0..<3 {
                hosts[i].frame = NSRect(x:0,y:y,width:split.bounds.width,height:sizes[i])
                y += sizes[i] + split.dividerThickness
            }
        }
        func splitView(_ splitView:NSSplitView,resizeSubviewsWithOldSize oldSize:NSSize) {
            guard splitView.arrangedSubviews.count == 3 else { return }
            layout(splitView)
        }
        func splitView(_ splitView:NSSplitView,constrainMinCoordinate position:CGFloat,ofSubviewAt i:Int) -> CGFloat {
            let a = hosts[i].frame
            if !states[i] || !states[i+1] { return a.maxY }
            return a.minY + minima[i]
        }
        func splitView(_ splitView:NSSplitView,constrainMaxCoordinate position:CGFloat,ofSubviewAt i:Int) -> CGFloat {
            if !states[i] || !states[i+1] { return hosts[i].frame.maxY }
            return hosts[i+1].frame.maxY - splitView.dividerThickness - minima[i+1]
        }
        func splitViewDidResizeSubviews(_ notification:Notification) {
            guard !adjusting, NSApp.currentEvent?.type == .leftMouseDragged,
                  let split = notification.object as? NSSplitView, split.window?.inLiveResize != true else { return }
            for i in 0..<3 where states[i] && hosts[i].frame.height >= minima[i] {
                preferred[i] = hosts[i].frame.height
                UserDefaults.standard.set(Double(preferred[i]),forKey:"signal.terminalPane.\(i)")
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context:Context) -> NSSplitView {
        let split = NSSplitView(frame:NSRect(x:0,y:0,width:800,height:420))
        split.isVertical = false
        split.dividerStyle = .thin
        let c = context.coordinator
        c.states = expanded
        for host in c.hosts {
            host.sizingOptions = []
            split.addArrangedSubview(host)
        }
        split.delegate = c
        c.layout(split)
        return split
    }
    func updateNSView(_ split:NSSplitView,context:Context) {
        let c=context.coordinator
        c.hosts[0].rootView=top
        c.hosts[1].rootView=middle
        c.hosts[2].rootView=bottom
        if c.states != expanded {
            c.states = expanded
            c.layout(split)
        }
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
        .defaultSize(width:590,height:425)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing:.newItem) {} }
    }
}
