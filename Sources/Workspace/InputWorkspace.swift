import AppKit
import UniformTypeIdentifiers
import QuartzCore

/// The dashboard owns this queue. There is at most one running computation
/// and a single replacement request. A quick second filter cancels presentation
/// of the older result, including after closing or changing instruments.
private final class FieldQueue {
    private let queue = DispatchQueue(label: "app.devved.keystats.heatmap", qos: .userInitiated)
    private var builder = PadFieldBuilder()
    private var busy = false
    private var generation = 0
    private var next: (() -> Void)?

    func cancel() {
        generation &+= 1
        next = nil
        queue.async { [weak self] in self?.builder = PadFieldBuilder() }
    }

    func submit(_ rows: [PadRow], device: PadDevice, mode: PadMode, complete: @escaping (PadField) -> Void) {
        generation &+= 1
        let request = generation
        next = nil
        if rows.count < 768 {
            complete(PadField(rows: rows, device: device))
            return
        }
        let start = { [weak self] in
            guard let self else { return }
            self.busy = true
            self.queue.async {
                let field = self.builder.build(rows, device: device, mode: mode)
                DispatchQueue.main.async {
                    self.busy = false
                    if self.generation == request { complete(field) }
                    let pending = self.next
                    self.next = nil
                    pending?()
                }
            }
        }
        if busy { next = start } else { start() }
    }
}

final class InputWorkspace: DashboardSurface {
    let bar = WorkspaceBar()
    let canvas = DeviceCanvas()
    let tracker: Tracker
    let library: PadLibrary
    var onNavigate: ((WorkspacePage) -> Void)?
    var onShortcut: ((Int) -> Void)?
    var onChange: (() -> Void)?
    var onUpdates: (() -> Void)?
    var onOverviewTool: ((OverviewAction, NSView) -> Void)?
    var send: (UInt8) -> Void = { Channel.shared.sendByte($0) }
    var edgeBuild: Bool {
        library.snapshot.controls != nil ||
            Bundle.main.object(forInfoDictionaryKey: "KSIncludesEdgeControls") as? Bool == true
    }

