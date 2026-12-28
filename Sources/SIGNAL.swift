import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CoreText

private let tableColumnGap: CGFloat = 20

private func plex(_ size: CGFloat) -> Font {
    if NSFont(name:"IBMPlexMono",size:size) != nil { return .custom("IBMPlexMono",size:size) }
    return .system(size:size,design:.monospaced)
}
private func plexFont(_ size: CGFloat) -> NSFont {
    NSFont(name:"IBMPlexMono", size:size) ?? NSFont.monospacedSystemFont(ofSize:size, weight:.regular)
}
private func textWidth(_ text: String, _ size: CGFloat) -> CGFloat {
    ceil((text as NSString).size(withAttributes:[.font: plexFont(size)]).width)
}
private func deviceNameWidth(_ name: String, depth: Int = 0) -> CGFloat {
    CGFloat(depth) * 14 + 18 + 9 + textWidth(name, 12)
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
private let eventClock: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss"
    return formatter
}()
private func clockTime(_ unix: Double) -> String {
    eventClock.string(from: Date(timeIntervalSince1970: unix))
}
struct ProcessReading: Codable, Identifiable {
    var id: String { name }
    let name: String, cpu: Double?, memory: Double
    let peak: Double?, cpuTime: Double?, threads: Int, running: Double?, wakeups: Double?
}
struct SystemReading: Codable {
    let cpu: Double?, peak: Double, memory: Double?, ram: Double
    let pressure: String, thermal: String
    let ownCPU: Double, ownMemory: Double?
    let cores: Int, physicalCores: Int, performanceCores: Int, efficiencyCores: Int
    let swapUsed: Double?, swapTotal: Double?
    let applications: [ProcessReading]
}
struct AudioReading: Codable, Identifiable {
    let id: String, name: String, connected: Bool, listener: Bool
    let rate: Double?, buffer: Int?, active: Int?, alive: Int?
    let overloads: Int, inputs: Int?, outputs: Int?, latency: Int?, safety: Int?
    let overloadTimes: [Double]?
    let outputPorts: [String]?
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
    let jitterP95: Double?, jitterRMS: Double?, jitterBias: Double?, jitterWander: Double?, missedClocks: Int?
    let noteBins: [Int], ccBins: [Int], ccValues: [Int]
    let clockSeen: Bool, clockStopped: Bool
}
struct USBReading: Codable, Identifiable {
    let id: String, name: String, manufacturer: String?, connected: Bool, parent: String, hub: Bool
    var brandLabel: String { manufacturer?.isEmpty == false ? manufacturer! : "—" }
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
        case 0: return "Low"
        case 1: return "Full"
        case 2: return "High"
        case 3: return "SuperSpeed"
        case 4, 5: return "SuperSpeed+"
        default: return "—"
        }
    }
    var speedRate: String {
        switch speed {
        case 0: return "1.5 Mb/s"
        case 1: return "12 Mb/s"
        case 2: return "480 Mb/s"
        case 3: return "5 Gb/s"
        case 4: return "10 Gb/s"
        case 5: return "20 Gb/s"
        default: return "—"
        }
    }
    var speedDetail: String { speed == nil ? "—" : speedLabel+" · "+speedRate }
    var locationLabel: String {
        guard let location, location != 0 else { return "—" }
        return String(format:"0x%08X", location)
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
    let usbDisconnects: Int?
    let instruments: [InstrumentReading]?
}
struct InstrumentReading: Codable, Identifiable {
    let id: String, name: String, devices: [String]
    let cpu: Double?, memory: Double?
}
struct Sample: Codable {
    let time: Double, cpu: Double?, memory: Double?, midi: Double
    let midiSources: [String: Double]
    let audio: Int, usb: Int
}

private let meterFloor = -60.0
private func decibels(_ linear: Double) -> Double {
    linear > 0 ? max(meterFloor, 20 * log10(linear)) : meterFloor
}
struct MeterLevel {
    var peak = meterFloor, rms = meterFloor, hold = meterFloor, holdUntil = 0.0
}
struct DeviceMeter {
    var channels: [MeterLevel] = []
    var status = 0
    var receiving = false
}
struct OutputLevel: Codable {
    let peak: [Double?], rms: [Double?]
}
@MainActor final class AudioMeterModel: ObservableObject {
    @Published var devices: [String: DeviceMeter] = [:]
    private var timer: Timer?
    private var last = 0.0
    private var visible = false, recording = false
    private var window: [String: (peak: [Double], rms: [Double])] = [:]
    private struct Raw: Decodable { let peak: [Double], rms: [Double], status: Int, receiving: Bool }
    func setVisible(_ on: Bool) { visible = on; setEnabled(visible || recording) }
    func setRecording(_ on: Bool) { recording = on; window = [:]; setEnabled(visible || recording) }
    func takeWindow() -> [String: OutputLevel] {
        func db(_ v: Double) -> Double? { v > 0 ? (20 * log10(v) * 10).rounded() / 10 : nil }
        let result = window.mapValues { OutputLevel(peak: $0.peak.map(db), rms: $0.rms.map(db)) }
        window = [:]
        return result
    }
    private func setEnabled(_ enabled: Bool) {
        guard enabled != (timer != nil) else { return }
        SignalSetAudioMetering(enabled)
        if enabled {
            last = ProcessInfo.processInfo.systemUptime
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            timer?.invalidate()
            timer = nil
            devices = [:]
        }
    }
    private func tick() {
        guard let raw = try? JSONDecoder().decode([String: Raw].self, from: Data(SignalAudioLevels().utf8)) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.5, max(0, now - last))
        last = now
        var next: [String: DeviceMeter] = [:]
        for (key, r) in raw {
            var meter = devices[key] ?? DeviceMeter()
            if meter.channels.count != r.peak.count { meter.channels = Array(repeating: MeterLevel(), count: r.peak.count) }
            for i in r.peak.indices {
                var level = meter.channels[i]
                let p = decibels(r.peak[i]), m = decibels(i < r.rms.count ? r.rms[i] : 0)
                level.peak = max(p, level.peak - 24 * dt)
                level.rms = max(m, level.rms - 24 * dt)
                if p >= level.hold { level.hold = p; level.holdUntil = now + 1.5 }
                else if now > level.holdUntil { level.hold = max(level.peak, level.hold - 12 * dt) }
                meter.channels[i] = level
            }
            if recording && r.status == 0 && r.receiving {
                var w = window[key] ?? (peak: Array(repeating: 0, count: r.peak.count), rms: Array(repeating: 0, count: r.peak.count))
                if w.peak.count != r.peak.count { w = (Array(repeating: 0, count: r.peak.count), Array(repeating: 0, count: r.peak.count)) }
                for i in r.peak.indices {
                    w.peak[i] = max(w.peak[i], r.peak[i])
                    w.rms[i] = max(w.rms[i], i < r.rms.count ? r.rms[i] : 0)
                }
                window[key] = w
            }
            meter.status = r.status
            meter.receiving = r.receiving
            next[key] = meter
        }
        if !(next.isEmpty && devices.isEmpty) { devices = next }
    }
}

struct CaptureSample: Codable {
    struct Audio: Codable { let id: String, name: String, state: String, rate: Double?, buffer: Int?, overloads: Int }
    struct MIDI: Codable { let id: String, name: String, connected: Bool, rate: Double, bpm: Double?, jitter: Double?, jitterPeak: Double? }
    struct USB: Codable { let id: String, name: String, connected: Bool, speed: String }
    let time: Double
    let system: SystemReading
    let audio: [Audio], midi: [MIDI], usb: [USB]
    let outputLevels: [String: OutputLevel]
    let instruments: [InstrumentReading]
}
enum CaptureState { case idle, armed, recording }

@MainActor final class MonitorModel: ObservableObject {
    @Published var current: Snapshot?
    @Published var history: [Sample] = []
    @Published var error: String?
    @Published var exportStatus: String?
    @Published var exportURL: URL?
    @Published var captureState = CaptureState.idle
    @Published var captureElapsed = 0.0
    var meters: AudioMeterModel?
    private var captureStart = Date()
    private var captureStartTime = 0.0
    private var captureInitial: Snapshot?
    private var captureSamples: [CaptureSample] = []
    private var captureEvents: [DiagnosticEvent] = []
    private var lastCapturedEvent: UInt64 = 0
    private var armToken = 0, statusToken = 0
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
    func clearEvents() {
        SignalClearEvents()
        sample()
    }
    func clearRemovedUSB() {
        SignalClearRemovedUSB()
        sample()
    }
    func refreshMIDI() {
        SignalRefreshMIDI()
        sample()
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
                    if self.captureState == .recording { self.record(s) }
                case .failure(let e):
                    self.error = "Unable to decode observation: \(String(describing: e))"
                }
            }
        }
    }
    func captureTapped() {
        switch captureState {
        case .idle:
            guard current != nil else { return }
            captureState = .armed
            armToken += 1
            let token = armToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, self.armToken == token, self.captureState == .armed else { return }
                self.captureState = .idle
            }
        case .armed: startCapture()
        case .recording: stopCapture()
        }
    }
    private func withoutEvents(_ s: Snapshot) -> Snapshot {
        Snapshot(time: s.time, system: s.system, audio: s.audio, midi: s.midi, usb: s.usb, events: [],
                 audioStatus: s.audioStatus, midiStatus: s.midiStatus, usbStatus: s.usbStatus, usbDisconnects: s.usbDisconnects,
                 instruments: s.instruments)
    }
    private func startCapture() {
        guard let s = current else { captureState = .idle; return }
        captureStart = Date()
        captureStartTime = s.time
        captureInitial = withoutEvents(s)
        captureSamples = []
        captureEvents = []
        lastCapturedEvent = s.events.last?.id ?? 0
        captureElapsed = 0
        captureState = .recording
        meters?.setRecording(true)
        record(s)
    }
    private func record(_ s: Snapshot) {
        let elapsed = max(0, s.time - captureStartTime)
        captureElapsed = elapsed
        for e in s.events where e.id > lastCapturedEvent {
            if captureEvents.count < 5000 { captureEvents.append(e) }
            lastCapturedEvent = e.id
        }
        let levels = meters?.takeWindow() ?? [:]
        guard captureSamples.count < capacity else { return }
        captureSamples.append(CaptureSample(
            time: elapsed, system: s.system,
            audio: s.audio.map { .init(id: $0.id, name: $0.name, state: $0.state, rate: $0.rate, buffer: $0.buffer, overloads: $0.overloads) },
            midi: s.midi.map { .init(id: $0.id, name: $0.name, connected: $0.connected, rate: $0.rate, bpm: $0.bpm, jitter: $0.jitter, jitterPeak: $0.jitterP95) },
            usb: s.usb.map { .init(id: $0.id, name: $0.name, connected: $0.connected, speed: $0.speedLabel) },
            outputLevels: levels, instruments: s.instruments ?? []))
    }
    private func showStatus(_ message: String, url: URL? = nil) {
        exportStatus = message
        exportURL = url
        statusToken += 1
        let token = statusToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.statusToken == token else { return }
            self.exportStatus = nil
            self.exportURL = nil
        }
    }
    private func stopCapture() {
        guard let s = current, let initial = captureInitial else { captureState = .idle; return }
        struct Incident: Codable {
            let version: String, started: Date, ended: Date, duration: Double, sessionStarted: Date
            let sampleCapacity: Int, eventCapacity: Int
            let start: Snapshot, end: Snapshot
            let samples: [CaptureSample], events: [DiagnosticEvent]
            let limitations: [String]
        }
        let record = Incident(version: appVersion, started: captureStart, ended: Date(), duration: captureElapsed, sessionStarted: sessionStart,
                              sampleCapacity: capacity, eventCapacity: 5000, start: initial, end: withoutEvents(s),
                              samples: captureSamples, events: captureEvents,
                              limitations: ["Passive monitoring; audio output is metered while the Audio panel is open or a capture is running and is never recorded.",
                                            "Sample times are seconds since the capture started. Event times are Unix timestamps. Output levels are dBFS per output channel; null means silence.",
                                            "Overload notifications are driver-dependent; accepted registration does not prove delivery.",
                                            "USB connection events do not measure packet loss or electrical faults.",
                                            "USB disconnects are session totals per portKey repeated on each registry instance. Hourly rates use session time. Duration is observed time per connection.",
                                            "MIDI jitter is the INSTRUMENT clock-stability reading: rolling 10-second mean and P95 absolute callback-arrival interval error against the locked tempo, not end-to-end latency. Note bins are observed callback arrival counts. CC values are the last control-change value in each 100 ms bin.",
                                            "A capture keeps up to 21600 samples and 5000 events.",
                                            "Memory is an approximate active + wired + compressed estimate. Pressure is the kernel memory-pressure level and is separate from swap. All CPU percentages are a share of all cores; application memory is the combined footprint of that application's processes.",
                                            "Application names and process footprints may contain personal information.",
                                            "Device and endpoint names may contain personal information."])
        captureState = .idle
        captureElapsed = 0
        captureInitial = nil
        captureSamples = []
        captureEvents = []
        meters?.setRecording(false)
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.json]
        dialog.nameFieldStringValue = "SIGNAL-capture-\(Int(record.started.timeIntervalSince1970)).json"
        dialog.canCreateDirectories = true
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(record).write(to: url, options: .atomic)
            showStatus("Saved \(url.lastPathComponent)", url: url)
        } catch { showStatus("Capture failed: \(error.localizedDescription)") }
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
}

