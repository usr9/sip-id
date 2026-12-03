import AppKit
import AVFoundation
import CoreImage
import CoreML
import Foundation
import Vision

enum DetectorEngineStatus: Equatable {
    case loading
    case coreML(modelName: String)
    case visionHandFallback

    var badgeText: String {
        switch self {
        case .loading: return "LOADING MODEL"
        case .coreML(let name): return "NEURAL ENGINE · \(name.uppercased())"
        case .visionHandFallback: return "VISION · HAND FALLBACK"
        }
    }

    var isModelActive: Bool {
        if case .coreML = self { return true }
        return false
    }
}

enum CameraStatus: Equatable {
    case idle
    case starting
    case running
    case denied
    case unavailable

    var isBlocked: Bool { self == .denied || self == .unavailable }
}

enum PipelineEvent {
    case engine(DetectorEngineStatus)
    case camera(CameraStatus)
    case faceVisibility(Bool)
    case fps(Int)
    case machine(SipMachineEvent)
    case frameCaptured(ProofFrame)
    case episodeReady(frames: [ProofFrame], evidence: SipEvidence)
}

/// Lock-protected latest tracking state. The HUD reads it at display refresh rate without
/// invalidating any SwiftUI view, so the heavy glass UI never re-renders 30× per second.
final class TrackingStore: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: VisionTrackingFrame?
    private var sip = SipProgressSnapshot()

    func publish(_ frame: VisionTrackingFrame?, sip: SipProgressSnapshot) {
        lock.lock()
        self.frame = frame
        self.sip = sip
        lock.unlock()
    }

    func read() -> (VisionTrackingFrame?, SipProgressSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        return (frame, sip)
    }

    func clear() {
        publish(nil, sip: SipProgressSnapshot())
    }
}

