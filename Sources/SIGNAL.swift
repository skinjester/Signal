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
    let overloadTimes: [Double]?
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
    let jitterP95: Double?, noteBins: [Int], ccBins: [Int]
    let clockSeen: Bool, clockStopped: Bool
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
                                            "MIDI jitter is rolling 10-second mean and P95 absolute timestamp interval deviation (up to 2048 intervals), not end-to-end latency. Note/CC bins are observed callback arrival counts.",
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
        case .compact: return NSSize(width:720,height:660)
        case .full: return NSSize(width:1200,height:540)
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
struct TableHeader: View {
    let columns: [(String, CGFloat?)]
    var firstAccessory: AnyView? = nil
    var body: some View {
        VStack(spacing:7) {
            HStack(spacing:12) {
                ForEach(columns.indices,id:\.self) { i in
                    HStack(spacing:5) {
                        Text(columns[i].0.uppercased()).font(plex(10)).foregroundStyle(idle).lineLimit(1)
                        if i==0,let accessory=firstAccessory { Spacer(minLength:0);accessory }
                    }.frame(width:columns[i].1,alignment:.leading)
                     .frame(maxWidth:columns[i].1 == nil ? .infinity : nil,alignment:.leading)
                }
            }
            Rectangle().fill(faint).frame(height:1)
        }
    }
}

private struct ActivityGraph: View {
    let bins: [Int]
    let histogram: Bool
    let scale: Int
    var body: some View {
        Canvas { ctx, size in
            let step=size.width/CGFloat(max(bins.count,1))
            let baseline=size.height-2
            var axis=Path();axis.move(to:CGPoint(x:0,y:baseline));axis.addLine(to:CGPoint(x:size.width,y:baseline))
            ctx.stroke(axis,with:.color(faint),style:StrokeStyle(lineWidth:0.7,dash:[1,3]))
            for (i,count) in bins.enumerated() where count>0 {
                let h=histogram ? max(2,(size.height-3)*CGFloat(min(count,scale))/CGFloat(max(scale,1))) : size.height-5
                let w=histogram ? max(1,step*0.75) : max(1,min(2,step))
                let rect=CGRect(x:CGFloat(i)*step,y:baseline-h,width:w,height:h)
                ctx.fill(Path(rect),with:.color(active))
            }
        }.frame(height:20)
        .accessibilityLabel(histogram ? "Control change activity, last ten seconds" : "Note event activity, last ten seconds")
        .help(histogram ? "Control change messages per 100 ms over the last 10 seconds. Shared scale: \(scale) messages per bin." : "Note on/off events in 100 ms bins over the last 10 seconds. Clock excluded.")
    }
}

private struct HistoryLine: View {
    let points: [(Double, Double?)]
    let end: Double
    var body: some View {
        Canvas { ctx, size in
            var path=Path(), previous:Double?=nil
            for (time,value) in points where time>=end-60 && time<=end {
                guard let v=value else { previous=nil;continue }
                let p=CGPoint(x:size.width*CGFloat((time-end+60)/60),y:size.height*(1-CGFloat(min(1,max(0,v)))))
                if let last=previous,time-last<=2.5 { path.addLine(to:p) } else { path.move(to:p) }
                previous=time
            }
            ctx.stroke(path,with:.color(active),lineWidth:1.3)
        }.frame(height:30).help("Last 60 seconds; fixed 0–100% scale")
    }
}

private struct OverloadHistory: View {
    let times: [Double], end: Double
    let available: Bool
    var body: some View {
        if available {
            Canvas { ctx, size in
                var line=Path();line.move(to:CGPoint(x:0,y:size.height/2));line.addLine(to:CGPoint(x:size.width,y:size.height/2))
                ctx.stroke(line,with:.color(faint),style:StrokeStyle(lineWidth:1,dash:[1,4]))
                for t in times where t>=end-60 && t<=end {
                    let x=size.width*CGFloat((t-end+60)/60)
                    var mark=Path();mark.move(to:CGPoint(x:x,y:2));mark.addLine(to:CGPoint(x:x,y:size.height-2))
                    ctx.stroke(mark,with:.color(primary),lineWidth:1.5)
                }
            }.frame(height:20)
                .help("Last 60 seconds of observed overload notifications; no marks means none reported.")
        } else { Text("—").foregroundStyle(faint).frame(maxWidth:.infinity,alignment:.leading) }
    }
}

