import Darwin
import Foundation

#if UPDATER_E2E
// The isolated updater suite runs the actual menu check, dashboard pipes and
// quit veto without starting AppKit, an input tap, or the trackpad driver.
@main
enum UpdaterMenuFixture {
    @MainActor static func main() throws {
        let env = ProcessInfo.processInfo.environment
        let home = URL(fileURLWithPath: env["CFFIXED_USER_HOME"]!, isDirectory: true)
        let directory = URL(fileURLWithPath: env["KEYSTATS_UPDATE_DIR"]!, isDirectory: true)
        let root = home.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("e2e-updater.") &&
                     root.deletingLastPathComponent().lastPathComponent == ".build" &&
                     directory.path.hasPrefix(root.path + "/") && Bundle.main.bundleURL.path.hasPrefix(root.path + "/"))
        func marker(_ name: String) -> URL { directory.appendingPathComponent(name) }
        if CommandLine.arguments.contains("--dashboard") {
            try Data().write(to: marker("dashboard-ready"))
            _ = FileHandle.standardInput.readDataToEndOfFile()
            return
        }

        let updates = MenuUpdates.forMainBundle()
        let companion = TrackpadCompanion()
        companion.canFlush = !FileManager.default.fileExists(atPath: marker("fail-save").path)
        let keyboard = MenuKeyboard()
        keyboard.open(at: home.appendingPathComponent("Library/Application Support/Key Stats/Stats.sqlite"))
        precondition(keyboard.storage != nil)
        var menu: MenuDaemon!
        menu = MenuDaemon(background: true, companion: companion, keyboard: keyboard, paused: true,
                          dashboardPath: CommandLine.arguments[0], updates: updates) {
            guard menu.shouldTerminate() == .terminateNow else { return }
            menu.applicationWillTerminate(Notification(name: Notification.Name("FixtureQuit")))
            exit(0)
        }
        menu.startCompanion()
        let finished = updates.finished
        updates.finished = { quit in
            finished(quit)
            try! Data((quit ? "refused" : "deferred").utf8).write(to: marker("completion"), options: .atomic)
        }
        signal(SIGUSR1, SIG_IGN)
        let openDashboard = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        openDashboard.setEventHandler { menu.openDashboard() }
        openDashboard.resume()
        signal(SIGUSR2, SIG_IGN)
        let quitLater = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        quitLater.setEventHandler { menu.handleCommand(UInt8(ascii: "Q")) }
        quitLater.resume()
        updates.schedule(.init(initial: env["KEYSTATS_UPDATE_INITIAL_DELAY"], interval: env["KEYSTATS_UPDATE_POLL_INTERVAL"]))
        withExtendedLifetime((openDashboard, quitLater)) { RunLoop.main.run() }
    }
}
#else
private func runningPIDTests(in directory: URL) throws {
    let app = directory.appendingPathComponent("PID Probe.app", isDirectory: true)
    let subpath = "Contents/MacOS/KeyStats"
    let executable = app.appendingPathComponent(subpath)
    try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    let testBinary = URL(fileURLWithPath: CommandLine.arguments[0])
    try FileManager.default.copyItem(at: testBinary, to: executable)
    let child = Process()
    child.executableURL = executable
    child.arguments = ["--pid-fixture"]
    let ready = Pipe(), finish = Pipe()
    child.standardOutput = ready
    child.standardInput = finish
    try child.run()
    defer {
        finish.fileHandleForWriting.closeFile()
        child.waitUntilExit()
    }
    let pid = child.processIdentifier
    precondition(ready.fileHandleForReading.readData(ofLength: 1) == Data([1]), "PID test helper did not start")
    let real = try UpdaterTools.runningPIDs(insideApp: app)
    precondition(real == [pid])
    let wrong = try UpdaterTools.runningPIDs(insideApp: app, executableSubpath: "Contents/Helpers/Other")
    precondition(wrong.isEmpty)

    // Keep proc_pidpath real while placing the running executable in every
    // slot of a non-multiple-of-four list, independent of OS process order.
    let count = 13
    for index in 0..<count {
        let matches = try UpdaterTools.runningPIDs(insideApp: app, executableSubpath: subpath) { buffer, bytes in
            if let buffer {
                precondition(bytes >= count * MemoryLayout<pid_t>.stride)
                buffer.assumingMemoryBound(to: pid_t.self)[index] = pid
            }
            return Int32(count)
        }
        precondition(matches == [pid], "Missed process at index \(index)")
    }
    for result in [-1, 0, 1] {
        let incomplete = try? UpdaterTools.runningPIDs(insideApp: app) { buffer, bytes in
            if buffer == nil { return 1 }
            return result == 1 ? bytes / Int32(MemoryLayout<pid_t>.stride) : Int32(result)
        }
        precondition(incomplete == nil, "An incomplete process scan must not look like a clean exit")
    }
}

