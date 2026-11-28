import SwiftUI
import Charts
import UIKit

struct SyncDataPoint: Identifiable, Equatable, Sendable {
    var id: String { "\(type)-\(Int(date.timeIntervalSince1970))" }
    let date: Date
    let type: String
    let count: Int
    var density: Double = 0.8
}

struct ServerStat: Codable, Sendable {
    let date: String
    let type: String
    let count: Int
}

struct ServerStatsResponse: Codable, Sendable {
    let stats: [ServerStat]
    let totalRecords: Int?

    enum CodingKeys: String, CodingKey {
        case stats
        case totalRecords = "total_records"
    }
}

/// Precomputed lookup tables for `DashboardView` so 60–120Hz drag scrubbing performs O(log N)
/// month snapping and O(1) totals/breakdowns without filtering or sorting inside `body`.
struct SyncHistoryIndex: Equatable, Sendable {
    let visiblePoints: [SyncDataPoint]
    let sortedMonths: [Date]
    let visibleTotalByMonth: [Date: Int]
    let countByMonthAndCategory: [Date: [String: Int]]

    static let empty = SyncHistoryIndex(
        visiblePoints: [],
        sortedMonths: [],
        visibleTotalByMonth: [:],
        countByMonthAndCategory: [:]
    )

    static func build(from allPoints: [SyncDataPoint], selectedCategory: String?) -> SyncHistoryIndex {
        var byMonthAndCat: [Date: [String: Int]] = [:]
        var visible: [SyncDataPoint] = []
        visible.reserveCapacity(allPoints.count)
        var visibleTotals: [Date: Int] = [:]

        for point in allPoints {
            byMonthAndCat[point.date, default: [:]][point.type, default: 0] += point.count
            if selectedCategory == nil || point.type == selectedCategory {
                visible.append(point)
                visibleTotals[point.date, default: 0] += point.count
            }
        }

        let months = visibleTotals.keys.sorted()
        return SyncHistoryIndex(
            visiblePoints: visible,
            sortedMonths: months,
            visibleTotalByMonth: visibleTotals,
            countByMonthAndCategory: byMonthAndCat
        )
    }

    func total(for month: Date) -> Int {
        visibleTotalByMonth[month] ?? 0
    }

    func count(for month: Date, category: String) -> Int? {
        countByMonthAndCategory[month]?[category]
    }

    /// Binary search for the month closest to `date` in O(log M).
    func nearestMonth(to date: Date) -> Date? {
        guard !sortedMonths.isEmpty else { return nil }
        var low = 0
        var high = sortedMonths.count - 1
        while low < high {
            let mid = (low + high) / 2
            if sortedMonths[mid] < date {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 { return sortedMonths[0] }
        let before = sortedMonths[low - 1]
        let after = sortedMonths[low]
        return abs(before.timeIntervalSince(date)) <= abs(after.timeIntervalSince(date)) ? before : after
    }
}

struct DashboardView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("lastSyncTimestamp") private var storedLastSync: Double = 0.0
    @AppStorage("cardCollapsed_syncHistory") private var isCollapsed = false
    @EnvironmentObject var healthQueryManager: HealthQueryManager
    @EnvironmentObject var serverDiscoveryManager: ServerDiscoveryManager
    @EnvironmentObject var syncEngine: SyncEngine
    @AppStorage("customServerURL") private var customServerURL = ""

    @State private var syncData: [SyncDataPoint]
    @State private var dailySyncData: [SyncDataPoint]
    @State private var index: SyncHistoryIndex
    @State private var serverTotalRecords: Int
    @State private var selectedMonth: Date?
    @State private var selectedCategory: String?
    @State private var isAllTimeMode = true
    @State private var scale: ChartTimeScale = .month
    @State private var periodOffset: Int = 0
    @State private var comparisonMode: PeriodComparisonMode = .off
    @State private var selectedPeriodBucketDate: Date?
    @State private var fetchTask: Task<Void, Never>?
    @State private var dailyFetchTask: Task<Void, Never>?
    @State private var fetchGuard = FetchGenerationGuard()
    @State private var lastRefreshCount: Int = 0

    private static let cacheKey = "dashboard_cache_months"
    private static let dailyCacheKey = "dashboard_cache_days"
    private static let categories = ["Heart Rate", "Steps", "Sleep", "Workouts"]

    private static let monthLabelFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM yyyy"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    init() {
        if let cachedData = UserDefaults.standard.data(forKey: Self.cacheKey),
           let response = try? JSONDecoder().decode(ServerStatsResponse.self, from: cachedData) {
            let points = Self.buildPoints(from: response.stats, localMidnight: false)
            _syncData = State(initialValue: points)
            _index = State(initialValue: SyncHistoryIndex.build(from: points, selectedCategory: nil))
            let cachedTotal = response.totalRecords ?? points.reduce(0) { $0 + $1.count }
            _serverTotalRecords = State(initialValue: cachedTotal)
        } else {
            _syncData = State(initialValue: [])
            _index = State(initialValue: .empty)
            _serverTotalRecords = State(initialValue: 0)
        }

        if let cachedDaily = UserDefaults.standard.data(forKey: Self.dailyCacheKey),
           let dailyResp = try? JSONDecoder().decode(ServerStatsResponse.self, from: cachedDaily) {
            _dailySyncData = State(initialValue: Self.buildPoints(from: dailyResp.stats, localMidnight: true))
        } else {
            _dailySyncData = State(initialValue: [])
        }
    }

