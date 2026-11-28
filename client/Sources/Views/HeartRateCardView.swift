import SwiftUI
import Charts
import HealthKit

struct HeartRateSamplePoint: Equatable, Sendable {
    let date: Date
    let bpm: Double
}

struct HeartRateWorkoutWindow: Identifiable, Equatable, Sendable, Codable {
    var id: String { "\(activityName)-\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))" }
    let start: Date
    let end: Date
    let activityName: String
    let symbolName: String
    let durationMinutes: Int
    let activeKilocalories: Int?
    let isWatchSource: Bool

    init(
        start: Date,
        end: Date,
        activityName: String,
        symbolName: String,
        durationMinutes: Int,
        activeKilocalories: Int?,
        isWatchSource: Bool = false
    ) {
        self.start = start
        self.end = end
        self.activityName = activityName
        self.symbolName = symbolName
        self.durationMinutes = durationMinutes
        self.activeKilocalories = activeKilocalories
        self.isWatchSource = isWatchSource
    }

    var midpoint: Date {
        start.addingTimeInterval(end.timeIntervalSince(start) / 2.0)
    }

    static func descriptor(for activityType: HKWorkoutActivityType) -> (name: String, symbol: String) {
        switch activityType {
        case .running: return ("Run", "figure.run")
        case .walking: return ("Walk", "figure.walk")
        case .cycling: return ("Cycle", "bicycle")
        case .traditionalStrengthTraining, .functionalStrengthTraining:
            return ("Strength", "dumbbell.fill")
        case .crossTraining: return ("Cross Train", "figure.cross.training")
        case .rowing: return ("Row", "figure.rower")
        case .yoga: return ("Yoga", "figure.yoga")
        case .swimming: return ("Swim", "figure.pool.swim")
        case .hiking: return ("Hike", "figure.hiking")
        case .mixedCardio, .highIntensityIntervalTraining:
            return ("Cardio", "flame.fill")
        case .preparationAndRecovery, .cooldown, .flexibility:
            return ("Recovery", "figure.cooldown")
        default:
            return ("Workout", "figure.mixed.cardio")
        }
    }
}

struct HeartRateSleepWindow: Identifiable, Equatable, Sendable, Codable {
    var id: String { "sleep-\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))" }
    let start: Date
    let end: Date
    let asleepSeconds: TimeInterval

    var midpoint: Date {
        start.addingTimeInterval(end.timeIntervalSince(start) / 2.0)
    }

    /// Groups asleep `SleepSegment`s into continuous sleep windows, bridging brief
    /// mid-sleep awakenings up to `maxGap` while keeping separate naps distinct.
    static func windows(
        from segments: [SleepSegment],
        maxGap: TimeInterval = 45 * 60
    ) -> [HeartRateSleepWindow] {
        let asleepIntervals = Sleep24hSummary.mergeIntervals(
            segments.filter { $0.stage.isAsleep }.map { ($0.start, $0.end) }
        )
        guard let first = asleepIntervals.first else { return [] }

        var clusters: [(start: Date, end: Date, asleepSeconds: TimeInterval)] = [
            (first.0, first.1, first.1.timeIntervalSince(first.0))
        ]

        for (s, e) in asleepIntervals.dropFirst() {
            let lastIdx = clusters.count - 1
            if s.timeIntervalSince(clusters[lastIdx].end) <= maxGap {
                clusters[lastIdx].end = max(clusters[lastIdx].end, e)
                clusters[lastIdx].asleepSeconds += e.timeIntervalSince(s)
            } else {
                clusters.append((s, e, e.timeIntervalSince(s)))
            }
        }

        return clusters.compactMap { cluster in
            guard cluster.end.timeIntervalSince(cluster.start) >= 60,
                  cluster.asleepSeconds >= 60 else {
                return nil
            }
            return HeartRateSleepWindow(
                start: cluster.start,
                end: cluster.end,
                asleepSeconds: cluster.asleepSeconds
            )
        }
    }
}

struct HeartRateBucket: Identifiable, Equatable, Sendable, Codable {
    var id: TimeInterval { date.timeIntervalSince1970 }
    let date: Date
    let minBPM: Double
    let maxBPM: Double
    let avgBPM: Double
    let count: Int
    /// Breaks `LineMark`/`AreaMark` cleanly across multi-bucket wearing gaps (e.g. Watch charging).
    let segmentId: Int
}

struct HeartRate24hSummary: Equatable, Sendable, Codable {
    let windowStart: Date
    let windowEnd: Date
    let buckets: [HeartRateBucket]
    let workouts: [HeartRateWorkoutWindow]
    let sleepWindows: [HeartRateSleepWindow]
    let latestBPM: Double?
    let minBPM: Double?
    let maxBPM: Double?
    let restingHeartRateBPM: Double?
    let hrvMilliseconds: Double?
    let hrvIs24hAverage: Bool
    /// Precomputed once off-MainActor so SwiftUI chart rendering does zero per-frame math.
    let yAxisDomain: ClosedRange<Double>

