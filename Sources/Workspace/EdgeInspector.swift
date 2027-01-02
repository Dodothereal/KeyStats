import SwiftUI

enum EdgePage: String, CaseIterable {
    case edges = "Edges", corners = "Corners", windows = "Windows", options = "Options"
    var heading: String {
        switch self {
        case .edges: "Slide controls"
        case .corners: "Double taps"
        case .windows: "Window gestures"
        case .options: "Gesture settings"
        }
    }
}

extension EdgeSide {
    func symbol(_ options: EdgeOptions) -> String {
        switch self {
        case .top: "light.max"
        case .bottom: "playpause"
        default: (self == .left) != options[.swap] ? "sun.max" : "speaker.wave.2"
        }
    }
}

extension EdgeAction {
    var symbol: String {
        switch self {
        case .none: "plus"
        case .mute: "speaker.slash"
        case .microphone: "mic.slash"
        case .playPause: "playpause"
        case .next: "forward.end"
        case .missionControl: "rectangle.3.group"
        case .appWindows: "macwindow.on.rectangle"
        case .desktop: "display"
        case .spotlight: "magnifyingglass"
        case .screenshot: "camera.viewfinder"
        case .lock: "lock"
        case .sleep: "moon"
        }
    }
}

/// Kept separate from high-rate touch and level feedback. SwiftUI receives
/// edits and permission changes only while the inspector is on screen.
@MainActor
final class EdgeInspectorModel: ObservableObject {
    @Published var options = EdgeOptions()
    @Published var page = EdgePage.edges
    @Published var selected = EdgeSide.left
    @Published var corner = 1
    @Published var trusted = false
    @Published var conflicts = 0
    @Published var dockDemo = false
    @Published var compact = false
    var emit: ((UInt8) -> Void)?
    var changed: (() -> Void)?

    func reconcile(_ state: EdgeStatus) {
        if state.options != options { options = state.options }
        if state.trusted != trusted { trusted = state.trusted }
        if state.conflicts != conflicts { conflicts = state.conflicts }
    }
    func apply(_ setting: EdgeSetting) {
        var next = options
        next.apply(setting)
        guard next != options else { return }
        options = next
        emit?(setting.byte)
        changed?()
    }
    func choose(_ side: EdgeSide) { selected = side; changed?() }
    func chooseCorner(_ i: Int) { corner = i; changed?() }
    func send(_ command: PadCommand) { emit?(command.rawValue) }
}

private extension Color {
    static func plyTone(_ value: Double) -> Color { Color(nsColor: PlyArt.grayNS(value)) }
}
private extension Font {
    static func studio(_ size: CGFloat, _ weight: Int = 440) -> Font {
        Font(PlyArt.nsFont(size: size, axis: weight))
    }
}
private struct EdgeButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.63 : 1)
            .scaleEffect(configuration.isPressed && !reduce ? 0.975 : 1)
            .animation(reduce ? nil : .easeOut(duration: 0.115), value: configuration.isPressed)
            .handCursor()
    }
}

private struct EdgeToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeBody(configuration: Configuration) -> some View {
        Button(action: { configuration.isOn.toggle() }) {
            HStack(spacing: 8) {
                configuration.label
                Spacer(minLength: 0)
                Capsule()
                    .fill(Color.plyTone(configuration.isOn ? 230 : 56))
                    .overlay(alignment: .leading) {
                        Circle().fill(Color.plyTone(configuration.isOn ? 26 : 176))
                            .frame(width: 14, height: 14).offset(x: configuration.isOn ? 16 : 3)
                    }
                    .frame(width: 33, height: 20)
                    .animation(reduce ? nil : .timingCurve(0.18, 0.77, 0.2, 1.08, duration: 0.22),
                               value: configuration.isOn)
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(EdgeButtonStyle())
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(configuration.isOn ? [.isSelected] : [])
    }
}

private struct EdgeSlider: View {
    let title: String
    let label: String
    let range: ClosedRange<Int>
    let value: Int
    let change: (Int) -> Void
    @State private var active = false
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text(label).monospacedDigit().foregroundStyle(Color.plyTone(191))
            }
            GeometryReader { geo in
                let width = max(1, geo.size.width - 14)
                let offset = width * CGFloat(value - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.plyTone(54)).frame(height: 4)
                    Capsule().fill(Color.plyTone(196)).frame(width: offset + 7, height: 4)
                    Circle().fill(Color.plyTone(245)).frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.38), radius: 2, y: 1)
                        .scaleEffect((active || hover) && !reduce ? 1.14 : 1)
                        .offset(x: offset)
                }
                .frame(maxHeight: .infinity)
                .animation(reduce ? nil : .easeOut(duration: 0.12), value: active || hover)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .handCursor()
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    active = true
                    let fraction = unit((drag.location.x - 7) / width)
                    change(range.lowerBound + Int((fraction * Double(range.upperBound - range.lowerBound)).rounded()))
                }.onEnded { _ in active = false })
            }.frame(height: 22)
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            change(min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? 1 : -1))))
        }
    }
}