    private(set) var page = WorkspacePage.macBook
    private(set) var active = false
    private(set) var suspended = false
    private(set) var combined = true
    private var keysVisible = true
    private var initial = true
    private var keyHover: Int?
    private var keySelection: Int?
    private var keyHours = Hours()
    private var keyRevision = 0
    private let feed = LiveFeed()
    private var board = Board.cached(.us)
    private var digits = false
    private(set) var source = PadSource.mine
    private(set) var days = 1
    private(set) var last: Int?
    private var start = Clock.day
    private var latest: Int { source == .imported ? library.imported?.endDay ?? Clock.day : Clock.day }
    private var end: Int { last ?? latest }
    private var selectedRegion: PadRegion?
    private(set) var mode = PadMode.heatmap
    private(set) var graph = Graph.activity
    private var brush: ClosedRange<Int>?
    private var graphFocus: Int?
    private var pad = PadReport()
    private var loadedRows = [PadRow]()
    private var hasLoaded = false
    private let compute = FieldQueue()
    private(set) var expanded = false
    private var device: PadDevice {
        get { PadDevice(rawValue: UserDefaults.standard.string(forKey: "trackpadModel") ?? "") ?? .macBook }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "trackpadModel") }
    }
    private var displayedDevice: PadDevice { combined ? .macBook : device }
    private let totals = WorkspaceTotals()
    private var activity = OverviewActivity()
    private let chooseMode = WorkspaceSegments([("Heatmap", .heatGrid), ("Clicks", .padClick), ("Swipes", .padSwipe)])
    private let chooseModel = WorkspaceSegments([("MacBook", .laptop), ("Magic Trackpad", .magicPad)], compact: true)
    private let modelScale = PadScale()
    private let statisticsLink = PlyClickButton.action("Statistics", .chartBar)
    private let shortcutsLink = PlyClickButton.action("Shortcuts", .command)
    private let typingLink = PlyClickButton.action("Typing tests", .textCursor)
    private let tune = PlyClickButton.tool(.adjust, "Trackpad display options", size: 17)
    private let play = PlyClickButton.tool(.play, "Replay gestures")
    private let zones = PlyClickButton.tool(.zones, "Show zones", size: 17)
    private let expand = PlyClickButton.tool(.expand, "Expand view", size: 17)
    private let number = PlyClickButton.tool(.number, "Show numbers on keys", size: 17)
    private let filter = PlyClickButton.action("", .xmark)
    private let divider = DashboardSurface(41)
    private let chartName = PlyClickButton.label("Activity", size: 15, gray: 235, weight: .semibold)
    private let chartChips = [PlyClickButton.tool(.chartBar, "Activity"), .tool(.clock, "By hour"), .tool(.grid3x3, "By weekday")]
    private let chartClear = PlyClickButton.action("", .xmark)
    private let chartPeak = ActivityPeakReadoutNSView()
    private let chart = ActivityNSView()
    private(set) var overview: OverviewSidebar?
    private var overviewSection: OverviewSection { overview?.section ?? .summary }
    private let edgeLight = OverviewGlass()
    private var showingEdgeFeedback = false
    private let padPanel = PadSidebar()
    private let keyPanel = BookKeySidebar()
    private var controls: EdgeWorkspace?
    private var picker: NSPopover?
    private var runningSince: TimeInterval?
    private var elapsed = 0.0
    private var sessionTimer: Timer?
    private var errorText: String?
    private var catchUp: DispatchWorkItem?
    private var loadedDay = Clock.day

    init(tracker: Tracker, library: PadLibrary = PadLibrary()) {
        self.tracker = tracker
        self.library = library
        super.init(17)
        layer?.masksToBounds = true
        install(totals, chooseMode, canvas, chooseModel, modelScale, statisticsLink, shortcutsLink, typingLink,
                tune, play, zones, expand, number, filter, divider, chartName, chartPeak, chartClear, chart,
                padPanel, keyPanel)
        chartChips.forEach { addSubview($0) }
        filter.fontSize = 12
        filter.iconSize = 12
        filter.setAccessibilityLabel("Clear selection")
        chartClear.fontSize = 12
        chartClear.iconSize = 12
        chartClear.setAccessibilityLabel("Clear time filter")
        chartName.trailingGlyph = .chevronDown
        chartName.iconSize = 18
        chartName.tracking = -0.3
        canvas.marks = !UserDefaults.standard.bool(forKey: "hideTrackpadMarks")
        canvas.grid = UserDefaults.standard.bool(forKey: "showTrackpadGrid")
        canvas.contours = UserDefaults.standard.bool(forKey: "showTrackpadContours")
        bar.action = { [weak self] action, sender in self?.perform(action, sender) }
        canvas.keyboard.onHover = { [weak self] in self?.hoverKey($0) }
        canvas.keyboard.onChoose = { [weak self] in self?.chooseKey($0) }
        canvas.onGlassFocus = { [weak self] in self?.focusKeys(false) }
        canvas.onHoverZone = { [weak self] zone in
            guard let self else { return }
            if self.combined, self.overviewSection == .summary { self.overview?.values.probe = zone }
            else { self.padPanel.highlight(zone: zone) }
        }
        canvas.onChoose = { [weak self] in self?.select($0) }
        canvas.onPlay = { [weak self] value in
            self?.play.glyph = value ? .stop : .play
            self?.play.isActive = value
            self?.play.setAccessibilityLabel(value ? "Stop replay" : "Replay gestures")
        }
        canvas.onDrop = { [weak self] in self?.loadRecording($0) }
        padPanel.onSelect = { [weak self] in self?.select($0) }
        padPanel.onPreview = { [weak self] in self?.canvas.highlight = $0 }
        keyPanel.onSelect = { [weak self] in self?.chooseKey($0) }
        keyPanel.onHover = { [weak self] in self?.hoverKey($0) }
        keyPanel.onShortcut = { [weak self] in self?.onShortcut?($0) }
        for (link, tool) in [(statisticsLink, OverviewAction.statistics), (shortcutsLink, .shortcuts), (typingLink, .typing)] {
            link.onClick = { [weak self, weak link] in
                if let link { self?.onOverviewTool?(tool, link) }
            }
        }
        totals.onMetric = { [weak self] index in self?.chooseMetric(index) }
        totals.onClear = { [weak self] in self?.select(nil) }
        filter.onClick = { [weak self] in self?.clearSelection() }
        chooseMode.choose = { [weak self] in self?.setMode(PadMode.allCases[$0]) }
        chooseModel.choose = { [weak self] in self?.setDevice(PadDevice.allCases[$0]) }
        play.onClick = { [weak self] in self?.replay() }
        tune.onClick = { [weak self] in self?.displayOptions() }
        zones.onClick = { [weak self] in self?.toggleGrid() }
        expand.onClick = { [weak self] in self?.toggleExpanded() }
        number.onClick = { [weak self] in self?.toggleNumbers() }
        chartName.onClick = { [weak self] in self?.chartOptions() }
        for (i, button) in chartChips.enumerated() {
            button.onClick = { [weak self] in self?.setGraph(Graph.allCases[i]) }
        }
        chartClear.onClick = { [weak self] in self?.setBrush(nil) }
        chart.onBrush = { [weak self] in self?.setBrush($0) }
        chart.onHover = { [weak self] index in self?.graphFocus = index; self?.updatePeak() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ destination: WorkspacePage, animated: Bool, initialSource: PadSource? = nil,
              range: (Int, Int?)? = nil) {
        guard destination != .keyboard else { return }
        let old = page
        let wasActive = active
        if old == .macBook && destination != old { leaveOverview() }
        active = true
        if old != destination { stopTransientWork() }
        page = destination
        combined = destination == .macBook
        if let initialSource, !library.sessionActive {
            source = initialSource
            if let range { days = range.0; last = range.1 }
        }
        if old != page || !wasActive {
            expanded = false
            selectedRegion = nil
            brush = nil
            graphFocus = nil
            mode = .heatmap
            graph = .activity
            keySelection = nil
            keyHover = nil
            keysVisible = combined
        }
        let editing = page == .controls
        if old == .controls && !editing { closeControls() }
        for view in subviews { view.isHidden = editing }
        overview?.isHidden = !combined
        if editing {
            if library.sessionActive { pause(true) }
            send(PadCommand.unsubscribe.rawValue)
            let editor = controls ?? EdgeWorkspace()
            if editor.superview == nil { addSubview(editor) }
            controls = editor
            editor.command = { [weak self] byte in self?.send(byte) }
            editor.navigate = { [weak self] in self?.onNavigate?($0) }
            editor.frame = bounds
            editor.isHidden = false
            editor.update(library.snapshot)
            editor.layoutEditor()
            send(PadCommand.showControls.rawValue)
            refreshBar()
        } else {
            if combined { prepareOverview() }
            if combined && source == .imported { source = .mine; days = 1; last = nil }
            let legend = Legend(rawValue: UserDefaults.standard.string(forKey: "legend") ?? "") ?? .system
            board = Board.cached(legend)
            if !suspended { send(PadCommand.subscribe.rawValue) }
            reload(animated: false)
            arrange(animated: wasActive && animated && old != .controls)
            initial = false
        }
        if animated && (editing || old == .controls || !wasActive) {
            if combined { animateOpening() } else { WorkspaceMotion.arrive(self) }
        }
        onChange?()
    }

    private func closeControls() {
        controls?.disappear()
        controls?.removeFromSuperview()
        controls = nil
        send(PadCommand.hideControls.rawValue)
    }

    private func stopTransientWork() {
        canvas.stopReplay()
        canvas.inspect(nil)
        canvas.highlight = nil
        picker?.close()
        picker = nil
        catchUp?.cancel()
        catchUp = nil
        compute.cancel()
    }

    func hide(closing: Bool = false) {
        guard active else { return }
        if combined { leaveOverview() }
        if library.sessionActive { pause(true) }
        active = false
        stopTransientWork()
        for item in layer?.sublayers ?? [] where item.animation(forKey: "retire") != nil { item.removeFromSuperlayer() }
        if page == .controls { closeControls() }
        send(PadCommand.unsubscribe.rawValue)
        sessionTimer?.invalidate()
        sessionTimer = nil
        padPanel.releaseResources()
        canvas.releaseResources()
        library.purge()
        keyHours = [:]
        loadedRows = []
        pad = PadReport()
        feed.currentReport = Report()
        if closing { library.discard() }
    }

    func suspend(_ value: Bool) {
        guard suspended != value else { return }
        suspended = value
        guard active else { return }
        if value {
            if library.sessionActive { pause(true) }
            if combined { endEdgeFeedback(); edgeLight.hide() }
            stopTransientWork()
            if page == .controls { controls?.suspend(); send(PadCommand.hideControls.rawValue) }
            send(PadCommand.unsubscribe.rawValue)
        } else if page == .controls {
            send(PadCommand.showControls.rawValue)
        } else {
            send(PadCommand.subscribe.rawValue)
            if combined && overviewSection == .edges { beginEdgeFeedback(); syncEdgePreview() }
            reload(animated: false)
        }
    }

    func receive(_ state: PadSnapshot) {
        let old = library.snapshot
        let wasFinishing = library.finishing
        let changed = library.receive(state)
        if let request = state.destination { onNavigate?(request == .controls ? .controls : .trackpad) }
        guard active && !suspended else { return }
        if page == .controls {
            controls?.update(state)
            if old.controls?.options[.enabled] != state.controls?.options[.enabled] ||
                state.device != old.device { refreshBar() }
            return
        }
        if combined && (old.controls != state.controls || state.device != old.device || state.connected != old.connected) {
            if old.controls?.options != state.controls?.options || old.controls?.standby != state.controls?.standby ||
                old.controls?.trusted != state.controls?.trusted || old.controls?.conflicts != state.controls?.conflicts ||
                old.connected != state.connected || old.device != state.device {
                syncOverview()
            }
            if overviewSection == .edges { syncEdgePreview() }
        }
        if state.generation != old.generation {
            if source == .session { source = .mine; days = 1; last = nil }
            selectedRegion = nil
            updateTimer()
        }
        if library.sessionActive && (state.sessionPaused || state.paused) { pause(true, notify: false) }
        if changed && (source == .mine || source == .session) {
            if source == .session && old.sessionKeys != state.sessionKeys { updateKeys(live: true) }
            if source == .mine || old.session.last?.index != state.session.last?.index || state.generation != old.generation {
                reloadPad(animated: false)
            }
        }
        if wasFinishing != library.finishing || state.problem != old.problem || state.connected != old.connected ||
            (old.controls == nil) != (state.controls == nil) || state.paused != old.paused {
            refreshBar()
            updateEmptyLabel()
            arrange(animated: false)
            onChange?()
        }
    }

    func keyboardChanged(_ update: LiveUpdate) {
        guard active, !suspended, page != .controls else { return }
        if loadedDay != Clock.day || update.timeChanged || update.reset {
            reload(animated: false)
            return
        }
        guard combined && source == .mine else { return }
        if update.full { loadKeys() }
        else {
            for (hour, delta) in update.hours where hour / 24 >= start && hour / 24 <= end {
                for (id, value) in delta { keyHours[hour, default: [:]][id] = value }
            }
        }
        updateKeys(live: true)
    }

    func reload(animated: Bool) {
        guard active && !suspended && page != .controls else { return }
        loadedDay = Clock.day
        errorText = nil
        start = days > 0 ? end - days + 1 : end
        if combined { loadKeys() }
        reloadPad(animated: animated)
        if combined { updateKeys(live: false) }
        refreshBar()
    }

    private func loadKeys() {
        do {
            switch source {
            case .sample: keyHours = demoHours()
            case .mine:
                keyHours = try tracker.read(from: days > 0 ? start * 24 : 0, through: end * 24 + 23)
            case .session: keyHours = library.sessionKeys
            case .imported: keyHours = [:]
            }
        } catch {
            keyHours = [:]
            errorText = error.localizedDescription
        }
    }

    private func updateKeys(live: Bool) {
        guard combined else { return }
        if source == .session { keyHours = library.sessionKeys }
        keyRevision &+= 1
        var next = Report(keyHours, board: board, start: start, end: end, metric: .presses,
                          graph: .activity, key: nil, brush: nil)
        next.revision = keyRevision
        feed.pushReport(next, liveTick: live)
        activity.keyboard(next.byHour, start: start, end: end)
        if !live || initial { configureKeyboard() }
        if keysVisible && !expanded { syncKeyPanel() }
        updateTotals()
    }

    private func reloadPad(animated: Bool) {
        do {
            let recent = try library.rows(source: source, days: days, end: end)
            loadedRows = recent.rows
            let keyStart = combined && days == 0 ? (keyHours.keys.min() ?? end * 24) / 24 : end
            start = min(recent.start, keyStart)
            hasLoaded = true
            catchUp?.cancel()
            catchUp = nil
        } catch {
            loadedRows = []
            hasLoaded = false
            errorText = error.localizedDescription
            catchUp?.cancel()
            let retry = DispatchWorkItem { [weak self] in self?.reload(animated: false) }
            catchUp = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: retry)
        }
        recalculate(animated: animated)
    }

    private func recalculate(animated: Bool, refreshField: Bool = true) {
        pad = PadReport(rows: loadedRows, start: start, end: end, mode: mode, graph: graph,
                        selection: selectedRegion, brush: brush, compare: days > 0 && source != .session)
        if combined {
            if refreshField { activity.glass(pad.mapRows, start: start, end: end) }
            if let overview, overview.values.zones != pad.map.zones { overview.values.zones = pad.map.zones }
        }
        canvas.selection = selectedRegion
        if refreshField {
            compute.submit(pad.mapRows, device: displayedDevice, mode: mode) { [weak self] field in
                guard let self, self.active && !self.suspended && self.page != .controls else { return }
                self.canvas.display(field, mode: self.mode, animated: animated)
                self.modelScale.peak = field.peak
                self.updateEmptyLabel()
            }
        }
        if !keysVisible && !expanded { syncPadPanel(animated: animated) }
        updateTotals()
        if !combined { syncChart() }
        syncButtons()
    }

    private func updateTotals() {
        if combined { totals.updateHistory(activity) }
        totals.update(combined: combined, report: pad, keyCount: feed.currentReport.total.presses,
                      mode: mode, selection: selectedRegion)
    }

    private func updateEmptyLabel() {
        if let issue = errorText ?? library.snapshot.problem {
            canvas.emptyText = issue
        } else if source == .mine && tracker.paused {
            canvas.emptyText = "Tracking paused"
        } else if source == .mine && !tracker.listening {
            canvas.emptyText = "Enable tracking to see your gestures"
        } else if source == .mine && !library.snapshot.connected {
            canvas.emptyText = library.snapshot.device
        } else if source == .session && library.sessionActive {
            canvas.emptyText = library.sessionPaused ? "Session paused" : "Click or swipe on your trackpad"
        } else {
            let kind = mode == .heatmap ? "gestures" : mode.rawValue.lowercased()
            canvas.emptyText = "No \(kind) in this range"
        }
    }

    func refreshBar() {
        guard active else { return }
        bar.configure(page: page, source: source, days: days, last: last, start: start, through: end,
                      latest: latest, library: library, enable: !tracker.listening && !tracker.paused,
                      paused: tracker.paused, canExport: hasLoaded && !library.finishing && errorText == nil && library.snapshot.problem == nil,
                      driver: edgeBuild)
        if page != .controls { updateEmptyLabel() }
        if combined { syncOverview() }
    }
}