func updaterTests(directory: URL) throws {
    // 1. SemVer parsing & ordering
    precondition(SemVer("1.1.1")?.normalized == "1.1.1")
    precondition(SemVer("v1.2.0")?.normalized == "1.2.0")
    precondition(SemVer("V2.0")?.normalized == "2.0")
    precondition(SemVer("1.2") == SemVer("1.2.0"))
    precondition(SemVer("1.2.0+build.42") == SemVer("1.2.0"))
    precondition(SemVer("1.2.0")! < SemVer("1.10.0")!)
    precondition(SemVer("1.2.0-alpha")! < SemVer("1.2.0-alpha.1")!)
    precondition(SemVer("1.2.0-beta.2")! < SemVer("1.2.0-beta.10")!)
    precondition(SemVer("1.2.0-beta.10")! < SemVer("1.2.0-rc.1")!)
    precondition(SemVer("1.2.0-rc.1")! < SemVer("1.2.0")!)
    precondition(SemVer("1.2.0")! < SemVer("1.2.1")!)
    precondition(SemVer("1.9.9")! < SemVer("2.0.0")!)
    precondition(SemVer("1.2.0-rc.1")!.isPrerelease && !SemVer("1.2.0")!.isPrerelease)

    for bad in ["", "v", "1..2", "1.2.", "-1.0.0", "1.2.3.4.5", "1.2.0-", "1.2.0+", "abc", "1.2.0-beta..1", "1.a.0"] {
        precondition(SemVer(bad) == nil, "Expected invalid SemVer: \(bad)")
    }
    precondition(SemVer.currentOSMatches(minimumSystemVersion: "15.0"))
    precondition(!SemVer.currentOSMatches(minimumSystemVersion: "999.0"))

    // 2. Trusted URL & redirect pinning
    precondition(UpdaterSecurity.isAllowedAPIURL(URL(string: "https://api.github.com/repos/Dodothereal/KeyStats/releases/latest")!))
    precondition(UpdaterSecurity.isAllowedAPIURL(URL(string: "http://127.0.0.1:8080/releases/latest")!))
    precondition(!UpdaterSecurity.isAllowedAPIURL(URL(string: "http://api.github.com/repos/Dodothereal/KeyStats/releases/latest")!))
    precondition(!UpdaterSecurity.isAllowedAPIURL(URL(string: "https://evil.example.com/releases/latest")!))
    precondition(!UpdaterSecurity.isAllowedAPIURL(URL(string: "https://api.github.com.evil.com/releases/latest")!))

    precondition(UpdaterSecurity.isAllowedDownloadURL(URL(string: "https://github.com/Dodothereal/KeyStats/releases/download/v1.2.0/KeyStats-1.2.0-arm64.zip")!, allowLocalhost: false))
    precondition(UpdaterSecurity.isAllowedDownloadURL(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/foo.zip")!, allowLocalhost: false))
    precondition(UpdaterSecurity.isAllowedDownloadURL(URL(string: "https://release-assets.githubusercontent.com/foo.zip")!, allowLocalhost: false))
    precondition(!UpdaterSecurity.isAllowedDownloadURL(URL(string: "http://objects.githubusercontent.com/foo.zip")!, allowLocalhost: false))
    precondition(!UpdaterSecurity.isAllowedDownloadURL(URL(string: "https://evil.com/KeyStats.zip")!, allowLocalhost: false))
    precondition(!UpdaterSecurity.isAllowedDownloadURL(URL(string: "http://127.0.0.1:9000/a.zip")!, allowLocalhost: false))
    precondition(UpdaterSecurity.isAllowedDownloadURL(URL(string: "http://127.0.0.1:9000/a.zip")!, allowLocalhost: true))

    // 3. SHA-256 normalization, checksum parsing, and streaming digest
    let validHash = String(repeating: "a1b2c3d4", count: 8)
    precondition(UpdaterSecurity.normalizeSHA256("sha256:" + validHash.uppercased()) == validHash)
    precondition(UpdaterSecurity.normalizeSHA256("  \(validHash)\n") == validHash)
    precondition(UpdaterSecurity.normalizeSHA256("sha256:short") == nil)
    precondition(UpdaterSecurity.normalizeSHA256(String(repeating: "z", count: 64)) == nil)

    let otherHash = String(repeating: "12345678", count: 8)
    let sumsText = """
    # comment line
    \(otherHash)  KeyStats-1.2.0-x86_64.zip
    \(validHash.uppercased()) *./KeyStats-1.2.0-arm64.zip
    """
    precondition(UpdaterSecurity.parseChecksumFile(sumsText, forAsset: "KeyStats-1.2.0-arm64.zip") == validHash)
    precondition(UpdaterSecurity.parseChecksumFile(sumsText, forAsset: "KeyStats-1.2.0-x86_64.zip") == otherHash)
    precondition(UpdaterSecurity.parseChecksumFile(sumsText, forAsset: "missing.zip") == nil)
    precondition(UpdaterSecurity.parseChecksumFile(validHash + "\n", forAsset: "KeyStats-1.2.0-arm64.zip") == validHash)

    let sampleDir = directory.appendingPathComponent("updater-unit-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: sampleDir) }

    let emptyFile = sampleDir.appendingPathComponent("empty.bin")
    try Data().write(to: emptyFile)
    let emptyDigest = try UpdaterSecurity.sha256(fileURL: emptyFile)
    precondition(emptyDigest == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

    let bigFile = sampleDir.appendingPathComponent("big.bin")
    try Data(repeating: 0x41, count: 200_000).write(to: bigFile)
    let bigDigest = try UpdaterSecurity.sha256(fileURL: bigFile)
    precondition(bigDigest.count == 64)

    // 4. GitHub Release JSON parsing and asset selection
    let releaseJSON = """
    {
      "tag_name": "v1.2.0",
      "name": "Key Stats 1.2.0",
      "body": "Added automatic GitHub updates.",
      "html_url": "https://github.com/Dodothereal/KeyStats/releases/tag/v1.2.0",
      "draft": false,
      "prerelease": false,
      "published_at": "2026-12-26T12:00:00Z",
      "assets": [
        {
          "name": "KeyStats-1.2.0-x86_64.zip",
          "browser_download_url": "https://github.com/Dodothereal/KeyStats/releases/download/v1.2.0/KeyStats-1.2.0-x86_64.zip",
          "size": 100000
        },
        {
          "name": "KeyStats-1.2.0-dSYM.zip",
          "browser_download_url": "https://github.com/Dodothereal/KeyStats/releases/download/v1.2.0/KeyStats-1.2.0-dSYM.zip",
          "size": 50000
        },
        {
          "name": "KeyStats-1.2.0-arm64.zip",
          "browser_download_url": "https://github.com/Dodothereal/KeyStats/releases/download/v1.2.0/KeyStats-1.2.0-arm64.zip",
          "size": 850000,
          "digest": "sha256:\(validHash)"
        },
        {
          "name": "SHA256SUMS.txt",
          "browser_download_url": "https://github.com/Dodothereal/KeyStats/releases/download/v1.2.0/SHA256SUMS.txt",
          "size": 128
        }
      ]
    }
    """
    let parsed = try GitHubReleaseParser.parse(Data(releaseJSON.utf8))
    precondition(parsed.version == "1.2.0" && parsed.assetName == "KeyStats-1.2.0-arm64.zip")
    precondition(parsed.expectedSHA256 == validHash && parsed.checksumAssetName == "SHA256SUMS.txt")
    let assets = try JSONDecoder().decode(GitHubReleasePayload.self, from: Data(releaseJSON.utf8)).assets
    let full = GitHubReleasePayload.Asset(name: "KeyStats-1.2.0-with-edges-universal.zip",
        browserDownloadURL: "https://github.com/download/full.zip", size: 100, digest: otherHash, contentType: nil)
    for choices in [[full] + assets, assets + [full]] {
        precondition(GitHubReleaseParser.selectZipAsset(from: choices)?.name == parsed.assetName)
        precondition(GitHubReleaseParser.selectZipAsset(from: choices, includesEdgeControls: true)?.name == full.name)
    }
    precondition(ReleaseNotes.plain("## New\n\n![Overlay](https://x/y.png)\n\n\n- **Dots** in [Trackpad](https://x)\n* `gh`\n<img src=\"a\">") == "New\n\n• Dots in Trackpad\n• gh")
    // Use the plist that ships. Its public repository key must not win.
    var shipped = try UpdaterTools.readPlist(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Info.plist"))
    for edges in [false, true] {
        let contents = directory.appendingPathComponent("channel-\(edges).app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        shipped["KSIncludesEdgeControls"] = edges
        try PropertyListSerialization.data(fromPropertyList: shipped, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let engine = try UpdaterEngine(appBundleURL: contents.deletingLastPathComponent())
        precondition(engine.usesEdgeChannel == edges)
        precondition(engine.apiURL.path == (edges ? "/repos/Dodothereal/ply-edge/releases" : "/repos/Dodothereal/KeyStats/releases/latest"))
    }
    // The Edge Controls channel shares a repository with an unrelated app.
    func edgeRelease(_ tag: String, extra: String = "") -> String {
        """
        {"tag_name": "\(tag)", "html_url": "https://github.com/x/y/releases/tag/\(tag)", "draft": \(extra == "draft"),
         "prerelease": \(extra == "pre"), "assets": [{"name": "KeyStats-with-edges-arm64.zip", "size": 900, "digest": "sha256:\(validHash)",
         "url": "https://api.github.com/repos/x/y/releases/assets/\(tag.hashValue.magnitude % 1000)",
         "browser_download_url": "https://github.com/x/y/releases/download/\(tag)/KeyStats.zip"}]}
        """
    }
    let list = ["v9.0.0", "key-stats-v2.9.0", "key-stats-v2.10.0", "key-stats-v3.0.0-beta", "key-stats-vNext"].map { edgeRelease($0) }
        + [edgeRelease("key-stats-v8.0.0", extra: "draft"), edgeRelease("key-stats-v7.0.0", extra: "pre")]
    let edge = try GitHubReleaseParser.parseEdgeList(Data("[\(list.joined(separator: ","))]".utf8))
    precondition(edge?.tagName == "key-stats-v3.0.0-beta")
    let stable = try GitHubReleaseParser.parseEdgeList(Data("[\(list[0]),\(list[1]),\(list[2])]".utf8))
    precondition(stable?.version == "2.10.0" && stable?.tagName == "key-stats-v2.10.0")
    precondition(stable?.assetURL.hasPrefix("https://api.github.com/") == true)
    let unrelated = try GitHubReleaseParser.parseEdgeList(Data("[\(list[0])]".utf8))
    precondition(unrelated == nil)
    precondition((try? GitHubReleaseParser.parseEdgeList(Data("{}".utf8))) == nil)
    let sidecar = GitHubReleasePayload.Asset(name: parsed.assetName + ".sha256",
        browserDownloadURL: parsed.assetURL + ".sha256", size: 65, digest: nil, contentType: nil)
    precondition(GitHubReleaseParser.selectChecksumAsset(from: [sidecar], forZip: full.name) == nil)
    precondition(GitHubReleaseParser.selectChecksumAsset(from: [sidecar], forZip: parsed.assetName)?.name == sidecar.name)

    let draftJSON = releaseJSON.replacingOccurrences(of: "\"draft\": false", with: "\"draft\": true")
    precondition((try? GitHubReleaseParser.parse(Data(draftJSON.utf8))) == nil)
    let preJSON = releaseJSON.replacingOccurrences(of: "\"prerelease\": false", with: "\"prerelease\": true")
    precondition((try? GitHubReleaseParser.parse(Data(preJSON.utf8))) == nil)

    // 5. Code signing output parser and compatibility matrix
    let devIDOut = """
    Identifier=app.devved.keystats
    Authority=Developer ID Application: Example Corp (TEAM123456)
    TeamIdentifier=TEAM123456
    """
    let appleDevOut = """
    Identifier=app.devved.keystats
    Authority=Apple Development: dev@example.com (ABC)
    TeamIdentifier=TEAM123456
    """
    let otherTeamOut = """
    Identifier=app.devved.keystats
    Authority=Developer ID Application: Other Corp (OTHER99999)
    TeamIdentifier=OTHER99999
    """
    let adHocOut = """
    Identifier=app.devved.keystats
    Signature=adhoc
    TeamIdentifier=not set
    """

    let devID = UpdaterTools.parseCodeSignOutput(devIDOut)
    let appleDev = UpdaterTools.parseCodeSignOutput(appleDevOut)
    let otherTeam = UpdaterTools.parseCodeSignOutput(otherTeamOut)
    let adHoc = UpdaterTools.parseCodeSignOutput(adHocOut)
    let unsigned = CodeSigningInfo(kind: .unsigned, teamIdentifier: nil, authorities: [])

    precondition(devID.kind == .developerID && devID.teamIdentifier == "TEAM123456")
    precondition(appleDev.kind == .appleDevelopment && appleDev.teamIdentifier == "TEAM123456")
    precondition(adHoc.kind == .adHoc && adHoc.teamIdentifier == nil)

    precondition(CodeSigningInfo.compatibility(from: adHoc, to: adHoc).0 == .compatible)
    precondition(CodeSigningInfo.compatibility(from: adHoc, to: devID).0 == .compatible)
    precondition(CodeSigningInfo.compatibility(from: adHoc, to: appleDev).0 == .compatible)
    precondition(CodeSigningInfo.compatibility(from: devID, to: devID).0 == .compatible)
    precondition(CodeSigningInfo.compatibility(from: appleDev, to: appleDev).0 == .compatible)
    precondition(CodeSigningInfo.compatibility(from: appleDev, to: devID).0 == .compatible)
    precondition(CodeSigningInfo.compatibility(from: appleDev, to: adHoc).0 == .requiresConfirmation)
    precondition(CodeSigningInfo.compatibility(from: devID, to: adHoc).0 == .incompatible)
    precondition(CodeSigningInfo.compatibility(from: devID, to: otherTeam).0 == .incompatible)
    precondition(CodeSigningInfo.compatibility(from: appleDev, to: otherTeam).0 == .incompatible)
    precondition(CodeSigningInfo.compatibility(from: adHoc, to: unsigned).0 == .incompatible)

    // 6. Mach-O arm64 detection & escaping symlink rejection
    precondition(UpdaterSecurity.isArm64MachO(fileURL: URL(fileURLWithPath: CommandLine.arguments[0])))
    precondition(!UpdaterSecurity.isArm64MachO(fileURL: bigFile))

    let fakeX86 = sampleDir.appendingPathComponent("x86.bin")
    var x86Header = Data(count: 16)
    x86Header.withUnsafeMutableBytes { buf in
        buf.storeBytes(of: UInt32(0xFEED_FACF), toByteOffset: 0, as: UInt32.self)
        buf.storeBytes(of: UInt32(0x0100_0007), toByteOffset: 4, as: UInt32.self) // CPU_TYPE_X86_64
    }
    try x86Header.write(to: fakeX86)
    precondition(!UpdaterSecurity.isArm64MachO(fileURL: fakeX86))

    let fakeFat = sampleDir.appendingPathComponent("fat.bin")
    var fatHeader = Data(count: 64)
    fatHeader.withUnsafeMutableBytes { buf in
        buf.storeBytes(of: UInt32(0xCAFE_BABE).bigEndian, toByteOffset: 0, as: UInt32.self)
        buf.storeBytes(of: UInt32(2).bigEndian, toByteOffset: 4, as: UInt32.self)
        buf.storeBytes(of: UInt32(0x0100_0007).bigEndian, toByteOffset: 8, as: UInt32.self)
        buf.storeBytes(of: UInt32(0x0100_000C).bigEndian, toByteOffset: 28, as: UInt32.self)
    }
    try fatHeader.write(to: fakeFat)
    precondition(UpdaterSecurity.isArm64MachO(fileURL: fakeFat))

    let safeBundle = sampleDir.appendingPathComponent("Safe.app", isDirectory: true)
    try FileManager.default.createDirectory(at: safeBundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try Data("ok".utf8).write(to: safeBundle.appendingPathComponent("Contents/a.txt"))
    try FileManager.default.createSymbolicLink(
        at: safeBundle.appendingPathComponent("Contents/link"),
        withDestinationURL: URL(fileURLWithPath: "a.txt", relativeTo: safeBundle.appendingPathComponent("Contents")))
    try UpdaterSecurity.verifyNoEscapingSymlinks(in: safeBundle)

    let evilBundle = sampleDir.appendingPathComponent("Evil.app", isDirectory: true)
    try FileManager.default.createDirectory(at: evilBundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        at: evilBundle.appendingPathComponent("Contents/escape"),
        withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
    var caughtEscape = false
    do {
        try UpdaterSecurity.verifyNoEscapingSymlinks(in: evilBundle)
    } catch {
        caughtEscape = true
    }
    precondition(caughtEscape, "Escaping symlink inside archive must be rejected")

    // 7. Storage config/state persistence, skipped version filtering, and non-blocking flock
    let storage = UpdateStorage(
        directory: sampleDir.appendingPathComponent("Updates", isDirectory: true),
        backupsDirectory: sampleDir.appendingPathComponent("Backups", isDirectory: true)
    )
    var cfg = UpdateConfig(autoCheck: true, autoInstall: false, skippedVersion: "1.2.0", checkIntervalSeconds: 3600)
    try storage.saveConfig(cfg)
    precondition(storage.loadConfig() == cfg)

    var st = UpdateState()
    st.lastCheckedAt = Date(timeIntervalSince1970: 1_766_700_000)
    st.etag = "\"etag-120\""
    st.latestRelease = parsed
    st.incompatiblePackage = IncompatiblePackage(version: parsed.version, requiresEdgeControls: true,
        sha256: validHash, assetURL: parsed.assetURL, assetSize: parsed.assetSize, etag: st.etag)
    try storage.saveState(st)
    let reloaded = storage.loadState()
    precondition(reloaded.etag == "\"etag-120\"" && reloaded.latestRelease == parsed)
    let rejected = reloaded.incompatiblePackage!
    precondition(rejected.matches(parsed, requiresEdgeControls: true, etag: "new metadata"))
    precondition(!rejected.matches(parsed, requiresEdgeControls: false, etag: st.etag))
    let changed = try GitHubReleaseParser.parse(Data(releaseJSON.replacingOccurrences(of: validHash, with: otherHash).utf8))
    precondition(!rejected.matches(changed, requiresEdgeControls: true, etag: st.etag))
    let digestless = try GitHubReleaseParser.parse(Data(releaseJSON.replacingOccurrences(of: validHash, with: "").utf8))
    precondition(rejected.matches(digestless, requiresEdgeControls: true, etag: st.etag))
    precondition(!rejected.matches(digestless, requiresEdgeControls: true, etag: "replacement"))
    precondition(reloaded.availableRelease(currentVersion: SemVer("1.1.1")!, includeSkipped: false, skippedVersion: "1.2.0") == nil)
    precondition(reloaded.availableRelease(currentVersion: SemVer("1.1.1")!, includeSkipped: true, skippedVersion: "1.2.0") == parsed)
    precondition(reloaded.availableRelease(currentVersion: SemVer("1.2.0")!, includeSkipped: true, skippedVersion: nil) == nil)
    cfg.skippedVersion = nil
    try storage.saveConfig(cfg)
    precondition(reloaded.availableRelease(currentVersion: SemVer("1.1.1")!, includeSkipped: false, skippedVersion: nil) == parsed)

    // Advisory lock rejects concurrent non-blocking acquisition.
    try storage.withLock(nonBlocking: true) {
        var blocked = false
        do {
            try storage.withLock(nonBlocking: true) {}
        } catch {
            blocked = true
        }
        precondition(blocked, "Concurrent non-blocking flock must fail")
    }

    try runningPIDTests(in: sampleDir)
    print("PASS. Updater SemVer, build selection, SHA-256, redirect pinning, signing, Mach-O, lock and PID placement.")
}
#endif