private struct HeaderControl: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let title: String
    var enabled: Bool = true
    var size: CGFloat = 12
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(plex(size))
                .foregroundStyle(!enabled ? faint : hover ? primary : active)
                .underline(enabled, color: hover ? primary : idle)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { inside in
            hover = inside && enabled
            if inside && enabled { NSCursor.pointingHand.set() }
            else { NSCursor.arrow.set() }
        }
        .onDisappear { if hover { NSCursor.arrow.set() } }
    }
}
private struct CaptureControl: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let state: CaptureState
    let ready: Bool
    let sessionTime: Double, captureTime: Double
    var size: CGFloat = 12
    let action: () -> Void
    @State private var hover = false
    private var title: String {
        switch state {
        case .idle: return "Live"
        case .armed: return "Start capture"
        case .recording: return "Stop capture"
        }
    }
    private var help: String {
        switch state {
        case .idle: return "Monitoring is live. Click to prepare a capture."
        case .armed: return "Start recording every panel from this moment."
        case .recording: return "Stop the capture and save it."
        }
    }
    var body: some View {
        if ready {
            HStack(spacing: 8) {
                Button(action: action) {
                    HStack(spacing: 6) {
                        if state == .recording {
                            Rectangle().fill(signal(0.92)).frame(width: 7, height: 7)
                        } else if state == .armed {
                            Circle().stroke(signal(0.92), lineWidth: 1.5).frame(width: 7, height: 7)
                        } else {
                            Circle().fill(signal(0.92)).frame(width: 7, height: 7)
                        }
                        Text(title).font(state == .recording ? plex(size).bold() : plex(size))
                            .foregroundStyle(state == .recording || hover ? primary : active)
                            .underline(true, color: state == .recording || hover ? primary : idle)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    hover = inside
                    if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                }
                .onDisappear { if hover { NSCursor.arrow.set() } }
                .help(help)
                Text(duration(state == .recording ? captureTime : sessionTime))
                    .font(state == .recording ? plex(size).bold() : plex(size)).monospacedDigit()
                    .foregroundStyle(primary)
            }
            .fixedSize()
        } else {
            Text("STARTING").font(plex(size))
        }
    }
}
private func openSettings() {
    NSApp.activate(ignoringOtherApps: true)
    if let menu = NSApp.mainMenu?.items.first?.submenu,
       let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
        menu.performActionForItem(at: index)
        return
    }
    if #available(macOS 14, *) { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
    else { NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil) }
}
private struct SettingsButton: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    var size: CGFloat = 12
    @State private var hover = false
    var body: some View {
        Button(action: openSettings) {
            Image(systemName: "gearshape")
                .font(.system(size: size + 1))
                .foregroundStyle(hover ? primary : active)
                .padding(2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hover = inside
            if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .onDisappear { if hover { NSCursor.arrow.set() } }
        .help("Settings")
        .accessibilityLabel("Settings")
    }
}
private struct EventLogToggle: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let visible: Bool
    let count: Int
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: visible ? "chevron.down" : "chevron.right").font(.system(size: 10))
                Text("EVENT LOG").font(plex(12).bold())
                Text("\(count)").font(plex(11)).foregroundStyle(hover ? active : idle)
            }
            .foregroundStyle(hover ? primary : active)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hover = inside
            if inside { NSCursor.pointingHand.set() }
            else { NSCursor.arrow.set() }
        }
        .onDisappear { if hover { NSCursor.arrow.set() } }
        .help(visible ? "Hide the event log" : "Show the event log")
    }
}
private struct MetricCard: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let domain: Domain, value: String, sub: String, selected: Bool
    let mode: LayoutMode
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        let highlighted = selected && mode != .monitor
        Button(action:action) {
            HStack(spacing:0) {
                Rectangle().fill(highlighted ? signal(0.92) : Color.clear).frame(width:2)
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
        }.buttonStyle(.plain).onHover { inside in
            hover = inside
            if inside { NSCursor.pointingHand.set() }
            else { NSCursor.arrow.set() }
        }
            .onDisappear { if hover { NSCursor.arrow.set() } }
            .accessibilityLabel(Text(domain.rawValue + ", " + value))
            .help(domain.rawValue + " · " + value + " · " + sub)
            .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

struct ColumnCell: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let value: String, width: CGFloat?, tint: Color
    var alignment: Alignment = .leading
    var body: some View {
        Text(value).font(plex(12)).monospacedDigit().foregroundStyle(value == "—" ? faint : tint)
            .lineLimit(1).truncationMode(.middle)
            .frame(width: width, alignment: alignment)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
            .help(value)
    }
}
struct TableColumn: Identifiable {
    let id: String
    let title: String
    let width: CGFloat
    var minWidth: CGFloat = 40
    var alignment: Alignment = .leading
}
struct TableHeader: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let columns: [TableColumn]
    var firstAccessory: AnyView? = nil
    var onResize: (String, CGFloat) -> Void = { _,_ in }
    var onFit: (String) -> Void = { _ in }
    @State private var dragID: String?
    @State private var dragStart: CGFloat = 0
    var body: some View {
        let titleTint = primary
        VStack(spacing:7) {
            HStack(spacing:0) {
                ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                    HStack(spacing:5) {
                        if index==0,let accessory=firstAccessory { accessory }
                        Text(column.title).font(plex(12)).foregroundStyle(titleTint).lineLimit(1)
                    }
                    .frame(width:column.width,alignment:column.alignment)
                    ColumnDivider(
                        active: dragID==column.id,
                        onChanged: { translation in
                            if dragID != column.id {
                                dragID = column.id
                                dragStart = column.width
                            }
                            onResize(column.id, max(column.minWidth, dragStart+translation))
                        },
                        onEnded: { dragID = nil },
                        onFit: { onFit(column.id) }
                    )
                    .frame(width:tableColumnGap,height:18)
                }
                Spacer(minLength:0)
            }
            Rectangle().fill(faint).frame(height:1)
        }
    }
}
private struct ColumnDivider: NSViewRepresentable {
    var active: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: () -> Void
    var onFit: () -> Void
    func makeNSView(context: Context) -> DividerView {
        let view = DividerView()
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.onFit = onFit
        view.active = active
        return view
    }
    func updateNSView(_ view: DividerView, context: Context) {
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.onFit = onFit
        view.active = active
        view.needsDisplay = true
    }
    final class DividerView: NSView {
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: () -> Void = {}
        var onFit: () -> Void = {}
        var active = false
        private var hovering = false
        private var startX: CGFloat = 0
        private var fitting = false
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
        override var intrinsicContentSize: NSSize { NSSize(width: tableColumnGap, height: 18) }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
        override func draw(_ dirtyRect: NSRect) {
            let color = shadeNS(active || hovering ? 0.92 : 0.58)
            color.setFill()
            NSRect(x: bounds.midX-0.5, y: 1, width: 1, height: 16).fill()
        }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount >= 2 {
                fitting = true
                onFit()
                NSCursor.resizeLeftRight.set()
                return
            }
            fitting = false
            startX = event.locationInWindow.x
            NSCursor.resizeLeftRight.set()
        }
        override func mouseDragged(with event: NSEvent) {
            guard !fitting else { return }
            NSCursor.resizeLeftRight.set()
            onChanged(event.locationInWindow.x - startX)
        }
        override func mouseUp(with event: NSEvent) {
            if fitting {
                fitting = false
                NSCursor.arrow.set()
                return
            }
            onEnded()
            NSCursor.arrow.set()
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
private final class ThemedScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        shadeNS(0.067).setFill()
        bounds.fill()
    }
    override func drawKnob() {
        let knob = rect(for: .knob)
        let vertical = bounds.height > bounds.width
        let bar = vertical ? knob.insetBy(dx: 4, dy: 2) : knob.insetBy(dx: 2, dy: 4)
        let radius = min(bar.width, bar.height) / 2
        shadeNS(0.4).setFill()
        NSBezierPath(roundedRect: bar, xRadius: radius, yRadius: radius).fill()
    }
    override func draw(_ dirtyRect: NSRect) {
        drawKnobSlot(in: bounds, highlight: false)
        if knobProportion < 1 { drawKnob() }
    }
}