extension InputWorkspace {
    /// Move the origin between the full-width overview and the detail
    /// screens' icon rail without laying the old page out at the new size.
    func prepareFrame(_ rect: CGRect, originDelta: CGFloat) {
        super.setFrameSize(rect.size)
        if active, originDelta != 0 {
            canvas.setFrameOrigin(CGPoint(x: canvas.frame.minX + originDelta, y: canvas.frame.minY))
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard newSize != bounds.size else { return }
        super.setFrameSize(newSize)
        if active { arrange(animated: false) }
    }

    private func arrange(animated: Bool) {
        let w = bounds.width, h = bounds.height
        guard w > 200 && h > 200 && active else { return }
        if page == .controls {
            controls?.frame = bounds
            controls?.layoutEditor()
            return
        }
        let side = combined ? min(474, max(330, (0.286 * w).rounded())) : max(314, min(500, w * 0.28))
        let left = expanded ? w : w - side
        let margin = min(64, max(22, (w + 66) * 0.03))
        let gutter = combined ? max(25, min(58, (left * 0.054).rounded())) : left < 820 ? 26 : margin
        let top = expanded ? h : max(425, min(h * 0.682, h - 216))
        let pairedHeight: CGFloat = expanded ? 86 : min(114, max(91, (h * 0.135).rounded()))
        let toolY = combined ? h - (expanded ? 48 : 54) : top - 49
        let deviceY = combined ? pairedHeight : (expanded ? 105 : 119)
        let inner = left - 2 * gutter
        let oldTools = expand.layer?.presentation()?.frame ?? expand.frame
        let frame = CGRect(x: gutter - (combined ? 0 : 4), y: deviceY,
                           width: inner + (combined ? 0 : 8), height: max(1, toolY - deviceY - 14))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let modeW = chooseMode.naturalWidth
        chooseMode.isHidden = combined
        chooseMode.frame = CGRect(x: left - gutter - modeW, y: 44, width: modeW, height: 39)
        let deviceWidth = min(inner, frame.height * 1000 / 722)
        let homeWidth = min(inner, max(deviceWidth, min(685, inner)))
        let homeX = ((left - homeWidth) / 2).rounded()
        totals.frame = combined
            ? CGRect(x: homeX, y: round((pairedHeight - 68) / 2), width: homeWidth, height: 68)
            : CGRect(x: gutter, y: 28, width: max(1, inner - modeW - 19), height: 73)
        canvas.layoutDevice(frame, device: displayedDevice, combined: combined, expanded: expanded, animated: animated)
        if combined { edgeLight.layout(in: canvas) }
        let footerButtons: [PlyClickButton] = combined ? [expand, play, number] : [expand, zones, play, tune]
        var right = left - (combined ? homeX : gutter)
        for button in footerButtons {
            right -= 29
            button.frame = CGRect(x: right, y: toolY, width: 29, height: 29)
            right -= 5
        }
        chooseModel.isHidden = combined
        tune.isHidden = combined
        zones.isHidden = combined
        number.isHidden = !combined
        var x = combined ? homeX : gutter
        for button in [statisticsLink, shortcutsLink, typingLink] {
            button.isHidden = !combined
            if !button.isHidden {
                let width = button.preferredWidth()
                button.frame = CGRect(x: x, y: toolY, width: width, height: 32)
                x += width + 7
            }
        }
        chooseModel.frame = CGRect(x: gutter, y: toolY - 1, width: chooseModel.naturalWidth, height: 32)
        modelScale.isHidden = combined || inner < 567
        modelScale.frame = CGRect(x: left / 2 - 100, y: toolY, width: 200, height: 31)
        filter.isHidden = !combined || selectedRegion == nil || !keysVisible && !expanded ||
            x + filter.preferredWidth() > right
        filter.frame = CGRect(x: x, y: toolY + 2, width: min(max(1, right-x), filter.preferredWidth()), height: 27)
        overview?.isHidden = !combined || expanded
        if combined { overview?.frame = CGRect(x: left, y: 0, width: side, height: h) }
        let sideStart: CGFloat = combined ? 60 : 0
        let panelFrame = CGRect(x: left, y: sideStart, width: side, height: h - sideStart)
        let split = combined ? panelFrame.height - min(268, max(176, (h + 64) * 0.227)) : top
        keyPanel.isHidden = expanded || !combined || overviewSection != .keys
        padPanel.isHidden = expanded || (combined && overviewSection != .zones)
        if !keyPanel.isHidden {
            keyPanel.frame = panelFrame
            keyPanel.layoutSections(split: split)
        }
        if !padPanel.isHidden {
            padPanel.frame = panelFrame
            padPanel.layoutSections(split: split, compact: combined)
        }

        let hideChart = combined || expanded
        for view in [divider, chartName, chartPeak, chartClear, chart] as [NSView] { view.isHidden = hideChart }
        for b in chartChips { b.isHidden = hideChart }
        if !hideChart {
            divider.frame = CGRect(x: margin, y: top, width: left - margin * 2, height: 1)
            let y = top + min(26, max(14, (h - top) * 0.082))
            chartName.frame = CGRect(x: margin, y: y, width: chartName.preferredWidth() + 2, height: 29)
            var cursor = left - margin + 6
            for b in chartChips.reversed() {
                b.frame = CGRect(x: cursor - 29, y: y, width: 29, height: 29)
                cursor -= 33
            }
            chartPeak.frame = CGRect(x: cursor - 267, y: y, width: 255, height: 29)
            chartPeak.isHidden = brush != nil
            chartClear.isHidden = brush == nil
            chartClear.frame = CGRect(x: chartName.frame.maxX + 10, y: y + 1,
                                     width: min(chartClear.preferredWidth(), max(1, cursor - chartName.frame.maxX - 18)), height: 26)
            chart.frame = CGRect(x: margin, y: y + 43, width: left - margin * 2, height: max(55, h - y - 61))
        }
        if animated && !dashboardReduceMotion && !oldTools.isEmpty && oldTools != expand.frame {
            let fromY = oldTools.minY - expand.frame.minY
            let fromX = oldTools.minX - expand.frame.minX
            // Follow the moving device. The incoming legend and chart should
            // never cut across the glass half way through a change in height.
            let fixed: [NSView] = [chooseModel, filter, modelScale, divider, chartName, chartPeak, chartClear, chart] + chartChips
            func shift(_ item: NSView, _ dx: CGFloat) {
                guard !item.isHidden else { return }
                let move = CABasicAnimation(keyPath: "position")
                move.isAdditive = true
                move.fromValue = CGPoint(x: dx, y: fromY)
                move.toValue = CGPoint.zero
                move.duration = 0.405
                move.timingFunction = dashboardTiming
                item.layer?.add(move, forKey: "followGlass")
            }
            for item in fixed { shift(item, item === modelScale ? fromX / 2 : 0) }
            for item in [statisticsLink, shortcutsLink, typingLink] { shift(item, 0) }
            for item in footerButtons { shift(item, fromX) }
        }
    }

    private func syncButtons() {
        chooseMode.selected = PadMode.allCases.firstIndex(of: mode) ?? 0
        chooseModel.selected = displayedDevice == .macBook ? 0 : 1
        play.isEnabled = !library.sessionActive && pad.detail.total > 0
        play.toolTip = source == .mine ? "Animate representative gestures in this period" : "Replay recent gestures"
        zones.isActive = canvas.grid
        zones.toolTip = canvas.grid ? "Hide zones" : "Show zones"
        zones.setAccessibilityLabel(zones.toolTip)
        number.isActive = digits
        expand.isActive = expanded
        expand.glyph = expanded ? .collapse : .expand
        expand.setAccessibilityLabel(expanded ? "Collapse view" : "Expand view")
        filter.title = selectedRegion?.title ?? ""
        for b in [statisticsLink, shortcutsLink, typingLink] { b.isEnabled = !library.sessionActive }
        for (i, b) in chartChips.enumerated() { b.isActive = graph == Graph.allCases[i] }
        chartName.title = ["Activity", "By hour", "By weekday"][Graph.allCases.firstIndex(of: graph) ?? 0]
        if let brush {
            let plot = pad.chart.plot
            chartClear.title = plot.title(brush.lowerBound) +
                (brush.count == 1 ? "" : " – " + plot.title(brush.upperBound))
        }
    }

    private func configureKeyboard() {
        canvas.keyboard.configure(liveFeed: feed, board: board, pad: false, numeric: digits,
            metric: .presses, hover: keyHover, selected: keySelection, targetTilt: 0, group: "All",
            pulseEnabled: (source == .mine && last == nil) || library.sessionActive,
            reduced: dashboardReduceMotion, initial: initial)
    }
    private func syncKeyPanel() {
        if combined && overviewSection == .summary {
            overview?.syncKeys(feed: feed, board: board, hover: keyHover)
            return
        }
        guard !combined || overviewSection == .keys else { return }
        keyPanel.update(feed: feed, board: board, hover: keyHover, selection: keySelection)
    }
    private func syncPadPanel(animated: Bool) {
        padPanel.update(report: pad, mode: mode, selection: selectedRegion, probeZone: nil, animated: animated)
    }
    private func syncChart() {
        chart.configure(report: pad.chart, liveFeed: nil, metric: .presses, graph: graph,
                        brush: brush, reduced: dashboardReduceMotion, initial: initial)
        updatePeak()
    }
    private func updatePeak() {
        chartPeak.configure(report: pad.chart, liveFeed: nil, metric: .presses, hover: graphFocus)
    }

    func focusKeys(_ keys: Bool) {
        guard combined else { return }
        showOverview(keys ? .keys : .zones)
    }

    private func hoverKey(_ key: Int?) {
        guard combined, active, key != keyHover else { return }
        keyHover = key
        configureKeyboard()
        if keysVisible && !expanded { syncKeyPanel() }
    }

    private func chooseKey(_ key: Int?) {
        guard combined else { return }
        if key == -1 { toggleNumbers(); return }
        focusKeys(true)
        keySelection = key == keySelection ? nil : key
        configureKeyboard()
        syncKeyPanel()
    }

    func select(_ region: PadRegion?) {
        guard active && page != .controls else { return }
        canvas.stopReplay()
        focusKeys(false)
        selectedRegion = selectedRegion == region ? nil : region
        recalculate(animated: true, refreshField: false)
        arrange(animated: false)
    }
    private func clearSelection() {
        canvas.inspect(nil)
        if selectedRegion != nil { select(nil) }
        if keySelection != nil { chooseKey(nil) }
    }
    private func chooseMetric(_ index: Int) {
        if combined { focusKeys(index == 0) }
        else if index == 0 { setMode(.heatmap) }
        else if mode == .heatmap { setMode(index == 1 ? .clicks : .swipes) }
        else if mode == .clicks { select(index == 1 ? .primary : .secondary) }
        else if mode == .swipes { padPanel.cycleBreakdown(1) }
    }
    func setMode(_ next: PadMode) {
        guard page == .trackpad && mode != next else { return }
        mode = next
        selectedRegion = nil
        canvas.stopReplay()
        recalculate(animated: true)
        arrange(animated: false)
        onChange?()
    }

    func setDevice(_ next: PadDevice) {
        guard page == .trackpad, next != device else { return }
        device = next
        syncButtons()
        arrange(animated: true)
        recalculate(animated: true)
    }

    func setGraph(_ next: Graph) {
        guard page == .trackpad else { return }
        brush = nil
        graphFocus = nil
        graph = next
        if expanded { toggleExpanded() }
        recalculate(animated: true, refreshField: true)
        arrange(animated: false)
        onChange?()
    }
    func setBrush(_ range: ClosedRange<Int>?) {
        guard brush != range else { return }
        brush = range
        canvas.stopReplay()
        recalculate(animated: true)
        arrange(animated: false)
    }
    func toggleGrid() {
        canvas.grid.toggle()
        UserDefaults.standard.set(canvas.grid, forKey: "showTrackpadGrid")
        syncButtons()
    }
    func toggleNumbers() {
        digits.toggle()
        configureKeyboard()
        syncButtons()
        if combined { syncOverview() }
    }
    func replay() { canvas.play(pad.replayRows) }

    func toggleExpanded() {
        guard page != .controls else { return }
        let oldTotals = totals.layer?.presentation()?.frame ?? totals.frame
        let oldLinks = statisticsLink.layer?.presentation()?.frame ?? statisticsLink.frame
        if combined && !expanded {
            edgeLight.hide()
            endEdgeFeedback()
        }
        if !expanded {
            let frame = combined ? overview?.frame ?? .zero : padPanel.frame
            let side = CGRect(x: frame.minX, y: 0, width: frame.width, height: bounds.height)
            WorkspaceMotion.retire(side, from: self, by: CGPoint(x: frame.width * 0.56, y: 0), key: "panelExit")
            if !combined {
                let bottom = CGRect(x: 0, y: divider.frame.minY, width: frame.minX, height: bounds.height - divider.frame.minY)
                WorkspaceMotion.retire(bottom, from: self, by: CGPoint(x: 0, y: bottom.height * 0.61), key: "chartExit")
            }
        }
        expanded.toggle()
        syncButtons()
        if !expanded {
            if keysVisible { syncKeyPanel() } else { syncPadPanel(animated: false) }
            if !combined { syncChart() }
        }
        arrange(animated: true)
        if combined && !dashboardReduceMotion {
            func move(_ view: NSView, offset: CGPoint) {
                let motion = CABasicAnimation(keyPath: "position")
                motion.isAdditive = true
                motion.fromValue = offset
                motion.toValue = CGPoint.zero
                motion.duration = 0.405
                motion.timingFunction = dashboardTiming
                view.layer?.add(motion, forKey: "followGlass")
            }
            move(totals, offset: CGPoint(x: oldTotals.minX - totals.frame.minX, y: oldTotals.minY - totals.frame.minY))
            let delta = CGPoint(x: oldLinks.minX - statisticsLink.frame.minX, y: oldLinks.minY - statisticsLink.frame.minY)
            for link in [statisticsLink, shortcutsLink, typingLink] { move(link, offset: delta) }
        }
        if !expanded {
            if combined && overviewSection == .edges { beginEdgeFeedback(); syncEdgePreview() }
            for item in layer?.sublayers ?? [] where item.name == "panelExit" || item.name == "chartExit" {
                item.removeFromSuperlayer()
            }
            if combined, let overview { WorkspaceMotion.arrive(overview, y: 0, x: 32) }
            if !keyPanel.isHidden { WorkspaceMotion.arrive(keyPanel, y: 0, x: 32) }
            if !padPanel.isHidden { WorkspaceMotion.arrive(padPanel, y: 0, x: 32) }
            if !combined && !dashboardReduceMotion {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.32
                chart.layer?.add(fade, forKey: "activityReturn")
            }
        }
        onChange?()
    }

    private func displayOptions() {
        let m = NSMenu()
        m.addItem(makeMenuItem("Gesture marks", checked: canvas.marks) { [weak self] in
            guard let self else { return }
            self.canvas.marks.toggle()
            UserDefaults.standard.set(!self.canvas.marks, forKey: "hideTrackpadMarks")
            self.canvas.repaint(animated: true)
        })
        m.addItem(makeMenuItem("Density contours", checked: canvas.contours) { [weak self] in
            guard let self else { return }
            self.canvas.contours.toggle()
            UserDefaults.standard.set(self.canvas.contours, forKey: "showTrackpadContours")
            self.canvas.repaint(animated: true)
        })
        m.addItem(makeMenuItem("Show zones", checked: canvas.grid) { [weak self] in self?.toggleGrid() })
        popMenu(m, below: tune)
    }

    private func chartOptions() {
        let m = NSMenu()
        for (index, key) in Graph.allCases.enumerated() {
            m.addItem(makeMenuItem(["Activity", "By hour", "By weekday"][index], checked: key == graph) {
                [weak self] in self?.setGraph(key)
            })
        }
        popMenu(m, below: chartName)
    }
}


extension InputWorkspace {
    func changeSource(_ next: PadSource) {
        guard !library.sessionActive else { return }
        if next == .imported && library.imported == nil { openRecording(); return }
        if next == .imported && page != .trackpad { onNavigate?(.trackpad) }
        source = next
        selectedRegion = nil
        keySelection = nil
        last = nil
        days = next == .mine ? 1 : next == .sample ? 7 : 0
        setPeriod(days)
    }

