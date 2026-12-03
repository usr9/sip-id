import AppKit
import Foundation

/// Headless checks runnable over SSH without touching the screen:
///   SipID --selftest-machine            sip state machine scenarios
///   SipID --selftest-detect <dir>       CoreML/Vision detection on still images
///   SipID --selftest-judge <dir>        one real judge call with up to 5 images
enum SelfTest {
    static func run(arguments args: [String]) -> Int32 {
        var failures = 0
        if args.contains("--selftest-machine") {
            failures += machineTests()
        }
        if let i = args.firstIndex(of: "--selftest-detect"), i + 1 < args.count {
            failures += detectTest(directory: args[i + 1])
        }
        if let i = args.firstIndex(of: "--selftest-judge"), i + 1 < args.count {
            failures += judgeTest(directory: args[i + 1])
        }
        print(failures == 0 ? "SELFTEST PASS" : "SELFTEST FAIL (\(failures))")
        return failures == 0 ? 0 : 1
    }

    // MARK: - State machine scenarios

    private struct Segment {
        let duration: Double
        var vesselVisible = false
        var nearMouth = false
        var inHand = false
        var occludedInHand = false
        var handVisible = false
        var handNearMouth = false
        var confidence: Float = 0.6
    }

    private static func simulate(_ segments: [Segment], manualAt: Double? = nil) -> [SipMachineEvent] {
        let machine = SipEpisodeMachine()
        var events: [SipMachineEvent] = []
        var t = 100.0
        let start = t
        var manualSent = false
        for seg in segments {
            let end = t + seg.duration
            while t < end {
                if let m = manualAt, !manualSent, t - start >= m {
                    machine.requestManualSip()
                    manualSent = true
                }
                let s = SipSignals(
                    time: t,
                    faceVisible: true,
                    vesselVisible: seg.vesselVisible,
                    vesselLabel: seg.vesselVisible ? "CUP" : nil,
                    vesselConfidence: seg.vesselVisible ? seg.confidence : 0,
                    vesselNearMouth: seg.nearMouth,
                    vesselInHand: seg.inHand,
                    vesselOccludedInHand: seg.occludedInHand,
                    handVisible: seg.handVisible,
                    handNearMouth: seg.handNearMouth
                )
                events.append(contentsOf: machine.step(s))
                t += 1.0 / 30.0
            }
        }
        return events
    }

    private static func completed(_ events: [SipMachineEvent]) -> SipEvidence? {
        for e in events { if case .completed(let ev) = e { return ev } }
        return nil
    }

    private static func count(_ events: [SipMachineEvent], _ match: (SipMachineEvent) -> Bool) -> Int {
        events.filter(match).count
    }

