import SwiftUI
import ScreenCaptureKit
import CoreGraphics
import ApplicationServices

enum DetectMode: String, CaseIterable, Identifiable {
    case color = "Color match"
    case motion = "Sudden change"
    var id: String { rawValue }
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
    @Published var presses = 0
    @Published var status = "Stopped"

    private var task: Task<Void, Never>?
    private var monitor: Any?

    init() {
        // F8 toggles on/off from anywhere (needs Accessibility permission)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 100 { Task { @MainActor in self?.toggle() } }
        }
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
            var lastPress = Date.distantPast
            let n = 64

            while !Task.isCancelled {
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
                        if let p = prev {
                            var sum = 0
                            for i in stride(from: 0, to: px.count, by: 4) {
                                sum += abs(Int(px[i]) - Int(p[i])) + abs(Int(px[i+1]) - Int(p[i+1])) + abs(Int(px[i+2]) - Int(p[i+2]))
                            }
                            m = Double(sum) / Double(n * n * 3) / 255 * 100
                        }
                        prev = px
                    }
                    metric = m
                    let focused = !onlyRoblox || (NSWorkspace.shared.frontmostApplication?.localizedName ?? "").localizedCaseInsensitiveContains("roblox")
                    if m >= threshold && focused && Date().timeIntervalSince(lastPress) > cooldown {
                        lastPress = Date(); presses += 1
                        let d = delayMs
                        Task { if d > 0 { try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000)) }; self.pressF() }
                    }
                } else {
                    status = "Capture failed (Screen Recording permission?)"
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                try? await Task.sleep(nanoseconds: 8_000_000) // ~60+ checks/sec max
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
            slider("Trigger threshold", $ap.threshold, 0.5...50)
            slider("Region width %", $ap.regionW, 5...100)
            slider("Region height %", $ap.regionH, 5...100)
            slider("Parry delay (ms)", $ap.delayMs, 0...1000)
            slider("Cooldown (s)", $ap.cooldown, 0.1...2)
            Toggle("Only press F while Roblox is the active app", isOn: $ap.onlyRoblox)
            ProgressView(value: min(ap.metric, 50), total: 50) { Text("Live signal: \(ap.metric, specifier: "%.1f") (trigger at \(ap.threshold, specifier: "%.1f"))").font(.caption) }
            HStack {
                Button(ap.running ? "Stop (F8)" : "Start (F8)") { ap.toggle() }.keyboardShortcut(.defaultAction)
                Text("Parries: \(ap.presses)")
                Spacer()
                Text(ap.status).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(20).frame(width: 440)
    }
    func slider(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>) -> some View {
        HStack { Text(t).frame(width: 130, alignment: .leading); Slider(value: v, in: r); Text(String(format: "%.1f", v.wrappedValue)).frame(width: 40) }
    }
}

@main
struct ParryApp: App {
    var body: some Scene { WindowGroup { ContentView() }.windowResizability(.contentSize) }
}
