import SwiftUI

struct StorageSummary: View {
    let volume: Volume?
    let totals: StorageTotals
    let hasBreakdown: Bool
    let snapshotID: UUID?
    let inventoryID: UUID?
    var downloadsMeasured = true
    @Binding var group: StorageGroup?
    let theme: Theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var classifiedOnly = false
    @State private var sweep = 1.0
    @State private var sweeping = false
    @State private var animation: Task<Void, Never>?

    var body: some View {
        if let volume {
            let classified = totals.classifiedSegments
            let measured = classified.reduce(0, +)
            let hasClassified = measured > 0
            let showingClassified = classifiedOnly && hasClassified
            let values = showingClassified ? classified : totals.segments(used: volume.used, free: volume.free)
            let groups = StorageGroup.chartOrder.filter { !showingClassified || $0.isClassified }
            let headlineBytes = showingClassified ? measured : volume.free
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(formatBytes(headlineBytes) + (showingClassified ? " measured" : " free"))
                        .font(.system(size: 36, weight: .bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.55), value: headlineBytes)
                    Text(showingClassified
                         ? measuredShare(measured, used: volume.used)
                         : "\(formatBytes(volume.used)) used of \(formatBytes(volume.capacity))")
                        .font(.system(size: 17, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .foregroundStyle(theme.muted)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.55), value: volume.used)
                    Spacer(minLength: 0)
                    if hasClassified {
                        Picker("Storage map scale", selection: $classifiedOnly) {
                            Text("Volume").tag(false)
                            Text("Scanned").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 150)
                        .help("Zoom in on measured files and discovered model storage")
                        .accessibilityIdentifier("storageMapScale")
                        .onChange(of: classifiedOnly) {
                            if classifiedOnly, group == .unclassified || group == .free { group = nil }
                        }
                    }
                }
                interactiveMap(values: values, groups: groups, showingClassified: showingClassified)
                HStack(spacing: 4) {
                    ForEach(groups, id: \.self) { item in
                        let color = theme.color(for: item)
                        let selected = group == item
                        let size = amount(item, values: values)
                        Button {
                            select(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 4) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(color.mix(with: theme.dark ? .white : .black, by: 0.25))
                                        .frame(width: 15, height: 15)
                                        .background(color.opacity(theme.dark ? 0.27 : 0.19),
                                                    in: RoundedRectangle(cornerRadius: 4))
                                    Text(item.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(theme.text)
                                        .minimumScaleFactor(0.72)
                                }
                                HStack(spacing: 4) {
                                    Text(size)
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundStyle(selected ? theme.text : theme.muted)
                                        .minimumScaleFactor(0.72)
                                    if selected {
                                        Spacer(minLength: 0)
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundStyle(theme.accent)
                                    }
                                }
                                .padding(.leading, 19)
                            }
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PanelButton(theme: theme, accented: selected, horizontalPadding: 6))
                        .accessibilityLabel(item.title)
                        .accessibilityValue(size)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .accessibilityIdentifier("storageLegend.\(item.rawValue)")
                        .help(item == .unclassified ? "Occupied space outside the classified scan results" : item.title)
                    }
                }
            }
            .onChange(of: [snapshotID, inventoryID], initial: true) {
                if volume.used > 0 || showingClassified { playSweep() }
            }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { stopSweep() }
            }
            .onDisappear { stopSweep() }
            .padding(.horizontal, 27).padding(.top, 13).padding(.bottom, 9)
        } else {
            Text("Volume information unavailable").foregroundStyle(theme.muted)
                .padding()
        }
    }

    private func interactiveMap(values: [Int64], groups: [StorageGroup], showingClassified: Bool) -> some View {
        let layout = StorageMapLayout(values: values)
        let mapTheme = Theme(dark: true)
        return GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                PixelGrid(values: values, selected: group, theme: mapTheme, sweep: sweep, sweeping: sweeping)
                ForEach(layout.markers(width: width)) { marker in
                    Capsule()
                        .fill(mapTheme.color(for: marker.category))
                        .frame(width: 7, height: 10)
                        .overlay {
                            Capsule().strokeBorder(group == marker.category ? mapTheme.text : mapTheme.bottom, lineWidth: 1)
                        }
                        .opacity(group == nil || group == marker.category ? 1 : 0.28)
                        .position(x: marker.x, y: marker.y)
                        .allowsHitTesting(false)
                }
                Color.clear.contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        if let category = layout.category(x: tap.location.x, y: tap.location.y, width: width) {
                            select(category)
                        }
                    })
            }
        }
        .frame(height: 93)
        .background(mapTheme.bottom)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(mapTheme.border).allowsHitTesting(false) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showingClassified ? "Classified scan results" : "Volume storage map")
        .accessibilityValue(groups.map { "\($0.title) \(amount($0, values: values))" }.joined(separator: ", "))
        .accessibilityHint("Use the category buttons to select a segment.")
    }

    private func select(_ category: StorageGroup) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            group = group == category ? nil : category
        }
    }

    private func amount(_ group: StorageGroup, values: [Int64]) -> String {
        if group.isClassified && (!hasBreakdown || (group == .downloads && !downloadsMeasured)) { return "—" }
        return formatBytes(values[group.rawValue])
    }

    private func measuredShare(_ measured: Int64, used: Int64) -> String {
        guard measured <= used, used > 0 else { return "Path estimate exceeds volume use" }
        let share = Double(measured) / Double(used)
        let formatted = share < 0.001 ? "<0.1%" : share.formatted(.percent.precision(.fractionLength(1)))
        return "\(formatted) of used space · estimate"
    }

    private func playSweep() {
        guard !reduceMotion else { return }
        animation?.cancel()
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            sweep = 0
            sweeping = true
        }
        animation = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(17))
            guard !Task.isCancelled else { return }
            await withCheckedContinuation { continuation in
                withAnimation(.timingCurve(0.33, 0.06, 0.33, 1, duration: 1.20)) {
                    sweep = 1
                } completion: {
                    continuation.resume()
                }
            }
            guard !Task.isCancelled else { return }
            sweeping = false
        }
    }

    private func stopSweep() {
        animation?.cancel()
        sweep = 1
        sweeping = false
    }
}

