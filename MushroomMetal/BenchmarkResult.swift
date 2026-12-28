import Foundation

struct FrameTimingSample: Codable, Identifiable, Sendable {
    let id: UInt64
    let cpuFrameTimeMs: Double?
    let gpuTimeMs: Double?
    let presentedTime: Double?
    let frameDurationMs: Double?
    let drawableWidth: Int
    let drawableHeight: Int
    let isWarmup: Bool
    let wasDropped: Bool
}

struct BenchmarkMetrics: Codable, Sendable {
    var frameCount: Int = 0
    var averageFPS: Double?
    var onePercentLowFPS: Double?
    var averageFrameTimeMs: Double?
    var averageCPUFrameTimeMs: Double?
    var averageGPUTimeMs: Double?
    var gpuWorkRate: Double?
    var elapsedSeconds: Double = 0
}

struct DeviceMetadata: Codable, Sendable {
    let modelIdentifier: String
    let systemModel: String
    let operatingSystem: String
    let metalDeviceName: String
    let gpuFamily: String?
    let physicalMemoryBytes: UInt64
}

struct BenchmarkResult: Codable, Identifiable, Sendable {
    let id: UUID
    let createdAt: Date
    let mode: BenchmarkMode
    let preset: BenchmarkPreset
    let resolutionScale: ResolutionScale
    let drawableWidth: Int
    let drawableHeight: Int
    let iterations: Int
    let raySteps: Int
    let requestedDurationSeconds: Int
    let warmupDurationSeconds: Int
    let state: BenchmarkRunState
    let thermalState: String
    let thermalStatesObserved: [String]
    let terminatedForThermalState: Bool
    let shaderBaseline: String
    let shaderPortVersion: String
    let device: DeviceMetadata
    let metrics: BenchmarkMetrics
    let samples: [FrameTimingSample]

    static func make(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        mode: BenchmarkMode,
        preset: BenchmarkPreset,
        resolutionScale: ResolutionScale,
        drawableSize: CGSize,
        duration: BenchmarkDuration,
        warmupDurationSeconds: Int,
        state: BenchmarkRunState,
        thermalState: String,
        thermalStatesObserved: [String],
        terminatedForThermalState: Bool,
        device: DeviceMetadata,
        samples: [FrameTimingSample]
    ) -> BenchmarkResult {
        let validPresented = samples.compactMap(\.presentedTime).filter { $0 > 0 }.sorted()
        let durations = samples.compactMap(\.frameDurationMs).filter { $0.isFinite && $0 > 0 }
        let cpuTimes = samples.compactMap(\.cpuFrameTimeMs).filter { $0.isFinite && $0 > 0 }
        let gpuTimes = samples.compactMap(\.gpuTimeMs).filter { $0.isFinite && $0 > 0 }

        let elapsed: Double
        if mode == .gpuThroughput {
            elapsed = duration.seconds
        } else if let first = validPresented.first, let last = validPresented.last, last > first {
            elapsed = last - first
        } else {
            elapsed = durations.reduce(0, +) / 1000.0
        }

        var metrics = BenchmarkMetrics()
        metrics.frameCount = validPresented.count > 0 ? validPresented.count : samples.count
        metrics.elapsedSeconds = elapsed
        if mode == .visual, elapsed > 0, metrics.frameCount > 0 {
            metrics.averageFPS = Double(metrics.frameCount) / elapsed
        }
        if !durations.isEmpty {
            metrics.averageFrameTimeMs = durations.reduce(0, +) / Double(durations.count)
            let slowCount = max(1, Int(ceil(Double(durations.count) * 0.01)))
            let slowest = Array(durations.sorted(by: >).prefix(slowCount))
            let slowMean = slowest.reduce(0, +) / Double(slowest.count)
            metrics.onePercentLowFPS = slowMean > 0 ? 1000.0 / slowMean : nil
        }
        if !cpuTimes.isEmpty {
            metrics.averageCPUFrameTimeMs = cpuTimes.reduce(0, +) / Double(cpuTimes.count)
        }
        if !gpuTimes.isEmpty {
            metrics.averageGPUTimeMs = gpuTimes.reduce(0, +) / Double(gpuTimes.count)
            let totalGPUSeconds = gpuTimes.reduce(0, +) / 1000.0
            if totalGPUSeconds > 0 {
                metrics.gpuWorkRate = Double(gpuTimes.count) / totalGPUSeconds
            }
        }

        return BenchmarkResult(
            id: id,
            createdAt: createdAt,
            mode: mode,
            preset: preset,
            resolutionScale: resolutionScale,
            drawableWidth: Int(drawableSize.width.rounded()),
            drawableHeight: Int(drawableSize.height.rounded()),
            iterations: preset.fractalIterations,
            raySteps: preset.raySteps,
            requestedDurationSeconds: duration.rawValue,
            warmupDurationSeconds: warmupDurationSeconds,
            state: state,
            thermalState: thermalState,
            thermalStatesObserved: thermalStatesObserved,
            terminatedForThermalState: terminatedForThermalState,
            shaderBaseline: "cznull/cznull.github.io/vsbm.html@master",
            shaderPortVersion: "metal-strict-ray-search-v1",
            device: device,
            metrics: metrics,
            samples: samples
        )
    }
}

extension BenchmarkResult {
    var exportData: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(self)
    }
}