    func workout(at date: Date) -> HeartRateWorkoutWindow? {
        workouts.first { date >= $0.start && date <= $0.end }
    }

    func sleepWindow(at date: Date) -> HeartRateSleepWindow? {
        sleepWindows.first { date >= $0.start && date <= $0.end }
    }

    var totalSleepSeconds: TimeInterval {
        sleepWindows.reduce(0) { $0 + $1.asleepSeconds }
    }

    var totalActivitySeconds: TimeInterval {
        Sleep24hSummary.mergeIntervals(workouts.map { ($0.start, $0.end) })
            .reduce(0) { $0 + max(0, $1.1.timeIntervalSince($1.0)) }
    }

    private static func workoutsRepresentSameSession(
        _ lhs: HeartRateWorkoutWindow,
        _ rhs: HeartRateWorkoutWindow
    ) -> Bool {
        let overlapStart = max(lhs.start, rhs.start)
        let overlapEnd = min(lhs.end, rhs.end)
        let overlap = overlapEnd.timeIntervalSince(overlapStart)
        guard overlap > 0 else { return false }
        let shorter = min(
            max(1, lhs.end.timeIntervalSince(lhs.start)),
            max(1, rhs.end.timeIntervalSince(rhs.start))
        )
        return overlap >= 0.5 * shorter
    }

    private static func prefersWorkout(
        _ candidate: HeartRateWorkoutWindow,
        over existing: HeartRateWorkoutWindow
    ) -> Bool {
        if candidate.isWatchSource != existing.isWatchSource {
            return candidate.isWatchSource
        }
        if (candidate.activeKilocalories != nil) != (existing.activeKilocalories != nil) {
            return candidate.activeKilocalories != nil
        }
        let candKcal = candidate.activeKilocalories ?? -1
        let existKcal = existing.activeKilocalories ?? -1
        if candKcal != existKcal {
            return candKcal > existKcal
        }
        return candidate.end.timeIntervalSince(candidate.start) > existing.end.timeIntervalSince(existing.start)
    }

