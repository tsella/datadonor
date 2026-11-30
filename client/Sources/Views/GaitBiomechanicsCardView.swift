import SwiftUI
import Charts
import HealthKit

// MARK: - Anatomical Form, Height & Build Profile (HealthKit + User Overrides)

enum GaitBodyForm: String, CaseIterable, Identifiable, Equatable, Sendable, Codable {
    case female
    case male
    case neutral

    var id: String { rawValue }

    var title: String {
        switch self {
        case .female: return "Female"
        case .male: return "Male"
        case .neutral: return "Neutral"
        }
    }

    var shortGlyph: String {
        switch self {
        case .female: return "♀"
        case .male: return "♂"
        case .neutral: return "◐"
        }
    }

    var defaultHeightCm: Double {
        switch self {
        case .female: return 164.0
        case .male: return 177.0
        case .neutral: return 170.0
        }
    }

    /// Continuous `0.0` (male) to `1.0` (female) anatomical interpolation factor.
    var femininityFactor: CGFloat {
        switch self {
        case .male: return 0.0
        case .neutral: return 0.5
        case .female: return 1.0
        }
    }
}

enum GaitBodyBuild: String, CaseIterable, Identifiable, Equatable, Sendable, Codable {
    case lean
    case athletic
    case average
    case broad

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lean: return "Lean"
        case .athletic: return "Athletic"
        case .average: return "Average"
        case .broad: return "Broad"
        }
    }

    var widthScale: CGFloat {
        switch self {
        case .lean: return 0.84
        case .athletic: return 0.98
        case .average: return 1.13
        case .broad: return 1.28
        }
    }

    var muscleDefinition: CGFloat {
        switch self {
        case .lean: return 0.84
        case .athletic: return 1.14
        case .average: return 0.94
        case .broad: return 0.98
        }
    }

    var midsectionDepth: CGFloat {
        switch self {
        case .lean: return 0.0
        case .athletic: return 0.0
        case .average: return 1.8
        case .broad: return 4.0
        }
    }
}

/// Auto-detected body characteristics read from HealthKit (`biologicalSex`, `height`,
/// `bodyMass`, `bodyMassIndex`, and `bodyFatPercentage`).
struct DetectedBodyProfile: Equatable, Sendable, Codable {
    let sex: GaitBodyForm?
    let heightCm: Double?
    let weightKg: Double?
    let bmi: Double?
    let bodyFatPercent: Double?

    static let empty = DetectedBodyProfile(
        sex: nil,
        heightCm: nil,
        weightKg: nil,
        bmi: nil,
        bodyFatPercent: nil
    )

    static func fromHealthReadings(
        sex: GaitBodyForm?,
        heightCm: Double?,
        weightKg: Double?,
        bmi: Double?,
        bodyFatRaw: Double?
    ) -> DetectedBodyProfile {
        let validHeight: Double? = heightCm.flatMap { ($0.isFinite && $0 >= 110 && $0 <= 240) ? $0 : nil }
        let validWeight: Double? = weightKg.flatMap { ($0.isFinite && $0 >= 25 && $0 <= 300) ? $0 : nil }
        let normalizedBodyFat: Double? = bodyFatRaw.flatMap { raw in
            guard raw.isFinite, raw > 0 else { return nil }
            let pct = raw <= 1.0 ? raw * 100.0 : raw
            return (pct >= 2 && pct <= 70) ? pct : nil
        }

        let resolvedBMI: Double? = {
            if let bmi, bmi.isFinite, bmi >= 12, bmi <= 65 {
                return bmi
            }
            if let h = validHeight, let w = validWeight {
                let meters = h / 100.0
                let computed = w / (meters * meters)
                return (computed.isFinite && computed >= 12 && computed <= 65) ? computed : nil
            }
            return nil
        }()

        return DetectedBodyProfile(
            sex: sex,
            heightCm: validHeight,
            weightKg: validWeight,
            bmi: resolvedBMI,
            bodyFatPercent: normalizedBodyFat
        )
    }

    /// Returns a copy enriched with clinical DXA body-fat % (and optional DXA weight fallback)
    /// so Gait, DXA, and Settings profile sheets infer the exact same `GaitBodyBuild`.
    func applying(dexaBodyFatPercent: Double?, dexaWeightKg: Double? = nil) -> DetectedBodyProfile {
        let validDexaFat = dexaBodyFatPercent.flatMap { ($0.isFinite && $0 >= 3 && $0 <= 65) ? $0 : nil }
        let effectiveWeight = weightKg ?? dexaWeightKg
        guard validDexaFat != nil || effectiveWeight != weightKg else { return self }
        return DetectedBodyProfile.fromHealthReadings(
            sex: sex,
            heightCm: heightCm,
            weightKg: effectiveWeight,
            bmi: bmi,
            bodyFatRaw: validDexaFat ?? bodyFatPercent
        )
    }

    /// Infers `GaitBodyBuild` from HealthKit BMI (or weight/height) and body-fat percentage when available.
    var inferredBuild: GaitBodyBuild? {
        guard let bmi else { return nil }
        let isFemale = (sex == .female)
        if let bf = bodyFatPercent {
            let athleticFatCeiling = isFemale ? 25.0 : 18.0
            if bmi >= 20.0 && bmi <= 27.5 && bf <= athleticFatCeiling {
                return .athletic
            }
        }
        if bmi < 20.3 {
            return .lean
        } else if bmi < 24.5 {
            return .athletic
        } else if bmi < 28.5 {
            return .average
        } else {
            return .broad
        }
    }
}

/// User-configurable overrides stored in `@AppStorage` (`"auto"` / `0` defers to HealthKit).
struct GaitProfileOverrides: Equatable, Sendable {
    static let formStorageKey = "gaitBodyFormOverride"
    static let buildStorageKey = "gaitBodyBuildOverride"
    static let heightStorageKey = "gaitBodyHeightCmOverride"
    static let weightStorageKey = "gaitBodyWeightKgOverride"

    var formOverride: GaitBodyForm?
    var buildOverride: GaitBodyBuild?
    var heightCmOverride: Double?
    var weightKgOverride: Double?

    init(
        formRaw: String = "auto",
        buildRaw: String = "auto",
        heightCmRaw: Double = 0,
        weightKgRaw: Double = 0
    ) {
        self.formOverride = formRaw == "auto" ? nil : GaitBodyForm(rawValue: formRaw)
        self.buildOverride = buildRaw == "auto" ? nil : GaitBodyBuild(rawValue: buildRaw)
        self.heightCmOverride = (heightCmRaw.isFinite && heightCmRaw >= 140 && heightCmRaw <= 210)
            ? heightCmRaw
            : nil
        self.weightKgOverride = (weightKgRaw.isFinite && weightKgRaw >= 35 && weightKgRaw <= 220)
            ? weightKgRaw
            : nil
    }

    var formRawValue: String { formOverride?.rawValue ?? "auto" }
    var buildRawValue: String { buildOverride?.rawValue ?? "auto" }
    var heightRawValue: Double { heightCmOverride ?? 0 }
    var weightRawValue: Double { weightKgOverride ?? 0 }

    var hasAnyOverride: Bool {
        formOverride != nil || buildOverride != nil || heightCmOverride != nil || weightKgOverride != nil
    }

    mutating func resetToHealthData() {
        formOverride = nil
        buildOverride = nil
        heightCmOverride = nil
        weightKgOverride = nil
    }
}

/// Concrete anatomical morph parameters driving `GaitSilhouetteCanvas`.
struct ResolvedGaitBodyProfile: Equatable, Sendable {
    let form: GaitBodyForm
    let build: GaitBodyBuild
    let heightCm: Double
    let weightKg: Double?
    let formIsFromHealth: Bool
    let buildIsFromHealth: Bool
    let heightIsFromHealth: Bool
    let weightIsFromHealth: Bool
    let hasAnyOverride: Bool

    /// Normalized stature in `-1.0 ... +1.0` centered around `170 cm`.
    var statureNormalized: CGFloat {
        CGFloat(min(1.0, max(-1.0, (heightCm - 170.0) / 35.0)))
    }

    /// Tall individuals have longer femur/tibia/humerus relative to cranium height (~7.3 to ~8.2 heads).
    var limbLengthScale: CGFloat {
        1.0 + statureNormalized * 0.14
    }

    var torsoLengthScale: CGFloat {
        1.0 + statureNormalized * 0.075
    }

    var badgeSummaryText: String {
        let cm = Int(heightCm.rounded())
        if let weightKg {
            return "\(form.title) · \(cm) cm · \(Self.formatCompactWeight(weightKg)) · \(build.title)"
        }
        return "\(form.title) · \(cm) cm · \(build.title)"
    }

    var compactStageLabel: String {
        let cm = Int(heightCm.rounded())
        if let weightKg {
            return "\(form.shortGlyph) \(cm)cm · \(Self.formatCompactWeight(weightKg)) · \(build.title)"
        }
        return "\(form.shortGlyph) \(cm)cm · \(build.title)"
    }

    static func formatCompactWeight(_ kg: Double) -> String {
        let roundedHalf = (kg * 2.0).rounded() / 2.0
        if abs(roundedHalf - roundedHalf.rounded()) < 0.05 {
            return "\(Int(roundedHalf.rounded())) kg"
        }
        return String(format: "%.1f kg", roundedHalf)
    }

    static func formatHeightWithImperial(_ cm: Double) -> String {
        let roundedCm = Int(cm.rounded())
        let totalInches = Int((cm / 2.54).rounded())
        let feet = totalInches / 12
        let inches = totalInches % 12
        return "\(roundedCm) cm (\(feet)'\(inches)\")"
    }

    static func formatWeightWithImperial(_ kg: Double) -> String {
        let lbs = Int((kg * 2.20462262).rounded())
        return "\(formatCompactWeight(kg)) (\(lbs) lb)"
    }

    static func resolve(
        detected: DetectedBodyProfile,
        overrides: GaitProfileOverrides
    ) -> ResolvedGaitBodyProfile {
        let resolvedForm = overrides.formOverride ?? detected.sex ?? .neutral
        let rawHeight = overrides.heightCmOverride ?? detected.heightCm ?? resolvedForm.defaultHeightCm
        let clampedHeight = min(210.0, max(140.0, rawHeight))
        let resolvedWeight: Double? = (overrides.weightKgOverride ?? detected.weightKg)
            .map { min(220.0, max(35.0, $0)) }

        // If build is on Auto and user overrode weight/height (or HealthKit lacked BMI),
        // re-infer build from the effective height + weight so the stencil morphs live.
        let autoInferredBuild: GaitBodyBuild? = {
            if overrides.weightKgOverride == nil && overrides.heightCmOverride == nil,
               let detectedBuild = detected.inferredBuild {
                return detectedBuild
            }
            if let w = resolvedWeight {
                let eff = DetectedBodyProfile.fromHealthReadings(
                    sex: resolvedForm,
                    heightCm: clampedHeight,
                    weightKg: w,
                    bmi: nil,
                    bodyFatRaw: detected.bodyFatPercent
                )
                return eff.inferredBuild
            }
            return detected.inferredBuild
        }()

        let resolvedBuild = overrides.buildOverride ?? autoInferredBuild ?? .athletic

        return ResolvedGaitBodyProfile(
            form: resolvedForm,
            build: resolvedBuild,
            heightCm: clampedHeight,
            weightKg: resolvedWeight,
            formIsFromHealth: overrides.formOverride == nil && detected.sex != nil,
            buildIsFromHealth: overrides.buildOverride == nil && autoInferredBuild != nil,
            heightIsFromHealth: overrides.heightCmOverride == nil && detected.heightCm != nil,
            weightIsFromHealth: overrides.weightKgOverride == nil && detected.weightKg != nil,
            hasAnyOverride: overrides.hasAnyOverride
        )
    }
}

enum GaitZoneTier: String, Equatable, Sendable, Codable {
    case optimal
    case fair
    case caution
    case noData

    var label: String {
        switch self {
        case .optimal: return "Optimal"
        case .fair: return "Watch"
        case .caution: return "Elevated"
        case .noData: return "No data"
        }
    }

    var color: Color {
        switch self {
        case .optimal: return AppTheme.Colors.emerald
        case .fair: return AppTheme.Colors.ochre
        case .caution: return AppTheme.Colors.coral
        case .noData: return AppTheme.Colors.slateTeal
        }
    }

    var severity: Int {
        switch self {
        case .noData: return 0
        case .optimal: return 1
        case .fair: return 2
        case .caution: return 3
        }
    }
}

enum GaitMetricKind: String, CaseIterable, Identifiable, Equatable, Sendable, Codable {
    case steadiness
    case asymmetry
    case speed
    case stepLength
    case doubleSupport

    var id: String { rawValue }

    var title: String {
        switch self {
        case .steadiness: return "Steadiness"
        case .asymmetry: return "Asymmetry"
        case .speed: return "Walk Speed"
        case .stepLength: return "Step Length"
        case .doubleSupport: return "Double Support"
        }
    }

    var bodyZoneName: String {
        switch self {
        case .steadiness: return "Core & Posture"
        case .asymmetry: return "Pelvis & Balance"
        case .speed: return "Forward Pace"
        case .stepLength: return "Stride Arc"
        case .doubleSupport: return "Foot Contact"
        }
    }

    var icon: String {
        switch self {
        case .steadiness: return "figure.stand"
        case .asymmetry: return "scale.3d"
        case .speed: return "gauge.with.dots.needle.67percent"
        case .stepLength: return "ruler"
        case .doubleSupport: return "shoeprints.fill"
        }
    }

