import Metal
import MetalKit
import UIKit
import SwiftUI

struct MetalView: UIViewRepresentable {
    @ObservedObject var renderer: MetalRenderer
    @ObservedObject var camera: CameraController

    func makeUIView(context: Context) -> MushroomMTKView {
        let view = MushroomMTKView(frame: .zero, device: renderer.device)
        view.cameraController = camera
        renderer.attach(to: view, cameraController: camera)
        return view
    }

    func updateUIView(_ uiView: MushroomMTKView, context: Context) {
        uiView.cameraController = camera
    }
}

final class MushroomMTKView: MTKView, UIGestureRecognizerDelegate {
    weak var cameraController: CameraController?
    private var panRecognizer: UIPanGestureRecognizer?
    private var pinchRecognizer: UIPinchGestureRecognizer?
    private var lastPanTranslation: CGPoint = .zero
    private var lastPinchScale: CGFloat = 1.0

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        configureGestures()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureGestures()
    }

    private func configureGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 2
        pan.delegate = self
        addGestureRecognizer(pan)
        panRecognizer = pan

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        pinchRecognizer = pinch
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let camera = cameraController else { return }
        let translation = recognizer.translation(in: self)

        switch recognizer.state {
        case .began:
            lastPanTranslation = translation
        case .changed:
            let delta = CGSize(
                width: translation.x - lastPanTranslation.x,
                height: translation.y - lastPanTranslation.y
            )
            if recognizer.numberOfTouches >= 2 {
                camera.pan(by: delta, viewportSize: bounds.size)
            } else {
                camera.rotate(by: delta)
            }
            lastPanTranslation = translation
        default:
            lastPanTranslation = .zero
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard let camera = cameraController else { return }
        switch recognizer.state {
        case .began:
            lastPinchScale = recognizer.scale
        case .changed:
            let previous = max(lastPinchScale, 0.0001)
            camera.zoom(scale: recognizer.scale / previous)
            lastPinchScale = recognizer.scale
        default:
            lastPinchScale = 1.0
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