    func nearestBucket(to date: Date, maxDistance: TimeInterval = 45 * 60) -> HeartRateBucket? {
        guard !buckets.isEmpty else { return nil }
        // Binary search on sorted bucket dates in O(log B).
        var low = 0
        var high = buckets.count - 1
        while low < high {
            let mid = (low + high) / 2
            if buckets[mid].date < date {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let candidate: HeartRateBucket
        if low == 0 {
            candidate = buckets[0]
        } else {
            let before = buckets[low - 1]
            let after = buckets[low]
            candidate = abs(before.date.timeIntervalSince(date)) <= abs(after.date.timeIntervalSince(date)) ? before : after
        }
        return abs(candidate.date.timeIntervalSince(date)) <= maxDistance ? candidate : nil
    }

    static func deduplicateAndClipWorkouts(
        _ workouts: [HeartRateWorkoutWindow],
        windowStart: Date,
        windowEnd: Date
    ) -> [HeartRateWorkoutWindow] {
        var clippedCandidates: [HeartRateWorkoutWindow] = []
        clippedCandidates.reserveCapacity(workouts.count)
        for workout in workouts {
            let s = max(workout.start, windowStart)
            let e = min(workout.end, windowEnd)
            guard e.timeIntervalSince(s) >= 60 else { continue }
            clippedCandidates.append(HeartRateWorkoutWindow(
                start: s,
                end: e,
                activityName: workout.activityName,
                symbolName: workout.symbolName,
                durationMinutes: workout.durationMinutes,
                activeKilocalories: workout.activeKilocalories,
                isWatchSource: workout.isWatchSource
            ))
        }
        clippedCandidates.sort { $0.start < $1.start }

        var clippedWorkouts: [HeartRateWorkoutWindow] = []
        for candidate in clippedCandidates {
            if let matchIdx = clippedWorkouts.firstIndex(where: { workoutsRepresentSameSession($0, candidate) }) {
                if prefersWorkout(candidate, over: clippedWorkouts[matchIdx]) {
                    clippedWorkouts[matchIdx] = candidate
                }
            } else {
                clippedWorkouts.append(candidate)
            }
        }
        clippedWorkouts.sort { $0.start < $1.start }
        return clippedWorkouts
    }

    static func clipSleepWindows(
        _ sleepWindows: [HeartRateSleepWindow],
        windowStart: Date,
        windowEnd: Date
    ) -> [HeartRateSleepWindow] {
        sleepWindows.compactMap { sleep in
            let s = max(sleep.start, windowStart)
            let e = min(sleep.end, windowEnd)
            let span = e.timeIntervalSince(s)
            guard span >= 60 else { return nil }
            let originalSpan = max(1, sleep.end.timeIntervalSince(sleep.start))
            let scaledAsleep = (s == sleep.start && e == sleep.end)
                ? sleep.asleepSeconds
                : min(span, sleep.asleepSeconds * (span / originalSpan))
            guard scaledAsleep >= 60 else { return nil }
            return HeartRateSleepWindow(start: s, end: e, asleepSeconds: scaledAsleep)
        }.sorted { $0.start < $1.start }
    }

    static func build(
        samples: [HeartRateSamplePoint],
        workouts: [HeartRateWorkoutWindow] = [],
        sleepWindows: [HeartRateSleepWindow] = [],
        restingHeartRateBPM: Double?,
        hrvSamples24h: [Double],
        fallbackHRV: Double?,
        windowEnd: Date,
        bucketInterval: TimeInterval = 15 * 60,
        gapBreakThreshold: TimeInterval = 45 * 60
    ) -> HeartRate24hSummary {
        let windowStart = windowEnd.addingTimeInterval(-24 * 60 * 60)
        let inWindow = samples
            .filter { $0.bpm.isFinite && $0.bpm > 0 && $0.date >= windowStart && $0.date <= windowEnd }
            .sorted { $0.date < $1.date }

        let clippedWorkouts = deduplicateAndClipWorkouts(
            workouts,
            windowStart: windowStart,
            windowEnd: windowEnd
        )
        let clippedSleep = clipSleepWindows(
            sleepWindows,
            windowStart: windowStart,
            windowEnd: windowEnd
        )

        let latestBPM = inWindow.last?.bpm
        let minBPM = inWindow.map(\.bpm).min()
        let maxBPM = inWindow.map(\.bpm).max()

        var grouped: [Int: [Double]] = [:]
        for sample in inWindow {
            let index = max(0, Int(sample.date.timeIntervalSince(windowStart) / bucketInterval))
            grouped[index, default: []].append(sample.bpm)
        }

        let sortedIndices = grouped.keys.sorted()
        var buckets: [HeartRateBucket] = []
        buckets.reserveCapacity(sortedIndices.count)

        var segmentId = 0
        var previousDate: Date?
        for index in sortedIndices {
            guard let values = grouped[index], !values.isEmpty else { continue }
            let rawBucketDate = windowStart.addingTimeInterval((Double(index) + 0.5) * bucketInterval)
            let bucketDate = min(windowEnd, max(windowStart, rawBucketDate))
            if let prev = previousDate, bucketDate.timeIntervalSince(prev) > gapBreakThreshold {
                segmentId += 1
            }
            previousDate = bucketDate

            let lo = values.min() ?? values[0]
            let hi = values.max() ?? values[0]
            let avg = values.reduce(0, +) / Double(values.count)
            buckets.append(HeartRateBucket(
                date: bucketDate,
                minBPM: lo,
                maxBPM: hi,
                avgBPM: avg,
                count: values.count,
                segmentId: segmentId
            ))
        }

        let hrvAvg: Double?
        let is24hAvg: Bool
        if !hrvSamples24h.isEmpty {
            hrvAvg = hrvSamples24h.reduce(0, +) / Double(hrvSamples24h.count)
            is24hAvg = true
        } else {
            hrvAvg = fallbackHRV
            is24hAvg = false
        }

        var domainLow = minBPM ?? 50
        var domainHigh = maxBPM ?? 110
        if let rhr = restingHeartRateBPM {
            domainLow = min(domainLow, rhr)
            domainHigh = max(domainHigh, rhr)
        }
        let paddedLow = max(30, floor((domainLow - 8) / 10) * 10)
        let paddedHigh = max(paddedLow + 20, ceil((domainHigh + 8) / 10) * 10)

        return HeartRate24hSummary(
            windowStart: windowStart,
            windowEnd: windowEnd,
            buckets: buckets,
            workouts: clippedWorkouts,
            sleepWindows: clippedSleep,
            latestBPM: latestBPM,
            minBPM: minBPM,
            maxBPM: maxBPM,
            restingHeartRateBPM: restingHeartRateBPM,
            hrvMilliseconds: hrvAvg,
            hrvIs24hAverage: is24hAvg,
            yAxisDomain: paddedLow...paddedHigh
        )
    }
}

struct HeartRateCardView: View {
    let summary: HeartRate24hSummary?
    let isAuthorized: Bool
    let isLoading: Bool
    var vitalsStore: HealthVitalsStore? = nil
    var healthStore: HKHealthStore? = nil

    @AppStorage("cardCollapsed_heartRate") private var isCollapsed = false
    @State private var selectedBucket: HeartRateBucket?
    @State private var scale: ChartTimeScale = .day
    @State private var periodOffset: Int = 0
    @State private var comparisonMode: PeriodComparisonMode = .off
    @State private var explorerSummary: HealthVitalsStore.HeartRatePeriodComparisonSummary?
    @State private var isExplorerLoading = false
    @State private var selectedExplorerPoint: TimeSeriesBucketPoint?

    private var isDefaultWindow: Bool {
        scale == .day && periodOffset == 0 && comparisonMode == .off
    }

    private var resolvedWindow: ResolvedPeriodWindow {
        ResolvedPeriodWindow.resolve(
            scale: scale,
            periodOffset: periodOffset,
            comparison: comparisonMode
        )
    }

    private var queryTaskKey: String {
        "\(scale.rawValue)|\(periodOffset)|\(comparisonMode.rawValue)|\(isAuthorized)"
    }

    var body: some View {
        let window = explorerSummary?.heartRate.window ?? resolvedWindow

        CollapsibleCard(isCollapsed: $isCollapsed, accessibilityTitle: "Heart Rate") {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: "heart.fill")
                        .font(.subheadline)
                        .foregroundColor(AppTheme.Colors.coral)
                    Text("Heart Rate")
                        .font(.system(.headline, design: .rounded))
                        .foregroundColor(.primary)
                }

                Text(subtitleText(window: window))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        } headerTrailing: {
            if let readout = headerReadout {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(readout)
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .foregroundColor(AppTheme.Colors.coral)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("bpm")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                }
                .padding(.top, 1)
                .animation(AppTheme.Animations.readoutUpdate, value: readout)
            }
        } content: {
            if !isAuthorized {
                Text("Grant Health access to view your heart rate, RHR, and HRV trends.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else {
                HStack(spacing: 12) {
                    MetricIndicatorTile(
                        title: "RHR",
                        icon: "heart.text.square.fill",
                        tint: AppTheme.Colors.slateTeal,
                        value: displayedRHR.map { "\(Int($0.rounded()))" } ?? "—",
                        unit: displayedRHR != nil ? "bpm" : "",
                        caption: isDefaultWindow ? "Resting" : "\(window.primaryShortLabel) avg"
                    )

                    MetricIndicatorTile(
                        title: "HRV",
                        icon: "waveform.path.ecg",
                        tint: AppTheme.Colors.emerald,
                        value: displayedHRV.map { "\(Int($0.rounded()))" } ?? "—",
                        unit: displayedHRV != nil ? "ms" : "",
                        caption: isDefaultWindow
                            ? ((summary?.hrvIs24hAverage ?? true) ? "24h avg" : "Latest")
                            : "\(window.primaryShortLabel) avg"
                    )
                }

                PeriodComparisonBar(
                    scale: $scale,
                    periodOffset: $periodOffset,
                    comparisonMode: $comparisonMode,
                    window: window,
                    accent: AppTheme.Colors.coral,
                    deltaBadgeText: explorerDeltaText(window: window),
                    deltaBadgeColor: explorerDeltaColor
                )

                if isDefaultWindow {
                    if let summary, !summary.buckets.isEmpty {
                        heartRateChart(summary)
                            .frame(height: 205)

                        if !summary.sleepWindows.isEmpty || !summary.workouts.isEmpty {
                            eventSummaryStrip(summary)
                        }

                        HStack(spacing: 10) {
                            legendChip(color: AppTheme.Colors.coral, label: "HR", isDashed: false)
                            if summary.restingHeartRateBPM != nil {
                                legendChip(color: AppTheme.Colors.slateTeal, label: "RHR", isDashed: true)
                            }
                            if !summary.sleepWindows.isEmpty {
                                legendChip(color: AppTheme.Colors.sleepDeep, label: "Sleep", isDashed: false)
                            }
                            if !summary.workouts.isEmpty {
                                legendChip(color: AppTheme.Colors.ochre, label: "Activity", isDashed: false)
                            }
                            Spacer(minLength: 4)
                            Text(selectedBucket == nil ? "Hold & drag" : selectedSampleCountLabel)
                                .font(.caption2)
                                .foregroundColor(.secondary.opacity(0.85))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .padding(.top, 2)
                    } else if isLoading {
                        HStack {
                            Spacer()
                            ProgressView()
                                .padding(.vertical, 52)
                            Spacer()
                        }
                    } else {
                        Text("No heart rate samples recorded in the last 24 hours.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 40)
                    }
                } else if let explorer = explorerSummary, !explorer.heartRate.isEmpty {
                    let hrSummary = explorer.heartRate
                    MultiScaleComparisonLineChart(
                        summary: hrSummary,
                        seriesTitle: "Heart Rate",
                        accent: AppTheme.Colors.coral,
                        showMinMaxRangeBars: true,
                        sleepWindows: window.scale == .day ? explorer.sleepWindows : [],
                        workoutWindows: window.scale == .day ? explorer.workouts : [],
                        formatValue: { "\(Int($0.rounded()))" },
                        formatAxisValue: { "\(Int($0.rounded()))" },
                        selectedPoint: $selectedExplorerPoint
                    )
                    .frame(height: 200)

                    if hasExplorerEventChips(explorer, scale: window.scale) {
                        explorerEventSummaryStrip(explorer, window: window)
                    }

                    HStack(spacing: 10) {
                        legendChip(color: AppTheme.Colors.coral, label: window.scale == .day ? "HR" : "\(window.primaryShortLabel) avg & range", isDashed: false)
                        if window.hasComparison, let compShort = window.comparisonShortLabel {
                            legendChip(color: AppTheme.Colors.slateTeal, label: "vs \(compShort)", isDashed: true)
                        } else if let avg = hrSummary.primaryAverage {
                            legendChip(color: AppTheme.Colors.slateTeal, label: "Avg \(Int(avg.rounded())) bpm", isDashed: true)
                        }
                        if window.scale == .day && !explorer.sleepWindows.isEmpty {
                            legendChip(color: AppTheme.Colors.sleepDeep, label: "Sleep", isDashed: false)
                        }
                        if window.scale == .day && !explorer.workouts.isEmpty {
                            legendChip(color: AppTheme.Colors.ochre, label: "Activity", isDashed: false)
                        }
                        Spacer(minLength: 4)
                        Text(explorerFooterLabel(hrSummary: hrSummary, window: window))
                            .font(.caption2)
                            .foregroundColor(.secondary.opacity(0.85))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .padding(.top, 2)
                } else if isExplorerLoading || isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                            .padding(.vertical, 52)
                        Spacer()
                    }
                } else {
                    Text("No heart rate samples recorded in \(window.primaryLabel.lowercased()).")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 40)
                }
            }
        }
        .onChange(of: queryTaskKey) {
            selectedBucket = nil
            selectedExplorerPoint = nil
        }
        .task(id: queryTaskKey) {
            guard isAuthorized, !isDefaultWindow,
                  let vitalsStore, let healthStore else {
                explorerSummary = nil
                isExplorerLoading = false
                return
            }
            isExplorerLoading = true
            let win = resolvedWindow
            let loaded = await vitalsStore.loadHeartRateComparison(
                healthStore: healthStore,
                window: win
            )
            guard !Task.isCancelled else { return }
            withAnimation(AppTheme.Animations.chartUpdate) {
                explorerSummary = loaded
                isExplorerLoading = false
            }
        }
    }

