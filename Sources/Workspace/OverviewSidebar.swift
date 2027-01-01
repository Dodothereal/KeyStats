import AppKit
import SwiftUI

/// The MacBook stays in place. Only the inspector changes as the user
/// explores keys, the glass or the controls assigned to its four edges.
enum OverviewSection { case summary, keys, zones, edges, settings }
enum OverviewAction {
    case overview, keyboard, trackpad, settings, statistics, shortcuts, typing, about, updates
    case inspectEdge(EdgeSide), toggleEdge(EdgeSide), pauseEdges, practice
    case tracking, numbers, marks, contours, grid, rescan, access, sample, today
}

struct OverviewPreferences: Equatable {
    var listening = false
    var paused = false
    var numbers = false
    var marks = true
    var contours = false
    var grid = false
    var device = ""
    var connected = false
    var sessionActive = false
    var personal = false
    var today = false
    var edgeBuild = false
    var controls: EdgeOptions?
    var standby: String?
    var trusted = false
}

@MainActor
final class OverviewValues: ObservableObject {
    @Published var preferences = OverviewPreferences()
    @Published var zones = Array(repeating: 0, count: 9)
    @Published var probe: Int?
    var action: ((OverviewAction) -> Void)?
    var select: ((PadRegion) -> Void)?
    var highlight: ((PadRegion?) -> Void)?
    var previewEdge: ((EdgeSide?) -> Void)?
}

private extension Color {
    static func graphite(_ level: Double) -> Color { Color(nsColor: PlyArt.grayNS(level)) }
}

private extension Font {
    static func overview(_ size: CGFloat, _ weight: Int = 440) -> Font {
        Font(PlyArt.nsFont(size: size, axis: weight))
    }
}

private struct OverviewPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.62 : 1)
            .scaleEffect(configuration.isPressed && !dashboardReduceMotion ? 0.98 : 1)
            .animation(dashboardReduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Keep each switch its own VoiceOver and keyboard target, independent of
/// the row that opens the corresponding settings.
private struct OverviewSwitch: View {
    let title: String
    let enabled: Bool
    let change: () -> Void
    var body: some View {
        Button(action: change) {
            ZStack(alignment: .leading) {
                Capsule().fill(Color.graphite(enabled ? 232 : 57))
                Circle().fill(Color.graphite(enabled ? 26 : 176))
                    .frame(width: 14, height: 14).offset(x: enabled ? 16 : 3)
            }
            .frame(width: 33, height: 20)
            .animation(dashboardReduceMotion ? nil : .timingCurve(0.2, 0.76, 0.21, 1.06, duration: 0.235), value: enabled)
            .frame(width: 36, height: 32, alignment: .trailing).contentShape(Rectangle())
        }
        .buttonStyle(OverviewPress())
        .accessibilityLabel(title).accessibilityValue(enabled ? "On" : "Off")
        .accessibilityAddTraits(enabled ? [.isSelected] : [])
    }
}

private struct EmptyKeyboard: View {
    @ObservedObject var model: OverviewValues
    private var state: OverviewPreferences { model.preferences }
    private var prompt: (String, String, OverviewAction?) {
        if state.sessionActive { return ("Waiting for a key press", "Type to start filling the heatmap.", nil) }
        if !state.personal { return ("No key presses", "Choose another date to see activity.", nil) }
        if state.paused { return ("Tracking is paused", "Resume tracking", .tracking) }
        if !state.listening { return ("Input Monitoring needed", "Enable tracking", .tracking) }
        if !state.today { return ("No key presses in this period", "Show today", .today) }
        return ("No keys pressed yet", "Explore sample data", .sample)
    }

    var body: some View {
        let content = prompt
        VStack(spacing: 10) {
            HStack(spacing: 5) {
                ForEach(["option", "command", "return"], id: \.self) { symbol in
                    Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.graphite(symbol == "command" ? 236 : 159))
                        .frame(width: 39, height: 39)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(colors: [.graphite(61), .graphite(39)], startPoint: .top, endPoint: .bottom)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.graphite(72), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.65), radius: 1.5, y: 3)
                        .offset(y: symbol == "command" ? -5 : 0)
                }
            }.accessibilityHidden(true).padding(.bottom, 6)
            Text(content.0).font(.overview(14, 530)).foregroundStyle(Color.graphite(227))
            if let action = content.2 {
                Button { model.action?(action) } label: {
                    HStack(spacing: 6) {
                        Text(content.1)
                        Image(systemName: "chevron.right").font(.system(size: 9))
                    }
                    .padding(.horizontal, 12).frame(height: 29)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.graphite(37)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(OverviewPress()).foregroundStyle(Color.graphite(219))
            } else { Text(content.1).foregroundStyle(Color.graphite(166)) }
        }.font(.overview(12.5)).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ZoneCell: View {
    var density: Double
    var highlighted: Bool
    var muted: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Color.graphite(34 + 48 * density))
            .overlay {
                Canvas { ctx, size in
                    guard density > 0 else { return }
                    let step = min(size.width / 7, size.height / 4)
                    let d = step * (0.25 + 0.37 * density)
                    var path = Path()
                    for y in 0..<4 {
                        for x in 0..<7 {
                            let point = CGPoint(x: size.width / 2 + CGFloat(x - 3) * step,
                                                y: size.height / 2 + (CGFloat(y) - 1.5) * step)
                            path.addEllipse(in: CGRect(x: point.x - d/2, y: point.y - d/2, width: d, height: d))
                        }
                    }
                    ctx.fill(path, with: .color(.graphite(63 + 192 * density)))
                }.allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.white.opacity(highlighted ? 1 : 0.08), lineWidth: highlighted ? 1.5 : 0.7)
            }
            .opacity(muted ? 0.45 : 1)
            .contentShape(Rectangle())
    }
}

