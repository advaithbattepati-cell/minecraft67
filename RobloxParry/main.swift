import SwiftUI
import ScreenCaptureKit
import CoreGraphics
import ApplicationServices

enum DetectMode: String, CaseIterable, Identifiable {
    case color = "Color match"
    case motion = "Sudden change"
    case learned = "Learned moves"
    var id: String { rawValue }
}

struct Move: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var delayMs: Double = 0       // wait after the template finishes matching before pressing F
    var frames: [[UInt8]]         // grayscale 32x32 frames sampled at ~30 fps
}

@MainActor
final class AutoParry: ObservableObject {
    @Published var running = false
    @Published var mode: DetectMode = .color
    @Published var targetColor: Color = Color(red: 1, green: 0.1, blue: 0.1)
    @Published var tolerance = 60.0          // per-channel color distance
    @Published var threshold = 4.0           // % of pixels (color) or mean diff % (motion)
    @Published var regionW = 40.0            // % of screen width, centered
    @Published var regionH = 40.0            // % of screen height, centered
    @Published var delayMs = 0.0             // wait after detection before pressing F
    @Published var cooldown = 0.4            // seconds between presses
    @Published var onlyRoblox = true
    @Published var metric = 0.0
    @Published var moves: [Move] = []
    @Published var matchThreshold = 8.0      // mean pixel difference %, lower = stricter
    @Published var templateFrames = 12.0     // length of a recorded move, in frames (~30 per second)
    @Published var recordLeft = 0
    @Published var bestMatch = "-"
    private var recordBuf: [[UInt8]] = []
    private static let saveURL: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RobloxParry")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("moves.json")
    }()
    func save() { try? JSONEncoder().encode(moves).write(to: Self.saveURL) }
    @Published var presses = 0
    @Published var status = "Stopped"

    private var task: Task<Void, Never>?
    private var monitor: Any?

    init() {
        // F8 toggles on/off from anywhere (needs Accessibility permission)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 100 { Task { @MainActor in self?.toggle() } }
            if e.keyCode == 101 { Task { @MainActor in self?.startRecording() } }   // F9
        }
        if let d = try? Data(contentsOf: Self.saveURL), let m = try? JSONDecoder().decode([Move].self, from: d) { moves = m }
    }

    /// F9: record the next N frames as a new move. Start first, then press F9 the instant the attack begins.
    func startRecording() {
        guard running, mode == .learned else { status = "Start in 'Learned moves' mode, then press F9"; return }
        recordBuf = []; recordLeft = Int(templateFrames); status = "Recording move…"
    }

    func toggle() { running ? stop() : start() }

    func start() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(opts) else {
            status = "Grant Accessibility permission, then press Start again"; return
        }
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            status = "Grant Screen Recording permission, restart app, press Start"; return
        }
        running = true; status = "Running"; presses = 0
        task = Task { await loop() }
    }

    func stop() {
        running = false; task?.cancel(); task = nil; status = "Stopped"
    }

    private func rgb() -> (Double, Double, Double) {
        let c = NSColor(targetColor).usingColorSpace(.sRGB) ?? .red
        return (Double(c.redComponent) * 255, Double(c.greenComponent) * 255, Double(c.blueComponent) * 255)
    }

    private func downsample(_ img: CGImage, _ n: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: n * n * 4)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                      bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        return ok ? buf : nil
    }

    private func loop() async {
        do {
            let content = try await SCShareableContent.current
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                    ?? content.displays.first else { status = "No display"; running = false; return }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            var prev: [UInt8]? = nil
            var lastFrame = Date.distantPast
            var history: [[UInt8]] = []
            var lastPress = Date.distantPast

            while !Task.isCancelled {
                let n = mode == .learned ? 32 : 64
                if mode == .learned && Date().timeIntervalSince(lastFrame) < 0.033 {
                    try? await Task.sleep(nanoseconds: 3_000_000); continue
                }
                lastFrame = Date()
                let w = Double(display.width) * regionW / 100, h = Double(display.height) * regionH / 100
                let cfg = SCStreamConfiguration()
                cfg.sourceRect = CGRect(x: (Double(display.width) - w) / 2, y: (Double(display.height) - h) / 2, width: w, height: h)
                cfg.width = 128; cfg.height = 128
                cfg.showsCursor = false

                if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
                   let px = downsample(img, n) {
                    var m = 0.0
                    switch mode {
                    case .color:
                        let (tr, tg, tb) = rgb()
                        var hits = 0
                        for i in stride(from: 0, to: px.count, by: 4) {
                            if abs(Double(px[i]) - tr) < tolerance && abs(Double(px[i+1]) - tg) < tolerance && abs(Double(px[i+2]) - tb) < tolerance { hits += 1 }
                        }
                        m = Double(hits) / Double(n * n) * 100
                    case .motion:
                        if let p = prev, p.count == px.count {
                            var sum = 0
                            for i in stride(from: 0, to: px.count, by: 4) {
                                sum += abs(Int(px[i]) - Int(p[i])) + abs(Int(px[i+1]) - Int(p[i+1])) + abs(Int(px[i+2]) - Int(p[i+2]))
                            }
                            m = Double(sum) / Double(n * n * 3) / 255 * 100
                        }
                        prev = px
                    case .learned:
                        var g = [UInt8](repeating: 0, count: n * n)
                        for i in 0..<(n * n) { g[i] = UInt8((Int(px[i*4]) * 77 + Int(px[i*4+1]) * 150 + Int(px[i*4+2]) * 29) >> 8) }
                        history.append(g)
                        if history.count > 30 { history.removeFirst() }
                        if recordLeft > 0 {
                            recordBuf.append(g); recordLeft -= 1
                            if recordLeft == 0 {
                                moves.append(Move(name: "Move \(moves.count + 1)", frames: recordBuf)); save()
                                status = "Recorded. Name it and set its delay."
                                history.removeAll()
                            }
                        } else {
                            var best = (name: "-", score: 100.0, delay: 0.0)
                            for mv in moves where history.count >= mv.frames.count {
                                let k = mv.frames.count
                                var sum = 0
                                for f in 0..<k {
                                    let live = history[history.count - k + f], tpl = mv.frames[f]
                                    for j in 0..<(n * n) { sum += abs(Int(live[j]) - Int(tpl[j])) }
                                }
                                let score = Double(sum) / Double(k * n * n) / 255 * 100
                                if score < best.score { best = (mv.name, score, mv.delayMs) }
                            }
                            bestMatch = String(format: "%@ (%.1f)", best.name, best.score)
                            m = 100 - best.score   // higher = closer match
                            let focused = !onlyRoblox || (NSWorkspace.shared.frontmostApplication?.localizedName ?? "").localizedCaseInsensitiveContains("roblox")
                            if best.score <= matchThreshold && focused && Date().timeIntervalSince(lastPress) > cooldown {
                                lastPress = Date(); presses += 1
                                let d = best.delay
                                Task { if d > 0 { try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000)) }; self.pressF() }
                                history.removeAll()
                            }
                        }
                    }
                    metric = m
                    let focused = !onlyRoblox || (NSWorkspace.shared.frontmostApplication?.localizedName ?? "").localizedCaseInsensitiveContains("roblox")
                    if mode != .learned && m >= threshold && focused && Date().timeIntervalSince(lastPress) > cooldown {
                        lastPress = Date(); presses += 1
                        let d = delayMs
                        Task { if d > 0 { try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000)) }; self.pressF() }
                    }
                } else {
                    status = "Capture failed (Screen Recording permission?)"
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                if mode != .learned { try? await Task.sleep(nanoseconds: 8_000_000) }
            }
        } catch {
            status = "Error: \(error.localizedDescription)"; running = false
        }
    }

    private func pressF() {
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(keyboardEventSource: src, virtualKey: 3, keyDown: true)?.post(tap: .cghidEventTap)
        usleep(20_000)
        CGEvent(keyboardEventSource: src, virtualKey: 3, keyDown: false)?.post(tap: .cghidEventTap)
    }

    /// Sample the center-pixel color of the region after a short delay so you can aim at the attack indicator.
    func calibrate() {
        status = "Hover the attack indicator at screen center… 3s"
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let content = try? await SCShareableContent.current,
                  let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { return }
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = CGRect(x: Double(d.width) / 2 - 2, y: Double(d.height) / 2 - 2, width: 4, height: 4)
            cfg.width = 4; cfg.height = 4; cfg.showsCursor = false
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg),
               let px = downsample(img, 4) {
                targetColor = Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255)
                status = running ? "Running" : "Color set"
            }
        }
    }
}

