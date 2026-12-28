import Foundation

enum BenchmarkPreset: String, CaseIterable, Codable, Identifiable, Hashable {
    case simple
    case standard
    case advanced
    case extreme

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .simple: "Simple"
        case .standard: "Standard"
        case .advanced: "Advanced"
        case .extreme: "Extreme"
        }
    }

    var fractalIterations: Int {
        switch self {
        case .simple: 2
        case .standard: 5
        case .advanced: 7
        case .extreme: 9
        }
    }

    var raySteps: Int {
        switch self {
        case .simple: 250
        case .standard: 1002
        case .advanced: 1500
        case .extreme: 2000
        }
    }
}

enum ResolutionScale: Int, CaseIterable, Codable, Identifiable, Hashable {
    case quarter = 25
    case half = 50
    case threeQuarter = 75
    case full = 100

    var id: Int { rawValue }
    var factor: CGFloat { CGFloat(rawValue) / 100.0 }
    var displayName: String { "(rawValue)%" }
}

enum BenchmarkDuration: Int, CaseIterable, Codable, Identifiable, Hashable {
    case fifteen = 15
    case thirty = 30
    case sixty = 60

    var id: Int { rawValue }
    var seconds: TimeInterval { TimeInterval(rawValue) }
    var displayName: String { "(rawValue)s" }
}

enum BenchmarkMode: String, CaseIterable, Codable, Identifiable, Hashable {
    case visual
    case gpuThroughput

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .visual: "Visual"
        case .gpuThroughput: "GPU Throughput"
        }
    }
}

enum BenchmarkRunState: String, Codable {
    case idle
    case warmingUp
    case measuring
    case completed
    case stopped
    case thermalStopped
    case failed
}
