import Foundation
import HealthKit
import SwiftUI
import UIKit

/// Ensures cancelled `HealthVitalsStore` tasks immediately call `healthStore.stop(query)`
/// and resume their `CheckedContinuation` exactly once without leaking HealthKit IPC work.
private final class StoppableHKQueryGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let healthStore: HKHealthStore
    private var query: HKQuery?
    private var continuation: CheckedContinuation<Value, Error>?
    private var isCancelled = false

    init(healthStore: HKHealthStore) {
        self.healthStore = healthStore
    }

    func start(query: HKQuery, continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.query = query
        self.continuation = continuation
        lock.unlock()
        healthStore.execute(query)
    }

    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        query = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let activeQuery = query
        let cont = continuation
        query = nil
        continuation = nil
        lock.unlock()
        if let activeQuery {
            healthStore.stop(activeQuery)
        }
        cont?.resume(throwing: CancellationError())
    }
}

struct TimedQuantitySample: Equatable, Sendable {
    let date: Date
    let value: Double
}

struct HealthVitalsSnapshot: Equatable, Sendable, Codable {
    let heartRate: HeartRate24hSummary
    let sleep: Sleep24hSummary
    let readiness: ReadinessSummary
    let energy: Energy7dSummary
    let cardioFitness: CardioFitness30dSummary
    let overnightVitals: OvernightVitals7dSummary
    let gait: GaitBiomechanics30dSummary

    /// Builds all vitals card summaries from one deduplicated set of HealthKit samples so
    /// Heart Rate, Sleep, Overnight Vitals, Readiness, Energy, Cardio Fitness, and Gait
    /// share identical figures without redundant HealthKit queries or MainActor work.
    static func build(
        heartRate24h: [HeartRateSamplePoint],
        workouts36h: [HeartRateWorkoutWindow] = [],
        rhr14d: [TimedQuantitySample],
        hrv14d: [TimedQuantitySample],
        sleep36h: [RawSleepSample],
        wristTemp14d: [TimedQuantitySample],
        respiratoryRate14d: [TimedQuantitySample] = [],
        bloodOxygen14d: [TimedQuantitySample] = [],
        breathingDisturbances14d: [TimedQuantitySample] = [],
        dailyBasal7d: [Date: Double] = [:],
        dailyActive7d: [Date: Double] = [:],
        vo2Max30d: [TimedQuantitySample] = [],
        heartRateRecovery30d: [TimedQuantitySample] = [],
        walkingHeartRate30d: [TimedQuantitySample] = [],
        walkingSpeed30d: [TimedQuantitySample] = [],
        stepLength30d: [TimedQuantitySample] = [],
        asymmetry30d: [TimedQuantitySample] = [],
        doubleSupport30d: [TimedQuantitySample] = [],
        steadiness30d: [TimedQuantitySample] = [],
        detectedBodyProfile: DetectedBodyProfile = .empty,
        windowEnd: Date
    ) -> HealthVitalsSnapshot {
        let start24h = windowEnd.addingTimeInterval(-24 * 60 * 60)
        let start48h = windowEnd.addingTimeInterval(-48 * 60 * 60)

        let rhrLatest = rhr14d.filter { $0.date >= start48h }.last?.value
        let rhrPrior = rhr14d.filter { $0.date < start24h }.map(\.value)
        let rhrBaseline = mean(rhrPrior.count >= 3 ? rhrPrior : rhr14d.map(\.value))

        let hrvRecent24 = hrv14d.filter { $0.date >= start24h }.map(\.value)
        let hrvFallback48 = hrv14d.filter { $0.date >= start48h }.last?.value
        let hrvToday: Double? = hrvRecent24.isEmpty
            ? hrvFallback48
            : (hrvRecent24.reduce(0, +) / Double(hrvRecent24.count))
        let hrvPrior = hrv14d.filter { $0.date < start24h }.map(\.value)
        let hrvBaseline = mean(hrvPrior.count >= 3 ? hrvPrior : hrv14d.map(\.value))

        let (tempToday, tempBaseline) = OvernightVitals7dSummary.wristTemperatureReadinessInputs(
            samples: wristTemp14d,
            now: windowEnd
        )

        let sleepSummary = Sleep24hSummary.build(
            samples: sleep36h,
            windowEnd: windowEnd
        )

        let heartRateSummary = HeartRate24hSummary.build(
            samples: heartRate24h,
            workouts: workouts36h,
            sleepWindows: HeartRateSleepWindow.windows(from: sleepSummary.segments),
            restingHeartRateBPM: rhrLatest,
            hrvSamples24h: hrvRecent24,
            fallbackHRV: hrvFallback48,
            windowEnd: windowEnd
        )

        let sleepHours: Double? = sleepSummary.totalAsleepSeconds > 0 ? sleepSummary.totalAsleepHours : nil
        let readinessSummary = ReadinessSummary.build(
            hrvToday: hrvToday,
            hrvBaseline14d: hrvBaseline,
            rhrToday: rhrLatest,
            rhrBaseline14d: rhrBaseline,
            sleepHours24h: sleepHours,
            restorativeSleepShare: sleepSummary.restorativeShare,
            wristTempTodayC: tempToday,
            wristTempBaseline14dC: tempBaseline
        )

        let energySummary = Energy7dSummary.build(
            dailyBasal: dailyBasal7d,
            dailyActive: dailyActive7d,
            now: windowEnd
        )

        let cardioFitnessSummary = CardioFitness30dSummary.build(
            vo2Max30d: vo2Max30d,
            heartRateRecovery30d: heartRateRecovery30d,
            walkingHeartRate30d: walkingHeartRate30d,
            windowEnd: windowEnd
        )

        let overnightVitalsSummary = OvernightVitals7dSummary.build(
            wristTemp14d: wristTemp14d,
            respiratoryRate14d: respiratoryRate14d,
            bloodOxygen14d: bloodOxygen14d,
            breathingDisturbances14d: breathingDisturbances14d,
            now: windowEnd
        )

        let gaitSummary = GaitBiomechanics30dSummary.build(
            walkingSpeed30d: walkingSpeed30d,
            stepLength30d: stepLength30d,
            asymmetry30d: asymmetry30d,
            doubleSupport30d: doubleSupport30d,
            steadiness30d: steadiness30d,
            detectedBodyProfile: detectedBodyProfile,
            windowEnd: windowEnd
        )

        return HealthVitalsSnapshot(
            heartRate: heartRateSummary,
            sleep: sleepSummary,
            readiness: readinessSummary,
            energy: energySummary,
            cardioFitness: cardioFitnessSummary,
            overnightVitals: overnightVitalsSummary,
            gait: gaitSummary
        )
    }

    private static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }
}

/// File-backed encrypted cache for computed vitals summaries (`Library/Caches/vitals_snapshot_cache.json`).
///
/// Uses `NSFileProtectionComplete` (matching HealthKit's own device-lock encryption) and
/// expires snapshots older than 48 hours so cold launches never flash stale multi-day charts.
struct VitalsSnapshotCache: Sendable {
    private static let writeQueue = DispatchQueue(label: "la.tsel.datadonor.vitalscache", qos: .utility)

    private struct Envelope: Codable {
        static let currentSchemaVersion = 12
        let schemaVersion: Int
        let cachedAt: Date
        let snapshot: HealthVitalsSnapshot
    }

    let fileURL: URL
    let maxAge: TimeInterval

