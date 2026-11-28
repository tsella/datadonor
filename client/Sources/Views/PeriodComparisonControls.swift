import SwiftUI
import Charts

/// Compact, intuitive two-row control bar for any dashboard card:
/// - Row 1: `D · W · M · Y` segmented horizon selector + `Compare` menu pill (`DoD`/`WoW`/`MoM`/`YoY`,
///   `Same Period Last Year`, plus a one-tap `"Last Month vs Year Ago"` preset).
/// - Row 2: `‹ Period Label ›` navigator (tap label to jump back to Current) + live comparison delta pill.
struct PeriodComparisonBar: View {
    @Binding var scale: ChartTimeScale
    @Binding var periodOffset: Int
    @Binding var comparisonMode: PeriodComparisonMode

    let window: ResolvedPeriodWindow
    let accent: Color
    var deltaBadgeText: String? = nil
    var deltaBadgeColor: Color = .secondary

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                scaleSegmentedControl

                Spacer(minLength: 4)

                compareMenuPill
            }

            HStack(spacing: 6) {
                Button {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        periodOffset -= 1
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.primary.opacity(0.8))
                        .frame(width: 26, height: 24)
                        .background(AppTheme.Colors.insetSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous \(scale.fullName)")

                Button {
                    guard periodOffset < 0 else { return }
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        periodOffset = 0
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(window.primaryLabel)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundColor(.primary)
                            .monospacedDigit()
                            .lineLimit(1)
                        if periodOffset < 0 {
                            Image(systemName: "arrow.uturn.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(accent)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .disabled(periodOffset == 0)
                .accessibilityLabel(periodOffset < 0 ? "\(window.primaryLabel), tap to return to current period" : window.primaryLabel)

                Button {
                    guard periodOffset < 0 else { return }
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        periodOffset = min(0, periodOffset + 1)
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(periodOffset < 0 ? .primary.opacity(0.8) : .secondary.opacity(0.35))
                        .frame(width: 26, height: 24)
                        .background(AppTheme.Colors.insetSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(periodOffset >= 0)
                .accessibilityLabel("Next \(scale.fullName)")

                Spacer(minLength: 4)

                if let deltaBadgeText {
                    Text(deltaBadgeText)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundColor(deltaBadgeColor)
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(deltaBadgeColor.opacity(0.13))
                        )
                } else if let compShort = window.comparisonShortLabel, window.hasComparison {
                    Text("vs \(compShort)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private var scaleSegmentedControl: some View {
        HStack(spacing: 3) {
            ForEach(ChartTimeScale.allCases) { item in
                let isSelected = (scale == item)
                Button {
                    guard scale != item else { return }
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        scale = item
                        periodOffset = 0
                        comparisonMode = comparisonMode.normalized(for: item)
                    }
                } label: {
                    Text(item.shortLabel)
                        .font(.system(size: 11.5, weight: isSelected ? .bold : .semibold, design: .rounded))
                        .foregroundColor(isSelected ? .white : .secondary)
                        .frame(width: 32, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? accent : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.fullName) aggregation")
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.Colors.insetSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        )
    }

    private var compareMenuPill: some View {
        let effectiveMode = comparisonMode.normalized(for: scale)
        let isActive = (effectiveMode != .off)

        return Menu {
            Section("Period Comparison") {
                Button {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        comparisonMode = .off
                    }
                } label: {
                    if effectiveMode == .off {
                        Label("Off", systemImage: "checkmark")
                    } else {
                        Text("Off")
                    }
                }

                Button {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        comparisonMode = .previousPeriod
                    }
                } label: {
                    let title = PeriodComparisonMode.previousPeriod.menuTitle(for: scale)
                    if effectiveMode == .previousPeriod {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }

                if scale.supportsSamePeriodLastYear {
                    Button {
                        withAnimation(AppTheme.Animations.chartUpdate) {
                            comparisonMode = .samePeriodLastYear
                        }
                    } label: {
                        let title = PeriodComparisonMode.samePeriodLastYear.menuTitle(for: scale)
                        if effectiveMode == .samePeriodLastYear {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }

            Section("Quick Presets") {
                Button {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        scale = .month
                        periodOffset = -1
                        comparisonMode = .samePeriodLastYear
                    }
                } label: {
                    Label("Last Month vs Year Ago", systemImage: "calendar.badge.clock")
                }

                Button {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        scale = .month
                        periodOffset = -1
                        comparisonMode = .previousPeriod
                    }
                } label: {
                    Label("Last Month vs Prior Month", systemImage: "arrow.left.arrow.right")
                }

                Button {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        scale = .week
                        periodOffset = 0
                        comparisonMode = .previousPeriod
                    }
                } label: {
                    Label("This Week vs Last Week", systemImage: "chart.line.uptrend.xyaxis")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                Text(effectiveMode.badgeLabel(for: scale))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .opacity(0.75)
            }
            .foregroundColor(isActive ? accent : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                Capsule()
                    .fill(isActive ? accent.opacity(0.15) : AppTheme.Colors.insetSurface)
            )
            .overlay(
                Capsule()
                    .strokeBorder(isActive ? accent.opacity(0.45) : AppTheme.Colors.cardBorder, lineWidth: 1)
            )
        }
        .accessibilityLabel("Period comparison options")
    }
}

/// Reusable Swift Charts view rendering a primary line/area (or min–max range) series alongside
/// an optional aligned comparison period overlay, with synchronized hold-and-drag scrubbing.
struct MultiScaleComparisonLineChart: View {
    let summary: ComparisonMetricSummary
    let seriesTitle: String
    let accent: Color
    var showMinMaxRangeBars: Bool = false
    var sleepWindows: [HeartRateSleepWindow] = []
    var workoutWindows: [HeartRateWorkoutWindow] = []
    let formatValue: (Double) -> String
    let formatAxisValue: (Double) -> String
    @Binding var selectedPoint: TimeSeriesBucketPoint?

    var body: some View {
        let yFloor = summary.yAxisDomain.lowerBound
        let yCeiling = summary.yAxisDomain.upperBound
        let latestPrimary = summary.primaryPoints.last
        let maxMatchDist = matchTolerance(for: summary.window.scale)
        let matchedComp: TimeSeriesBucketPoint? = selectedPoint.flatMap {
            summary.nearestComparison(to: $0.date, maxDistance: maxMatchDist)
        }
        let activeWorkout: HeartRateWorkoutWindow? = selectedPoint.flatMap { pt in
            workoutWindows.first { pt.date >= $0.start && pt.date <= $0.end }
        }
        let activeSleep: HeartRateSleepWindow? = selectedPoint.flatMap { pt in
            sleepWindows.first { pt.date >= $0.start && pt.date <= $0.end }
        }

        Chart {
            // 0. Optional shaded Sleep & Workout bands on Day views (behind traces)
            if summary.window.scale == .day {
                ForEach(sleepWindows) { sleep in
                    let isHighlighted = (activeWorkout == nil && activeSleep?.id == sleep.id)
                    RectangleMark(
                        xStart: .value("Sleep Start", sleep.start),
                        xEnd: .value("Sleep End", sleep.end),
                        yStart: .value("Floor", yFloor),
                        yEnd: .value("Ceiling", yCeiling)
                    )
                    .foregroundStyle(
                        isHighlighted
                            ? AppTheme.Colors.sleepBandHighlightedGradient
                            : AppTheme.Colors.sleepBandGradient
                    )
                    .cornerRadius(4)
                }

                ForEach(workoutWindows) { workout in
                    let isHighlighted = (activeWorkout?.id == workout.id)
                    RectangleMark(
                        xStart: .value("Workout Start", workout.start),
                        xEnd: .value("Workout End", workout.end),
                        yStart: .value("Floor", yFloor),
                        yEnd: .value("Ceiling", yCeiling)
                    )
                    .foregroundStyle(
                        isHighlighted
                            ? AppTheme.Colors.workoutBandHighlightedGradient
                            : AppTheme.Colors.workoutBandGradient
                    )
                    .cornerRadius(4)
                }
            }

            // 1. Comparison period dashed trace + markers (rendered behind primary)
            if summary.comparisonPoints.count >= 2 {
                ForEach(summary.comparisonPoints) { compPt in
                    LineMark(
                        x: .value("Date", compPt.date),
                        y: .value("Comparison", compPt.value),
                        series: .value("Period", "Comparison")
                    )
                    .foregroundStyle(AppTheme.Colors.slateTeal.opacity(0.68))
                    .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round, dash: [5, 4]))
                    .interpolationMethod(.catmullRom)
                }
            }

            ForEach(summary.comparisonPoints) { compPt in
                let isMatched = (matchedComp?.id == compPt.id)
                PointMark(
                    x: .value("Date", compPt.date),
                    y: .value("Comparison", compPt.value)
                )
                .foregroundStyle(isMatched ? AppTheme.Colors.slateTeal : AppTheme.Colors.slateTeal.opacity(0.55))
                .symbolSize(isMatched ? 56 : 16)
            }

            // 2. Primary area fill
            if summary.primaryPoints.count >= 2 && !showMinMaxRangeBars {
                ForEach(summary.primaryPoints) { pt in
                    AreaMark(
                        x: .value("Date", pt.date),
                        yStart: .value("Floor", yFloor),
                        yEnd: .value(seriesTitle, pt.value),
                        series: .value("Period", "PrimaryArea")
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(AppTheme.Colors.trendAreaGradient(for: accent))
                }
            }

            // 3. Optional min-max range bars (e.g. Heart Rate W/M/Y)
            if showMinMaxRangeBars {
                ForEach(summary.primaryPoints) { pt in
                    if let lo = pt.minValue, let hi = pt.maxValue, hi - lo >= 1.0 {
                        let isSelected = (selectedPoint?.id == pt.id)
                        BarMark(
                            x: .value("Date", pt.date),
                            yStart: .value("Min", lo),
                            yEnd: .value("Max", hi),
                            width: .fixed(isSelected ? 8 : 5)
                        )
                        .foregroundStyle(accent.opacity(isSelected ? 0.55 : 0.28))
                        .cornerRadius(3)
                    }
                }
            }

            // 4. Primary average dashed RuleMark (when comparison is off so chart stays uncluttered)
            if !summary.window.hasComparison, let avg = summary.primaryAverage {
                RuleMark(y: .value("Avg", avg))
                    .foregroundStyle(AppTheme.Colors.slateTeal.opacity(0.70))
                    .lineStyle(StrokeStyle(lineWidth: 1.15, dash: [4, 4]))
            }

            // 5. Primary line + points
            if summary.primaryPoints.count >= 2 {
                ForEach(summary.primaryPoints) { pt in
                    LineMark(
                        x: .value("Date", pt.date),
                        y: .value(seriesTitle, pt.value),
                        series: .value("Period", "Primary")
                    )
                    .foregroundStyle(accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.catmullRom)
                }
            }

            ForEach(summary.primaryPoints) { pt in
                let isSelected = (selectedPoint?.id == pt.id)
                let isLatest = (selectedPoint == nil && latestPrimary?.id == pt.id)

                if isLatest {
                    PointMark(
                        x: .value("Date", pt.date),
                        y: .value(seriesTitle, pt.value)
                    )
                    .foregroundStyle(accent.opacity(0.22))
                    .symbolSize(125)
                }

                PointMark(
                    x: .value("Date", pt.date),
                    y: .value(seriesTitle, pt.value)
                )
                .foregroundStyle(isSelected ? AppTheme.Colors.cardSurface : accent)
                .symbolSize(isSelected ? 80 : (isLatest ? 36 : 20))

                if isSelected {
                    PointMark(
                        x: .value("Date", pt.date),
                        y: .value(seriesTitle, pt.value)
                    )
                    .foregroundStyle(accent)
                    .symbolSize(40)
                }
            }

            if let selected = selectedPoint {
                RuleMark(x: .value("Selected", selected.date))
                    .foregroundStyle(accent.opacity(0.40))
                    .lineStyle(StrokeStyle(lineWidth: 1.25))
            }
        }
        .chartXScale(domain: summary.window.xAxisDomain)
        .chartYScale(domain: summary.yAxisDomain)
        .chartXAxis {
            Self.multiScaleXAxis(scale: summary.window.scale)
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                    .foregroundStyle(AppTheme.Colors.gridLine)
                AxisValueLabel {
                    if let val = value.as(Double.self) {
                        Text(formatAxisValue(val))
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
                    let nearest = summary.nearestPrimary(to: date)
                        ?? summary.nearestComparison(to: date, maxDistance: .infinity)
                    if nearest != selectedPoint {
                        selectedPoint = nearest
                    }
                },
                onEnd: {
                    if selectedPoint != nil {
                        withAnimation(AppTheme.Animations.scrubRelease) {
                            selectedPoint = nil
                        }
                    }
                }
            )
        }
        .disableChartAxisAnimations()
    }

    private func matchTolerance(for scale: ChartTimeScale) -> TimeInterval {
        switch scale {
        case .day: return 90 * 60
        case .week, .month: return 18 * 3600
        case .year: return 20 * 86_400
        }
    }

    @AxisContentBuilder
    static func multiScaleXAxis(scale: ChartTimeScale) -> some AxisContent {
        switch scale {
        case .day:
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
        case .week:
            AxisMarks(values: .stride(by: .day, count: 1)) { value in
                AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                    .foregroundStyle(AppTheme.Colors.gridLine)
                AxisValueLabel(anchor: .top) {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundColor(.secondary)
                    }
                }
            }
        case .month:
            AxisMarks(values: .stride(by: .day, count: 7)) { value in
                AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                    .foregroundStyle(AppTheme.Colors.gridLine)
                AxisValueLabel(anchor: .top) {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(.dateTime.month(.abbreviated).day()))
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundColor(.secondary)
                    }
                }
            }
        case .year:
            AxisMarks(values: .stride(by: .month, count: 2)) { value in
                AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                    .foregroundStyle(AppTheme.Colors.gridLine)
                AxisValueLabel(anchor: .top) {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(.dateTime.month(.abbreviated)))
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    static func formatPointDate(_ date: Date, scale: ChartTimeScale) -> String {
        switch scale {
        case .day:
            return date.formatted(date: .omitted, time: .shortened)
        case .week:
            return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        case .month:
            return date.formatted(.dateTime.month(.abbreviated).day().year(.twoDigits))
        case .year:
            return date.formatted(.dateTime.month(.abbreviated).year())
        }
    }
}