private final class ScrollerCorner: NSView {
    override func draw(_ dirtyRect: NSRect) {
        shadeNS(0.067).setFill()
        bounds.fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct OverflowScrollers: NSViewRepresentable {
    var page: String
    var overflowX: Bool
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        if view.page != page {
            view.page = page
            view.resetPending = true
        }
        view.overflowX = overflowX
        view.recolor()
        let reset = view.resetPending
        view.apply()
        if reset { view.resetPending = true }
        view.sync()
    }
    final class Probe: NSView {
        var page = ""
        var overflowX = false
        var resetPending = false
        private var syncing = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            sync()
        }
        override func layout() {
            super.layout()
            sync()
        }
        func recolor() {
            guard let scroll = enclosingScrollView else { return }
            let color = shadeNS(0.067)
            guard scroll.backgroundColor !== color else { return }
            scroll.backgroundColor = color
            scroll.subviews.forEach { $0.needsDisplay = true }
        }
        func sync() {
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }
        func apply() {
            guard !syncing, let scroll = enclosingScrollView else { return }
            syncing = true
            defer { syncing = false }
            if scroll.scrollerStyle != .legacy { scroll.scrollerStyle = .legacy }
            if !(scroll.verticalScroller is ThemedScroller) { scroll.verticalScroller = ThemedScroller() }
            if !(scroll.horizontalScroller is ThemedScroller) { scroll.horizontalScroller = ThemedScroller() }
            scroll.drawsBackground = true
            scroll.backgroundColor = shadeNS(0.067)
            // Keep the vertical gutter reserved so content width never depends on scrolling.
            if scroll.autohidesScrollers { scroll.autohidesScrollers = false }
            if !scroll.hasVerticalScroller { scroll.hasVerticalScroller = true }
            scroll.horizontalScrollElasticity = .allowed
            let document = scroll.documentView?.frame.size ?? .zero
            if scroll.hasHorizontalScroller != overflowX { scroll.hasHorizontalScroller = overflowX }
            scroll.tile()
            scroll.verticalScroller?.needsDisplay = true
            scroll.horizontalScroller?.needsDisplay = true
            if resetPending {
                resetPending = false
                let clip = scroll.contentView
                let top = clip.isFlipped ? 0 : max(0, document.height - clip.bounds.height)
                clip.scroll(to: NSPoint(x: 0, y: top))
                scroll.reflectScrolledClipView(clip)
            }
            let corner = scroll.subviews.first { $0 is ScrollerCorner } ?? {
                let view = ScrollerCorner()
                scroll.addSubview(view, positioned: .above, relativeTo: nil)
                return view
            }()
            if let h = scroll.horizontalScroller, let v = scroll.verticalScroller,
               scroll.hasHorizontalScroller, scroll.hasVerticalScroller, !h.isHidden, !v.isHidden {
                corner.frame = NSRect(x: v.frame.minX, y: h.frame.minY, width: v.frame.width, height: h.frame.height)
                corner.isHidden = false
                corner.needsDisplay = true
            } else {
                corner.isHidden = true
            }
        }
    }
}
private struct LogDivider: NSViewRepresentable {
    var onChanged: (CGFloat) -> Void
    var onEnded: () -> Void
    func makeNSView(context: Context) -> DividerView {
        let view = DividerView()
        view.onChanged = onChanged
        view.onEnded = onEnded
        return view
    }
    func updateNSView(_ view: DividerView, context: Context) {
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.needsDisplay = true
    }
    final class DividerView: NSView {
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: () -> Void = {}
        private var hovering = false
        private var startY: CGFloat = 0
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 8) }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
        override func layout() {
            super.layout()
            window?.invalidateCursorRects(for: self)
        }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeUpDown)
        }
        override func draw(_ dirtyRect: NSRect) {
            shadeNS(hovering ? 0.72 : 0.30).setFill()
            NSRect(x: 0, y: bounds.midY-0.5, width: bounds.width, height: hovering ? 2 : 1).fill()
        }
        override func mouseDown(with event: NSEvent) {
            startY = event.locationInWindow.y
            NSCursor.resizeUpDown.set()
        }
        override func mouseDragged(with event: NSEvent) {
            NSCursor.resizeUpDown.set()
            onChanged(event.locationInWindow.y - startY)
        }
        override func mouseUp(with event: NSEvent) {
            onEnded()
            NSCursor.arrow.set()
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
private struct SidebarDivider: NSViewRepresentable {
    var onChanged: (CGFloat) -> Void
    var onEnded: () -> Void
    func makeNSView(context: Context) -> DividerView {
        let view = DividerView()
        view.onChanged = onChanged
        view.onEnded = onEnded
        return view
    }
    func updateNSView(_ view: DividerView, context: Context) {
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.needsDisplay = true
    }
    final class DividerView: NSView {
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: () -> Void = {}
        private var hovering = false
        private var startX: CGFloat = 0
        override var intrinsicContentSize: NSSize { NSSize(width: 8, height: NSView.noIntrinsicMetric) }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
        override func draw(_ dirtyRect: NSRect) {
            shadeNS(hovering ? 0.72 : 0.30).setFill()
            NSRect(x: bounds.midX-0.5, y: 0, width: hovering ? 2 : 1, height: bounds.height).fill()
        }
        override func mouseDown(with event: NSEvent) {
            startX = event.locationInWindow.x
            NSCursor.resizeLeftRight.set()
        }
        override func mouseDragged(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
            onChanged(event.locationInWindow.x - startX)
        }
        override func mouseUp(with event: NSEvent) {
            onEnded()
            NSCursor.arrow.set()
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

private struct ActivityGraph: View {
    @ObservedObject private var themeStore = ThemeStore.shared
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
                ctx.fill(Path(rect),with:.color(signal(0.75)))
            }
        }.frame(height:16)
        .accessibilityLabel(histogram ? "Control change activity, last ten seconds" : "Note event activity, last ten seconds")
        .help(histogram ? "Control change messages per 100 ms over the last 10 seconds. Shared scale: \(scale) messages per bin." : "Note on/off events in 100 ms bins over the last 10 seconds. Clock excluded.")
    }
}

private struct CCValueGraph: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let values: [Int]
    var body: some View {
        Canvas { ctx, size in
            let step=size.width/CGFloat(max(values.count,1))
            let baseline=size.height-2
            let top: CGFloat=2
            var axis=Path();axis.move(to:CGPoint(x:0,y:baseline));axis.addLine(to:CGPoint(x:size.width,y:baseline))
            ctx.stroke(axis,with:.color(faint),style:StrokeStyle(lineWidth:0.7,dash:[1,3]))
            var segment:[CGPoint]=[]
            var lastIndex = -8
            func flush() {
                guard let first=segment.first, let last=segment.last else { return }
                var fill=Path()
                fill.move(to:CGPoint(x:first.x,y:baseline))
                for point in segment { fill.addLine(to:point) }
                fill.addLine(to:CGPoint(x:last.x,y:baseline))
                fill.closeSubpath()
                ctx.fill(fill,with:.color(signal(0.75)))
                segment.removeAll(keepingCapacity:true)
            }
            for (i,value) in values.enumerated() where value>=0 {
                let point=CGPoint(
                    x:(CGFloat(i)+0.5)*step,
                    y:baseline-(baseline-top)*CGFloat(min(127,value))/127
                )
                if !segment.isEmpty && i-lastIndex>4 { flush() }
                segment.append(point)
                lastIndex=i
            }
            flush()
        }.frame(height:16)
        .accessibilityLabel("Control change values, last ten seconds")
        .help("Control change values over the last 10 seconds. 0 is at the bottom, 127 at the top. Each point is the last CC value in a 100 ms bin.")
    }
}

private struct HistoryLine: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let points: [(Double, Double?)]
    let end: Double
    var body: some View {
        HStack(spacing:6) {
            VStack(alignment:.trailing,spacing:0) {
                Text("100%").font(plex(9)).foregroundStyle(idle)
                Spacer(minLength:0)
                Text("0%").font(plex(9)).foregroundStyle(idle)
            }
            Canvas { ctx, size in
                let top: CGFloat=1
                let bottom=size.height-1
                let plot=CGRect(x:0,y:top,width:size.width,height:max(1,bottom-top))
                ctx.fill(Path(roundedRect:plot,cornerRadius:2),with:.color(shade(0.11)))
                var segment:[CGPoint]=[]
                var previous:Double?=nil
                func flush() {
                    guard let first=segment.first, let last=segment.last else { return }
                    if segment.count>1 {
                        var fill=Path()
                        fill.move(to:CGPoint(x:first.x,y:bottom))
                        for point in segment { fill.addLine(to:point) }
                        fill.addLine(to:CGPoint(x:last.x,y:bottom))
                        fill.closeSubpath()
                        ctx.fill(fill,with:.color(signal(0.75).opacity(0.28)))
                        var path=Path()
                        path.move(to:first)
                        for point in segment.dropFirst() { path.addLine(to:point) }
                        ctx.stroke(path,with:.color(signal(0.92)),lineWidth:1.2)
                    }
                    segment.removeAll(keepingCapacity:true)
                }
                for (time,value) in points where time>=end-60 && time<=end {
                    guard let v=value else { flush(); previous=nil; continue }
                    let y=bottom-(bottom-top)*CGFloat(min(1,max(0,v)))
                    let point=CGPoint(x:size.width*CGFloat((time-end+60)/60),y:y)
                    if let last=previous, time-last>2.5 { flush() }
                    segment.append(point)
                    previous=time
                }
                flush()
            }
        }
        .frame(height:30)
        .help("Last 60 seconds. The top of the chart is 100% and the bottom is 0%.")
    }
}

private struct SystemMetricCard: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let title: String
    let value: String
    var note: String? = nil
    var points: [(Double, Double?)]? = nil
    var end: Double = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(plex(10)).foregroundStyle(idle)
            Text(value).font(plex(16)).monospacedDigit().foregroundStyle(primary).lineLimit(1).minimumScaleFactor(0.75)
            Text(note ?? " ").font(plex(10)).foregroundStyle(idle).lineLimit(1).minimumScaleFactor(0.8)
            if let points { HistoryLine(points: points, end: end) }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: points == nil ? 78 : 130, alignment: .topLeading)
        .background(shade(0.12))
        .overlay(Rectangle().stroke(shade(0.18), lineWidth: 1))
    }
}

private struct OverloadHistory: View {
    @ObservedObject private var themeStore = ThemeStore.shared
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
                    ctx.stroke(mark,with:.color(signal(0.92)),lineWidth:1.5)
                }
            }.frame(height:20)
                .help("Last 60 seconds of observed overload notifications; no marks means none reported.")
        } else { Text("—").foregroundStyle(faint).frame(maxWidth:.infinity,alignment:.leading) }
    }
}

private struct USBHistory: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let records: [USBReading], end: Double
    private func connected(_ t: Double) -> Bool {
        records.contains { r in
            guard let start=r.observedSince else { return false }
            return t >= start && t < (r.removedAt ?? end + 1)
        }
    }
    private func observed(_ t: Double) -> Bool {
        records.contains { ($0.observedSince ?? .infinity) <= t }
    }
    private func removedDuring(_ t1: Double, _ t2: Double) -> Bool {
        if observed(t1) && !connected(t1) { return true }
        if observed(t2) && !connected(min(t2, end)) { return true }
        return records.contains { r in
            if let removed=r.removedAt, removed > t1 && removed <= t2 { return true }
            if let start=r.observedSince, start > t1 && start <= t2 && records.contains(where: { ($0.removedAt ?? -.infinity) < start }) { return true }
            return false
        }
    }
    var body: some View {
        Canvas { ctx, size in
            let bins=20
            let span=60.0/Double(bins)
            let scale=NSScreen.main?.backingScaleFactor ?? 2
            func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
            let gapPx: CGFloat=2
            let widthPx=max(CGFloat(bins), (size.width*scale).rounded(.down))
            let barPx=max(2, ((widthPx-gapPx*CGFloat(bins-1))/CGFloat(bins)).rounded(.down))
            let used=barPx*CGFloat(bins)+gapPx*CGFloat(bins-1)
            let origin=((widthPx-used)/2).rounded(.down)
            let baseline=snap(size.height-2)
            let tall=snap(size.height-4)
            let short=snap(6)
            ctx.fill(Path(CGRect(x:0,y:snap(2),width:size.width,height:tall)), with:.color(shade(0.14)))
            for i in 0..<bins {
                let t1=end-60+Double(i)*span
                let t2=t1+span
                guard observed(t2) || observed(t1) else { continue }
                let dropped=removedDuring(t1, t2)
                let h=dropped ? short : tall
                let x=(origin+CGFloat(i)*(barPx+gapPx))/scale
                let rect=CGRect(x:x, y:baseline-h, width:barPx/scale, height:h)
                ctx.fill(Path(rect), with:.color(dropped ? faint : signal(0.75)))
            }
        }.frame(height:20).help("Last 60 seconds, one bar per 3 seconds. Tall bars are connected. Short bars are removed. Blank is before the first observation.")
    }
}