    private static func machineTests() -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            print("\(ok ? "PASS" : "FAIL")  \(name)  \(detail)")
            if !ok { failures += 1 }
        }
        let armedInHand = Segment(duration: 1.0, vesselVisible: true, inHand: true, handVisible: true)
        let lowered = Segment(duration: 1.2, vesselVisible: true, inHand: true, handVisible: true)

        // 1. Normal sip: glass reaches mouth, vanishes against the face for 1.6s, comes back down.
        let e1 = simulate([
            armedInHand,
            Segment(duration: 0.4, vesselVisible: true, nearMouth: true, inHand: true, handVisible: true, handNearMouth: true),
            Segment(duration: 1.6, occludedInHand: true, handVisible: true, handNearMouth: true),
            lowered
        ])
        let ev1 = completed(e1)
        let caps1 = count(e1) { if case .capture = $0 { return true }; return false }
        check("normal sip through occlusion", ev1 != nil && (ev1?.contactSeconds ?? 0) > 1.8 && ev1?.isStrong == true && caps1 >= 5,
              "contact=\(String(format: "%.2f", ev1?.contactSeconds ?? 0))s captures=\(caps1) strong=\(ev1?.isStrong ?? false)")

        // 2. Quick touch: 0.4s at the lips is not a sip.
        let e2 = simulate([armedInHand, Segment(duration: 0.4, vesselVisible: true, nearMouth: true, inHand: true, handVisible: true), lowered])
        let tooShort2 = e2.contains { if case .tooShort = $0 { return true }; return false }
        check("quick touch rejected locally", completed(e2) == nil && tooShort2, "tooShort=\(tooShort2)")

        // 3. Bottle on the desk + scratching your face: never starts a sip.
        let e3 = simulate([
            Segment(duration: 1.0, vesselVisible: true, handVisible: true),
            Segment(duration: 2.0, vesselVisible: true, handVisible: true, handNearMouth: true)
        ])
        let started3 = e3.contains { if case .sipStarted = $0 { return true }; return false }
        check("desk bottle + hand at face ignored", !started3, "sipStarted=\(started3)")

        // 4. Clear glass vanishes and the hand is not detected either.
        let e4 = simulate([
            armedInHand,
            Segment(duration: 0.3, vesselVisible: true, nearMouth: true, inHand: true, handVisible: true),
            Segment(duration: 2.0),
            lowered
        ])
        let ev4 = completed(e4)
        check("glass invisible at mouth (no hand)", ev4 != nil && (ev4?.contactSeconds ?? 0) > 2.0,
              "contact=\(String(format: "%.2f", ev4?.contactSeconds ?? 0))s")

        // 5. Long chug.
        let e5 = simulate([armedInHand, Segment(duration: 6.0, vesselVisible: true, nearMouth: true, inHand: true, handVisible: true, handNearMouth: true), lowered])
        let ev5 = completed(e5)
        check("long 6s chug", ev5 != nil && (ev5?.contactSeconds ?? 0) > 5.5, "contact=\(String(format: "%.2f", ev5?.contactSeconds ?? 0))s")

        // 6. Manual capture with nothing detected.
        let e6 = simulate([Segment(duration: 4.0)], manualAt: 0.5)
        let ev6 = completed(e6)
        check("manual capture", ev6?.manual == true && ev6?.isStrong == false, "manual=\(ev6?.manual ?? false)")

        // 7. Low-confidence vessel never counts as strong evidence.
        var weak = armedInHand
        weak.confidence = 0.15
        var weakLowered = lowered
        weakLowered.confidence = 0.15
        let e7 = simulate([weak, Segment(duration: 1.5, vesselVisible: true, nearMouth: true, inHand: true, handVisible: true, confidence: 0.15), weakLowered])
        check("weak detection is not strong evidence", completed(e7)?.isStrong == false, "strong=\(completed(e7)?.isStrong ?? false)")

        // 8. Proof frame selection.
        let img = NSImage(size: NSSize(width: 2, height: 2))
        var frames = [ProofFrame(index: 1, role: .approach, capturedAt: 0.5, offsetSeconds: 0, thumbnail: img, jpegData: Data())]
        for i in 0..<8 {
            frames.append(ProofFrame(index: i + 2, role: .sip, capturedAt: 1.0 + Double(i) * 0.45, offsetSeconds: 0, thumbnail: img, jpegData: Data()))
        }
        frames.append(ProofFrame(index: 10, role: .release, capturedAt: 5.0, offsetSeconds: 0, thumbnail: img, jpegData: Data()))
        let chosen = SipEpisodeMachine.selectProofFrames(frames, sipStart: 1.0)
        let roles = chosen.map(\.role.label).joined(separator: ",")
        check("proof frame selection", chosen.count == 5 && roles == "APPROACH,SIP,SIP,SIP,LOWER" && chosen.map(\.index) == [1, 2, 3, 4, 5],
              "roles=\(roles) offsets=\(chosen.map { String(format: "%.1f", $0.offsetSeconds) })")

        // 9. Judge JSON parsing robustness.
        let parsed = try? HydrationJudgePrompt.parseVerdictJSON(from: "```json\n{\"verified\": \"true\", \"confidence\": 87, \"vessel\": \"glass\", \"roast\": \"\"}\n```", providerLabel: "T")
        check("lenient verdict parsing", parsed?.verified == true && abs((parsed?.confidence ?? 0) - 0.87) < 0.001 && !(parsed?.roast.isEmpty ?? true), "verdict=\(String(describing: parsed?.verified))")
        let truncated = (try? HydrationJudgePrompt.parseVerdictJSON(from: "{\"verified\":", providerLabel: "T")) == nil
        check("truncated JSON is an error, not a verdict", truncated, "")

        return failures
    }

    // MARK: - Detection on still images

    private static func loadImages(_ directory: String, limit: Int = 200) -> [(String, CGImage)] {
        let url = URL(fileURLWithPath: directory)
        let files = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.prefix(limit).compactMap { file in
            guard let image = NSImage(contentsOf: file),
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            return (file.lastPathComponent, cg)
        }
    }

    private static func detectTest(directory: String) -> Int {
        let pipeline = CameraPipeline()
        let images = loadImages(directory)
        guard !images.isEmpty else {
            print("FAIL  no images in \(directory)")
            return 1
        }
        var hits = 0
        var modelName = ""
        let started = CFAbsoluteTimeGetCurrent()
        for (name, image) in images {
            let r = pipeline.debugDetect(cgImage: image)
            modelName = r.model
            let top = r.candidates.first
            let label = top.flatMap { c in c.classScores.max(by: { $0.value < $1.value })?.key } ?? "-"
            if let top, top.score >= 0.30 { hits += 1 }
            print(String(format: "%@  faces=%d hands=%d vessel=%@ %.2f", name, r.faces, r.hands, label, top?.score ?? 0))
        }
        let ms = (CFAbsoluteTimeGetCurrent() - started) / Double(images.count) * 1000
        print(String(format: "DETECT  model=%@  vessel>=0.30 in %d/%d images  avg %.0f ms/image (face+hands+YOLO)", modelName, hits, images.count, ms))
        return modelName.contains("NEURAL ENGINE") ? 0 : 1
    }

    // MARK: - Real judge call

    private static func judgeTest(directory: String) -> Int {
        let images = loadImages(directory, limit: 5)
        guard !images.isEmpty else {
            print("FAIL  no images in \(directory)")
            return 1
        }
        let roles: [ProofRole] = [.approach, .sip, .sip, .sip, .release]
        let frames: [ProofFrame] = images.enumerated().compactMap { i, item in
            let rep = NSBitmapImageRep(cgImage: item.1)
            guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
            return ProofFrame(index: i + 1, role: roles[min(i, roles.count - 1)], capturedAt: Double(i) * 0.6, offsetSeconds: Double(i) * 0.6 - 0.6, thumbnail: NSImage(cgImage: item.1, size: .zero), jpegData: jpeg)
        }
        var evidence = SipEvidence()
        evidence.contactSeconds = 1.6
        evidence.sawVesselAtMouth = true
        evidence.peakVesselConfidence = 0.7
        evidence.vesselLabel = "GLASS"

        let judge: HydrationJudge? = MainActor.assumeIsolated { SettingsStore.shared.makeJudge() }
        guard let judge else {
            print("SKIP  judge provider is on-device only")
            return 0
        }

        final class Box: @unchecked Sendable { var failures = 0 }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            let health = await judge.healthCheck()
            print("HEALTH  \(judge.displayLabel)  ok=\(health.ok)  \(health.message)")
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                let v = try await judge.verifyWithRetry(frames: frames, evidence: evidence)
                print(String(format: "VERDICT  verified=%@ sip_probability=%.2f confidence=%.2f vessel=%@ at_lips=%@ (%.1fs)", String(v.verified), v.sipProbability, v.confidence, v.vessel, String(v.vesselAtLips), CFAbsoluteTimeGetCurrent() - t0))
                print("OBSERVATIONS  \(v.observations)")
                print("ROAST  \(v.roast)")
            } catch {
                print("FAIL  judge error: \(error.localizedDescription)")
                box.failures = 1
            }
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now() + 0.05) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return box.failures
    }
}