    func setPeriod(_ days: Int, ending day: Int? = nil) {
        guard !library.sessionActive else { return }
        canvas.stopReplay()
        self.days = max(0, days)
        last = day == latest || days == 0 ? nil : day
        brush = nil
        graphFocus = nil
        reload(animated: true)
        arrange(animated: false)
    }

    private func perform(_ action: WorkspaceAction, _ sender: NSView) {
        switch action {
        case .navigation:
            let m = NSMenu()
            for item in WorkspacePage.allCases where item != .controls || edgeBuild {
                m.addItem(makeMenuItem(item.rawValue, checked: page == item) { [weak self] in
                    guard let self else { return }
                    if self.combined && item == .controls { self.showOverview(.edges) }
                    else if self.combined && item == .macBook { self.showOverview(.summary) }
                    else { self.onNavigate?(item) }
                })
            }
            popMenu(m, below: sender)
        case .settings: toggleOverviewSettings()
        case .navigate(let area): onNavigate?(area)
        case .range(let n): setPeriod(n)
        case .earlier: setPeriod(days, ending: max(10_957, end-days))
        case .later: setPeriod(days, ending: min(latest, end+days))
        case .date:
            picker?.close()
            let popup = NSPopover()
            popup.behavior = .transient
            popup.appearance = NSAppearance(named: .darkAqua)
            popup.contentViewController = DateRangePopoverVC(from: Clock.date(start), to: Clock.date(end)) {
                [weak self, weak popup] a, b in
                let until = Clock.hour(b) / 24
                self?.setPeriod(until - Clock.hour(a) / 24 + 1, ending: until)
                popup?.close()
            }
            popup.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
            picker = popup
        case .controlsMenu:
            let menu = NSMenu()
            menu.addItem(makeMenuItem("Rescan devices") { [weak self] in self?.send(PadCommand.rescan.rawValue) })
            menu.addItem(makeMenuItem("Accessibility settings…") { [weak self] in self?.send(PadCommand.requestAccess.rawValue) })
            menu.addItem(.separator())
            menu.addItem(makeMenuItem("Check for updates…") { [weak self] in self?.onUpdates?() })
            popMenu(menu, below: sender)
        case .sources: sources(below: sender)
        case .session:
            if page == .controls { send(EdgeSetting.toggle(.enabled).byte) }
            else if library.sessionActive { pause(!library.sessionPaused) }
            else if tracker.paused { tracker.toggleTracking() }
            else if !tracker.listening { tracker.enable() }
            else { startSession() }
        case .finish: finishSession()
        case .download: exports(below: sender)
        case .upload: openRecording()
        }
    }

