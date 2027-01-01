import AppKit
import Foundation

// Pure-AppKit monochrome Software Update sheet matching Key Stats' dark Ply palette.
final class UpdateSheetViewController: NSViewController {
    private enum Phase {
        case idle
        case checking
        case upToDate(latest: String?)
        case noReleases
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, received: Int64, total: Int64)
        case verifying(ReleaseInfo)
        case ready(StagedUpdate)
        case installing(String)
        case failed(String)
    }

    private let onDismiss: () -> Void
    private let onStateChanged: () -> Void
    private let onRequestQuitForInstall: () -> Void
    private let checkImmediately: Bool
    private let workerQueue = DispatchQueue(label: "app.devved.keystats.updater.ui", qos: .userInitiated)
    private var cancelled = false
    private var engine: UpdaterEngine?
    private var config: UpdateConfig
    private var phase: Phase = .idle
    private var lastCheckedAt: Date?

    private let titleLabel = NSTextField(labelWithString: "Software Update")
    private let versionLabel = NSTextField(labelWithString: "")
    private let cardView = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let notesHeaderLabel = NSTextField(labelWithString: "Release notes")
    private let githubButton = HandButton(title: "View on GitHub", target: nil, action: nil)
    private let notesScroll = NSScrollView()
    private let notesTextView = NSTextView()
    private let autoCheckBox = HandButton(checkboxWithTitle: "Automatically check for updates", target: nil, action: nil)
    private let autoInstallBox = HandButton(checkboxWithTitle: "Automatically install updates in background", target: nil, action: nil)
    private let checkButton = HandButton(title: "Check Now", target: nil, action: nil)
    private let skipButton = HandButton(title: "Skip Version", target: nil, action: nil)
    private let primaryButton = HandButton(title: "Install & Relaunch", target: nil, action: nil)
    private let doneButton = HandButton(title: "Done", target: nil, action: nil)

    init(
        engine: UpdaterEngine? = nil,
        checkImmediately: Bool = true,
        onStateChanged: @escaping () -> Void,
        onRequestQuitForInstall: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.engine = engine ?? (try? UpdaterEngine())
        self.config = (self.engine?.storage ?? UpdateStorage()).loadConfig()
        self.checkImmediately = checkImmediately
        self.onStateChanged = onStateChanged
        self.onRequestQuitForInstall = onRequestQuitForInstall
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        cancelled = true
    }

    override func loadView() {
        let root = UpdateSheetRootView(frame: NSRect(x: 0, y: 0, width: 492, height: 430))
        root.wantsLayer = true
        root.layer?.backgroundColor = PlyArt.grayCG(24)

        titleLabel.font = PlyArt.nsFont(size: 18, weight: .bold)
        titleLabel.textColor = PlyArt.grayNS(242)

        let installed = engine?.currentVersion.normalized
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.1")
        versionLabel.stringValue = "Key Stats \(installed)"
        versionLabel.font = PlyArt.nsFont(size: 12.5)
        versionLabel.textColor = PlyArt.grayNS(167)

        cardView.wantsLayer = true
        cardView.layer?.backgroundColor = PlyArt.grayCG(19)
        cardView.layer?.borderColor = PlyArt.grayCG(41)
        cardView.layer?.borderWidth = 1
        cardView.layer?.cornerRadius = 10

        statusLabel.font = PlyArt.nsFont(size: 14, weight: .semibold)
        statusLabel.textColor = PlyArt.grayNS(238)

        detailLabel.font = PlyArt.nsFont(size: 12.5)
        detailLabel.textColor = PlyArt.grayNS(175)
        detailLabel.maximumNumberOfLines = 4

        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.isHidden = true

        cardView.addSubview(statusLabel)
        cardView.addSubview(detailLabel)
        cardView.addSubview(progressBar)

        notesHeaderLabel.font = PlyArt.nsFont(size: 12.5, weight: .medium)
        notesHeaderLabel.textColor = PlyArt.grayNS(184)

        githubButton.bezelStyle = .inline
        githubButton.isBordered = false
        githubButton.font = PlyArt.nsFont(size: 12)
        githubButton.contentTintColor = PlyArt.grayNS(210)
        githubButton.target = self
        githubButton.action = #selector(openReleasePage)

        notesScroll.hasVerticalScroller = true
        notesScroll.borderType = .noBorder
        notesScroll.drawsBackground = true
        notesScroll.backgroundColor = PlyArt.grayNS(17)
        notesScroll.wantsLayer = true
        notesScroll.layer?.cornerRadius = 8
        notesScroll.layer?.borderColor = PlyArt.grayCG(41)
        notesScroll.layer?.borderWidth = 1

        notesTextView.isEditable = false
        notesTextView.isSelectable = true
        notesTextView.drawsBackground = true
        notesTextView.backgroundColor = PlyArt.grayNS(17)
        notesTextView.textColor = PlyArt.grayNS(215)
        notesTextView.font = PlyArt.nsFont(size: 12.5)
        notesTextView.textContainerInset = NSSize(width: 10, height: 10)
        notesTextView.isHorizontallyResizable = false
        notesTextView.isVerticallyResizable = true
        notesTextView.autoresizingMask = [.width]
        notesTextView.textContainer?.widthTracksTextView = true
        notesScroll.documentView = notesTextView

        autoCheckBox.font = PlyArt.nsFont(size: 12.5)
        autoCheckBox.state = config.autoCheck ? .on : .off
        autoCheckBox.target = self
        autoCheckBox.action = #selector(preferencesChanged)

        autoInstallBox.font = PlyArt.nsFont(size: 12.5)
        autoInstallBox.state = config.autoInstall ? .on : .off
        autoInstallBox.isEnabled = config.autoCheck
        autoInstallBox.target = self
        autoInstallBox.action = #selector(preferencesChanged)

        checkButton.bezelStyle = .rounded
        checkButton.target = self
        checkButton.action = #selector(checkNowClicked)

        skipButton.bezelStyle = .rounded
        skipButton.target = self
        skipButton.action = #selector(skipVersionClicked)

        primaryButton.bezelStyle = .rounded
        primaryButton.target = self
        primaryButton.action = #selector(primaryActionClicked)

        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = "\r"
        doneButton.target = self
        doneButton.action = #selector(doneClicked)

        for sub in [
            titleLabel, versionLabel, cardView, notesHeaderLabel, githubButton, notesScroll,
            autoCheckBox, autoInstallBox, checkButton, skipButton, primaryButton, doneButton,
        ] as [NSView] {
            root.addSubview(sub)
        }

        self.view = root
        loadCachedState()
        syncUI()
        if checkImmediately {
            startCheck(force: true)
        }
    }

    private func loadCachedState() {
        guard let engine else {
            phase = .failed("Could not inspect installed app bundle.")
            return
        }
        let state = engine.storage.loadState()
        lastCheckedAt = state.lastCheckedAt
        if let avail = state.availableRelease(currentVersion: engine.currentVersion, includeSkipped: true) {
            if state.stagedVersion == avail.version,
               let bundlePath = state.stagedBundlePath,
               let zipPath = state.stagedZipPath,
               let sha = state.stagedSHA256,
               FileManager.default.fileExists(atPath: bundlePath),
               let compat = state.signingCompatibility
            {
                let bundleURL = URL(fileURLWithPath: bundlePath)
                let staged = StagedUpdate(
                    release: avail,
                    zipURL: URL(fileURLWithPath: zipPath),
                    bundleURL: bundleURL,
                    stagingRootURL: bundleURL.deletingLastPathComponent().deletingLastPathComponent(),
                    sha256: sha,
                    signingCompatibility: compat,
                    signingNotice: state.signingNotice
                )
                phase = .ready(staged)
            } else {
                phase = .available(avail)
            }
        } else if let err = state.lastError, !err.isEmpty {
            phase = .failed(err)
        } else if state.lastCheckedAt != nil {
            phase = .upToDate(latest: state.latestRelease?.version)
        } else {
            phase = .idle
        }
    }

    private func currentReleaseForDisplay() -> ReleaseInfo? {
        switch phase {
        case .available(let r), .downloading(let r, _, _), .verifying(let r):
            return r
        case .ready(let s):
            return s.release
        default:
            return nil
        }
    }

    private func formatLastChecked() -> String {
        guard let date = lastCheckedAt else { return "Checks GitHub Releases for new versions." }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return "Last checked \(df.string(from: date))."
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func syncUI() {
        let release = currentReleaseForDisplay()
        let showNotes = release != nil
        let targetHeight: CGFloat = showNotes ? 430 : 272
        if abs(view.frame.height - targetHeight) > 0.5 {
            view.frame.size = NSSize(width: 492, height: targetHeight)
            view.window?.setContentSize(NSSize(width: 492, height: targetHeight))
        }

        notesHeaderLabel.isHidden = !showNotes
        githubButton.isHidden = !showNotes
        notesScroll.isHidden = !showNotes
        if let release {
            let trimmed = release.body.trimmingCharacters(in: .whitespacesAndNewlines)
            let notes = ReleaseNotes.plain(trimmed)
            notesTextView.string = notes.isEmpty ? "No release notes provided for \(release.tagName)." : notes
        }

        autoCheckBox.state = config.autoCheck ? .on : .off
        autoInstallBox.state = config.autoInstall ? .on : .off
        autoInstallBox.isEnabled = config.autoCheck

        progressBar.stopAnimation(nil)
        progressBar.isHidden = true
        skipButton.isHidden = true
        primaryButton.isHidden = true
        primaryButton.isEnabled = true
        checkButton.isHidden = false
        checkButton.isEnabled = true
        doneButton.isEnabled = true
        doneButton.keyEquivalent = "\r"
        primaryButton.keyEquivalent = ""

        switch phase {
        case .idle:
            statusLabel.stringValue = "Ready to check for updates"
            detailLabel.stringValue = formatLastChecked()

        case .checking:
            statusLabel.stringValue = "Checking GitHub Releases…"
            detailLabel.stringValue = "Contacting \(engine.map { UpdaterEngine.resolveRepository(from: $0.appBundleURL) } ?? UpdaterEngine.defaultRepository)"
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            checkButton.isEnabled = false

        case .upToDate(let latest):
            statusLabel.stringValue = "Key Stats is up to date"
            let extra = latest.map { "Latest GitHub release is \($0). " } ?? ""
            detailLabel.stringValue = extra + formatLastChecked()

        case .noReleases:
            statusLabel.stringValue = "No published releases found"
            detailLabel.stringValue = "No GitHub Releases are published yet for this repository."

        case .available(let r):
            statusLabel.stringValue = "Key Stats \(r.version) is available"
            let sizeStr = formatBytes(r.assetSize)
            if let engine, !engine.isTargetWritable {
                detailLabel.stringValue = "Archive: \(r.assetName) (\(sizeStr)). Move Key Stats to ~/Applications to update automatically, or download manually."
                primaryButton.title = "Open Release Page"
            } else {
                detailLabel.stringValue = "Release \(r.tagName) · \(r.assetName) (\(sizeStr))"
                primaryButton.title = "Download & Install"
            }
            primaryButton.isHidden = false
            primaryButton.keyEquivalent = "\r"
            doneButton.keyEquivalent = ""
            skipButton.isHidden = false
            checkButton.isHidden = true

        case .downloading(let r, let received, let total):
            statusLabel.stringValue = "Downloading Key Stats \(r.version)…"
            if total > 0 {
                let pct = Int((Double(received) * 100.0 / Double(total)).rounded())
                detailLabel.stringValue = "\(formatBytes(received)) of \(formatBytes(total)) (\(pct)%)"
                progressBar.isIndeterminate = false
                progressBar.doubleValue = min(1.0, max(0.0, Double(received) / Double(total)))
            } else {
                detailLabel.stringValue = "\(formatBytes(received)) downloaded"
                progressBar.isIndeterminate = true
                progressBar.startAnimation(nil)
            }
            progressBar.isHidden = false
            checkButton.isHidden = true

        case .verifying(let r):
            statusLabel.stringValue = "Verifying Key Stats \(r.version)…"
            detailLabel.stringValue = "Checking SHA-256 digest, bundle integrity, and code signature."
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            checkButton.isHidden = true

        case .ready(let staged):
            statusLabel.stringValue = "Key Stats \(staged.release.version) is ready to install"
            if let notice = staged.signingNotice, !notice.isEmpty {
                detailLabel.stringValue = notice
            } else {
                detailLabel.stringValue = "Verified SHA-256 (\(staged.sha256.prefix(12))…) and code signature. Key Stats will quit cleanly, update, and relaunch."
            }
            if let engine, !engine.isTargetWritable {
                primaryButton.title = "Open Release Page"
            } else {
                primaryButton.title = "Install & Relaunch"
            }
            primaryButton.isHidden = false
            primaryButton.keyEquivalent = "\r"
            doneButton.keyEquivalent = ""
            skipButton.isHidden = false
            checkButton.isHidden = true

        case .installing(let version):
            statusLabel.stringValue = "Installing Key Stats \(version)…"
            detailLabel.stringValue = "Saving pending stats, replacing the app bundle, and relaunching."
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            checkButton.isHidden = true
            doneButton.isEnabled = true

        case .failed(let message):
            statusLabel.stringValue = "Update failed"
            detailLabel.stringValue = message
        }

        layoutSubviews(showNotes: showNotes)
    }

    private func layoutSubviews(showNotes: Bool) {
        let w = view.bounds.width
        let h = view.bounds.height
        let pad: CGFloat = 24
        let inner = w - pad * 2

        titleLabel.frame = CGRect(x: pad, y: 20, width: 260, height: 24)
        versionLabel.frame = CGRect(x: pad, y: 46, width: inner, height: 18)

        let cardH: CGFloat = progressBar.isHidden ? 84 : 100
        cardView.frame = CGRect(x: pad, y: 74, width: inner, height: cardH)
        statusLabel.frame = CGRect(x: 14, y: 12, width: inner - 28, height: 20)
        detailLabel.frame = CGRect(x: 14, y: 34, width: inner - 28, height: progressBar.isHidden ? 42 : 34)
        progressBar.frame = CGRect(x: 14, y: 74, width: inner - 28, height: 14)

        var y = cardView.frame.maxY + 14
        if showNotes {
            notesHeaderLabel.frame = CGRect(x: pad, y: y, width: 180, height: 18)
            githubButton.frame = CGRect(x: w - pad - 108, y: y - 1, width: 108, height: 20)
            y += 22
            let notesH = max(84, h - y - 106)
            notesScroll.frame = CGRect(x: pad, y: y, width: inner, height: notesH)
            notesTextView.frame = CGRect(x: 0, y: 0, width: inner, height: max(notesH, 80))
            y = notesScroll.frame.maxY + 14
        }

        autoCheckBox.frame = CGRect(x: pad, y: y, width: inner, height: 18)
        autoInstallBox.frame = CGRect(x: pad + 18, y: y + 22, width: inner - 18, height: 18)

        let btnY = h - 46
        checkButton.frame = CGRect(x: pad, y: btnY, width: 104, height: 28)
        skipButton.frame = CGRect(x: pad, y: btnY, width: 106, height: 28)

        if primaryButton.isHidden {
            doneButton.frame = CGRect(x: w - pad - 80, y: btnY, width: 80, height: 28)
        } else {
            let pWidth: CGFloat = primaryButton.title == "Download & Install" ? 148 : 142
            primaryButton.frame = CGRect(x: w - pad - pWidth, y: btnY, width: pWidth, height: 28)
            doneButton.frame = CGRect(x: primaryButton.frame.minX - 10 - 80, y: btnY, width: 80, height: 28)
        }
    }

    // MARK: Actions

    private func startCheck(force: Bool) {
        guard let engine else {
            phase = .failed("Could not initialize updater for this app bundle.")
            syncUI()
            return
        }
        phase = .checking
        syncUI()

        workerQueue.async { [weak self] in
            let outcome: Result<CheckOutcome, Error>
            do {
                outcome = .success(try engine.storage.withLock(nonBlocking: false) {
                    try engine.checkForUpdates(force: force)
                })
            } catch {
                outcome = .failure(error)
            }
            let refreshedState = engine.storage.loadState()
            DispatchQueue.main.async {
                guard let self, !self.cancelled else { return }
                self.lastCheckedAt = refreshedState.lastCheckedAt
                switch outcome {
                case .success(.upToDate(_, let latest)):
                    self.phase = .upToDate(latest: latest)
                case .success(.noReleases):
                    self.phase = .noReleases
                case .success(.updateAvailable(let release)):
                    if refreshedState.stagedVersion == release.version,
                       let bundlePath = refreshedState.stagedBundlePath,
                       let zipPath = refreshedState.stagedZipPath,
                       let sha = refreshedState.stagedSHA256,
                       FileManager.default.fileExists(atPath: bundlePath),
                       let compat = refreshedState.signingCompatibility
                    {
                        let bundleURL = URL(fileURLWithPath: bundlePath)
                        let staged = StagedUpdate(
                            release: release,
                            zipURL: URL(fileURLWithPath: zipPath),
                            bundleURL: bundleURL,
                            stagingRootURL: bundleURL.deletingLastPathComponent().deletingLastPathComponent(),
                            sha256: sha,
                            signingCompatibility: compat,
                            signingNotice: refreshedState.signingNotice
                        )
                        self.phase = .ready(staged)
                    } else {
                        self.phase = .available(release)
                    }
                case .failure(let err):
                    self.phase = .failed(err.localizedDescription)
                }
                self.syncUI()
                self.onStateChanged()
            }
        }
    }

    private func startDownloadAndInstall(_ release: ReleaseInfo) {
        guard let engine else { return }
        if !engine.isTargetWritable {
            openReleasePage()
            return
        }
        phase = .downloading(release, received: 0, total: release.assetSize)
        syncUI()

        workerQueue.async { [weak self] in
            do {
                let staged = try engine.storage.withLock(nonBlocking: false) {
                    try engine.downloadAndVerify(release: release) { received, total in
                        DispatchQueue.main.async {
                            guard let self, !self.cancelled else { return }
                            if total > 0 && received >= total {
                                self.phase = .verifying(release)
                            } else {
                                self.phase = .downloading(release, received: received, total: total)
                            }
                            self.syncUI()
                        }
                    }
                }
                DispatchQueue.main.async {
                    guard let self, !self.cancelled else { return }
                    self.phase = .ready(staged)
                    self.syncUI()
                    self.onStateChanged()
                    if staged.signingCompatibility == .compatible {
                        self.beginInstall(staged, allowConfirmationSigning: false)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, !self.cancelled else { return }
                    self.phase = .failed(error.localizedDescription)
                    self.syncUI()
                    self.onStateChanged()
                }
            }
        }
    }

    private func beginInstall(_ staged: StagedUpdate, allowConfirmationSigning: Bool) {
        guard let engine else { return }
        if !engine.isTargetWritable {
            openReleasePage()
            return
        }
        phase = .installing(staged.release.version)
        syncUI()

        do {
            try engine.launchDetachedInstall(
                staged: staged,
                relaunchBackground: false,
                allowConfirmationSigning: allowConfirmationSigning
            )
            onRequestQuitForInstall()
            // If Key Stats stayed open (e.g. a pending SQLite save cancelled quit), surface the updater's status.
            DispatchQueue.main.asyncAfter(deadline: .now() + 17.0) { [weak self] in
                guard let self, !self.cancelled else { return }
                if case .installing = self.phase {
                    let st = engine.storage.loadState()
                    self.phase = .failed(st.lastError ?? "Key Stats could not quit cleanly to finish installing the update.")
                    self.syncUI()
                    self.onStateChanged()
                }
            }
        } catch {
            phase = .failed(error.localizedDescription)
            syncUI()
        }
    }

    @objc private func checkNowClicked() {
        startCheck(force: true)
    }

    @objc private func primaryActionClicked() {
        switch phase {
        case .available(let release):
            startDownloadAndInstall(release)
        case .ready(let staged):
            beginInstall(staged, allowConfirmationSigning: true)
        default:
            break
        }
    }

    @objc private func skipVersionClicked() {
        guard let release = currentReleaseForDisplay(), let engine else { return }
        config.skippedVersion = release.version
        try? engine.storage.saveConfig(config)
        onStateChanged()
        onDismiss()
    }

    @objc private func openReleasePage() {
        guard let release = currentReleaseForDisplay(), let url = URL(string: release.htmlURL) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func preferencesChanged() {
        config.autoCheck = (autoCheckBox.state == .on)
        config.autoInstall = (autoInstallBox.state == .on)
        autoInstallBox.isEnabled = config.autoCheck
        try? (engine?.storage ?? UpdateStorage()).saveConfig(config)
        onStateChanged()
    }

    @objc private func doneClicked() {
        cancelled = true
        onDismiss()
    }
}

private final class UpdateSheetRootView: NSView {
    override var isFlipped: Bool { true }
}