private struct USBHistory: View {
    let records: [USBReading], end: Double
    var body: some View {
        Canvas { ctx, size in
            let intervals=records.compactMap { r -> (Double,Double)? in
                guard let start=r.observedSince else { return nil }
                return (start,r.removedAt ?? end)
            }.sorted { $0.0 < $1.0 }
            guard let first=intervals.first else { return }
            let start=max(end-60,first.0)
            func x(_ t:Double)->CGFloat { size.width*CGFloat((t-end+60)/60) }
            var base=Path();base.move(to:CGPoint(x:x(start),y:size.height-3));base.addLine(to:CGPoint(x:size.width,y:size.height-3))
            ctx.stroke(base,with:.color(faint),lineWidth:1)
            for (a,b) in intervals where b>=start && a<=end {
                var line=Path()
                let lo=max(a,start),hi=min(b,end)
                line.move(to:CGPoint(x:x(lo),y:3));line.addLine(to:CGPoint(x:x(hi),y:3))
                if a>=start && a>first.0 { line.move(to:CGPoint(x:x(lo),y:size.height-3));line.addLine(to:CGPoint(x:x(lo),y:3)) }
                if b<end { line.move(to:CGPoint(x:x(hi),y:3));line.addLine(to:CGPoint(x:x(hi),y:size.height-3)) }
                ctx.stroke(line,with:.color(active),lineWidth:1.3)
            }
        }.frame(height:20).help("Last 60 seconds: upper line connected, lower line removed; blank before first observation.")
    }
}

