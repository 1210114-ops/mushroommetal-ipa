import Foundation
import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var renderer: MetalRenderer
    @StateObject private var camera: CameraController
    @StateObject private var benchmark: BenchmarkEngine
    @State private var selectedTab = 0
    @State private var shareURL: URL?
    @State private var isShowingShareSheet = false

    init() {
        let renderer = MetalRenderer()
        let camera = CameraController()
        let benchmark = BenchmarkEngine()
        benchmark.attach(renderer: renderer)
        _renderer = StateObject(wrappedValue: renderer)
        _camera = StateObject(wrappedValue: camera)
        _benchmark = StateObject(wrappedValue: benchmark)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            dashboard
                .tabItem { Label("Benchmark", systemImage: "gauge.with.dots.needle.67percent") }
                .tag(0)
            resultsView
                .tabItem { Label("Results", systemImage: "chart.bar.xaxis") }
                .tag(1)
            historyView
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(2)
            deviceView
                .tabItem { Label("Device", systemImage: "iphone.gen3") }
                .tag(3)
            settingsView
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                .tag(4)
        }
        .preferredColorScheme(.dark)
        .tint(.cyan)
        .onReceive(camera.$state) { state in
            renderer.updateCamera(state)
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let shareURL {
                ShareSheet(items: [shareURL])
            }
        }
    }

    private var dashboard: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    MetalView(renderer: renderer, camera: camera)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            Text("METAL / \(benchmark.selectedMode.displayName.uppercased())")
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(.cyan)
                                .padding(12)
                        }
                        .padding(.horizontal)

                    metricsPanel
                    runControls
                }
                .padding(.vertical)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("MushroomMetal")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Circle()
                        .fill(thermalColor)
                        .frame(width: 10, height: 10)
                        .accessibilityLabel("Thermal state \(thermalName)")
                }
            }
        }
    }

    private var metricsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LIVE TELEMETRY")
                    .font(.caption.monospaced().weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(benchmark.statusText)
                    .font(.caption.monospaced())
                    .foregroundStyle(thermalColor)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                MetricCard(title: "Current FPS", value: format(benchmark.liveMetrics.currentFPS, suffix: ""))
                MetricCard(title: "Average FPS", value: format(benchmark.liveMetrics.averageFPS, suffix: ""))
                MetricCard(title: "1% Low", value: format(benchmark.liveMetrics.onePercentLowFPS, suffix: ""))
                MetricCard(title: "Frame", value: format(benchmark.liveMetrics.frameTimeMs, suffix: " ms"))
                MetricCard(title: "CPU", value: format(benchmark.liveMetrics.cpuFrameTimeMs, suffix: " ms"))
                MetricCard(title: "GPU", value: format(benchmark.liveMetrics.gpuTimeMs, suffix: " ms"))
            }

            HStack {
                Label("Drawable", systemImage: "rectangle.on.rectangle")
                Spacer()
                Text(drawableSizeText)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal)
    }

    private var runControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("TEST CONFIGURATION")
                .font(.caption.monospaced().weight(.bold))
                .foregroundStyle(.secondary)

            Picker("Mode", selection: $benchmark.selectedMode) {
                ForEach(BenchmarkMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isBenchmarkRunning)

            HStack {
                Picker("Preset", selection: $benchmark.selectedPreset) {
                    ForEach(BenchmarkPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                Picker("Resolution", selection: $benchmark.selectedResolution) {
                    ForEach(ResolutionScale.allCases) { scale in
                        Text(scale.displayName).tag(scale)
                    }
                }
            }
            .pickerStyle(.menu)
            .disabled(isBenchmarkRunning)

            Picker("Duration", selection: $benchmark.selectedDuration) {
                ForEach(BenchmarkDuration.allCases) { duration in
                    Text(duration.displayName).tag(duration)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isBenchmarkRunning)

            HStack(spacing: 12) {
                Button {
                    if benchmark.state == .warmingUp || benchmark.state == .measuring {
                        benchmark.stop()
                    } else {
                        benchmark.start()
                    }
                } label: {
                    Label(
                        benchmark.state == .warmingUp || benchmark.state == .measuring ? "Stop" : "Start benchmark",
                        systemImage: benchmark.state == .warmingUp || benchmark.state == .measuring ? "stop.fill" : "play.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(benchmark.state == .warmingUp || benchmark.state == .measuring ? .red : .cyan)

                Button {
                    camera.reset()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Reset camera")
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal)
    }

    private var resultsView: some View {
        NavigationStack {
            ScrollView {
                if let result = benchmark.lastResult {
                    ResultDetail(result: result) {
                        guard let url = benchmark.exportLastResultURL() else { return }
                        shareURL = url
                        isShowingShareSheet = true
                    }
                    .padding()
                } else {
                    ContentUnavailableView("No benchmark result", systemImage: "chart.bar.xaxis", description: Text("Run a visual or GPU throughput benchmark first."))
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Test Results")
        }
    }

    private var historyView: some View {
        NavigationStack {
            List(benchmark.history) { result in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(result.mode.displayName)
                            .font(.headline)
                        Spacer()
                        Text(result.createdAt, style: .date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("\(result.preset.displayName) · \(result.resolutionScale.displayName) · \(result.drawableWidth)×\(result.drawableHeight)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    if result.mode == .visual {
                        Text("Avg \(format(result.metrics.averageFPS, suffix: " FPS")) · 1% \(format(result.metrics.onePercentLowFPS, suffix: " FPS"))")
                            .font(.caption.monospaced())
                    } else {
                        Text("GPU \(format(result.metrics.averageGPUTimeMs, suffix: " ms")) · \(format(result.metrics.gpuWorkRate, suffix: " work/s"))")
                            .font(.caption.monospaced())
                    }
                }
                .listRowBackground(Color.white.opacity(0.05))
            }
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("History")
        }
    }

    private var deviceView: some View {
        NavigationStack {
            List {
                infoRow("Model identifier", renderer.deviceMetadata.modelIdentifier)
                infoRow("System model", renderer.deviceMetadata.systemModel)
                infoRow("OS", renderer.deviceMetadata.operatingSystem)
                infoRow("Metal device", renderer.deviceMetadata.metalDeviceName)
                infoRow("GPU family", renderer.deviceMetadata.gpuFamily ?? "Unavailable")
                infoRow("Physical memory", ByteCountFormatter.string(fromByteCount: Int64(renderer.deviceMetadata.physicalMemoryBytes), countStyle: .memory))
                Section("Benchmark scope") {
                    Text("Hardware details are reported only when the runtime exposes them. ProcessInfo thermal state is not a GPU temperature reading.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Device Information")
        }
    }

    private var settingsView: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    Toggle("Automatic rotation", isOn: $camera.autoRotate)
                    Button("Reset camera") { camera.reset() }
                }
                Section("Renderer") {
                    LabeledContent("Preset") { Text(benchmark.selectedPreset.displayName) }
                    LabeledContent("Fractal iterations") { Text("\(benchmark.selectedPreset.fractalIterations)") }
                    LabeledContent("Ray steps") { Text("\(benchmark.selectedPreset.raySteps)") }
                    LabeledContent("Resolution") { Text(benchmark.selectedResolution.displayName) }
                }
                Section("Reliability") {
                    Text("Warm-up: \(benchmark.warmupDurationSeconds)s")
                    Text("Visual FPS uses presented drawable timestamps. GPU time uses Metal command-buffer timestamps when supported.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Render Settings")
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .listRowBackground(Color.white.opacity(0.05))
    }

    private var drawableSizeText: String {
        let size = renderer.drawableSize
        guard size.width > 0, size.height > 0 else { return "—" }
        return "\(Int(size.width)) × \(Int(size.height))"
    }

    private var isBenchmarkRunning: Bool {
        benchmark.state == .warmingUp || benchmark.state == .measuring
    }

    private var thermalName: String {
        switch benchmark.thermalState {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }

    private var thermalColor: Color {
        switch benchmark.thermalState {
        case .nominal: .green
        case .fair: .yellow
        case .serious: .orange
        case .critical: .red
        @unknown default: .gray
        }
    }

    private func format(_ value: Double?, suffix: String) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.2f%@", value, suffix)
    }
}

private struct MetricCard: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospaced())
                .foregroundStyle(.primary)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct ResultDetail: View {
    let result: BenchmarkResult
    let export: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(result.mode.displayName)
                    .font(.title2.bold())
                Spacer()
                Text(result.state.rawValue.uppercased())
                    .font(.caption.monospaced().bold())
                    .foregroundStyle(result.state == .completed ? .green : .orange)
            }
            Text("\(result.preset.displayName) · \(result.iterations) iterations · \(result.raySteps) ray steps")
                .font(.subheadline.monospaced())
                .foregroundStyle(.secondary)
            Text("Drawable: \(result.drawableWidth) × \(result.drawableHeight) · \(result.resolutionScale.displayName) · \(result.requestedDurationSeconds)s")
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)

            if result.mode == .visual {
                ResultMetric(title: "Average FPS", value: format(result.metrics.averageFPS, suffix: " FPS"))
                ResultMetric(title: "1% Low FPS", value: format(result.metrics.onePercentLowFPS, suffix: " FPS"))
                ResultMetric(title: "Average frame time", value: format(result.metrics.averageFrameTimeMs, suffix: " ms"))
            }
            ResultMetric(title: "Average GPU time", value: format(result.metrics.averageGPUTimeMs, suffix: " ms"))
            if result.mode == .gpuThroughput {
                ResultMetric(title: "GPU work rate", value: format(result.metrics.gpuWorkRate, suffix: " work/s"))
            }
            ResultMetric(title: "Thermal state", value: result.thermalState)

            Button("Export JSON", action: export)
                .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func format(_ value: Double?, suffix: String) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.2f%@", value, suffix)
    }
}

private struct ResultMetric: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.body.monospaced())
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
