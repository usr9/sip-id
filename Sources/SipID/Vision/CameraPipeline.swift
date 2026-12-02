import AppKit
import AVFoundation
import CoreImage
import CoreML
import Foundation
import Vision

enum DetectorEngineStatus: Equatable {
    case coreMLYOLO(modelName: String)
    case visionHandFallback
    case cameraDenied
    case cameraUnavailable

    var badgeText: String {
        switch self {
        case .coreMLYOLO(let name): return "ANE · \(name.uppercased())"
        case .visionHandFallback: return "VISION · HAND FALLBACK"
        case .cameraDenied: return "CAMERA DENIED"
        case .cameraUnavailable: return "NO CAMERA"
        }
    }

    var isYOLOActive: Bool {
        if case .coreMLYOLO = self { return true }
        return false
    }
}

final class CameraPipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()

    private let visionQueue = DispatchQueue(label: "com.usr9.sipid.vision", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var yoloRequest: VNCoreMLRequest?
    private var isProcessingFrame = false
    private var isRunning = false

    private var faceSmoother = BoxSmoother(alpha: 0.34, holdDuration: 0.60)
    private var mouthSmoother = BoxSmoother(alpha: 0.38, holdDuration: 1.60)
    private var vesselSmoother = BoxSmoother(alpha: 0.30, holdDuration: 1.05)
    private var handSmoother = BoxSmoother(alpha: 0.36, holdDuration: 0.50)

    // Anti-flicker vessel confirmation + stable label hysteresis
    private var consecutiveVesselHits: Int = 0
    private var stableVesselLabel: String = "GLASS"
    private var stableLabelConfidence: Float = 0
    private var stableLabelUpdatedAt: TimeInterval = 0
    private var smoothedConfidence: Float = 0
    private var lastVesselWasFallback = false
    private var lastVesselSeenAt: TimeInterval = 0

    private var fpsFrameCount = 0
    private var fpsWindowStart: TimeInterval = CACurrentMediaTime()
    private var measuredFPS: Double = 30.0
    private var confidenceThreshold: Float = 0.28

    private let bufferLock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?

    private(set) var engineStatus: DetectorEngineStatus = .visionHandFallback

    var onTrackingFrame: ((VisionTrackingFrame) -> Void)?
    var onEngineStatusChanged: ((DetectorEngineStatus) -> Void)?

    private static let vesselKeywords: Set<String> = [
        "bottle", "cup", "wine glass", "bowl", "mug", "glass", "tumbler", "flask"
    ]

    override init() {
        super.init()
        visionQueue.async { [weak self] in
            self?.loadCoreMLYOLOIfAvailable()
        }
    }

    func setConfidenceThreshold(_ threshold: Double) {
        visionQueue.async { [weak self] in
            self?.confidenceThreshold = Float(max(0.10, min(0.95, threshold)))
        }
    }

    func start() {
        checkCameraPermission { [weak self] granted in
            guard let self else { return }
            guard granted else {
                self.updateStatus(.cameraDenied)
                return
            }

            self.visionQueue.async {
                guard !self.isRunning else { return }
                self.faceSmoother.reset()
                self.mouthSmoother.reset()
                self.vesselSmoother.reset()
                self.handSmoother.reset()
                self.consecutiveVesselHits = 0
                self.lastVesselSeenAt = 0
                self.smoothedConfidence = 0

                if self.yoloRequest == nil {
                    self.loadCoreMLYOLOIfAvailable()
                }

                if self.session.inputs.isEmpty {
                    guard self.configureSession() else {
                        self.updateStatus(.cameraUnavailable)
                        return
                    }
                }
                self.session.startRunning()
                self.isRunning = true
            }
        }
    }

    func stop() {
        visionQueue.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.session.stopRunning()
            self.isRunning = false
            self.bufferLock.lock()
            self.latestPixelBuffer = nil
            self.bufferLock.unlock()
        }
    }

    func captureProofSnapshot(index: Int, offsetSeconds: Double) -> ProofFrame? {
        bufferLock.lock()
        let pixelBuffer = latestPixelBuffer
        bufferLock.unlock()

        guard let pixelBuffer else { return nil }

        let rawImage = CIImage(cvPixelBuffer: pixelBuffer)
        let mirrored = rawImage.oriented(.upMirrored)

        let maxWidth: CGFloat = 768
        let extent = mirrored.extent
        let scale = extent.width > maxWidth ? (maxWidth / extent.width) : 1.0
        let scaledImage = scale < 1.0
            ? mirrored.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : mirrored

        guard let cgImage = ciContext.createCGImage(scaledImage, from: scaledImage.extent) else {
            return nil
        }

        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let jpegData = bitmap.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.82]
        ) else {
            return nil
        }

        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        return ProofFrame(
            index: index,
            offsetSeconds: offsetSeconds,
            thumbnail: nsImage,
            jpegData: jpegData
        )
    }

    // MARK: - Setup & Model Loading

    private func checkCameraPermission(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                completion(granted)
            }
        default:
            completion(false)
        }
    }

    private func configureSession() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .hd1280x720

        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
                ?? AVCaptureDevice.default(for: .video) else {
            return false
        }

        do {
            let input = try AVCaptureDeviceInput(device: camera)
            if session.canAddInput(input) {
                session.addInput(input)
            } else {
                return false
            }
        } catch {
            return false
        }

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: visionQueue)

        if session.canAddOutput(output) {
            session.addOutput(output)
        } else {
            return false
        }

        return true
    }

    private func loadCoreMLYOLOIfAvailable() {
        let fm = FileManager.default
        let appSupportDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("SipID", isDirectory: true)

        if let appSupportDir {
            try? fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        }

        for (url, name) in findYOLOModelCandidates(appSupportDir: appSupportDir) {
            do {
                let compiledURL: URL
                if url.pathExtension == "mlpackage" || url.pathExtension == "mlmodel" {
                    let cached = appSupportDir?.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
                    if let cached, fm.fileExists(atPath: cached.path) {
                        compiledURL = cached
                    } else {
                        let tempCompiled = try MLModel.compileModel(at: url)
                        if let cached {
                            try? fm.removeItem(at: cached)
                            try? fm.copyItem(at: tempCompiled, to: cached)
                            compiledURL = fm.fileExists(atPath: cached.path) ? cached : tempCompiled
                        } else {
                            compiledURL = tempCompiled
                        }
                    }
                } else {
                    compiledURL = url
                }

                let config = MLModelConfiguration()
                config.computeUnits = .all
                let mlModel = try MLModel(contentsOf: compiledURL, configuration: config)
                let vnModel = try VNCoreMLModel(for: mlModel)

                let request = VNCoreMLRequest(model: vnModel)
                // CRITICAL: .scaleFit preserves 16:9 aspect ratio so glasses/cups are never squished
                request.imageCropAndScaleOption = .scaleFit
                self.yoloRequest = request
                updateStatus(.coreMLYOLO(modelName: name))
                return
            } catch {
                continue
            }
        }
        updateStatus(.visionHandFallback)
    }

    private func findYOLOModelCandidates(appSupportDir: URL?) -> [(URL, String)] {
        let fm = FileManager.default
        var candidates: [(URL, String)] = []
        // Prefer yolo11m (20M params, ~98 FPS on M5 Pro) > yolo11s > yolo11n
        let names = ["yolo11m", "yolo11s", "yolo11n", "yolov8n"]
        let exts = ["mlmodelc", "mlpackage"]

        for name in names {
            for ext in exts {
                if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                    candidates.append((url, name))
                }
            }
            if let appSupportDir {
                let cached = appSupportDir.appendingPathComponent("\(name).mlmodelc")
                if fm.fileExists(atPath: cached.path) {
                    candidates.append((cached, name))
                }
            }
            let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
            let homeRepo = fm.homeDirectoryForCurrentUser.appendingPathComponent("sip-id/Resources")
            for dir in [cwd.appendingPathComponent("Resources"), homeRepo, cwd] {
                for ext in exts {
                    let url = dir.appendingPathComponent("\(name).\(ext)")
                    if fm.fileExists(atPath: url.path) {
                        candidates.append((url, name))
                    }
                }
            }
        }

        return candidates
    }

    private func updateStatus(_ status: DetectorEngineStatus) {
        engineStatus = status
        onEngineStatusChanged?(status)
    }

    private static func normalizeVesselLabel(_ raw: String) -> String {
        let id = raw.lowercased()
        if id.contains("bottle") || id.contains("flask") {
            return "BOTTLE"
        }
        if id.contains("glass") || id.contains("cup") || id.contains("mug") || id.contains("tumbler") {
            return "GLASS"
        }
        return "VESSEL"
    }

    // MARK: - Frame Processing

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        bufferLock.lock()
        latestPixelBuffer = pixelBuffer
        bufferLock.unlock()

        guard !isProcessingFrame else { return }
        isProcessingFrame = true
        defer { isProcessingFrame = false }

        let now = CACurrentMediaTime()
        fpsFrameCount += 1
        if now - fpsWindowStart >= 0.5 {
            measuredFPS = Double(fpsFrameCount) / (now - fpsWindowStart)
            fpsFrameCount = 0
            fpsWindowStart = now
        }

        let videoSize = CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )

        let faceRequest = VNDetectFaceLandmarksRequest()
        let handRequest = VNDetectHumanHandPoseRequest()
        handRequest.maximumHandCount = 2

        var requests: [VNRequest] = [faceRequest, handRequest]
        if let yoloRequest {
            requests.append(yoloRequest)
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            return
        }

        var rawFaceRect: CGRect?
        var rawMouthRect: CGRect?
        var lipPoints: [CGPoint] = []
        var eyePoints: [CGPoint] = []

        if let faces = faceRequest.results,
           let primaryFace = faces.max(by: {
               ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
           }) {
            let faceVisionBox = primaryFace.boundingBox
            rawFaceRect = CoordinateMapper.visionToMirroredTopLeft(faceVisionBox)

            if let landmarks = primaryFace.landmarks {
                if let outerLips = landmarks.outerLips {
                    let mapped = outerLips.normalizedPoints.map { pt -> CGPoint in
                        let imgPt = CGPoint(
                            x: faceVisionBox.origin.x + pt.x * faceVisionBox.width,
                            y: faceVisionBox.origin.y + pt.y * faceVisionBox.height
                        )
                        return CoordinateMapper.visionToMirroredTopLeft(imgPt)
                    }
                    lipPoints = mapped
                    rawMouthRect = boundingRect(of: mapped, padding: 0.012)
                }

                for eyeRegion in [landmarks.leftEye, landmarks.rightEye].compactMap({ $0 }) {
                    let mappedEye = eyeRegion.normalizedPoints.map { pt -> CGPoint in
                        let imgPt = CGPoint(
                            x: faceVisionBox.origin.x + pt.x * faceVisionBox.width,
                            y: faceVisionBox.origin.y + pt.y * faceVisionBox.height
                        )
                        return CoordinateMapper.visionToMirroredTopLeft(imgPt)
                    }
                    eyePoints.append(contentsOf: mappedEye)
                }
            }

            if rawMouthRect == nil, let faceMirrored = rawFaceRect {
                rawMouthRect = CGRect(
                    x: faceMirrored.minX + faceMirrored.width * 0.28,
                    y: faceMirrored.minY + faceMirrored.height * 0.66,
                    width: faceMirrored.width * 0.44,
                    height: faceMirrored.height * 0.22
                )
            }
        }

        let smoothedFace = faceSmoother.update(with: rawFaceRect, timestamp: now)
        let smoothedMouth = mouthSmoother.update(with: rawMouthRect, timestamp: now)

        var closestHandRect: CGRect?
        if let hands = handRequest.results, !hands.isEmpty {
            let handBoxes = hands.compactMap { handBoundingBoxMirrored(from: $0) }
            if let mouth = smoothedMouth {
                closestHandRect = handBoxes.min(by: {
                    CoordinateMapper.centerDistance($0, mouth) < CoordinateMapper.centerDistance($1, mouth)
                })
            } else {
                closestHandRect = handBoxes.first
            }
        }
        let smoothedHand = handSmoother.update(with: closestHandRect, timestamp: now)

        // Parse YOLO11m CoreML vessel detections using true objectness confidence
        var rawCandidate: (label: String, confidence: Float, rect: CGRect, isFallback: Bool)?

        if let yoloResults = yoloRequest?.results as? [VNRecognizedObjectObservation] {
            let matches = yoloResults.compactMap { obs -> (label: String, confidence: Float, rect: CGRect, score: Float)? in
                guard let top = obs.labels.first else { return nil }
                let id = top.identifier.lowercased()
                let isVessel = Self.vesselKeywords.contains(id)
                    || id.contains("bottle")
                    || id.contains("cup")
                    || id.contains("glass")
                guard isVessel else { return nil }

                let conf = min(obs.confidence, top.confidence)
                guard conf >= confidenceThreshold else { return nil }

                let rect = CoordinateMapper.visionToMirroredTopLeft(obs.boundingBox)
                let area = rect.width * rect.height
                // Reject tiny background clutter far behind the user
                guard area >= 0.006 else { return nil }

                // Prefer confident vessels that are larger (foreground) and closer to the user's hands/mouth
                var priorityScore = conf + Float(min(0.18, area * 1.4))
                if let hand = smoothedHand, rect.intersects(hand.insetBy(dx: -0.08, dy: -0.08)) {
                    priorityScore += 0.25
                }
                if let mouth = smoothedMouth {
                    let dist = Float(CoordinateMapper.centerDistance(rect, mouth))
                    priorityScore += max(0, 0.20 - dist * 0.35)
                }
                return (Self.normalizeVesselLabel(id), conf, rect, priorityScore)
            }

            if let best = matches.max(by: { $0.score < $1.score }) {
                rawCandidate = (best.label, best.confidence, best.rect, false)
            }
        }

        if rawCandidate == nil, yoloRequest == nil, let mouth = smoothedMouth, let hand = smoothedHand {
            if CoordinateMapper.isHandAtMouth(hand: hand, mouth: mouth, face: smoothedFace) {
                rawCandidate = ("VESSEL", 0.72, hand, true)
            }
        }

        // Temporal confirmation: require 2 consecutive hits to start a new lock (eliminates 1-frame glitches)
        let confirmedRawRect: CGRect?
        if let cand = rawCandidate {
            consecutiveVesselHits = min(10, consecutiveVesselHits + 1)
            let alreadyLocked = (now - lastVesselSeenAt) <= 1.05
            if alreadyLocked || consecutiveVesselHits >= 2 {
                confirmedRawRect = cand.rect
                // Label hysteresis: don't flip-flop GLASS <-> BOTTLE unless strong override or stale
                let labelAge = now - stableLabelUpdatedAt
                if cand.label == stableVesselLabel || labelAge > 1.8 || cand.confidence > (stableLabelConfidence + 0.18) {
                    stableVesselLabel = cand.label
                    stableLabelConfidence = cand.confidence
                    stableLabelUpdatedAt = now
                }
                smoothedConfidence = smoothedConfidence == 0
                    ? cand.confidence
                    : (smoothedConfidence * 0.72 + cand.confidence * 0.28)
                lastVesselWasFallback = cand.isFallback
                lastVesselSeenAt = now
            } else {
                confirmedRawRect = nil
            }
        } else {
            consecutiveVesselHits = 0
            confirmedRawRect = nil
        }

        let smoothedVesselRect = vesselSmoother.update(with: confirmedRawRect, timestamp: now)
        let finalVessel: DetectedVessel?
        if let rect = smoothedVesselRect, (now - lastVesselSeenAt) <= 1.05 {
            finalVessel = DetectedVessel(
                label: stableVesselLabel,
                confidence: smoothedConfidence,
                rect: rect,
                isHandFallback: lastVesselWasFallback
            )
        } else {
            finalVessel = nil
        }

        var nearMouth = false
        var handNearMouth = false
        var proximity: CGFloat?

        if let mouth = smoothedMouth {
            if let vessel = finalVessel {
                proximity = CoordinateMapper.centerDistance(vessel.rect, mouth)
                nearMouth = CoordinateMapper.isVesselApproachingMouth(vessel: vessel.rect, mouth: mouth, face: smoothedFace)
            }
            if let hand = smoothedHand {
                handNearMouth = CoordinateMapper.isHandAtMouth(hand: hand, mouth: mouth, face: smoothedFace)
            }
        }

        let trackingFrame = VisionTrackingFrame(
            timestamp: now,
            videoSize: videoSize,
            faceRect: smoothedFace,
            mouthRect: smoothedMouth,
            lipPoints: lipPoints,
            eyePoints: eyePoints,
            vessel: finalVessel,
            handRect: smoothedHand,
            vesselNearMouth: nearMouth,
            handNearMouth: handNearMouth,
            proximityNormalized: proximity,
            fps: measuredFPS
        )

        onTrackingFrame?(trackingFrame)
    }

    private func boundingRect(of points: [CGPoint], padding: CGFloat) -> CGRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(
            x: max(0, minX - padding),
            y: max(0, minY - padding),
            width: min(1, (maxX - minX) + padding * 2),
            height: min(1, (maxY - minY) + padding * 2)
        )
    }

    private func handBoundingBoxMirrored(from observation: VNHumanHandPoseObservation) -> CGRect? {
        guard let recognized = try? observation.recognizedPoints(.all) else { return nil }
        let confident = recognized.values.filter { $0.confidence > 0.30 }
        guard confident.count >= 4 else { return nil }
        let pts = confident.map { CoordinateMapper.visionToMirroredTopLeft($0.location) }
        return boundingRect(of: pts, padding: 0.03)
    }
}