private struct OverviewZones: View {
    @ObservedObject var model: OverviewValues
    @State private var hovered: Int?
    private var active: Int? { hovered ?? model.probe }

    private func track(_ index: Int, _ over: Bool) {
        if !over && hovered != index { return }
        hovered = over ? index : nil
        model.highlight?(over ? .zone(index) : nil)
    }

    var body: some View {
        let counts = model.zones
        let peak = Double(max(1, counts.max() ?? 1))
        let total = counts.reduce(0, +)
        let order = counts.indices.filter { counts[$0] > 0 }.sorted { (counts[$0], -$0) > (counts[$1], -$1) }
        GeometryReader { geo in
            let mapWidth = min(geo.size.width * 0.43, geo.size.height * 1.5)
            HStack(spacing: min(25, geo.size.width * 0.065)) {
                VStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: 3) {
                            ForEach(0..<3, id: \.self) { column in
                                let i = row * 3 + column
                                let density = sqrt(Double(counts[i]) / peak)
                                Button { model.select?(.zone(i)) } label: {
                                    ZoneCell(density: density, highlighted: active == i, muted: active != nil && active != i)
                                }
                                .accessibilityLabel(PadSummary.zones[i])
                                .accessibilityValue(formatGroupedInt(counts[i]) + " gestures")
                                .onHover { track(i, $0) }
                                .help(PadSummary.zones[i] + " · " + formatGroupedInt(counts[i]))
                            }
                        }
                    }
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 11).fill(Color.graphite(19)))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(
                    LinearGradient(colors: [.graphite(86), .graphite(43), .graphite(58)], startPoint: .top, endPoint: .bottom)))
                .frame(width: mapWidth, height: mapWidth / 1.5)
                if total == 0 {
                    Text(model.preferences.today ? "Click or swipe to see your most used zones." : "No gestures in this period")
                        .font(.overview(12.5)).lineSpacing(3).foregroundStyle(Color.graphite(164))
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(order.prefix(3)), id: \.self) { i in
                            Button { model.select?(.zone(i)) } label: {
                                HStack(spacing: 6) {
                                    Text(PadSummary.zones[i]).lineLimit(1).minimumScaleFactor(0.88)
                                    Spacer(minLength: 0)
                                    Text(share(counts[i], total)).monospacedDigit().foregroundStyle(Color.graphite(185))
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .foregroundStyle(Color.graphite(active == i ? 255 : 220))
                                .contentShape(Rectangle())
                            }
                            .onHover { track(i, $0) }
                        }
                    }.frame(height: min(102, geo.size.height))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .font(.overview(geo.size.width < 305 ? 12 : 13)).buttonStyle(OverviewPress())
            .animation(dashboardReduceMotion ? nil : .easeOut(duration: 0.16), value: active)
            .animation(dashboardReduceMotion ? nil : .timingCurve(0.23, 0.63, 0.26, 1, duration: 0.32), value: counts)
        }
        .onDisappear { hovered = nil }
    }
}