struct ContentView: View {
    @StateObject var ap = AutoParry()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Roblox Auto-Parry").font(.title2.bold())
            Picker("Detect", selection: $ap.mode) { ForEach(DetectMode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            if ap.mode == .color {
                HStack { ColorPicker("Trigger color", selection: $ap.targetColor); Button("Pick from screen center") { ap.calibrate() } }
                slider("Color tolerance", $ap.tolerance, 5...150)
            }
            if ap.mode == .learned {
                slider("Match strictness", $ap.matchThreshold, 1...25)
                slider("Move length (frames)", $ap.templateFrames, 6...24)
                Text("1) Start, 2) have someone use a move on you / a dummy, press F9 the moment it begins, 3) set its delay so F lands in the parry window.").font(.caption).foregroundStyle(.secondary)
                Text("Best match now: \(ap.bestMatch)").font(.caption)
                ForEach($ap.moves) { $mv in
                    HStack {
                        TextField("Name", text: $mv.name).frame(width: 110)
                        Slider(value: $mv.delayMs, in: 0...1000)
                        Text("\(Int(mv.delayMs))ms").frame(width: 55)
                        Button("✕") { ap.moves.removeAll { $0.id == mv.id } }
                    }
                }
            } else {
                slider("Trigger threshold", $ap.threshold, 0.5...50)
            }
            slider("Region width %", $ap.regionW, 5...100)
            slider("Region height %", $ap.regionH, 5...100)
            if ap.mode != .learned { slider("Parry delay (ms)", $ap.delayMs, 0...1000) }
            slider("Cooldown (s)", $ap.cooldown, 0.1...2)
            Toggle("Only press F while Roblox is the active app", isOn: $ap.onlyRoblox)
            ProgressView(value: min(ap.metric, 50), total: 50) { Text("Live signal: \(ap.metric, specifier: "%.1f") (trigger at \(ap.threshold, specifier: "%.1f"))").font(.caption) }
            HStack {
                Button(ap.running ? "Stop (F8)" : "Start (F8)") { ap.toggle() }.keyboardShortcut(.defaultAction)
                Text("Parries: \(ap.presses)")
                Spacer()
                Text(ap.status).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(20).frame(width: 480)
        .onChange(of: ap.moves) { ap.save() }
    }
    func slider(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>) -> some View {
        HStack { Text(t).frame(width: 130, alignment: .leading); Slider(value: v, in: r); Text(String(format: "%.1f", v.wrappedValue)).frame(width: 40) }
    }
}

@main
struct ParryApp: App {
    var body: some Scene { WindowGroup { ContentView() }.windowResizability(.contentSize) }
}
