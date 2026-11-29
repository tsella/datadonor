import SwiftUI

/// Interactive 6-region DXA body-composition card featuring an enhanced anatomical
/// silhouette (Composition vs. Delta overlay with ±0.4 kg limb noise-floor gating)
/// and live DXA-calibrated BIA scale offset.
struct DexaBodyCompositionCardView: View {
    let summary: DexaSummaryResponse
    @AppStorage("cardCollapsed_ext_dexa") private var isCollapsed = false
    @State private var overlayMode: SilhouetteMode = .delta
    @State private var selectedRegion: String = "trunk"

    enum SilhouetteMode: String, CaseIterable, Identifiable {
        case delta = "Scan Delta"
        case composition = "Fat %"
        var id: String { rawValue }
    }

    private var selectedEntry: DexaRegionEntry? {
        summary.regions.first(where: { $0.region == selectedRegion }) ?? summary.regions.first
    }

    var body: some View {
        CollapsibleCard(
            isCollapsed: $isCollapsed,
            accessibilityTitle: "DXA Body Composition",
            headerLeading: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "figure.stand")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.Colors.teal)
                        Text("DXA Body Composition")
                            .font(.headline.weight(.semibold))
                    }
                    if let latest = summary.latest {
                        Text("Scan \(latest.scanDate) · \(latest.machineModel ?? "DXA")")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            },
            headerTrailing: {
                if let pct = summary.deltas?.pctLossFromFat {
                    Text("\(Int(pct.rounded()))% fat loss")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(pct >= 75 ? AppTheme.Colors.emerald : AppTheme.Colors.ochre)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill((pct >= 75 ? AppTheme.Colors.emerald : AppTheme.Colors.ochre).opacity(0.14)))
                }
            }
        ) {
            if let latest = summary.latest {
                // Top KPI grid
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    MetricIndicatorTile(
                        title: "DXA Fat",
                        icon: "drop.halffull",
                        tint: AppTheme.Colors.coral,
                        value: latest.fatPct.map { String(format: "%.1f", $0) } ?? "--",
                        unit: "%",
                        caption: summary.deltas?.dFatKg.map { String(format: "%+.2f kg", $0) } ?? ""
                    )
                    MetricIndicatorTile(
                        title: "Fat-Free Mass",
                        icon: "figure.strengthtraining.traditional",
                        tint: AppTheme.Colors.emerald,
                        value: latest.fatFreeMassKg.map { String(format: "%.1f", $0) } ?? "--",
                        unit: "kg",
                        caption: "Lean+BMC"
                    )
                    MetricIndicatorTile(
                        title: "Visceral Fat",
                        icon: "circle.hexagongrid.fill",
                        tint: AppTheme.Colors.ochre,
                        value: latest.vatAreaCm2.map { String(format: "%.0f", $0) } ?? "--",
                        unit: "cm²",
                        caption: "VAT area"
                    )
                    MetricIndicatorTile(
                        title: "Bone T-Score",
                        icon: "shield.lefthalf.filled",
                        tint: AppTheme.Colors.slateTeal,
                        value: latest.tScore.map { String(format: "%.1f", $0) } ?? "--",
                        unit: "SD",
                        caption: summary.deltas?.bmdChangeSignificant == true ? "Δ > LSC" : "Stable"
                    )
                }

                // Mode switcher + Interactive 6-Region Anatomical Silhouette
                VStack(spacing: 10) {
                    Picker("Overlay", selection: $overlayMode) {
                        ForEach(SilhouetteMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(alignment: .center, spacing: 14) {
                        dexaSilhouetteFigure
                            .frame(width: 118, height: 190)

                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(summary.regions) { reg in
                                regionRow(reg)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    if let sel = selectedEntry {
                        selectedRegionCallout(sel)
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                        .fill(AppTheme.Colors.insetSurface)
                )

                // Live BIA Scale Calibration Strip
                if let bia = summary.biaCalibration, let calPct = bia.calibratedFatPct, let offset = bia.latestOffsetPp {
                    HStack(spacing: 10) {
                        Image(systemName: "scalemass.fill")
                            .foregroundColor(AppTheme.Colors.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("DXA-Calibrated Scale Fat: \(String(format: "%.1f%%", calPct))")
                                .font(.caption.weight(.semibold))
                            Text("Scale offset \(String(format: "%+.2f pp", offset)) vs DXA\(bia.isExtrapolated ? " (extrapolated)" : "")")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                            .fill(AppTheme.Colors.teal.opacity(0.10))
                    )
                }
            } else {
                Text("No DXA scans recorded yet.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func color(for regionSlug: String) -> Color {
        guard let reg = summary.regions.first(where: { $0.region == regionSlug }) else {
            return Color.secondary.opacity(0.25)
        }
        if overlayMode == .delta {
            guard let df = reg.dFatKg else { return AppTheme.Colors.slateTeal.opacity(0.45) }
            if !reg.fatDeltaSignificant {
                return AppTheme.Colors.slateTeal.opacity(0.35) // Below ±0.4 kg precision band
            }
            return df < 0 ? AppTheme.Colors.emerald : AppTheme.Colors.coral
        } else {
            let pct = reg.regionFatPct ?? 20
            if pct < 15 { return AppTheme.Colors.emerald }
            if pct < 24 { return AppTheme.Colors.teal }
            return AppTheme.Colors.ochre
        }
    }

    private var dexaSilhouetteFigure: some View {
        VStack(spacing: 4) {
            // Head
            silhouetteZone("head", width: 28, height: 28, shape: Circle())
            // Arms + Trunk
            HStack(alignment: .top, spacing: 4) {
                silhouetteZone("left_arm", width: 16, height: 64, shape: Capsule())
                silhouetteZone("trunk", width: 44, height: 70, shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
                silhouetteZone("right_arm", width: 16, height: 64, shape: Capsule())
            }
            // Legs
            HStack(spacing: 8) {
                silhouetteZone("left_leg", width: 18, height: 76, shape: Capsule())
                silhouetteZone("right_leg", width: 18, height: 76, shape: Capsule())
            }
        }
    }

    @ViewBuilder
    private func silhouetteZone<S: Shape>(_ slug: String, width: CGFloat, height: CGFloat, shape: S) -> some View {
        let isSelected = selectedRegion == slug
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { selectedRegion = slug }
        } label: {
            shape
                .fill(color(for: slug).opacity(isSelected ? 0.95 : 0.72))
                .overlay(
                    shape
                        .stroke(isSelected ? Color.primary : Color.clear, lineWidth: 2)
                )
                .frame(width: width, height: height)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("DXA region \(slug)")
    }

    private func regionRow(_ reg: DexaRegionEntry) -> some View {
        let isSelected = selectedRegion == reg.region
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) { selectedRegion = reg.region }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(color(for: reg.region))
                    .frame(width: 8, height: 8)
                Text(reg.label)
                    .font(.caption.weight(isSelected ? .bold : .medium))
                    .foregroundColor(.primary)
                Spacer()
                if overlayMode == .delta, let df = reg.dFatKg {
                    Text(String(format: "%+.2f kg", df))
                        .font(.caption2.monospacedDigit().weight(reg.fatDeltaSignificant ? .bold : .regular))
                        .foregroundColor(reg.fatDeltaSignificant ? (df < 0 ? AppTheme.Colors.emerald : AppTheme.Colors.coral) : .secondary)
                } else if let pct = reg.regionFatPct {
                    Text(String(format: "%.1f%%", pct))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? AppTheme.Colors.cardSurface : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func selectedRegionCallout(_ reg: DexaRegionEntry) -> some View {
        HStack {
            Text(reg.label)
                .font(.caption.weight(.bold))
            Text("Fat \(reg.fatKg.map { String(format: "%.2f kg", $0) } ?? "--") · FFM \(reg.fatFreeMassKg.map { String(format: "%.2f kg", $0) } ?? "--")")
                .font(.caption2.monospacedDigit())
                .foregroundColor(.secondary)
            Spacer()
            if overlayMode == .delta && !reg.fatDeltaSignificant && reg.dFatKg != nil {
                Text("±\(String(format: "%.1f", summary.regionalNoiseFloorKg))kg noise")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.top, 4)
    }
}