private struct OverviewEdges: View {
    @ObservedObject var model: OverviewValues
    @State private var hover: EdgeSide?

    var body: some View {
        let state = model.preferences
        let options = state.controls ?? EdgeOptions()
        VStack(spacing: 0) {
            ForEach(EdgeSide.allCases, id: \.self) { edge in
                let name = options.name(for: edge)
                HStack(spacing: 10) {
                    Button { model.action?(.inspectEdge(edge)) } label: {
                        HStack(spacing: 11) {
                            Image(systemName: edge.symbol(options))
                                .font(.system(size: 15.5, weight: .regular))
                                .frame(width: 21)
                                .foregroundStyle(Color.graphite(200))
                            Text(name).font(.overview(13.5, 470))
                            Spacer(minLength: 3)
                            Text(edge.title).font(.overview(12.5)).foregroundStyle(Color.graphite(166))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(OverviewPress())
                    .accessibilityLabel("Edit " + name + " on the " + edge.title.lowercased() + " edge")
                    OverviewSwitch(title: name + " on " + edge.title.lowercased() + " edge", enabled: options[edge.toggle]) {
                        model.action?(.toggleEdge(edge))
                    }
                }
                .padding(.horizontal, 9)
                .frame(maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.graphite(hover == edge ? 33 : 21)))
                .contentShape(Rectangle())
                .onHover { over in
                    guard over || hover == edge else { return }
                    hover = over ? edge : nil
                    model.previewEdge?(hover)
                }
                .padding(.horizontal, -9)
            }
        }
        .foregroundStyle(Color.graphite(232))
        .disabled(state.controls == nil)
        .opacity(state.controls == nil ? 0.45 : 1)
        .animation(dashboardReduceMotion ? nil : .easeOut(duration: 0.145), value: hover)
        .onDisappear { hover = nil }
    }
}

private struct OverviewSettings: View {
    @ObservedObject var model: OverviewValues
    @State private var hovered: String?
    private var p: OverviewPreferences { model.preferences }