    private func sources(below sender: NSView) {
        let menu = NSMenu()
        for item in PadSource.allCases {
            if item == .imported && (library.imported == nil || combined) { continue }
            if item == .session && library.sessionRows.isEmpty && library.sessionKeys.isEmpty { continue }
            menu.addItem(makeMenuItem(item.rawValue, checked: item == source) { [weak self] in self?.changeSource(item) })
        }
        menu.addItem(.separator())
        if tracker.listening || tracker.paused {
            menu.addItem(makeMenuItem(tracker.paused ? "Resume tracking" : "Pause tracking") { [weak self] in
                self?.tracker.toggleTracking()
            })
        } else {
            menu.addItem(makeMenuItem("Enable tracking…") { [weak self] in self?.tracker.enable() })
        }
        menu.addItem(makeMenuItem("Rescan trackpads") { [weak self] in self?.send(PadCommand.rescan.rawValue) })
        menu.addItem(makeMenuItem("Check for updates…") { [weak self] in self?.onUpdates?() })
        if source == .session {
            menu.addItem(makeMenuItem("Discard session") { [weak self] in
                self?.library.discard()
                self?.changeSource(.mine)
            })
        }
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("Clear trackpad history…") { [weak self] in self?.clearHistory() })
        popMenu(menu, below: sender)
    }