    private var displayedRHR: Double? {
        isDefaultWindow ? summary?.restingHeartRateBPM : explorerSummary?.restingHeartRateAverage
    }

    private var displayedHRV: Double? {
        isDefaultWindow ? summary?.hrvMilliseconds : explorerSummary?.hrvAverage
    }

    private var headerReadout: String? {
        if isDefaultWindow {
            if let bucket = selectedBucket {
                return "\(Int(bucket.avgBPM.rounded()))"
            }
            return summary?.latestBPM.map { "\(Int($0.rounded()))" }
        }
        if let pt = selectedExplorerPoint {
            return "\(Int(pt.value.rounded()))"
        }
        return explorerSummary?.heartRate.primaryAverage.map { "\(Int($0.rounded()))" }
    }

    private func explorerDeltaText(window: ResolvedPeriodWindow) -> String? {
        guard !isDefaultWindow, let delta = explorerSummary?.heartRate.delta else { return nil }
        let r = Int(delta.rounded())
        let formatted = "\(r > 0 ? "+" : "")\(r) bpm"
        if window.hasComparison, let compShort = window.comparisonShortLabel {
            return "\(formatted) vs \(compShort)"
        }
        return formatted
    }

    private var explorerDeltaColor: Color {
        guard !isDefaultWindow, let delta = explorerSummary?.heartRate.delta else { return .secondary }
        if abs(delta) < 1.0 { return .secondary }
        return delta < 0 ? AppTheme.Colors.emerald : AppTheme.Colors.coral
    }