    var higherIsBetter: Bool {
        switch self {
        case .steadiness, .speed, .stepLength: return true
        case .asymmetry, .doubleSupport: return false
        }
    }

    func formatValue(_ value: Double) -> String {
        switch self {
        case .steadiness: return "\(Int(value.rounded()))%"
        case .asymmetry: return String(format: "%.1f%%", value)
        case .speed: return String(format: "%.2f m/s", value)
        case .stepLength: return "\(Int(value.rounded())) cm"
        case .doubleSupport: return String(format: "%.0f%%", value)
        }
    }

    func formatAxisValue(_ value: Double) -> String {
        switch self {
        case .steadiness, .stepLength, .doubleSupport:
            return "\(Int(value.rounded()))"
        case .asymmetry:
            return String(format: "%.1f", value)
        case .speed:
            return String(format: "%.1f", value)
        }
    }

    func formatDelta(_ delta: Double) -> String {
        switch self {
        case .speed:
            let r = (delta * 100).rounded() / 100
            if r == 0 { return "0.00 m/s" }
            return String(format: "%@%.2f m/s", r > 0 ? "+" : "", r)
        case .asymmetry:
            let r = (delta * 10).rounded() / 10
            if r == 0 { return "0.0%" }
            return String(format: "%@%.1f%%", r > 0 ? "+" : "", r)
        case .stepLength:
            let r = Int(delta.rounded())
            if r == 0 { return "0 cm" }
            return "\(r > 0 ? "+" : "")\(r) cm"
        case .steadiness, .doubleSupport:
            let r = Int(delta.rounded())
            if r == 0 { return "0%" }
            return "\(r > 0 ? "+" : "")\(r)%"
        }
    }
}

struct GaitMetricStatus: Equatable, Sendable, Codable {
    let kind: GaitMetricKind
    let value: Double?
    let formattedValue: String
    let tier: GaitZoneTier
    let statusText: String
    let sampleCount: Int
}

struct GaitBiomechanics30dSummary: Equatable, Sendable, Codable {
    let windowStart: Date
    let windowEnd: Date
    let steadiness: GaitMetricStatus
    let asymmetry: GaitMetricStatus
    let speed: GaitMetricStatus
    let stepLength: GaitMetricStatus
    let doubleSupport: GaitMetricStatus
    let speedSeries: CardioSeriesSummary
    let stepLengthSeries: CardioSeriesSummary
    let overallTier: GaitZoneTier
    let availableMetricCount: Int
    /// Normalized visual torso/pelvis inclination in `0...1` driven by asymmetry & steadiness.
    let visualInclination: Double
    let insight: String
    let detectedBodyProfile: DetectedBodyProfile

    init(
        windowStart: Date,
        windowEnd: Date,
        steadiness: GaitMetricStatus,
        asymmetry: GaitMetricStatus,
        speed: GaitMetricStatus,
        stepLength: GaitMetricStatus,
        doubleSupport: GaitMetricStatus,
        speedSeries: CardioSeriesSummary,
        stepLengthSeries: CardioSeriesSummary,
        overallTier: GaitZoneTier,
        availableMetricCount: Int,
        visualInclination: Double,
        insight: String,
        detectedBodyProfile: DetectedBodyProfile = .empty
    ) {
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.steadiness = steadiness
        self.asymmetry = asymmetry
        self.speed = speed
        self.stepLength = stepLength
        self.doubleSupport = doubleSupport
        self.speedSeries = speedSeries
        self.stepLengthSeries = stepLengthSeries
        self.overallTier = overallTier
        self.availableMetricCount = availableMetricCount
        self.visualInclination = visualInclination
        self.insight = insight
        self.detectedBodyProfile = detectedBodyProfile
    }

    var hasAnyData: Bool { availableMetricCount > 0 }

    var allMetrics: [GaitMetricStatus] {
        [steadiness, asymmetry, speed, stepLength, doubleSupport]
    }

    func metric(for kind: GaitMetricKind) -> GaitMetricStatus {
        switch kind {
        case .steadiness: return steadiness
        case .asymmetry: return asymmetry
        case .speed: return speed
        case .stepLength: return stepLength
        case .doubleSupport: return doubleSupport
        }
    }

    var overallBadgeText: String {
        switch overallTier {
        case .optimal: return "Balanced"
        case .fair: return "Mild Drift"
        case .caution: return "Check Gait"
        case .noData: return "No Data"
        }
    }

    static func build(
        walkingSpeed30d: [TimedQuantitySample],
        stepLength30d: [TimedQuantitySample],
        asymmetry30d: [TimedQuantitySample],
        doubleSupport30d: [TimedQuantitySample],
        steadiness30d: [TimedQuantitySample],
        detectedBodyProfile: DetectedBodyProfile = .empty,
        windowEnd: Date
    ) -> GaitBiomechanics30dSummary {
        let start30d = windowEnd.addingTimeInterval(-30 * 24 * 60 * 60)
        let start7d = windowEnd.addingTimeInterval(-7 * 24 * 60 * 60)

        // Apple Walking Steadiness is already a multi-week rolling score -> use latest valid reading.
        let validSteadiness = steadiness30d
            .filter { $0.value.isFinite && $0.date >= start30d && $0.date <= windowEnd && $0.value > 0 }
            .sorted { $0.date < $1.date }
        let steadinessPct: Double? = validSteadiness.last.map { $0.value <= 1.0 ? $0.value * 100.0 : $0.value }
        let steadinessStatus: GaitMetricStatus = {
            guard let pct = steadinessPct else {
                return GaitMetricStatus(
                    kind: .steadiness, value: nil, formattedValue: "—",
                    tier: .noData, statusText: "No data", sampleCount: 0
                )
            }
            let tier: GaitZoneTier
            let text: String
            if pct >= 75 {
                tier = .optimal
                text = "Steady"
            } else if pct >= 50 {
                tier = .fair
                text = "Low"
            } else {
                tier = .caution
                text = "Very Low"
            }
            return GaitMetricStatus(
                kind: .steadiness,
                value: pct,
                formattedValue: "\(Int(pct.rounded()))%",
                tier: tier,
                statusText: text,
                sampleCount: validSteadiness.count
            )
        }()

        // For per-walk metrics, prefer 7-day smoothed mean when available, else 30-day mean.
        let (asymVal, asymCount) = recentSmoothedMean(
            samples: asymmetry30d, start30d: start30d, start7d: start7d, end: windowEnd, allowZero: true
        )
        let asymPct = asymVal.map { $0 <= 1.0 ? $0 * 100.0 : $0 }
        let asymmetryStatus: GaitMetricStatus = {
            guard let pct = asymPct else {
                return GaitMetricStatus(
                    kind: .asymmetry, value: nil, formattedValue: "—",
                    tier: .noData, statusText: "No data", sampleCount: 0
                )
            }
            let tier: GaitZoneTier
            let text: String
            if pct < 3.0 {
                tier = .optimal
                text = "Balanced"
            } else if pct <= 6.0 {
                tier = .fair
                text = "Slight tilt"
            } else {
                tier = .caution
                text = "Asymmetric"
            }
            return GaitMetricStatus(
                kind: .asymmetry,
                value: pct,
                formattedValue: String(format: "%.1f%%", pct),
                tier: tier,
                statusText: text,
                sampleCount: asymCount
            )
        }()

        let (speedVal, speedCount) = recentSmoothedMean(
            samples: walkingSpeed30d, start30d: start30d, start7d: start7d, end: windowEnd, allowZero: false
        )
        let speedStatus: GaitMetricStatus = {
            guard let mps = speedVal else {
                return GaitMetricStatus(
                    kind: .speed, value: nil, formattedValue: "—",
                    tier: .noData, statusText: "No data", sampleCount: 0
                )
            }
            let tier: GaitZoneTier
            let text: String
            if mps >= 1.25 {
                tier = .optimal
                text = "Brisk"
            } else if mps >= 1.00 {
                tier = .fair
                text = "Moderate"
            } else {
                tier = .caution
                text = "Slow"
            }
            return GaitMetricStatus(
                kind: .speed,
                value: mps,
                formattedValue: String(format: "%.2f m/s", mps),
                tier: tier,
                statusText: text,
                sampleCount: speedCount
            )
        }()

        let (stepMeters, stepCount) = recentSmoothedMean(
            samples: stepLength30d, start30d: start30d, start7d: start7d, end: windowEnd, allowZero: false
        )
        let stepCm = stepMeters.map { $0 < 3.0 ? $0 * 100.0 : $0 }
        let stepLengthStatus: GaitMetricStatus = {
            guard let cm = stepCm else {
                return GaitMetricStatus(
                    kind: .stepLength, value: nil, formattedValue: "—",
                    tier: .noData, statusText: "No data", sampleCount: 0
                )
            }
            let tier: GaitZoneTier
            let text: String
            if cm >= 65 {
                tier = .optimal
                text = "Full stride"
            } else if cm >= 52 {
                tier = .fair
                text = "Shorter"
            } else {
                tier = .caution
                text = "Short stride"
            }
            return GaitMetricStatus(
                kind: .stepLength,
                value: cm,
                formattedValue: "\(Int(cm.rounded())) cm",
                tier: tier,
                statusText: text,
                sampleCount: stepCount
            )
        }()

        let (dsVal, dsCount) = recentSmoothedMean(
            samples: doubleSupport30d, start30d: start30d, start7d: start7d, end: windowEnd, allowZero: false
        )
        let dsPct = dsVal.map { $0 <= 1.0 ? $0 * 100.0 : $0 }
        let doubleSupportStatus: GaitMetricStatus = {
            guard let pct = dsPct else {
                return GaitMetricStatus(
                    kind: .doubleSupport, value: nil, formattedValue: "—",
                    tier: .noData, statusText: "No data", sampleCount: 0
                )
            }
            let tier: GaitZoneTier
            let text: String
            if pct <= 30.0 {
                tier = .optimal
                text = "Light"
            } else if pct <= 34.0 {
                tier = .fair
                text = "Guarded"
            } else {
                tier = .caution
                text = "Heavy"
            }
            return GaitMetricStatus(
                kind: .doubleSupport,
                value: pct,
                formattedValue: String(format: "%.0f%%", pct),
                tier: tier,
                statusText: text,
                sampleCount: dsCount
            )
        }()

        let all = [steadinessStatus, asymmetryStatus, speedStatus, stepLengthStatus, doubleSupportStatus]
        let available = all.filter { $0.tier != .noData }
        let worst = available.max { $0.tier.severity < $1.tier.severity }?.tier ?? .noData

        // Normalized inclination indicator (0 = upright/symmetric, 1 = pronounced lean/asymmetry).
        let asymFactor = min(1.0, max(0.0, (asymPct ?? 0) / 10.0))
        let steadinessFactor = steadinessPct.map { min(1.0, max(0.0, (100.0 - $0) / 60.0)) } ?? 0.0
        let inclination = max(asymFactor, steadinessFactor * 0.75)

        let insight: String
        if available.isEmpty {
            insight = "Carry your iPhone while walking to capture gait & stride biomechanics."
        } else {
            let flagged = available.filter { $0.tier == .caution || $0.tier == .fair }
            if flagged.isEmpty {
                insight = "Balanced stride and steady gait across \(available.count) metrics."
            } else if flagged.count == 1 {
                let m = flagged[0]
                insight = "\(m.kind.title) is \(m.statusText.lowercased()) (\(m.formattedValue)) — tap a zone to inspect."
            } else {
                let names = flagged.prefix(2).map(\.kind.title).joined(separator: " & ")
                insight = "\(names) show mild inclination drift over the last 30 days."
            }
        }

        let speedSeries = CardioSeriesSummary.build(
            samples: walkingSpeed30d,
            windowStart: start30d,
            windowEnd: windowEnd,
            stepPadding: 0.15,
            defaultRange: 0.8...1.8
        )
        let normalizedStepSamples = stepLength30d.map { sample in
            let cm = sample.value < 3.0 ? sample.value * 100.0 : sample.value
            return TimedQuantitySample(date: sample.date, value: cm)
        }
        let stepLengthSeries = CardioSeriesSummary.build(
            samples: normalizedStepSamples,
            windowStart: start30d,
            windowEnd: windowEnd,
            stepPadding: 5,
            defaultRange: 45...90
        )

        return GaitBiomechanics30dSummary(
            windowStart: start30d,
            windowEnd: windowEnd,
            steadiness: steadinessStatus,
            asymmetry: asymmetryStatus,
            speed: speedStatus,
            stepLength: stepLengthStatus,
            doubleSupport: doubleSupportStatus,
            speedSeries: speedSeries,
            stepLengthSeries: stepLengthSeries,
            overallTier: worst,
            availableMetricCount: available.count,
            visualInclination: inclination,
            insight: insight,
            detectedBodyProfile: detectedBodyProfile
        )
    }

    private static func recentSmoothedMean(
        samples: [TimedQuantitySample],
        start30d: Date,
        start7d: Date,
        end: Date,
        allowZero: Bool
    ) -> (Double?, Int) {
        let in30 = samples.filter {
            $0.value.isFinite && $0.date >= start30d && $0.date <= end && (allowZero ? $0.value >= 0 : $0.value > 0)
        }
        guard !in30.isEmpty else { return (nil, 0) }
        let in7 = in30.filter { $0.date >= start7d }
        let pool = in7.isEmpty ? in30 : in7
        let mean = pool.reduce(0) { $0 + $1.value } / Double(pool.count)
        return (mean, in30.count)
    }
}