    private func header(_ text: String) -> some View {
        Text(text).font(.overview(15, 575)).tracking(-0.3)
            .foregroundStyle(Color.graphite(240)).padding(.top, 21).padding(.bottom, 8)
    }
    private func item(_ title: String, _ symbol: String, _ action: OverviewAction,
                      on: Bool? = nil, detail: String? = nil) -> some View {
        Button { model.action?(action) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 15)).frame(width: 21)
                    .foregroundStyle(Color.graphite(188))
                Text(title)
                Spacer(minLength: 2)
                if let detail { Text(detail).font(.overview(12)).foregroundStyle(Color.graphite(166)) }
                if let on {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(Color.graphite(on ? 230 : 111)).font(.system(size: 17))
                } else {
                    Image(systemName: "chevron.right").foregroundStyle(Color.graphite(139)).font(.system(size: 10.5))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .padding(.horizontal, 9)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.graphite(hovered == title ? 34 : 21)))
            .contentShape(Rectangle())
        }
        .buttonStyle(OverviewPress())
        .padding(.horizontal, -9)
        .accessibilityAddTraits(on == true ? [.isSelected] : [])
        .onHover { over in
            if over || hovered == title { hovered = over ? title : nil }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header("Tracking")
                item(p.paused ? "Resume tracking" : p.listening ? "Pause tracking" : "Enable tracking",
                     p.paused || !p.listening ? "play" : "pause", .tracking)
                item("Rescan devices", "arrow.clockwise", .rescan,
                     detail: p.connected ? "Connected" : "No trackpad")
                if p.edgeBuild {
                    item("Edge controls", "slider.horizontal.3", .inspectEdge(.left),
                         detail: p.standby != nil ? "Standby" : p.controls?[.enabled] == true ? "On" : "Off")
                    if !p.trusted { item("Allow Accessibility", "hand.raised", .access) }
                }
                Divider().padding(.top, 12)
                header("MacBook view")
                item("Numbers on keys", "number", .numbers, on: p.numbers)
                item("Gesture marks", "hand.draw", .marks, on: p.marks)
                item("Density contours", "circle.righthalf.filled", .contours, on: p.contours)
                item("Trackpad zones", "square.grid.3x3", .grid, on: p.grid)
                Divider().padding(.top, 12)
                header("Key Stats")
                item("What gets counted", "info.circle", .about)
                item("Check for updates", "arrow.down.circle", .updates)
            }
            .padding(.horizontal, 23).padding(.bottom, 18)
        }
        .scrollBounceBehavior(.basedOnSize)
        .font(.overview(13.5))
        .foregroundStyle(Color.graphite(225))
        .background(Color.graphite(21))
        .environment(\.colorScheme, .dark)
    }
}

final class OverviewSidebar: DashboardSurface {
    private let seam = DashboardSurface(41)
    private let keyLine = DashboardSurface(41)
    private let zoneLine = DashboardSurface(41)
    private let topKeys = OverviewSidebar.heading("Top keys")
    private let topZones = OverviewSidebar.heading("Top zones")
    private let edgeTitle = OverviewSidebar.heading("Edge controls")
    private let keyboard = OverviewSidebar.link("Keyboard", .keyboard)
    private let trackpad = OverviewSidebar.link("Trackpad", .trackpad)
    private let edit = OverviewSidebar.link("Customize", .adjust)
    private let empty: NSHostingView<EmptyKeyboard>
    private let title = OverviewSidebar.heading("")
    private let back = PlyClickButton.label("Overview", size: 13, gray: 221, surface: 21)
    private let master = PlyClickButton.action("Pause", .pause, surface: 21)
    private let practice = OverviewSidebar.link("Practice", nil)
    private let notice = PlyClickButton.label("", size: 12.5, gray: 178, surface: 21)
    private let tabs = WorkspaceSegments(EdgePage.allCases.map { ($0.rawValue, nil) }, compact: true,
                                         uniform: true, background: 17, selected: 42)
    private let main = DashboardSurface(21)
    let ranking = RankingListNSView()
    let values = OverviewValues()
    let edgeModel = EdgeInspectorModel()
    private let zones: NSHostingView<OverviewZones>
    private var edges: NSHostingView<OverviewEdges>?
    private var settings: NSHostingView<OverviewSettings>?
    private var editor: NSHostingView<EdgeInspector>?
    private let header = DashboardSurface(21)
    private(set) var section = OverviewSection.summary
    private var initial = true

    private static func heading(_ name: String) -> PlyClickButton {
        let b = PlyClickButton.label(name, size: 15.5, gray: 238, surface: 21, weight: .semibold)
        b.tracking = -0.35
        return b
    }
    private static func link(_ title: String, _ icon: PlyIcons.Glyph?) -> PlyClickButton {
        let b = PlyClickButton.label(title, size: 12.5, gray: 186, surface: 21, weight: .medium, alignment: .center)
        b.glyph = icon
        b.trailingGlyph = .chevronRight
        b.horizontalPadding = 7
        b.hoverBgGray = 35
        b.iconSize = 15
        return b
    }