private struct JitterMeter: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let average: Double, p95: Double
    var compact = false
    private func bar(_ width: CGFloat, height: CGFloat) -> some View {
        let peakX = width * CGFloat(min(10, max(0, p95)) / 10)
        let mark: CGFloat = 1.5
        return ZStack(alignment:.topLeading) {
            HStack(spacing:0) {
                Rectangle().fill(shade(0.16)).frame(width:width*0.2)
                Rectangle().fill(shade(0.23)).frame(width:width*0.3)
                Rectangle().fill(shade(0.32))
            }
            Rectangle().fill(signal(0.92)).frame(width:width*CGFloat(min(10,max(0,average))/10))
            Rectangle().fill(signal(0.70))
                .frame(width: mark, height: height)
                .offset(x: min(max(0, peakX - mark / 2), max(0, width - mark)))
        }.frame(height:height).clipShape(RoundedRectangle(cornerRadius:2))
    }
    private var reading: String {
        "AVG "+number(average,1)+" ms   PEAK "+number(p95,1)+" ms"
    }
    var body: some View {
        let scaleTint = idle
        Group {
            if compact {
                VStack(alignment:.leading,spacing:3) {
                    GeometryReader { geo in bar(geo.size.width, height:10) }.frame(height:10)
                    Text(reading).font(plex(10)).monospacedDigit().foregroundStyle(active).lineLimit(1)
                }
            } else {
                VStack(alignment:.leading,spacing:3) {
                    GeometryReader { geo in
                        HStack(spacing:0) {
                            Text("TYPICAL").frame(width:geo.size.width*0.2,alignment:.leading)
                            Text("ELEVATED").frame(width:geo.size.width*0.3,alignment:.leading)
                            Text("HIGH")
                            Spacer(minLength:2)
                        }.font(plex(9)).foregroundStyle(scaleTint).lineLimit(1)
                    }.frame(height:12)
                    GeometryReader { geo in bar(geo.size.width, height:10) }.frame(height:10)
                    Text(reading)
                        .font(plex(10)).monospacedDigit().foregroundStyle(active).lineLimit(1)
                }
            }
        }
        .fixedSize(horizontal:false,vertical:true)
        .contentShape(Rectangle())
        .help("Clock timing error over the last 10 seconds. AVG is the average miss from the expected interval. PEAK is the miss that 95% of clock pulses stayed within. 0–2 ms typical, 2–5 elevated, 5–10+ high. This is receive-side timing, not latency inside another app.")
    }
}
struct DeviceName: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let name: String, icon: String, tint: Color
    var depth = 0
    var truncation: Text.TruncationMode = .middle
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
            Text(name).font(plex(12)).lineLimit(1).truncationMode(truncation)
            Spacer(minLength: 0)
        }.foregroundStyle(tint).frame(maxWidth: .infinity, alignment: .leading).help(name)
    }
}

private struct OutputPorts: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let id: String
    let isActive: Bool
    var title = "OUTPUTS"
    let ports: [String]
    let width: CGFloat
    let meters: AudioMeterModel
    var body: some View {
        let longest = ports.map(\.count).max() ?? 5
        let label = min(140, max(44, CGFloat(longest) * 6.7 + 4))
        let layout = MeterLayout(count: ports.count, width: width, label: label)
        let labelTint = isActive ? active : idle
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topLeading) {
                HStack(spacing: 6) {
                    Text(title).lineLimit(1).truncationMode(.tail)
                    Text("(dBFS)").fixedSize()
                }
                .font(plex(10)).foregroundStyle(idle)
                .frame(maxWidth: max(60, width - 2 * layout.valueWidth), alignment: .leading)
                if !ports.isEmpty {
                    let right = layout.origin(0).x + layout.cell
                    Text("RMS").font(plex(10)).foregroundStyle(idle).lineLimit(1)
                        .frame(width: layout.valueWidth, alignment: .trailing)
                        .offset(x: right - 2 * layout.valueWidth)
                    Text("PEAK").font(plex(10)).foregroundStyle(idle).lineLimit(1)
                        .frame(width: layout.valueWidth, alignment: .trailing)
                        .offset(x: right - layout.valueWidth)
                }
            }
            .frame(width: width, alignment: .leading)
            ZStack(alignment: .topLeading) {
                ForEach(ports.indices, id: \.self) { index in
                    let origin = layout.origin(index)
                    Text(ports[index]).font(plex(11)).foregroundStyle(labelTint)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(width: label, height: layout.rowHeight, alignment: .leading)
                        .offset(x: origin.x, y: origin.y)
                        .help("\(ports[index]), output channel \(index + 1)")
                }
                if isActive {
                    LiveMeters(id: id, layout: layout, meters: meters)
                } else {
                    MeterCanvas(layout: layout, meter: nil)
                }
            }
            .frame(width: width, height: layout.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .help("Output level for each channel, from −60 to 0 dBFS. Lit segments and RMS show the average level. The single bright segment and PEAK show the recent peak. Both numbers are in dBFS. The taller segments at the right are the last 6 dB before clipping.")
        }
        .frame(width: width, alignment: .leading)
    }
}
private struct MeterLayout {
    let count: Int, width: CGFloat, label: CGFloat
    let gap: CGFloat = 28, rowHeight: CGFloat = 18, valueWidth: CGFloat = 48
    var columns: Int { 1 }
    var cell: CGFloat { max(120, (width - gap * CGFloat(columns - 1)) / CGFloat(columns)) }
    var height: CGFloat { CGFloat((count + columns - 1) / columns) * rowHeight }
    func origin(_ index: Int) -> CGPoint {
        CGPoint(x: CGFloat(index % columns) * (cell + gap), y: CGFloat(index / columns) * rowHeight)
    }
}
private struct LiveMeters: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let id: String
    let layout: MeterLayout
    @ObservedObject var meters: AudioMeterModel
    var body: some View { MeterCanvas(layout: layout, meter: meters.devices[id]) }
}
private struct MeterCanvas: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let layout: MeterLayout
    let meter: DeviceMeter?
    private func fraction(_ db: Double) -> CGFloat { CGFloat(min(1, max(0, (db - meterFloor) / -meterFloor))) }
    private func reading(_ db: Double) -> String {
        if db <= meterFloor { return "−∞" }
        return number(abs(db) < 0.05 ? 0 : db, 1)
    }
    var body: some View {
        let status = meter?.status ?? 0
        let live = status == 0 && (meter?.receiving ?? false)
        Canvas { ctx, _ in
            let font = plex(11)
            for index in 0..<layout.count {
                let o = layout.origin(index)
                let level = live && index < meter!.channels.count ? meter!.channels[index] : MeterLevel()
                let x = o.x + layout.label + 10
                let w = max(40, layout.cell - layout.label - 2 * layout.valueWidth - 20)
                let h: CGFloat = 8
                let y = o.y + (layout.rowHeight - h) / 2
                let segments = max(10, min(60, Int(w / 7)))
                let step = w / CGFloat(segments)
                let segW = max(2, step - 2)
                let lit = level.rms > meterFloor ? Int((fraction(level.rms) * CGFloat(segments)).rounded(.up)) : 0
                let peak = level.hold > meterFloor ? max(0, Int((fraction(level.hold) * CGFloat(segments)).rounded(.up)) - 1) : -1
                let hotStart = Int((fraction(-6) * CGFloat(segments)).rounded())
                var off = Path(), on = Path(), hotOff = Path(), hotOn = Path(), mark = Path()
                for i in 0..<segments {
                    let inHot = i >= hotStart
                    let base = CGRect(x: x + CGFloat(i) * step, y: y, width: segW, height: h)
                    let rect = inHot ? base.insetBy(dx: 0, dy: -2) : base
                    if i == peak {
                        mark.addRect(rect)
                    } else if i < lit {
                        if inHot { hotOn.addRect(rect) } else { on.addRect(rect) }
                    } else if inHot { hotOff.addRect(rect) } else { off.addRect(rect) }
                }
                ctx.fill(off, with: .color(shade(0.17)))
                ctx.fill(hotOff, with: .color(shade(0.26)))
                ctx.fill(on, with: .color(signal(0.62)))
                ctx.fill(hotOn, with: .color(signal(0.72)))
                ctx.fill(mark, with: .color(shade(1)))
                let mid = o.y + layout.rowHeight / 2
                let rmsText = Text(live ? reading(level.rms) : "—").font(font)
                    .foregroundColor(!live || level.rms <= meterFloor ? faint : active)
                ctx.draw(rmsText, at: CGPoint(x: o.x + layout.cell - layout.valueWidth, y: mid), anchor: .trailing)
                let text = Text(live ? reading(level.hold) : "—").font(font)
                    .foregroundColor(!live || level.hold <= meterFloor ? faint : primary)
                ctx.draw(text, at: CGPoint(x: o.x + layout.cell, y: mid), anchor: .trailing)
            }
        }
        .frame(width: layout.width, height: layout.height)
        .allowsHitTesting(false)
        .overlay(alignment: .topTrailing) {
            if status != 0 {
                Text(status == -2 ? "Metering needs macOS 14.2 or later" : "Meter unavailable (\(status))")
                    .font(plex(10)).foregroundStyle(idle).offset(y: -18)
            }
        }
    }
}