    private var resolvedWindow: ResolvedPeriodWindow {
        ResolvedPeriodWindow.resolve(
            scale: scale,
            periodOffset: periodOffset,
            comparison: comparisonMode
        )
    }

    var body: some View {
        let window = resolvedWindow
        let periodView = isAllTimeMode ? nil : buildPeriodSyncView(window: window)

        CollapsibleCard(isCollapsed: $isCollapsed, accessibilityTitle: "Sync History") {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: "chart.bar.fill")
                        .font(.subheadline)
                        .foregroundColor(AppTheme.Colors.teal)
                    Text("Sync History")
                        .font(.system(.headline, design: .rounded))
                        .foregroundColor(.primary)
                }

                if isAllTimeMode, let selectedMonth {
                    Text("\(Self.monthLabelFormatter.string(from: selectedMonth))\(selectedCategory.map { " · \($0)" } ?? "")")
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.Colors.teal)
                        .monospacedDigit()
                } else if !isAllTimeMode, let scrubDate = selectedPeriodBucketDate {
                    let lbl = MultiScaleComparisonLineChart.formatPointDate(scrubDate, scale: scale)
                    Text("\(lbl)\(selectedCategory.map { " · \($0)" } ?? "")")
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.Colors.teal)
                        .monospacedDigit()
                } else if !isAllTimeMode {
                    Text("\(window.primaryLabel)\(selectedCategory.map { " · \($0)" } ?? "")")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                } else {
                    syncStatusSubtitle
                }
            }
        } headerTrailing: {
            Text(Self.formatCount(displayedHeaderCount(periodView: periodView)))
                .font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundColor(AppTheme.Colors.teal)
                .monospacedDigit()
                .padding(.top, 1)
                .animation(AppTheme.Animations.readoutUpdate, value: selectedMonth)
        } content: {
            syncScaleBar(window: window, periodView: periodView)

            if isAllTimeMode {
                if index.visiblePoints.isEmpty {
                    Text("No sync history available yet.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 48)
                } else {
                    syncHistoryChart
                        .frame(height: 215)
                }
            } else if let periodView, (!periodView.bars.isEmpty || !periodView.comparisonPoints.isEmpty) {
                periodSyncChart(periodView: periodView, window: window)
                    .frame(height: 205)
            } else {
                Text("No synced records in \(window.primaryLabel.lowercased()).")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 44)
            }

            HStack(spacing: 8) {
                ForEach(Self.categories, id: \.self) { type in
                    categoryPill(for: type, periodView: periodView)
                }
            }
            .padding(.top, 2)
        }
        .onChange(of: isAllTimeMode) { _, isAll in
            selectedMonth = nil
            selectedPeriodBucketDate = nil
            if !isAll {
                ensureDailyStatsLoaded()
            }
        }
        .onChange(of: scale) {
            selectedPeriodBucketDate = nil
            if !isAllTimeMode && scale != .year {
                ensureDailyStatsLoaded()
            }
        }
        .onChange(of: periodOffset) {
            selectedPeriodBucketDate = nil
        }
        .onAppear {
            lastRefreshCount = healthQueryManager.totalRecordsSynced
            refreshData()
        }
        .onChange(of: customServerURL) {
            refreshData()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                refreshData()
            case .background:
                cancelRefresh()
            default:
                break
            }
        }
        .onChange(of: healthQueryManager.totalRecordsSynced) { _, newTotal in
            guard healthQueryManager.isSyncing else { return }
            if newTotal < lastRefreshCount {
                lastRefreshCount = newTotal
            } else if newTotal - lastRefreshCount >= 5000 {
                lastRefreshCount = newTotal
                refreshData()
            }
        }
        .onChange(of: healthQueryManager.isSyncing) { _, isSyncing in
            if !isSyncing {
                lastRefreshCount = healthQueryManager.totalRecordsSynced
                refreshData()
            }
        }
        .onChange(of: serverDiscoveryManager.activeServerURL) { _, newURL in
            if newURL != nil {
                refreshData()
            }
        }
    }

    @ViewBuilder
    private var syncStatusSubtitle: some View {
        HStack(spacing: 6) {
            if healthQueryManager.isSyncing {
                ProgressView()
                    .controlSize(.small)
                Text("auto-sync on")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if storedLastSync > 0 {
                Text("Last synced \(Date(timeIntervalSince1970: storedLastSync).formatted(date: .omitted, time: .shortened)) · auto-sync on")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if !syncData.isEmpty {
                Text("Restored from server · auto-sync on")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text("No records synced yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var syncHistoryChart: some View {
        Chart {
            if let selectedMonth {
                RuleMark(x: .value("Selected Month", selectedMonth, unit: .month))
                    .foregroundStyle(Color.secondary.opacity(0.22))
                    .lineStyle(StrokeStyle(lineWidth: 1.25, dash: [3, 3]))
            }

            ForEach(index.visiblePoints) { item in
                let baseColor = AppTheme.Colors.syncCategoryColor(for: item.type)
                let isDimmed = (selectedMonth != nil && selectedMonth != item.date)

                BarMark(
                    x: .value("Date", item.date, unit: .month),
                    y: .value("Records", item.count),
                    width: .ratio(0.76)
                )
                .foregroundStyle(AppTheme.Colors.barGradient(for: baseColor, dimmed: isDimmed))
                .cornerRadius(4)
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .year)) { value in
                AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                    .foregroundStyle(AppTheme.Colors.gridLine)
                AxisValueLabel(anchor: .top) {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(.dateTime.year()))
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
                    if let count = value.as(Int.self) {
                        Text(Self.formatCount(count))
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
                    let nearest = index.nearestMonth(to: date)
                    if nearest != selectedMonth {
                        selectedMonth = nearest
                    }
                },
                onEnd: {
                    if selectedMonth != nil {
                        withAnimation(AppTheme.Animations.scrubRelease) {
                            selectedMonth = nil
                        }
                    }
                }
            )
        }
        .disableChartAxisAnimations()
    }

    private func categoryPill(for type: String, periodView: PeriodSyncView?) -> some View {
        let color = AppTheme.Colors.syncCategoryColor(for: type)
        let isSoloed = (selectedCategory == type)
        let isDimmed = (selectedCategory != nil && !isSoloed)
        let pillCount: Int? = {
            if isAllTimeMode {
                return selectedMonth.flatMap { index.count(for: $0, category: type) }
            }
            if let scrub = selectedPeriodBucketDate {
                return periodView?.countByBucketAndCategory[scrub]?[type]
            }
            return periodView?.totalByCategory[type]
        }()
        let shortName = (type == "Heart Rate") ? "Heart" : type

        return Button {
            withAnimation(AppTheme.Animations.collapse) {
                let nextCategory = isSoloed ? nil : type
                selectedCategory = nextCategory
                index = SyncHistoryIndex.build(from: syncData, selectedCategory: nextCategory)
            }
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(color)
                        .frame(width: 7, height: 7)
                    Text(shortName)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                }

                if let pillCount, pillCount > 0 {
                    Text(Self.formatCount(pillCount))
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Layout.chipCornerRadius, style: .continuous)
                    .fill(isSoloed ? color.opacity(0.16) : AppTheme.Colors.insetSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Layout.chipCornerRadius, style: .continuous)
                    .strokeBorder(isSoloed ? color.opacity(0.45) : AppTheme.Colors.cardBorder, lineWidth: 1)
            )
            .opacity(isDimmed ? 0.45 : 1.0)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Multi-Scale Sync Explorer & Period Comparison

    private struct PeriodSyncView {
        let bars: [SyncDataPoint]
        let sortedBucketDates: [Date]
        let totalByBucket: [Date: Int]
        let countByBucketAndCategory: [Date: [String: Int]]
        let totalByCategory: [String: Int]
        let primaryTotal: Int
        let comparisonTotal: Int?
        let comparisonPoints: [TimeSeriesBucketPoint]
        let yMax: Int
    }

    private func displayedHeaderCount(periodView: PeriodSyncView?) -> Int {
        if isAllTimeMode {
            return selectedMonth.map(index.total(for:)) ?? max(healthQueryManager.totalRecordsSynced, serverTotalRecords)
        }
        if let scrub = selectedPeriodBucketDate, let bucketVal = periodView?.totalByBucket[scrub] {
            return bucketVal
        }
        return periodView?.primaryTotal ?? 0
    }

    @ViewBuilder
    private func syncScaleBar(window: ResolvedPeriodWindow, periodView: PeriodSyncView?) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Button {
                        withAnimation(AppTheme.Animations.chartUpdate) {
                            isAllTimeMode = true
                        }
                    } label: {
                        Text("All")
                            .font(.system(size: 11.5, weight: isAllTimeMode ? .bold : .semibold, design: .rounded))
                            .foregroundColor(isAllTimeMode ? .white : .secondary)
                            .frame(width: 34, height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isAllTimeMode ? AppTheme.Colors.teal : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)

                    ForEach(ChartTimeScale.allCases) { item in
                        let selected = (!isAllTimeMode && scale == item)
                        Button {
                            withAnimation(AppTheme.Animations.chartUpdate) {
                                isAllTimeMode = false
                                scale = item
                                periodOffset = 0
                                comparisonMode = comparisonMode.normalized(for: item)
                            }
                        } label: {
                            Text(item.shortLabel)
                                .font(.system(size: 11.5, weight: selected ? .bold : .semibold, design: .rounded))
                                .foregroundColor(selected ? .white : .secondary)
                                .frame(width: 28, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? AppTheme.Colors.teal : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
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

                Spacer(minLength: 4)

                syncCompareMenu
            }

            if !isAllTimeMode {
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
                                    .foregroundColor(AppTheme.Colors.teal)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                    .disabled(periodOffset == 0)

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

                    Spacer(minLength: 4)

                    if window.hasComparison,
                       let compTotal = periodView?.comparisonTotal,
                       let pTotal = periodView?.primaryTotal,
                       let compShort = window.comparisonShortLabel {
                        let diff = pTotal - compTotal
                        let sign = diff > 0 ? "+" : (diff < 0 ? "-" : "")
                        let badge = "\(sign)\(Self.formatCount(abs(diff))) vs \(compShort)"
                        let badgeColor: Color = diff > 0 ? AppTheme.Colors.emerald : (diff < 0 ? AppTheme.Colors.coral : .secondary)
                        Text(badge)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundColor(badgeColor)
                            .monospacedDigit()
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(badgeColor.opacity(0.13)))
                    }
                }
            }
        }
    }

    private var syncCompareMenu: some View {
        let effective = isAllTimeMode ? PeriodComparisonMode.off : comparisonMode.normalized(for: scale)
        let active = effective != .off

        return Menu {
            Section("Period Comparison") {
                Button("Off") {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        comparisonMode = .off
                    }
                }
                Button(isAllTimeMode ? "Month over Month" : PeriodComparisonMode.previousPeriod.menuTitle(for: scale)) {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        if isAllTimeMode {
                            isAllTimeMode = false
                            scale = .month
                            periodOffset = 0
                        }
                        comparisonMode = .previousPeriod
                    }
                }
                if isAllTimeMode || scale.supportsSamePeriodLastYear {
                    Button("Same Period Last Year") {
                        withAnimation(AppTheme.Animations.chartUpdate) {
                            if isAllTimeMode {
                                isAllTimeMode = false
                                scale = .month
                                periodOffset = 0
                            }
                            comparisonMode = .samePeriodLastYear
                        }
                    }
                }
            }
            Section("Quick Presets") {
                Button {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        isAllTimeMode = false
                        scale = .month
                        periodOffset = -1
                        comparisonMode = .samePeriodLastYear
                    }
                } label: {
                    Label("Last Month vs Year Ago", systemImage: "calendar.badge.clock")
                }
                Button {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        isAllTimeMode = false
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
                Text(effective.badgeLabel(for: scale))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .opacity(0.75)
            }
            .foregroundColor(active ? AppTheme.Colors.teal : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(active ? AppTheme.Colors.teal.opacity(0.15) : AppTheme.Colors.insetSurface))
            .overlay(Capsule().strokeBorder(active ? AppTheme.Colors.teal.opacity(0.45) : AppTheme.Colors.cardBorder, lineWidth: 1))
        }
    }

    private func buildPeriodSyncView(window: ResolvedPeriodWindow) -> PeriodSyncView {
        let cal = Calendar.current
        let sourcePoints: [SyncDataPoint] = window.scale == .year
            ? Self.convertUTCToLocalMonthPoints(syncData, calendar: cal)
            : dailySyncData

        var bars: [SyncDataPoint] = []
        var totalByBucket: [Date: Int] = [:]
        var byBucketAndCat: [Date: [String: Int]] = [:]
        var totalByCat: [String: Int] = [:]
        var pTotal = 0

        for pt in sourcePoints where pt.date >= window.primaryStart && pt.date < window.primaryEnd {
            let bDate = window.scale == .year
                ? (cal.date(from: cal.dateComponents([.year, .month], from: pt.date)) ?? pt.date)
                : cal.startOfDay(for: pt.date)
            byBucketAndCat[bDate, default: [:]][pt.type, default: 0] += pt.count
            totalByCat[pt.type, default: 0] += pt.count
            if selectedCategory == nil || pt.type == selectedCategory {
                bars.append(SyncDataPoint(date: bDate, type: pt.type, count: pt.count))
                totalByBucket[bDate, default: 0] += pt.count
                pTotal += pt.count
            }
        }

        var compPoints: [TimeSeriesBucketPoint] = []
        var compTotal: Int?
        if let cStart = window.comparisonStart, let cEnd = window.comparisonEnd, window.hasComparison {
            var compByBucket: [Date: Int] = [:]
            var cSum = 0
            for pt in sourcePoints where pt.date >= cStart && pt.date < cEnd {
                guard selectedCategory == nil || pt.type == selectedCategory else { continue }
                let bDate = window.scale == .year
                    ? (cal.date(from: cal.dateComponents([.year, .month], from: pt.date)) ?? pt.date)
                    : cal.startOfDay(for: pt.date)
                compByBucket[bDate, default: 0] += pt.count
                cSum += pt.count
            }
            compTotal = cSum
            for (bDate, count) in compByBucket {
                let plotSource = ComparisonMetricSummary.bucketPlotDate(
                    bucketStart: bDate, scale: window.scale, windowStart: cStart, windowEnd: cEnd
                )
                if let aligned = window.alignComparisonDate(plotSource, calendar: cal) {
                    compPoints.append(TimeSeriesBucketPoint(
                        date: aligned,
                        originalDate: bDate,
                        value: Double(count)
                    ))
                }
            }
            compPoints.sort { $0.date < $1.date }
        }

        let maxPrimary = totalByBucket.values.max() ?? 0
        let maxComp = Int((compPoints.map(\.value).max() ?? 0).rounded())
        let yMax = max(10, Int(ceil(Double(max(maxPrimary, maxComp)) * 1.15)))

        return PeriodSyncView(
            bars: bars,
            sortedBucketDates: totalByBucket.keys.sorted(),
            totalByBucket: totalByBucket,
            countByBucketAndCategory: byBucketAndCat,
            totalByCategory: totalByCat,
            primaryTotal: pTotal,
            comparisonTotal: compTotal,
            comparisonPoints: compPoints,
            yMax: yMax
        )
    }

    private static func convertUTCToLocalMonthPoints(_ points: [SyncDataPoint], calendar: Calendar) -> [SyncDataPoint] {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return points.compactMap { pt in
            let comps = utcCal.dateComponents([.year, .month], from: pt.date)
            guard let localMonth = calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: 1)) else {
                return nil
            }
            return SyncDataPoint(date: localMonth, type: pt.type, count: pt.count)
        }
    }

    private func periodSyncChart(periodView: PeriodSyncView, window: ResolvedPeriodWindow) -> some View {
        let unitComp: Calendar.Component = window.scale == .year ? .month : .day
        let barRatio: Double = window.scale == .day ? 0.45 : (window.scale == .month ? 0.72 : 0.62)

        return Chart {
            if let scrub = selectedPeriodBucketDate {
                RuleMark(x: .value("Selected", scrub, unit: unitComp))
                    .foregroundStyle(Color.secondary.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1.25, dash: [3, 3]))
            }

            ForEach(periodView.bars) { item in
                let baseColor = AppTheme.Colors.syncCategoryColor(for: item.type)
                let isDimmed = (selectedPeriodBucketDate != nil && selectedPeriodBucketDate != item.date)
                BarMark(
                    x: .value("Date", item.date, unit: unitComp),
                    y: .value("Records", item.count),
                    width: .ratio(barRatio)
                )
                .foregroundStyle(AppTheme.Colors.barGradient(for: baseColor, dimmed: isDimmed))
                .cornerRadius(4)
            }

            if periodView.comparisonPoints.count >= 2 {
                ForEach(periodView.comparisonPoints) { comp in
                    LineMark(
                        x: .value("Date", comp.date),
                        y: .value("Comparison", comp.value),
                        series: .value("Overlay", "Comparison")
                    )
                    .foregroundStyle(AppTheme.Colors.slateTeal.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round, dash: [5, 4]))
                    .interpolationMethod(.catmullRom)
                }
            } else if periodView.comparisonPoints.count == 1, let only = periodView.comparisonPoints.first {
                PointMark(
                    x: .value("Date", only.date),
                    y: .value("Comparison", only.value)
                )
                .foregroundStyle(AppTheme.Colors.slateTeal)
                .symbolSize(40)
            }
        }
        .chartXScale(domain: window.xAxisDomain)
        .chartYScale(domain: 0...periodView.yMax)
        .chartXAxis {
            if window.scale == .day {
                AxisMarks(values: [window.primaryStart]) { value in
                    AxisValueLabel(centered: true) {
                        if let d = value.as(Date.self) {
                            Text(d.formatted(.dateTime.month(.abbreviated).day()))
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundColor(.secondary)
                        }
                    }
                }
            } else {
                MultiScaleComparisonLineChart.multiScaleXAxis(scale: window.scale)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: AppTheme.Layout.gridStroke)
                    .foregroundStyle(AppTheme.Colors.gridLine)
                AxisValueLabel {
                    if let count = value.as(Int.self) {
                        Text(Self.formatCount(count))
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
                    let nearest = periodView.sortedBucketDates.min {
                        abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date))
                    }
                    if nearest != selectedPeriodBucketDate {
                        selectedPeriodBucketDate = nearest
                    }
                },
                onEnd: {
                    if selectedPeriodBucketDate != nil {
                        withAnimation(AppTheme.Animations.scrubRelease) {
                            selectedPeriodBucketDate = nil
                        }
                    }
                }
            )
        }
        .disableChartAxisAnimations()
    }

    static func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        } else {
            return "\(count)"
        }
    }

    private func cancelRefresh() {
        _ = fetchGuard.beginNext()
        fetchTask?.cancel()
        fetchTask = nil
        dailyFetchTask?.cancel()
        dailyFetchTask = nil
    }

    private func refreshData() {
        fetchTask?.cancel()
        let generation = fetchGuard.beginNext()
        fetchTask = Task { @MainActor in
            await Task.yield()
            await fetchDashboardStats(generation: generation)
        }
        if !isAllTimeMode && scale != .year {
            ensureDailyStatsLoaded()
        }
    }

    private func ensureDailyStatsLoaded() {
        dailyFetchTask?.cancel()
        dailyFetchTask = Task { @MainActor in
            let apiKey = ServerResolver.loadApiKey()
            guard !apiKey.isEmpty,
                  let serverURL = ServerResolver.resolve(
                      override: customServerURL,
                      discovered: serverDiscoveryManager.activeServerURL) else { return }
            let deviceId = ServerResolver.loadOrCreateDeviceId()
            do {
                let data = try await syncEngine.fetchStats(
                    serverURL: serverURL,
                    apiKey: apiKey,
                    timeScale: "days",
                    deviceId: deviceId,
                    scope: "all"
                )
                guard !Task.isCancelled else { return }
                let decoded: [SyncDataPoint]? = await Task.detached(priority: .utility) {
                    guard let resp = try? JSONDecoder().decode(ServerStatsResponse.self, from: data) else {
                        return nil
                    }
                    return Self.buildPoints(from: resp.stats, localMidnight: true)
                }.value
                guard !Task.isCancelled, let decoded else { return }
                UserDefaults.standard.set(data, forKey: Self.dailyCacheKey)
                if decoded != dailySyncData {
                    withAnimation(AppTheme.Animations.chartUpdate) {
                        dailySyncData = decoded
                    }
                }
            } catch {
                // Keep any cached dailySyncData on transient errors.
            }
        }
    }

    @MainActor
    private func fetchDashboardStats(generation: Int) async {
        let apiKey = ServerResolver.loadApiKey()
        guard !apiKey.isEmpty,
              let serverURL = ServerResolver.resolve(
                  override: customServerURL,
                  discovered: serverDiscoveryManager.activeServerURL) else { return }
        let deviceId = ServerResolver.loadOrCreateDeviceId()

        do {
            let data = try await syncEngine.fetchStats(
                serverURL: serverURL,
                apiKey: apiKey,
                timeScale: "months",
                deviceId: deviceId,
                scope: "all"
            )
            guard !Task.isCancelled, fetchGuard.isCurrent(generation) else { return }

            let activeCategory = selectedCategory
            let decoded: ([SyncDataPoint], SyncHistoryIndex, Int?)? = await Task.detached(priority: .utility) {
                guard let response = try? JSONDecoder().decode(ServerStatsResponse.self, from: data) else {
                    return nil
                }
                let points = Self.buildPoints(from: response.stats, localMidnight: false)
                let builtIndex = SyncHistoryIndex.build(from: points, selectedCategory: activeCategory)
                return (points, builtIndex, response.totalRecords)
            }.value

            guard !Task.isCancelled, fetchGuard.isCurrent(generation),
                  let (newPoints, newIndex, reportedTotal) = decoded else {
                return
            }

            // Guard against an older server (pre-`scope=all`, omitting `total_records`) wiping
            // a valid cached chart when a reinstalled device reconnects with a new `device_id`.
            if newPoints.isEmpty && reportedTotal == nil && !syncData.isEmpty {
                return
            }

            if let reportedTotal {
                healthQueryManager.reconcileServerTotalRecords(reportedTotal)
            }

            let resolvedTotal = reportedTotal ?? newPoints.reduce(0) { $0 + $1.count }
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
            applyUpdatedData(points: newPoints, index: newIndex, serverTotal: resolvedTotal, animated: true)
        } catch {
            if !(error is CancellationError) {
                print("Dashboard fetch failed: \(error)")
            }
        }
    }

    nonisolated private static func buildPoints(from serverStats: [ServerStat], localMidnight: Bool) -> [SyncDataPoint] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = localMidnight ? .current : TimeZone(secondsFromGMT: 0)

        var newPoints: [SyncDataPoint] = []
        newPoints.reserveCapacity(serverStats.count)
        for stat in serverStats {
            if let date = formatter.date(from: stat.date) {
                newPoints.append(SyncDataPoint(date: date, type: stat.type, count: stat.count))
            }
        }
        return newPoints
    }

    @MainActor
    private func applyUpdatedData(
        points: [SyncDataPoint],
        index newIndex: SyncHistoryIndex,
        serverTotal: Int,
        animated: Bool
    ) {
        guard points != syncData || serverTotal != serverTotalRecords else { return }
        // Rebuild index if selectedCategory changed while decoding off-actor.
        let finalIndex = (selectedCategory == nil && newIndex.visiblePoints.count == points.count)
            ? newIndex
            : SyncHistoryIndex.build(from: points, selectedCategory: selectedCategory)

        let nextSelectedMonth: Date? = selectedMonth.flatMap {
            finalIndex.visibleTotalByMonth[$0] != nil ? $0 : nil
        }

        if animated && UIApplication.shared.applicationState == .active {
            withAnimation(AppTheme.Animations.chartUpdate) {
                syncData = points
                index = finalIndex
                serverTotalRecords = serverTotal
                selectedMonth = nextSelectedMonth
            }
        } else {
            syncData = points
            index = finalIndex
            serverTotalRecords = serverTotal
            selectedMonth = nextSelectedMonth
        }
    }
}
