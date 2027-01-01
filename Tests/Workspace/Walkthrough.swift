import AppKit
import AVFoundation
import QuartzCore

/// Record the test window's own layers, never the display. This executable
/// has no event tap, external sensor or output controller.
@MainActor
enum Walkthrough {
    static func record(_ wc: DashboardWindowController, to dir: URL) throws {
        guard let ws = wc.workspace, let w = wc.window, let root = w.contentView, let layer = root.layer else {
            throw StatsError("The test dashboard is missing.")
        }
        let home = CommandLine.arguments.contains("--overview-movie")
        let url = dir.appendingPathComponent(home ? "Key-Stats-Overview.mp4" : "Key-Stats-Walkthrough.mp4")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        let output = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = Int(root.bounds.width), height = Int(root.bounds.height)
        let fps: Int32 = home ? 60 : 30
        let config: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: home ? 8_000_000 : 3_800_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]
        let stream = AVAssetWriterInput(mediaType: .video, outputSettings: config)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: stream, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard output.canAdd(stream) else { throw StatsError("No compatible video encoder.") }
        output.add(stream)
        guard output.startWriting() else { throw output.error ?? StatsError("Cannot write the walkthrough.") }
        output.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw StatsError("No video pixel buffer pool.") }
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let start = CACurrentMediaTime()

        func progress(_ t: Double, _ a: Double, _ b: Double) -> Double { settle((t-a) / (b-a)) }
        func edges() -> EdgeWorkspace? { ws.subviews.compactMap { $0 as? EdgeWorkspace }.first }
        let canvas = ws.canvas
        var events: [(Double, () -> Void)] = [
            (0.85, { canvas.keyboard.onHover?(49) }),
            (1.19, { canvas.keyboard.onChoose?(49) }),
            (1.94, { canvas.keyboard.onHover?(nil); canvas.keyboard.onChoose?(49) }),
            (2.4, { ws.select(.zone(6)) }),
            (3.4, { ws.select(nil) }),
            (3.7, { wc.openWorkspace(.trackpad) }),
            (5.55, { canvas.inspect(nil) }),
            (5.7, { ws.setMode(.clicks) }),
            (6.6, { ws.setMode(.swipes) }),
            (7.55, { ws.setDevice(.magic) }),
            (8.5, { ws.replay() }),
            (10.4, { canvas.stopReplay(); ws.setMode(.heatmap) }),
            (11.05, { ws.setDevice(.macBook) }),
            (11.9, { wc.openWorkspace(.controls) }),
            (12.95, { edges()?.interact(.press, at: .init(x: 0.016, y: 0.62)) }),
            (14.2, { edges()?.interact(.lift, at: .init(x: 0.016, y: 0.54)) }),
            (14.95, { edges()?.choosePage(.corners) }),
            (15.95, { edges()?.choosePage(.windows) }),
            (16.6, { edges()?.interact(.press, at: .init(x: 0.55, y: 0.52)) }),
            (18.2, { edges()?.interact(.lift, at: .init(x: 0.25, y: 0.43)) }),
            (18.9, { wc.openWorkspace(.keyboard) }),
            (19.9, {
                let buttons = WorkspaceTests.descendants(root).compactMap { $0 as? PlyClickButton }
                _ = buttons.first { $0.title == "Relief" && !$0.isHiddenOrHasHiddenAncestor }?.accessibilityPerformPress()
            }),
            (21.5, { wc.openWorkspace(.macBook) }),
        ]
        if home {
            events = [
                (0, { ws.animateOpening() }),
                (1.0, { ws.canvas.keyboard.onHover?(49) }),
                (1.4, { ws.canvas.keyboard.onChoose?(49) }),
                (2.18, { ws.canvas.keyboard.onHover?(nil); ws.showOverview(.summary) }),
                (2.78, { ws.overview?.values.highlight?(.zone(6)); ws.overview?.values.probe = 6 }),
                (3.4, { ws.overview?.values.highlight?(nil); ws.overview?.values.probe = nil }),
                (3.73, { ws.overview?.values.previewEdge?(.left) }),
                (4.45, { ws.overviewAction(.inspectEdge(.left)) }),
                (5.42, { ws.canvas.onEdgeEvent?(.press, CGPoint(x: 0.96, y: 0.5)) }),
                (6.2, { ws.canvas.onEdgeEvent?(.press, CGPoint(x: 0.5, y: 0.03)) }),
                (6.97, { ws.toggleOverviewSettings() }),
                (8.0, { ws.toggleOverviewSettings() }),
                (8.75, { wc.openWorkspace(.keyboard) }),
                (9.94, { wc.openWorkspace(.macBook) }),
                (10.95, { wc.openWorkspace(.trackpad) }),
                (12.27, { wc.openWorkspace(.macBook) })
            ]
        }
        let frameCount = Int(fps) * (home ? 14 : 23)
        for index in 0..<frameCount {
            let time = Double(index) / Double(fps)
            let deadline = start + time
            repeat {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: min(0.005, max(0.0001, deadline - CACurrentMediaTime()))))
            } while deadline > CACurrentMediaTime()
            while let event = events.first, event.0 <= time { events.removeFirst().1() }
            if !home && (4.38...5.53).contains(time) {
                let u = progress(time, 4.38, 5.53)
                canvas.inspect(.init(x: 0.27 + 0.36 * u, y: 0.73 - 0.36 * u))
            }
            if !home && (12.95...14.19).contains(time) {
                let y = 0.62 - 0.18 * progress(time, 12.95, 13.58) + 0.1 * progress(time, 13.62, 14.19)
                edges()?.interact(.drag, at: .init(x: 0.016, y: y))
            }
            if !home && (16.6...18.19).contains(time) {
                let x = 0.55 - 0.3 * progress(time, 16.6, 17.25)
                let y = 0.52 - 0.33 * progress(time, 17.25, 17.8)
                edges()?.interact(.drag, at: .init(x: x, y: y))
            }
            try autoreleasepool {
                root.layoutSubtreeIfNeeded()
                root.displayIfNeeded()
                CATransaction.flush()
                let timeout = CACurrentMediaTime() + 2
                while !stream.isReadyForMoreMediaData {
                    if CACurrentMediaTime() > timeout { throw output.error ?? StatsError("Video encoding stalled.") }
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.004))
                }
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                    throw StatsError("Could not allocate a video frame.")
                }
                CVPixelBufferLockBaseAddress(buffer, [])
                guard let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                        space: space, bitmapInfo: info) else {
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    throw StatsError("Invalid video bitmap.")
                }
                c.translateBy(x: 0, y: CGFloat(height))
                c.scaleBy(x: 1, y: -1)
                c.interpolationQuality = .high
                (layer.presentation() ?? layer).render(in: c)
                c.flush()
                CVPixelBufferUnlockBaseAddress(buffer, [])
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: fps))
                else { throw output.error ?? StatsError("Could not encode the walkthrough.") }
            }
        }
        stream.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        output.finishWriting { done.signal() }
        guard done.wait(timeout: .now()+10) == .success && output.status == .completed else {
            throw output.error ?? StatsError("Could not finish the walkthrough.")
        }
        print("Saved \(frameCount) native frames at \(fps) fps in \(url.path)")
    }
}