struct Details: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let width: CGFloat
    private var compact: Bool { width < 660 }
    private var showMIDIBPM: Bool { width >= 360 }
    private var showMIDIGraphs: Bool { width >= 640 }
    private var showFullMIDIJitter: Bool { width >= 820 }
    private var midiGraphWidth: CGFloat { showFullMIDIJitter ? 88 : 72 }
    private var midiJitterWidth: CGFloat { showFullMIDIJitter ? 245 : 112 }
    @AppStorage("signal.hideIdle") private var hideIdle = false
    @AppStorage("signal.columnWidths") private var columnWidthJSON = "{}"
    private var savedColumnWidths: [String: Double] {
        (try? JSONDecoder().decode([String: Double].self, from: Data(columnWidthJSON.utf8))) ?? [:]
    }
    private func saveColumnWidth(_ id: String, _ width: CGFloat) {
        var values = savedColumnWidths
        if let first = activeColumns.first, first.id != id, values[first.id] == nil {
            values[first.id] = Double(first.width.rounded())
        }
        values[id] = Double(width.rounded())
        if let data = try? JSONEncoder().encode(values), let text = String(data: data, encoding: .utf8) {
            columnWidthJSON = text
        }
    }
    private func fitColumn(_ id: String) {
        let columns = activeColumns
        guard let column = columns.first(where: { $0.id == id }) else { return }
        saveColumnWidth(id, max(column.minWidth, fittedColumnWidth(id, title: column.title)))
    }
    private func fittedColumnWidth(_ id: String, title: String) -> CGFloat {
        let header = textWidth(title, 12) + (id == "midi.source" ? 22 : 0)
        let pad: CGFloat = 18
        let content: CGFloat
        switch id {
        case "app.name":
            content = (snapshot?.system.applications ?? []).map { textWidth($0.name, 12) }.max() ?? 0
        case "app.cpu":
            content = (snapshot?.system.applications ?? []).map { textWidth($0.cpu.map { number($0, 1) + "%" } ?? "—", 12) }.max() ?? 0
        case "app.peak":
            content = (snapshot?.system.applications ?? []).map { textWidth($0.peak.map { number($0, 1) + "%" } ?? "—", 12) }.max() ?? 0
        case "app.memory":
            content = max(
                textWidth("Memory", 12),
                (snapshot?.system.applications ?? []).map { textWidth(memoryLabel($0.memory), 12) }.max() ?? 0
            )
        case "app.cpuTime":
            content = (snapshot?.system.applications ?? []).map { textWidth($0.cpuTime.map(duration) ?? "—", 12) }.max() ?? 0
        case "app.threads":
            content = (snapshot?.system.applications ?? []).map { textWidth(String($0.threads), 12) }.max() ?? 0
        case "app.running":
            content = (snapshot?.system.applications ?? []).map { textWidth($0.running.map(duration) ?? "—", 12) }.max() ?? 0
        case "app.wakeups":
            content = (snapshot?.system.applications ?? []).map { textWidth($0.wakeups.map { number($0, $0 >= 10 ? 0 : 1) } ?? "—", 12) }.max() ?? 0
        case "audio.name":
            content = audioRows.filter { !hideIdle || $0.isActive || $0.overloads > 0 }.map { deviceNameWidth($0.name) }.max() ?? 0
        case "audio.rate":
            content = audioRows.map { textWidth($0.connected ? ($0.rate.map { number($0/1000,1)+" kHz" } ?? "—") : "—", 12) }.max() ?? 0
        case "audio.buffer":
            content = audioRows.map { textWidth($0.connected ? ($0.buffer.map(String.init) ?? "—") : "—", 12) }.max() ?? 0
        case "audio.period":
            content = audioRows.map { r in
                let period = r.rate.flatMap { rate in r.buffer.map { 1000 * Double($0) / max(rate, 1) } }
                return textWidth(r.connected && period != nil ? number(period, 2)+" ms" : "—", 12)
            }.max() ?? 0
        case "audio.state":
            content = audioRows.map { textWidth($0.state, 12) }.max() ?? 0
        case "audio.overloads":
            content = audioRows.map { textWidth($0.listener || $0.overloads > 0 ? String($0.overloads) : "—", 12) }.max() ?? 0
        case "midi.source":
            content = midiRows.filter { !hiddenIDs.contains($0.id) && (!hideIdle || recentlyActive($0.id)) }.map { deviceNameWidth($0.name) }.max() ?? 0
        case "midi.rate":
            content = midiRows.map { textWidth($0.connected && $0.subscribed ? number($0.rate) : "—", 12) }.max() ?? 0
        case "midi.bpm":
            content = midiRows.map { textWidth(number($0.bpm, 2), 12) }.max() ?? 0
        case "midi.jitter":
            content = fittedJitterWidth()
        case "usb.topology":
            content = usbRows.map { deviceNameWidth($0.device.name, depth: $0.depth) }.max() ?? 0
        case "usb.brand":
            content = usbRows.map { textWidth($0.device.brandLabel, 12) }.max() ?? 0
        case "usb.speed":
            content = usbRows.map { textWidth($0.device.connected ? $0.device.speedLabel : "—", 12) }.max() ?? 0
        case "usb.rate":
            content = usbRows.map { textWidth($0.device.connected ? $0.device.speedRate : "—", 12) }.max() ?? 0
        case "usb.spec":
            content = usbRows.map { textWidth($0.device.specification, 12) }.max() ?? 0
        case "usb.state":
            content = usbRows.map { textWidth($0.device.connected ? "Connected" : "Removed", 12) }.max() ?? 0
        case "usb.removals":
            content = usbRows.map { r in
                textWidth(snapshot?.usbStatus == 0 ? r.device.disconnects.map(String.init) ?? "—" : "—", 12)
            }.max() ?? 0
        default:
            content = header
        }
        return max(header, content) + pad
    }
    private func fittedJitterWidth() -> CGFloat {
        var widest = textWidth("—", 10)
        for r in midiRows where !hiddenIDs.contains(r.id) && (!hideIdle || recentlyActive(r.id)) {
            if let average = r.jitter, let p95 = r.jitterP95 {
                widest = max(widest, textWidth("AVG "+number(average,1)+" ms   PEAK "+number(p95,1)+" ms", 10))
                if showFullMIDIJitter {
                    let typical = textWidth("TYPICAL", 9) / 0.2
                    let elevated = textWidth("ELEVATED", 9) / 0.3
                    widest = max(widest, typical, elevated)
                }
            } else if showFullMIDIJitter && r.clockSeen && r.connected && r.subscribed {
                widest = max(widest, textWidth(r.clockStopped ? "CLOCK STOPPED" : "CLOCK IDLE / ACQUIRING", 10))
            } else {
                widest = max(widest, textWidth(jitterValue(r), 10))
            }
        }
        return widest
    }
    private func columnWidth(_ id: String, default fallback: CGFloat, min minWidth: CGFloat) -> CGFloat {
        let raw = savedColumnWidths[id].map { CGFloat($0) } ?? fallback
        return max(minWidth, raw)
    }
    private func flexibleColumnWidth(_ id: String, others: [CGFloat], min minWidth: CGFloat = 80) -> CGFloat {
        if let saved = savedColumnWidths[id] { return max(minWidth, CGFloat(saved)) }
        let gaps = CGFloat(others.count + 1) * tableColumnGap
        let pad: CGFloat = domain == .midi ? 8 : 0
        return max(minWidth, width - others.reduce(0, +) - gaps - pad)
    }
    private var midiRateWidth: CGFloat { columnWidth("midi.rate", default: 48, min: 40) }
    private var midiNotesWidth: CGFloat { columnWidth("midi.notes", default: midiGraphWidth, min: 48) }
    private var midiCCWidth: CGFloat { columnWidth("midi.cc", default: midiGraphWidth, min: 48) }
    private var midiBPMWidth: CGFloat { columnWidth("midi.bpm", default: 64, min: 48) }
    private var midiClockWidth: CGFloat { columnWidth("midi.jitter", default: midiJitterWidth, min: showFullMIDIJitter ? 160 : 96) }
    private var midiFixedWidths: [CGFloat] {
        var widths = [midiRateWidth]
        if showMIDIGraphs { widths += [midiNotesWidth, midiCCWidth] }
        if showMIDIBPM { widths.append(midiBPMWidth) }
        widths.append(midiClockWidth)
        return widths
    }
    private var midiSourceWidth: CGFloat { flexibleColumnWidth("midi.source", others: midiFixedWidths) }
    private var audioStateWidth: CGFloat { columnWidth("audio.state", default: 85, min: 64) }
    private var audioDeviceWidth: CGFloat {
        if let saved = savedColumnWidths["audio.name"] { return max(80, CGFloat(saved)) }
        let longest = audioRows.map(\.name.count).max() ?? 12
        let fitted = max(120, CGFloat(longest) * 7.3 + 32)
        return max(80, min(fitted, width - audioStateWidth - 2 * tableColumnGap))
    }
    private var audioColumns: [TableColumn] {
        return [
            TableColumn(id:"audio.name", title:"Audio device", width:audioDeviceWidth, minWidth:80),
            TableColumn(id:"audio.state", title:"State", width:audioStateWidth, minWidth:64)
        ]
    }
    private var usbWide: Bool { width >= 850 }
    private var usbStateWidth: CGFloat { columnWidth("usb.state", default: 76, min: 64) }
    private var usbBrandWidth: CGFloat { columnWidth("usb.brand", default: 104, min: 72) }
    private var usbSpeedWidth: CGFloat { columnWidth("usb.speed", default: 92, min: 72) }
    private var usbRateWidth: CGFloat { columnWidth("usb.rate", default: 72, min: 60) }
    private var usbSpecWidth: CGFloat { columnWidth("usb.spec", default: 44, min: 36) }
    private var usbHistoryWidth: CGFloat { columnWidth("usb.history", default: usbWide ? 96 : 88, min: 72) }
    private var usbRemovalsWidth: CGFloat { columnWidth("usb.removals", default: 66, min: 56) }
    private var usbFixedWidths: [CGFloat] {
        if compact { return [usbSpeedWidth, usbRateWidth, usbStateWidth] }
        if usbWide { return [usbBrandWidth, usbSpeedWidth, usbRateWidth, usbSpecWidth, usbStateWidth, usbHistoryWidth, usbRemovalsWidth] }
        return [usbBrandWidth, usbSpeedWidth, usbRateWidth, usbStateWidth, usbHistoryWidth, usbRemovalsWidth]
    }
    private var usbNameWidth: CGFloat { flexibleColumnWidth("usb.topology", others: usbFixedWidths) }
    private var usbColumns: [TableColumn] {
        var columns = [
            TableColumn(id:"usb.topology", title:"USB topology", width:usbNameWidth, minWidth:80),
        ]
        if !compact {
            columns.append(TableColumn(id:"usb.brand", title:"Brand", width:usbBrandWidth, minWidth:72))
        }
        columns += [
            TableColumn(id:"usb.speed", title:"Speed", width:usbSpeedWidth, minWidth:72),
            TableColumn(id:"usb.rate", title:"Rate", width:usbRateWidth, minWidth:60, alignment:.trailing),
        ]
        if usbWide {
            columns.append(TableColumn(id:"usb.spec", title:"USB", width:usbSpecWidth, minWidth:36, alignment:.trailing))
        }
        columns.append(TableColumn(id:"usb.state", title:"State", width:usbStateWidth, minWidth:64))
        if !compact {
            columns += [
                TableColumn(id:"usb.history", title:"History", width:usbHistoryWidth, minWidth:72),
                TableColumn(id:"usb.removals", title:"Removals", width:usbRemovalsWidth, minWidth:56, alignment:.trailing)
            ]
        }
        return columns
    }
    private var appCPUWidth: CGFloat { columnWidth("app.cpu", default: 64, min: 48) }
    private var appPeakWidth: CGFloat { columnWidth("app.peak", default: 64, min: 48) }
    private var appMemoryWidth: CGFloat { columnWidth("app.memory", default: 80, min: 56) }
    private var appCPUTimeWidth: CGFloat { columnWidth("app.cpuTime", default: 84, min: 64) }
    private var appThreadsWidth: CGFloat { columnWidth("app.threads", default: 64, min: 48) }
    private var appRunningWidth: CGFloat { columnWidth("app.running", default: 84, min: 64) }
    private var appWakeupsWidth: CGFloat { columnWidth("app.wakeups", default: 68, min: 52) }
    private var appFixedWidths: [CGFloat] { [appCPUWidth, appPeakWidth, appMemoryWidth, appCPUTimeWidth, appThreadsWidth, appRunningWidth, appWakeupsWidth] }
    private var appNameWidth: CGFloat {
        if let saved = savedColumnWidths["app.name"] { return max(80, CGFloat(saved)) }
        return max(80, width - appFixedWidths.reduce(0, +) - CGFloat(appFixedWidths.count + 1) * tableColumnGap)
    }
    private var appColumns: [TableColumn] {
        [
            TableColumn(id:"app.name", title:"Application", width:appNameWidth, minWidth:80),
            TableColumn(id:"app.cpu", title:"CPU", width:appCPUWidth, minWidth:48, alignment:.trailing),
            TableColumn(id:"app.peak", title:"Peak", width:appPeakWidth, minWidth:48, alignment:.trailing),
            TableColumn(id:"app.memory", title:"Memory", width:appMemoryWidth, minWidth:56, alignment:.trailing),
            TableColumn(id:"app.cpuTime", title:"CPU time", width:appCPUTimeWidth, minWidth:64, alignment:.trailing),
            TableColumn(id:"app.threads", title:"Threads", width:appThreadsWidth, minWidth:48, alignment:.trailing),
            TableColumn(id:"app.running", title:"Running", width:appRunningWidth, minWidth:64, alignment:.trailing),
            TableColumn(id:"app.wakeups", title:"Wake/s", width:appWakeupsWidth, minWidth:52, alignment:.trailing)
        ]
    }
    private func swapLabel(_ system: SystemReading?) -> String {
        guard let used = system?.swapUsed else { return "—" }
        if used < 0.05 { return "None" }
        return used >= 1024 ? number(used/1024, 1)+" GiB" : number(used, 0)+" MiB"
    }
    private func memoryLabel(_ mebibytes: Double) -> String {
        mebibytes >= 1024 ? number(mebibytes/1024, 1)+" GiB" : number(mebibytes, 0)+" MiB"
    }
    private func coreNote(_ system: SystemReading) -> String? {
        if system.performanceCores > 0 && system.efficiencyCores > 0 {
            return "\(system.performanceCores) performance, \(system.efficiencyCores) efficiency"
        }
        return system.cores == system.physicalCores ? nil : "\(system.cores) logical"
    }
    private var activeColumns: [TableColumn] {
        switch domain {
        case .system: return appColumns
        case .audio: return audioColumns
        case .midi: return midiColumns
        case .usb: return usbColumns
        }
    }
    private var tableContentWidth: CGFloat {
        let columns = activeColumns
        guard !columns.isEmpty else { return width }
        let gaps = CGFloat(columns.count) * tableColumnGap
        let pad: CGFloat = domain == .midi ? 8 : 0
        return columns.map(\.width).reduce(0, +) + gaps + pad
    }
    private var contentWidth: CGFloat { max(width, tableContentWidth) }
    var viewportHeight: CGFloat = 0
    var scrollerSize: CGFloat = 0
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
    @AppStorage("signal.hiddenInstruments") private var hiddenInstrumentsJSON = "[]"
    private var hiddenInstruments: Set<String> {
        Set((try? JSONDecoder().decode([String].self, from: Data(hiddenInstrumentsJSON.utf8))) ?? [])
    }
    private func setInstrumentHidden(_ name: String, _ hidden: Bool) {
        var names = hiddenInstruments
        if hidden { names.insert(name) } else { names.remove(name) }
        if let data = try? JSONEncoder().encode(names.sorted()), let value = String(data:data, encoding:.utf8) {
            hiddenInstrumentsJSON = value
        }
    }
    private func instrumentSection(_ all: [InstrumentReading]) -> some View {
        let hidden = hiddenInstruments
        let visible = all.filter { !hidden.contains($0.name) }
        let names = Array(Set(all.map(\.name)).union(hidden)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let cpuWidth: CGFloat = 64, memoryWidth: CGFloat = 80
        let nameWidth = max(100, width - cpuWidth - memoryWidth - tableColumnGap * 2)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("INSTRUMENTS").font(plex(10)).foregroundStyle(idle)
                if !names.isEmpty {
                    Menu {
                        ForEach(names, id: \.self) { name in
                            Toggle(name, isOn: Binding(get: { !hiddenInstruments.contains(name) }, set: { setInstrumentHidden(name, !$0) }))
                        }
                        if !hidden.isEmpty { Button("Show all apps") { hiddenInstrumentsJSON = "[]" } }
                    } label: { MIDIFilterLabel() }
                    .menuStyle(.borderlessButton).fixedSize().help("Show or hide apps sending audio")
                }
            }
            .padding(.bottom, 8)
            VStack(spacing: 7) {
                HStack(spacing: tableColumnGap) {
                    Text("App").frame(width: nameWidth, alignment: .leading)
                    Text("CPU").frame(width: cpuWidth, alignment: .trailing)
                    Text("Memory").frame(width: memoryWidth, alignment: .trailing)
                }
                .font(plex(12)).foregroundStyle(primary).lineLimit(1)
                Rectangle().fill(faint).frame(height: 1)
            }
            .frame(width: width, alignment: .leading)
            if visible.isEmpty {
                Text(all.isEmpty ? "No app is sending audio right now." : "Every app sending audio is hidden.")
                    .font(plex(12)).foregroundStyle(idle).padding(.vertical, 10)
            }
            ForEach(visible) { r in
                let output = r.devices.isEmpty ? "—" : r.devices.joined(separator: ", ")
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: tableColumnGap) {
                        DeviceName(name: r.name, icon: "pianokeys", tint: active).frame(width: nameWidth, alignment: .leading)
                        ColumnCell(value: r.cpu.map { number($0, 1) + "%" } ?? "—", width: cpuWidth, tint: active, alignment: .trailing)
                        ColumnCell(value: r.memory.map(memoryLabel) ?? "—", width: memoryWidth, tint: active, alignment: .trailing)
                    }
                    .help("\(r.name) is sending audio to \(output). CPU is this app's share of all \(snapshot?.system.cores ?? ProcessInfo.processInfo.processorCount) cores, the same scale as system CPU. Memory is the combined footprint of the app's processes.")
                    OutputPorts(id: r.id, isActive: true, title: "OUTPUT " + output, ports: ["L", "R"], width: max(120, width - 27), meters: meters)
                        .padding(.leading, 27)
                }
                .padding(.vertical, 7)
                .contentShape(Rectangle())
                .contextMenu { Button("Hide app") { setInstrumentHidden(r.name, true) } }
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(.top, 14)
    }
    private func recentlyActive(_ id: String) -> Bool {
        history.suffix(5).contains { ($0.midiSources[id] ?? 0) > 0 }
    }
    let domain: Domain, snapshot: Snapshot?, history: [Sample]
    let meters: AudioMeterModel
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
    private var midiColumns: [TableColumn] {
        var columns = [
            TableColumn(id:"midi.source", title:"Source", width:midiSourceWidth, minWidth:80),
            TableColumn(id:"midi.rate", title:"Msg/s", width:midiRateWidth, minWidth:40, alignment:.trailing)
        ]
        if showMIDIGraphs {
            columns.append(TableColumn(id:"midi.notes", title:"Notes", width:midiNotesWidth, minWidth:48))
            columns.append(TableColumn(id:"midi.cc", title:"CC", width:midiCCWidth, minWidth:48))
        }
        if showMIDIBPM { columns.append(TableColumn(id:"midi.bpm", title:"BPM", width:midiBPMWidth, minWidth:48, alignment:.trailing)) }
        columns.append(TableColumn(id:"midi.jitter", title:"Clock jitter", width:midiClockWidth, minWidth:showFullMIDIJitter ? 160 : 96))
        return columns
    }
    private var midiFilter: some View {
        Menu {
            ForEach(midiRows) { r in
                Toggle(r.name,isOn:Binding(get:{ !hiddenIDs.contains(r.id) },set:{setHidden(r.id,!$0)}))
            }
            if !hiddenIDs.isEmpty { Button("Show all sources") { hiddenJSON="[]" } }
        } label: { MIDIFilterLabel() }
        .menuStyle(.borderlessButton).fixedSize().help("Show or hide MIDI sources")
    }
    private struct MIDIFilterLabel: View {
        @ObservedObject private var themeStore = ThemeStore.shared
        @State private var hover = false
        var body: some View {
            Image(systemName:"line.3.horizontal.decrease.circle")
                .foregroundStyle(hover ? primary : active)
                .onHover { inside in
                    hover = inside
                    if inside { NSCursor.pointingHand.set() }
                    else { NSCursor.arrow.set() }
                }
                .onDisappear { if hover { NSCursor.arrow.set() } }
        }
    }
    private func midiName(_ r:MIDIReading) -> some View {
        DeviceName(name:r.name,icon:sourceIcon(r.name),tint:r.connected && r.subscribed ? active : idle)
    }
    private func activity(_ r:MIDIReading) -> some View {
        ActivityGraph(bins:r.connected && r.subscribed ? r.noteBins : [],histogram:false,scale:1)
            .opacity(r.connected && r.subscribed ? 1 : 0.25)
    }
    private func ccChart(_ r:MIDIReading) -> some View {
        CCValueGraph(values:r.connected && r.subscribed ? r.ccValues : [])
            .opacity(r.connected && r.subscribed ? 1 : 0.25)
    }
    private func jitterValue(_ r:MIDIReading) -> String {
        if let average=r.jitter, r.jitterP95 != nil { return number(average,1) }
        if r.clockSeen && r.connected && r.subscribed { return r.clockStopped ? "STOP" : "…" }
        return "—"
    }
    private func jitterHelp(_ r:MIDIReading) -> String {
        if let average=r.jitter, r.jitterP95 != nil {
            return "average "+number(average,1)+" ms, peak "+number(r.jitterP95,1)+" ms"
        }
        return jitterValue(r)
    }
    @ViewBuilder private func jitter(_ r:MIDIReading) -> some View {
        if let average=r.jitter, let p95=r.jitterP95 {
            JitterMeter(average:average,p95:p95,compact:!showFullMIDIJitter)
        } else {
            Text(showFullMIDIJitter && r.clockSeen && r.connected && r.subscribed ? (r.clockStopped ? "CLOCK STOPPED" : "CLOCK IDLE / ACQUIRING") : jitterValue(r))
                .font(plex(10)).foregroundStyle(idle).lineLimit(1)
        }
    }
    private func midiRowHelp(_ r:MIDIReading) -> String {
        "Clock bytes: \(r.clocks). Unstamped: \(r.missingTimestamp). Coincident timestamps: \(r.coincident). Jitter: \(jitterHelp(r)). \(r.connected ? (r.subscribed ? "Subscribed" : "Subscription unavailable") : "Removed")."
    }
    private func midiRow(_ r:MIDIReading) -> some View {
        let tint=r.connected && r.subscribed ? active : idle
        let rate=r.connected && r.subscribed ? number(r.rate) : "—"
        let rowHelp=midiRowHelp(r)
        return HStack(spacing:tableColumnGap) {
            midiName(r).frame(width:midiSourceWidth,alignment:.leading).help(rowHelp)
            ColumnCell(value:rate,width:midiRateWidth,tint:tint,alignment:.trailing).help(rowHelp)
            if showMIDIGraphs {
                activity(r).frame(width:midiNotesWidth)
                ccChart(r).frame(width:midiCCWidth)
            }
            if showMIDIBPM { ColumnCell(value:number(r.bpm,2),width:midiBPMWidth,tint:tint,alignment:.trailing).help(rowHelp) }
            jitter(r).frame(width:midiClockWidth,alignment:.leading)
                .help(r.jitterP95 == nil ? rowHelp : "Clock timing error over the last 10 seconds. AVG is the average miss from the expected interval. PEAK is the miss that 95% of clock pulses stayed within. 0–2 ms typical, 2–5 elevated, 5–10+ high. This is receive-side timing, not latency inside another app.")
            Spacer(minLength:0).help(rowHelp)
        }
        .padding(.vertical,showFullMIDIJitter ? 6 : 5)
        .padding(.horizontal,4)
        .contextMenu { Button("Hide MIDI source") { setHidden(r.id,true) } }
    }
    private func audioRow(_ r:AudioReading,_ end:Double) -> some View {
        let tint=r.connected ? active : idle
        let period=r.rate.flatMap { rate in r.buffer.map { 1000*Double($0)/max(rate,1) } }
        let rate=r.connected ? r.rate.map { number($0/1000,1)+" kHz" } ?? "—" : "—"
        let buffer=r.connected ? r.buffer.map(String.init) ?? "—" : "—"
        let count=r.listener || r.overloads>0 ? String(r.overloads) : "—"
        return VStack(alignment:.leading,spacing:5) {
            HStack(spacing:tableColumnGap) {
                DeviceName(name:r.name,icon:r.outputs == 0 ? "mic" : "hifispeaker",tint:tint).frame(width:audioDeviceWidth,alignment:.leading)
                ColumnCell(value:r.state,width:audioStateWidth,tint:tint)
                Spacer(minLength:0)
            }
            .help("I/O: \(r.inputs.map(String.init) ?? "—") / \(r.outputs.map(String.init) ?? "—"). Buffer period: \(number(period,2)) ms. Output latency: \(r.latency.map(String.init) ?? "—") frames; safety offset: \(r.safety.map(String.init) ?? "—") frames. Overload listener: \(r.listener ? "accepted, delivery unverified" : "unavailable").")
            HStack(spacing:12) {
                Text("RATE "+rate);Text("BUFFER "+buffer);Text("OVERLOADS "+count)
                OverloadHistory(times:r.overloadTimes ?? [],end:end,available:r.listener || r.overloads>0)
            }.font(plex(10)).foregroundStyle(tint).frame(width:max(120, width-27),alignment:.leading).padding(.leading,27)
            if r.connected, let ports = r.outputPorts, !ports.isEmpty {
                OutputPorts(id: r.id, isActive: r.isActive, ports: ports, width: max(120, width - 27), meters: meters)
                    .padding(.leading, 27).padding(.top, 4)
            }
        }.padding(.vertical,7)
    }
    private func usbRow(_ entry:USBRow,_ snapshot:Snapshot) -> some View {
        let r=entry.device,tint=r.connected ? active : idle
        let records=snapshot.usb.filter { ($0.portKey ?? $0.id) == (r.portKey ?? r.id) }
        let drops=snapshot.usbStatus == 0 ? r.disconnects.map(String.init) ?? "—" : "—"
        return VStack(alignment:.leading,spacing:5) {
            HStack(spacing:tableColumnGap) {
                DeviceName(name:r.name,icon:r.hub ? "point.3.connected.trianglepath.dotted" : "cable.connector",tint:tint,depth:entry.depth,truncation:.tail).frame(width:usbNameWidth,alignment:.leading)
                if !compact {
                    ColumnCell(value:r.brandLabel,width:usbBrandWidth,tint:tint)
                }
                ColumnCell(value:r.connected ? r.speedLabel : "—",width:usbSpeedWidth,tint:tint)
                ColumnCell(value:r.connected ? r.speedRate : "—",width:usbRateWidth,tint:tint,alignment:.trailing)
                if usbWide {
                    ColumnCell(value:r.specification,width:usbSpecWidth,tint:tint,alignment:.trailing)
                }
                ColumnCell(value:r.connected ? "Connected" : "Removed",width:usbStateWidth,tint:tint)
                if !compact {
                    USBHistory(records:records,end:snapshot.time).frame(width:usbHistoryWidth)
                    ColumnCell(value:drops,width:usbRemovalsWidth,tint:tint,alignment:.trailing)
                }
                Spacer(minLength:0)
            }
            if compact || !usbWide {
                HStack(spacing:12) {
                    if compact {
                        Text(r.brandLabel)
                    }
                    if !usbWide {
                        Text("USB "+r.specification)
                    }
                    if compact {
                        Text("REMOVALS "+drops)
                        USBHistory(records:records,end:snapshot.time)
                    }
                }.font(plex(10)).foregroundStyle(tint).padding(.leading,27)
            }
        }.padding(.vertical,6)
        .help("Manufacturer: \(r.manufacturer ?? "—"). Negotiated speed: \(r.speedDetail). USB \(r.specification). VID:PID \(r.identifiers). Location \(r.locationLabel). Removals per hour: \(number(r.disconnectsPerHour,1)). Connection duration: \(r.observedSeconds.map(duration) ?? "—").")
    }
    private func swapHelp(_ system: SystemReading) -> String {
        let total = system.swapTotal ?? 0
        if total < 0.05 { return "Swap is disk space macOS uses when RAM cannot hold the working set. None is allocated right now. This is separate from memory pressure." }
        return "Swap used out of \(memoryLabel(total)) allocated. Swap is separate from memory pressure: pressure is the kernel stress level, and swap can be in use while pressure is still Normal."
    }
    private func systemCards(_ s: Snapshot) -> some View {
        let cores = s.system.physicalCores > 0 ? s.system.physicalCores : s.system.cores
        let coreSummary = coreNote(s.system).map { "\(cores) cores · \($0)" } ?? "\(cores) cores"
        let shortCoreSummary = s.system.performanceCores > 0 && s.system.efficiencyCores > 0
            ? "\(cores) cores · \(s.system.performanceCores)P \(s.system.efficiencyCores)E" : coreSummary
        let stacked = width < 440
        let chartWidth = stacked ? width : (width - 8) / 2
        let cpuNote = textWidth(coreSummary, 10) + 20 <= chartWidth ? coreSummary : shortCoreSummary
        let smallCount = width >= 720 ? 4 : (width >= 280 ? 2 : 1)
        let smallColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: smallCount)
        let chartLayout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return VStack(alignment: .leading, spacing: 8) {
            chartLayout {
                SystemMetricCard(
                    title: "CPU",
                    value: s.system.cpu.map { number($0, 1) + "%" } ?? "—",
                    note: cpuNote,
                    points: history.suffix(65).map { ($0.time, $0.cpu.map { $0 / 100 }) },
                    end: s.time
                )
                .help("Share of all \(s.system.cores) cores over the last second. 100% means every core is busy. \(coreSummary).")
                SystemMetricCard(
                    title: "MEMORY",
                    value: s.system.memory.map { number($0, 1) + " GiB" } ?? "—",
                    note: "of \(number(s.system.ram, 0)) GiB",
                    points: history.suffix(65).map { ($0.time, $0.memory.map { $0 / max(s.system.ram, 1) }) },
                    end: s.time
                )
                .help("Approximate memory in use: active, wired, and compressed pages, out of \(number(s.system.ram, 0)) GiB installed.")
            }
            LazyVGrid(columns: smallColumns, spacing: 8) {
                SystemMetricCard(title: "SWAP", value: swapLabel(s.system), note: "separate from pressure")
                    .help(swapHelp(s.system))
                SystemMetricCard(title: "PRESSURE", value: s.system.pressure, note: "kernel stress")
                    .help("Memory pressure is the kernel stress level: Normal, Warning, or Critical. It is separate from swap.")
                SystemMetricCard(title: "THERMAL", value: s.system.thermal)
                    .help("Thermal state reported by the system.")
                SystemMetricCard(title: "CPU PEAK", value: number(s.system.peak, 1) + "%", note: "this session")
                    .help("Highest system CPU observed in this session. The scale matches CPU.")
            }
        }
        .frame(width: width, alignment: .leading)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            if let s=snapshot {
                switch domain {
                case .system:
                    systemCards(s)
                    Text("APPLICATIONS").font(plex(10)).foregroundStyle(idle).padding(.top,6)
                    TableHeader(columns:appColumns, onResize:saveColumnWidth, onFit:fitColumn)
                    if s.system.applications.isEmpty {
                        Text("No application is using enough CPU or memory to list yet.").font(plex(12)).foregroundStyle(idle)
                    } else {
                        ForEach(s.system.applications) { app in
                            HStack(spacing:tableColumnGap) {
                                Text(app.name).font(plex(12)).foregroundStyle(active).lineLimit(1).truncationMode(.middle)
                                    .frame(width:appNameWidth,alignment:.leading)
                                ColumnCell(value:app.cpu.map{number($0,1)+"%"} ?? "—",width:appCPUWidth,tint:active,alignment:.trailing)
                                ColumnCell(value:app.peak.map{number($0,1)+"%"} ?? "—",width:appPeakWidth,tint:active,alignment:.trailing)
                                ColumnCell(value:memoryLabel(app.memory),width:appMemoryWidth,tint:active,alignment:.trailing)
                                ColumnCell(value:app.cpuTime.map(duration) ?? "—",width:appCPUTimeWidth,tint:active,alignment:.trailing)
                                ColumnCell(value:String(app.threads),width:appThreadsWidth,tint:active,alignment:.trailing)
                                ColumnCell(value:app.running.map(duration) ?? "—",width:appRunningWidth,tint:active,alignment:.trailing)
                                ColumnCell(value:app.wakeups.map{number($0, $0 >= 10 ? 0 : 1)} ?? "—",width:appWakeupsWidth,tint:active,alignment:.trailing)
                                Spacer(minLength:0)
                            }.padding(.vertical,7)
                            .help("\(app.name): \(app.cpu.map{number($0,1)+"% CPU"} ?? "CPU available on the next sample"), peak \(app.peak.map{number($0,1)+"%"} ?? "—") over the last minute, \(memoryLabel(app.memory)) footprint, CPU time \(app.cpuTime.map(duration) ?? "—"), \(app.threads) threads, running \(app.running.map(duration) ?? "—"), \(app.wakeups.map{number($0, 1)+" idle wakeups per second"} ?? "wakeups available on the next sample"). CPU and peak are this app's share of all \(s.system.cores) cores, the same scale as system CPU.")
                        }
                    }
                case .audio:
                    TableHeader(columns:audioColumns, onResize:saveColumnWidth, onFit:fitColumn)
                    ForEach(audioRows.filter { !hideIdle || $0.isActive || $0.overloads>0 }) { audioRow($0,s.time) }
                    if s.audioStatus != 0 { Text("CoreAudio inventory unavailable (\(s.audioStatus)).").font(plex(11)).foregroundStyle(active) }
                    instrumentSection(s.instruments ?? [])
                case .midi:
                    TableHeader(columns:midiColumns,firstAccessory:AnyView(midiFilter), onResize:saveColumnWidth, onFit:fitColumn)
                        .padding(.horizontal,4)
                    ForEach(midiRows.filter { !hiddenIDs.contains($0.id) && (!hideIdle || recentlyActive($0.id)) }) { row in
                        midiRow(row)
                    }
                    if s.midiStatus != 0 { Text("CoreMIDI subscription unavailable (\(s.midiStatus)).").font(plex(11)).foregroundStyle(active) }
                case .usb:
                    TableHeader(columns:usbColumns, onResize:saveColumnWidth, onFit:fitColumn)
                    ForEach(usbRows) { usbRow($0,s) }
                    if s.usbStatus != 0 { Text("USB notifications unavailable (\(s.usbStatus)).").font(plex(11)).foregroundStyle(active) }
                }
            } else { Text("Waiting for observations").font(plex(13)).foregroundStyle(idle) }
        }.padding(.vertical,7).frame(width:contentWidth,alignment:.topLeading)
        .id(domain.rawValue)
        .padding(.horizontal,12)
        .frame(minWidth:width+24, minHeight:max(0, viewportHeight - (overflowsHorizontally ? scrollerSize : 0)), alignment:.topLeading)
        .background(OverflowScrollers(page: domain.rawValue, overflowX: overflowsHorizontally))
    }
    private var overflowsHorizontally: Bool { contentWidth > width + 1 }
}