    private func explorerFooterLabel(
        hrSummary: ComparisonMetricSummary,
        window: ResolvedPeriodWindow
    ) -> String {
        guard let pt = selectedExplorerPoint else { return "Hold & drag" }
        let tol: TimeInterval = window.scale == .day ? 90 * 60 : (window.scale == .year ? 20 * 86_400 : 18 * 3600)
        if window.hasComparison,
           let comp = hrSummary.nearestComparison(to: pt.date, maxDistance: tol) {
            let cDate = MultiScaleComparisonLineChart.formatPointDate(comp.originalDate, scale: window.scale)
            return "\(cDate): \(Int(comp.value.rounded())) bpm"
        }
        if let lo = pt.minValue, let hi = pt.maxValue {
            return "\(Int(lo.rounded()))–\(Int(hi.rounded())) bpm"
        }
        return "Avg \(Int(pt.value.rounded())) bpm"
    }

    private func subtitleText(window: ResolvedPeriodWindow) -> String {
        if isDefaultWindow {
            if let bucket = selectedBucket {
                let time = bucket.date.formatted(date: .omitted, time: .shortened)
                let lo = Int(bucket.minBPM.rounded())
                let hi = Int(bucket.maxBPM.rounded())
                let bpmRange = lo == hi ? "\(lo) bpm" : "\(lo)–\(hi) bpm"
                if let workout = summary?.workout(at: bucket.date) {
                    return "\(time) · \(workout.activityName) · \(bpmRange)"
                }
                if summary?.sleepWindow(at: bucket.date) != nil {
                    return "\(time) · Sleep · \(bpmRange)"
                }
                return "\(time) · \(bpmRange)"
            }
            if let minBPM = summary?.minBPM, let maxBPM = summary?.maxBPM {
                return "\(Int(minBPM.rounded()))–\(Int(maxBPM.rounded())) bpm · Last 24h"
            }
            return "Last 24 hours"
        }

        if let pt = selectedExplorerPoint {
            let dStr = MultiScaleComparisonLineChart.formatPointDate(pt.originalDate, scale: window.scale)
            let rangeText: String = {
                if let lo = pt.minValue, let hi = pt.maxValue {
                    let loI = Int(lo.rounded())
                    let hiI = Int(hi.rounded())
                    return loI == hiI ? "\(loI) bpm" : "\(loI)–\(hiI) bpm"
                }
                return "Avg \(Int(pt.value.rounded())) bpm"
            }()
            if window.scale == .day, let explorer = explorerSummary {
                if let workout = explorer.workout(at: pt.date) {
                    return "\(dStr) · \(workout.activityName) · \(rangeText)"
                }
                if explorer.sleepWindow(at: pt.date) != nil {
                    return "\(dStr) · Sleep · \(rangeText)"
                }
            }
            return "\(dStr) · \(rangeText)"
        }
        if window.hasComparison,
           let pAvg = explorerSummary?.heartRate.primaryAverage,
           let cAvg = explorerSummary?.heartRate.comparisonAverage,
           let compShort = window.comparisonShortLabel {
            return "Avg \(Int(pAvg.rounded())) vs \(Int(cAvg.rounded())) bpm (\(compShort))"
        }
        if let hr = explorerSummary?.heartRate, !hr.primaryPoints.isEmpty {
            let mins = hr.primaryPoints.compactMap { $0.minValue ?? $0.value }
            let maxs = hr.primaryPoints.compactMap { $0.maxValue ?? $0.value }
            if let lo = mins.min(), let hi = maxs.max() {
                return "\(Int(lo.rounded()))–\(Int(hi.rounded())) bpm · \(window.primaryLabel)"
            }
        }
        return window.primaryLabel
    }