private struct PixelGrid: View {
    let values: [Int64]
    let selected: StorageGroup?
    let theme: Theme
    let sweep: Double
    let sweeping: Bool

    var body: some View {
        GeometryReader { geometry in
            let total = max(1, values.reduce(0, +))
            let width = geometry.size.width
            let occupied = width * Double(total - values[StorageGroup.free.rawValue]) / Double(total)
            let feather = min(18, max(6, occupied * 0.08))
            let beam = min(64, max(16, occupied * 0.16))
            let front = (occupied + beam + feather) * sweep - feather
            ZStack {
                PixelLayer(values: values, selected: selected, theme: theme, style: .normal)
                    .equatable()
                    .drawingGroup()
                if sweeping {
                    PixelLayer(values: values, selected: nil, theme: theme, style: .empty)
                        .equatable()
                        .drawingGroup()
                        .mask(alignment: .leading) {
                            LinearGradient(stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white, location: feather / (width + feather)),
                                .init(color: .white, location: 1)
                            ], startPoint: .leading, endPoint: .trailing)
                            .frame(width: width + feather)
                            .offset(x: front)
                        }
                    PixelLayer(values: values, selected: selected, theme: theme, style: .glow)
                        .equatable()
                        .drawingGroup()
                        .mask(alignment: .leading) {
                            LinearGradient(stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white, location: 0.72),
                                .init(color: .clear, location: 1)
                            ], startPoint: .leading, endPoint: .trailing)
                                .frame(width: beam)
                                .offset(x: front + feather * 0.4 - beam * 0.72)
                        }
                }
            }
        }
    }
}

private struct PixelLayer: View, Equatable {
    enum Style { case normal, empty, glow }

    let values: [Int64]
    let selected: StorageGroup?
    let theme: Theme
    let style: Style

    var body: some View {
        Canvas { context, size in
            if style == .empty {
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.bottom))
            }
            let spacing = StorageMapLayout.cellWidth
            let rows = max(1, Int(size.height / spacing))
            let columns = max(1, Int(size.width / spacing))
            let count = rows * columns
            let groups = StorageGroup.chartOrder
            let layout = StorageMapLayout(values: values)
            let horizontal = size.width / Double(columns)
            let vertical = size.height / Double(rows)

            if style == .normal {
                for slice in layout.slices where slice.category != .free || selected == .free {
                    let focused = selected == slice.category
                    let emphasis = selected == nil || focused ? 1.0 : 0.4
                    let base = theme.color(for: slice.category)
                    let color = focused ? base.mix(with: theme.text, by: 0.44) : base
                    let x = size.width * slice.span.lowerBound
                    let width = size.width * slice.share
                    let band = CGRect(x: x, y: 0, width: width, height: size.height)
                    let stripe = CGRect(x: x, y: size.height - 3, width: width, height: 3)
                    context.fill(Path(band), with: .color(color.opacity(0.18 * emphasis)))
                    context.fill(Path(stripe), with: .color(color.opacity(0.86 * emphasis)))
                    if focused, width >= spacing {
                        let outline = Path(roundedRect: band.insetBy(dx: 1, dy: 1), cornerRadius: 4)
                        context.stroke(outline, with: .color(color), lineWidth: 1.5)
                    }
                }
            }

            var tiles = Array(repeating: Path(), count: groups.count * 4)
            for x in 0..<columns {
                for y in 0..<rows {
                    let fraction = (Double(x * rows + y) + 0.5) / Double(count)
                    let group = style == .empty ? .free : (layout.category(at: fraction) ?? .free)
                    if style == .glow && group == .free { continue }
                    let strength = (x &* 13 &+ y &* 31 &+ x &* y &* 17) & 3
                    let dot = group == .free && selected != .free ? 1.8 : 2.65 + Double(strength) * 0.45
                    let rect = CGRect(x: (Double(x) + 0.5) * horizontal - dot / 2,
                                      y: (Double(y) + 0.5) * vertical - dot / 2,
                                      width: dot, height: dot)
                    tiles[group.rawValue * 4 + strength].addRect(rect)
                }
            }
            for group in groups {
                let dimmed = selected != nil && selected != group && group != .free
                let base = theme.color(for: group)
                let color = style == .glow ? base.mix(with: .white, by: 0.72)
                    : selected == group ? base.mix(with: theme.text, by: 0.44) : base
                for strength in 0..<4 {
                    let opacity = (0.46 + Double(strength) * 0.16) * (dimmed ? 0.42 : 1)
                    context.fill(tiles[group.rawValue * 4 + strength], with: .color(color.opacity(opacity)))
                }
            }
        }
    }
}