struct GaitBiomechanicsCardView: View {
    let summary: GaitBiomechanics30dSummary?
    let isAuthorized: Bool
    let isLoading: Bool
    var vitalsStore: HealthVitalsStore? = nil
    var healthStore: HKHealthStore? = nil
    var dexaBodyFatPercent: Double? = nil

    @AppStorage("cardCollapsed_gait") private var isCollapsed = false
    @AppStorage(GaitProfileOverrides.formStorageKey) private var formOverrideRaw = "auto"
    @AppStorage(GaitProfileOverrides.buildStorageKey) private var buildOverrideRaw = "auto"
    @AppStorage(GaitProfileOverrides.heightStorageKey) private var heightOverrideCmRaw: Double = 0
    @AppStorage(GaitProfileOverrides.weightStorageKey) private var weightOverrideKgRaw: Double = 0
    @State private var focusedMetric: GaitMetricKind?
    @State private var isShowingProfileSheet = false
    @State private var selectedSpeedPoint: CardioMetricPoint?
    @State private var selectedStepPoint: CardioMetricPoint?
    @State private var scale: ChartTimeScale = .month
    @State private var periodOffset: Int = 0
    @State private var comparisonMode: PeriodComparisonMode = .off
    @State private var explorerSummary: ComparisonMetricSummary?
    @State private var isExplorerLoading = false
    @State private var selectedExplorerPoint: TimeSeriesBucketPoint?

    private var overridesBinding: Binding<GaitProfileOverrides> {
        Binding(
            get: {
                GaitProfileOverrides(
                    formRaw: formOverrideRaw,
                    buildRaw: buildOverrideRaw,
                    heightCmRaw: heightOverrideCmRaw,
                    weightKgRaw: weightOverrideKgRaw
                )
            },
            set: { updated in
                formOverrideRaw = updated.formRawValue
                buildOverrideRaw = updated.buildRawValue
                heightOverrideCmRaw = updated.heightRawValue
                weightOverrideKgRaw = updated.weightRawValue
            }
        )
    }

    private var effectiveDetectedProfile: DetectedBodyProfile {
        (summary?.detectedBodyProfile ?? .empty).applying(dexaBodyFatPercent: dexaBodyFatPercent)
    }

    private var resolvedBodyProfile: ResolvedGaitBodyProfile {
        ResolvedGaitBodyProfile.resolve(
            detected: effectiveDetectedProfile,
            overrides: overridesBinding.wrappedValue
        )
    }

    private var activeChartMetric: GaitMetricKind {
        focusedMetric ?? .speed
    }

    private var isDefaultDualChartMode: Bool {
        scale == .month && periodOffset == 0 && comparisonMode == .off && focusedMetric == nil
    }

    private var resolvedWindow: ResolvedPeriodWindow {
        ResolvedPeriodWindow.resolve(
            scale: scale,
            periodOffset: periodOffset,
            comparison: comparisonMode
        )
    }

    private var queryTaskKey: String {
        "\(activeChartMetric.rawValue)|\(isDefaultDualChartMode)|\(scale.rawValue)|\(periodOffset)|\(comparisonMode.rawValue)|\(isAuthorized)"
    }

    var body: some View {
        let window = explorerSummary?.window ?? resolvedWindow
        let chartKind = activeChartMetric

        CollapsibleCard(isCollapsed: $isCollapsed, accessibilityTitle: "Gait & Biomechanics") {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: "figure.walk")
                        .font(.subheadline)
                        .foregroundColor(AppTheme.Colors.teal)
                    Text("Gait & Biomechanics")
                        .font(.system(.headline, design: .rounded))
                        .foregroundColor(.primary)
                }