    override init(_ gray: Double = 21) {
        zones = NSHostingView(rootView: OverviewZones(model: values))
        empty = NSHostingView(rootView: EmptyKeyboard(model: values))
        super.init(gray)
        zones.sizingOptions = []
        empty.sizingOptions = []
        back.glyph = .chevronLeft
        back.hoverBgGray = 34
        back.horizontalPadding = 6
        back.iconSize = 13
        install(main, header, seam)
        main.install(keyLine, zoneLine, topKeys, topZones, edgeTitle, keyboard, trackpad, edit, ranking, empty, zones)
        header.install(back, title, master, tabs, practice, notice)
        keyboard.setAccessibilityLabel("Keyboard Stats")
        trackpad.setAccessibilityLabel("Trackpad Stats")
        keyboard.onClick = { [weak self] in self?.values.action?(.keyboard) }
        trackpad.onClick = { [weak self] in self?.values.action?(.trackpad) }
        edit.onClick = { [weak self] in self?.values.action?(.inspectEdge(.left)) }
        back.onClick = { [weak self] in self?.values.action?(.overview) }
        master.onClick = { [weak self] in self?.values.action?(.pauseEdges) }
        practice.onClick = { [weak self] in self?.values.action?(.practice) }
        tabs.choose = { [weak self] index in
            guard let self else { return }
            self.tabs.selected = index
            self.edgeModel.page = EdgePage.allCases[index]
            self.edgeModel.changed?()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func syncKeys(feed: LiveFeed, board: Board, hover: Int?) {
        ranking.configure(liveFeed: feed, metric: .presses, board: board, group: "All",
                          query: "", sortByName: false, descending: true, hover: hover, selection: nil)
        empty.isHidden = !feed.currentReport.amounts.isEmpty
    }

    func update(_ preferences: OverviewPreferences) {
        guard initial || values.preferences != preferences else { return }
        initial = false
        values.preferences = preferences
        keyboard.isEnabled = !preferences.sessionActive
        trackpad.isEnabled = !preferences.sessionActive
        practice.isEnabled = !preferences.sessionActive
        if preferences.edgeBuild, edges == nil {
            let view = NSHostingView(rootView: OverviewEdges(model: values))
            view.sizingOptions = []
            main.addSubview(view)
            edges = view
        }
        let on = preferences.controls?[.enabled] ?? false
        let standby = preferences.standby
        edgeTitle.title = !on && preferences.controls != nil ? "Edges paused" : standby != nil ? "Edges on standby" : "Edge controls"
        edit.title = on || preferences.controls == nil ? "Customize" : "Resume"
        edit.isEnabled = preferences.controls != nil
        edit.onClick = { [weak self] in self?.values.action?(on ? .inspectEdge(.left) : .pauseEdges) }
        master.title = on ? "Pause" : "Resume"
        master.glyph = on ? .pause : .play
        master.isEnabled = preferences.controls != nil
        notice.title = standby != nil ? "On standby" : on ? "Edge controls" : "Controls paused"
        arrange()
    }

    func show(_ next: OverviewSection) {
        section = next
        main.isHidden = next != .summary
        header.isHidden = next == .summary
        if next == .settings {
            let view = settings ?? NSHostingView(rootView: OverviewSettings(model: values))
            view.sizingOptions = []
            settings = view
            if view.superview == nil { addSubview(view) }
        } else {
            settings?.removeFromSuperview()
            settings = nil
        }
        if next == .edges {
            let view = editor ?? NSHostingView(rootView: EdgeInspector(model: edgeModel))
            view.sizingOptions = []
            editor = view
            if view.superview == nil { addSubview(view) }
            tabs.selected = EdgePage.allCases.firstIndex(of: edgeModel.page) ?? 0
        } else {
            editor?.removeFromSuperview()
            editor = nil
        }
        title.title = next == .settings ? "Settings" : next == .keys ? "Keyboard" : "Trackpad"
        arrange()
    }

    override func setFrameSize(_ size: NSSize) {
        guard size != bounds.size else { return }
        super.setFrameSize(size)
        arrange()
    }

    func arrange() {
        let w = bounds.width, h = bounds.height
        guard w > 210, h > 200 else { return }
        let m = floor(max(20, min(32, w * 0.066)))
        let inner = w - 2 * m
        seam.frame = CGRect(x: 0, y: 0, width: 1, height: h)
        if section != .summary {
            let editing = section == .edges
            header.frame = CGRect(x: 1, y: 0, width: w - 1, height: editing ? 137 : 62)
            back.frame = CGRect(x: m - 9, y: 16, width: back.preferredWidth() + 2, height: 30)
            let titleWidth = title.preferredWidth() + 2
            title.isHidden = editing
            title.frame = CGRect(x: w - m - titleWidth, y: 15, width: titleWidth, height: 32)
            for view in [tabs, master, notice, practice] as [NSView] { view.isHidden = !editing }
            let start: CGFloat = editing ? 130 : 59
            if editing {
                edgeModel.compact = h < 850
                let mw = master.preferredWidth() + 2
                master.frame = CGRect(x: w - m - mw, y: 15, width: mw, height: 31)
                notice.frame = CGRect(x: m, y: 53, width: inner - 115, height: 24)
                let pw = practice.preferredWidth() + 2
                practice.frame = CGRect(x: w - m - pw + 6, y: 51, width: pw, height: 28)
                tabs.frame = CGRect(x: m - 3, y: 86, width: inner + 6, height: 35)
            }
            let frame = CGRect(x: 1, y: start, width: w - 1, height: h - start)
            settings?.frame = frame
            editor?.frame = frame
            return
        }
        main.frame = CGRect(x: 1, y: 0, width: w - 1, height: h)
        let controls = values.preferences.edgeBuild
        let zoneHeight = floor(clamp(h * (controls ? 0.235 : 0.31), 157, 223))
        let edgeHeight = controls ? floor(clamp(h * 0.305, 214, 287)) : 0
        let count = max(2, Int((h - zoneHeight - edgeHeight - 69) / 43))
        let keyEnd = max(175, CGFloat(count) * 43 + 69)
        let zoneEnd = controls ? floor((h - edgeHeight + keyEnd + zoneHeight) / 2) : h
        func row(_ heading: PlyClickButton, _ button: PlyClickButton, y: CGFloat) {
            let width = button.preferredWidth() + 1
            heading.frame = CGRect(x: m, y: y, width: inner - width, height: 32)
            button.frame = CGRect(x: w - m - width + 5, y: y, width: width, height: 32)
        }
        row(topKeys, keyboard, y: 17)
        ranking.frame = CGRect(x: m, y: 53, width: inner, height: CGFloat(count) * 43)
        empty.frame = ranking.frame
        keyLine.frame = CGRect(x: m, y: keyEnd, width: inner, height: 1)
        row(topZones, trackpad, y: keyEnd + 14)
        zones.frame = CGRect(x: m, y: keyEnd + 51, width: inner, height: max(75, zoneEnd - keyEnd - 73))
        zoneLine.isHidden = !controls
        edgeTitle.isHidden = !controls
        edit.isHidden = !controls
        edges?.isHidden = !controls
        if controls {
            zoneLine.frame = CGRect(x: m, y: zoneEnd, width: inner, height: 1)
            row(edgeTitle, edit, y: zoneEnd + 14)
            edges?.frame = CGRect(x: m, y: zoneEnd + 49, width: inner, height: h - zoneEnd - 66)
        }
    }

    private func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(high, max(low, value))
    }
}
