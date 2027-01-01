import AppKit

enum WorkspaceAction {
    case navigation, sources, date, earlier, later, range(Int), download, upload
    case session, finish, navigate(WorkspacePage), controlsMenu, settings
}

/// Both instruments and their combined view share the same source, date
/// controls and session. The controls editor uses the same fixed header.
final class WorkspaceBar: DashboardSurface {
    private let title = PlyClickButton.label("MacBook", size: 16, gray: 236, surface: 19, weight: .semibold)
    private let line = DashboardSurface(41)
    private let source = PlyClickButton.label("My stats", size: 13.5, gray: 229, surface: 19)
    private let date = PlyClickButton.label("Today", size: 13.5, gray: 232, surface: 19, alignment: .center)
    private let back = PlyClickButton.tool(.chevronLeft, "Previous period", surface: 19)
    private let forward = PlyClickButton.tool(.chevronRight, "Next period", surface: 19)
    private let ranges = WorkspaceSegments([("Today", nil), ("7D", nil), ("30D", nil), ("All", nil)],
                                           compact: true, background: 17, selected: 39)
    private let divider = DashboardSurface(41)
    private let download = PlyClickButton.tool(.exportArrow, "Export", surface: 19)
    private let upload = PlyClickButton.tool(.importArrow, "Open trackpad data", surface: 19)
    private let session = PlyClickButton.action("Start session", .play, surface: 19, primary: true)
    private let finish = PlyClickButton.action("End", .stop, surface: 19, primary: true)
    private let lastRule = DashboardSurface(41)
    private let related = PlyClickButton.label("Edge Controls", size: 13.5, gray: 235, surface: 19, alignment: .center)
    private let time = PlyClickButton.label("00:00", size: 13, gray: 194, surface: 19, alignment: .center)
    private var page: WorkspacePage = .macBook
    private var alternate: WorkspacePage = .controls
    private var recording = false
    private var showsTime = false
    private let periodDays = [1, 7, 30, 0]
    var action: ((WorkspaceAction, NSView) -> Void)?