private struct EdgeSegments: View {
    let names: [String]
    let selected: Int
    let choose: (Int) -> Void
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        HStack(spacing: 2) {
            ForEach(names.indices, id: \.self) { i in
                Button(action: { choose(i) }) {
                    Text(names[i]).font(.studio(12, selected == i ? 530 : 440))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(Color.plyTone(selected == i ? 244 : 165))
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background {
                            if selected == i {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.plyTone(47))
                                    .matchedGeometryEffect(id: "selection", in: selection)
                            }
                        }.contentShape(Rectangle())
                }.buttonStyle(EdgeButtonStyle())
                    .accessibilityAddTraits(selected == i ? [.isSelected] : [])
            }
        }
        .padding(3).background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.plyTone(17)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.plyTone(41)))
        .animation(reduce ? nil : .timingCurve(0.31, 0, 0.33, 1, duration: 0.26), value: selected)
    }
}

struct EdgeInspector: View {
    @ObservedObject var model: EdgeInspectorModel
    @Environment(\.accessibilityReduceMotion) var reduce
    @Namespace private var marking
    @State private var hovered: Int?
    @State private var confirming = false
    private var options: EdgeOptions { model.options }
    private var line: some View { Color.plyTone(41).frame(height: 1) }

    var body: some View {
        GeometryReader { size in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.page.heading).font(.studio(16, 580)).tracking(-0.4)
                        .foregroundStyle(Color.plyTone(239))
                        .padding(.bottom, model.compact ? 11 : 18)
                    Group {
                        switch model.page {
                        case .edges: edges
                        case .corners: corners
                        case .windows: windows
                        case .options: settings
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, min(32, max(21, size.size.width * 0.075)))
                .padding(.top, model.compact ? 20 : 30)
                .padding(.bottom, model.compact ? 18 : 26)
                .id(model.page)
                .transition(reduce ? .identity : .opacity.combined(with: .offset(y: 8)))
            }
            .scrollBounceBehavior(.basedOnSize)
            .animation(reduce ? nil : .timingCurve(0.31, 0, 0.33, 1, duration: 0.28), value: model.page)
        }
        .font(.studio(13.5)).foregroundStyle(Color.plyTone(224))
        .toggleStyle(EdgeToggleStyle())
        .background(Color.plyTone(21))
        .environment(\.colorScheme, .dark)
        .transaction { if dashboardReduceMotion { $0.disablesAnimations = true } }
    }

    private func binding(_ key: EdgeToggle) -> Binding<Bool> {
        Binding(get: { model.options[key] }, set: { value in
            if model.options[key] != value { model.apply(.toggle(key)) }
        })
    }

    private func toggle(_ key: EdgeToggle, _ title: String) -> some View {
        Toggle(title, isOn: binding(key)).frame(minHeight: 42)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.studio(12.5)).lineSpacing(3).foregroundStyle(Color.plyTone(161))
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 9)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.studio(14, 555)).foregroundStyle(Color.plyTone(236))
            .padding(.top, 23).padding(.bottom, 8)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 16, weight: .regular))
            .frame(width: 24).foregroundStyle(Color.plyTone(219))
    }

    private func action(_ title: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.studio(12.5, 510)).padding(.horizontal, 12).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.plyTone(36)))
                .contentShape(Rectangle())
        }.buttonStyle(EdgeButtonStyle())
    }

    @ViewBuilder private func active(_ selected: Bool, index: Int) -> some View {
        if selected {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.plyTone(37))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.plyTone(49)))
                .matchedGeometryEffect(id: "row", in: marking)
                .padding(.horizontal, -10)
        } else if hovered == index {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.plyTone(29)).padding(.horizontal, -10)
        }
    }

    private var rowsAnimation: Animation? {
        reduce ? nil : .timingCurve(0.24, 0.02, 0.22, 1, duration: 0.275)
    }

    private var edges: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(EdgeSide.allCases, id: \.self) { edge in
                HStack(spacing: 0) {
                    Button(action: { model.choose(edge) }) {
                        HStack(spacing: 12) {
                            icon(edge.symbol(options))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(options.name(for: edge)).font(.studio(14, 505))
                                Text(edge.title + " edge").font(.studio(12)).foregroundStyle(Color.plyTone(158))
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, minHeight: model.compact ? 46 : 56, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(EdgeButtonStyle())
                        .accessibilityAddTraits(model.selected == edge ? [.isSelected] : [])
                    Toggle("", isOn: Binding(get: { model.options[edge.toggle] }, set: { value in
                        if model.options[edge.toggle] != value {
                            model.apply(.toggle(edge.toggle))
                            if value { model.choose(edge) }
                        }
                    })).labelsHidden().frame(width: 36)
                        .accessibilityLabel("Enable " + options.name(for: edge))
                }
                .frame(height: model.compact ? 49 : 59)
                .background { active(model.selected == edge, index: edge.rawValue) }
                .onHover { hovered = $0 ? edge.rawValue : nil }
            }
            .animation(rowsAnimation, value: model.selected)
            toggle(.swap, "Swap brightness and volume").padding(.top, 8)
            line
            if model.selected == .bottom {
                heading("Playback")
                toggle(.seek, "Seek on lift")
                toggle(.reverse, "Reverse direction")
                toggle(.doubleTap, "Double-tap to play or pause")
                HStack(spacing: 8) {
                    action("Connect Music") { model.send(.connectMusic) }
                    action("Connect Spotify") { model.send(.connectSpotify) }
                }.padding(.top, 7)
                note("Connect Music or Spotify for direct seeking, or allow Accessibility for browser video.")
            } else {
                heading("Response")
                EdgeSlider(title: "Edge width", label: "\(options.width)%", range: 3...15,
                           value: options.width) { model.apply(.width($0)) }
                EdgeSlider(title: "Sensitivity", label: String(format: "%.3g×", Double(options.sensitivity) / 4),
                           range: 2...12, value: options.sensitivity) { model.apply(.sensitivity($0)) }
                Text("Haptic feedback").padding(.top, 9).padding(.bottom, 11)
                EdgeSegments(names: ["Off", "Light", "Medium", "Strong"], selected: options.haptic) {
                    model.apply(.haptic($0))
                }
            }
            if !model.trusted {
                line.padding(.top, model.compact ? 14 : 22)
                if model.compact {
                    HStack {
                        Text("Windows and shortcuts").foregroundStyle(Color.plyTone(168)).font(.studio(12.5))
                        Spacer()
                        action("Allow Accessibility") { model.send(.requestAccess) }
                    }.padding(.top, 13)
                } else { permission }
            }
        }
    }

    private var corners: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<4, id: \.self) { i in
                let label = ["Top left", "Top right", "Bottom left", "Bottom right"][i]
                let value = options.corners[i]
                HStack(spacing: 0) {
                    Button(action: { model.chooseCorner(i) }) {
                        HStack(spacing: 11) {
                            icon(value.symbol)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(label).font(.studio(12)).foregroundStyle(Color.plyTone(160))
                                Text(value.title).font(.studio(14, 500))
                            }
                            Spacer(minLength: 4)
                        }.frame(minHeight: 58).contentShape(Rectangle())
                    }.buttonStyle(EdgeButtonStyle())
                    Menu {
                        ForEach(EdgeAction.allCases, id: \.self) { item in
                            Button { model.chooseCorner(i); model.apply(.corner(i, item)) } label: {
                                Label(item.title, systemImage: value == item ? "checkmark" : item.symbol)
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down").frame(width: 34, height: 33)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).handCursor().fixedSize()
                        .accessibilityLabel("Assign " + label.lowercased())
                }
                .frame(height: 64)
                .background { active(i == model.corner, index: i) }
                .onHover { hovered = $0 ? i : nil }
            }.animation(rowsAnimation, value: model.corner)
            line.padding(.top, 17)
            heading("Corner action")
            Menu {
                ForEach(EdgeAction.allCases, id: \.self) { item in
                    Button { model.apply(.corner(model.corner, item)) } label: {
                        Label(item.title, systemImage: item.symbol)
                    }
                }
            } label: {
                HStack {
                    icon(options.corners[model.corner].symbol)
                    Text(options.corners[model.corner].title)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11))
                }
                .padding(.horizontal, 12).frame(height: 39)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.plyTone(34)))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).handCursor()
            note("Double-tap a corner to use its action. A normal click still works anywhere on the glass.")
            if !model.trusted { permission }
        }
    }

    private var windows: some View {
        VStack(alignment: .leading, spacing: 0) {
            EdgeSegments(names: ["Window", "Dock"], selected: model.dockDemo ? 1 : 0) {
                model.dockDemo = $0 == 1
                model.changed?()
            }.padding(.bottom, 12)
            toggle(.windows, "Arrange windows")
            line
            toggle(.dock, "Control Dock windows")
            line
            toggle(.dividers, "Drag shared dividers")
            if !model.trusted { permission }
            line.padding(.top, 13)
            heading("Keyboard shortcuts")
            toggle(.windowKeys, "Control + Option shortcuts")
            if model.conflicts > 0 { note("\(model.conflicts) shortcuts are already in use.") }
            VStack(spacing: 12) {
                ForEach([["Halves and restore", "← ↑ ↓ →"], ["Quarters", "U  I  J  K"], ["Thirds", "D  F  G"],
                         ["Two thirds", "E  T"], ["Center", "C"]], id: \.first) { row in
                    HStack { Text(row[0]); Spacer(); Text(row[1]).font(.studio(12.5, 540)).monospacedDigit() }
                }
            }
            .font(.studio(12.5)).foregroundStyle(Color.plyTone(170)).padding(.top, 10)
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 2) {
            note("Window gestures and system shortcuts need Accessibility access.")
            action("Allow Accessibility") { model.send(.requestAccess) }
        }.padding(.top, 6)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggle(.hud, "Show trackpad overlay")
            line.padding(.bottom, 14)
            Text("Where a side gesture can start").padding(.bottom, 12)
            EdgeSegments(names: ["Full", "Lower ¾", "Half", "Lower ¼"], selected: options.area) {
                model.apply(.area($0))
            }.padding(.bottom, 13)
            toggle(.modifier, "Require Fn or Option")
            line
            toggle(.holdPointer, "Hold the pointer still")
            line
            toggle(.fine, "Shift + Option for fine steps").disabled(options[.precise]).opacity(options[.precise] ? 0.5 : 1)
            line
            toggle(.precise, "Always use fine steps")
            heading("Devices")
            toggle(.mouse, "Magic Mouse side gestures")
            line
            toggle(.external, "External monitor brightness")
            HStack {
                action("Rescan devices") { model.send(.rescan) }
                if !model.trusted { action("Accessibility…") { model.send(.requestAccess) } }
            }.padding(.top, 12)
            line.padding(.top, 24)
            if confirming {
                note("Restore edge settings and corner actions?")
                HStack {
                    action("Cancel") { confirming = false }
                    action("Restore") { model.send(.resetControls); confirming = false }
                }
            } else {
                action("Restore defaults…") { confirming = true }.padding(.top, 18)
            }
        }
    }
}