    private func clearHistory() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Clear trackpad history?"
        alert.informativeText = "This deletes saved gestures on this Mac and discards the temporary session. Keyboard history and edge settings are preserved."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Clear history").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.send(PadCommand.clear.rawValue) }
        }
    }

    func startSession() {
        guard !library.sessionActive, page != .controls else { return }
        guard !library.finishing else { return }
        if let message = library.snapshot.problem { alert(message); return }
        if combined { showOverview(.summary) }
        stopTransientWork()
        library.begin()
        elapsed = 0
        runningSince = ProcessInfo.processInfo.systemUptime
        source = .session
        days = 0
        last = nil
        mode = .heatmap
        selectedRegion = nil
        keySelection = nil
        brush = nil
        graph = .activity
        send(PadCommand.beginSession.rawValue)
        updateTimer()
        reload(animated: true)
        arrange(animated: false)
    }

    func pause(_ value: Bool, notify: Bool = true) {
        guard library.sessionActive else { return }
        if value, let runningSince {
            elapsed += ProcessInfo.processInfo.systemUptime - runningSince
            self.runningSince = nil
        } else if !value && runningSince == nil {
            runningSince = ProcessInfo.processInfo.systemUptime
        }
        library.setSessionPaused(value)
        if notify { send((value ? PadCommand.pauseSession : .resumeSession).rawValue) }
        updateTimer()
        refreshBar()
    }

    func finishSession() {
        guard library.sessionActive else { return }
        library.end()
        runningSince = nil
        send(PadCommand.endSession.rawValue)
        updateTimer()
        reload(animated: true)
        arrange(animated: false)
        if library.sessionIncomplete {
            alert("Part of this session could not be replayed. Saved hourly statistics still include those gestures.")
        }
    }

    private func updateTimer() {
        sessionTimer?.invalidate()
        sessionTimer = nil
        updateElapsed()
        guard library.sessionActive, !library.sessionPaused, !suspended, active else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateElapsed() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        sessionTimer = timer
    }
    private func updateElapsed() {
        bar.elapsed(Int(elapsed + (runningSince.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)))
    }

    func escape() {
        if page == .controls { controls?.escape(); return }
        if canvas.playing { canvas.stopReplay() }
        else if combined && expanded { toggleExpanded() }
        else if combined && overviewSection != .summary { showOverview(.summary) }
        else if library.sessionActive && !library.sessionPaused { pause(true) }
        else if expanded { toggleExpanded() }
        else if selectedRegion != nil || keySelection != nil { clearSelection() }
        else if brush != nil { setBrush(nil) }
        else { canvas.inspect(nil) }
    }
    func alert(_ text: String) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Key Stats"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    func openRecording() {
        guard let window, !library.sessionActive else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] answer in
            if answer == .OK, let url = panel.url { self?.loadRecording(url) }
        }
    }
    func loadRecording(_ url: URL) {
        guard !library.sessionActive else { return }
        do {
            library.imported = try PadArchive.open(url)
            changeSource(.imported)
        } catch { alert(error.localizedDescription) }
    }

    private func exports(below sender: NSView) {
        guard hasLoaded, errorText == nil, library.snapshot.problem == nil else { return }
        let menu = NSMenu()
        let name = combined ? "MacBook" : "Trackpad"
        func entry(_ title: String, _ suffix: String, _ export: @escaping (InputWorkspace) throws -> Data) {
            menu.addItem(makeMenuItem(title + "…") { [weak self] in
                guard let self, let window = self.window else { return }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Key Stats - \(name) \(Clock.label(self.end, "yyyy-MM-dd"))" + suffix
                panel.canCreateDirectories = true
                panel.beginSheetModal(for: window) { [weak self] response in
                    guard let self, response == .OK, let url = panel.url else { return }
                    do { try export(self).write(to: url, options: .atomic) }
                    catch { self.alert(error.localizedDescription) }
                }
            })
        }
        entry(combined ? "MacBook image" : "Device image", ".png") { try $0.devicePNG(glassOnly: false) }
        entry("Trackpad heatmap", " - Glass.png") { try $0.devicePNG(glassOnly: true) }
        if !pad.mapRows.isEmpty {
            menu.addItem(.separator())
            entry("Trackpad totals · CSV", " - Totals.csv") { PadArchive.csv($0.pad.rows) }
            entry("Trackpad backup · JSON", " - Backup.json") { try PadArchive.backup($0.pad.rows) }
            if source == .session || (source == .imported && library.imported?.recording != nil) {
                entry("Ply recording · JSON", " - Gestures.json") { try PadArchive.export($0.filteredRecording()) }
            }
        }
        if combined && !keyHours.isEmpty {
            menu.addItem(.separator())
            entry("Keyboard backup · JSON", " - Keys.json") { workspace in
                try Backup.json(workspace.keyHours.filter { hour, _ in
                    (workspace.start...workspace.end).contains(hour / 24)
                })
            }
        }
        popMenu(menu, below: sender)
    }

    private func filteredRecording() -> PadRecording {
        let set = source == .session ? library.session : library.imported?.recording ?? PadRecording(origin: "mac", events: [])
        let plot = pad.chart.plot
        let events = set.events.filter { e in
            let row = e.row
            return (start...end).contains(row.hour / 24) && mode.includes(row.kind) &&
                (selectedRegion?.contains(row) ?? true) && (brush?.contains(plot.index(row.hour)) ?? true)
        }
        return PadRecording(origin: set.origin, events: events)
    }

    func devicePNG(glassOnly: Bool) throws -> Data {
        let device = displayedDevice
        let scale = 2.4
        let size = CGSize(width: 1000, height: glassOnly ? 1000 / device.artRatio :
            (combined ? 722 : device == .macBook ? 422 : 1000 / device.artRatio + device.artDepth * 1000))
        let g = PadGeometry(size: size, device: device, expanded: false, combined: combined)
        let field = PadField(rows: combined && !glassOnly ? pad.mapRows : pad.rows, device: device)
        let output = SurfaceBitmap.make(size: size, scale: scale) { ctx in
            ctx.setFillColor(PlyArt.grayCG(17))
            ctx.fill(CGRect(origin: .zero, size: size))
            if !glassOnly {
                PadArtwork.drawDeck(in: ctx, geometry: g, scale: scale)
                if self.combined {
                    let keys = KeyboardNSView(frame: CGRect(origin: .zero, size: g.keyboard.size))
                    keys.joinedToDeck = true
                    keys.configure(liveFeed: self.feed, board: self.board, pad: false, numeric: self.digits,
                        metric: .presses, hover: nil, selected: nil, targetTilt: 0, group: "All",
                        pulseEnabled: false, reduced: true, initial: true)
                    keys.render(at: scale)
                    if let image = keys.layer?.contents {
                        ctx.saveGState()
                        ctx.translateBy(x: g.keyboard.minX, y: g.keyboard.minY)
                        ctx.addPath(keys.wellPath())
                        ctx.clip()
                        SurfaceBitmap.paint(image as! CGImage, rect: keys.bounds, in: ctx)
                        ctx.restoreGState()
                    }
                }
                ctx.translateBy(x: g.pad.minX, y: g.pad.minY)
            }
            PadArtwork.drawPad(in: ctx, size: glassOnly ? size : g.pad.size, device: device, field: field,
                               mode: self.mode, marks: self.canvas.marks, contours: self.canvas.contours, scale: scale)
        }
        guard let output, let png = NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])
        else { throw StatsError("Could not render the device image.") }
        return png
    }
}