    init(fileURL: URL? = nil, maxAge: TimeInterval = 48 * 60 * 60) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = caches.appendingPathComponent("vitals_snapshot_cache.json")
        }
        self.maxAge = maxAge
    }

    func load(now: Date = Date()) -> HealthVitalsSnapshot? {
        guard let data = try? Data(contentsOf: fileURL),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.schemaVersion == Envelope.currentSchemaVersion else {
            return nil
        }
        // Reject stale snapshots and far-future clock-skewed timestamps (allow 5m NTP drift).
        let age = now.timeIntervalSince(envelope.cachedAt)
        guard age >= -300, age <= maxAge else {
            return nil
        }
        return envelope.snapshot
    }

    func save(_ snapshot: HealthVitalsSnapshot, now: Date = Date()) {
        let envelope = Envelope(
            schemaVersion: Envelope.currentSchemaVersion,
            cachedAt: now,
            snapshot: snapshot
        )
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }

    /// Serializes background disk writes on one utility queue so rapid refreshes cannot
    /// overwrite a newer snapshot with an older one out of order.
    func saveAsync(_ snapshot: HealthVitalsSnapshot, now: Date = Date()) {
        Self.writeQueue.async {
            self.save(snapshot, now: now)
        }
    }
}

/// Shared loader for all on-device HealthKit vitals cards (Heart Rate, Sleep, Readiness).
///
/// Seeds immediately from `VitalsSnapshotCache` so cold launches render every chart on the
/// first frame, then runs one deduplicated parallel HealthKit fetch + off-MainActor
/// aggregation and smoothly animates any refreshed values into place.
@MainActor
final class HealthVitalsStore: ObservableObject {
    @Published private(set) var heartRate: HeartRate24hSummary?
    @Published private(set) var sleep: Sleep24hSummary?
    @Published private(set) var readiness: ReadinessSummary?
    @Published private(set) var energy: Energy7dSummary?
    @Published private(set) var cardioFitness: CardioFitness30dSummary?
    @Published private(set) var overnightVitals: OvernightVitals7dSummary?
    @Published private(set) var gait: GaitBiomechanics30dSummary?
    @Published private(set) var isLoading = false

    private let cache: VitalsSnapshotCache
    private let fetcher: @Sendable (HKHealthStore) async throws -> HealthVitalsSnapshot
    private var fetchTask: Task<Void, Never>?
    private var fetchGuard = FetchGenerationGuard()
    private var isFetchInFlight = false
    private var lastRefreshCompletedAt: Date = .distantPast

    // In-memory explorer caches cleared whenever a fresh HealthKit snapshot applies,
    // making repeated D/W/M/Y toggles and comparison switches instant.
    private var explorerMetricCache: [String: ComparisonMetricSummary] = [:]
    private var explorerEnergyCache: [String: EnergyPeriodComparisonSummary] = [:]
    private var explorerSleepCache: [String: SleepPeriodComparisonSummary] = [:]

    init(
        cache: VitalsSnapshotCache = VitalsSnapshotCache(),
        fetcher: @escaping @Sendable (HKHealthStore) async throws -> HealthVitalsSnapshot = { store in
            try await HealthVitalsStore.fetchAndCompute(healthStore: store)
        }
    ) {
        self.cache = cache
        self.fetcher = fetcher
        if let cached = cache.load() {
            self.heartRate = cached.heartRate
            self.sleep = cached.sleep
            self.readiness = cached.readiness
            self.energy = cached.energy
            self.cardioFitness = cached.cardioFitness
            self.overnightVitals = cached.overnightVitals
            self.gait = cached.gait
        }
    }

    /// Coalesces overlapping lifecycle triggers (such as `.task` + `scenePhase == .active`
    /// firing back-to-back on cold launch) so the 19-query HealthKit fan-out runs once.
    func refreshIfNeeded(
        healthStore: HKHealthStore,
        isAuthorized: Bool,
        minInterval: TimeInterval = 2.0
    ) {
        guard isAuthorized, HKHealthStore.isHealthDataAvailable() else { return }
        if isFetchInFlight { return }
        if Date().timeIntervalSince(lastRefreshCompletedAt) < minInterval { return }
        refresh(healthStore: healthStore, isAuthorized: isAuthorized)
    }

    func refresh(healthStore: HKHealthStore, isAuthorized: Bool) {
        guard isAuthorized, HKHealthStore.isHealthDataAvailable() else { return }

        fetchTask?.cancel()
        let generation = fetchGuard.beginNext()
        let hadData = (heartRate != nil || sleep != nil || readiness != nil || energy != nil || cardioFitness != nil || overnightVitals != nil || gait != nil)
        let cache = self.cache
        let fetcher = self.fetcher
        isFetchInFlight = true

        fetchTask = Task { @MainActor in
            if !hadData {
                isLoading = true
            }
            defer {
                if fetchGuard.isCurrent(generation) {
                    isLoading = false
                    isFetchInFlight = false
                }
            }

            do {
                let snapshot = try await fetcher(healthStore)
                guard !Task.isCancelled, fetchGuard.isCurrent(generation) else { return }

                lastRefreshCompletedAt = Date()
                cache.saveAsync(snapshot)
                apply(snapshot, animated: UIApplication.shared.applicationState == .active)
            } catch {
                guard !(error is CancellationError), !Task.isCancelled else { return }
                // Preserve any existing cached snapshot rather than wiping the UI with empty
                // data if HealthKit is momentarily locked or returns a transient read error.
                DataDonorLogger.shared.log(
                    "Vitals refresh failed (preserving cached state): \(error.localizedDescription)",
                    level: .debug)
            }
        }
    }

    internal func apply(_ snapshot: HealthVitalsSnapshot, animated: Bool) {
        let heartChanged = (heartRate != snapshot.heartRate)
        let sleepChanged = (sleep != snapshot.sleep)
        let readinessChanged = (readiness != snapshot.readiness)
        let energyChanged = (energy != snapshot.energy)
        let cardioChanged = (cardioFitness != snapshot.cardioFitness)
        let overnightChanged = (overnightVitals != snapshot.overnightVitals)
        let gaitChanged = (gait != snapshot.gait)
        guard heartChanged || sleepChanged || readinessChanged || energyChanged || cardioChanged || overnightChanged || gaitChanged else { return }

        let updates = {
            self.explorerMetricCache.removeAll()
            self.explorerEnergyCache.removeAll()
            self.explorerSleepCache.removeAll()
            self.explorerHeartRateCache.removeAll()
            if heartChanged { self.heartRate = snapshot.heartRate }
            if sleepChanged { self.sleep = snapshot.sleep }
            if readinessChanged { self.readiness = snapshot.readiness }
            if energyChanged { self.energy = snapshot.energy }
            if cardioChanged { self.cardioFitness = snapshot.cardioFitness }
            if overnightChanged { self.overnightVitals = snapshot.overnightVitals }
            if gaitChanged { self.gait = snapshot.gait }
        }

        if animated {
            withAnimation(AppTheme.Animations.chartUpdate) {
                updates()
            }
        } else {
            updates()
        }
    }

    func cancel() {
        _ = fetchGuard.beginNext()
        fetchTask?.cancel()
        fetchTask = nil
        isFetchInFlight = false
        isLoading = false
    }

    // MARK: - Deduplicated HealthKit Queries

