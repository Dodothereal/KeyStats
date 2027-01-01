import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String,
            file: StaticString = #fileID, line: UInt = #line) {
    if !condition() {
        FileHandle.standardError.write(Data("\(file) line \(line) — \(message)\n".utf8))
        exit(1)
    }
}

func sample(_ time: Double, _ count: Int32 = 1, x: Float = 0.3, y: Float = 0.2,
            path: Int32 = 7, device: UInt64 = 1, kind: Int32 = 0) -> SensorFrame {
    SensorFrame(device: device, time: time, x: x, y: y, path: path, count: count, kind: kind)
}

@main enum SensorTests {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.isEmpty {
            testDecoder()
            testBuffer()
            testDriver()
            testClicks()
            testMotion()
            testCancellation()
            print("Sensor decoder, queue, driver lifecycle and gesture tests passed.")
            return
        }
        guard args.first == "--probe", args.count <= 2,
              let seconds = Double(args.count == 2 ? args[1] : "3"), (0.1...60).contains(seconds) else {
            print("Usage ./test-sensor.sh [--probe [seconds]]")
            exit(64)
        }
        probe(seconds: seconds)
    }

    // This probe never requests input monitoring, watches other devices,
    // synthesizes input, or logs samples. Exit 2 means no built-in pad opened.
    // Exit 4 means fewer than 90% of frames arrived in the click matching window.
    private static func probe(seconds: Double) {
        // Some framework builds print hardware diagnostics on first open.
        // Isolate those in this probe process, including any shutdown output.
        let output = dup(STDOUT_FILENO)
        guard output >= 0, freopen("/dev/null", "w", stdout) != nil,
              freopen("/dev/null", "w", stderr) != nil else { exit(3) }
        let summary = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        let sensor = TrackpadSensor()
        let classifier = StrokeClassifier()
        var frames = 0, gestures = 0, aligned = 0
        classifier.emit = { _ in gestures += 1 }
        let status = sensor.probeBuiltIn { frame in
            frames += 1
            let now = Double(DispatchTime.now().uptimeNanoseconds) * 1e-9
            if abs(now - frame.time) <= 0.045 { aligned += 1 }
            classifier.feed(frame)
        }
        if status.builtIn > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                CFRunLoopStop(CFRunLoopGetMain())
            }
            CFRunLoopRun()
        }
        sensor.stop()
        classifier.reset()
        summary.write(Data("frames=\(frames) gestures=\(gestures)\n".utf8))
        if status.builtIn == 0 { exit(2) }
        if aligned * 10 < frames * 9 { exit(4) }
    }
}