// MARK: - MacBook overview

extension InputWorkspace {
    private func prepareOverview() {
        let sidebar = overview ?? OverviewSidebar()
        if overview == nil {
            overview = sidebar
            addSubview(sidebar, positioned: .below, relativeTo: padPanel)
            sidebar.ranking.onHover = { [weak self] key in self?.hoverKey(key) }
            sidebar.ranking.onSelect = { [weak self] key in self?.chooseKey(key) }
            sidebar.values.action = { [weak self] in self?.overviewAction($0) }
            sidebar.values.select = { [weak self] in self?.select($0) }
            sidebar.values.highlight = { [weak self] region in
                guard let self, self.combined, self.overviewSection == .summary else { return }
                self.canvas.highlight = region
            }
            sidebar.values.previewEdge = { [weak self] side in
                guard let self, self.active, self.combined, !self.expanded, !self.suspended,
                      self.overviewSection == .summary else { return }
                if let side, let state = self.library.snapshot.controls {
                    self.edgeLight.show(side, options: state.options)
                } else { self.edgeLight.hide() }
            }
            sidebar.edgeModel.emit = { [weak self] byte in
                guard let self, self.showingEdgeFeedback, self.overviewSection == .edges else { return }
                self.send(byte)
            }
            sidebar.edgeModel.changed = { [weak self] in self?.syncEdgePreview() }
        }
        sidebar.isHidden = false
        sidebar.show(.summary)
        bar.showSettingsSelection(false)
        syncOverview()
    }