    private func eventSummaryStrip(_ summary: HeartRate24hSummary) -> some View {
        let activeWorkout = selectedBucket.flatMap { summary.workout(at: $0.date) }
        let isSleepHighlighted = activeWorkout == nil &&
            (selectedBucket.flatMap { summary.sleepWindow(at: $0.date) } != nil)
        let isActivityHighlighted = activeWorkout != nil

        return HStack(spacing: 8) {
            if !summary.sleepWindows.isEmpty {
                eventChip(
                    symbolName: "moon.zzz.fill",
                    title: "Sleep",
                    detail: "· \(Sleep24hSummary.formatDuration(summary.totalSleepSeconds))",
                    tint: AppTheme.Colors.sleepDeep,
                    isHighlighted: isSleepHighlighted
                )
            }
            if !summary.workouts.isEmpty {
                let symbol = summary.workouts.count == 1
                    ? summary.workouts[0].symbolName
                    : "figure.mixed.cardio"
                eventChip(
                    symbolName: symbol,
                    title: "Activities",
                    detail: "· \(Sleep24hSummary.formatDuration(summary.totalActivitySeconds))",
                    tint: AppTheme.Colors.ochre,
                    isHighlighted: isActivityHighlighted
                )
            }
            Spacer(minLength: 0)
        }
    }

    private func hasExplorerEventChips(
        _ explorer: HealthVitalsStore.HeartRatePeriodComparisonSummary,
        scale: ChartTimeScale
    ) -> Bool {
        if scale == .day {
            return !explorer.sleepWindows.isEmpty || !explorer.workouts.isEmpty
        }
        return explorer.averageSleepSecondsPerNight != nil || explorer.averageWorkoutSecondsPerDay != nil
    }

