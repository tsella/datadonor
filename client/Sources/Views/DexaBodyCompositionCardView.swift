import SwiftUI

/// Interactive 6-region DXA body-composition card featuring a frontal monochrome anatomical
/// écorché silhouette (matching the Gait Biomechanics stencil and morphed by the user's
/// `ResolvedGaitBodyProfile` + DXA body-fat %) with Composition vs. Scan Delta overlays
/// (±0.4 kg limb noise-floor gating) and live DXA-calibrated BIA scale offset.
struct DexaBodyCompositionCardView: View {
    let summary: DexaSummaryResponse
    var detectedBodyProfile: DetectedBodyProfile = .empty

    @AppStorage("cardCollapsed_ext_dexa") private var isCollapsed = false
    @AppStorage(GaitProfileOverrides.formStorageKey) private var formOverrideRaw = "auto"
    @AppStorage(GaitProfileOverrides.buildStorageKey) private var buildOverrideRaw = "auto"
    @AppStorage(GaitProfileOverrides.heightStorageKey) private var heightOverrideCmRaw: Double = 0
    @AppStorage(GaitProfileOverrides.weightStorageKey) private var weightOverrideKgRaw: Double = 0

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

    private var resolvedBodyProfile: ResolvedGaitBodyProfile {
        let effectiveDetected = detectedBodyProfile.applying(
            dexaBodyFatPercent: summary.biaCalibration?.calibratedFatPct ?? summary.latest?.fatPct,
            dexaWeightKg: summary.latest?.weightKg
        )
        let overrides = GaitProfileOverrides(
            formRaw: formOverrideRaw,
            buildRaw: buildOverrideRaw,
            heightCmRaw: heightOverrideCmRaw,
            weightKgRaw: weightOverrideKgRaw
        )
        return ResolvedGaitBodyProfile.resolve(detected: effectiveDetected, overrides: overrides)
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

                // Mode switcher + Interactive Frontal Anatomical Écorché Silhouette
                VStack(spacing: 10) {
                    Picker("Overlay", selection: $overlayMode) {
                        ForEach(SilhouetteMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(alignment: .center, spacing: 12) {
                        DexaFrontalSilhouetteCanvas(
                            bodyProfile: resolvedBodyProfile,
                            availableRegionLabels: Dictionary(uniqueKeysWithValues: summary.regions.map { ($0.region, $0.label) }),
                            selectedRegion: $selectedRegion,
                            regionColor: { color(for: $0) }
                        )
                        .frame(width: 132, height: 224)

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

// MARK: - Frontal Anatomical Écorché Silhouette (Matching GaitSilhouetteCanvas)

/// Procedural frontal standing anatomical silhouette sharing the exact monochrome écorché
/// palette, body-profile morphing (`ResolvedGaitBodyProfile`), studio floor horizon, and
/// glowing regional pigment overlays as `GaitSilhouetteCanvas`.
private struct DexaFrontalSilhouetteCanvas: View {
    let bodyProfile: ResolvedGaitBodyProfile
    let availableRegionLabels: [String: String]
    @Binding var selectedRegion: String
    let regionColor: (String) -> Color

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = (colorScheme == .dark)

        GeometryReader { geo in
            ZStack {
                Canvas { context, size in
                    guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }

                    let cx = size.width * 0.48
                    let groundY = size.height - 14
                    let scale = min(1.04, max(0.70, (size.height - 24) / 168.0))

                    // Monochrome anatomical écorché palette (identical to GaitSilhouetteCanvas)
                    let skinLight = isDark ? Color(white: 0.90) : Color(white: 0.97)
                    let skinMid   = isDark ? Color(white: 0.72) : Color(white: 0.83)
                    let skinDeep  = isDark ? Color(white: 0.49) : Color(white: 0.64)
                    let shortsBase = isDark ? Color(white: 0.19) : Color(white: 0.23)
                    let shortsHi   = isDark ? Color(white: 0.31) : Color(white: 0.36)
                    let hairDark   = isDark ? Color(white: 0.18) : Color(white: 0.20)
                    let outlineInk = isDark ? Color(white: 0.13) : Color(white: 0.22)
                    let septumInk  = isDark ? Color(white: 0.25).opacity(0.76) : Color(white: 0.34).opacity(0.68)

                    // Body morphing parameters from ResolvedGaitBodyProfile
                    let fem = bodyProfile.form.femininityFactor      // 0.0 male ... 1.0 female
                    let w = bodyProfile.build.widthScale             // 0.84 ... 1.28
                    let m = bodyProfile.build.muscleDefinition       // 0.84 ... 1.14
                    let limbScale = bodyProfile.limbLengthScale      // ~0.86 ... ~1.14
                    let torsoScale = bodyProfile.torsoLengthScale    // ~0.92 ... ~1.08

                    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                        CGPoint(x: cx + x * scale, y: groundY - y * scale)
                    }

                    // Clinical 8-head anterior anatomical landmarks (164 model units, feet at y = 0)
                    let ankleY: CGFloat = 7.5
                    let calfY: CGFloat = 28.5 * limbScale
                    let kneeY: CGFloat = 44.5 * limbScale
                    let midThighY: CGFloat = 64.0 * limbScale
                    let crotchY: CGFloat = 79.0 * limbScale
                    let hipY: CGFloat = 85.0 * limbScale
                    let waistY: CGFloat = hipY + 16.5 * torsoScale
                    let chestY: CGFloat = hipY + 31.5 * torsoScale
                    let axillaY: CGFloat = hipY + 34.5 * torsoScale
                    let shoulderY: CGFloat = hipY + 42.0 * torsoScale
                    let trapTopY: CGFloat = shoulderY + 7.5
                    let neckTopY: CGFloat = shoulderY + 11.2
                    let chinY: CGFloat = neckTopY - 0.8
                    let crownY: CGFloat = chinY + 20.5

                    // Horizontal half-widths calibrated to 8-head anterior anatomy
                    let neckHalf = (5.0 - 0.65 * fem) * (0.93 + 0.07 * w)
                    let acromionHalf = (18.6 - 2.4 * fem) * w
                    let axillaHalf = (16.2 - 1.9 * fem) * w
                    let chestHalf = (16.8 - 1.7 * fem) * w
                    let waistHalf = (13.6 - 2.1 * fem) * w
                    let hipHalf = (15.8 + 2.2 * fem) * w

                    // 1. Studio floor horizon, contact shadow & discreet stature ruler
                    let floorBand = CGRect(x: 4, y: groundY, width: size.width - 8, height: size.height - groundY)
                    context.fill(
                        Path(floorBand),
                        with: .linearGradient(
                            Gradient(colors: [Color.primary.opacity(isDark ? 0.07 : 0.06), Color.clear]),
                            startPoint: CGPoint(x: cx, y: groundY),
                            endPoint: CGPoint(x: cx, y: size.height)
                        )
                    )
                    var horizon = Path()
                    horizon.move(to: CGPoint(x: 6, y: groundY))
                    horizon.addLine(to: CGPoint(x: size.width - 6, y: groundY))
                    context.stroke(horizon, with: .color(AppTheme.Colors.gridLine.opacity(0.75)), lineWidth: 0.75)

                    // Contact shadow under feet
                    let shadowRect = CGRect(
                        x: cx - 22 * scale,
                        y: groundY - 2.2 * scale,
                        width: 44 * scale,
                        height: 4.4 * scale
                    )
                    context.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(isDark ? 0.30 : 0.14)))

                    // Stature ruler along right margin
                    let rulerX = size.width - 8
                    let crownScreenY = pt(0, crownY).y
                    var rulerAxis = Path()
                    rulerAxis.move(to: CGPoint(x: rulerX, y: groundY))
                    rulerAxis.addLine(to: CGPoint(x: rulerX, y: crownScreenY))
                    context.stroke(rulerAxis, with: .color(AppTheme.Colors.gridLine.opacity(0.5)), lineWidth: 0.7)
                    for frac in stride(from: CGFloat(0.25), through: 1.0, by: 0.25) {
                        let ty = groundY - (groundY - crownScreenY) * frac
                        var tick = Path()
                        tick.move(to: CGPoint(x: rulerX - 3, y: ty))
                        tick.addLine(to: CGPoint(x: rulerX, y: ty))
                        context.stroke(tick, with: .color(AppTheme.Colors.gridLine.opacity(0.55)), lineWidth: 0.7)
                    }

                    // Helper to paint an anatomical region with monochrome écorché shading + DXA pigment overlay
                    func paintRegion(_ path: Path, slug: String, topY: CGFloat, bottomY: CGFloat) {
                        let isSel = (selectedRegion == slug)
                        let tint = regionColor(slug)
                        let baseGrad = Gradient(colors: [skinLight, skinMid, skinDeep])

                        context.fill(
                            path,
                            with: .linearGradient(
                                baseGrad,
                                startPoint: pt(-24, topY),
                                endPoint: pt(24, bottomY)
                            )
                        )
                        // Anatomical DXA pigment overlay
                        context.fill(path, with: .color(tint.opacity(isSel ? 0.62 : 0.38)))

                        // Crisp anatomical outline (glows when selected)
                        context.stroke(
                            path,
                            with: .color(isSel ? tint : outlineInk.opacity(0.75)),
                            lineWidth: isSel ? 1.8 : 0.85
                        )
                    }

                    // 2. LEGS (Viewer left = subject right_leg; Viewer right = subject left_leg)
                    func legPath(sign: CGFloat) -> Path {
                        let innerCrotch = sign * 1.1
                        let innerUpperThigh = sign * (1.8 + 0.3 * (1.0 - w))
                        let innerKnee = sign * 4.1
                        let innerCalfPeak = sign * (3.2 - 0.3 * (m - 1.0))
                        let innerAnkle = sign * 5.8
                        let outerAnkle = sign * (11.4 + 0.5 * (w - 1.0))
                        let outerCalfPeak = sign * (14.6 + 1.2 * (w - 1.0) + 0.9 * (m - 1.0))
                        let outerKnee = sign * (13.6 + 1.0 * (w - 1.0))
                        let outerThighPeak = sign * ((16.8 + 1.8 * fem) * (0.86 + 0.14 * w) + 0.8 * (m - 1.0))

                        var p = Path()
                        p.move(to: pt(innerCrotch, crotchY))
                        // Inner thigh (adductor -> vastus medialis -> inner knee)
                        p.addCurve(
                            to: pt(innerKnee, kneeY),
                            control1: pt(innerUpperThigh, crotchY - 9.0),
                            control2: pt(sign * 3.0, kneeY + 11.0)
                        )
                        // Inner knee -> medial gastrocnemius bulge -> narrow Achilles/ankle
                        p.addCurve(
                            to: pt(sign * 4.4, calfY - 9.5),
                            control1: pt(sign * 3.6, kneeY - 6.0),
                            control2: pt(innerCalfPeak, calfY + 1.0)
                        )
                        p.addQuadCurve(
                            to: pt(innerAnkle, ankleY),
                            control: pt(sign * 5.5, ankleY + 5.0)
                        )
                        // Grounded natural foot
                        p.addQuadCurve(
                            to: pt(sign * 5.5, 0.8),
                            control: pt(sign * 5.2, 2.8)
                        )
                        p.addQuadCurve(
                            to: pt(sign * 14.8, 1.0),
                            control: pt(sign * 10.2, -0.4)
                        )
                        p.addQuadCurve(
                            to: pt(outerAnkle, ankleY),
                            control: pt(sign * 13.4, 4.2)
                        )
                        // Outer ankle -> soleus/lateral gastroc -> outer knee
                        p.addCurve(
                            to: pt(outerKnee, kneeY),
                            control1: pt(sign * (12.8 + 0.8 * (w - 1.0)), calfY - 10.0),
                            control2: pt(outerCalfPeak, calfY + 2.0)
                        )
                        // Outer knee -> sweeping quadriceps (widest at upper-mid thigh) -> hip
                        p.addCurve(
                            to: pt(sign * hipHalf, hipY),
                            control1: pt(sign * (15.4 + 1.5 * (w - 1.0)), midThighY - 7.0),
                            control2: pt(outerThighPeak, midThighY + 10.0)
                        )
                        p.addLine(to: pt(innerCrotch, crotchY + 3.0))
                        p.closeSubpath()
                        return p
                    }

                    paintRegion(legPath(sign: -1), slug: "right_leg", topY: hipY, bottomY: 0)
                    paintRegion(legPath(sign: 1), slug: "left_leg", topY: hipY, bottomY: 0)

                    // Quadriceps & patella septum lines
                    for sign in [CGFloat(-1), CGFloat(1)] {
                        var quadLine = Path()
                        quadLine.move(to: pt(sign * 9.6, midThighY + 8.0))
                        quadLine.addQuadCurve(
                            to: pt(sign * 8.6, kneeY + 4.0),
                            control: pt(sign * 11.2, midThighY - 6.0)
                        )
                        context.stroke(quadLine, with: .color(septumInk), lineWidth: 0.65)
                    }

                    // 3. TRUNK (Sloped trapezius -> acromion -> lats/ribcage -> waist -> hips -> pelvis)
                    var trunkP = Path()
                    trunkP.move(to: pt(-neckHalf, trapTopY))
                    trunkP.addCurve(
                        to: pt(-acromionHalf, shoulderY + 1.6),
                        control1: pt(-(neckHalf + 2.5), trapTopY - 2.6),
                        control2: pt(-(acromionHalf - 4.0), shoulderY + 3.2)
                    )
                    trunkP.addLine(to: pt(-axillaHalf, axillaY))
                    trunkP.addCurve(
                        to: pt(-waistHalf, waistY),
                        control1: pt(-(chestHalf + 0.9), chestY - 2.0),
                        control2: pt(-(waistHalf + 0.8), waistY + 8.0)
                    )
                    trunkP.addCurve(
                        to: pt(-hipHalf, hipY),
                        control1: pt(-(waistHalf + 0.7), waistY - 6.0),
                        control2: pt(-(hipHalf + 0.6), hipY + 5.0)
                    )
                    trunkP.addLine(to: pt(-1.1, crotchY))
                    trunkP.addLine(to: pt(1.1, crotchY))
                    trunkP.addLine(to: pt(hipHalf, hipY))
                    trunkP.addCurve(
                        to: pt(waistHalf, waistY),
                        control1: pt(hipHalf + 0.6, hipY + 5.0),
                        control2: pt(waistHalf + 0.7, waistY - 6.0)
                    )
                    trunkP.addCurve(
                        to: pt(axillaHalf, axillaY),
                        control1: pt(waistHalf + 0.8, waistY + 8.0),
                        control2: pt(chestHalf + 0.9, chestY - 2.0)
                    )
                    trunkP.addLine(to: pt(acromionHalf, shoulderY + 1.6))
                    trunkP.addCurve(
                        to: pt(neckHalf, trapTopY),
                        control1: pt(acromionHalf - 4.0, shoulderY + 3.2),
                        control2: pt(neckHalf + 2.5, trapTopY - 2.6)
                    )
                    trunkP.closeSubpath()

                    paintRegion(trunkP, slug: "trunk", topY: trapTopY, bottomY: crotchY)

                    // Subtle athletic shorts across pelvis (matching GaitSilhouetteCanvas)
                    var shortsP = Path()
                    let shortsTopY = hipY + 5.5
                    let shortsBotY = crotchY - 7.0
                    shortsP.move(to: pt(-(waistHalf + 1.2), shortsTopY))
                    shortsP.addLine(to: pt(waistHalf + 1.2, shortsTopY))
                    shortsP.addLine(to: pt(hipHalf + 0.6, hipY))
                    shortsP.addLine(to: pt(hipHalf + 0.2, shortsBotY))
                    shortsP.addLine(to: pt(1.6, shortsBotY))
                    shortsP.addLine(to: pt(0, crotchY + 1.5))
                    shortsP.addLine(to: pt(-1.6, shortsBotY))
                    shortsP.addLine(to: pt(-(hipHalf + 0.2), shortsBotY))
                    shortsP.addLine(to: pt(-(hipHalf + 0.6), hipY))
                    shortsP.closeSubpath()
                    context.fill(
                        shortsP,
                        with: .linearGradient(
                            Gradient(colors: [shortsHi.opacity(0.60), shortsBase.opacity(0.68)]),
                            startPoint: pt(0, shortsTopY),
                            endPoint: pt(0, shortsBotY)
                        )
                    )

                    // Anatomical torso septum lines (clavicles, pectorals, linea alba)
                    var clavicles = Path()
                    clavicles.move(to: pt(-acromionHalf * 0.76, shoulderY - 0.5))
                    clavicles.addQuadCurve(to: pt(0, shoulderY - 2.0), control: pt(-acromionHalf * 0.36, shoulderY + 0.6))
                    clavicles.addQuadCurve(to: pt(acromionHalf * 0.76, shoulderY - 0.5), control: pt(acromionHalf * 0.36, shoulderY + 0.6))
                    context.stroke(clavicles, with: .color(septumInk), lineWidth: 0.7)

                    var pecs = Path()
                    pecs.move(to: pt(-chestHalf * 0.78, chestY - 1.5))
                    pecs.addQuadCurve(to: pt(-1.2, chestY - 2.4), control: pt(-chestHalf * 0.42, chestY - 4.6))
                    pecs.move(to: pt(chestHalf * 0.78, chestY - 1.5))
                    pecs.addQuadCurve(to: pt(1.2, chestY - 2.4), control: pt(chestHalf * 0.42, chestY - 4.6))
                    context.stroke(pecs, with: .color(septumInk), lineWidth: 0.7)

                    var lineaAlba = Path()
                    lineaAlba.move(to: pt(0, chestY - 3.5))
                    lineaAlba.addLine(to: pt(0, hipY + 6.5))
                    context.stroke(lineaAlba, with: .color(septumInk.opacity(0.65)), lineWidth: 0.6)

                    // 4. ARMS (Drawn after trunk so rounded deltoid caps blend smoothly over acromion)
                    func armPath(sign: CGFloat) -> Path {
                        let deltOuter = acromionHalf + (5.2 - 0.7 * fem) * (0.88 + 0.12 * w) * (0.94 + 0.06 * m)
                        let deltY = shoulderY - 5.5
                        let bicepOuter = deltOuter + 0.9
                        let bicepY = shoulderY - 16.5
                        let elbowOuter = deltOuter + 2.2
                        let elbowY = waistY + 0.5
                        let forearmOuter = elbowOuter + 1.8
                        let forearmY = elbowY - 8.5
                        let wristOuter = elbowOuter + 2.6
                        let wristY = crotchY - 1.5
                        let handTipX = wristOuter + 0.2
                        let handTipY = midThighY - 1.5

                        let armBaseWidth = (8.8 - 1.2 * fem) * (0.88 + 0.12 * w) * (0.93 + 0.07 * m)
                        let bicepInner = bicepOuter - armBaseWidth
                        let elbowInner = elbowOuter - armBaseWidth * 0.88
                        let forearmInner = forearmOuter - armBaseWidth * 0.90
                        let wristInner = wristOuter - armBaseWidth * 0.56

                        var p = Path()
                        p.move(to: pt(sign * (acromionHalf - 1.5), shoulderY + 2.2))
                        // Rounded deltoid cap
                        p.addCurve(
                            to: pt(sign * deltOuter, deltY),
                            control1: pt(sign * (acromionHalf + 3.2), shoulderY + 1.4),
                            control2: pt(sign * (deltOuter + 0.6), shoulderY - 1.2)
                        )
                        // Deltoid -> triceps outer sweep -> outer elbow
                        p.addCurve(
                            to: pt(sign * elbowOuter, elbowY),
                            control1: pt(sign * (bicepOuter + 0.5), bicepY + 2.0),
                            control2: pt(sign * (elbowOuter + 0.2), elbowY + 6.0)
                        )
                        // Outer elbow -> brachioradialis flare -> outer wrist
                        p.addCurve(
                            to: pt(sign * wristOuter, wristY),
                            control1: pt(sign * (forearmOuter + 0.5), forearmY + 2.0),
                            control2: pt(sign * (wristOuter + 0.2), wristY + 7.5)
                        )
                        // Natural relaxed hand (outer palm -> fingertips -> thumb inward -> inner wrist)
                        p.addCurve(
                            to: pt(sign * handTipX, handTipY),
                            control1: pt(sign * (wristOuter + 1.4), wristY - 5.5),
                            control2: pt(sign * (handTipX + 0.9), handTipY + 4.5)
                        )
                        p.addQuadCurve(
                            to: pt(sign * (wristInner - 0.2), wristY - 6.8),
                            control: pt(sign * (wristInner + 0.9), handTipY + 1.8)
                        )
                        p.addQuadCurve(
                            to: pt(sign * wristInner, wristY),
                            control: pt(sign * (wristInner - 1.6), wristY - 4.8)
                        )
                        // Inner wrist -> inner forearm -> inner elbow -> inner biceps -> axilla
                        p.addCurve(
                            to: pt(sign * elbowInner, elbowY),
                            control1: pt(sign * (forearmInner - 0.2), wristY + 8.5),
                            control2: pt(sign * (forearmInner - 0.1), forearmY)
                        )
                        p.addCurve(
                            to: pt(sign * axillaHalf, axillaY),
                            control1: pt(sign * (bicepInner - 0.4), bicepY - 1.0),
                            control2: pt(sign * (axillaHalf + 1.4), axillaY - 5.0)
                        )
                        p.closeSubpath()
                        return p
                    }

                    paintRegion(armPath(sign: -1), slug: "right_arm", topY: shoulderY + 2.5, bottomY: midThighY - 2)
                    paintRegion(armPath(sign: 1), slug: "left_arm", topY: shoulderY + 2.5, bottomY: midThighY - 2)

                    // 5. HEAD & NECK (Sculpted cranium + tapered jaw)
                    var neckP = Path()
                    neckP.move(to: pt(-neckHalf, trapTopY - 0.8))
                    neckP.addLine(to: pt(-neckHalf * 0.84, neckTopY + 1.5))
                    neckP.addLine(to: pt(neckHalf * 0.84, neckTopY + 1.5))
                    neckP.addLine(to: pt(neckHalf, trapTopY - 0.8))
                    neckP.closeSubpath()
                    paintRegion(neckP, slug: "head", topY: neckTopY + 2, bottomY: trapTopY - 1)

                    let headRx: CGFloat = 6.9 - 0.45 * fem
                    let headCy = chinY + 10.2
                    var headP = Path()
                    for i in 0..<36 {
                        let ang = CGFloat(i) * (2.0 * .pi / 36.0)
                        var hx = cos(ang) * headRx
                        let hy = sin(ang) * 10.2
                        if hy < -1.5 {
                            let taper = 1.0 - 0.25 * ((-hy - 1.5) / 8.7)
                            hx *= taper
                        }
                        let p = pt(hx, headCy + hy)
                        if i == 0 { headP.move(to: p) } else { headP.addLine(to: p) }
                    }
                    headP.closeSubpath()
                    paintRegion(headP, slug: "head", topY: crownY, bottomY: chinY)

                    // Subtle hair cap silhouette
                    var hairP = Path()
                    hairP.addArc(
                        center: pt(0, headCy + 2.0),
                        radius: headRx * scale * 1.01,
                        startAngle: .degrees(195),
                        endAngle: .degrees(345),
                        clockwise: false
                    )
                    hairP.closeSubpath()
                    context.fill(hairP, with: .color(hairDark.opacity(0.55)))
                }

                // Transparent hit-target regions aligned to the 6 DXA zones
                let w = geo.size.width
                let h = geo.size.height
                ZStack {
                    hitButton("head", frame: CGRect(x: w * 0.32, y: h * 0.03, width: w * 0.32, height: h * 0.16))
                    hitButton("right_arm", frame: CGRect(x: w * 0.02, y: h * 0.21, width: w * 0.26, height: h * 0.36))
                    hitButton("trunk", frame: CGRect(x: w * 0.28, y: h * 0.20, width: w * 0.40, height: h * 0.34))
                    hitButton("left_arm", frame: CGRect(x: w * 0.68, y: h * 0.21, width: w * 0.26, height: h * 0.36))
                    hitButton("right_leg", frame: CGRect(x: w * 0.18, y: h * 0.54, width: w * 0.29, height: h * 0.42))
                    hitButton("left_leg", frame: CGRect(x: w * 0.49, y: h * 0.54, width: w * 0.29, height: h * 0.42))
                }
            }
        }
    }

    @ViewBuilder
    private func hitButton(_ slug: String, frame: CGRect) -> some View {
        if let label = availableRegionLabels[slug] {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { selectedRegion = slug }
            } label: {
                Color.clear
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
            .accessibilityLabel("DXA region \(label)")
        }
    }
}
