import SwiftUI
import Charts

/// Configurable Blood Biomarker Tracker extension card supporting staggered draw dates,
/// directional lab-vs-optimal bullet range strips, censored `<` values, unverified-unit
/// alerts, and tap-to-expand longitudinal trendlines.
struct BiomarkerTrackerCardView: View {
    let summary: BloodTestsSummaryResponse
    @ObservedObject var extensionStore: ExtensionStore
    let onRefreshRequested: () -> Void

    @AppStorage("cardCollapsed_ext_blood") private var isCollapsed = false
    @State private var expandedCode: String?
    @State private var showMarkerPicker = false
    @State private var pinnedCodesBeforePicker: [String] = []

    var body: some View {
        CollapsibleCard(
            isCollapsed: $isCollapsed,
            accessibilityTitle: "Biomarker Tracker",
            headerLeading: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "drop.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.Colors.coral)
                        Text("Biomarker Tracker")
                            .font(.headline.weight(.semibold))
                    }
                    Text("\(summary.panelCount) panels · \(summary.markerCount) markers")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            },
            headerTrailing: {
                Button {
                    pinnedCodesBeforePicker = extensionStore.pinnedBloodCodes
                    showMarkerPicker = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(AppTheme.Colors.teal)
                        .frame(width: 28, height: 28)
                        .background(AppTheme.Colors.insetSurface)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Configure pinned blood markers")
            }
        ) {
            if summary.trackedMarkers.isEmpty {
                Text("No blood biomarker results available.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(summary.trackedMarkers) { marker in
                        markerRow(marker)
                    }
                }
            }
        }
        .sheet(isPresented: $showMarkerPicker, onDismiss: {
            if extensionStore.pinnedBloodCodes != pinnedCodesBeforePicker {
                onRefreshRequested()
            }
        }) {
            NavigationStack {
                List(summary.availableMarkers) { item in
                    let isPinned = extensionStore.pinnedBloodCodes.contains(item.code)
                    Button {
                        extensionStore.togglePinnedBloodCode(item.code)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).foregroundColor(.primary)
                                Text("\(item.category.capitalized) · Last \(item.latestDate)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: isPinned ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(isPinned ? AppTheme.Colors.teal : .secondary)
                        }
                    }
                }
                .navigationTitle("Pinned Biomarkers")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showMarkerPicker = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func bandColor(_ band: String) -> Color {
        switch band {
        case "optimal", "censored": return AppTheme.Colors.emerald
        case "out_of_range": return AppTheme.Colors.coral
        case "borderline": return AppTheme.Colors.ochre
        default: return AppTheme.Colors.slateTeal
        }
    }

    @ViewBuilder
    private func markerRow(_ marker: TrackedBiomarker) -> some View {
        let isExpanded = expandedCode == marker.code
        let tint = bandColor(marker.computedBand)

        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expandedCode = isExpanded ? nil : marker.code
                }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(marker.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.primary)
                            if !marker.unitVerified {
                                Text("Verify unit")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(AppTheme.Colors.warning)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(AppTheme.Colors.warning.opacity(0.15)))
                            }
                        }
                        Text("\(marker.panelDate) · \(marker.source)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(marker.displayValue)
                                .font(.system(.subheadline, design: .rounded).weight(.bold))
                                .foregroundColor(tint)
                                .monospacedDigit()
                            if let unit = marker.unit {
                                Text(unit)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Text(marker.computedBand.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.caption2.weight(.medium))
                            .foregroundColor(tint)
                    }
                }
            }
            .buttonStyle(.plain)

            // Horizontal bullet range indicator
            if marker.latestValue != nil {
                rangeBulletBar(marker, tint: tint)
            }

            // Expanded longitudinal trendline
            if isExpanded && marker.history.count >= 2 {
                Chart(marker.history) { pt in
                    if let val = pt.value {
                        LineMark(
                            x: .value("Date", pt.panelDate),
                            y: .value("Value", val)
                        )
                        .foregroundStyle(tint)
                        PointMark(
                            x: .value("Date", pt.panelDate),
                            y: .value("Value", val)
                        )
                        .symbol(pt.qualifier == "=" ? .circle : .triangle)
                        .foregroundStyle(tint)
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: 80)
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                .fill(AppTheme.Colors.insetSurface)
        )
    }

    private func rangeBulletBar(_ marker: TrackedBiomarker, tint: Color) -> some View {
        GeometryReader { geo in
            let val = marker.latestValue ?? 0
            let lo = min(marker.labRefLow ?? 0, marker.optimalLow ?? 0, val)
            let hi = max(marker.labRefHigh ?? (val * 1.5 + 1), marker.optimalHigh ?? 0, val * 1.15)
            let span = max(hi - lo, 0.001)
            let norm = { (x: Double) -> CGFloat in
                CGFloat(min(max((x - lo) / span, 0.0), 1.0)) * geo.size.width
            }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(AppTheme.Colors.trackFill)
                    .frame(height: 6)

                if marker.optimalLow != nil || marker.optimalHigh != nil {
                    let optLo: Double = {
                        if marker.directionality == "lower_better" { return lo }
                        return marker.optimalLow ?? lo
                    }()
                    let optHi: Double = {
                        if marker.directionality == "higher_better" { return hi }
                        return marker.optimalHigh ?? hi
                    }()
                    let x0 = norm(optLo)
                    let x1 = norm(optHi)
                    if x1 > x0 {
                        Capsule()
                            .fill(AppTheme.Colors.emerald.opacity(0.32))
                            .frame(width: max(x1 - x0, 6), height: 6)
                            .offset(x: x0)
                    }
                }

                Circle()
                    .fill(tint)
                    .frame(width: 10, height: 10)
                    .offset(x: max(0, min(geo.size.width - 10, norm(val) - 5)))
            }
        }
        .frame(height: 10)
    }
}
