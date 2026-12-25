import SwiftUI

struct Ranking: View {
    let report: Report
    let metric: Metric
    let board: Board
    @Binding var hover: Int?
    @Binding var selection: Int?
    @Binding var group: String
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var query = ""
    @State private var sortByName = false
    @State private var descending = true
    @FocusState private var searching: Bool
    private var keys: [Int] {
        report.amounts.keys.filter { k in
            let key = k & 127
            if group != "All" {
                if group == "Left hand" || group == "Right hand" {
                    let f = board.byID[key]?.finger ?? 9
                    if f != -1 && (f < 5) != (group == "Left hand") { return false }
                } else if let mask = ["Control": 1, "Option": 2, "Shift": 4, "Command": 8][group] {
                    if k >> 7 & mask == 0 { return false }
                } else if let i = fingerNames.firstIndex(of: group) {
                    let f = board.byID[key]?.finger ?? 9
                    if f != i && !(f == -1 && [4, 5].contains(i)) { return false }
                } else if group.hasSuffix(" row") {
                    if Board.rows[board.byID[key]?.row ?? 6] + " row" != group { return false }
                } else if board.group(key) != group {
                    return false
                }
            }
            return query.isEmpty || board.name(k).localizedCaseInsensitiveContains(query)
                || board.description(k).localizedCaseInsensitiveContains(query)
                || (Board.ids[key]?.localizedCaseInsensitiveContains(query) ?? false)
        }.sorted { a, b in
            let lhs = report.amounts[a]!
            let rhs = report.amounts[b]!
            if !sortByName && lhs != rhs { return descending ? lhs > rhs : lhs < rhs }
            return sortByName && descending ? board.name(a) > board.name(b) : board.name(a) < board.name(b)
        }
    }
    private func header(_ title: String, _ name: Bool) -> some View {
        Button {
            if sortByName == name {
                descending.toggle()
            } else {
                sortByName = name
                descending = !name
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if name == sortByName {
                    Image(systemName: descending ? "chevron.down" : "chevron.up").font(.ply(size: 8))
                }
            }
        }.buttonStyle(.plain)
    }
    var body: some View {
        let chords = metric == .shortcuts
        let rows = keys
        let high = max(1, report.amounts.values.max() ?? 1)
        VStack(spacing: 0) {
            HStack {
                Drop(title: group == "All" ? (chords ? "Shortcuts" : "Top keys") : group) {
                    ForEach(
                        ["All"] + (chords ? ["Command", "Option", "Control", "Shift"] : Board.groups), id: \.self
                    ) { name in
                        Button(name) { group = name }
                    }
                }.font(.ply(size: 15, weight: .medium)).tracking(-0.3)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").onTapGesture { searching = true }
                    TextField("Filter", text: $query).textFieldStyle(.plain).focused($searching).frame(
                        width: searching || !query.isEmpty ? 82 : 45)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.buttonStyle(.plain)
                    }
                }.foregroundStyle(soft).font(.ply(size: 12.5)).padding(.vertical, 4)
            }.frame(height: 30)
            HStack(spacing: 8) {
                header(chords ? "Combination" : "Key", true)
                Spacer()
                header(metric.heading, false)
                Text("Share").frame(width: 48, alignment: .trailing).foregroundStyle(soft)
            }.font(.ply(size: 11.5)).foregroundStyle(gray(219)).padding(.top, 18).padding(.bottom, 10)
            if rows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: query.isEmpty ? "keyboard" : "magnifyingglass").font(.ply(size: 21))
                    Text(
                        query.isEmpty && group == "All"
                            ? "No \(metric.rawValue.lowercased()) yet" : "No matching keys")
                    if group != "All" || !query.isEmpty {
                        Button("Clear filters") {
                            group = "All"
                            query = ""
                        }
                    }
                }.font(.ply(size: 13)).foregroundStyle(soft).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows, id: \.self) { k in
                            let n = report.amounts[k] ?? 0
                            Button {
                                selection = selection == k ? nil : k
                            } label: {
                                HStack(spacing: 8) {
                                    marker(k).frame(
                                        minWidth: 84, idealWidth: chords ? 137 : 104, maxWidth: chords ? 137 : 104,
                                        alignment: .leading
                                    ).layoutPriority(1)
                                    GaugeLine(value: Double(n) / Double(high)).frame(minWidth: 18)
                                    RollingValue(value: n, metric: metric).frame(width: 60, alignment: .trailing)
                                        .layoutPriority(1)
                                    Text(share(n, report.total.value(metric))).foregroundStyle(soft).frame(
                                        width: 48, alignment: .trailing)
                                }.font(.ply(size: 12.5)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                                    .frame(height: 43).contentShape(Rectangle())
                                    .background(
                                        hover == k || selection == k ? gray(35) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain)
                                .onHover { on in if on { hover = k } else if hover == k { hover = nil } }
                                .accessibilityLabel(board.name(k) + ", " + metric.format(n))
                        }
                    }.animation(reduced ? nil : .ply(0.38), value: rows)
                }.scrollIndicators(.never).padding(.bottom, 9)
            }
        }.padding(.top, 27).padding(.horizontal, 27)
    }
    private func marker(_ k: Int) -> some View {
        HStack(spacing: k < 128 ? 10 : 5) {
            ForEach(chordKeys(k), id: \.self) { key in
                if k >= 128 && key != chordKeys(k).first { Text("+").font(.ply(size: 10)).foregroundStyle(soft) }
                Text(board.glyph(key)).font(.ply(size: 12)).lineLimit(1).minimumScaleFactor(0.6)
                    .frame(width: k >= 128 ? 23 : 26, height: 24).background(
                        gray(39), in: RoundedRectangle(cornerRadius: 5)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(gray(65), lineWidth: 1))
            }
            if k < 128 && (board.name(k).count > 1 || Board.pad.contains(k)) {
                Text(Board.pad.contains(k) ? "Pad " + board.name(k) : board.name(k)).font(.ply(size: 12))
            }
        }
    }
}