                Text(subtitleText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        } headerTrailing: {
            if let summary, summary.hasAnyData {
                Text(summary.overallBadgeText)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(summary.overallTier.color)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(summary.overallTier.color.opacity(0.14))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(summary.overallTier.color.opacity(0.32), lineWidth: 0.75)
                    )
                    .padding(.top, 2)
            }
        } content: {
            if !isAuthorized {
                Text("Grant Health access to visualize walking symmetry, steadiness, stride length, and biomechanics.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else if let summary, summary.hasAnyData {
                silhouetteStage(summary)

                metricGrid(summary)

                PeriodComparisonBar(
                    scale: $scale,
                    periodOffset: $periodOffset,
                    comparisonMode: $comparisonMode,
                    window: window,
                    accent: AppTheme.Colors.teal,
                    deltaBadgeText: explorerDeltaText(kind: chartKind, window: window),
                    deltaBadgeColor: explorerDeltaColor(kind: chartKind)
                )

                if isDefaultDualChartMode {
                    if !summary.speedSeries.isEmpty || !summary.stepLengthSeries.isEmpty {
                        VStack(spacing: 10) {
                            if !summary.speedSeries.isEmpty {
                                gaitTrendRow(
                                    title: "Walk Speed",
                                    icon: GaitMetricKind.speed.icon,
                                    tint: summary.speed.tier.color,
                                    series: summary.speedSeries,
                                    windowStart: summary.windowStart,
                                    windowEnd: summary.windowEnd,
                                    selectedPoint: $selectedSpeedPoint,
                                    formatValue: { String(format: "%.2f m/s", $0) },
                                    formatAxis: { String(format: "%.1f", $0) },
                                    formatDelta: { delta in
                                        let r = (delta * 100).rounded() / 100
                                        if r == 0 { return "0.00" }
                                        return String(format: "%@%.2f m/s", r > 0 ? "+" : "", r)
                                    }
                                )
                            }

                            if !summary.stepLengthSeries.isEmpty {
                                gaitTrendRow(
                                    title: "Step Length",
                                    icon: GaitMetricKind.stepLength.icon,
                                    tint: summary.stepLength.tier.color,
                                    series: summary.stepLengthSeries,
                                    windowStart: summary.windowStart,
                                    windowEnd: summary.windowEnd,
                                    selectedPoint: $selectedStepPoint,
                                    formatValue: { "\(Int($0.rounded())) cm" },
                                    formatAxis: { "\(Int($0.rounded()))" },
                                    formatDelta: { delta in
                                        let r = Int(delta.rounded())
                                        if r == 0 { return "0 cm" }
                                        return "\(r > 0 ? "+" : "")\(r) cm"
                                    }
                                )
                            }
                        }
                    }
                } else if let explorer = explorerSummary, !explorer.isEmpty {
                    let metricTint = summary.metric(for: chartKind).tier == .noData
                        ? AppTheme.Colors.teal
                        : summary.metric(for: chartKind).tier.color
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: chartKind.icon)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(metricTint)
                            Text(chartKind.title)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundColor(.primary)
                            Text("· \(window.primaryShortLabel)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Spacer()
                            if let pt = selectedExplorerPoint {
                                let dStr = MultiScaleComparisonLineChart.formatPointDate(pt.originalDate, scale: window.scale)
                                Text("\(dStr) · \(chartKind.formatValue(pt.value))")
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundColor(metricTint)
                                    .monospacedDigit()
                            } else if let avg = explorer.primaryAverage {
                                Text("Avg \(chartKind.formatValue(avg))")
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundColor(.secondary)
                                    .monospacedDigit()
                            }
                        }

                        MultiScaleComparisonLineChart(
                            summary: explorer,
                            seriesTitle: chartKind.title,
                            accent: metricTint,
                            formatValue: { chartKind.formatValue($0) },
                            formatAxisValue: { chartKind.formatAxisValue($0) },
                            selectedPoint: $selectedExplorerPoint
                        )
                        .frame(height: 155)
                    }
                } else if isExplorerLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                            .padding(.vertical, 28)
                        Spacer()
                    }
                } else {
                    Text("No \(chartKind.title) readings in \(window.primaryLabel.lowercased()).")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                }

                HStack(spacing: 12) {
                    zoneLegend(color: AppTheme.Colors.emerald, label: "Optimal")
                    zoneLegend(color: AppTheme.Colors.ochre, label: "Watch")
                    zoneLegend(color: AppTheme.Colors.coral, label: "Elevated")
                    Spacer(minLength: 4)
                    Text(focusedMetric == nil ? "Tap zone to inspect" : "Tap zone to reset")
                        .font(.caption2)
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(1)
                }
                .padding(.top, 2)
            } else if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .padding(.vertical, 48)
                    Spacer()
                }
            } else {
                Text("No walking gait or biomechanics data recorded in the last 30 days.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 36)
            }
        }
        .onChange(of: queryTaskKey) {
            selectedExplorerPoint = nil
        }
        .sheet(isPresented: $isShowingProfileSheet) {
            GaitBodyProfileSheet(
                detected: summary?.detectedBodyProfile ?? .empty,
                summaryPreview: summary,
                overrides: overridesBinding
            )
            .presentationDetents([.medium, .large])
        }
        .task(id: queryTaskKey) {
            guard isAuthorized, !isDefaultDualChartMode,
                  let vitalsStore, let healthStore else {
                explorerSummary = nil
                isExplorerLoading = false
                return
            }
            isExplorerLoading = true
            let win = resolvedWindow
            let loaded = await vitalsStore.loadGaitComparison(
                healthStore: healthStore,
                kind: activeChartMetric,
                window: win
            )
            guard !Task.isCancelled else { return }
            withAnimation(AppTheme.Animations.chartUpdate) {
                explorerSummary = loaded
                isExplorerLoading = false
            }
        }
    }

    private func explorerDeltaText(kind: GaitMetricKind, window: ResolvedPeriodWindow) -> String? {
        guard !isDefaultDualChartMode, let delta = explorerSummary?.delta else { return nil }
        if window.hasComparison, let compShort = window.comparisonShortLabel {
            return "\(kind.formatDelta(delta)) vs \(compShort)"
        }
        return "\(kind.formatDelta(delta)) \(window.primaryShortLabel)"
    }

    private func explorerDeltaColor(kind: GaitMetricKind) -> Color {
        guard !isDefaultDualChartMode, let delta = explorerSummary?.delta else { return .secondary }
        let threshold: Double = kind == .speed ? 0.02 : 0.5
        if abs(delta) < threshold { return .secondary }
        let improved = kind.higherIsBetter ? (delta > 0) : (delta < 0)
        return improved ? AppTheme.Colors.emerald : AppTheme.Colors.coral
    }

    private var subtitleText: String {
        if let kind = focusedMetric, let status = summary?.metric(for: kind) {
            return "\(kind.bodyZoneName) · \(kind.title): \(status.formattedValue) (\(status.statusText))"
        }
        return summary?.insight ?? "30-day walking biomechanics"
    }

    // MARK: - Interactive Biomechanical Stencil Stage

    private func silhouetteStage(_ data: GaitBiomechanics30dSummary) -> some View {
        let profile = resolvedBodyProfile

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                .fill(AppTheme.Colors.insetSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                )

            GaitSilhouetteCanvas(
                summary: data,
                bodyProfile: profile,
                focusedMetric: focusedMetric
            )
            .frame(height: 214)
            .padding(.horizontal, 6)

            VStack {
                // Top corner live zone annotation badges
                HStack {
                    if let kind = focusedMetric {
                        let status = data.metric(for: kind)
                        stageBadge(
                            icon: kind.icon,
                            text: "\(kind.bodyZoneName) · \(status.formattedValue)",
                            tint: status.tier.color
                        )
                    } else {
                        stageBadge(
                            icon: "scale.3d",
                            text: "Tilt \(data.asymmetry.formattedValue)",
                            tint: data.asymmetry.tier.color
                        )
                    }
                    Spacer()
                    if data.stepLength.value != nil {
                        stageBadge(
                            icon: "ruler",
                            text: "Stride \(data.stepLength.formattedValue)",
                            tint: data.stepLength.tier.color
                        )
                    }
                }

                Spacer()

                // Bottom-left body-profile selector pill (HealthKit auto-detected or user override)
                HStack {
                    Button {
                        isShowingProfileSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "figure.stand")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(profile.hasAnyOverride ? AppTheme.Colors.teal : .secondary)
                            Text(profile.compactStageLabel)
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundColor(.primary.opacity(0.86))
                                .monospacedDigit()
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(AppTheme.Colors.cardSurface.opacity(0.92))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    profile.hasAnyOverride ? AppTheme.Colors.teal.opacity(0.42) : AppTheme.Colors.subtleBorder,
                                    lineWidth: 0.75
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Customize gait body form, height, and build: \(profile.badgeSummaryText)")

                    Spacer()
                }
            }
            .padding(10)
        }
        .frame(height: 220)
        .animation(AppTheme.Animations.chartUpdate, value: focusedMetric)
        .animation(AppTheme.Animations.chartUpdate, value: profile)
    }

    private func stageBadge(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(tint)
            Text(text)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(.primary.opacity(0.85))
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(AppTheme.Colors.cardSurface.opacity(0.92))
        )
        .overlay(
            Capsule()
                .strokeBorder(tint.opacity(0.32), lineWidth: 0.75)
        )
    }

    // MARK: - Metric Selector Grid

    private func metricGrid(_ data: GaitBiomechanics30dSummary) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                gaitTile(data.steadiness)
                gaitTile(data.asymmetry)
            }
            HStack(spacing: 8) {
                gaitTile(data.speed)
                gaitTile(data.stepLength)
                gaitTile(data.doubleSupport)
            }
        }
    }

    private func gaitTile(_ status: GaitMetricStatus) -> some View {
        let isFocused = (focusedMetric == status.kind)
        let isDimmed = (focusedMetric != nil && !isFocused)
        let tint = status.tier.color

        return Button {
            withAnimation(AppTheme.Animations.collapse) {
                focusedMetric = isFocused ? nil : status.kind
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(status.tier == .noData ? Color.secondary.opacity(0.35) : tint)
                        .frame(width: 6, height: 6)
                    Text(status.kind.title)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.primary.opacity(0.82))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }

                Text(status.formattedValue)
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundColor(.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(status.statusText)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundColor(status.tier == .noData ? .secondary : tint)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Layout.chipCornerRadius, style: .continuous)
                    .fill(isFocused ? tint.opacity(0.16) : AppTheme.Colors.insetSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Layout.chipCornerRadius, style: .continuous)
                    .strokeBorder(isFocused ? tint.opacity(0.55) : AppTheme.Colors.cardBorder, lineWidth: isFocused ? 1.25 : 1)
            )
            .opacity(isDimmed ? 0.55 : 1.0)
        }
        .buttonStyle(.plain)
    }

    private func gaitTrendRow(
        title: String,
        icon: String,
        tint: Color,
        series: CardioSeriesSummary,
        windowStart: Date,
        windowEnd: Date,
        selectedPoint: Binding<CardioMetricPoint?>,
        formatValue: @escaping (Double) -> String,
        formatAxis: @escaping (Double) -> String,
        formatDelta: @escaping (Double) -> String
    ) -> some View {
        let activePoint = selectedPoint.wrappedValue
        let yFloor = series.yAxisDomain.lowerBound

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tint)
                Text(title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(.primary)
                Text("· 30d")
                    .font(.caption2)
                    .foregroundColor(.secondary)

                Spacer()

                if let pt = activePoint {
                    Text("\(pt.date.formatted(.dateTime.month(.abbreviated).day())) · \(formatValue(pt.value))")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(tint)
                        .monospacedDigit()
                } else if let delta = series.delta {
                    Text(formatDelta(delta))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(delta >= 0 ? AppTheme.Colors.emerald : AppTheme.Colors.coral)
                        .monospacedDigit()
                } else if let latest = series.latest {
                    Text(formatValue(latest))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }

            Chart {
                if series.points.count >= 2 {
                    ForEach(series.points) { point in
                        AreaMark(
                            x: .value("Date", point.date),
                            yStart: .value("Floor", yFloor),
                            yEnd: .value(title, point.value)
                        )
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(AppTheme.Colors.trendAreaGradient(for: tint))
                    }
                }

                if let avg = series.average {
                    RuleMark(y: .value("30d Avg", avg))
                        .foregroundStyle(AppTheme.Colors.slateTeal.opacity(0.60))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }

                if series.points.count >= 2 {
                    ForEach(series.points) { point in
                        LineMark(
                            x: .value("Date", point.date),
                            y: .value(title, point.value)
                        )
                        .foregroundStyle(tint)
                        .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.catmullRom)
                    }
                }

                ForEach(series.points) { point in
                    let isSelected = (activePoint?.id == point.id)
                    PointMark(
                        x: .value("Date", point.date),
                        y: .value(title, point.value)
                    )
                    .foregroundStyle(isSelected ? AppTheme.Colors.cardSurface : tint)
                    .symbolSize(isSelected ? 70 : 18)

                    if isSelected {
                        PointMark(
                            x: .value("Date", point.date),
                            y: .value(title, point.value)
                        )
                        .foregroundStyle(tint)
                        .symbolSize(34)
                    }
                }

                if let pt = activePoint {
                    RuleMark(x: .value("Selected", pt.date))
                        .foregroundStyle(tint.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartXScale(domain: windowStart...windowEnd)
            .chartYScale(domain: series.yAxisDomain)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 10)) { value in
                    AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                        .foregroundStyle(AppTheme.Colors.gridLine)
                    AxisValueLabel(anchor: .top) {
                        if let date = value.as(Date.self) {
                            Text(date.formatted(.dateTime.month(.abbreviated).day()))
                                .font(.system(size: 9, weight: .medium, design: .rounded))
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                        .foregroundStyle(AppTheme.Colors.gridLine)
                    AxisValueLabel {
                        if let val = value.as(Double.self) {
                            Text(formatAxis(val))
                                .font(.system(size: 9, weight: .medium, design: .rounded))
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .chartLegend(.hidden)
            .chartOverlay { proxy in
                DateChartScrubOverlay(
                    proxy: proxy,
                    onScrubDate: { date in
                        let nearest = series.nearestPoint(to: date)
                        if nearest != selectedPoint.wrappedValue {
                            selectedPoint.wrappedValue = nearest
                        }
                    },
                    onEnd: {
                        if selectedPoint.wrappedValue != nil {
                            withAnimation(AppTheme.Animations.scrubRelease) {
                                selectedPoint.wrappedValue = nil
                            }
                        }
                    }
                )
            }
            .frame(height: 88)
            .disableChartAxisAnimations()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                .fill(AppTheme.Colors.insetSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        )
    }

    private func zoneLegend(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundColor(.secondary)
        }
    }
}

/// Anatomical kinesiology illustration `Canvas` inspired by classical exercise-science
/// écorché drawings: renders a continuous, organically proportioned monochrome human walker
/// (with sculpted muscle bellies, pale tendons/aponeuroses, fine muscle-fiber striations,
/// realistic hair/facial profile, and athletic compression wear) where individual anatomical
/// muscle groups illuminate in color according to real HealthKit gait metrics or user tap focus.
struct GaitSilhouetteCanvas: View {
    let summary: GaitBiomechanics30dSummary
    let bodyProfile: ResolvedGaitBodyProfile
    let focusedMetric: GaitMetricKind?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = (colorScheme == .dark)

        Canvas { context, size in
            guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }

            let cx = size.width * 0.50
            let groundY = size.height - 19
            let scale = min(0.98, max(0.66, (size.height - 56) / 164.0))

            // Monochrome anatomical écorché palette (adapts cleanly to Dark and Light themes)
            let skinLight = isDark ? Color(white: 0.90) : Color(white: 0.97)
            let skinMid   = isDark ? Color(white: 0.72) : Color(white: 0.83)
            let skinDeep  = isDark ? Color(white: 0.49) : Color(white: 0.64)
            let tendonCol = isDark ? Color(white: 0.86) : Color(white: 0.95)
            let farDim    = isDark ? 0.72 : 0.84

            let shortsBase = isDark ? Color(white: 0.19) : Color(white: 0.23)
            let shortsHi   = isDark ? Color(white: 0.31) : Color(white: 0.36)
            let hairDark   = isDark ? Color(white: 0.18) : Color(white: 0.20)
            let hairSheen  = isDark ? Color(white: 0.38) : Color(white: 0.42)
            let outlineInk = isDark ? Color(white: 0.13) : Color(white: 0.22)
            let septumInk  = isDark ? Color(white: 0.25).opacity(0.82) : Color(white: 0.34).opacity(0.72)

            let fem = bodyProfile.form.femininityFactor      // 0.0 male ... 1.0 female
            let bWidth = bodyProfile.build.widthScale         // 0.84 ... 1.28
            let muscle = bodyProfile.build.muscleDefinition   // 0.84 ... 1.14
            let midDepth = bodyProfile.build.midsectionDepth  // 0.0 ... 4.0
            let limbScale = bodyProfile.limbLengthScale       // ~0.86 ... ~1.14
            let torsoScale = bodyProfile.torsoLengthScale     // ~0.92 ... ~1.08

            let stepCm = summary.stepLength.value ?? 67.0
            let strideScale = CGFloat(min(1.14, max(0.86, stepCm / 67.0)))

            let clampedInclination = summary.visualInclination.isFinite
                ? min(1.0, max(0.0, summary.visualInclination))
                : 0.0
            let leanRadians = clampedInclination * 0.135

            let hipY: CGFloat = 75.5 * limbScale
            let hipPivot = CGPoint(x: 0, y: hipY)

            func map(_ x: CGFloat, _ y: CGFloat, pivotUpperBody: Bool = false) -> CGPoint {
                var px = x
                var py = y
                if pivotUpperBody {
                    let dx = x - hipPivot.x
                    let dy = y - hipPivot.y
                    let c = CGFloat(cos(leanRadians))
                    let s = CGFloat(sin(leanRadians))
                    px = hipPivot.x + dx * c + dy * s
                    py = hipPivot.y - dx * s + dy * c
                }
                return CGPoint(x: cx + px * scale, y: groundY - py * scale)
            }

            // Helper returning `(color, fillOpacity, isHighlighted)` for a specific anatomical muscle group.
            // Mirrors exercise-anatomy illustrations: base figure stays neutral monochrome while active,
            // tapped, or flagged muscle bellies glow in saturated anatomical pigment.
            func muscleTint(_ kind: GaitMetricKind) -> (color: Color, opacity: Double, active: Bool) {
                let status = summary.metric(for: kind)
                let baseColor = status.tier.color
                if let focused = focusedMetric {
                    if focused == kind {
                        return (baseColor, status.tier == .noData ? 0.55 : 0.84, true)
                    } else {
                        return (baseColor, 0.0, false)
                    }
                }
                switch status.tier {
                case .caution:
                    return (baseColor, 0.82, true)
                case .fair:
                    return (baseColor, 0.72, true)
                case .optimal:
                    return (baseColor, 0.34, false)
                case .noData:
                    return (baseColor, 0.0, false)
                }
            }

            let coreOverlay = muscleTint(.steadiness)
            let gluteOverlay = muscleTint(.asymmetry)
            let calfDeltoidOverlay = muscleTint(.speed)
            let thighOverlay = muscleTint(.stepLength)
            let shinPlantarOverlay = muscleTint(.doubleSupport)

            // Vertical anatomical landmarks
            let waistY = hipY + 15.2 * torsoScale
            let underBustY = hipY + 23.6 * torsoScale
            let chestY = hipY + 30.2 * torsoScale
            let shoulderY = hipY + 40.5 * torsoScale
            let neckTopY = shoulderY + 6.8
            let crownY = neckTopY + 17.8

            // =========================================================================
            // 1. SOFT STUDIO FLOOR HORIZON, CONTACT SHADOW & DISCREET STATURE RULER
            // =========================================================================
            let floorBand = CGRect(x: 8, y: groundY, width: size.width - 16, height: size.height - groundY)
            context.fill(
                Path(floorBand),
                with: .linearGradient(
                    Gradient(colors: [Color.primary.opacity(isDark ? 0.07 : 0.06), Color.clear]),
                    startPoint: CGPoint(x: cx, y: groundY),
                    endPoint: CGPoint(x: cx, y: size.height)
                )
            )
            var horizon = Path()
            horizon.move(to: CGPoint(x: 18, y: groundY))
            horizon.addLine(to: CGPoint(x: size.width - 18, y: groundY))
            context.stroke(horizon, with: .color(AppTheme.Colors.gridLine.opacity(0.75)), lineWidth: 0.8)

            // Calibrated stature ruler along right margin
            let rulerX = min(size.width - 14, cx + 128)
            let crownScreenY = map(0, crownY).y
            var rulerAxis = Path()
            rulerAxis.move(to: CGPoint(x: rulerX, y: groundY))
            rulerAxis.addLine(to: CGPoint(x: rulerX, y: crownScreenY))
            context.stroke(rulerAxis, with: .color(AppTheme.Colors.gridLine.opacity(0.55)), lineWidth: 0.75)

            for frac in stride(from: CGFloat(0.25), through: 1.0, by: 0.25) {
                let tickY = groundY - (groundY - crownScreenY) * frac
                let isCrown = abs(frac - 1.0) < 0.01
                var tick = Path()
                tick.move(to: CGPoint(x: rulerX - (isCrown ? 7 : 3.5), y: tickY))
                tick.addLine(to: CGPoint(x: rulerX, y: tickY))
                context.stroke(
                    tick,
                    with: .color(isCrown ? Color.secondary.opacity(0.85) : AppTheme.Colors.gridLine),
                    lineWidth: isCrown ? 1.2 : 0.75
                )
            }
            context.draw(
                Text("\(Int(bodyProfile.heightCm.rounded())) cm")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundColor(.secondary),
                at: CGPoint(x: rulerX - 9, y: crownScreenY),
                anchor: .trailing
            )
            if let weightKg = bodyProfile.weightKg {
                context.draw(
                    Text(ResolvedGaitBodyProfile.formatCompactWeight(weightKg))
                        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.secondary.opacity(0.85)),
                    at: CGPoint(x: rulerX - 9, y: crownScreenY + 11.5),
                    anchor: .trailing
                )
            }

            // Subtle vertical posture plumb line behind figure
            var plumb = Path()
            plumb.move(to: map(0, crownY + 3))
            plumb.addLine(to: CGPoint(x: cx, y: groundY))
            context.stroke(
                plumb,
                with: .color(Color.secondary.opacity(0.18)),
                style: StrokeStyle(lineWidth: 0.9, dash: [3, 3])
            )

            // Ground shadow & subtle plantar pressure glow
            let shadowSpan: CGFloat = 94 * strideScale * scale
            context.fill(
                Path(ellipseIn: CGRect(x: cx - shadowSpan * 0.47, y: groundY - 2.8, width: shadowSpan, height: 6.2)),
                with: .radialGradient(
                    Gradient(colors: [Color.black.opacity(isDark ? 0.38 : 0.16), Color.clear]),
                    center: CGPoint(x: cx + 2 * scale, y: groundY + 0.5),
                    startRadius: 2,
                    endRadius: shadowSpan * 0.52
                )
            )

            let trailPlantX = map(-21.5 * strideScale, 0).x
            let leadHeelX = map(30.5 * strideScale, 0).x
            if shinPlantarOverlay.opacity > 0 {
                for fx in [trailPlantX, leadHeelX] {
                    let glowRect = CGRect(x: fx - 12 * scale, y: groundY - 2.4, width: 24 * scale, height: 4.8)
                    context.fill(
                        Path(ellipseIn: glowRect),
                        with: .color(shinPlantarOverlay.color.opacity(shinPlantarOverlay.opacity * 0.45))
                    )
                }
            }

            // Subtle stride span bracket along ground
            if focusedMetric == .stepLength || summary.stepLength.tier != .optimal {
                var strideBracket = Path()
                strideBracket.move(to: CGPoint(x: trailPlantX + 6 * scale, y: groundY + 5))
                strideBracket.addLine(to: CGPoint(x: leadHeelX - 4 * scale, y: groundY + 5))
                context.stroke(
                    strideBracket,
                    with: .color(summary.stepLength.tier.color.opacity(0.65)),
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [3, 2.5])
                )
            }

            // =========================================================================
            // PARAMETRIC MUSCLE & LIMB DIMENSIONS
            // =========================================================================
            let armHalfW = (3.65 - 0.50 * fem) * bWidth
            let forearmHalfW = (2.85 - 0.40 * fem) * bWidth
            let wristHalfW = (1.62 - 0.18 * fem) * sqrt(bWidth)
            let thighFrontW = (7.2 - 0.35 * fem) * bWidth * (0.94 + 0.06 * muscle)
            let thighBackW = (6.8 + 0.25 * fem) * bWidth
            let kneeHalfW = (4.45 - 0.32 * fem) * sqrt(bWidth)
            let calfBellyW = (6.9 - 0.40 * fem) * bWidth * muscle
            let ankleHalfW = (2.80 - 0.28 * fem) * sqrt(bWidth)

            // =========================================================================
            // LAYER 2: FAR-SIDE ARM (With Anatomical Wrist, Thumb & Fingers) & TRAILING LEG
            // =========================================================================
            let fShoulder = CGPoint(x: 2.2, y: shoulderY - 2.2)
            let fElbow = CGPoint(x: 11.2, y: shoulderY - 21.0 * limbScale)
            let fWrist = CGPoint(x: 24.2, y: shoulderY - 22.8 * limbScale)

            // Orthonormal basis `(fu, fn)` at far wrist (`fu` along forearm, `fn` radial/upward)
            let fDx = fWrist.x - fElbow.x
            let fDy = fWrist.y - fElbow.y
            let fLen = max(1.0, hypot(fDx, fDy))
            let fu = CGPoint(x: fDx / fLen, y: fDy / fLen)
            let fn = CGPoint(x: -fu.y, y: fu.x)
            func mapFarHand(_ along: CGFloat, _ normal: CGFloat) -> CGPoint {
                let hx = fWrist.x + fu.x * along + fn.x * normal
                let hy = fWrist.y + fu.y * along + fn.y * normal
                return map(hx, hy, pivotUpperBody: true)
            }

            var farArm = Path()
            farArm.move(to: map(fShoulder.x + armHalfW * 0.7, fShoulder.y + 1.5, pivotUpperBody: true))
            // Anterior upper arm to elbow
            farArm.addCurve(
                to: map(fElbow.x + armHalfW * 0.55, fElbow.y + 2.1, pivotUpperBody: true),
                control1: map(fShoulder.x + armHalfW + 2.2, fShoulder.y - 6.0, pivotUpperBody: true),
                control2: map(fElbow.x + armHalfW * 0.35, fElbow.y + 8.0, pivotUpperBody: true)
            )
            // Brachioradialis forearm belly tapering cleanly into narrow radial wrist
            farArm.addCurve(
                to: mapFarHand(0.0, wristHalfW * 0.95),
                control1: map(fElbow.x + 5.2, fElbow.y + forearmHalfW * 1.32, pivotUpperBody: true),
                control2: mapFarHand(-4.2, wristHalfW * 1.15)
            )
            // Radial thumb rise -> rounded thumb pad -> thumb-index web notch
            farArm.addCurve(
                to: mapFarHand(5.8, 3.15),
                control1: mapFarHand(2.0, wristHalfW * 1.45),
                control2: mapFarHand(4.2, 3.35)
            )
            farArm.addCurve(
                to: mapFarHand(4.7, 1.25),
                control1: mapFarHand(6.5, 2.85),
                control2: mapFarHand(5.8, 1.55)
            )
            // Extended relaxed index/middle fingers curving to rounded fingertips
            farArm.addCurve(
                to: mapFarHand(10.6, -0.35),
                control1: mapFarHand(7.2, 1.45),
                control2: mapFarHand(9.8, 0.85)
            )
            // Curled ring/little fingers & hypothenar palm arch returning to narrow ulnar wrist
            farArm.addCurve(
                to: mapFarHand(7.8, -2.35),
                control1: mapFarHand(11.1, -1.35),
                control2: mapFarHand(9.6, -2.30)
            )
            farArm.addCurve(
                to: mapFarHand(0.0, -wristHalfW * 0.95),
                control1: mapFarHand(5.0, -2.45),
                control2: mapFarHand(2.0, -wristHalfW * 1.20)
            )
            // Underside forearm & upper arm returning to axilla
            farArm.addCurve(
                to: map(fElbow.x - armHalfW * 0.55, fElbow.y - 2.2, pivotUpperBody: true),
                control1: mapFarHand(-4.8, -forearmHalfW * 0.95),
                control2: map(fElbow.x + 3.2, fElbow.y - 2.9, pivotUpperBody: true)
            )
            farArm.addCurve(
                to: map(fShoulder.x - armHalfW * 0.4, fShoulder.y - 8.0, pivotUpperBody: true),
                control1: map(fElbow.x - armHalfW - 0.8, fElbow.y + 4.0, pivotUpperBody: true),
                control2: map(fShoulder.x, fShoulder.y - 4.0, pivotUpperBody: true)
            )
            farArm.closeSubpath()

            context.fill(
                farArm,
                with: .linearGradient(
                    Gradient(colors: [skinMid.opacity(farDim), skinDeep.opacity(farDim)]),
                    startPoint: map(fShoulder.x, fShoulder.y, pivotUpperBody: true),
                    endPoint: mapFarHand(8.0, -1.0)
                )
            )
            context.stroke(farArm, with: .color(outlineInk.opacity(0.75)), lineWidth: 0.9)

            // Trailing (left) leg — continuous bare anatomical leg + foot in push-off
            let tKneeX = -10.2 * strideScale
            let tKneeY = 41.2 * limbScale
            let tAnkleX = -26.2 * strideScale
            let tAnkleY = 11.8 * limbScale
            let tMidShinX = tKneeX * 0.66 + tAnkleX * 0.34

            var backLeg = Path()
            backLeg.move(to: map(3.2 * bWidth, hipY + 2.0))
            // Rectus femoris down to patella
            backLeg.addCurve(
                to: map(tKneeX + kneeHalfW, tKneeY),
                control1: map(0.8 + thighFrontW * 0.38, hipY - 14.0 * limbScale),
                control2: map(tKneeX + kneeHalfW + 1.5, tKneeY + 9.5 * limbScale)
            )
            // Patellar ligament & anterior tibia down to dorsal ankle
            backLeg.addCurve(
                to: map(tAnkleX + ankleHalfW * 1.15, tAnkleY - 1.2),
                control1: map(tKneeX + kneeHalfW * 0.35, tKneeY - 9.0 * limbScale),
                control2: map(tAnkleX + ankleHalfW + 2.8, tAnkleY + 8.0 * limbScale)
            )
            // Barefoot dorsal instep down to planted metatarsals & toes
            backLeg.addCurve(
                to: map(tAnkleX + 9.6, 1.8),
                control1: map(tAnkleX + 5.2, tAnkleY - 4.6),
                control2: map(tAnkleX + 8.2, 3.6)
            )
            backLeg.addCurve(
                to: map(tAnkleX + 7.4, 0.3),
                control1: map(tAnkleX + 10.5, 1.0),
                control2: map(tAnkleX + 9.2, 0.3)
            )
            backLeg.addLine(to: map(tAnkleX + 1.0, 0.3))
            // Arched plantar sole rising to sculpted calcaneus heel
            backLeg.addCurve(
                to: map(tAnkleX - 6.8, tAnkleY - 0.6),
                control1: map(tAnkleX - 1.8, 2.8),
                control2: map(tAnkleX - 5.8, tAnkleY - 4.4)
            )
            backLeg.addCurve(
                to: map(tAnkleX - ankleHalfW * 1.05, tAnkleY + 3.4),
                control1: map(tAnkleX - 7.4, tAnkleY + 1.5),
                control2: map(tAnkleX - 5.2, tAnkleY + 2.8)
            )
            // Slender Achilles tendon -> high gastrocnemius calf belly -> popliteal hollow
            backLeg.addCurve(
                to: map(tKneeX - kneeHalfW * 0.90, tKneeY + 1.6),
                control1: map(tAnkleX - ankleHalfW * 0.85, tAnkleY + 8.5 * limbScale),
                control2: map(tMidShinX - calfBellyW * 1.25, tKneeY - 8.0 * limbScale)
            )
            // Hamstring up into pelvis
            backLeg.addCurve(
                to: map(-8.0 * bWidth, hipY + 1.0),
                control1: map(tKneeX - thighBackW * 0.68, tKneeY + 11.5 * limbScale),
                control2: map(-9.0 * bWidth, hipY - 12.5 * limbScale)
            )
            backLeg.closeSubpath()

            context.fill(
                backLeg,
                with: .linearGradient(
                    Gradient(colors: [skinLight.opacity(farDim), skinMid.opacity(farDim), skinDeep.opacity(farDim)]),
                    startPoint: map(2, hipY - 6),
                    endPoint: map(tAnkleX - 4, 4)
                )
            )

            // Trailing calf muscle + trailing compression shorts leg clipped strictly inside `backLeg`
            context.drawLayer { backLegClip in
                backLegClip.clip(to: backLeg)

                if calfDeltoidOverlay.opacity > 0 {
                    var backCalf = Path()
                    backCalf.move(to: map(tKneeX - kneeHalfW * 1.2, tKneeY + 1.0))
                    backCalf.addCurve(
                        to: map(tAnkleX - ankleHalfW, tAnkleY + 8.5 * limbScale),
                        control1: map(tMidShinX - calfBellyW * 1.4, tKneeY - 7.5 * limbScale),
                        control2: map(tMidShinX - calfBellyW * 0.9, tAnkleY + 13.5 * limbScale)
                    )
                    backCalf.addLine(to: map(tMidShinX + 0.5, tAnkleY + 11.5 * limbScale))
                    backCalf.addLine(to: map(tKneeX + 0.2, tKneeY - 3.5 * limbScale))
                    backCalf.closeSubpath()
                    backLegClip.fill(backCalf, with: .color(calfDeltoidOverlay.color.opacity(calfDeltoidOverlay.opacity * 0.72)))
                }

                // Trailing shorts leg cuff (perpendicular to trailing femur angle, 100% flush with `backLeg`)
                let trailCuffBack = map(-13.0 * bWidth, hipY - 14.2 * limbScale)
                let trailCuffFront = map(5.0 * bWidth, hipY - 18.0 * limbScale)
                let trailCuffCtrl = map(-3.5 * bWidth, hipY - 17.2 * limbScale)

                var backShortsLeg = Path()
                backShortsLeg.move(to: map(-14.0 * bWidth, hipY + 6.0))
                backShortsLeg.addLine(to: map(6.0 * bWidth, hipY + 6.0))
                backShortsLeg.addLine(to: trailCuffFront)
                backShortsLeg.addQuadCurve(to: trailCuffBack, control: trailCuffCtrl)
                backShortsLeg.closeSubpath()
                backLegClip.fill(backShortsLeg, with: .color(shortsBase))

                var backCuffHem = Path()
                backCuffHem.move(to: trailCuffBack)
                backCuffHem.addQuadCurve(to: trailCuffFront, control: trailCuffCtrl)
                backLegClip.stroke(backCuffHem, with: .color(outlineInk), lineWidth: 1.0)
            }
            context.stroke(backLeg, with: .color(outlineInk.opacity(0.82)), lineWidth: 0.95)

            // =========================================================================
            // LAYER 3: UNIFIED CONTINUOUS FOREGROUND BODY (Head + Torso + Pelvis + Leading Leg)
            // =========================================================================
            let leadKneeX = 18.0 * strideScale
            let leadKneeY = 40.0 * limbScale
            let leadAnkleX = 29.2 * strideScale
            let leadAnkleY = 9.8 * limbScale
            let midUpperShinX = leadKneeX * 0.68 + leadAnkleX * 0.32

            let gluteBackX = -(8.8 + 1.8 * fem) * bWidth
            let lumbarBackX = -(6.3 - 0.85 * fem) * bWidth
            let thoracicBackX = -(10.5 - 1.8 * fem) * bWidth
            let neckBackX = -(3.8 - 0.55 * fem) * sqrt(bWidth)
            let neckFrontX = (2.8 - 0.45 * fem) * sqrt(bWidth)

            let browOut: CGFloat = 7.2 + (1.0 - fem) * 0.50
            let noseTipX: CGFloat = 9.2 - fem * 0.30
            let jawOutX: CGFloat = 7.3 - fem * 0.60

            let chestFrontX = (10.2 + 1.65 * fem) * bWidth + midDepth * 0.18
            let underBustFrontX = fem > 0.15
                ? ((7.3 * fem + 9.6 * (1.0 - fem)) * bWidth + midDepth * 0.45)
                : (9.6 * bWidth + midDepth * 0.55)
            let waistFrontX = (7.9 - 1.75 * fem) * bWidth + midDepth
            let hipFrontX = (7.8 - 0.35 * fem) * bWidth + midDepth * 0.48

            // Single continuous closed silhouette from gluteal fold -> crown -> face -> chest -> hip -> leading leg -> gluteal fold
            var bodyAndFrontLeg = Path()
            bodyAndFrontLeg.move(to: map(gluteBackX * 0.82, hipY - 7.2))
            // Rounded glute -> lumbar lordosis -> thoracic back -> posterior neck
            bodyAndFrontLeg.addCurve(
                to: map(lumbarBackX, waistY, pivotUpperBody: true),
                control1: map(gluteBackX - 2.3, hipY + 1.2, pivotUpperBody: true),
                control2: map(lumbarBackX - 0.6, waistY - 5.5 * torsoScale, pivotUpperBody: true)
            )
            bodyAndFrontLeg.addCurve(
                to: map(thoracicBackX, shoulderY - 3.5, pivotUpperBody: true),
                control1: map(lumbarBackX - 1.4, underBustY, pivotUpperBody: true),
                control2: map(thoracicBackX - 1.2, chestY + 2.0 * torsoScale, pivotUpperBody: true)
            )
            bodyAndFrontLeg.addCurve(
                to: map(neckBackX, neckTopY - 1.2, pivotUpperBody: true),
                control1: map(thoracicBackX + 2.6, shoulderY + 1.5, pivotUpperBody: true),
                control2: map(neckBackX - 0.8, shoulderY + 3.8, pivotUpperBody: true)
            )
            // Cranial vault & realistic facial profile
            bodyAndFrontLeg.addCurve(
                to: map(-0.5, crownY, pivotUpperBody: true),
                control1: map(-9.4, neckTopY + 3.8, pivotUpperBody: true),
                control2: map(-8.8, crownY - 0.6, pivotUpperBody: true)
            )
            bodyAndFrontLeg.addCurve(
                to: map(browOut, crownY - 5.8, pivotUpperBody: true),
                control1: map(4.8, crownY + 0.3, pivotUpperBody: true),
                control2: map(browOut + 0.2, crownY - 2.6, pivotUpperBody: true)
            )
            bodyAndFrontLeg.addLine(to: map(browOut - 0.25, crownY - 7.3, pivotUpperBody: true))
            bodyAndFrontLeg.addCurve(
                to: map(noseTipX, crownY - 10.3, pivotUpperBody: true),
                control1: map(browOut + 0.85, crownY - 8.3, pivotUpperBody: true),
                control2: map(noseTipX + 0.3, crownY - 9.5, pivotUpperBody: true)
            )
            bodyAndFrontLeg.addCurve(
                to: map(jawOutX + 0.55, crownY - 12.9, pivotUpperBody: true),
                control1: map(noseTipX - 0.85, crownY - 11.1, pivotUpperBody: true),
                control2: map(jawOutX + 1.15, crownY - 12.0, pivotUpperBody: true)
            )
            bodyAndFrontLeg.addCurve(
                to: map(jawOutX, neckTopY + 0.6, pivotUpperBody: true),
                control1: map(jawOutX + 0.65, crownY - 14.1, pivotUpperBody: true),
                control2: map(jawOutX + 0.6, neckTopY + 1.6, pivotUpperBody: true)
            )
            bodyAndFrontLeg.addCurve(
                to: map(neckFrontX, shoulderY + 2.2, pivotUpperBody: true),
                control1: map(jawOutX - 2.2, neckTopY - 0.4, pivotUpperBody: true),
                control2: map(neckFrontX + 0.3, neckTopY - 2.2, pivotUpperBody: true)
            )
            if fem >= 0.65 {
                bodyAndFrontLeg.addCurve(
                    to: map(chestFrontX, chestY - 1.0 * torsoScale, pivotUpperBody: true),
                    control1: map(neckFrontX + 2.4, shoulderY - 2.2 * torsoScale, pivotUpperBody: true),
                    control2: map(chestFrontX + 0.4, shoulderY - 6.8 * torsoScale, pivotUpperBody: true)
                )
                bodyAndFrontLeg.addCurve(
                    to: map(waistFrontX, waistY, pivotUpperBody: true),
                    control1: map(chestFrontX - 0.2, underBustY + 2.4 * torsoScale, pivotUpperBody: true),
                    control2: map(underBustFrontX - 0.6, waistY + 5.0 * torsoScale, pivotUpperBody: true)
                )
            } else {
                bodyAndFrontLeg.addCurve(
                    to: map(chestFrontX, chestY + 1.2 * torsoScale, pivotUpperBody: true),
                    control1: map(neckFrontX + 3.2, shoulderY - 1.0 * torsoScale, pivotUpperBody: true),
                    control2: map(chestFrontX, shoulderY - 4.5 * torsoScale, pivotUpperBody: true)
                )
                bodyAndFrontLeg.addCurve(
                    to: map(waistFrontX, waistY, pivotUpperBody: true),
                    control1: map(chestFrontX - 0.2, underBustY + 2.0 * torsoScale, pivotUpperBody: true),
                    control2: map(underBustFrontX, waistY + 5.2 * torsoScale, pivotUpperBody: true)
                )
            }
            // Smooth continuous iliac hip transition directly into anterior quadriceps sweep
            bodyAndFrontLeg.addCurve(
                to: map(hipFrontX, hipY - 1.5),
                control1: map(waistFrontX + 0.4, hipY + 9.0 * torsoScale, pivotUpperBody: true),
                control2: map(hipFrontX - 0.2, hipY + 3.5, pivotUpperBody: true)
            )
            bodyAndFrontLeg.addCurve(
                to: map(leadKneeX + kneeHalfW, leadKneeY + 0.6),
                control1: map(hipFrontX + thighFrontW * 0.62, hipY - 11.5 * limbScale),
                control2: map(leadKneeX + kneeHalfW + 2.2, leadKneeY + 11.0 * limbScale)
            )
            // Anterior shin -> dorsal barefoot arch & toes -> plantar arch -> calcaneus heel
            bodyAndFrontLeg.addCurve(
                to: map(leadAnkleX + ankleHalfW * 1.2, leadAnkleY - 0.2),
                control1: map(leadKneeX + kneeHalfW * 0.68, leadKneeY - 9.0 * limbScale),
                control2: map(leadAnkleX + ankleHalfW * 0.85, leadAnkleY + 9.0 * limbScale)
            )
            bodyAndFrontLeg.addCurve(
                to: map(leadAnkleX + 12.6, 4.8),
                control1: map(leadAnkleX + 5.5, leadAnkleY - 2.2),
                control2: map(leadAnkleX + 10.2, 6.2)
            )
            bodyAndFrontLeg.addCurve(
                to: map(leadAnkleX + 10.5, 1.9),
                control1: map(leadAnkleX + 13.8, 3.6),
                control2: map(leadAnkleX + 12.8, 2.1)
            )
            bodyAndFrontLeg.addCurve(
                to: map(leadAnkleX - 1.8, 0.3),
                control1: map(leadAnkleX + 6.2, 1.8),
                control2: map(leadAnkleX + 2.0, 0.3)
            )
            bodyAndFrontLeg.addCurve(
                to: map(leadAnkleX - ankleHalfW * 1.30, leadAnkleY - 0.8),
                control1: map(leadAnkleX - 4.4, 0.8),
                control2: map(leadAnkleX - 4.2, 4.5)
            )
            // Achilles tendon -> gastrocnemius calf belly -> popliteal crease -> hamstring -> gluteal fold
            bodyAndFrontLeg.addCurve(
                to: map(leadKneeX - kneeHalfW * 0.90, leadKneeY - 1.4),
                control1: map(leadAnkleX - ankleHalfW * 1.40, leadAnkleY + 7.2 * limbScale),
                control2: map(midUpperShinX - calfBellyW * 1.32, leadKneeY - 9.2 * limbScale)
            )
            bodyAndFrontLeg.addCurve(
                to: map(gluteBackX * 0.82, hipY - 7.2),
                control1: map(leadKneeX - thighBackW * 0.85, leadKneeY + 9.5 * limbScale),
                control2: map(-1.0 - thighBackW * 0.45, hipY - 16.0 * limbScale)
            )
            bodyAndFrontLeg.closeSubpath()

            // Base 3D monochrome muscle & skin shading across the unified body
            context.fill(
                bodyAndFrontLeg,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: skinDeep, location: 0.0),
                        .init(color: skinMid, location: 0.38),
                        .init(color: skinLight, location: 0.78),
                        .init(color: tendonCol, location: 1.0)
                    ]),
                    startPoint: map(thoracicBackX - 2, hipY),
                    endPoint: map(leadAnkleX, hipY - 18)
                )
            )

            // Perpendicular leading-thigh shorts cuff landmarks (shared by Shorts bottom & Quadriceps top!)
            let shortsTopY = hipY + 7.2 * torsoScale
            let leadCuffBack  = map(-3.0 * bWidth, hipY - 21.8 * limbScale)
            let leadCuffFront = map(16.0 * strideScale + thighFrontW, hipY - 14.2 * limbScale)
            let leadCuffCtrl  = map(6.2 * strideScale, hipY - 19.2 * limbScale)

            // All muscles, apparel, and crown hair clipped strictly inside `bodyAndFrontLeg` (0.0px overhang!)
            context.drawLayer { bodyClip in
                bodyClip.clip(to: bodyAndFrontLeg)

                // 1. Postural Core Muscle Group (`steadiness`: Obliques & Rectus Abdominis)
                if coreOverlay.opacity > 0 {
                    var coreMusclePlate = Path()
                    coreMusclePlate.move(to: map(-2.2 * bWidth, underBustY - 0.2 * torsoScale, pivotUpperBody: true))
                    coreMusclePlate.addLine(to: map(chestFrontX + 6.0, underBustY - 0.2 * torsoScale, pivotUpperBody: true))
                    coreMusclePlate.addLine(to: map(hipFrontX + 6.0, shortsTopY - 0.4 * torsoScale, pivotUpperBody: true))
                    coreMusclePlate.addLine(to: map(-3.8 * bWidth, shortsTopY + 1.2 * torsoScale, pivotUpperBody: true))
                    coreMusclePlate.closeSubpath()
                    bodyClip.fill(coreMusclePlate, with: .color(coreOverlay.color.opacity(coreOverlay.opacity)))
                }

                // 2. Quadriceps (`stepLength`) starting cleanly along `leadCuffBack -> leadCuffFront`
                var quadBelly = Path()
                quadBelly.move(to: leadCuffBack)
                quadBelly.addQuadCurve(to: leadCuffFront, control: leadCuffCtrl)
                quadBelly.addLine(to: map(leadKneeX + kneeHalfW + 4.0, leadKneeY + 4.2 * limbScale))
                quadBelly.addQuadCurve(
                    to: map(leadKneeX - kneeHalfW * 0.45, leadKneeY + 3.6 * limbScale),
                    control: map(leadKneeX + 0.8, leadKneeY + 1.6 * limbScale)
                )
                quadBelly.closeSubpath()
                if thighOverlay.opacity > 0 {
                    bodyClip.fill(quadBelly, with: .color(thighOverlay.color.opacity(thighOverlay.opacity)))
                } else {
                    bodyClip.fill(quadBelly, with: .color(skinLight.opacity(0.38)))
                }

                // 3. Leading Gastrocnemius & Soleus calf (`speed`)
                var calfBelly = Path()
                calfBelly.move(to: map(leadKneeX - kneeHalfW - 4.0, leadKneeY - 1.5))
                calfBelly.addLine(to: map(midUpperShinX - calfBellyW * 1.6, (leadKneeY + leadAnkleY) * 0.5))
                calfBelly.addLine(to: map(leadAnkleX - ankleHalfW - 3.0, leadAnkleY + 8.5 * limbScale))
                calfBelly.addCurve(
                    to: map(leadKneeX + 0.4, leadKneeY - 3.0),
                    control1: map(leadAnkleX - 0.4, leadAnkleY + 13.5 * limbScale),
                    control2: map(midUpperShinX + 1.2, leadKneeY - 10.0 * limbScale)
                )
                calfBelly.closeSubpath()
                if calfDeltoidOverlay.opacity > 0 {
                    bodyClip.fill(calfBelly, with: .color(calfDeltoidOverlay.color.opacity(calfDeltoidOverlay.opacity)))
                } else {
                    bodyClip.fill(calfBelly, with: .color(skinDeep.opacity(0.28)))
                }

                // 4. Leading Tibialis Anterior (`doubleSupport`)
                if shinPlantarOverlay.opacity > 0 {
                    var tibialis = Path()
                    tibialis.move(to: map(leadKneeX + kneeHalfW + 4.0, leadKneeY - 2.0))
                    tibialis.addLine(to: map(leadAnkleX + ankleHalfW + 4.0, leadAnkleY + 3.0 * limbScale))
                    tibialis.addLine(to: map(leadAnkleX - 0.2, leadAnkleY + 4.5 * limbScale))
                    tibialis.addLine(to: map(leadKneeX + 0.4, leadKneeY - 3.2))
                    tibialis.closeSubpath()
                    bodyClip.fill(tibialis, with: .color(shinPlantarOverlay.color.opacity(shinPlantarOverlay.opacity * 0.85)))
                }

                // 5. Female Athletic Sports Top (clipped cleanly inside chest/ribcage)
                if fem >= 0.65 {
                    var sportsTop = Path()
                    sportsTop.move(to: map(thoracicBackX - 4.0, chestY + 3.0 * torsoScale, pivotUpperBody: true))
                    sportsTop.addQuadCurve(
                        to: map(0.2, shoulderY + 1.2, pivotUpperBody: true),
                        control: map(-3.2, shoulderY - 1.2, pivotUpperBody: true)
                    )
                    sportsTop.addLine(to: map(neckFrontX + 2.0, shoulderY - 1.0, pivotUpperBody: true))
                    sportsTop.addLine(to: map(chestFrontX + 6.0, chestY, pivotUpperBody: true))
                    sportsTop.addLine(to: map(chestFrontX + 6.0, underBustY + 0.2 * torsoScale, pivotUpperBody: true))
                    sportsTop.addQuadCurve(
                        to: map(lumbarBackX - 5.0, underBustY + 1.4 * torsoScale, pivotUpperBody: true),
                        control: map(0.0, underBustY - 0.6 * torsoScale, pivotUpperBody: true)
                    )
                    sportsTop.closeSubpath()
                    bodyClip.fill(
                        sportsTop,
                        with: .linearGradient(
                            Gradient(colors: [shortsBase, shortsHi, shortsBase]),
                            startPoint: map(thoracicBackX, chestY, pivotUpperBody: true),
                            endPoint: map(chestFrontX, chestY, pivotUpperBody: true)
                        )
                    )
                    bodyClip.stroke(sportsTop, with: .color(outlineInk), lineWidth: 0.9)
                }

                // 6. Athletic Compression Shorts (Pelvis + Leading Leg — 100% flush with body & thigh contours!)
                let waistBackPt  = map(lumbarBackX - 5.0, shortsTopY + 1.6 * torsoScale, pivotUpperBody: true)
                let waistFrontPt = map(hipFrontX + 5.0, shortsTopY - 0.6 * torsoScale, pivotUpperBody: true)
                let waistCtrlPt  = map(0.5, shortsTopY - 1.1 * torsoScale, pivotUpperBody: true)

                var shorts = Path()
                shorts.move(to: waistBackPt)
                shorts.addQuadCurve(to: waistFrontPt, control: waistCtrlPt)
                shorts.addLine(to: leadCuffFront)
                shorts.addQuadCurve(to: leadCuffBack, control: leadCuffCtrl)
                shorts.closeSubpath()

                bodyClip.fill(
                    shorts,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: shortsBase, location: 0.0),
                            .init(color: shortsHi, location: 0.36),
                            .init(color: shortsBase, location: 1.0)
                        ]),
                        startPoint: map(gluteBackX - 2, hipY),
                        endPoint: map(hipFrontX + 6, hipY - 10)
                    )
                )

                // Gluteus Medius / Maximus Stabilizer Overlay (`asymmetry`)
                if gluteOverlay.opacity > 0 {
                    var gluteFan = Path()
                    gluteFan.move(to: map(lumbarBackX - 3.0, shortsTopY + 1.2 * torsoScale, pivotUpperBody: true))
                    gluteFan.addQuadCurve(
                        to: map(2.2 * bWidth, shortsTopY - 1.0, pivotUpperBody: true),
                        control: map(-1.5 * bWidth, shortsTopY - 0.6, pivotUpperBody: true)
                    )
                    gluteFan.addCurve(
                        to: map(gluteBackX - 3.0, hipY - 9.0 * limbScale),
                        control1: map(2.5 * bWidth, hipY - 4.5),
                        control2: map(-1.5 * bWidth, hipY - 8.5)
                    )
                    gluteFan.closeSubpath()
                    bodyClip.fill(gluteFan, with: .color(gluteOverlay.color.opacity(gluteOverlay.opacity * 0.78)))
                }

                // Crisp shorts waistband, leading thigh cuff hem, and subtle lateral seam
                var shortsSeams = Path()
                shortsSeams.move(to: waistBackPt)
                shortsSeams.addQuadCurve(to: waistFrontPt, control: waistCtrlPt)
                shortsSeams.move(to: leadCuffBack)
                shortsSeams.addQuadCurve(to: leadCuffFront, control: leadCuffCtrl)
                bodyClip.stroke(shortsSeams, with: .color(outlineInk), lineWidth: 1.0)

                // 7. Crown Hair clipped cleanly inside cranial vault
                if fem >= 0.65 {
                    var crownHair = Path()
                    crownHair.move(to: map(browOut - 1.6, crownY - 3.6, pivotUpperBody: true))
                    crownHair.addLine(to: map(browOut, crownY + 3.0, pivotUpperBody: true))
                    crownHair.addLine(to: map(-12.0, crownY + 3.0, pivotUpperBody: true))
                    crownHair.addLine(to: map(-10.0, neckTopY + 1.4, pivotUpperBody: true))
                    crownHair.addCurve(
                        to: map(-1.0, neckTopY + 5.2, pivotUpperBody: true),
                        control1: map(-5.0, neckTopY + 2.2, pivotUpperBody: true),
                        control2: map(-2.6, neckTopY + 3.8, pivotUpperBody: true)
                    )
                    crownHair.addCurve(
                        to: map(browOut - 1.6, crownY - 3.6, pivotUpperBody: true),
                        control1: map(0.2, crownY - 8.2, pivotUpperBody: true),
                        control2: map(3.2, crownY - 5.2, pivotUpperBody: true)
                    )
                    crownHair.closeSubpath()
                    bodyClip.fill(crownHair, with: .color(hairDark))
                } else {
                    var shortFade = Path()
                    shortFade.move(to: map(browOut - 1.3, crownY - 3.4, pivotUpperBody: true))
                    shortFade.addLine(to: map(browOut, crownY + 3.0, pivotUpperBody: true))
                    shortFade.addLine(to: map(-12.0, crownY + 3.0, pivotUpperBody: true))
                    shortFade.addLine(to: map(-9.5, neckTopY + 3.0, pivotUpperBody: true))
                    shortFade.addCurve(
                        to: map(0.2, crownY - 7.2, pivotUpperBody: true),
                        control1: map(-4.2, neckTopY + 5.8, pivotUpperBody: true),
                        control2: map(-2.2, crownY - 8.0, pivotUpperBody: true)
                    )
                    shortFade.addCurve(
                        to: map(browOut - 1.3, crownY - 3.4, pivotUpperBody: true),
                        control1: map(1.8, crownY - 6.2, pivotUpperBody: true),
                        control2: map(3.8, crownY - 4.4, pivotUpperBody: true)
                    )
                    shortFade.closeSubpath()
                    bodyClip.fill(
                        shortFade,
                        with: .linearGradient(
                            Gradient(colors: [hairDark, hairSheen.opacity(0.65)]),
                            startPoint: map(-2, crownY, pivotUpperBody: true),
                            endPoint: map(-2, neckTopY + 3, pivotUpperBody: true)
                        )
                    )
                }
            }

            // Female ponytail extending gracefully behind occiput (drawn right behind/connected to crown hair)
            if fem >= 0.65 {
                var ponytail = Path()
                ponytail.move(to: map(-7.0, crownY - 4.8, pivotUpperBody: true))
                ponytail.addCurve(
                    to: map(-16.8, neckTopY - 1.6, pivotUpperBody: true),
                    control1: map(-12.8, crownY - 2.8, pivotUpperBody: true),
                    control2: map(-17.4, crownY - 9.4, pivotUpperBody: true)
                )
                ponytail.addCurve(
                    to: map(-10.5, neckTopY + 1.2, pivotUpperBody: true),
                    control1: map(-14.8, neckTopY - 2.8, pivotUpperBody: true),
                    control2: map(-12.5, neckTopY - 1.4, pivotUpperBody: true)
                )
                ponytail.addCurve(
                    to: map(-7.0, crownY - 4.8, pivotUpperBody: true),
                    control1: map(-8.8, neckTopY + 3.2, pivotUpperBody: true),
                    control2: map(-7.4, crownY - 7.8, pivotUpperBody: true)
                )
                ponytail.closeSubpath()
                context.fill(
                    ponytail,
                    with: .linearGradient(
                        Gradient(colors: [hairSheen, hairDark]),
                        startPoint: map(-11, crownY - 4, pivotUpperBody: true),
                        endPoint: map(-17, neckTopY - 2, pivotUpperBody: true)
                    )
                )
                context.stroke(ponytail, with: .color(outlineInk), lineWidth: 0.85)
            }

            // Fine internal anatomical ink lines (core striations, pec, vastus septum, patella, tibia, malleolus, ear & neck)
            var bodyAnatomyInk = Path()
            for idx in 0..<3 {
                let ry = waistY + CGFloat(idx - 1) * 4.2 * torsoScale
                bodyAnatomyInk.move(to: map(0.2 * bWidth, ry + 1.6, pivotUpperBody: true))
                bodyAnatomyInk.addQuadCurve(
                    to: map(waistFrontX - 0.5, ry - 0.8, pivotUpperBody: true),
                    control: map(4.2 * bWidth, ry - 0.4, pivotUpperBody: true)
                )
            }
            bodyAnatomyInk.move(to: map(waistFrontX - 2.6 * bWidth, underBustY - 0.5 * torsoScale, pivotUpperBody: true))
            bodyAnatomyInk.addQuadCurve(
                to: map(hipFrontX - 2.4 * bWidth, shortsTopY + 0.5, pivotUpperBody: true),
                control: map(waistFrontX - 2.2 * bWidth, waistY, pivotUpperBody: true)
            )
            if fem < 0.65 {
                bodyAnatomyInk.move(to: map(1.2, underBustY + 2.2 * torsoScale, pivotUpperBody: true))
                bodyAnatomyInk.addQuadCurve(
                    to: map(chestFrontX - 0.2, underBustY + 1.4 * torsoScale, pivotUpperBody: true),
                    control: map(chestFrontX * 0.62, underBustY - 0.4 * torsoScale, pivotUpperBody: true)
                )
            }
            // Vastus lateralis septum, patellar cap, tibial crest & lateral malleolus
            bodyAnatomyInk.move(to: map(8.5 * strideScale, hipY - 19.0 * limbScale))
            bodyAnatomyInk.addCurve(
                to: map(leadKneeX + 0.6, leadKneeY + 4.0 * limbScale),
                control1: map(11.5 * strideScale, hipY - 26.0 * limbScale),
                control2: map(leadKneeX + 1.8, leadKneeY + 10.5 * limbScale)
            )
            bodyAnatomyInk.move(to: map(leadKneeX + kneeHalfW * 0.85, leadKneeY + 2.5))
            bodyAnatomyInk.addQuadCurve(
                to: map(leadKneeX + kneeHalfW * 0.65, leadKneeY - 2.2),
                control: map(leadKneeX + kneeHalfW * 0.15, leadKneeY + 0.2)
            )
            bodyAnatomyInk.move(to: map(leadKneeX + 0.4, leadKneeY - 3.5))
            bodyAnatomyInk.addCurve(
                to: map(leadAnkleX - 0.4, leadAnkleY + 3.2),
                control1: map(midUpperShinX + 1.2, leadKneeY - 11.5 * limbScale),
                control2: map(leadAnkleX - 0.6, leadAnkleY + 10.5 * limbScale)
            )
            bodyAnatomyInk.move(to: map(leadAnkleX - 1.2, leadAnkleY + 1.6))
            bodyAnatomyInk.addQuadCurve(
                to: map(leadAnkleX - 0.6, leadAnkleY - 1.4),
                control: map(leadAnkleX + 0.8, leadAnkleY + 0.1)
            )
            // Ear C-helix, eye/brow, jawline & sternocleidomastoid
            bodyAnatomyInk.move(to: map(-1.0, crownY - 8.6, pivotUpperBody: true))
            bodyAnatomyInk.addCurve(
                to: map(-1.4, crownY - 12.0, pivotUpperBody: true),
                control1: map(-2.8, crownY - 8.8, pivotUpperBody: true),
                control2: map(-2.8, crownY - 11.8, pivotUpperBody: true)
            )
            bodyAnatomyInk.move(to: map(browOut - 0.5, crownY - 7.1, pivotUpperBody: true))
            bodyAnatomyInk.addLine(to: map(browOut - 2.1, crownY - 7.4, pivotUpperBody: true))
            bodyAnatomyInk.move(to: map(jawOutX - 0.6, neckTopY + 0.5, pivotUpperBody: true))
            bodyAnatomyInk.addQuadCurve(
                to: map(-0.8, neckTopY + 2.6, pivotUpperBody: true),
                control: map(2.2, neckTopY + 0.2, pivotUpperBody: true)
            )
            bodyAnatomyInk.move(to: map(-1.2, neckTopY + 1.8, pivotUpperBody: true))
            bodyAnatomyInk.addLine(to: map(neckFrontX - 0.4, shoulderY + 1.8, pivotUpperBody: true))

            context.stroke(bodyAnatomyInk, with: .color(septumInk), style: StrokeStyle(lineWidth: 0.82, lineCap: .round))
            context.stroke(bodyAndFrontLeg, with: .color(outlineInk), lineWidth: 1.05)

            // =========================================================================
            // LAYER 4: FOREGROUND ARM (Deltoid, Triceps, Narrow Wrist, Thumb & Curled Fingers)
            // =========================================================================
            let nShoulder = CGPoint(x: -1.4, y: shoulderY - 2.0)
            let nElbow = CGPoint(x: -10.6, y: shoulderY - 21.4 * limbScale)
            let nWrist = CGPoint(x: -20.8, y: shoulderY - 35.2 * limbScale)

            // Orthonormal basis `(nu, nn)` at near wrist (`nu` along forearm down-back, `nn` radial/anterior)
            let nDx = nWrist.x - nElbow.x
            let nDy = nWrist.y - nElbow.y
            let nLen = max(1.0, hypot(nDx, nDy))
            let nu = CGPoint(x: nDx / nLen, y: nDy / nLen)
            let nn = CGPoint(x: -nu.y, y: nu.x) // points forward-downward (thumb/radial side)
            func mapNearHand(_ along: CGFloat, _ normal: CGFloat) -> CGPoint {
                let hx = nWrist.x + nu.x * along + nn.x * normal
                let hy = nWrist.y + nu.y * along + nn.y * normal
                return map(hx, hy, pivotUpperBody: true)
            }

            var nearArm = Path()
            nearArm.move(to: map(nShoulder.x - armHalfW * 0.85, nShoulder.y + 2.8, pivotUpperBody: true))
            // Rounded deltoid cap -> triceps lateral head -> olecranon elbow
            nearArm.addCurve(
                to: map(nElbow.x - armHalfW * 0.85, nElbow.y + 0.8, pivotUpperBody: true),
                control1: map(nShoulder.x - armHalfW - 3.0, nShoulder.y - 4.2, pivotUpperBody: true),
                control2: map(nElbow.x - armHalfW * 0.75, nElbow.y + 9.0, pivotUpperBody: true)
            )
            // Extensor forearm belly tapering into a crisp narrow dorsal wrist
            nearArm.addCurve(
                to: mapNearHand(0.0, -wristHalfW),
                control1: map(nElbow.x - 4.4, nElbow.y - 4.2, pivotUpperBody: true),
                control2: mapNearHand(-5.2, -forearmHalfW * 0.92)
            )
            // Dorsum of hand flaring to MCP knuckles -> curled index & middle fingers
            nearArm.addCurve(
                to: mapNearHand(6.0, -wristHalfW * 1.38),
                control1: mapNearHand(2.2, -wristHalfW * 1.15),
                control2: mapNearHand(4.4, -wristHalfW * 1.42)
            )
            nearArm.addCurve(
                to: mapNearHand(10.5, 0.05),
                control1: mapNearHand(8.2, -wristHalfW * 1.25),
                control2: mapNearHand(10.3, -1.05)
            )
            // Curled distal finger pads folding into palm crease & web notch
            nearArm.addCurve(
                to: mapNearHand(5.4, 1.45),
                control1: mapNearHand(10.5, 1.55),
                control2: mapNearHand(7.8, 2.05)
            )
            // Distinct anterior Thumb (tip -> rounded pad -> thenar eminence -> radial wrist crease)
            nearArm.addCurve(
                to: mapNearHand(7.4, 3.15),
                control1: mapNearHand(6.1, 2.15),
                control2: mapNearHand(7.3, 2.55)
            )
            nearArm.addCurve(
                to: mapNearHand(0.0, wristHalfW * 1.05),
                control1: mapNearHand(7.2, 3.75),
                control2: mapNearHand(3.4, 2.85)
            )
            // Flexor forearm -> cubital crease -> biceps brachii -> anterior deltoid
            nearArm.addCurve(
                to: map(nElbow.x + armHalfW * 0.82, nElbow.y - 1.2, pivotUpperBody: true),
                control1: mapNearHand(-5.0, forearmHalfW * 1.15),
                control2: map(nElbow.x + 1.2, nElbow.y - 5.5, pivotUpperBody: true)
            )
            nearArm.addCurve(
                to: map(nShoulder.x + armHalfW * 1.08, nShoulder.y - 4.5, pivotUpperBody: true),
                control1: map(nElbow.x + armHalfW + 1.8, nElbow.y + 6.5, pivotUpperBody: true),
                control2: map(nShoulder.x + armHalfW + 1.6, nShoulder.y - 10.8, pivotUpperBody: true)
            )
            nearArm.addCurve(
                to: map(nShoulder.x - armHalfW * 0.85, nShoulder.y + 2.8, pivotUpperBody: true),
                control1: map(nShoulder.x + armHalfW * 1.15, nShoulder.y + 1.4, pivotUpperBody: true),
                control2: map(nShoulder.x + 0.8, nShoulder.y + 3.5, pivotUpperBody: true)
            )
            nearArm.closeSubpath()

            context.fill(
                nearArm,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: skinLight, location: 0.0),
                        .init(color: skinMid, location: 0.55),
                        .init(color: tendonCol, location: 0.85),
                        .init(color: skinMid, location: 1.0)
                    ]),
                    startPoint: map(nShoulder.x + 3, nShoulder.y, pivotUpperBody: true),
                    endPoint: mapNearHand(8.0, 0.0)
                )
            )

            // Lateral/Posterior Deltoid cap clipped cleanly inside `nearArm`
            if calfDeltoidOverlay.opacity > 0 {
                context.drawLayer { armClip in
                    armClip.clip(to: nearArm)
                    var deltoidCap = Path()
                    deltoidCap.move(to: map(nShoulder.x - armHalfW - 4.0, nShoulder.y + 4.0, pivotUpperBody: true))
                    deltoidCap.addLine(to: map(nShoulder.x + armHalfW + 4.0, nShoulder.y + 4.0, pivotUpperBody: true))
                    deltoidCap.addLine(to: map(nShoulder.x + armHalfW + 3.0, nShoulder.y - 5.4, pivotUpperBody: true))
                    deltoidCap.addQuadCurve(
                        to: map(nShoulder.x - 4.2, nShoulder.y - 10.6 * limbScale, pivotUpperBody: true),
                        control: map(nShoulder.x + 0.6, nShoulder.y - 8.6 * limbScale, pivotUpperBody: true)
                    )
                    deltoidCap.closeSubpath()
                    armClip.fill(deltoidCap, with: .color(calfDeltoidOverlay.color.opacity(calfDeltoidOverlay.opacity * 0.88)))
                }
            }

            // Deltoid sulcus, triceps line & thumb/thenar palmar crease
            var armAnatomy = Path()
            armAnatomy.move(to: map(nShoulder.x - 3.6, nShoulder.y - 10.2 * limbScale, pivotUpperBody: true))
            armAnatomy.addQuadCurve(
                to: map(nShoulder.x + armHalfW * 0.9, nShoulder.y - 5.4, pivotUpperBody: true),
                control: map(nShoulder.x + 0.6, nShoulder.y - 8.4 * limbScale, pivotUpperBody: true)
            )
            armAnatomy.move(to: map(nShoulder.x - 1.5, nShoulder.y - 9.8 * limbScale, pivotUpperBody: true))
            armAnatomy.addLine(to: map(nElbow.x - 0.4, nElbow.y + 2.0, pivotUpperBody: true))
            // Subtle thenar / thumb base crease on near hand
            armAnatomy.move(to: mapNearHand(2.2, 0.2))
            armAnatomy.addQuadCurve(
                to: mapNearHand(5.4, 1.45),
                control: mapNearHand(3.8, 1.35)
            )
            context.stroke(armAnatomy, with: .color(septumInk), style: StrokeStyle(lineWidth: 0.82, lineCap: .round))
            context.stroke(nearArm, with: .color(outlineInk), lineWidth: 1.05)
        }
    }
}