final class CameraPipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let store = TrackingStore()

    /// Always invoked on the main queue.
    var onEvent: ((PipelineEvent) -> Void)?

    private let visionQueue = DispatchQueue(label: "com.usr9.sipid.vision", qos: .userInteractive)
    private let sessionQueue = DispatchQueue(label: "com.usr9.sipid.session", qos: .userInitiated)
    private let encodeQueue = DispatchQueue(label: "com.usr9.sipid.encode", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    // Vision requests (reused every frame)
    private let faceRequest = VNDetectFaceLandmarksRequest()
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()
    private var yoloRequest: VNCoreMLRequest?
    private var modelLoadAttempted = false

    // visionQueue state
    private var acceptsFrames = false
    private var faceFilter = RectFilter(minCutoff: 1.0, beta: 6.0, holdDuration: 0.5)
    private var mouthFilter = PointFilter(minCutoff: 1.2, beta: 8.0)
    private var handFilter = RectFilter(minCutoff: 1.2, beta: 8.0, holdDuration: 0.35)
    private var lastMouth: (point: CGPoint, rect: CGRect, at: TimeInterval)?
    private var lastFaceWidthPx: CGFloat = 0
    private let vesselTracker = VesselTracker()
    private let machine = SipEpisodeMachine()
    private var ring: [(time: TimeInterval, image: CGImage)] = []
    private var lastRingPush: TimeInterval = 0
    private var episodeID = 0
    private var sipStartTime: TimeInterval = 0
    private var fpsCount = 0
    private var fpsWindowStart: TimeInterval = 0
    private var measuredFPS: Double = 30
    private var lastReportedFPS = -1
    private var lastFaceVisible = false

    // encodeQueue state
    private var encodeEpisodeID = 0
    private var episodeFrames: [ProofFrame] = []

    // sessionQueue state
    private var isConfigured = false
    private var runtimeObserver: NSObjectProtocol?

    private(set) var engineStatus: DetectorEngineStatus = .loading

    override init() {
        super.init()
        visionQueue.async { [weak self] in
            self?.loadModelIfNeeded()
        }
        runtimeObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            // Camera hiccup (USB camera unplugged, another app grabbed it): try to recover once.
            self?.sessionQueue.asyncAfter(deadline: .now() + 0.5) {
                guard let self, self.isConfigured, !self.session.isRunning else { return }
                self.session.startRunning()
            }
        }
    }

    deinit {
        if let runtimeObserver { NotificationCenter.default.removeObserver(runtimeObserver) }
    }

    // MARK: - Public controls

    static var cameraAuthorization: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    static func requestCameraAccess(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// True when another app (FaceTime, Zoom, Meet…) is using the camera right now.
    static func isCameraBusyElsewhere() -> Bool {
        guard let device = preferredCamera() else { return false }
        return device.isInUseByAnotherApplication
    }

    func setStartThreshold(_ threshold: Double) {
        let value = Float(max(0.10, min(0.90, threshold)))
        visionQueue.async { [weak self] in
            self?.vesselTracker.startThreshold = value
        }
    }

    func setSipTiming(minSip: Double) {
        visionQueue.async { [weak self] in
            guard let self else { return }
            self.machine.config.minSip = max(0.4, min(3.0, minSip))
            self.machine.config.targetSip = max(self.machine.config.minSip + 0.6, 1.6)
        }
    }

    func start() {
        switch Self.cameraAuthorization {
        case .authorized:
            startAuthorized()
        case .notDetermined:
            Self.requestCameraAccess { [weak self] granted in
                if granted {
                    self?.startAuthorized()
                } else {
                    self?.emit(.camera(.denied))
                }
            }
        default:
            emit(.camera(.denied))
        }
    }

    func stop() {
        visionQueue.async { [weak self] in
            guard let self else { return }
            self.acceptsFrames = false
            self.ring.removeAll()
            self.store.clear()
            self.bumpEpisode()
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.emit(.camera(.idle))
        }
    }

    /// Starts a fresh attempt (after a rejection or a too-short sip).
    func resetEpisode() {
        visionQueue.async { [weak self] in
            guard let self else { return }
            self.machine.reset()
            self.bumpEpisode()
        }
    }

    func requestManualSip() {
        visionQueue.async { [weak self] in
            self?.machine.requestManualSip()
        }
    }

    private func startAuthorized() {
        visionQueue.async { [weak self] in
            guard let self else { return }
            self.loadModelIfNeeded()
            self.faceFilter.reset()
            self.mouthFilter.reset()
            self.handFilter.reset()
            self.lastMouth = nil
            self.vesselTracker.reset()
            self.machine.reset()
            self.ring.removeAll()
            self.lastRingPush = 0
            self.lastFaceVisible = false
            self.lastReportedFPS = -1
            self.fpsCount = 0
            self.fpsWindowStart = CACurrentMediaTime()
            self.store.clear()
            self.bumpEpisode()
            self.acceptsFrames = true
        }
        emit(.camera(.starting))
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                guard self.configureSession() else {
                    self.emit(.camera(.unavailable))
                    return
                }
                self.isConfigured = true
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.emit(self.session.isRunning ? .camera(.running) : .camera(.unavailable))
        }
    }

    private func emit(_ event: PipelineEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(event)
        }
    }

    private func bumpEpisode() {
        episodeID += 1
        let id = episodeID
        encodeQueue.async { [weak self] in
            self?.encodeEpisodeID = id
            self?.episodeFrames.removeAll()
        }
    }

    // MARK: - Session & model

    private static func preferredCamera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
    }

    private func configureSession() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        } else {
            session.sessionPreset = .high
        }

        guard let camera = Self.preferredCamera(),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            return false
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: visionQueue)
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        return true
    }

    /// Loads the best available detector. Prefers YOLO26m (best glass recall in our tests), then YOLO11.
    private func loadModelIfNeeded() {
        guard yoloRequest == nil, !modelLoadAttempted else { return }
        modelLoadAttempted = true

        let fm = FileManager.default
        let cacheDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SipID", isDirectory: true)
        if let cacheDir { try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true) }

        for (url, name) in modelCandidates() {
            do {
                let compiledURL = try compiledModelURL(for: url, name: name, cacheDir: cacheDir)
                let config = MLModelConfiguration()
                config.computeUnits = .all
                let mlModel = try MLModel(contentsOf: compiledURL, configuration: config)
                let vnModel = try VNCoreMLModel(for: mlModel)

                // Let weak detections through the embedded NMS; the tracker decides what to trust.
                let inputs = mlModel.modelDescription.inputDescriptionsByName
                if inputs["confidenceThreshold"] != nil, inputs["iouThreshold"] != nil {
                    vnModel.featureProvider = try? MLDictionaryFeatureProvider(dictionary: [
                        "confidenceThreshold": MLFeatureValue(double: 0.06),
                        "iouThreshold": MLFeatureValue(double: 0.45)
                    ])
                }

                let request = VNCoreMLRequest(model: vnModel)
                request.imageCropAndScaleOption = .scaleFit // keep 16:9 geometry: glasses are never squished
                yoloRequest = request
                engineStatus = .coreML(modelName: name)
                emit(.engine(engineStatus))
                return
            } catch {
                continue
            }
        }
        engineStatus = .visionHandFallback
        emit(.engine(engineStatus))
    }

    private func compiledModelURL(for url: URL, name: String, cacheDir: URL?) throws -> URL {
        guard url.pathExtension == "mlpackage" || url.pathExtension == "mlmodel" else { return url }
        let fm = FileManager.default
        if let cacheDir {
            let cached = cacheDir.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
            let sourceDate = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
            let cachedDate = (try? fm.attributesOfItem(atPath: cached.path)[.modificationDate] as? Date) ?? .distantPast
            if fm.fileExists(atPath: cached.path), cachedDate >= sourceDate {
                return cached
            }
            let temp = try MLModel.compileModel(at: url)
            try? fm.removeItem(at: cached)
            try? fm.copyItem(at: temp, to: cached)
            return fm.fileExists(atPath: cached.path) ? cached : temp
        }
        return try MLModel.compileModel(at: url)
    }

    private func modelCandidates() -> [(URL, String)] {
        let fm = FileManager.default
        var result: [(URL, String)] = []
        let repoResources = fm.homeDirectoryForCurrentUser.appendingPathComponent("sip-id/Resources")
        for name in ["yolo26m", "yolo11m", "yolo11s", "yolo11n"] {
            for ext in ["mlmodelc", "mlpackage"] {
                if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                    result.append((url, name))
                }
            }
            let repoURL = repoResources.appendingPathComponent("\(name).mlpackage")
            if fm.fileExists(atPath: repoURL.path) {
                result.append((repoURL, name))
            }
        }
        return result
    }

    // MARK: - Frame processing

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard acceptsFrames, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()

        fpsCount += 1
        if now - fpsWindowStart >= 1.0 {
            measuredFPS = Double(fpsCount) / (now - fpsWindowStart)
            fpsCount = 0
            fpsWindowStart = now
            let rounded = Int(measuredFPS.rounded())
            if rounded != lastReportedFPS {
                lastReportedFPS = rounded
                emit(.fps(rounded))
            }
        }

        let videoSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var requests: [VNRequest] = [faceRequest, handRequest]
        if let yoloRequest { requests.append(yoloRequest) }
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            return
        }

        let analysis = analyze(now: now, videoSize: videoSize)
        let events = machine.step(analysis.signals)

        var currentImage: CGImage?
        func current() -> CGImage? {
            if currentImage == nil { currentImage = renderProofImage(pixelBuffer) }
            return currentImage
        }

        if now - lastRingPush >= 0.12 {
            lastRingPush = now
            if let img = current() {
                ring.append((now, img))
                ring.removeAll { now - $0.time > 1.6 }
            }
        }

        for event in events {
            switch event {
            case .sipStarted:
                bumpEpisode()
                sipStartTime = now
            case .capture(let role, let lookback):
                let target = now - lookback
                var image: CGImage?
                var capturedAt = now
                if lookback > 0.05, let match = ring.min(by: { abs($0.time - target) < abs($1.time - target) }) {
                    image = match.image
                    capturedAt = match.time
                } else {
                    image = current()
                }
                if let image {
                    enqueueEncode(image, role: role, capturedAt: capturedAt)
                }
            case .tooShort:
                bumpEpisode()
            case .completed(let evidence):
                let id = episodeID
                let start = sipStartTime
                encodeQueue.async { [weak self] in
                    guard let self, id == self.encodeEpisodeID else { return }
                    let selected = SipEpisodeMachine.selectProofFrames(self.episodeFrames, sipStart: start)
                    self.emit(.episodeReady(frames: selected, evidence: evidence))
                }
            case .armed, .disarmed:
                break
            }
            emit(.machine(event))
        }

        let frame = VisionTrackingFrame(
            timestamp: now,
            videoSize: videoSize,
            faceRect: analysis.face,
            mouthRect: analysis.mouthRect,
            mouthPoint: analysis.mouthPoint,
            lipPoints: analysis.lips,
            eyePoints: analysis.eyes,
            vessel: analysis.vessel,
            handRect: analysis.hand,
            vesselNearMouth: analysis.signals.vesselNearMouth,
            handNearMouth: analysis.signals.handNearMouth,
            contact: machine.isContactActive,
            fps: measuredFPS
        )
        store.publish(frame, sip: machine.snapshot)

        let faceVisible = analysis.face != nil
        if faceVisible != lastFaceVisible {
            lastFaceVisible = faceVisible
            emit(.faceVisibility(faceVisible))
        }
    }

    private struct FrameAnalysis {
        var face: CGRect?
        var mouthRect: CGRect?
        var mouthPoint: CGPoint?
        var lips: [CGPoint]
        var eyes: [CGPoint]
        var hand: CGRect?
        var vessel: DetectedVessel?
        var signals: SipSignals
    }

    private func analyze(now: TimeInterval, videoSize: CGSize) -> FrameAnalysis {
        // Face + mouth
        var rawFace: CGRect?
        var rawMouthPoint: CGPoint?
        var rawMouthRect: CGRect?
        var rawLips: [CGPoint] = []
        var eyes: [CGPoint] = []

        if let face = faceRequest.results?.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) {
            let box = face.boundingBox
            rawFace = CoordinateMapper.visionToMirroredTopLeft(box)
            func toMirrored(_ p: CGPoint) -> CGPoint {
                CoordinateMapper.visionToMirroredTopLeft(CGPoint(x: box.origin.x + p.x * box.width, y: box.origin.y + p.y * box.height))
            }
            if let lips = face.landmarks?.outerLips, lips.pointCount > 2 {
                rawLips = lips.normalizedPoints.map(toMirrored)
                let xs = rawLips.map(\.x), ys = rawLips.map(\.y)
                if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() {
                    rawMouthRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                    rawMouthPoint = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
                }
            }
            for region in [face.landmarks?.leftEye, face.landmarks?.rightEye].compactMap({ $0 }) {
                eyes.append(contentsOf: region.normalizedPoints.map(toMirrored))
            }
            if rawMouthPoint == nil, let f = rawFace {
                rawMouthPoint = CGPoint(x: f.midX, y: f.minY + f.height * 0.78)
                rawMouthRect = CGRect(x: f.midX - f.width * 0.2, y: f.minY + f.height * 0.7, width: f.width * 0.4, height: f.height * 0.16)
            }
        }

        let face = faceFilter.update(rawFace, at: now)
        if let f = face {
            lastFaceWidthPx = f.width * videoSize.width
        }

        var mouthPoint: CGPoint?
        var mouthRect: CGRect?
        var lips: [CGPoint] = []
        if let raw = rawMouthPoint, let rawRect = rawMouthRect {
            let smoothed = mouthFilter.update(raw, at: now)
            let dx = smoothed.x - raw.x, dy = smoothed.y - raw.y
            mouthPoint = smoothed
            mouthRect = rawRect.offsetBy(dx: dx, dy: dy)
            lips = rawLips.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            lastMouth = (smoothed, mouthRect!, now)
        } else if let last = lastMouth {
            // Face hidden by the glass/hand or head tilted back: keep the last mouth position for a while.
            let maxAge: TimeInterval = machine.stage == .sipping ? 4.0 : 1.0
            if now - last.at <= maxAge {
                mouthPoint = last.point
                mouthRect = last.rect
            } else {
                lastMouth = nil
                mouthFilter.reset()
            }
        }

        // Hands: prefer the one holding the tracked vessel, else the one closest to the mouth.
        let handBoxes: [CGRect] = (handRequest.results ?? []).compactMap { obs in
            guard let points = try? obs.recognizedPoints(.all) else { return nil }
            let confident = points.values.filter { $0.confidence > 0.3 }
            guard confident.count >= 4 else { return nil }
            let mapped = confident.map { CoordinateMapper.visionToMirroredTopLeft($0.location) }
            let xs = mapped.map(\.x), ys = mapped.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
            return CGRect(x: minX - 0.02, y: minY - 0.02, width: maxX - minX + 0.04, height: maxY - minY + 0.04)
        }
        var rawHand: CGRect?
        if let vesselRect = vesselTracker.lastRect, let best = handBoxes.max(by: { Geometry.iou($0, vesselRect) < Geometry.iou($1, vesselRect) }),
           Geometry.iou(best, vesselRect) > 0.01 {
            rawHand = best
        } else if let mouthPoint {
            rawHand = handBoxes.min(by: {
                Geometry.distance(from: mouthPoint, to: $0) < Geometry.distance(from: mouthPoint, to: $1)
            })
        } else {
            rawHand = handBoxes.max(by: { $0.width * $0.height < $1.width * $1.height })
        }
        let hand = handFilter.update(rawHand, at: now)

        // Vessels
        let candidates: [VesselCandidate] = ((yoloRequest?.results as? [VNRecognizedObjectObservation]) ?? [])
            .compactMap { VesselCandidate(observation: $0) }
            .filter { $0.rect.width * $0.rect.height >= 0.004 }

        var vessel: DetectedVessel?
        var vesselVisible = false
        var vesselInHand = false
        var occludedInHand = false
        var vesselConfidence: Float = 0
        var vesselLabel: String?

        if yoloRequest != nil {
            let out = vesselTracker.update(candidates: candidates, hand: hand, mouth: mouthPoint, now: now, videoSize: videoSize)
            vessel = out.vessel
            vesselVisible = out.visible
            vesselInHand = out.inHand
            occludedInHand = out.occludedInHand
            vesselConfidence = out.confidence
            vesselLabel = out.label
        } else if let hand {
            // No detector model: treat a raised hand as the vessel so the flow still works.
            vessel = DetectedVessel(label: "VESSEL", confidence: 0.5, rect: hand, isOccluded: false, isHandFallback: true)
            vesselVisible = true
            vesselInHand = true
            vesselConfidence = 0.5
            vesselLabel = "VESSEL"
        }

        // Proximity tests in pixel space, scaled by face width.
        let faceWidthPx = lastFaceWidthPx > 0 ? lastFaceWidthPx : videoSize.width * 0.2
        var vesselNearMouth = false
        var handNearMouth = false
        if let mouthPoint {
            let mouthPx = Geometry.toPixels(mouthPoint, videoSize)
            if vesselVisible, let v = vessel {
                vesselNearMouth = Geometry.distance(from: mouthPx, to: Geometry.toPixels(v.rect, videoSize)) <= faceWidthPx * 0.22
            }
            if let hand {
                handNearMouth = Geometry.distance(from: mouthPx, to: Geometry.toPixels(hand, videoSize)) <= faceWidthPx * 0.20
            }
        }

        let signals = SipSignals(
            time: now,
            faceVisible: face != nil,
            vesselVisible: vesselVisible,
            vesselLabel: vesselLabel,
            vesselConfidence: vesselConfidence,
            vesselNearMouth: vesselNearMouth,
            vesselInHand: vesselInHand,
            vesselOccludedInHand: occludedInHand,
            handVisible: hand != nil,
            handNearMouth: handNearMouth
        )

        return FrameAnalysis(face: face, mouthRect: mouthRect, mouthPoint: mouthPoint, lips: lips, eyes: eyes, hand: hand, vessel: vessel, signals: signals)
    }

    // MARK: - Proof frames

    private func renderProofImage(_ pixelBuffer: CVPixelBuffer) -> CGImage? {
        let mirrored = CIImage(cvPixelBuffer: pixelBuffer).oriented(.upMirrored)
        let extent = mirrored.extent
        let scale = min(1.0, 768.0 / max(1, extent.width))
        let scaled = mirrored.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return ciContext.createCGImage(scaled, from: scaled.extent.integral)
    }

    private func enqueueEncode(_ image: CGImage, role: ProofRole, capturedAt: TimeInterval) {
        let id = episodeID
        let start = sipStartTime
        encodeQueue.async { [weak self] in
            guard let self, id == self.encodeEpisodeID else { return }
            let rep = NSBitmapImageRep(cgImage: image)
            guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return }
            let frame = ProofFrame(
                index: self.episodeFrames.count + 1,
                role: role,
                capturedAt: capturedAt,
                offsetSeconds: capturedAt - start,
                thumbnail: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)),
                jpegData: jpeg
            )
            self.episodeFrames.append(frame)
            self.emit(.frameCaptured(frame))
        }
    }

    // MARK: - Self-test support

    /// Runs the detector synchronously on a still image (used by `--selftest-detect`).
    func debugDetect(cgImage: CGImage) -> (faces: Int, hands: Int, candidates: [VesselCandidate], model: String) {
        var result: (Int, Int, [VesselCandidate], String) = (0, 0, [], "")
        visionQueue.sync {
            loadModelIfNeeded()
            var requests: [VNRequest] = [faceRequest, handRequest]
            if let yoloRequest { requests.append(yoloRequest) }
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            try? handler.perform(requests)
            let cands = ((yoloRequest?.results as? [VNRecognizedObjectObservation]) ?? []).compactMap { VesselCandidate(observation: $0) }
            result = (faceRequest.results?.count ?? 0, handRequest.results?.count ?? 0, cands.sorted { $0.score > $1.score }, engineStatus.badgeText)
        }
        return result
    }
}