    private static func isDatabaseInaccessible(_ error: Error) -> Bool {
        if let hkError = error as? HKError, hkError.code == .errorDatabaseInaccessible {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == HKErrorDomain &&
            nsError.code == HKError.Code.errorDatabaseInaccessible.rawValue
    }

    private static func fetchAndCompute(healthStore: HKHealthStore) async throws -> HealthVitalsSnapshot {
        let now = Date()
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        let start7d = calendar.date(byAdding: .day, value: -6, to: todayStart)
            ?? todayStart.addingTimeInterval(-6 * 86_400)
        let start24h = now.addingTimeInterval(-24 * 60 * 60)
        let start36h = now.addingTimeInterval(-36 * 60 * 60)
        let start14d = now.addingTimeInterval(-14 * 24 * 60 * 60)
        let start30d = now.addingTimeInterval(-30 * 24 * 60 * 60)

        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        let msUnit = HKUnit.secondUnit(with: .milli)
        let celsiusUnit = HKUnit.degreeCelsius()
        let vo2Unit = HKUnit(from: "ml/(kg*min)")
        let percentUnit = HKUnit.percent()
        let countUnit = HKUnit.count()
        let meterUnit = HKUnit.meter()
        let speedUnit = HKUnit.meter().unitDivided(by: .second())

        async let hr24h = queryQuantitySamples(
            healthStore: healthStore, identifier: .heartRate,
            start: start24h, end: now, unit: bpmUnit
        )
        async let rhr14d = queryQuantitySamples(
            healthStore: healthStore, identifier: .restingHeartRate,
            start: start14d, end: now, unit: bpmUnit
        )
        async let hrv14d = queryQuantitySamples(
            healthStore: healthStore, identifier: .heartRateVariabilitySDNN,
            start: start14d, end: now, unit: msUnit
        )
        async let sleep36h = querySleepSamples(
            healthStore: healthStore, start: start36h, end: now
        )
        async let workouts36h = queryWorkouts(
            healthStore: healthStore, start: start36h, end: now
        )
        async let temp14d = queryWristTempSamples(
            healthStore: healthStore, start: start14d, end: now, unit: celsiusUnit
        )
        async let resp14d = queryOptionalQuantitySamples(
            healthStore: healthStore, identifier: .respiratoryRate,
            start: start14d, end: now, unit: bpmUnit
        )
        async let spo2_14d = queryOptionalQuantitySamples(
            healthStore: healthStore, identifier: .oxygenSaturation,
            start: start14d, end: now, unit: percentUnit
        )
        async let breathing14d = queryBreathingDisturbanceSamples(
            healthStore: healthStore, start: start14d, end: now, unit: countUnit
        )
        async let basal7d = queryDailyEnergy(
            healthStore: healthStore, identifier: .basalEnergyBurned,
            start: start7d, end: now
        )
        async let active7d = queryDailyEnergy(
            healthStore: healthStore, identifier: .activeEnergyBurned,
            start: start7d, end: now
        )
        async let vo2_30d = queryOptionalQuantitySamples(
            healthStore: healthStore, identifier: .vo2Max,
            start: start30d, end: now, unit: vo2Unit
        )
        async let hrr_30d = queryOptionalQuantitySamples(
            healthStore: healthStore, identifier: .heartRateRecoveryOneMinute,
            start: start30d, end: now, unit: bpmUnit
        )
        async let walkHR_30d = queryOptionalQuantitySamples(
            healthStore: healthStore, identifier: .walkingHeartRateAverage,
            start: start30d, end: now, unit: bpmUnit
        )
        async let walkSpeed30d = queryOptionalDailyDiscreteAverage(
            healthStore: healthStore, identifier: .walkingSpeed,
            start: start30d, end: now, unit: speedUnit
        )
        async let stepLen30d = queryOptionalDailyDiscreteAverage(
            healthStore: healthStore, identifier: .walkingStepLength,
            start: start30d, end: now, unit: meterUnit
        )
        async let asym30d = queryOptionalDailyDiscreteAverage(
            healthStore: healthStore, identifier: .walkingAsymmetryPercentage,
            start: start30d, end: now, unit: percentUnit
        )
        async let doubleSup30d = queryOptionalDailyDiscreteAverage(
            healthStore: healthStore, identifier: .walkingDoubleSupportPercentage,
            start: start30d, end: now, unit: percentUnit
        )
        async let steadiness30d = queryOptionalQuantitySamples(
            healthStore: healthStore, identifier: .appleWalkingSteadiness,
            start: start30d, end: now, unit: percentUnit
        )
        async let latestHeightCm = queryLatestQuantityValue(
            healthStore: healthStore, identifier: .height, unit: .meterUnit(with: .centi)
        )
        async let latestWeightKg = queryLatestQuantityValue(
            healthStore: healthStore, identifier: .bodyMass, unit: .gramUnit(with: .kilo)
        )
        async let latestBMI = queryLatestQuantityValue(
            healthStore: healthStore, identifier: .bodyMassIndex, unit: countUnit
        )
        async let latestBodyFat = queryLatestQuantityValue(
            healthStore: healthStore, identifier: .bodyFatPercentage, unit: percentUnit
        )

        let detectedSex: GaitBodyForm? = {
            guard let bioSex = try? healthStore.biologicalSex().biologicalSex else { return nil }
            switch bioSex {
            case .female: return .female
            case .male: return .male
            default: return nil
            }
        }()

        let (hr, rhr, hrv, sleep, workouts, temp, resp, spo2) = try await (
            hr24h, rhr14d, hrv14d, sleep36h, workouts36h, temp14d, resp14d, spo2_14d
        )
        let (breathing, basal, active, vo2, hrr, walkHR) = try await (
            breathing14d, basal7d, active7d, vo2_30d, hrr_30d, walkHR_30d
        )
        let (walkSpeed, stepLen, asym, doubleSup, steadiness) = try await (
            walkSpeed30d, stepLen30d, asym30d, doubleSup30d, steadiness30d
        )
        let (heightCm, weightKg, bmiVal, bodyFatVal) = await (
            latestHeightCm, latestWeightKg, latestBMI, latestBodyFat
        )
        let bodyProfile = DetectedBodyProfile.fromHealthReadings(
            sex: detectedSex,
            heightCm: heightCm,
            weightKg: weightKg,
            bmi: bmiVal,
            bodyFatRaw: bodyFatVal
        )

        // Run bucketing, interval union-merging, and readiness scoring off the MainActor.
        return await Task.detached(priority: .userInitiated) {
            let hrPoints = hr.map { HeartRateSamplePoint(date: $0.date, bpm: $0.value) }
            return HealthVitalsSnapshot.build(
                heartRate24h: hrPoints,
                workouts36h: workouts,
                rhr14d: rhr,
                hrv14d: hrv,
                sleep36h: sleep,
                wristTemp14d: temp,
                respiratoryRate14d: resp,
                bloodOxygen14d: spo2,
                breathingDisturbances14d: breathing,
                dailyBasal7d: basal,
                dailyActive7d: active,
                vo2Max30d: vo2,
                heartRateRecovery30d: hrr,
                walkingHeartRate30d: walkHR,
                walkingSpeed30d: walkSpeed,
                stepLength30d: stepLen,
                asymmetry30d: asym,
                doubleSupport30d: doubleSup,
                steadiness30d: steadiness,
                detectedBodyProfile: bodyProfile,
                windowEnd: now
            )
        }.value
    }

    private static func queryLatestQuantityValue(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        unit: HKUnit
    ) async -> Double? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let gate = StoppableHKQueryGate<Double?>(healthStore: healthStore)

        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let query = HKSampleQuery(
                        sampleType: type,
                        predicate: nil,
                        limit: 1,
                        sortDescriptors: [sort]
                    ) { _, samples, error in
                        if let error {
                            gate.finish(.failure(error))
                            return
                        }
                        guard let sample = (samples as? [HKQuantitySample])?.first,
                              sample.quantity.is(compatibleWith: unit) else {
                            gate.finish(.success(nil))
                            return
                        }
                        let raw = sample.quantity.doubleValue(for: unit)
                        gate.finish(.success(raw.isFinite && raw > 0 ? raw : nil))
                    }
                    gate.start(query: query, continuation: continuation)
                }
            } onCancel: {
                gate.cancel()
            }
        } catch {
            return nil
        }
    }

    private static func queryBreathingDisturbanceSamples(
        healthStore: HKHealthStore,
        start: Date,
        end: Date,
        unit: HKUnit
    ) async throws -> [TimedQuantitySample] {
        if #available(iOS 18.0, *) {
            return try await queryOptionalQuantitySamples(
                healthStore: healthStore,
                identifier: .appleSleepingBreathingDisturbances,
                start: start,
                end: end,
                unit: unit
            )
        }
        return []
    }

    private static func queryOptionalQuantitySamples(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        start: Date,
        end: Date,
        unit: HKUnit
    ) async throws -> [TimedQuantitySample] {
        do {
            return try await queryQuantitySamples(
                healthStore: healthStore,
                identifier: identifier,
                start: start,
                end: end,
                unit: unit
            )
        } catch {
            if isDatabaseInaccessible(error) { throw error }
            return []
        }
    }

    /// Aggregates high-frequency per-bout metrics (such as 30-day walking speed, step length,
    /// asymmetry, and double support) inside `healthd` via `HKStatisticsCollectionQuery` so
    /// XPC transfers at most 31 daily deduplicated points instead of tens of thousands of samples.
    private static func queryOptionalDailyDiscreteAverage(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        start: Date,
        end: Date,
        unit: HKUnit
    ) async throws -> [TimedQuantitySample] {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return [] }
        let anchorDate = Calendar.current.startOfDay(for: start)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let interval = DateComponents(day: 1)
        let gate = StoppableHKQueryGate<[TimedQuantitySample]>(healthStore: healthStore)

        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let query = HKStatisticsCollectionQuery(
                        quantityType: type,
                        quantitySamplePredicate: predicate,
                        options: .discreteAverage,
                        anchorDate: anchorDate,
                        intervalComponents: interval
                    )
                    query.initialResultsHandler = { _, collection, error in
                        if let error {
                            gate.finish(.failure(error))
                            return
                        }
                        var points: [TimedQuantitySample] = []
                        collection?.enumerateStatistics(from: start, to: end) { stats, _ in
                            if let avg = stats.averageQuantity(), avg.is(compatibleWith: unit) {
                                let clampedDate = min(end, max(start, stats.startDate.addingTimeInterval(12 * 3600)))
                                points.append(TimedQuantitySample(
                                    date: clampedDate,
                                    value: avg.doubleValue(for: unit)
                                ))
                            }
                        }
                        gate.finish(.success(points))
                    }
                    gate.start(query: query, continuation: continuation)
                }
            } onCancel: {
                gate.cancel()
            }
        } catch {
            if isDatabaseInaccessible(error) || error is CancellationError { throw error }
            return []
        }
    }

    private static func queryDailyEnergy(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        start: Date,
        end: Date
    ) async throws -> [Date: Double] {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return [:] }
        // Omit `.strictStartDate` so HealthKit proportionally splits basal/active samples that
        // straddle the leading midnight boundary of the 7-day window.
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let interval = DateComponents(day: 1)

        let gate = StoppableHKQueryGate<[Date: Double]>(healthStore: healthStore)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let query = HKStatisticsCollectionQuery(
                    quantityType: type,
                    quantitySamplePredicate: predicate,
                    options: .cumulativeSum,
                    anchorDate: start,
                    intervalComponents: interval
                )
                query.initialResultsHandler = { _, collection, error in
                    if let error {
                        gate.finish(.failure(error))
                        return
                    }
                    var daily: [Date: Double] = [:]
                    collection?.enumerateStatistics(from: start, to: end) { stats, _ in
                        if let kcal = stats.sumQuantity()?.doubleValue(for: .kilocalorie()), kcal > 0 {
                            daily[stats.startDate] = kcal
                        }
                    }
                    gate.finish(.success(daily))
                }
                gate.start(query: query, continuation: continuation)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private static func queryWorkouts(
        healthStore: HKHealthStore,
        start: Date,
        end: Date
    ) async throws -> [HeartRateWorkoutWindow] {
        let workoutType = HKObjectType.workoutType()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let activeEnergyType = HKQuantityType(.activeEnergyBurned)

        let gate = StoppableHKQueryGate<[HeartRateWorkoutWindow]>(healthStore: healthStore)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let query = HKSampleQuery(
                    sampleType: workoutType,
                    predicate: predicate,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: [sort]
                ) { _, samples, error in
                    if let error {
                        gate.finish(.failure(error))
                        return
                    }
                    let mapped: [HeartRateWorkoutWindow] = (samples as? [HKWorkout] ?? []).compactMap { workout in
                        guard workout.endDate > workout.startDate else { return nil }
                        let descriptor = HeartRateWorkoutWindow.descriptor(for: workout.workoutActivityType)
                        let durationMinutes = max(1, Int((workout.duration / 60.0).rounded()))
                        let kcal = workout.statistics(for: activeEnergyType)?
                            .sumQuantity()?
                            .doubleValue(for: .kilocalorie())
                            .rounded()
                        let sourceName = workout.sourceRevision.source.name
                        let product = workout.sourceRevision.productType ?? ""
                        let isWatch = product.hasPrefix("Watch") || sourceName.localizedCaseInsensitiveContains("watch")
                        return HeartRateWorkoutWindow(
                            start: workout.startDate,
                            end: workout.endDate,
                            activityName: descriptor.name,
                            symbolName: descriptor.symbol,
                            durationMinutes: durationMinutes,
                            activeKilocalories: kcal.map(Int.init),
                            isWatchSource: isWatch
                        )
                    }
                    gate.finish(.success(mapped))
                }
                gate.start(query: query, continuation: continuation)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private static func queryWristTempSamples(
        healthStore: HKHealthStore,
        start: Date,
        end: Date,
        unit: HKUnit
    ) async throws -> [TimedQuantitySample] {
        if #available(iOS 16.0, *) {
            do {
                return try await queryQuantitySamples(
                    healthStore: healthStore,
                    identifier: .appleSleepingWristTemperature,
                    start: start,
                    end: end,
                    unit: unit
                )
            } catch {
                // Propagate locked-database errors so we preserve the cache, but treat
                // unsupported/unavailable wrist temperature hardware as an optional empty channel.
                if isDatabaseInaccessible(error) { throw error }
                return []
            }
        }
        return []
    }

    private static func queryQuantitySamples(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        start: Date,
        end: Date,
        unit: HKUnit
    ) async throws -> [TimedQuantitySample] {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        let gate = StoppableHKQueryGate<[TimedQuantitySample]>(healthStore: healthStore)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let query = HKSampleQuery(
                    sampleType: type,
                    predicate: predicate,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: [sort]
                ) { _, samples, error in
                    if let error {
                        gate.finish(.failure(error))
                        return
                    }
                    let mapped: [TimedQuantitySample] = (samples as? [HKQuantitySample] ?? []).compactMap { sample in
                        guard sample.quantity.is(compatibleWith: unit) else { return nil }
                        return TimedQuantitySample(
                            date: sample.startDate,
                            value: sample.quantity.doubleValue(for: unit)
                        )
                    }
                    gate.finish(.success(mapped))
                }
                gate.start(query: query, continuation: continuation)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private static func querySleepSamples(
        healthStore: HKHealthStore,
        start: Date,
        end: Date
    ) async throws -> [RawSleepSample] {
        guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        let gate = StoppableHKQueryGate<[RawSleepSample]>(healthStore: healthStore)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let query = HKSampleQuery(
                    sampleType: sleepType,
                    predicate: predicate,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: [sort]
                ) { _, samples, error in
                    if let error {
                        gate.finish(.failure(error))
                        return
                    }
                    let mapped: [RawSleepSample] = (samples as? [HKCategorySample] ?? []).map { sample in
                        let sourceName = sample.sourceRevision.source.name
                        let product = sample.sourceRevision.productType ?? ""
                        let isWatch = product.hasPrefix("Watch") || sourceName.localizedCaseInsensitiveContains("watch")
                        return RawSleepSample(
                            startDate: sample.startDate,
                            endDate: sample.endDate,
                            categoryValue: sample.value,
                            sourceKey: sourceName,
                            isWatchSource: isWatch
                        )
                    }
                    gate.finish(.success(mapped))
                }
                gate.start(query: query, continuation: continuation)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    // MARK: - Multi-Scale Explorer & Period-over-Period Comparison Queries

    struct HeartRatePeriodComparisonSummary: Equatable, Sendable {
        let heartRate: ComparisonMetricSummary
        let restingHeartRateAverage: Double?
        let hrvAverage: Double?
        let sleepWindows: [HeartRateSleepWindow]
        let workouts: [HeartRateWorkoutWindow]
        let totalSleepSeconds: TimeInterval
        let averageSleepSecondsPerNight: TimeInterval?
        let sleepNightsCount: Int
        let comparisonAverageSleepSeconds: TimeInterval?
        let totalWorkoutSeconds: TimeInterval
        let averageWorkoutSecondsPerDay: TimeInterval?
        let workoutCount: Int
        let comparisonAverageWorkoutSeconds: TimeInterval?

        func workout(at date: Date) -> HeartRateWorkoutWindow? {
            workouts.first { date >= $0.start && date <= $0.end }
        }

        func sleepWindow(at date: Date) -> HeartRateSleepWindow? {
            sleepWindows.first { date >= $0.start && date <= $0.end }
        }

        private static func periodDayCount(
            start: Date,
            end: Date,
            queryEnd: Date,
            calendar: Calendar
        ) -> Int {
            let effectiveEnd = min(end, queryEnd)
            let startDay = calendar.startOfDay(for: start)
            let endDay = calendar.startOfDay(for: effectiveEnd)
            let diff = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
            let includesPartialEndDay = effectiveEnd.timeIntervalSince(endDay) > 60
            return max(1, diff + (includesPartialEndDay ? 1 : 0))
        }

        static func build(
            heartRate: ComparisonMetricSummary,
            restingHeartRateAverage: Double?,
            hrvAverage: Double?,
            primarySleepSamples: [RawSleepSample],
            comparisonSleepSamples: [RawSleepSample],
            primaryWorkouts: [HeartRateWorkoutWindow],
            comparisonWorkouts: [HeartRateWorkoutWindow],
            window: ResolvedPeriodWindow,
            calendar: Calendar = .current
        ) -> HeartRatePeriodComparisonSummary {
            let dedupedPrimaryWorkouts = HeartRate24hSummary.deduplicateAndClipWorkouts(
                primaryWorkouts,
                windowStart: window.primaryStart,
                windowEnd: window.primaryEnd
            )
            let totalWorkoutSec = Sleep24hSummary.mergeIntervals(
                dedupedPrimaryWorkouts.map { ($0.start, $0.end) }
            ).reduce(0.0) { $0 + max(0, $1.1.timeIntervalSince($1.0)) }

            let primaryDays = periodDayCount(
                start: window.primaryStart,
                end: window.primaryEnd,
                queryEnd: window.primaryQueryEnd,
                calendar: calendar
            )
            let avgWorkoutPerDay: TimeInterval? = window.scale == .day
                ? nil
                : (totalWorkoutSec / Double(primaryDays))

            var compAvgWorkoutSec: TimeInterval?
            if window.hasComparison, let cStart = window.comparisonStart, let cEnd = window.comparisonEnd {
                let dedupedComp = HeartRate24hSummary.deduplicateAndClipWorkouts(
                    comparisonWorkouts,
                    windowStart: cStart,
                    windowEnd: cEnd
                )
                let compTotal = Sleep24hSummary.mergeIntervals(
                    dedupedComp.map { ($0.start, $0.end) }
                ).reduce(0.0) { $0 + max(0, $1.1.timeIntervalSince($1.0)) }
                if window.scale == .day {
                    compAvgWorkoutSec = compTotal
                } else {
                    let compDays = periodDayCount(start: cStart, end: cEnd, queryEnd: cEnd, calendar: calendar)
                    compAvgWorkoutSec = compTotal / Double(compDays)
                }
            }

            if window.scale == .day {
                let sleepDay = Sleep24hSummary.build(
                    samples: primarySleepSamples,
                    windowEnd: window.primaryEnd
                )
                let clippedSleep = HeartRate24hSummary.clipSleepWindows(
                    HeartRateSleepWindow.windows(from: sleepDay.segments),
                    windowStart: window.primaryStart,
                    windowEnd: window.primaryEnd
                )
                let totalSleepSec = clippedSleep.reduce(0.0) { $0 + $1.asleepSeconds }

                var compSleepSec: TimeInterval?
                if window.hasComparison, let cStart = window.comparisonStart, let cEnd = window.comparisonEnd {
                    let compDay = Sleep24hSummary.build(
                        samples: comparisonSleepSamples,
                        windowEnd: cEnd
                    )
                    let clippedComp = HeartRate24hSummary.clipSleepWindows(
                        HeartRateSleepWindow.windows(from: compDay.segments),
                        windowStart: cStart,
                        windowEnd: cEnd
                    )
                    let sec = clippedComp.reduce(0.0) { $0 + $1.asleepSeconds }
                    if sec > 0 { compSleepSec = sec }
                }

                return HeartRatePeriodComparisonSummary(
                    heartRate: heartRate,
                    restingHeartRateAverage: restingHeartRateAverage,
                    hrvAverage: hrvAverage,
                    sleepWindows: clippedSleep,
                    workouts: dedupedPrimaryWorkouts,
                    totalSleepSeconds: totalSleepSec,
                    averageSleepSecondsPerNight: totalSleepSec > 0 ? totalSleepSec : nil,
                    sleepNightsCount: totalSleepSec > 0 ? 1 : 0,
                    comparisonAverageSleepSeconds: compSleepSec,
                    totalWorkoutSeconds: totalWorkoutSec,
                    averageWorkoutSecondsPerDay: nil,
                    workoutCount: dedupedPrimaryWorkouts.count,
                    comparisonAverageWorkoutSeconds: compAvgWorkoutSec
                )
            } else {
                let sleepComp = SleepPeriodComparisonSummary.build(
                    primarySamples: primarySleepSamples,
                    comparisonSamples: comparisonSleepSamples,
                    window: window,
                    calendar: calendar
                )
                let nights = sleepComp.buckets.reduce(0) { $0 + $1.recordedNights }
                let avgSleepSec = sleepComp.averageAsleepSeconds
                let totalSleepSec = (avgSleepSec ?? 0) * Double(nights)
                let compAvgSleepSec = sleepComp.comparisonAverageAsleepSeconds

                return HeartRatePeriodComparisonSummary(
                    heartRate: heartRate,
                    restingHeartRateAverage: restingHeartRateAverage,
                    hrvAverage: hrvAverage,
                    sleepWindows: [],
                    workouts: dedupedPrimaryWorkouts,
                    totalSleepSeconds: totalSleepSec,
                    averageSleepSecondsPerNight: avgSleepSec,
                    sleepNightsCount: nights,
                    comparisonAverageSleepSeconds: compAvgSleepSec,
                    totalWorkoutSeconds: totalWorkoutSec,
                    averageWorkoutSecondsPerDay: avgWorkoutPerDay,
                    workoutCount: dedupedPrimaryWorkouts.count,
                    comparisonAverageWorkoutSeconds: compAvgWorkoutSec
                )
            }
        }
    }

    private var explorerHeartRateCache: [String: HeartRatePeriodComparisonSummary] = [:]

    private static func explorerKey(_ prefix: String, window: ResolvedPeriodWindow) -> String {
        "\(prefix)|\(window.scale.rawValue)|\(window.periodOffset)|\(window.comparisonMode.rawValue)|\(Int(window.primaryStart.timeIntervalSince1970))"
    }

    func loadCardioComparison(
        healthStore: HKHealthStore,
        metric: CardioMetricKind,
        window: ResolvedPeriodWindow
    ) async -> ComparisonMetricSummary? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let key = Self.explorerKey("cardio.\(metric.rawValue)", window: window)
        if let cached = explorerMetricCache[key] { return cached }

        let identifier: HKQuantityTypeIdentifier
        let unit: HKUnit
        let pad: Double
        let defRange: ClosedRange<Double>
        switch metric {
        case .vo2Max:
            identifier = .vo2Max
            unit = HKUnit(from: "ml/(kg*min)")
            pad = 4
            defRange = 25...60
        case .heartRateRecovery:
            identifier = .heartRateRecoveryOneMinute
            unit = HKUnit.count().unitDivided(by: .minute())
            pad = 5
            defRange = 10...55
        case .walkingHeartRate:
            identifier = .walkingHeartRateAverage
            unit = HKUnit.count().unitDivided(by: .minute())
            pad = 5
            defRange = 70...120
        }

        let built = await Self.fetchDiscreteComparison(
            healthStore: healthStore,
            identifier: identifier,
            unit: unit,
            window: window,
            stepPadding: pad,
            defaultRange: defRange
        )
        guard !Task.isCancelled else { return nil }
        explorerMetricCache[key] = built
        return built
    }

    func loadOvernightComparison(
        healthStore: HKHealthStore,
        kind: OvernightVitalKind,
        window: ResolvedPeriodWindow
    ) async -> ComparisonMetricSummary? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let key = Self.explorerKey("overnight.\(kind.rawValue)", window: window)
        if let cached = explorerMetricCache[key] { return cached }

        let built: ComparisonMetricSummary
        switch kind {
        case .wristTemp:
            if #available(iOS 16.0, *) {
                built = await Self.fetchDiscreteComparison(
                    healthStore: healthStore,
                    identifier: .appleSleepingWristTemperature,
                    unit: .degreeCelsius(),
                    window: window,
                    stepPadding: 0.25,
                    defaultRange: -1.0...1.0,
                    relativeToSharedBaseline: true
                )
            } else {
                return nil
            }
        case .respiratoryRate:
            built = await Self.fetchDiscreteComparison(
                healthStore: healthStore,
                identifier: .respiratoryRate,
                unit: HKUnit.count().unitDivided(by: .minute()),
                window: window,
                stepPadding: 2.0,
                defaultRange: 10...22
            )
        case .bloodOxygen:
            built = await Self.fetchDiscreteComparison(
                healthStore: healthStore,
                identifier: .oxygenSaturation,
                unit: .percent(),
                window: window,
                stepPadding: 2.0,
                defaultRange: 92...100,
                valueTransform: { $0 <= 1.0 ? $0 * 100.0 : $0 }
            )
        case .breathingDisturbances:
            if #available(iOS 18.0, *) {
                built = await Self.fetchDiscreteComparison(
                    healthStore: healthStore,
                    identifier: .appleSleepingBreathingDisturbances,
                    unit: .count(),
                    window: window,
                    stepPadding: 2.0,
                    defaultRange: 0...12,
                    allowZero: true,
                    includeZeroFloor: true
                )
            } else {
                return nil
            }
        }

        guard !Task.isCancelled else { return nil }
        explorerMetricCache[key] = built
        return built
    }

    func loadGaitComparison(
        healthStore: HKHealthStore,
        kind: GaitMetricKind,
        window: ResolvedPeriodWindow
    ) async -> ComparisonMetricSummary? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let key = Self.explorerKey("gait.\(kind.rawValue)", window: window)
        if let cached = explorerMetricCache[key] { return cached }

        let identifier: HKQuantityTypeIdentifier
        let unit: HKUnit
        let pad: Double
        let defRange: ClosedRange<Double>
        var allowZero = false
        var zeroFloor = false
        var transform: @Sendable (Double) -> Double = { $0 }

        switch kind {
        case .speed:
            identifier = .walkingSpeed
            unit = HKUnit.meter().unitDivided(by: .second())
            pad = 0.15
            defRange = 0.8...1.8
        case .stepLength:
            identifier = .walkingStepLength
            unit = .meter()
            pad = 5.0
            defRange = 45...90
            transform = { $0 < 3.0 ? $0 * 100.0 : $0 }
        case .asymmetry:
            identifier = .walkingAsymmetryPercentage
            unit = .percent()
            pad = 1.0
            defRange = 0...10
            allowZero = true
            zeroFloor = true
            transform = { $0 <= 1.0 ? $0 * 100.0 : $0 }
        case .doubleSupport:
            identifier = .walkingDoubleSupportPercentage
            unit = .percent()
            pad = 2.0
            defRange = 20...40
            transform = { $0 <= 1.0 ? $0 * 100.0 : $0 }
        case .steadiness:
            identifier = .appleWalkingSteadiness
            unit = .percent()
            pad = 5.0
            defRange = 50...100
            transform = { $0 <= 1.0 ? $0 * 100.0 : $0 }
        }

        let built = await Self.fetchDiscreteComparison(
            healthStore: healthStore,
            identifier: identifier,
            unit: unit,
            window: window,
            stepPadding: pad,
            defaultRange: defRange,
            allowZero: allowZero,
            includeZeroFloor: zeroFloor,
            valueTransform: transform
        )
        guard !Task.isCancelled else { return nil }
        explorerMetricCache[key] = built
        return built
    }

    func loadHeartRateComparison(
        healthStore: HKHealthStore,
        window: ResolvedPeriodWindow
    ) async -> HeartRatePeriodComparisonSummary? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let key = Self.explorerKey("heartRate", window: window)
        if let cached = explorerHeartRateCache[key] { return cached }

        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        let msUnit = HKUnit.secondUnit(with: .milli)
        let pSleepStart = window.primaryStart.addingTimeInterval(-12 * 3600)
        let pSleepEnd = window.primaryQueryEnd

        async let hrComp = Self.fetchDiscreteComparison(
            healthStore: healthStore,
            identifier: .heartRate,
            unit: bpmUnit,
            window: window,
            includeMinMax: true,
            stepPadding: 10,
            defaultRange: 50...130
        )
        async let rhrAvg = Self.queryWindowScalarAverage(
            healthStore: healthStore,
            identifier: .restingHeartRate,
            start: window.primaryStart,
            end: window.primaryQueryEnd,
            unit: bpmUnit
        )
        async let hrvAvg = Self.queryWindowScalarAverage(
            healthStore: healthStore,
            identifier: .heartRateVariabilitySDNN,
            start: window.primaryStart,
            end: window.primaryQueryEnd,
            unit: msUnit
        )
        async let pSleep: [RawSleepSample] = (try? await Self.querySleepSamples(
            healthStore: healthStore,
            start: pSleepStart,
            end: pSleepEnd
        )) ?? []
        async let pWorkouts: [HeartRateWorkoutWindow] = (try? await Self.queryWorkouts(
            healthStore: healthStore,
            start: window.primaryStart,
            end: window.primaryQueryEnd
        )) ?? []
        async let cSleep: [RawSleepSample] = {
            guard window.hasComparison, let cStart = window.comparisonStart, let cEnd = window.comparisonEnd else {
                return []
            }
            return (try? await Self.querySleepSamples(
                healthStore: healthStore,
                start: cStart.addingTimeInterval(-12 * 3600),
                end: cEnd
            )) ?? []
        }()
        async let cWorkouts: [HeartRateWorkoutWindow] = {
            guard window.hasComparison, let cStart = window.comparisonStart, let cEnd = window.comparisonEnd else {
                return []
            }
            return (try? await Self.queryWorkouts(
                healthStore: healthStore,
                start: cStart,
                end: cEnd
            )) ?? []
        }()

        let (hr, rhr, hrv, ps, pw, cs, cw) = await (hrComp, rhrAvg, hrvAvg, pSleep, pWorkouts, cSleep, cWorkouts)
        guard !Task.isCancelled else { return nil }
        let summary = await Task.detached(priority: .userInitiated) {
            HeartRatePeriodComparisonSummary.build(
                heartRate: hr,
                restingHeartRateAverage: rhr,
                hrvAverage: hrv,
                primarySleepSamples: ps,
                comparisonSleepSamples: cs,
                primaryWorkouts: pw,
                comparisonWorkouts: cw,
                window: window
            )
        }.value
        guard !Task.isCancelled else { return nil }
        explorerHeartRateCache[key] = summary
        return summary
    }

    func loadEnergyComparison(
        healthStore: HKHealthStore,
        window: ResolvedPeriodWindow
    ) async -> EnergyPeriodComparisonSummary? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let key = Self.explorerKey("energy", window: window)
        if let cached = explorerEnergyCache[key] { return cached }

        let interval: DateComponents = window.scale == .day
            ? DateComponents(hour: 1)
            : DateComponents(day: 1)

        async let pBasal = Self.queryCumulativeBuckets(
            healthStore: healthStore,
            identifier: .basalEnergyBurned,
            start: window.primaryStart,
            end: window.primaryQueryEnd,
            windowEnd: window.primaryEnd,
            interval: interval
        )
        async let pActive = Self.queryCumulativeBuckets(
            healthStore: healthStore,
            identifier: .activeEnergyBurned,
            start: window.primaryStart,
            end: window.primaryQueryEnd,
            windowEnd: window.primaryEnd,
            interval: interval
        )
        async let cBasal: [Date: Double] = {
            guard let cStart = window.comparisonStart, let cEnd = window.comparisonEnd, window.hasComparison else {
                return [:]
            }
            return await Self.queryCumulativeBuckets(
                healthStore: healthStore,
                identifier: .basalEnergyBurned,
                start: cStart,
                end: cEnd,
                windowEnd: cEnd,
                interval: interval
            )
        }()
        async let cActive: [Date: Double] = {
            guard let cStart = window.comparisonStart, let cEnd = window.comparisonEnd, window.hasComparison else {
                return [:]
            }
            return await Self.queryCumulativeBuckets(
                healthStore: healthStore,
                identifier: .activeEnergyBurned,
                start: cStart,
                end: cEnd,
                windowEnd: cEnd,
                interval: interval
            )
        }()

        let (pb, pa, cb, ca) = await (pBasal, pActive, cBasal, cActive)
        guard !Task.isCancelled else { return nil }

        let built = await Task.detached(priority: .userInitiated) {
            EnergyPeriodComparisonSummary.build(
                primaryBasal: pb,
                primaryActive: pa,
                comparisonBasal: cb,
                comparisonActive: ca,
                window: window,
                now: Date()
            )
        }.value
        guard !Task.isCancelled else { return nil }
        explorerEnergyCache[key] = built
        return built
    }

    func loadSleepComparison(
        healthStore: HKHealthStore,
        window: ResolvedPeriodWindow
    ) async -> SleepPeriodComparisonSummary? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let key = Self.explorerKey("sleep", window: window)
        if let cached = explorerSleepCache[key] { return cached }

        // Lead query start by 12 hours so pre-midnight sleep (e.g. 21:00 prior evening)
        // belonging to the first wake-morning of the window is included.
        let pQueryStart = window.primaryStart.addingTimeInterval(-12 * 3600)
        let pQueryEnd = window.scale == .day && window.periodOffset < 0
            ? window.primaryStart.addingTimeInterval(18 * 3600)
            : window.primaryQueryEnd

        async let pSamples: [RawSleepSample] = (try? await Self.querySleepSamples(
            healthStore: healthStore,
            start: pQueryStart,
            end: pQueryEnd
        )) ?? []

        async let cSamples: [RawSleepSample] = {
            guard let cStart = window.comparisonStart, let cEnd = window.comparisonEnd, window.hasComparison else {
                return []
            }
            let cs = cStart.addingTimeInterval(-12 * 3600)
            let ce = window.scale == .day
                ? cStart.addingTimeInterval(18 * 3600)
                : cEnd
            return (try? await Self.querySleepSamples(healthStore: healthStore, start: cs, end: ce)) ?? []
        }()

        let (ps, cs) = await (pSamples, cSamples)
        guard !Task.isCancelled else { return nil }

        let built = await Task.detached(priority: .userInitiated) {
            SleepPeriodComparisonSummary.build(
                primarySamples: ps,
                comparisonSamples: cs,
                window: window
            )
        }.value
        guard !Task.isCancelled else { return nil }
        explorerSleepCache[key] = built
        return built
    }

    // MARK: - Low-Level Multi-Scale Statistics Collection Helpers

    private static func fetchDiscreteComparison(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        window: ResolvedPeriodWindow,
        includeMinMax: Bool = false,
        stepPadding: Double,
        defaultRange: ClosedRange<Double>,
        allowZero: Bool = false,
        includeZeroFloor: Bool = false,
        relativeToSharedBaseline: Bool = false,
        valueTransform: @Sendable @escaping (Double) -> Double = { $0 }
    ) async -> ComparisonMetricSummary {
        async let primaryRaw = queryDiscreteBuckets(
            healthStore: healthStore,
            identifier: identifier,
            unit: unit,
            windowStart: window.primaryStart,
            queryEnd: window.primaryQueryEnd,
            windowEnd: window.primaryEnd,
            scale: window.scale,
            includeMinMax: includeMinMax,
            allowZero: allowZero,
            valueTransform: valueTransform
        )
        async let compRaw: [TimeSeriesBucketPoint] = {
            guard let cStart = window.comparisonStart, let cEnd = window.comparisonEnd, window.hasComparison else {
                return []
            }
            return await queryDiscreteBuckets(
                healthStore: healthStore,
                identifier: identifier,
                unit: unit,
                windowStart: cStart,
                queryEnd: cEnd,
                windowEnd: cEnd,
                scale: window.scale,
                includeMinMax: includeMinMax,
                allowZero: allowZero,
                valueTransform: valueTransform
            )
        }()

        let (pRaw, cRaw) = await (primaryRaw, compRaw)

        return await Task.detached(priority: .userInitiated) {
            let calendar = Calendar.current
            let primaryPoints: [TimeSeriesBucketPoint]
            let rawCompUnaligned: [TimeSeriesBucketPoint]

            if relativeToSharedBaseline {
                let allValues = (pRaw + cRaw).map(\.value)
                let sharedRef: Double? = allValues.isEmpty
                    ? nil
                    : (allValues.reduce(0, +) / Double(allValues.count))
                if let ref = sharedRef {
                    primaryPoints = pRaw.map {
                        TimeSeriesBucketPoint(
                            date: $0.date,
                            originalDate: $0.originalDate,
                            value: $0.value - ref,
                            minValue: $0.minValue.map { $0 - ref },
                            maxValue: $0.maxValue.map { $0 - ref },
                            sampleCount: $0.sampleCount
                        )
                    }
                    rawCompUnaligned = cRaw.map {
                        TimeSeriesBucketPoint(
                            date: $0.date,
                            originalDate: $0.originalDate,
                            value: $0.value - ref,
                            minValue: $0.minValue.map { $0 - ref },
                            maxValue: $0.maxValue.map { $0 - ref },
                            sampleCount: $0.sampleCount
                        )
                    }
                } else {
                    primaryPoints = []
                    rawCompUnaligned = []
                }
            } else {
                primaryPoints = pRaw
                rawCompUnaligned = cRaw
            }

            let alignedComp: [TimeSeriesBucketPoint] = rawCompUnaligned.compactMap { pt in
                guard let aligned = window.alignComparisonDate(pt.originalDate, calendar: calendar) else {
                    return nil
                }
                return TimeSeriesBucketPoint(
                    date: aligned,
                    originalDate: pt.originalDate,
                    value: pt.value,
                    minValue: pt.minValue,
                    maxValue: pt.maxValue,
                    secondaryValue: pt.secondaryValue,
                    sampleCount: pt.sampleCount
                )
            }.sorted { $0.date < $1.date }

            return ComparisonMetricSummary.finalize(
                window: window,
                primaryPoints: primaryPoints,
                rawComparisonUnaligned: rawCompUnaligned,
                alignedComparisonPoints: alignedComp,
                stepPadding: stepPadding,
                defaultRange: defaultRange,
                includeZeroFloor: includeZeroFloor,
                allowNegative: relativeToSharedBaseline
            )
        }.value
    }

    private static func queryDiscreteBuckets(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        windowStart: Date,
        queryEnd: Date,
        windowEnd: Date,
        scale: ChartTimeScale,
        includeMinMax: Bool,
        allowZero: Bool,
        valueTransform: @Sendable @escaping (Double) -> Double
    ) async -> [TimeSeriesBucketPoint] {
        guard queryEnd > windowStart,
              let type = HKObjectType.quantityType(forIdentifier: identifier) else {
            return []
        }

        let calendar = Calendar.current
        let anchorDate: Date
        if scale == .year {
            anchorDate = calendar.date(from: calendar.dateComponents([.year, .month], from: windowStart))
                ?? calendar.startOfDay(for: windowStart)
        } else {
            anchorDate = calendar.startOfDay(for: windowStart)
        }

        let predicate = HKQuery.predicateForSamples(withStart: windowStart, end: queryEnd, options: .strictStartDate)
        let options: HKStatisticsOptions = includeMinMax
            ? [.discreteAverage, .discreteMin, .discreteMax]
            : .discreteAverage
        let interval = scale.bucketIntervalComponents
        let gate = StoppableHKQueryGate<[TimeSeriesBucketPoint]>(healthStore: healthStore)

        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let query = HKStatisticsCollectionQuery(
                        quantityType: type,
                        quantitySamplePredicate: predicate,
                        options: options,
                        anchorDate: anchorDate,
                        intervalComponents: interval
                    )
                    query.initialResultsHandler = { _, collection, error in
                        if let error {
                            gate.finish(.failure(error))
                            return
                        }
                        var points: [TimeSeriesBucketPoint] = []
                        let enumEnd = max(windowStart, queryEnd.addingTimeInterval(-0.001))
                        collection?.enumerateStatistics(from: windowStart, to: enumEnd) { stats, _ in
                            guard stats.startDate >= windowStart, stats.startDate < windowEnd,
                                  let avgQ = stats.averageQuantity(), avgQ.is(compatibleWith: unit) else {
                                return
                            }
                            let val = valueTransform(avgQ.doubleValue(for: unit))
                            guard val.isFinite, (allowZero ? val >= 0 : val > 0) else { return }

                            let lo = includeMinMax
                                ? stats.minimumQuantity().flatMap { $0.is(compatibleWith: unit) ? valueTransform($0.doubleValue(for: unit)) : nil }
                                : nil
                            let hi = includeMinMax
                                ? stats.maximumQuantity().flatMap { $0.is(compatibleWith: unit) ? valueTransform($0.doubleValue(for: unit)) : nil }
                                : nil

                            let plotDate = ComparisonMetricSummary.bucketPlotDate(
                                bucketStart: stats.startDate,
                                scale: scale,
                                windowStart: windowStart,
                                windowEnd: windowEnd
                            )
                            points.append(TimeSeriesBucketPoint(
                                date: plotDate,
                                originalDate: plotDate,
                                value: val,
                                minValue: lo,
                                maxValue: hi,
                                sampleCount: 1
                            ))
                        }
                        gate.finish(.success(points))
                    }
                    gate.start(query: query, continuation: continuation)
                }
            } onCancel: {
                gate.cancel()
            }
        } catch {
            return []
        }
    }

    private static func queryCumulativeBuckets(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        start: Date,
        end: Date,
        windowEnd: Date,
        interval: DateComponents
    ) async -> [Date: Double] {
        guard end > start,
              let type = HKObjectType.quantityType(forIdentifier: identifier) else {
            return [:]
        }
        let anchorDate = Calendar.current.startOfDay(for: start)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let gate = StoppableHKQueryGate<[Date: Double]>(healthStore: healthStore)

        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let query = HKStatisticsCollectionQuery(
                        quantityType: type,
                        quantitySamplePredicate: predicate,
                        options: .cumulativeSum,
                        anchorDate: anchorDate,
                        intervalComponents: interval
                    )
                    query.initialResultsHandler = { _, collection, error in
                        if let error {
                            gate.finish(.failure(error))
                            return
                        }
                        var buckets: [Date: Double] = [:]
                        let enumEnd = max(start, end.addingTimeInterval(-0.001))
                        collection?.enumerateStatistics(from: start, to: enumEnd) { stats, _ in
                            guard stats.startDate >= start, stats.startDate < windowEnd,
                                  let kcal = stats.sumQuantity()?.doubleValue(for: .kilocalorie()),
                                  kcal.isFinite, kcal > 0 else {
                                return
                            }
                            buckets[stats.startDate] = kcal
                        }
                        gate.finish(.success(buckets))
                    }
                    gate.start(query: query, continuation: continuation)
                }
            } onCancel: {
                gate.cancel()
            }
        } catch {
            return [:]
        }
    }

    private static func queryWindowScalarAverage(
        healthStore: HKHealthStore,
        identifier: HKQuantityTypeIdentifier,
        start: Date,
        end: Date,
        unit: HKUnit
    ) async -> Double? {
        guard end > start,
              let type = HKObjectType.quantityType(forIdentifier: identifier) else {
            return nil
        }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let gate = StoppableHKQueryGate<Double?>(healthStore: healthStore)

        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let query = HKStatisticsQuery(
                        quantityType: type,
                        quantitySamplePredicate: predicate,
                        options: .discreteAverage
                    ) { _, stats, error in
                        if let error {
                            gate.finish(.failure(error))
                            return
                        }
                        let avg = stats?.averageQuantity().flatMap {
                            $0.is(compatibleWith: unit) ? $0.doubleValue(for: unit) : nil
                        }
                        gate.finish(.success(avg))
                    }
                    gate.start(query: query, continuation: continuation)
                }
            } onCancel: {
                gate.cancel()
            }
        } catch {
            return nil
        }
    }
}