/// Interactive customization sheet for the Gait Biomechanics stencil figure, showing HealthKit
/// auto-detected values alongside live-previewable overrides for Form, Height, and Build.
struct GaitBodyProfileSheet: View {
    let detected: DetectedBodyProfile
    let summaryPreview: GaitBiomechanics30dSummary?
    @Binding var overrides: GaitProfileOverrides
    @Environment(\.dismiss) private var dismiss

    private var resolved: ResolvedGaitBodyProfile {
        ResolvedGaitBodyProfile.resolve(detected: detected, overrides: overrides)
    }

    private var previewSummary: GaitBiomechanics30dSummary {
        if let summaryPreview { return summaryPreview }
        let now = Date()
        return GaitBiomechanics30dSummary.build(
            walkingSpeed30d: [TimedQuantitySample(date: now, value: 1.34)],
            stepLength30d: [TimedQuantitySample(date: now, value: 0.72)],
            asymmetry30d: [TimedQuantitySample(date: now, value: 0.015)],
            doubleSupport30d: [TimedQuantitySample(date: now, value: 0.27)],
            steadiness30d: [TimedQuantitySample(date: now, value: 0.88)],
            detectedBodyProfile: detected,
            windowEnd: now
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                            .fill(AppTheme.Colors.insetSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                                    .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                            )

                        GaitSilhouetteCanvas(
                            summary: previewSummary,
                            bodyProfile: resolved,
                            focusedMetric: nil
                        )
                        .frame(height: 196)
                        .padding(.horizontal, 8)
                    }
                    .frame(height: 204)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                } footer: {
                    Text(healthDetectionFooter)
                }

