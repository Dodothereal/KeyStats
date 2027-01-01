import Darwin
import Foundation

func pipeTests() {
    signal(SIGPIPE, SIG_IGN)
    let k = fixture("pressure", viewing: true)
    var fds = [Int32](repeating: -1, count: 2)
    expect(pipe(&fds) == 0)
    for fd in fds { expect(fcntl(fd, F_SETFL, O_NONBLOCK) == 0) }
    var payload: Data?
    var keyBuilds = 0, companionBuilds = 0
    let writer = MenuWriter(fd: fds[1]) { request in
        if request == .companion {
            companionBuilds += 1
            return MenuWire.companion(payload)
        }
        keyBuilds += 1
        return k.packet(request)
    }
    var stream = Data()
    func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(fds[0], &buffer, buffer.count)
            if count > 0 { stream.append(buffer, count: count) }
            else if count < 0 && errno == EINTR { continue }
            else {
                expect(count == 0 || errno == EAGAIN || errno == EWOULDBLOCK)
                return
            }
        }
    }
    func collect() -> [TestFrame] {
        until {
            readAvailable()
            return !writer.inFlight && !writer.queued && !writer.scheduled
        }
        readAvailable()
        defer { stream.removeAll() }
        return TestFrame.parse(stream)
    }

    k.press(5)
    writer.send(.full)
    expect(collect().count == 1)
    payload = Data(repeating: 0x5C, count: 4_194_304)
    writer.send(.companion)
    expect(writer.inFlight)
    readAvailable()
    expect(stream.count > 8 && stream.count < 4_194_312)
    expect(k.clear())
    writer.send([.reset, .timeChanged, .openUpdates, .updateStatusChanged])
    k.press(6)
    payload = Data("latest".utf8)
    for _ in 0..<10_000 { writer.send([.keyboard, .companion]) }
    writer.schedule(.companion)
    writer.schedule(.keyboard)
    expect(!writer.scheduled)
    expect(writer.inFlight && writer.queued && keyBuilds == 1 && companionBuilds == 1)
    let output = collect()
    expect(output.count == 3 && keyBuilds == 2 && companionBuilds == 2)
    expect(output[0].magic == 0x3150534B && output[0].payload == Data(repeating: 0x5C, count: 4_194_304))
    expect(output[1].magic == 0x3153534B && output[1].flags == 125)
    expect(k.live?.current?.counts == [6: Counts(presses: 1)])
    expect(output[2].magic == 0x3150534B && output[2].payload == payload)

    for _ in 0..<1_000 { writer.schedule(.companion) }
    let purePad = collect()
    expect(purePad.count == 1 && purePad[0].payload == payload && keyBuilds == 2 && companionBuilds == 3)
    for _ in 0..<1_000 { writer.schedule(.keyboard) }
    let pureKey = collect()
    expect(pureKey.count == 1 && pureKey[0].flags == 1 && keyBuilds == 3 && companionBuilds == 3)

    payload = nil
    writer.send(.companion)
    expect(collect().isEmpty)
    payload = Data(repeating: 0, count: 4_194_305)
    writer.send(.companion)
    expect(collect().isEmpty)
    payload = Data()
    writer.send(.companion)
    expect(collect().first?.payload == Data())

    // Saturate again with keyboard frames, then wait for a single fresh
    // companion frame without corrupting any of the short keyboard writes.
    for _ in 0..<10_000 {
        writer.send(.full)
        if writer.inFlight { break }
    }
    expect(writer.inFlight)
    payload = Data([7, 8, 9])
    writer.send(.companion)
    let backlog = collect()
    expect(backlog.count > 2 && backlog.last?.payload == payload)
    expect(backlog.dropLast().allSatisfy { $0.magic == 0x3153534B && $0.flags == 9 })

    // Closing a reader while a resumed write source is blocked must tear
    // down the writer and its dispatch source without a SIGPIPE or busy loop.
    payload = Data(repeating: 7, count: 1_048_576)
    writer.send(.companion)
    expect(writer.inFlight)
    writer.schedule(.keyboard)
    Darwin.close(fds[0])
    until { !writer.connected && fcntl(fds[1], F_GETFD) < 0 }
    expect(!writer.inFlight && !writer.queued && !writer.scheduled)
    writer.close()

    // Once drained the source is suspended. It must also be safe to close
    // directly in this state, without first writing another byte.
    expect(pipe(&fds) == 0)
    for fd in fds { expect(fcntl(fd, F_SETFL, O_NONBLOCK) == 0) }
    let suspended = MenuWriter(fd: fds[1]) { _ in MenuWire.companion(payload) }
    suspended.send(.companion)
    expect(suspended.inFlight)
    until {
        readAvailable()
        return !suspended.inFlight
    }
    suspended.close()
    until { fcntl(fds[1], F_GETFD) < 0 }
    Darwin.close(fds[0])
    print("PASS  Real nonblocking pipes, 4 MiB partial KSP1, 10,000 coalesced requests, KSS1, EPIPE")
}
