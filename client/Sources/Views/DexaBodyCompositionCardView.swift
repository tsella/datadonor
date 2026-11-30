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
        let dexaFat = summary.biaCalibration?.calibratedFatPct ?? summary.latest?.fatPct
        let effectiveDetected: DetectedBodyProfile = {
            if let dexaFat, dexaFat.isFinite, dexaFat >= 3, dexaFat <= 65 {
                return DetectedBodyProfile.fromHealthReadings(
                    sex: detectedBodyProfile.sex,
                    heightCm: detectedBodyProfile.heightCm,
                    weightKg: detectedBodyProfile.weightKg ?? summary.latest?.weightKg,
                    bmi: detectedBodyProfile.bmi,
                    bodyFatRaw: dexaFat
                )
            }
            return detectedBodyProfile
        }()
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
                    let scale = min(1.02, max(0.68, (size.height - 26) / 166.0))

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
                    let bWidth = bodyProfile.build.widthScale        // 0.84 ... 1.28
                    let muscle = bodyProfile.build.muscleDefinition  // 0.84 ... 1.14
                    let limbScale = bodyProfile.limbLengthScale      // ~0.86 ... ~1.14
                    let torsoScale = bodyProfile.torsoLengthScale    // ~0.92 ... ~1.08

                    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                        CGPoint(x: cx + x * scale, y: groundY - y * scale)
                    }

                    // Key vertical landmarks (model units, feet at y = 0)
                    let ankleY: CGFloat = 5.5
                    let calfY: CGFloat = 24.5 * limbScale
                    let kneeY: CGFloat = 41.0 * limbScale
                    let midThighY: CGFloat = 58.0 * limbScale
                    let crotchY: CGFloat = 71.5 * limbScale
                    let hipY: CGFloat = 77.0 * limbScale
                    let waistY: CGFloat = hipY + 15.0 * torsoScale
                    let chestY: CGFloat = hipY + 30.0 * torsoScale
                    let shoulderY: CGFloat = hipY + 41.0 * torsoScale
                    let neckTopY: CGFloat = shoulderY + 7.2
                    let crownY: CGFloat = neckTopY + 18.0

                    // Width landmarks (half-widths)
                    let shoulderHalf = (18.8 - 2.4 * fem) * bWidth
                    let chestHalf = (15.4 - 1.5 * fem) * bWidth
                    let waistHalf = (12.4 - 1.8 * fem) * bWidth
                    let hipHalf = (14.4 + 2.2 * fem) * bWidth
                    let thighOuter = (15.0 + 1.6 * fem) * bWidth
                    let thighInner: CGFloat = 1.6
                    let kneeCenterX: CGFloat = 8.4 + 0.6 * bWidth
                    let ankleCenterX: CGFloat = 9.0 + 0.5 * bWidth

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
                    func paintRegion(_ path: Path, slug: String, topY: CGFloat, bottomY: CGFloat, isShorts: Bool = false) {
                        let isSel = (selectedRegion == slug)
                        let tint = regionColor(slug)
                        let baseGrad = isShorts
                            ? Gradient(colors: [shortsHi, shortsBase])
                            : Gradient(colors: [skinLight, skinMid, skinDeep])

                        context.fill(
                            path,
                            with: .linearGradient(
                                baseGrad,
                                startPoint: pt(-18, topY),
                                endPoint: pt(20, bottomY)
                            )
                        )
                        // Anatomical DXA pigment overlay
                        context.fill(path, with: .color(tint.opacity(isSel ? 0.62 : 0.38)))

                        // Crisp anatomical outline (glows when selected)
                        context.stroke(
                            path,
                            with: .color(isSel ? tint : outlineInk.opacity(0.75)),
                            lineWidth: isSel ? 1.8 : 0.9
                        )
                    }

                    // 2. LEGS (Viewer left = subject right_leg; Viewer right = subject left_leg)
                    func legPath(sign: CGFloat) -> Path {
                        // sign = -1 for viewer-left (subject right_leg), +1 for viewer-right (subject left_leg)
                        let quadBulge = 2.0 * muscle * bWidth
                        let calfBulge = 1.6 * muscle * bWidth
                        var p = Path()
                        p.move(to: pt(sign * thighInner, crotchY))
                        p.addCurve(
                            to: pt(sign * (kneeCenterX - 3.6 * bWidth), kneeY),
                            control1: pt(sign * (thighInner + 1.8), midThighY + 4),
                            control2: pt(sign * (kneeCenterX - 4.4 * bWidth), kneeY + 10)
                        )
                        p.addCurve(
                            to: pt(sign * (ankleCenterX - 2.3 * bWidth), ankleY),
                            control1: pt(sign * (kneeCenterX - 4.8 * bWidth - calfBulge * 0.4), calfY + 4),
                            control2: pt(sign * (ankleCenterX - 3.0 * bWidth), ankleY + 9)
                        )
                        // Foot
                        p.addLine(to: pt(sign * (ankleCenterX - 3.2), 1.4))
                        p.addQuadCurve(
                            to: pt(sign * (ankleCenterX + 4.4), 1.4),
                            control: pt(sign * (ankleCenterX + 0.6), -0.6)
                        )
                        p.addLine(to: pt(sign * (ankleCenterX + 2.5 * bWidth), ankleY))
                        // Outer calf -> outer knee -> outer thigh -> hip
                        p.addCurve(
                            to: pt(sign * (kneeCenterX + 3.9 * bWidth), kneeY),
                            control1: pt(sign * (ankleCenterX + 3.8 * bWidth), ankleY + 9),
                            control2: pt(sign * (kneeCenterX + 4.9 * bWidth + calfBulge * 0.55), calfY + 5)
                        )
                        p.addCurve(
                            to: pt(sign * thighOuter, hipY - 2.0),
                            control1: pt(sign * (kneeCenterX + 5.6 * bWidth + quadBulge * 0.65), midThighY - 3),
                            control2: pt(sign * (thighOuter + 1.4), hipY - 12)
                        )
                        p.addLine(to: pt(sign * hipHalf, hipY))
                        p.addLine(to: pt(sign * thighInner, crotchY + 3.0))
                        p.closeSubpath()
                        return p
                    }

                    let rightLegP = legPath(sign: -1)
                    let leftLegP = legPath(sign: 1)
                    paintRegion(rightLegP, slug: "right_leg", topY: hipY, bottomY: 0)
                    paintRegion(leftLegP, slug: "left_leg", topY: hipY, bottomY: 0)

                    // Quad & patella septum lines
                    for sign in [CGFloat(-1), CGFloat(1)] {
                        var quadLine = Path()
                        quadLine.move(to: pt(sign * (kneeCenterX + 0.6), midThighY + 6))
                        quadLine.addQuadCurve(
                            to: pt(sign * (kneeCenterX - 0.5), kneeY + 4),
                            control: pt(sign * (kneeCenterX + 1.8), midThighY - 5)
                        )
                        context.stroke(quadLine, with: .color(septumInk), lineWidth: 0.65)
                    }

                    // 3. ARMS (Viewer left = subject right_arm; Viewer right = subject left_arm)
                    func armPath(sign: CGFloat) -> Path {
                        let deltX = shoulderHalf + 1.8 * bWidth
                        let elbowX = shoulderHalf + 6.8 + 1.2 * bWidth
                        let elbowY = waistY + 4.5
                        let wristX = shoulderHalf + 11.4 + 0.8 * bWidth
                        let wristY = hipY - 6.5
                        let handY = hipY - 16.5
                        let armThick = 3.2 * bWidth * (0.94 + 0.08 * muscle)

                        var p = Path()
                        // Outer shoulder deltoid cap -> outer elbow -> outer wrist -> fingertips
                        p.move(to: pt(sign * (shoulderHalf - 2.2), shoulderY + 1.2))
                        p.addCurve(
                            to: pt(sign * (deltX + armThick * 0.7), shoulderY - 8.0),
                            control1: pt(sign * (deltX + 1.8), shoulderY + 0.8),
                            control2: pt(sign * (deltX + armThick * 0.9), shoulderY - 3.2)
                        )
                        p.addCurve(
                            to: pt(sign * (elbowX + armThick * 0.55), elbowY),
                            control1: pt(sign * (deltX + armThick * 0.9), shoulderY - 16),
                            control2: pt(sign * (elbowX + armThick * 0.7), elbowY + 6)
                        )
                        p.addCurve(
                            to: pt(sign * (wristX + armThick * 0.38), wristY),
                            control1: pt(sign * (elbowX + armThick * 0.65), elbowY - 8),
                            control2: pt(sign * (wristX + armThick * 0.45), wristY + 6)
                        )
                        // Hand contour
                        p.addQuadCurve(
                            to: pt(sign * (wristX + 2.2), handY),
                            control: pt(sign * (wristX + 3.6), (wristY + handY) * 0.5)
                        )
                        p.addQuadCurve(
                            to: pt(sign * (wristX - 1.6), handY + 2.2),
                            control: pt(sign * (wristX + 0.2), handY - 1.2)
                        )
                        // Inner wrist -> inner elbow -> axilla
                        p.addLine(to: pt(sign * (wristX - armThick * 0.42), wristY))
                        p.addCurve(
                            to: pt(sign * (elbowX - armThick * 0.55), elbowY + 1.0),
                            control1: pt(sign * (wristX - armThick * 0.5), wristY + 6),
                            control2: pt(sign * (elbowX - armThick * 0.65), elbowY - 7)
                        )
                        p.addCurve(
                            to: pt(sign * (chestHalf + 0.4), chestY + 2.0),
                            control1: pt(sign * (elbowX - armThick * 0.5), elbowY + 9),
                            control2: pt(sign * (chestHalf + 2.8), chestY - 2.0)
                        )
                        p.closeSubpath()
                        return p
                    }

                    paintRegion(armPath(sign: -1), slug: "right_arm", topY: shoulderY + 2, bottomY: hipY - 17)
                    paintRegion(armPath(sign: 1), slug: "left_arm", topY: shoulderY + 2, bottomY: hipY - 17)

                    // 4. TRUNK (Trapezius, torso, pelvis + athletic shorts)
                    var trunkP = Path()
                    let neckBaseHalf: CGFloat = 5.4 - 0.6 * fem
                    trunkP.move(to: pt(-neckBaseHalf, shoulderY + 3.6))
                    trunkP.addQuadCurve(
                        to: pt(-shoulderHalf, shoulderY + 0.2),
                        control: pt(-(neckBaseHalf + shoulderHalf) * 0.52, shoulderY + 2.8)
                    )
                    trunkP.addCurve(
                        to: pt(-waistHalf, waistY),
                        control1: pt(-(chestHalf + 1.4), chestY + 2),
                        control2: pt(-(waistHalf + 0.9), waistY + 8)
                    )
                    trunkP.addCurve(
                        to: pt(-hipHalf, hipY),
                        control1: pt(-(waistHalf + 0.8), waistY - 6),
                        control2: pt(-(hipHalf + 0.6), hipY + 5)
                    )
                    trunkP.addLine(to: pt(-thighInner, crotchY + 1.0))
                    trunkP.addLine(to: pt(thighInner, crotchY + 1.0))
                    trunkP.addLine(to: pt(hipHalf, hipY))
                    trunkP.addCurve(
                        to: pt(waistHalf, waistY),
                        control1: pt(hipHalf + 0.6, hipY + 5),
                        control2: pt(waistHalf + 0.8, waistY - 6)
                    )
                    trunkP.addCurve(
                        to: pt(shoulderHalf, shoulderY + 0.2),
                        control1: pt(waistHalf + 0.9, waistY + 8),
                        control2: pt(chestHalf + 1.4, chestY + 2)
                    )
                    trunkP.addQuadCurve(
                        to: pt(neckBaseHalf, shoulderY + 3.6),
                        control: pt((neckBaseHalf + shoulderHalf) * 0.52, shoulderY + 2.8)
                    )
                    trunkP.closeSubpath()

                    paintRegion(trunkP, slug: "trunk", topY: shoulderY + 4, bottomY: crotchY)

                    // Subtle athletic shorts band across pelvis (matching GaitSilhouetteCanvas)
                    var shortsP = Path()
                    let shortsTopY = hipY + 5.0
                    let shortsBotY = crotchY - 6.0
                    shortsP.move(to: pt(-(waistHalf + 0.8), shortsTopY))
                    shortsP.addLine(to: pt(waistHalf + 0.8, shortsTopY))
                    shortsP.addLine(to: pt(hipHalf + 0.5, hipY))
                    shortsP.addLine(to: pt(thighOuter - 0.6, shortsBotY))
                    shortsP.addLine(to: pt(thighInner + 0.8, shortsBotY))
                    shortsP.addLine(to: pt(0, crotchY + 1.5))
                    shortsP.addLine(to: pt(-(thighInner + 0.8), shortsBotY))
                    shortsP.addLine(to: pt(-(thighOuter - 0.6), shortsBotY))
                    shortsP.addLine(to: pt(-(hipHalf + 0.5), hipY))
                    shortsP.closeSubpath()
                    context.fill(
                        shortsP,
                        with: .linearGradient(
                            Gradient(colors: [shortsHi.opacity(0.62), shortsBase.opacity(0.70)]),
                            startPoint: pt(0, shortsTopY),
                            endPoint: pt(0, shortsBotY)
                        )
                    )

                    // Anatomical torso septum lines (clavicles, pectorals, linea alba)
                    var clavicles = Path()
                    clavicles.move(to: pt(-shoulderHalf * 0.72, shoulderY - 1.2))
                    clavicles.addQuadCurve(to: pt(0, shoulderY - 2.6), control: pt(-shoulderHalf * 0.35, shoulderY - 0.2))
                    clavicles.addQuadCurve(to: pt(shoulderHalf * 0.72, shoulderY - 1.2), control: pt(shoulderHalf * 0.35, shoulderY - 0.2))
                    context.stroke(clavicles, with: .color(septumInk), lineWidth: 0.7)

                    var pecs = Path()
                    pecs.move(to: pt(-chestHalf * 0.78, chestY - 1.2))
                    pecs.addQuadCurve(to: pt(-1.2, chestY - 2.0), control: pt(-chestHalf * 0.42, chestY - 4.2))
                    pecs.move(to: pt(chestHalf * 0.78, chestY - 1.2))
                    pecs.addQuadCurve(to: pt(1.2, chestY - 2.0), control: pt(chestHalf * 0.42, chestY - 4.2))
                    context.stroke(pecs, with: .color(septumInk), lineWidth: 0.7)

                    var lineaAlba = Path()
                    lineaAlba.move(to: pt(0, chestY - 3.0))
                    lineaAlba.addLine(to: pt(0, hipY + 6.0))
                    context.stroke(lineaAlba, with: .color(septumInk.opacity(0.65)), lineWidth: 0.6)

                    // 5. HEAD & NECK
                    var neckP = Path()
                    neckP.move(to: pt(-4.5, shoulderY + 2.8))
                    neckP.addLine(to: pt(-3.8, neckTopY + 1.5))
                    neckP.addLine(to: pt(3.8, neckTopY + 1.5))
                    neckP.addLine(to: pt(4.5, shoulderY + 2.8))
                    neckP.closeSubpath()
                    paintRegion(neckP, slug: "head", topY: neckTopY + 2, bottomY: shoulderY + 2)

                    let headRadiusX: CGFloat = 7.4 - 0.5 * fem
                    let headCenterY = neckTopY + 9.2
                    let headRect = CGRect(
                        x: pt(-headRadiusX, headCenterY + 8.8).x,
                        y: pt(-headRadiusX, headCenterY + 8.8).y,
                        width: headRadiusX * 2 * scale,
                        height: 17.6 * scale
                    )
                    let headP = Path(ellipseIn: headRect)
                    paintRegion(headP, slug: "head", topY: crownY, bottomY: neckTopY)

                    // Subtle hair cap silhouette
                    var hairP = Path()
                    hairP.addArc(
                        center: pt(0, headCenterY + 1.8),
                        radius: headRadiusX * scale * 1.01,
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

    private func hitButton(_ slug: String, frame: CGRect) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { selectedRegion = slug }
        } label: {
            Color.clear
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: frame.width, height: frame.height)
        .position(x: frame.midX, y: frame.midY)
        .accessibilityLabel("DXA region \(slug)")
    }
}