// Lives outside the panes that get rebuilt, so a replaced pane can't switch metering off.
private struct MeterHost: ViewModifier {
    let meters: AudioMeterModel
    let visible: Bool
    func body(content: Content) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .allowsHitTesting(false)
                .onAppear { meters.setVisible(visible) }
                .onChange(of: visible) { meters.setVisible($0) }
            content
        }
    }
}

struct Dashboard: View {
    @StateObject private var model = MonitorModel()
    @ObservedObject private var themes = ThemeStore.shared
    @State private var meters = AudioMeterModel()
    @AppStorage("signal.selectedDomain") private var selected = Domain.midi
    @AppStorage("signal.eventsOpen") private var showEvents = true
    @AppStorage("signal.hideIdle") private var hideIdle = false
    @AppStorage("signal.sidebarWidth") private var sidebarWidth = 162.0
    @AppStorage("signal.eventLogHeight") private var eventLogHeight = 145.0
    @State private var sidebarDragStart: CGFloat?
    @State private var logDragStart: CGFloat?
    private let collapsedSidebarWidth: CGFloat = 42
    private let expandedSidebarWidth: CGFloat = 120
    private func sidebarCollapsed(_ width: CGFloat) -> Bool { width < 96 }
    private func clampedSidebarWidth(_ width: CGFloat, window: CGFloat) -> CGFloat {
        let maxWidth = max(collapsedSidebarWidth, min(320, window - 280))
        return min(maxWidth, max(collapsedSidebarWidth, width))
    }
    private func applySidebarWidth(_ width: CGFloat, window: CGFloat, snap: Bool) {
        var next = clampedSidebarWidth(width, window: window)
        if snap { next = next < 96 ? collapsedSidebarWidth : max(expandedSidebarWidth, next) }
        sidebarWidth = Double(next)
    }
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
                let disconnects=s.usbDisconnects ?? Dictionary(grouping:s.usb, by:{ $0.portKey ?? $0.id }).values.reduce(0) { $0 + ($1.first?.disconnects ?? 0) }
                value=s.usbStatus != 0 ? "Unavailable" : disconnects == 1 ? "1 disconnect" : "\(disconnects) disconnects"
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
            HStack(spacing:18) {
                EventLogToggle(visible:visible, count:model.current?.events.count ?? 0) {
                    showEvents.wrappedValue.toggle()
                }
                HeaderControl(title:"Clear events", enabled:!(model.current?.events.isEmpty ?? true)) {
                    model.clearEvents()
                }
                .help("Clear the event log")
                Spacer()
            }.padding(10)
            if visible {
                ScrollViewReader { proxy in
                    ScrollView {
                      LazyVStack(alignment:.leading,spacing:6) {
                        ForEach(Array((model.current?.events ?? []).reversed())) { e in
                            HStack(alignment:.top,spacing:16) {
                                Text(clockTime(e.time)).frame(width:72,alignment:.leading).foregroundStyle(idle)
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
            let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            let paneWidth = max(0, geo.size.width - scroller)
            ScrollView([.horizontal,.vertical], showsIndicators: true) {
                Details(width:max(0,paneWidth-24), viewportHeight:geo.size.height, scrollerSize:scroller,
                        domain:selected,snapshot:model.current,history:model.history,meters:meters)
            }
            .scrollIndicators(.visible)
        }.background(bg)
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

    private func live(size: CGFloat = 12) -> some View {
        HStack(spacing: size) {
            CaptureControl(state: model.captureState, ready: model.current != nil,
                           sessionTime: model.current?.time ?? 0, captureTime: model.captureElapsed, size: size) {
                model.captureTapped()
            }
            SettingsButton(size: size)
        }
    }

    @ViewBuilder private func captureStatus(size: CGFloat = 12) -> some View {
        if let message = model.exportStatus {
            if let url = model.exportURL {
                HeaderControl(title: message, size: size) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .lineLimit(1).truncationMode(.middle).help("\(message). Show the saved capture in Finder.")
            } else {
                Text(message).font(plex(size)).foregroundStyle(active).lineLimit(1).truncationMode(.tail).help(message)
            }
        }
    }

    private func sidebar(_ mode: LayoutMode) -> some View {
        VStack(spacing:2) {
            ForEach(Domain.allCases,id:\.self) { domain in
                card(domain,mode:mode)
            }
        }.padding(.vertical,4)
    }

    private func workspaceContent(window: CGFloat) -> some View {
        let width = clampedSidebarWidth(CGFloat(sidebarWidth), window: window)
        let cardMode: LayoutMode = sidebarCollapsed(width) ? .compact : .full
        return HStack(spacing:0) {
            ScrollView(.vertical,showsIndicators:false) { sidebar(cardMode) }
                .frame(width:width).background(panel)
            SidebarDivider(
                onChanged: { translation in
                    if sidebarDragStart == nil { sidebarDragStart = width }
                    applySidebarWidth((sidebarDragStart ?? width) + translation, window: window, snap: false)
                },
                onEnded: {
                    applySidebarWidth(CGFloat(sidebarWidth), window: window, snap: true)
                    sidebarDragStart = nil
                }
            ).frame(width:8).frame(maxHeight:.infinity)
            detailPane
        }
    }

    private func clampedLogHeight(_ height: CGFloat, windowHeight: CGFloat) -> CGFloat {
        let available = max(240, windowHeight - 35)
        return min(max(90, height), max(90, available - 150))
    }
    private func workspace(window: CGFloat, height: CGFloat) -> some View {
        let log = $showEvents
        let logHeight = clampedLogHeight(CGFloat(eventLogHeight), windowHeight: height)
        return VStack(spacing:0) {
            HStack(spacing:0) {
                HStack(spacing:10) {
                    Text("SIGNAL").font(plex(15).bold())
                    Text("v\(appVersion)").foregroundStyle(active)
                }.fixedSize()
                HStack(spacing:18) {
                    if selected == .usb {
                        HeaderControl(title:"Refresh") { model.clearRemovedUSB() }
                            .help("Refresh the USB list and remove devices that are no longer connected. Session disconnect totals stay.")
                    }
                    if selected == .midi {
                        HeaderControl(title:"Refresh") { model.refreshMIDI() }
                            .help("Refresh the MIDI source list and remove sources that are no longer connected.")
                    }
                    if selected == .audio || selected == .midi {
                        HeaderControl(title: hideIdle ? "Show idle" : "Hide idle") { hideIdle.toggle() }
                            .help(selected == .audio ? "Hide or show audio devices that are not running." : "Hide or show MIDI sources with no recent activity.")
                    }
                }
                .padding(.leading,22).fixedSize()
                Spacer(minLength:20)
                if model.exportStatus != nil {
                    captureStatus().padding(.trailing,20).layoutPriority(1)
                }
                live().fixedSize()
            }.padding(.horizontal,10).frame(height:34)
            Divider()
            if log.wrappedValue {
                workspaceContent(window: window).frame(maxHeight:.infinity)
                LogDivider(
                    onChanged: { translation in
                        if logDragStart == nil { logDragStart = logHeight }
                        eventLogHeight = Double(clampedLogHeight((logDragStart ?? logHeight) + translation, windowHeight: height))
                    },
                    onEnded: { logDragStart = nil }
                ).frame(height:8).frame(maxWidth:.infinity)
                logPane(log).frame(height:logHeight)
            } else {
                workspaceContent(window: window)
                Divider()
                logPane(log).frame(height:36)
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let mode = LayoutMode.forWidth(geo.size.width)
            VStack(spacing:0) {
                if let message = model.error {
                    Text(message).font(plex(11)).lineLimit(1).help(message)
                }
                if mode == .monitor {
                    HStack(spacing:0) {
                        HStack(spacing:8) {
                            Text("SIGNAL").font(plex(14).bold()).lineLimit(1)
                            Text("v\(appVersion)").foregroundStyle(active).lineLimit(1).fixedSize()
                        }
                        Spacer(minLength:6)
                    }.padding(.horizontal,8).frame(height:32)
                    Divider()
                    ScrollView { sidebar(mode) }
                    Divider()
                    HStack(spacing:12) { live(size: 10).fixedSize(); Spacer(minLength:0); captureStatus(size: 10).layoutPriority(1) }.font(plex(10)).padding(8)
                } else {
                    workspace(window: geo.size.width, height: geo.size.height)
                }
            }.font(plex(12)).foregroundStyle(primary).background(bg)
            .modifier(MeterHost(meters: meters, visible: mode != .monitor && selected == .audio))
        }.frame(minWidth:190,minHeight:370)
        .onDisappear { meters.setVisible(false) }
        .onAppear { model.meters = meters; model.start() }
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
    func applicationWillFinishLaunching(_ notification: Notification) { ThemeStore.shared.applyAppearance() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { SignalStop() }
}
@main struct SIGNALApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        WindowGroup("SIGNAL") {
            Dashboard().background(Color.clear)
        }
        .defaultSize(width:960,height:580)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing:.newItem) {} }
        Settings {
            SettingsView()
        }
    }
}

private struct SettingsView: View {
    @ObservedObject private var themes = ThemeStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("APPEARANCE").font(plex(10)).foregroundStyle(idle)
            HStack(spacing: 0) {
                ForEach(AppearanceMode.allCases) { mode in
                    AppearanceOption(mode: mode, selected: themes.mode == mode) { themes.select(mode) }
                }
            }
            .overlay(Rectangle().stroke(faint, lineWidth: 1))
            Text(themes.mode == .system ? "Follows the light or dark appearance set in macOS." : "Always uses the \(themes.mode.name.lowercased()) version of each theme.")
                .font(plex(10)).foregroundStyle(idle)
            Text("THEME").font(plex(10)).foregroundStyle(idle).padding(.top, 8)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(Theme.allCases) { theme in
                    ThemeOption(theme: theme, selected: themes.theme == theme) { themes.select(theme) }
                }
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(bg)
    }
}

private struct AppearanceOption: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let mode: AppearanceMode
    let selected: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(mode.name).font(plex(12))
                .foregroundStyle(selected ? bg : hover ? primary : active)
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(selected ? primary : hover ? grid : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hover = inside
            if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .onDisappear { if hover { NSCursor.arrow.set() } }
        .accessibilityLabel(mode.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ThemeOption: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    let theme: Theme
    let selected: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    ThemeSwatch(variant: theme.light)
                    ThemeSwatch(variant: theme.dark)
                }
                .overlay(Rectangle().stroke(faint, lineWidth: 1))
                HStack(spacing: 4) {
                    Text(theme.name).font(plex(12)).foregroundStyle(primary).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? signal(0.92) : faint)
                }
                Text(theme.summary).font(plex(9)).foregroundStyle(idle).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(10)
            .background(selected ? grid : hover ? panel : Color.clear)
            .overlay(Rectangle().stroke(selected ? active : faint, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hover = inside
            if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .onDisappear { if hover { NSCursor.arrow.set() } }
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ThemeSwatch: View {
    let variant: ThemeVariant
    var body: some View {
        let bar = variant.signal(0.62).color
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(variant.shade(0.92).color).frame(width: 22, height: 3)
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    Rectangle().fill(i < 3 ? bar : variant.shade(0.2).color).frame(width: 5, height: 6)
                }
            }
            Rectangle().fill(variant.shade(0.5).color).frame(width: 14, height: 3)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(variant.background.color)
    }
}

