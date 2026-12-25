import SwiftUI
import UniformTypeIdentifiers

enum DataSource: String {
    case mine = "My stats"
    case sample = "Sample data"
    case imported = "Imported data"
}
struct Dashboard: View {
    @ObservedObject var tracker: Tracker
    @Environment(\.accessibilityReduceMotion) var reduced
    @AppStorage("legend") private var legend = Legend.system
    @AppStorage("pc") private var pc = false
    @AppStorage("numpad") private var pad = false
    @AppStorage("numeric") private var numbers = false
    @Namespace private var segments
    @State private var stats = false
    @State private var autoSample = false
    @State private var pace = [Int: Pace]()
    @State private var lens = 0
    @State private var mode = Mode.heat
    @State private var measure = Metric.presses
    @State private var graph = Graph.activity
    @State private var expanded = false
    @State private var source = DataSource.mine
    @State private var days = 1
    @State private var last: Int?
    @State private var hover: Int?
    @State private var selection: Int?
    @State private var group = "All"
    @State private var brush: ClosedRange<Int>?
    @State private var picking = false
    @State private var from = Date()
    @State private var to = Date()
    @State private var showHistory = false
    @State private var clearing = false
    @State private var about = false
    @State private var inputs = Hours()
    @State private var imported = Hours()
    @State private var report = Report()
    @State private var board = Board(.us)
    @State private var loadedDay = Clock.day
    @State private var runs = [Run]()
    @State private var testLength: TestLength?
    @State private var scores = [PracticeScore]()
    private var metric: Metric { mode == .chords ? .shortcuts : measure }
    private var end: Int { last ?? Clock.day }
    private var start: Int { days == 0 ? (inputs.keys.min().map { $0 / 24 } ?? end) : end - days + 1 }
    private var title: String {
        if days == 0 { return "All time" }
        if start == end { return days == 1 && last == nil ? "Today" : Clock.label(end, "MMM d, yyyy") }
        return Clock.label(start) + " – "
            + Clock.label(end, Clock.label(start, "yyyy-MM") == Clock.label(end, "yyyy-MM") ? "d" : "MMM d")
    }
    private var selectedCounts: Counts { report.bucket.total(metric, key: selection) }
    private var needAccess: Bool { !tracker.listening && !tracker.paused }
    private var dashboard: some View {
        VStack(spacing: 0) {
            toolbar
            rule
            HStack(spacing: 0) {
                rail
                lineColor.frame(width: 1)
                ZStack {
                    if stats {
                        Statistics(
                            report: report, board: board, pace: pace, personal: source == .mine,
                            days: max(1, end - start + 1),
                            filter: { token in
                                show(.presses)
                                group = token
                            }
                        ) { day in
                            stats = false
                            setSpan(1, until: day)
                        }.transition(.opacity.combined(with: .offset(y: 10)))
                    } else {
                        content.transition(.opacity.combined(with: .offset(y: -8)))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .animation(reduced ? nil : .ply(0.31), value: stats)
            }
        }
        .background(paper).foregroundStyle(gray(234)).tint(.white).preferredColorScheme(.dark)
        .frame(minWidth: 1090, minHeight: 705).font(.ply(size: 13))
    }
    private var content: some View {
        GeometryReader { area in
            let side = max(314, min(500, area.size.width * 0.28))
            let margin = min(64, max(22, (area.size.width + 66) * 0.03))
            let upper = max(365, min(area.size.height * 0.682, area.size.height - 208))
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    instrument(width: area.size.width - (expanded ? 0 : side)).frame(maxWidth: .infinity).frame(
                        height: expanded ? area.size.height : upper)
                    if !expanded {
                        rule.padding(.horizontal, margin)
                        Activity(report: report, metric: metric, graph: $graph, brush: $brush).padding(
                            .horizontal, margin
                        ).transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                if !expanded {
                    lineColor.frame(width: 1)
                    VStack(spacing: 0) {
                        Ranking(
                            report: report, metric: metric, board: board, hover: $hover, selection: $selection,
                            group: $group
                        )
                        .frame(height: upper)
                        rule.padding(.horizontal, 24)
                        Breakdown(
                            report: report, board: board, metric: metric, focus: hover ?? selection,
                            selection: $selection, group: $group, lens: $lens
                        ) { id in
                            mode = .chords
                            selection = id
                        }
                    }.frame(width: side - 1).background(sidebar).transition(
                        .move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }
    private var live: some View {
        dashboard.onAppear {
            board = Board(legend, pc: pc)
            tracker.visible(true)
            reload()
            if inputs.isEmpty && !tracker.listening && !tracker.paused && (try? tracker.read().isEmpty) == true {
                changeSource(.sample)
                autoSample = true
            }
        }
        .onDisappear {
            tracker.visible(false)
            inputs = [:]
            imported = [:]
            report = Report()
            source = .mine
        }
        .onChange(of: tracker.resets) { _, _ in
            PracticeScore.history = []
            changeSource(.mine)
        }
        .onChange(of: tracker.revision) { _, _ in
            if autoSample && (tracker.listening || tracker.paused) {
                changeSource(.mine)
            } else if source == .mine {
                reload(update: loadedDay == Clock.day)
            }
        }
        .onChange(of: tracker.listening) { _, listening in
            if listening && autoSample { changeSource(.mine) }
        }
        .onChange(of: selection) { _, _ in recalculate() }
        .onChange(of: graph) { _, _ in
            brush = nil
            recalculate()
        }
        .onChange(of: brush) { _, _ in recalculate() }
        .onChange(of: metric) { _, _ in
            if metric == .shortcuts && (selection ?? 0) >= 128 {
                hover = nil
                group = "All"
                brush = nil
            } else {
                reset()
            }
            recalculate()
        }
        .onChange(of: legend) { _, _ in updateLayout() }
        .onChange(of: pc) { _, _ in updateLayout() }
    }
    var body: some View {
        live.sheet(isPresented: $showHistory) { history }
            .sheet(item: $testLength) { Practice(seconds: $0.id) }
            .sheet(isPresented: $about) { information }
            .alert("Clear all personal stats?", isPresented: $clearing) {
                Button("Cancel", role: .cancel) {}
                Button("Clear", role: .destructive) { tracker.clear() }
            } message: {
                Text("Deletes all counts, pace records and typing history on this Mac. This cannot be undone.")
            }
            .alert(
                "Key Stats",
                isPresented: Binding(get: { tracker.problem != nil }, set: { if !$0 { tracker.problem = nil } })
            ) {
                Button("OK") { tracker.problem = nil }
            } message: {
                Text(tracker.problem ?? "")
            }
            .onExitCommand {
                if selection != nil {
                    selection = nil
                } else if brush != nil {
                    brush = nil
                } else if stats {
                    stats = false
                } else {
                    expanded = false
                }
            }
    }
    var rule: some View { lineColor.frame(height: 1) }
    var divider: some View { lineColor.frame(width: 1, height: 17).padding(.horizontal, 6) }
    var rail: some View {
        VStack(spacing: 7) {
            railButton("keyboard", "Keyboard", !stats && mode != .chords && measure == .presses) { show(.presses) }
            railButton("chart.bar", "Statistics", stats) { showStats() }
            railButton("command", "Shortcuts", !stats && mode == .chords) { show(.shortcuts) }
            railButton("timer", "Time held", !stats && mode != .chords && measure == .held) { show(.held) }
            railButton("repeat", "Auto-repeats", !stats && mode != .chords && measure == .repeats) {
                show(.repeats)
            }
            rule.frame(width: 25).padding(.vertical, 7)
            railButton("clock", "Time of day", !stats && graph == .hours && !expanded) {
                stats = false
                expanded = false
                graph = .hours
            }
            railButton("circle.grid.3x3", "Week pattern", !stats && graph == .week && !expanded) {
                stats = false
                expanded = false
                graph = .week
            }
            railButton("hand.raised", "Finger use", false) {
                stats = false
                expanded = false
                selection = nil
                lens = 3
            }
            Spacer()
            Menu {
                Button("30-second typing test") { testLength = TestLength(id: 30) }
                Button("60-second typing test") { testLength = TestLength(id: 60) }
                Button("Test history") { openHistory() }
            } label: {
                Image(systemName: "text.cursor").frame(width: 40, height: 36)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Typing tests")
            railButton("info.circle", "What gets counted", false) { about = true }
        }.frame(width: 65).padding(.vertical, 18).background(gray(19))
    }
    func railButton(_ icon: String, _ title: String, _ selected: Bool, _ action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .regular))
                .foregroundStyle(selected ? gray(245) : soft)
                .frame(width: 42, height: 42).background(
                    selected ? gray(38) : .clear, in: RoundedRectangle(cornerRadius: 12)
                )
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? gray(52) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(QuietButton()).accessibilityLabel(title).help(title)
    }
    func show(_ m: Metric) {
        stats = false
        expanded = false
        reset()
        graph = .activity
        if m == .shortcuts {
            mode = .chords
        } else {
            mode = .heat
            measure = m
        }
    }
    func showStats() {
        stats.toggle()
        reset()
        mode = .heat
        measure = .presses
        recalculate()
    }
    private var toolbar: some View {
        HStack(spacing: 12) {
            Text("Key Stats").font(.ply(size: 16, weight: .semibold)).tracking(-0.45)
            divider
            Drop(title: source.rawValue) {
                Button("My stats") { changeSource(.mine) }
                Button("Sample data") { changeSource(.sample) }
                if !imported.isEmpty { Button("Imported data") { changeSource(.imported) } }
                Divider()
                Button("What gets counted") { about = true }
                Button("Test history") { openHistory() }
                Button("Clear my stats…", role: .destructive) { clearing = true }
                Divider()
                Button("Quit Key Stats") { Channel.shared.send(Action.quit) }
            }.frame(minWidth: 81)
            dateTools
            divider
            Menu {
                Button("Key statistics CSV…") { export(.keys) }
                Button("Shortcuts CSV…") { export(.shortcuts) }
                Button("Key and shortcut backup (Ply JSON)…") { export(.json) }
            } label: {
                Image(systemName: "arrow.down.to.line").frame(width: 22)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Export keyboard stats")
            IconButton("arrow.up.to.line", "Open keyboard data") { openFile() }
            Spacer(minLength: 2)
            if tracker.listening {
                if source == .mine {
                    ViewThatFits(in: .horizontal) {
                        LiveRate(speed: tracker.speed).fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                Button {
                    tracker.toggleTracking()
                } label: {
                    HStack(spacing: 7) {
                        Circle().fill(gray(217)).frame(width: 6, height: 6)
                        Text("Tracking")
                        Image(systemName: "pause").font(.system(size: 11))
                    }.padding(.horizontal, 9).frame(height: 31).background(
                        gray(32), in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).help("Pause tracking on this Mac")
            } else {
                Button {
                    if needAccess { tracker.enable() } else { tracker.toggleTracking() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: needAccess ? "lock.open" : "play.fill").font(.system(size: 12))
                        Text(needAccess ? "Enable tracking" : "Resume tracking")
                    }.font(.ply(size: 13, weight: .medium)).padding(.horizontal, 13).frame(height: 33)
                        .foregroundStyle(gray(19)).background(gray(239), in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).help(
                    "Allow Input Monitoring in System Settings to count presses on this Mac")
            }
            divider
            Button {
                showStats()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: stats ? "keyboard" : "chart.bar.xaxis")
                    Text(stats ? "Keyboard" : "Statistics")
                }
                .frame(height: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).keyboardShortcut("i", modifiers: .command)
        }.lineLimit(1).font(.ply(size: 13.5)).padding(.leading, 92).padding(.trailing, 26)
            .frame(height: 63).background(gray(19))
    }
    var dateTools: some View {
        HStack(spacing: 2) {
            Button {
                from = Clock.date(start)
                to = Clock.date(end)
                picking = true
            } label: {
                HStack(spacing: 5) {
                    Text(title)
                    Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(soft)
                }
            }.buttonStyle(.plain).popover(isPresented: $picking) { datePicker }
            IconButton("chevron.left", "Previous period") { shift(-1) }.disabled(days == 0)
            IconButton("chevron.right", "Next period") { shift(1) }.disabled(days == 0 || end >= Clock.day)
            HStack(spacing: 1) {
                ForEach([1, 7, 30, 0], id: \.self) { span in
                    Button {
                        setSpan(span)
                    } label: {
                        Text([1: "Today", 7: "7D", 30: "30D", 0: "All"][span]!)
                            .font(.ply(size: 12.5)).padding(.horizontal, 10).frame(height: 27)
                            .foregroundStyle(days == span && last == nil ? gray(240) : soft)
                            .background {
                                if days == span && last == nil {
                                    RoundedRectangle(cornerRadius: 7).fill(gray(39)).matchedGeometryEffect(
                                        id: "span", in: segments)
                                }
                            }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(3).background(paper, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(lineColor)).padding(.leading, 12)
                .animation(reduced ? nil : .ply(0.26), value: days)
        }
    }
    var datePicker: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Date range").font(.headline)
            DatePicker("From", selection: $from, in: Clock.date(10957)...Date(), displayedComponents: .date)
            DatePicker("To", selection: $to, in: Clock.date(10957)...Date(), displayedComponents: .date)
            Button("Apply") {
                let d = Clock.hour(to) / 24
                setSpan(d - Clock.hour(from) / 24 + 1, until: d)
                picking = false
            }.disabled(Clock.hour(from) / 24 > Clock.hour(to) / 24).keyboardShortcut(.defaultAction)
        }.padding(20).frame(width: 250)
    }
    private func instrument(width: CGFloat) -> some View {
        let compact = width < 850
        return VStack(spacing: 0) {
            HStack(spacing: compact ? 14 : 32) {
                overview(compact)
                Spacer(minLength: 0)
                modes
            }.frame(height: 70)
            Keyboard(
                board: board, pad: pad, numeric: numbers, metric: metric, heat: report.heat,
                maximum: report.maximum,
                selected: selection, hover: $hover, tilt: mode == .relief ? 1 : 0,
                amounts: report.amounts, total: report.total.value(metric), group: group,
                pulse: source == .mine && last == nil && brush == nil ? report.pressMap : [:]
            ) { k in
                if k == -1 { numbers.toggle() } else { selection = selection == k ? nil : k }
            }.animation(reduced ? nil : .ply(0.52), value: mode).padding(.top, 18).padding(.bottom, 12).padding(
                .horizontal, -7)
            HStack(spacing: 7) {
                Drop(title: legend.rawValue) {
                    Picker("Key legends", selection: $legend) {
                        ForEach(Legend.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Keyboard", selection: $pc) {
                        Text("Mac").tag(false)
                        Text("Windows / Linux").tag(true)
                    }
                    Toggle("Number pad", isOn: $pad)
                }
                if let k = selection {
                    Button {
                        selection = nil
                    } label: {
                        HStack(spacing: 7) {
                            Text(board.description(k))
                            Image(systemName: "xmark").font(.system(size: 9))
                        }
                        .padding(.horizontal, 9).frame(height: 26).background(
                            gray(33), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
                Spacer()
                IconButton("number", "Show values on keys", active: numbers) { numbers.toggle() }
                IconButton("rectangle.grid.3x2", "Number pad", active: pad) { pad.toggle() }
                IconButton(
                    expanded ? "arrow.down.right.and.arrow.up.left" : "viewfinder", "Expand or restore keyboard",
                    active: expanded
                ) { withAnimation(reduced ? nil : .ply(0.345)) { expanded.toggle() } }
            }.frame(height: 30).font(.ply(size: 12.5)).foregroundStyle(gray(184)).lineLimit(1)
                .overlay {
                    if report.maximum > 0 && mode != .chords {
                        HStack(spacing: 8) {
                            Text("0")
                            HStack(spacing: 2) {
                                ForEach(0..<13, id: \.self) { i in
                                    RoundedRectangle(cornerRadius: 1.5).fill(
                                        gray(32 + Double(i) * (pc ? 16 : 4.4))
                                    ).frame(width: 6, height: 9)
                                }
                            }
                            Text(metric.format(report.maximum, compact: true))
                        }.font(.ply(size: 12)).foregroundStyle(soft).transition(.opacity)
                    }
                }
        }.padding(.top, 29).padding(.bottom, 17).padding(.horizontal, compact ? 26 : 41)
    }
    @ViewBuilder private func overview(_ compact: Bool) -> some View {
        let v = selectedCounts
        let n = v.value(metric)
        VStack(alignment: .leading, spacing: 3) {
            if mode != .chords {
                Drop(title: metric.rawValue) {
                    ForEach([Metric.presses, .held, .repeats], id: \.self) { m in
                        Button(m.rawValue) { measure = m }
                    }
                }.font(.ply(size: 14)).foregroundStyle(gray(201))
            } else {
                Text("Shortcuts").font(.ply(size: 14)).foregroundStyle(gray(201))
            }
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                RollingValue(value: n, metric: metric).font(.ply(size: compact ? 36 : 46, axis: 510))
                    .monospacedDigit().tracking(-0.75).foregroundStyle(gray(245)).lineLimit(1)
                    .minimumScaleFactor(0.55)
                if selection != nil {
                    Text(share(n, report.total.value(metric))).font(.ply(size: 15)).foregroundStyle(soft)
                } else if report.previous > 0 && brush == nil && days > 0 {
                    Text(String(format: "%+.1f%%", 100 * (Double(n) / Double(report.previous) - 1))).font(
                        .ply(size: 15)
                    ).foregroundStyle(soft).lineLimit(1).help("Change from the preceding period")
                }
            }
        }.offset(y: 2).frame(minWidth: 150, idealWidth: 230, maxWidth: 231, alignment: .leading)
        if metric == .shortcuts {
            if !compact { readout("Combinations", String(report.amounts.count)) }
            readout(
                "Top shortcut",
                report.amounts.max(by: { $0.value < $1.value }).map { board.description($0.key) } ?? "—")
        } else if let k = selection {
            let rank = report.amounts.values.filter { $0 > (report.amounts[k] ?? 0) }.count + 1
            if !compact { readout("Rank", n > 0 ? "#\(rank)" : "—") }
            readout("Active days", String(report.activeDays))
        } else {
            if !compact {
                if metric == .presses {
                    readout("Keys used", String(report.amounts.count))
                } else {
                    readout("Presses", Metric.presses.format(v.presses))
                }
            }
            readout("Avg. hold", v.average)
        }
    }
    func readout(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(name).font(.ply(size: 13)).foregroundStyle(soft)
            Text(value).font(.ply(size: 19.7, axis: 490)).monospacedDigit().foregroundStyle(gray(221))
                .tracking(-0.35)
        }.lineLimit(1).fixedSize().frame(minWidth: 72, alignment: .leading)
    }
    var modes: some View {
        HStack(spacing: 2) {
            ForEach(Mode.allCases, id: \.self) { item in
                Button {
                    if mode == .chords || item == .chords { reset() }
                    mode = item
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon).font(.ply(size: 15))
                        Text(item.rawValue).font(.ply(size: 12.5))
                    }.foregroundStyle(mode == item ? gray(245) : soft).padding(.horizontal, 11).frame(height: 31)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 8).fill(gray(49)).matchedGeometryEffect(
                                    id: "mode", in: segments)
                            }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.fixedSize().animation(reduced ? nil : .ply(0.28), value: mode).padding(4).background(
            gray(24), in: RoundedRectangle(cornerRadius: 11)
        ).overlay(
            RoundedRectangle(cornerRadius: 11).stroke(lineColor))
    }
    func reset() {
        group = "All"
        hover = nil
        selection = nil
        brush = nil
    }
    func updateLayout() {
        board = Board(legend, pc: pc)
        reset()
        recalculate()
    }
    func setSpan(_ span: Int, until day: Int? = nil) {
        days = span
        last = day == Clock.day ? nil : day
        brush = nil
        reload()
    }
    func shift(_ direction: Int) { setSpan(days, until: min(Clock.day, end + days * direction)) }
    func changeSource(_ new: DataSource) {
        source = new
        autoSample = false
        reset()
        last = nil
        days = new == .sample ? 7 : new == .mine ? 1 : 0
        if new == .sample { inputs = demoHours() }
        reload()
    }
    func reload(update: Bool = false) {
        do {
            if source == .imported {
                inputs = imported
            } else if source == .mine {
                let lo = days == 0 ? 0 : (start - days) * 24
                let hi = end * 24 + 23
                if update {
                    for (h, p) in try tracker.readPace(from: Clock.hour() - 1, through: hi) { pace[h] = p }
                } else {
                    pace = try tracker.readPace(from: lo, through: hi)
                }
                if update {
                    if hi < Clock.hour() - 1 { return }
                    let recent = max(lo, Clock.hour() - 1)
                    if hi >= recent {
                        for (h, row) in try tracker.read(from: recent, through: hi) { inputs[h] = row }
                    }
                } else {
                    inputs = try tracker.read(from: lo, through: hi)
                }
            }
            loadedDay = Clock.day
            recalculate()
        } catch { tracker.problem = error.localizedDescription }
    }
    func recalculate() {
        report = Report(
            inputs, board: board, start: start, end: max(start, end), metric: metric, graph: graph, key: selection,
            brush: brush)
    }
    func openHistory() {
        runs = tracker.history()
        scores = PracticeScore.history
        showHistory = true
    }
    var information: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What gets counted").font(.title2.bold())
            Text(
                "Key Stats counts physical presses across apps, separates auto-repeats and measures the time between press and release. A shortcut includes Command, Option or Control. Some system keys and secure input may be unavailable."
            )
            Text(
                "Hourly key and shortcut totals, typing pace and test summaries are saved on this Mac. No typed text, key order or app names. Hand balance is an estimate based on touch typing positions."
            )
            Text(
                "Close the window to keep tracking in the menu bar. Pause tracking from the menu bar to stop all counting."
            )
            if needAccess {
                Text(
                    "Enable Key Stats in System Settings › Privacy & Security › Input Monitoring. Quit and reopen Key Stats if macOS asks."
                )
            }
            HStack {
                if needAccess { Button("Enable tracking") { tracker.enable() } }
                Spacer()
                Button("Done") { about = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(26).frame(width: 465)
    }
    var history: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Typing history").font(.title2.bold())
                Spacer()
                Button("Done") { showHistory = false }.keyboardShortcut(.defaultAction)
            }
            if runs.isEmpty && scores.isEmpty {
                Text("Take a typing test to compare your typing speed over time.").foregroundStyle(soft)
            } else {
                ScrollView {
                    if !scores.isEmpty {
                        ForEach(scores) { score in
                            HStack {
                                Text(score.date.formatted(date: .abbreviated, time: .shortened))
                                Spacer()
                                Text("\(score.seconds)s test")
                                Spacer()
                                Text("\(score.wpm) WPM")
                                Spacer()
                                Text("\(score.accuracy)% accuracy")
                            }.monospacedDigit().padding(.vertical, 4)
                        }
                        Divider()
                    }
                    if !runs.isEmpty {
                        Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 14) {
                            GridRow {
                                Text("Session")
                                Text("Time")
                                Text("Presses")
                                Text("Peak / s")
                                Text("Keys / min")
                            }.foregroundStyle(soft)
                            ForEach(runs) { run in
                                GridRow {
                                    Text(run.date.formatted(date: .abbreviated, time: .shortened))
                                    Text(duration(Int(run.seconds * 1000)))
                                    Text("\(run.count)")
                                    Text("\(run.peak)")
                                    Text("\(run.rate)")
                                }
                            }
                        }.monospacedDigit()
                    }
                }.frame(height: 270)
            }
        }.padding(26).frame(width: 620)
    }
    func export(_ type: ExportType) {
        do {
            let data =
                try type == .json
                ? Backup.json(source == .mine ? tracker.read() : inputs)
                : Backup.csv(report.bucket, shortcuts: type == .shortcuts, board: board)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Key Stats - " + type.rawValue
            if panel.runModal() == .OK, let url = panel.url { try data.write(to: url, options: .atomic) }
        } catch { tracker.problem = error.localizedDescription }
    }
    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .commaSeparatedText, .tabSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            imported = try Backup.open(url)
            changeSource(.imported)
        } catch { tracker.problem = error.localizedDescription }
    }
}