private struct JitterMeter: View {
    let average: Double, p95: Double
    private var state: String { p95<2 ? "STABLE" : p95<5 ? "VARIABLE" : "UNSTABLE" }
    var body: some View {
        VStack(alignment:.leading,spacing:3) {
            GeometryReader { geo in
                HStack(spacing:0) {
                    Text("TYPICAL").frame(width:geo.size.width*0.2,alignment:.leading)
                    Text("ELEVATED").frame(width:geo.size.width*0.3,alignment:.leading)
                    Text("HIGH")
                    Spacer(minLength:2)
                    Text(state).foregroundStyle(primary)
                }.font(plex(9)).foregroundStyle(idle).lineLimit(1)
            }.frame(height:12)
            GeometryReader { geo in
                let width=geo.size.width
                ZStack(alignment:.leading) {
                    RoundedRectangle(cornerRadius:2).fill(grid)
                    RoundedRectangle(cornerRadius:2).fill(primary).frame(width:width*CGFloat(min(10,max(0,average))/10))
                    Rectangle().fill(idle).frame(width:1).offset(x:width*0.2)
                    Rectangle().fill(idle).frame(width:1).offset(x:width*0.5)
                    Rectangle().fill(primary).frame(width:1.5,height:16).offset(x:min(width-1.5,width*CGFloat(min(10,max(0,p95))/10)))
                }
            }.frame(height:10)
            HStack { Text("AVG "+number(average,1)+" ms");Spacer();Text("P95 "+number(p95,1)+" ms") }
                .font(plex(10)).foregroundStyle(active).lineLimit(1)
        }.frame(minWidth:220)
            .help("Rolling ten-second timestamp interval deviation. Average fill; P95 tick. 0–2 ms typical, 2–5 elevated, 5–10+ high. Status is based on P95; source timing is not independently measured.")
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
    let width: CGFloat
    private var wide: Bool { width >= 990 }
    private var compact: Bool { width < 660 }
    @AppStorage("signal.hideIdle") private var hideIdle = false
    private func sourceIcon(_ name:String) -> String {
        let n = name.lowercased()
        if n.contains("stomp") { return "pedal" }
        if n.contains("din") { return "circle.grid.2x2" }
        if n.contains("daw") || n.contains("mcu") { return "slider.horizontal.3" }
        return "pianokeys"
    }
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
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
    private var midiRows: [MIDIReading] {
        (snapshot?.midi ?? []).sorted { a,b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
    struct USBRow: Identifiable {
        let device: USBReading, depth: Int
        var id: String { device.portKey ?? device.id }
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
    private var midiColumns: [(String,CGFloat?)] {
        if compact { return [("MIDI source · activity 10s",nil)] }
        var columns:[(String,CGFloat?)]=[("MIDI source",nil),("Msg/s",48),("Notes · 10s",wide ? 105:90),("CC · 10s",wide ? 105:90),("BPM",64)]
        if wide { columns.append(("Clock jitter",245)) }
        return columns
    }
    private var midiFilter: some View {
        Menu {
            ForEach(midiRows) { r in
                Toggle(r.name,isOn:Binding(get:{ !hiddenIDs.contains(r.id) },set:{setHidden(r.id,!$0)}))
            }
            if !hiddenIDs.isEmpty { Button("Show all sources") { hiddenJSON="[]" } }
        } label: { Image(systemName:"line.3.horizontal.decrease.circle") }
        .menuStyle(.borderlessButton).fixedSize().help("Show or hide MIDI sources")
    }
    private var ccScale: Int { max(10, midiRows.flatMap(\.ccBins).max() ?? 0) }
    private func midiName(_ r:MIDIReading) -> some View {
        DeviceName(name:r.name,icon:sourceIcon(r.name),tint:r.connected && r.subscribed ? active : idle)
            .frame(minWidth:150)
    }
    private func activity(_ r:MIDIReading,_ cc:Bool) -> some View {
        ActivityGraph(bins:r.connected && r.subscribed ? (cc ? r.ccBins : r.noteBins) : [],histogram:cc,scale:ccScale)
            .opacity(r.connected && r.subscribed ? 1 : 0.25)
    }
    @ViewBuilder private func jitter(_ r:MIDIReading) -> some View {
        if let average=r.jitter,let p95=r.jitterP95 {
            JitterMeter(average:average,p95:p95)
        } else {
            Text(r.clockSeen && r.connected && r.subscribed ? (r.clockStopped ? "CLOCK STOPPED" : "CLOCK IDLE / ACQUIRING") : "—")
                .font(plex(10)).foregroundStyle(idle)
        }
    }
    private func midiRow(_ r:MIDIReading) -> some View {
        let tint=r.connected && r.subscribed ? active : idle
        let rate=r.connected && r.subscribed ? number(r.rate) : "—"
        let hasClock=r.jitter != nil && r.jitterP95 != nil
        return VStack(alignment:.leading,spacing:7) {
            if compact {
                HStack(spacing:12) {
                    midiName(r)
                    Text(rate+" msg/s").font(plex(12)).foregroundStyle(tint)
                    if let bpm=r.bpm { Text(number(bpm,2)+" BPM").font(plex(12)).foregroundStyle(tint) }
                }
                HStack(spacing:14) {
                    VStack(alignment:.leading,spacing:3) { Text("NOTE EVENTS").font(plex(9)).foregroundStyle(idle);activity(r,false) }
                    VStack(alignment:.leading,spacing:3) { Text("CC EVENTS").font(plex(9)).foregroundStyle(idle);activity(r,true) }
                }.padding(.leading,27)
                if hasClock || r.clockSeen { jitter(r).padding(.leading,27) }
            } else {
                HStack(spacing:12) {
                    midiName(r)
                    ColumnCell(value:rate,width:48,tint:tint)
                    activity(r,false).frame(width:wide ? 105:90)
                    activity(r,true).frame(width:wide ? 105:90)
                    ColumnCell(value:number(r.bpm,2),width:64,tint:tint)
                    if wide { jitter(r).frame(width:245,alignment:.leading) }
                }
                if !wide && (hasClock || r.clockSeen) { jitter(r).frame(maxWidth:420).padding(.leading,27) }
            }
        }.padding(.vertical,5)
          .contextMenu { Button("Hide MIDI source") { setHidden(r.id,true) } }
          .help("Clock bytes: \(r.clocks). Unstamped: \(r.missingTimestamp). Coincident timestamps: \(r.coincident). \(r.connected ? (r.subscribed ? "Subscribed" : "Subscription unavailable") : "Removed").")
    }
    private func audioRow(_ r:AudioReading,_ end:Double) -> some View {
        let tint=r.connected ? active : idle
        let period=r.rate.flatMap { rate in r.buffer.map { 1000*Double($0)/max(rate,1) } }
        let rate=r.connected ? r.rate.map { number($0/1000,1)+" kHz" } ?? "—" : "—"
        let buffer=r.connected ? r.buffer.map(String.init) ?? "—" : "—"
        let count=r.listener || r.overloads>0 ? String(r.overloads) : "—"
        return VStack(alignment:.leading,spacing:5) {
            HStack(spacing:12) {
                DeviceName(name:r.name,icon:r.outputs == 0 ? "mic" : "hifispeaker",tint:tint)
                if width>=850 {
                    ColumnCell(value:rate,width:75,tint:tint)
                    ColumnCell(value:buffer,width:62,tint:tint)
                    ColumnCell(value:r.connected && period != nil ? number(period,2)+" ms" : "—",width:65,tint:tint)
                    ColumnCell(value:r.state,width:85,tint:tint)
                    ColumnCell(value:count,width:70,tint:tint)
                    OverloadHistory(times:r.overloadTimes ?? [],end:end,available:r.listener || r.overloads>0).frame(width:125)
                } else { ColumnCell(value:r.state,width:85,tint:tint) }
            }
            if width<850 {
                HStack(spacing:12) {
                    Text("RATE "+rate);Text("BUFFER "+buffer);Text("OVERLOADS "+count)
                    OverloadHistory(times:r.overloadTimes ?? [],end:end,available:r.listener || r.overloads>0)
                }.font(plex(10)).foregroundStyle(tint).padding(.leading,27)
            }
        }.padding(.vertical,7)
        .help("I/O: \(r.inputs.map(String.init) ?? "—") / \(r.outputs.map(String.init) ?? "—"). Buffer period: \(number(period,2)) ms. Output latency: \(r.latency.map(String.init) ?? "—") frames; safety offset: \(r.safety.map(String.init) ?? "—") frames. Overload listener: \(r.listener ? "accepted, delivery unverified" : "unavailable").")
    }
    private func usbRow(_ entry:USBRow,_ snapshot:Snapshot) -> some View {
        let r=entry.device,tint=r.connected ? active : idle
        let records=snapshot.usb.filter { ($0.portKey ?? $0.id) == (r.portKey ?? r.id) }
        let drops=snapshot.usbStatus == 0 ? r.disconnects.map(String.init) ?? "—" : "—"
        return VStack(alignment:.leading,spacing:5) {
            HStack(spacing:12) {
                DeviceName(name:r.name,icon:r.hub ? "point.3.connected.trianglepath.dotted" : "cable.connector",tint:tint,depth:entry.depth)
                ColumnCell(value:r.connected ? "Connected" : "Removed",width:76,tint:tint)
                if !compact {
                    USBHistory(records:records,end:snapshot.time).frame(width:width>=850 ? 180:100)
                    ColumnCell(value:drops,width:66,tint:tint)
                }
            }
            if compact {
                HStack(spacing:12) {
                    Text("REMOVALS "+drops).font(plex(10)).foregroundStyle(tint)
                    USBHistory(records:records,end:snapshot.time)
                }.padding(.leading,27)
            }
        }.padding(.vertical,6)
        .help("Speed: \(r.speedLabel); USB \(r.specification); VID:PID \(r.identifiers). Removals per hour: \(number(r.disconnectsPerHour,1)). Connection duration: \(r.observedSeconds.map(duration) ?? "—").")
    }
    private func systemRow(_ name:String,_ icon:String,_ value:String,_ points:[(Double,Double?)],_ end:Double) -> some View {
        HStack(spacing:12) {
            DeviceName(name:name,icon:icon,tint:active)
            Text(value).font(plex(15)).foregroundStyle(primary).frame(width:90,alignment:.leading)
            HistoryLine(points:points,end:end).frame(width:min(360,max(70,width*0.4)))
        }.padding(.vertical,7)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            if let s=snapshot {
                switch domain {
                case .system:
                    TableHeader(columns:[("Metric",nil),("Current",90),("History · 60s",min(360,max(70,width*0.4)))])
                    systemRow("CPU utilization","cpu",s.system.cpu.map{number($0,1)+"%"} ?? "—",history.suffix(65).map { ($0.time,$0.cpu.map{$0/100}) },s.time)
                    systemRow("Memory (estimate)","memorychip",s.system.memory.map{number($0,1)+" GiB"} ?? "—",history.suffix(65).map { ($0.time,$0.memory.map{$0/max(s.system.ram,1)}) },s.time)
                    VStack(alignment:.leading,spacing:8) {
                        Text("SYSTEM STATUS").font(plex(10)).foregroundStyle(idle)
                        Text("CPU peak       "+number(s.system.peak,1)+"%")
                        Text("RAM capacity   "+number(s.system.ram,0)+" GiB")
                        Text("Pressure       "+s.system.pressure)
                        Text("Thermal        "+s.system.thermal)
                        Text("SIGNAL CPU     "+number(s.system.ownCPU,1)+"% (one-core scale)")
                        Text("SIGNAL memory  "+number(s.system.ownMemory,0)+" MiB")
                    }.font(plex(12)).foregroundStyle(active).padding(.top,9)
                case .audio:
                    TableHeader(columns:width>=850 ? [("Audio device",nil),("Rate",75),("Buffer",62),("Period",65),("State",85),("Overloads",70),("History · 60s",125)] : [("Audio device",nil),("State",85)])
                    ForEach(audioRows.filter { !hideIdle || $0.isActive || $0.overloads>0 }) { audioRow($0,s.time) }
                    if s.audioStatus != 0 { Text("CoreAudio inventory unavailable (\(s.audioStatus)).").font(plex(11)).foregroundStyle(active) }
                case .midi:
                    TableHeader(columns:midiColumns,firstAccessory:AnyView(midiFilter))
                    ForEach(midiRows.filter { !hiddenIDs.contains($0.id) && (!hideIdle || recentlyActive($0.id)) }) { midiRow($0) }
                    if s.midiStatus != 0 { Text("CoreMIDI subscription unavailable (\(s.midiStatus)).").font(plex(11)).foregroundStyle(active) }
                case .usb:
                    TableHeader(columns:compact ? [("USB topology",nil),("State",76)] : [("USB topology",nil),("State",76),("History · 60s",width>=850 ? 180:100),("Removals",66)])
                    ForEach(usbRows) { usbRow($0,s) }
                    if s.usbStatus != 0 { Text("USB notifications unavailable (\(s.usbStatus)).").font(plex(11)).foregroundStyle(active) }
                }
            } else { Text("Waiting for observations").font(plex(13)).foregroundStyle(idle) }
        }.padding(.vertical,7).frame(maxWidth:.infinity,alignment:.topLeading)
    }
}

struct Dashboard: View {
    @StateObject private var model = MonitorModel()
    @AppStorage("signal.selectedDomain") private var selected = Domain.midi
    @AppStorage("signal.eventsOpen") private var showEvents = true
    @AppStorage("signal.hideIdle") private var hideIdle = false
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
            selected = domain
            if mode == .monitor { resize(to:.compact) }
        }
    }
    private var logEventColumnWidth: CGFloat {
        let font = NSFont(name:"IBMPlexMono",size:12) ?? NSFont.monospacedSystemFont(ofSize:12,weight:.regular)
        let titles = (model.current?.events ?? []).map { $0.device+" · "+$0.kind }
        // The monospace column follows the longest event title, without a fixed width.
        guard let longest = titles.max(by: { $0.count < $1.count }) else { return 0 }
        return ceil((longest as NSString).size(withAttributes:[.font:font]).width)
    }
    private func logPane(_ showEvents: Binding<Bool>) -> some View {
        let visible = showEvents.wrappedValue
        let eventColumnWidth = logEventColumnWidth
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
                                ViewThatFits(in:.horizontal) {
                                    // Prefer a single line; the detail column is aligned across entries.
                                    HStack(alignment:.top,spacing:16) {
                                        Text(e.device+" · "+e.kind)
                                            .foregroundStyle(e.warning ? primary : active)
                                            .fixedSize(horizontal:true,vertical:false)
                                            .frame(minWidth:eventColumnWidth,alignment:.leading)
                                        Text(e.detail)
                                            .foregroundStyle(idle)
                                            .fixedSize(horizontal:true,vertical:false)
                                    }
                                    // If alignment alone would force wrapping, still use the available width.
                                    HStack(alignment:.top,spacing:16) {
                                        Text(e.device+" · "+e.kind)
                                            .foregroundStyle(e.warning ? primary : active)
                                            .fixedSize(horizontal:true,vertical:false)
                                        Text(e.detail)
                                            .foregroundStyle(idle)
                                            .fixedSize(horizontal:true,vertical:false)
                                    }
                                    // Compact windows retain the familiar two-line entry.
                                    VStack(alignment:.leading,spacing:2) {
                                        Text(e.device+" · "+e.kind).foregroundStyle(e.warning ? primary : active)
                                        Text(e.detail).foregroundStyle(idle).lineLimit(2)
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading)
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
            ScrollView(.vertical) {
                Details(width:max(0,geo.size.width-24),domain:selected,snapshot:model.current,history:model.history)
                    .padding(.horizontal,12)
                    .frame(minHeight:geo.size.height,alignment:.topLeading)
            }.id(selected.rawValue)
        }.background(bg)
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

    private func workspaceContent(_ mode:LayoutMode) -> some View {
        HStack(spacing:0) {
            ScrollView(.vertical,showsIndicators:false) { sidebar(mode) }
                .frame(width:mode == .compact ? 42:162).background(panel)
            Divider()
            detailPane
        }
    }

    private func workspace(_ mode: LayoutMode) -> some View {
        let log = $showEvents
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
            if log.wrappedValue {
                VSplitView {
                    workspaceContent(mode).frame(minHeight:150,maxHeight:.infinity)
                    logPane(log).frame(minHeight:90,idealHeight:145,maxHeight:240)
                }
            } else {
                workspaceContent(mode)
                Divider()
                logPane(log).frame(height:36)
            }
            HStack(spacing:8) {
                Text("1–4 View").foregroundStyle(active)
                Spacer()
                shortcut("H",hideIdle ? "Show idle" : "Hide idle") { hideIdle.toggle() }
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
        .defaultSize(width:960,height:580)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing:.newItem) {} }
    }
}

