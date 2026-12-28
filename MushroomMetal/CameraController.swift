import Combine
import CoreGraphics
import Foundation
import simd

struct CameraState: Codable, Equatable, Sendable {
    var angleHorizontal: Float
    var angleVertical: Float
    var distance: Float
    var center: SIMD3<Float>

    static let `default` = CameraState(
        angleHorizontal: 2.8,
        angleVertical: 0.4,
        distance: 1.6,
        center: .zero
    )
}

final class CameraController: ObservableObject {
    @Published private(set) var state: CameraState = .default
    @Published var autoRotate = true

    // The original demo advances by 0.01 radians per 60 Hz frame.
    let autoRotationRadiansPerSecond: Float = 0.6

    func reset() {
        state = .default
    }

    func rotate(by translation: CGSize) {
        state.angleHorizontal += Float(translation.width) * 0.002
        state.angleVertical = clampedVertical(state.angleVertical + Float(translation.height) * 0.002)
    }

    func zoom(scale: CGFloat) {
        guard scale.isFinite, scale > 0 else { return }
        state.distance = min(max(state.distance / Float(scale), 0.05), 32.0)
    }

    func pan(by translation: CGSize, viewportSize: CGSize) {
        guard viewportSize.width > 0, viewportSize.height > 0 else { return }

        let scale = state.distance * 2.0 / Float(viewportSize.width + viewportSize.height)
        let horizontal = Float(translation.width)
        let vertical = Float(translation.height)
        let sinHorizontal = sin(state.angleHorizontal)
        let cosHorizontal = cos(state.angleHorizontal)
        let sinVertical = sin(state.angleVertical)
        let cosVertical = cos(state.angleVertical)

        state.center.x += scale * (-(horizontal * sinHorizontal) - vertical * sinVertical * cosHorizontal)
        state.center.y += scale * (vertical * cosVertical)
        state.center.z += scale * ((horizontal * cosHorizontal) - vertical * sinVertical * sinHorizontal)
    }

    func advanceAutomatically(deltaTime: TimeInterval) {
        guard autoRotate, deltaTime.isFinite, deltaTime > 0 else { return }
        state.angleHorizontal += autoRotationRadiansPerSecond * Float(deltaTime)
    }

    private func clampedVertical(_ value: Float) -> Float {
        min(max(value, -1.50), 1.50)
    }
}
