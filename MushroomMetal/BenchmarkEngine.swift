import Combine
import Foundation
import QuartzCore

struct LiveBenchmarkMetrics: Sendable {
    var currentFPS: Double?
    var averageFPS: Double?
    var onePercentLowFPS: Double?
    var frameTimeMs: Double?
    var cpuFrameTimeMs: Double?
    var gpuTimeMs: Double?
    var drawableSize: CGSize = .zero
    var elapsedSeconds: Double = 0
}

final class BenchmarkEngine: NSObject, ObservableObject, MetalRendererDelegate {
    let warmupDurationSeconds = 2

    @Published var selectedPreset: BenchmarkPreset = .standard {
        didSet { renderer?.setPreset(selectedPreset) }
    }
    @Published var selectedResolution: ResolutionScale = .full {
        didSet { renderer?.setResolutionScale(selectedResolution) }
    }
    @Published var selectedDuration: BenchmarkDuration = .thirty
    @Published var selectedMode: BenchmarkMode = .visual
    @Published private(set) var state: BenchmarkRunState = .idle
    @Published private(set) var statusText = "Ready"
    @Published private(set) var liveMetrics = LiveBenchmarkMetrics()
    @Published private(set) var lastResult: BenchmarkResult?
    @Published private(set) var history: [BenchmarkResult] = []
    @Published private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState

    private weak var renderer: MetalRenderer?
    private var timer: Timer?
    private let workerQueue = DispatchQueue(label: "MushroomMetal.Benchmark", qos: .userInitiated)
    private let activityLock = NSLock()
    private var activeRun = false
    private var runID: UUID?
    private var runStartedAt: CFTimeInterval = 0
    private var measurementStartedAt: CFTimeInterval?
    private var previousPresentedTime: Double?
    private var partialFrames: [UInt64: PartialFrame] = [:]
    private var selectedRunMode: BenchmarkMode = .visual
    private var selectedRunPreset: BenchmarkPreset = .standard
    private var selectedRunResolution: ResolutionScale = .full
    private var selectedRunDuration: BenchmarkDuration = .thirty
    private var throughputConfiguration: OffscreenRenderConfiguration?
    private var throughputWorkerRunning = false
    private var observedThermalStates: Set<String> = []