    private func leaveOverview() {
        endEdgeFeedback()
        edgeLight.hide(immediate: true)
        canvas.onEdgeEvent = nil
        for item in [canvas, totals, statisticsLink, typingLink, shortcutsLink] as [NSView] {
            item.layer?.removeAnimation(forKey: "overviewEntrance")
        }
        for item in layer?.sublayers ?? [] where item.name == "panelFocus" { item.removeFromSuperlayer() }
        overview?.removeFromSuperview()
        overview = nil
        activity = OverviewActivity()
    }

    private func syncOverview() {
        guard combined, let overview else { return }
        let state = library.snapshot
        let config = OverviewPreferences(listening: tracker.listening, paused: tracker.paused, numbers: digits,
            marks: canvas.marks, contours: canvas.contours, grid: canvas.grid, device: state.device,
            connected: state.connected, sessionActive: library.sessionActive, personal: source == .mine,
            today: source == .mine && last == nil && days == 1, edgeBuild: edgeBuild, controls: state.controls?.options,
            standby: state.controls?.standby, trusted: state.controls?.trusted ?? false)
        overview.update(config)
        if let status = state.controls { overview.edgeModel.reconcile(status) }
    }

    func animateOpening() {
        guard active && combined && !suspended, let overview, !dashboardReduceMotion else { return }
        totals.revealHistory()
        OverviewMotion.enter(canvas, delay: 0.012, dy: 13, zoom: true)
        OverviewMotion.enter(overview, delay: 0.065, dy: 0, dx: 14)
        for (i, view) in [statisticsLink, shortcutsLink, typingLink, number, play, expand].enumerated() {
            OverviewMotion.enter(view, delay: 0.09 + 0.014 * Double(i), dy: 6)
        }
    }

    func toggleOverviewSettings() {
        guard active && combined else { return }
        showOverview(overviewSection == .settings ? .summary : .settings)
    }

    /// The feedback subscription is for the inline editor only. The opening
    /// screen displays saved assignments without subscribing to touch frames.
    private func beginEdgeFeedback() {
        guard !showingEdgeFeedback, !suspended, active, combined, edgeBuild else { return }
        showingEdgeFeedback = true
        send(PadCommand.showControls.rawValue)
    }

    private func endEdgeFeedback() {
        guard showingEdgeFeedback else { return }
        showingEdgeFeedback = false
        send(PadCommand.hideControls.rawValue)
    }

    private func sendOverviewEdit(_ byte: UInt8) {
        guard active, !suspended, combined, library.snapshot.controls != nil else { return }
        let temporary = !showingEdgeFeedback
        if temporary { beginEdgeFeedback() }
        send(byte)
        if temporary { endEdgeFeedback() }
    }

    private func syncEdgePreview() {
        guard let overview, overviewSection == .edges, !suspended, !expanded, active,
              let state = library.snapshot.controls else { return }
        let model = overview.edgeModel
        let side = state.activeSide ?? model.selected
        edgeLight.show(side, options: model.options, page: model.page, corner: model.corner,
                       level: state.level(side), dock: model.dockDemo)
    }

    func showOverview(_ next: OverviewSection) {
        guard active, combined, let overview, next != .edges || edgeBuild else { return }
        if expanded && (next == .settings || next == .edges) { toggleExpanded() }
        let prior = overview.section
        guard prior != next else { return }
        let back = next == .summary
        if !expanded {
            WorkspaceMotion.retire(overview.frame, from: self, by: CGPoint(x: back ? 25 : -19, y: 0), key: "panelFocus")
        }
        if prior == .edges { endEdgeFeedback() }
        canvas.onEdgeEvent = nil
        canvas.highlight = nil
        canvas.inspect(nil)
        edgeLight.hide()
        overview.values.probe = nil
        overview.show(next)
        bar.showSettingsSelection(next == .settings)
        keysVisible = next != .zones
        if next != .keys && keySelection != nil {
            keySelection = nil
            configureKeyboard()
        }
        if next != .zones && selectedRegion != nil {
            selectedRegion = nil
            recalculate(animated: false, refreshField: false)
        }
        if next == .edges {
            canvas.stopReplay()
            beginEdgeFeedback()
            syncOverview()
            syncEdgePreview()
            canvas.onEdgeEvent = { [weak self] event, p in
                guard let self, event == .press, let model = self.overview?.edgeModel else { return }
                if model.page == .corners {
                    model.chooseCorner((p.y < 0.5 ? 0 : 2) + (p.x < 0.5 ? 0 : 1))
                } else if model.page == .edges {
                    let distance = [p.x, 1 - p.x, p.y, 1 - p.y]
                    if let d = distance.min(), d < 0.25, let index = distance.firstIndex(of: d) {
                        model.choose(EdgeSide.allCases[index])
                    }
                }
            }
        }
        if keysVisible { syncKeyPanel() } else { syncPadPanel(animated: false) }
        arrange(animated: false)
        guard !expanded else { return }
        let dx: CGFloat = back ? -15 : 23
        for panel in [overview, keyPanel, padPanel] as [NSView] where !panel.isHidden {
            OverviewMotion.enter(panel, delay: 0, dy: 0, dx: dx)
        }
    }

    func overviewAction(_ action: OverviewAction) {
        guard active && combined, let overview else { return }
        switch action {
        case .overview: showOverview(.summary)
        case .settings: toggleOverviewSettings()
        case .keyboard: onNavigate?(.keyboard)
        case .trackpad: onNavigate?(.trackpad)
        case .practice: onNavigate?(.controls)
        case .statistics, .shortcuts, .typing, .about: onOverviewTool?(action, bar)
        case .updates: onUpdates?()
        case .sample: changeSource(.sample)
        case .today: setPeriod(1)
        case .inspectEdge(let side):
            overview.edgeModel.page = .edges
            overview.edgeModel.selected = side
            showOverview(.edges)
        case .toggleEdge(let edge):
            sendOverviewEdit(EdgeSetting.toggle(edge.toggle).byte)
        case .pauseEdges:
            sendOverviewEdit(EdgeSetting.toggle(.enabled).byte)
        case .tracking:
            if tracker.listening || tracker.paused { tracker.toggleTracking() }
            else { tracker.enable() }
        case .numbers: toggleNumbers()
        case .marks, .contours:
            if case .marks = action {
                canvas.marks.toggle()
                UserDefaults.standard.set(!canvas.marks, forKey: "hideTrackpadMarks")
            } else {
                canvas.contours.toggle()
                UserDefaults.standard.set(canvas.contours, forKey: "showTrackpadContours")
            }
            canvas.repaint(animated: true)
            syncOverview()
        case .grid: toggleGrid(); syncOverview()
        case .rescan: send(PadCommand.rescan.rawValue)
        case .access: sendOverviewEdit(PadCommand.requestAccess.rawValue)
        }
    }
}
