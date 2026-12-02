import AppKit
import AVFoundation
import QuartzCore
import SwiftUI

struct VisualEffectBlurView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

final class MirroredPreviewNSView: NSView {
    let previewLayer: AVCaptureVideoPreviewLayer
    private var startObserver: NSObjectProtocol?

    init(session: AVCaptureSession) {
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)

        wantsLayer = true
        let hostLayer = CALayer()
        hostLayer.masksToBounds = true
        self.layer = hostLayer

        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.transform = CATransform3DMakeScale(-1, 1, 1)
        hostLayer.addSublayer(previewLayer)

        startObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionDidStartRunning,
            object: session,
            queue: .main
        ) { [weak self] _ in
            self?.disableConnectionAutoMirroring()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let startObserver {
            NotificationCenter.default.removeObserver(startObserver)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.bounds = bounds
        previewLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        previewLayer.transform = CATransform3DMakeScale(-1, 1, 1)
        CATransaction.commit()
        disableConnectionAutoMirroring()
    }

    /// Prevent AVFoundation from double-mirroring so our layer transform is the single source of truth.
    func disableConnectionAutoMirroring() {
        guard let connection = previewLayer.connection else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }
}

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> MirroredPreviewNSView {
        MirroredPreviewNSView(session: session)
    }

    func updateNSView(_ nsView: MirroredPreviewNSView, context: Context) {
        nsView.disableConnectionAutoMirroring()
    }
}