    override init(_ gray: Double = 19) {
        super.init(gray)
        title.trailingGlyph = .chevronDown
        title.tracking = -0.45
        title.iconSize = 17
        title.spacing = 6
        title.toolTip = "Switch view"
        source.trailingGlyph = .chevronDown
        date.trailingGlyph = .chevronDown
        date.iconSize = 14
        source.iconSize = 15
        source.spacing = 5
        related.spacing = 7
        related.iconSize = 16
        install(title, line, source, date, back, forward, ranges, divider, download, upload,
                session, finish, lastRule, related, time)
        func bind(_ b: PlyClickButton, _ gesture: WorkspaceAction) {
            b.onClick = { [weak self, weak b] in if let b { self?.action?(gesture, b) } }
        }
        bind(title, .navigation)
        source.onClick = { [weak self] in
            guard let self else { return }
            if self.recording { self.action?(.session, self.source) }
            else { self.action?(self.page == .controls ? .controlsMenu : .sources, self.source) }
        }
        bind(date, .date)
        bind(back, .earlier)
        bind(forward, .later)
        bind(download, .download)
        bind(upload, .upload)
        bind(session, .session)
        bind(finish, .finish)
        related.onClick = { [weak self] in
            guard let self else { return }
            self.action?(self.page == .macBook ? .settings : .navigate(self.alternate), self.related)
        }
        ranges.choose = { [weak self] index in
            guard let self else { return }
            self.action?(.range(self.periodDays[index]), self.ranges)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func elapsed(_ seconds: Int) {
        time.title = String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    func configure(page: WorkspacePage, source current: PadSource, days: Int, last: Int?, start: Int,
                   through end: Int, latest: Int, library: PadLibrary, enable: Bool, paused: Bool,
                   canExport: Bool, driver: Bool) {
        self.page = page
        let editing = page == .controls
        recording = library.sessionActive && !editing
        title.title = page == .macBook ? "Key Stats" : page == .trackpad ? "Trackpad Stats" : page.rawValue
        source.title = editing ? library.snapshot.device :
            (recording ? (library.sessionPaused ? "Paused" : "Recording") : current.rawValue)
        source.isEnabled = true
        source.trailingGlyph = recording ? nil : .chevronDown
        source.leadingDot = recording || (!editing && current == .mine && !enable && !paused)
        source.fgGray = recording && library.sessionPaused ? 165 : 229
        source.toolTip = editing ? "Trackpad and permission settings" : recording ?
            "Pause or finish this session with the controls on the right" : "Choose data or manage tracking"
        let period = days == 0 ? "All time" : start == end ? Clock.label(end) :
            Clock.label(start) + " – " + Clock.label(end)
        date.title = period
        date.toolTip = Clock.label(start, "MMM d, yyyy") + " – " + Clock.label(end, "MMM d, yyyy")
        back.isEnabled = days > 0 && start > 10_957
        forward.isEnabled = days > 0 && end < latest
        ranges.selected = last == nil ? (periodDays.firstIndex(of: days) ?? -1) : -1
        for item in [date, back, forward, ranges, divider] as [NSView] { item.isHidden = editing || recording }
        download.isHidden = editing || recording
        download.isEnabled = canExport
        upload.isHidden = editing || recording || page != .trackpad
        finish.isHidden = !recording
        if editing {
            let on = library.snapshot.controls?.options[.enabled] ?? true
            session.title = on ? "Pause controls" : "Resume controls"
            session.glyph = on ? .pause : .play
            session.setPrimary(!on)
            session.toolTip = "Turn edge gestures on or off. Statistics are independent."
        } else if recording {
            session.title = library.sessionPaused ? "Resume" : "Pause"
            session.glyph = library.sessionPaused ? .play : .pause
            session.setPrimary(false)
            session.toolTip = library.sessionPaused ? "Resume session" : "Pause session"
        } else {
            session.title = enable ? "Enable tracking" : paused ? "Resume tracking" : "Start session"
            session.glyph = enable ? .lockOpen : .play
            session.setPrimary(true)
            session.toolTip = enable ? "Allow Input Monitoring to record activity" :
                paused ? "Resume keyboard and trackpad statistics" : "Start a temporary keyboard and trackpad session"
        }
        session.isEnabled = editing || !library.finishing
        alternate = .macBook
        let home = page == .macBook
        related.title = home ? "Settings" : alternate.rawValue
        related.glyph = home ? .settings : alternate.glyph
        related.toolTip = home ? "Settings (⌘,)" : "Open " + alternate.rawValue
        if !home { related.isActive = false }
        related.activeBgGray = home ? 40 : nil
        related.horizontalPadding = home ? 9 : 0
        related.hoverBgGray = home ? 32 : nil
        related.cornerRadius = 8
        showsTime = recording
        time.isHidden = !showsTime
        position()
    }

    func showSettingsSelection(_ selected: Bool) {
        related.isActive = page == .macBook && selected
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        position()
    }
    private func position() {
        let w = bounds.width
        guard w > 500 else { return }
        let home = page == .macBook
        let gap = max(8, min(18, (w - 1020) / 12))
        let top = bounds.midY
        var x: CGFloat = 92
        func put(_ view: NSView, width: CGFloat, height: CGFloat, after: CGFloat) {
            guard !view.isHidden else { return }
            view.frame = CGRect(x: x, y: top - height / 2, width: width, height: height)
            x += width + after
        }
        put(title, width: title.preferredWidth() + 2, height: 30, after: gap)
        put(line, width: 1, height: 17, after: gap)
        put(source, width: page == .controls ? max(176, source.preferredWidth() + 4) :
                max(source.preferredWidth(), source.preferredWidth(reserving: "Imported data")) + 3,
            height: 30, after: 12)
        if home && !recording {
            let controls = date.preferredWidth(reserving: "May 28 – May 28") + 6 + 3 + 29 + 2 + 29 + 12 + ranges.naturalWidth
            x = max(x, round((w - controls) * 0.5) - 12)
        }
        put(date, width: date.preferredWidth(reserving: "May 28 – May 28") + 6, height: 29, after: 3)
        put(back, width: 29, height: 29, after: 2)
        put(forward, width: 29, height: 29, after: 12)
        put(ranges, width: ranges.naturalWidth, height: 33, after: gap)
        if !home {
            put(divider, width: 1, height: 17, after: gap)
            put(download, width: 29, height: 29, after: 6)
        }
        put(upload, width: 29, height: 29, after: 7)
        var right = w - 25
        let otherW = related.preferredWidth() + 5
        related.frame = CGRect(x: right - otherW, y: top - 16, width: otherW, height: 32)
        right -= otherW + gap
        lastRule.frame = CGRect(x: right - 1, y: top - 8.5, width: 1, height: 17)
        right -= gap + 1
        if recording {
            let fw = finish.preferredWidth() + 4
            finish.frame = CGRect(x: right - fw, y: top - 16.5, width: fw, height: 33)
            right -= fw + 7
        }
        let available = right - x - 5
        let natural = session.preferredWidth() + 4
        if !home && available < natural && !recording {
            related.isHidden = true
            lastRule.isHidden = true
            right = w - 22
        } else {
            related.isHidden = false
            lastRule.isHidden = false
        }
        session.frame = CGRect(x: right - natural, y: top - 16.5, width: natural, height: 33)
        if home && !recording {
            download.frame = CGRect(x: session.frame.minX - gap - 29, y: top - 14.5, width: 29, height: 29)
            divider.isHidden = true
        }
        if showsTime { time.frame = CGRect(x: right - natural - 86, y: top - 12, width: 72, height: 24) }
    }
}