                Section("Form (Silhouette)") {
                    Picker("Form", selection: Binding(
                        get: { overrides.formRawValue },
                        set: { raw in
                            withAnimation(AppTheme.Animations.chartUpdate) {
                                overrides.formOverride = raw == "auto" ? nil : GaitBodyForm(rawValue: raw)
                            }
                        }
                    )) {
                        Text(detected.sex.map { "Auto (\($0.title))" } ?? "Auto").tag("auto")
                        ForEach(GaitBodyForm.allCases) { item in
                            Text(item.title).tag(item.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Build") {
                    Picker("Build", selection: Binding(
                        get: { overrides.buildRawValue },
                        set: { raw in
                            withAnimation(AppTheme.Animations.chartUpdate) {
                                overrides.buildOverride = raw == "auto" ? nil : GaitBodyBuild(rawValue: raw)
                            }
                        }
                    )) {
                        Text(detected.inferredBuild.map { "Auto (\($0.title))" } ?? "Auto").tag("auto")
                        ForEach(GaitBodyBuild.allCases) { item in
                            Text(item.title).tag(item.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle(
                        "Use Apple Health Height",
                        isOn: Binding(
                            get: { overrides.heightCmOverride == nil },
                            set: { useAuto in
                                withAnimation(AppTheme.Animations.chartUpdate) {
                                    if useAuto {
                                        overrides.heightCmOverride = nil
                                    } else {
                                        overrides.heightCmOverride = detected.heightCm ?? resolved.form.defaultHeightCm
                                    }
                                }
                            }
                        )
                    )

                    if let customCm = overrides.heightCmOverride {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Custom Height")
                                    .font(.subheadline)
                                Spacer()
                                Text(ResolvedGaitBodyProfile.formatHeightWithImperial(customCm))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(AppTheme.Colors.teal)
                                    .monospacedDigit()
                            }
                            Slider(
                                value: Binding(
                                    get: { customCm },
                                    set: { overrides.heightCmOverride = $0.rounded() }
                                ),
                                in: 140...210,
                                step: 1
                            )
                            .tint(AppTheme.Colors.teal)
                        }
                    } else {
                        HStack {
                            Text("Active Height")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(ResolvedGaitBodyProfile.formatHeightWithImperial(resolved.heightCm))
                                .fontWeight(.medium)
                                .monospacedDigit()
                            if detected.heightCm == nil {
                                Text("(default)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Height & Proportions")
                }

                Section {
                    Toggle(
                        "Use Apple Health Weight",
                        isOn: Binding(
                            get: { overrides.weightKgOverride == nil },
                            set: { useAuto in
                                withAnimation(AppTheme.Animations.chartUpdate) {
                                    if useAuto {
                                        overrides.weightKgOverride = nil
                                    } else {
                                        overrides.weightKgOverride = detected.weightKg ?? 72.0
                                    }
                                }
                            }
                        )
                    )

                    if let customKg = overrides.weightKgOverride {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Custom Weight")
                                    .font(.subheadline)
                                Spacer()
                                Text(ResolvedGaitBodyProfile.formatWeightWithImperial(customKg))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(AppTheme.Colors.teal)
                                    .monospacedDigit()
                            }
                            Slider(
                                value: Binding(
                                    get: { customKg },
                                    set: { overrides.weightKgOverride = ($0 * 2.0).rounded() / 2.0 }
                                ),
                                in: 35...200,
                                step: 0.5
                            )
                            .tint(AppTheme.Colors.teal)
                        }
                    } else {
                        HStack {
                            Text("Active Weight")
                                .foregroundColor(.secondary)
                            Spacer()
                            if let weightKg = resolved.weightKg {
                                Text(ResolvedGaitBodyProfile.formatWeightWithImperial(weightKg))
                                    .fontWeight(.medium)
                                    .monospacedDigit()
                            } else {
                                Text("Not recorded")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Weight")
                }

                if overrides.hasAnyOverride {
                    Section {
                        Button("Reset All to Apple Health") {
                            withAnimation(AppTheme.Animations.chartUpdate) {
                                overrides.resetToHealthData()
                            }
                        }
                        .foregroundColor(AppTheme.Colors.teal)
                    }
                }
            }
            .navigationTitle("Gait Body Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private var healthDetectionFooter: String {
        var parts: [String] = []
        if let sex = detected.sex { parts.append(sex.title) }
        if let h = detected.heightCm { parts.append("\(Int(h.rounded())) cm") }
        if let w = detected.weightKg { parts.append(ResolvedGaitBodyProfile.formatCompactWeight(w)) }
        if let b = detected.inferredBuild { parts.append("\(b.title) build") }
        if parts.isEmpty {
            return "No biological sex, height, or weight found in Apple Health yet — using defaults until set or overridden."
        }
        return "Detected from Apple Health: \(parts.joined(separator: " · "))."
    }
}
