import UIKit
import Metal

// One sampler per presenter. Metal callbacks may arrive off the main thread.
final class EclipseFrameTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var intervals = [Double](repeating: 0, count: 3000)
    private var count = 0
    private var cursor = 0
    private var last = 0.0
    private var cutoff = 0.0

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        cutoff = CACurrentMediaTime()
        last = 0
        cursor = 0
        count = 0
    }

    func record(_ time: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard time.isFinite, time > cutoff, time > last else { return }
        defer { last = time }
        guard last > 0 else { return }
        intervals[cursor] = time - last
        cursor = (cursor + 1) % intervals.count
        count = min(count + 1, intervals.count)
    }

    func readout() -> String {
        lock.lock()
        let samples = Array(intervals.prefix(count))
        let end = last
        let next = cursor
        lock.unlock()
        let sorted = samples.sorted(by: >)
        func rate(_ n: Int) -> String {
            guard n > 0 else { return "--" }
            return String(format: "%.1f", Double(n) / sorted.prefix(n).reduce(0, +))
        }
        var elapsed = 0.0
        var recent = 0
        while recent < samples.count && elapsed < 1 {
            elapsed += samples[(next + samples.count - 1 - recent) % samples.count]
            recent += 1
        }
        let fps = samples.isEmpty ? "--" : CACurrentMediaTime() - end >= 1 ? "0.0" : String(format: "%.1f", Double(recent) / max(0.001, elapsed))
        return "FPS \(fps)   AVG \(rate(samples.count))\n1% \(rate(samples.count / 100))   0.1% \(rate(samples.count / 1000))"
    }
}

final class EclipseMetalLayer: CAMetalLayer {
    let meter: EclipseFrameTimes? = (UserDefaults.standard.object(forKey: "EclipseFrameMeter") as? Bool ?? true) ? EclipseFrameTimes() : nil

    override func nextDrawable() -> CAMetalDrawable? {
        let drawable = super.nextDrawable()
        if let meter {
            drawable?.addPresentedHandler { frame in
                meter.record(frame.presentedTime)
            }
        }
        return drawable
    }
}

final class StatsHUDView: UILabel {
    private let meter: EclipseFrameTimes
    private var timer: Timer?
    let detailed = UserDefaults.standard.bool(forKey: "EclipseFrameDetails")
    private var nextSample = 0.0
    private var details = ""

    private func refresh() {
        let now = CACurrentMediaTime()
        if detailed && now >= nextSample {
            nextSample = now + 2
            let resources = AppResourceMonitor.shared.sample()
            let heat: String
            switch resources.thermalState {
            case .nominal: heat = "Nominal"
            case .fair: heat = "Fair"
            case .serious: heat = "Serious"
            case .critical: heat = "Critical"
            @unknown default: heat = "?"
            }
            details = String(format: "\nCPU %.0f%%  %lluMB  %@", resources.cpuPercent,
                             resources.residentMemoryBytes / 1048576, heat)
            if let stats = XemuDisplayStatsBridge.shared.sample() {
                details += "\nSubmit \(stats.queueSubmits)+\(stats.auxSubmits)  DL \(stats.surfaceDownloads)  Tex \(stats.textureUploads)"
            }
        }
        text = meter.readout() + details
    }

    init(meter: EclipseFrameTimes) {
        self.meter = meter
        super.init(frame: .zero)
        numberOfLines = detailed ? 4 : 2
        textAlignment = .center
        textColor = .white
        font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        backgroundColor = UIColor.black.withAlphaComponent(0.65)
        layer.cornerRadius = 6
        clipsToBounds = true
        isUserInteractionEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(resetMeter),
            name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func resetMeter() { meter.reset() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        meter.reset()
        refresh()
        let tick = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.refresh()
        }
        tick.tolerance = 0.05
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
    }
}