    override init() {
        super.init()
        loadHistory()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(thermalStateDidChange),
            name: ProcessInfo.thermalStateDidChangeNotification,
            object: nil
        )
    }

    deinit {
        timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func attach(renderer: MetalRenderer) {
        self.renderer = renderer
        renderer.delegate = self
        renderer.setPreset(selectedPreset)
        renderer.setResolutionScale(selectedResolution)
    }

    func start() {
        guard state != .warmingUp, state != .measuring else { return }
        guard !throughputWorkerRunning else {
            statusText = "Waiting for the previous GPU workload to stop"
            return
        }
        guard let renderer else {
            state = .failed
            statusText = "Metal renderer is unavailable"
            return
        }
        guard renderer.drawableSize.width > 0, renderer.drawableSize.height > 0 else {
            state = .failed
            statusText = "Drawable is not ready"
            return
        }
        guard thermalState != .critical else {
            state = .thermalStopped
            statusText = "Thermal state is critical"
            return
        }

        selectedRunMode = selectedMode
        selectedRunPreset = selectedPreset
        selectedRunResolution = selectedResolution
        selectedRunDuration = selectedDuration
        renderer.setPreset(selectedRunPreset)
        renderer.setResolutionScale(selectedRunResolution)

        partialFrames.removeAll(keepingCapacity: true)
        liveMetrics = LiveBenchmarkMetrics()
        measurementStartedAt = nil
        previousPresentedTime = nil
        runID = UUID()
        runStartedAt = CACurrentMediaTime()
        observedThermalStates = [thermalStateName]
        setActive(true)
        state = .warmingUp
        statusText = "Warming up"
        startTimer()

        if selectedRunMode == .gpuThroughput {
            renderer.setVisualRenderingPaused(true)
            throughputConfiguration = renderer.makeOffscreenConfiguration()
            throughputWorkerRunning = true
            startThroughputWorker(configuration: throughputConfiguration!)
        }
    }

    func stop() {
        guard state == .warmingUp || state == .measuring else { return }
        setActive(false)
        timer?.invalidate()
        timer = nil

        if selectedRunMode == .visual {
            finishVisual(state: .stopped)
        } else {
            state = .stopped
            statusText = "Stopping GPU workload…"
        }
    }

    func exportLastResultURL() -> URL? {
        guard let data = lastResult?.exportData else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MushroomMetal-\(lastResult?.id.uuidString ?? UUID().uuidString).json")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: Renderer delegate

    func renderer(_ renderer: MetalRenderer, didSubmit frame: RendererFrameSubmission) {
        DispatchQueue.main.async { [weak self] in
            self?.handleSubmit(frame)
        }
    }

    func renderer(_ renderer: MetalRenderer, didComplete frame: RendererGPUCompletion) {
        DispatchQueue.main.async { [weak self] in
            self?.handleCompletion(frame)
        }
    }

    func renderer(_ renderer: MetalRenderer, didPresent frame: RendererPresentation) {
        DispatchQueue.main.async { [weak self] in
            self?.handlePresentation(frame)
        }
    }

    private func handleSubmit(_ frame: RendererFrameSubmission) {
        guard isActive(), selectedRunMode == .visual else { return }
        partialFrames[frame.id, default: PartialFrame(id: frame.id)].cpuFrameTimeMs = frame.cpuFrameTimeMs
        partialFrames[frame.id]?.drawableSize = frame.drawableSize
    }

    private func handleCompletion(_ frame: RendererGPUCompletion) {
        guard isActive(), selectedRunMode == .visual else { return }
        partialFrames[frame.id, default: PartialFrame(id: frame.id)].gpuTimeMs = frame.gpuTimeMs
    }

    private func handlePresentation(_ frame: RendererPresentation) {
        guard isActive(), selectedRunMode == .visual else { return }

        let warmupEnd = runStartedAt + TimeInterval(warmupDurationSeconds)
        if frame.presentedTime < warmupEnd {
            return
        }

        if measurementStartedAt == nil {
            measurementStartedAt = frame.presentedTime
            previousPresentedTime = nil
            state = .measuring
            statusText = "Measuring visual rendering"
        }

        let record = partialFrames[frame.id, default: PartialFrame(id: frame.id)]
        var updated = record
        updated.presentedTime = frame.presentedTime
        updated.drawableSize = frame.drawableSize
        if let previousPresentedTime {
            let duration = (frame.presentedTime - previousPresentedTime) * 1000.0
            if duration.isFinite, duration > 0 {
                updated.frameDurationMs = duration
            }
        }
        previousPresentedTime = frame.presentedTime
        updated.isWarmup = false
        partialFrames[frame.id] = updated
        updateLiveMetrics()

        if let measurementStartedAt,
           frame.presentedTime - measurementStartedAt >= selectedRunDuration.seconds {
            finishVisual(state: .completed)
        }
    }

    // MARK: Thermal state

    @objc private func thermalStateDidChange() {
        let update = { [weak self] in
            guard let self else { return }
            self.applyThermalState(ProcessInfo.processInfo.thermalState)
        }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

    private func applyThermalState(_ newState: ProcessInfo.ThermalState) {
        thermalState = newState
        observedThermalStates.insert(thermalStateName)
        switch thermalState {
        case .nominal:
            if state == .idle { statusText = "Ready" }
        case .fair:
            if state == .warmingUp || state == .measuring { statusText = "Thermal state: Fair" }
        case .serious:
            if state == .warmingUp || state == .measuring { statusText = "Warning: thermal state is Serious" }
        case .critical:
            guard state == .warmingUp || state == .measuring else { return }
            setActive(false)
            timer?.invalidate()
            timer = nil
            if selectedRunMode == .visual {
                finishVisual(state: .thermalStopped)
            } else {
                state = .thermalStopped
                statusText = "Stopped for critical thermal state"
            }
        @unknown default:
            break
        }
    }

    // MARK: Timing workers

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        guard isActive() else { return }
        if selectedRunMode == .visual, let measurementStartedAt,
           CACurrentMediaTime() - measurementStartedAt >= selectedRunDuration.seconds {
            finishVisual(state: .completed)
        }
    }

    private func startThroughputWorker(configuration: OffscreenRenderConfiguration) {
        let runID = self.runID
        workerQueue.async { [weak self, weak renderer] in
            guard let self, let renderer else { return }
            let start = CACurrentMediaTime()
            var didEnterMeasurement = false
            var samples: [FrameTimingSample] = []
            var frameID: UInt64 = 0
            var lastUIUpdate = start
            var gpuTimeSum = 0.0
            var gpuTimeCount = 0

            while self.isActive(), self.runID == runID {
                autoreleasepool {
                    guard let frame = renderer.renderOffscreen(configuration: configuration) else {
                        self.setActive(false)
                        return
                    }
                    let now = CACurrentMediaTime()
                    let elapsed = now - start
                    if elapsed >= TimeInterval(self.warmupDurationSeconds), !didEnterMeasurement {
                        didEnterMeasurement = true
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.isActive() else { return }
                            self.state = .measuring
                            self.statusText = "Measuring GPU throughput"
                        }
                    }

                    if didEnterMeasurement {
                        if elapsed >= TimeInterval(self.warmupDurationSeconds) + self.selectedRunDuration.seconds {
                            self.setActive(false)
                            return
                        }
                        frameID &+= 1
                        samples.append(FrameTimingSample(
                            id: frameID,
                            cpuFrameTimeMs: nil,
                            gpuTimeMs: frame.gpuTimeMs,
                            presentedTime: nil,
                            frameDurationMs: nil,
                            drawableWidth: Int(frame.drawableSize.width.rounded()),
                            drawableHeight: Int(frame.drawableSize.height.rounded()),
                            isWarmup: false,
                            wasDropped: false
                        ))
                        if let gpuTime = frame.gpuTimeMs, gpuTime > 0 {
                            gpuTimeSum += gpuTime
                            gpuTimeCount += 1
                        }
                        if now - lastUIUpdate >= 0.1 {
                            let averageGPU = gpuTimeCount > 0 ? gpuTimeSum / Double(gpuTimeCount) : nil
                            let size = frame.drawableSize
                            let measuredElapsed = max(0, elapsed - TimeInterval(self.warmupDurationSeconds))
                            DispatchQueue.main.async { [weak self] in
                                guard let self, self.isActive(), self.selectedRunMode == .gpuThroughput else { return }
                                self.liveMetrics.gpuTimeMs = averageGPU
                                self.liveMetrics.drawableSize = size
                                self.liveMetrics.elapsedSeconds = measuredElapsed
                            }
                            lastUIUpdate = now
                        }
                    }
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.finishThroughput(samples: samples, configuration: configuration, runID: runID)
            }
        }
    }

    private func finishVisual(state finalState: BenchmarkRunState) {
        guard selectedRunMode == .visual else { return }
        setActive(false)
        timer?.invalidate()
        timer = nil
        state = finalState
        statusText = finalState == .completed ? "Visual benchmark complete" : "Visual benchmark stopped"
        let samples = makeVisualSamples()
        let size = samples.last.map { CGSize(width: $0.drawableWidth, height: $0.drawableHeight) }
            ?? renderer?.drawableSize
            ?? .zero
        save(result: BenchmarkResult.make(
            mode: .visual,
            preset: selectedRunPreset,
            resolutionScale: selectedRunResolution,
            drawableSize: size,
            duration: selectedRunDuration,
            warmupDurationSeconds: warmupDurationSeconds,
            state: finalState,
            thermalState: thermalStateName,
            thermalStatesObserved: observedThermalStates.sorted(),
            terminatedForThermalState: finalState == .thermalStopped,
            device: renderer?.deviceMetadata ?? fallbackDeviceMetadata,
            samples: samples
        ))
    }

    private func finishThroughput(samples: [FrameTimingSample], configuration: OffscreenRenderConfiguration, runID: UUID?) {
        guard selectedRunMode == .gpuThroughput, self.runID == runID else { return }
        throughputWorkerRunning = false
        timer?.invalidate()
        timer = nil
        let finalState: BenchmarkRunState
        switch state {
        case .thermalStopped: finalState = .thermalStopped
        case .stopped: finalState = .stopped
        case .warmingUp: finalState = .failed
        default: finalState = .completed
        }
        state = finalState
        statusText = finalState == .completed ? "GPU throughput benchmark complete" : "GPU throughput benchmark stopped"
        renderer?.setVisualRenderingPaused(false)
        save(result: BenchmarkResult.make(
            mode: .gpuThroughput,
            preset: selectedRunPreset,
            resolutionScale: selectedRunResolution,
            drawableSize: configuration.drawableSize,
            duration: selectedRunDuration,
            warmupDurationSeconds: warmupDurationSeconds,
            state: finalState,
            thermalState: thermalStateName,
            thermalStatesObserved: observedThermalStates.sorted(),
            terminatedForThermalState: finalState == .thermalStopped,
            device: renderer?.deviceMetadata ?? fallbackDeviceMetadata,
            samples: samples
        ))
    }

    private func makeVisualSamples() -> [FrameTimingSample] {
        partialFrames.values
            .filter { !$0.isWarmup && $0.presentedTime != nil }
            .sorted { $0.id < $1.id }
            .map {
                FrameTimingSample(
                    id: $0.id,
                    cpuFrameTimeMs: $0.cpuFrameTimeMs,
                    gpuTimeMs: $0.gpuTimeMs,
                    presentedTime: $0.presentedTime,
                    frameDurationMs: $0.frameDurationMs,
                    drawableWidth: Int($0.drawableSize.width.rounded()),
                    drawableHeight: Int($0.drawableSize.height.rounded()),
                    isWarmup: false,
                    wasDropped: false
                )
            }
    }

    private func updateLiveMetrics() {
        let samples = partialFrames.values
            .filter { !$0.isWarmup && $0.presentedTime != nil }
            .sorted { $0.id < $1.id }
        let durations = samples.compactMap(\.frameDurationMs).filter { $0 > 0 }
        let presented = samples.compactMap(\.presentedTime).sorted()
        let cpu = samples.compactMap(\.cpuFrameTimeMs).filter { $0 > 0 }
        let gpu = samples.compactMap(\.gpuTimeMs).filter { $0 > 0 }

        var next = liveMetrics
        next.drawableSize = samples.last?.drawableSize ?? renderer?.drawableSize ?? .zero
        if let last = durations.last { next.currentFPS = 1000.0 / last; next.frameTimeMs = last }
        if let first = presented.first, let last = presented.last, last > first {
            next.elapsedSeconds = last - first
            next.averageFPS = Double(presented.count) / next.elapsedSeconds
        }
        if !durations.isEmpty {
            let slowCount = max(1, Int(ceil(Double(durations.count) * 0.01)))
            let slowest = durations.sorted(by: >).prefix(slowCount)
            let slowMean = slowest.reduce(0, +) / Double(slowest.count)
            next.onePercentLowFPS = 1000.0 / slowMean
        }
        if !cpu.isEmpty { next.cpuFrameTimeMs = cpu.reduce(0, +) / Double(cpu.count) }
        if !gpu.isEmpty { next.gpuTimeMs = gpu.reduce(0, +) / Double(gpu.count) }
        liveMetrics = next
    }

    // MARK: Persistence and state

    private func save(result: BenchmarkResult) {
        lastResult = result
        history.insert(result, at: 0)
        if history.count > 20 { history.removeLast(history.count - 20) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(history) {
            UserDefaults.standard.set(data, forKey: "MushroomMetal.history")
        }
    }

    private func loadHistory() {
        guard let data = UserDefaults.standard.data(forKey: "MushroomMetal.history") else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        history = (try? decoder.decode([BenchmarkResult].self, from: data)) ?? []
    }

    private func setActive(_ value: Bool) {
        activityLock.lock()
        activeRun = value
        activityLock.unlock()
    }

    private func isActive() -> Bool {
        activityLock.lock()
        let value = activeRun
        activityLock.unlock()
        return value
    }

    private var thermalStateName: String {
        switch thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    private var fallbackDeviceMetadata: DeviceMetadata {
        DeviceMetadata(
            modelIdentifier: "unknown",
            systemModel: "unknown",
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            metalDeviceName: "unknown",
            gpuFamily: nil,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory
        )
    }
}

private struct PartialFrame {
    let id: UInt64
    var cpuFrameTimeMs: Double?
    var gpuTimeMs: Double?
    var presentedTime: Double?
    var frameDurationMs: Double?
    var drawableSize: CGSize = .zero
    var isWarmup = true
}