    private func explorerEventSummaryStrip(
        _ explorer: HealthVitalsStore.HeartRatePeriodComparisonSummary,
        window: ResolvedPeriodWindow
    ) -> some View {
        let activeWorkout: HeartRateWorkoutWindow? = window.scale == .day
            ? selectedExplorerPoint.flatMap { explorer.workout(at: $0.date) }
            : nil
        let isSleepHighlighted: Bool = window.scale == .day && activeWorkout == nil &&
            (selectedExplorerPoint.flatMap { explorer.sleepWindow(at: $0.date) } != nil)
        let isActivityHighlighted: Bool = (activeWorkout != nil)

        return HStack(spacing: 8) {
            if window.scale == .day {
                if !explorer.sleepWindows.isEmpty {
                    let deltaText = formatDurationDelta(
                        current: explorer.totalSleepSeconds,
                        comparison: window.hasComparison ? explorer.comparisonAverageSleepSeconds : nil
                    )
                    eventChip(
                        symbolName: "moon.zzz.fill",
                        title: "Sleep",
                        detail: "· \(Sleep24hSummary.formatDuration(explorer.totalSleepSeconds))\(deltaText)",
                        tint: AppTheme.Colors.sleepDeep,
                        isHighlighted: isSleepHighlighted
                    )
                }
                if !explorer.workouts.isEmpty {
                    let symbol = explorer.workouts.count == 1
                        ? explorer.workouts[0].symbolName
                        : "figure.mixed.cardio"
                    let deltaText = formatDurationDelta(
                        current: explorer.totalWorkoutSeconds,
                        comparison: window.hasComparison ? explorer.comparisonAverageWorkoutSeconds : nil
                    )
                    eventChip(
                        symbolName: symbol,
                        title: "Activities",
                        detail: "· \(Sleep24hSummary.formatDuration(explorer.totalWorkoutSeconds))\(deltaText)",
                        tint: AppTheme.Colors.ochre,
                        isHighlighted: isActivityHighlighted
                    )
                }
            } else {
                if let avgSleep = explorer.averageSleepSecondsPerNight {
                    let deltaText = formatDurationDelta(
                        current: avgSleep,
                        comparison: window.hasComparison ? explorer.comparisonAverageSleepSeconds : nil
                    )
                    eventChip(
                        symbolName: "moon.zzz.fill",
                        title: "Avg Sleep",
                        detail: "· \(Sleep24hSummary.formatDuration(avgSleep))\(deltaText)",
                        tint: AppTheme.Colors.sleepDeep,
                        isHighlighted: false
                    )
                }
                if let avgWorkout = explorer.averageWorkoutSecondsPerDay {
                    let formatted = avgWorkout >= 60
                        ? "\(Sleep24hSummary.formatDuration(avgWorkout))/d"
                        : "0m/d"
                    let deltaText = formatDurationDelta(
                        current: avgWorkout,
                        comparison: window.hasComparison ? explorer.comparisonAverageWorkoutSeconds : nil
                    )
                    eventChip(
                        symbolName: "figure.mixed.cardio",
                        title: "Avg Workouts",
                        detail: "· \(formatted)\(deltaText)",
                        tint: AppTheme.Colors.ochre,
                        isHighlighted: false
                    )
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func formatDurationDelta(current: TimeInterval, comparison: TimeInterval?) -> String {
        guard let comparison else { return "" }
        let diffMinutes = Int(((current - comparison) / 60.0).rounded())
        guard abs(diffMinutes) >= 1 else { return "" }
        let sign = diffMinutes > 0 ? "+" : "-"
        let absMin = abs(diffMinutes)
        if absMin >= 60 {
            let h = absMin / 60
            let m = absMin % 60
            return m == 0 ? " (\(sign)\(h)h)" : " (\(sign)\(h)h\(m)m)"
        }
        return " (\(sign)\(absMin)m)"
    }

    private func eventChip(
        symbolName: String,
        title: String,
        detail: String,
        tint: Color,
        isHighlighted: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbolName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 13, height: 13)
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(detail)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(
            Capsule()
                .fill(tint.opacity(isHighlighted ? 0.24 : 0.12))
        )
        .overlay(
            Capsule()
                .strokeBorder(tint.opacity(isHighlighted ? 0.55 : 0.24), lineWidth: 1)
        )
    }

    private var selectedSampleCountLabel: String {
        guard let bucket = selectedBucket else { return "" }
        return "\(bucket.count) sample\(bucket.count == 1 ? "" : "s")"
    }

    private func legendChip(color: Color, label: String, isDashed: Bool) -> some View {
        HStack(spacing: 6) {
            if isDashed {
                HStack(spacing: 2) {
                    Capsule().fill(color).frame(width: 5, height: 2)
                    Capsule().fill(color).frame(width: 5, height: 2)
                }
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundColor(.secondary)
        }
    }

    private func heartRateChart(_ data: HeartRate24hSummary) -> some View {
        let yFloor = data.yAxisDomain.lowerBound
        let yCeiling = data.yAxisDomain.upperBound
        let latestBucket = data.buckets.last
        let activeWorkout = selectedBucket.flatMap { data.workout(at: $0.date) }
        let activeSleep = selectedBucket.flatMap { data.sleepWindow(at: $0.date) }

        return Chart {
            // Shaded sleep windows behind workouts and the heart rate trace
            ForEach(data.sleepWindows) { sleep in
                let isSleepHighlighted = (activeWorkout == nil && activeSleep?.id == sleep.id)

                RectangleMark(
                    xStart: .value("Sleep Start", sleep.start),
                    xEnd: .value("Sleep End", sleep.end),
                    yStart: .value("Floor", yFloor),
                    yEnd: .value("Ceiling", yCeiling)
                )
                .foregroundStyle(
                    isSleepHighlighted
                        ? AppTheme.Colors.sleepBandHighlightedGradient
                        : AppTheme.Colors.sleepBandGradient
                )
                .cornerRadius(4)
            }

            // Shaded workout windows behind the heart rate trace
            ForEach(data.workouts) { workout in
                let isWorkoutHighlighted = (activeWorkout?.id == workout.id)

                RectangleMark(
                    xStart: .value("Workout Start", workout.start),
                    xEnd: .value("Workout End", workout.end),
                    yStart: .value("Floor", yFloor),
                    yEnd: .value("Ceiling", yCeiling)
                )
                .foregroundStyle(
                    isWorkoutHighlighted
                        ? AppTheme.Colors.workoutBandHighlightedGradient
                        : AppTheme.Colors.workoutBandGradient
                )
                .cornerRadius(4)
            }

            ForEach(data.buckets) { bucket in
                AreaMark(
                    x: .value("Time", bucket.date),
                    yStart: .value("Floor", yFloor),
                    yEnd: .value("Avg", bucket.avgBPM),
                    series: .value("Segment", bucket.segmentId)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(AppTheme.Colors.heartAreaGradient)
            }

            if let rhr = data.restingHeartRateBPM {
                RuleMark(y: .value("RHR", rhr))
                    .foregroundStyle(AppTheme.Colors.slateTeal.opacity(0.75))
                    .lineStyle(StrokeStyle(lineWidth: 1.25, dash: [4, 4]))
                    .annotation(position: .top, alignment: .leading, spacing: 3) {
                        Text("RHR \(Int(rhr.rounded()))")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundColor(AppTheme.Colors.slateTeal)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(AppTheme.Colors.cardSurface.opacity(0.92))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(AppTheme.Colors.slateTeal.opacity(0.28), lineWidth: 0.75)
                            )
                    }
            }

            ForEach(data.buckets) { bucket in
                let isHighlighted = (selectedBucket?.id == bucket.id)

                if bucket.maxBPM - bucket.minBPM >= 1.5 {
                    BarMark(
                        x: .value("Time", bucket.date),
                        yStart: .value("Min", bucket.minBPM),
                        yEnd: .value("Max", bucket.maxBPM),
                        width: .fixed(isHighlighted ? 6 : 4)
                    )
                    .foregroundStyle(
                        isHighlighted
                            ? AppTheme.Colors.heartRangeHighlightedGradient
                            : AppTheme.Colors.heartRangeGradient
                    )
                    .cornerRadius(3)
                }

                LineMark(
                    x: .value("Time", bucket.date),
                    y: .value("Avg", bucket.avgBPM),
                    series: .value("Segment", bucket.segmentId)
                )
                .foregroundStyle(AppTheme.Colors.heartLineGradient)
                .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.catmullRom)
            }

            if selectedBucket == nil, let latest = latestBucket {
                PointMark(
                    x: .value("Time", latest.date),
                    y: .value("Avg", latest.avgBPM)
                )
                .foregroundStyle(AppTheme.Colors.coral.opacity(0.22))
                .symbolSize(140)

                PointMark(
                    x: .value("Time", latest.date),
                    y: .value("Avg", latest.avgBPM)
                )
                .foregroundStyle(AppTheme.Colors.coral)
                .symbolSize(34)
            }

            if let selected = selectedBucket {
                RuleMark(x: .value("Selected", selected.date))
                    .foregroundStyle(AppTheme.Colors.coral.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1.25))

                PointMark(
                    x: .value("Time", selected.date),
                    y: .value("Avg", selected.avgBPM)
                )
                .foregroundStyle(AppTheme.Colors.cardSurface)
                .symbolSize(90)

                PointMark(
                    x: .value("Time", selected.date),
                    y: .value("Avg", selected.avgBPM)
                )
                .foregroundStyle(AppTheme.Colors.coralDeep)
                .symbolSize(42)
            }
        }
        .chartXScale(domain: data.windowStart...data.windowEnd)
        .chartYScale(domain: data.yAxisDomain)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) { value in
                AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                    .foregroundStyle(AppTheme.Colors.gridLine)
                AxisValueLabel(anchor: .top) {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated))))
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                    .foregroundStyle(AppTheme.Colors.gridLine)
                AxisValueLabel {
                    if let bpm = value.as(Double.self) {
                        Text("\(Int(bpm.rounded()))")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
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
                    let nearest = data.nearestBucket(to: date)
                    if nearest != selectedBucket {
                        selectedBucket = nearest
                    }
                },
                onEnd: {
                    if selectedBucket != nil {
                        withAnimation(AppTheme.Animations.scrubRelease) {
                            selectedBucket = nil
                        }
                    }
                }
            )
        }
        .disableChartAxisAnimations()
    }
}
