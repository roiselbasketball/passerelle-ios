import CoreMotion
import Foundation
import HealthKit

/// Lecture des 14 derniers jours (montre et iPhone sans doublon). Seul le poids noté dans Passerelle est écrit dans Santé.
enum Sante {
    private static let s = HKHealthStore()
    private static let poids = HKQuantityType(.bodyMass)
    private static let sommeil = HKCategoryType(.sleepAnalysis)
    private static let lus: Set<HKObjectType> = [HKQuantityType(.stepCount), poids, HKQuantityType(.activeEnergyBurned), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.restingHeartRate), HKQuantityType(.heartRateVariabilitySDNN), sommeil, HKObjectType.workoutType()]
    private static let jour: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()

    static func autoriser() async throws { try await s.requestAuthorization(toShare: [poids], read: lus) }
    static func demande() async -> Bool { ((try? await s.statusForAuthorizationRequest(toShare: [poids], read: lus)) ?? .shouldRequest) == .unnecessary }

    private static func parJour(_ t: HKQuantityTypeIdentifier, _ u: HKUnit, _ o: HKStatisticsOptions, _ debut: Date) async throws -> [(String, Double)] {
        let auj = Calendar.current.startOfDay(for: .now), k = HKQuantityType(t)
        let q = HKStatisticsCollectionQueryDescriptor(predicate: .quantitySample(type: k, predicate: HKQuery.predicateForSamples(withStart: debut, end: nil)), options: o, anchorDate: auj, intervalComponents: DateComponents(day: 1))
        let r = try await q.result(for: s); var l: [(String, Double)] = []
        r.enumerateStatistics(from: debut, to: .now) { x, _ in
            if let v = (o == .cumulativeSum ? x.sumQuantity() : x.averageQuantity())?.doubleValue(for: u), v > 0 { l.append((jour.string(from: x.startDate), v)) }
        }
        return l
    }
    /// secours sans Santé : le compteur de pas de l'iPhone garde sept jours
    private static func podometre() async -> [(String, Double)] {
        guard CMPedometer.isStepCountingAvailable() else { return [] }
        let p = CMPedometer(), cal = Calendar.current, auj = cal.startOfDay(for: .now); var l: [(String, Double)] = []
        for i in 0..<7 {
            let d = cal.date(byAdding: .day, value: -i, to: auj)!, f = min(Date(), cal.date(byAdding: .day, value: 1, to: d)!)
            let n: Double = await withCheckedContinuation { c in p.queryPedometerData(from: d, to: f) { x, _ in c.resume(returning: x?.numberOfSteps.doubleValue ?? 0) } }
            if n > 0 { l.append((jour.string(from: d), n)) }
        }
        return l
    }
    static func lire() async throws -> [String: Any] {
        let cal = Calendar.current, auj = cal.startOfDay(for: .now), debut = cal.date(byAdding: .day, value: -13, to: auj)!
        var d: [String: Any] = [:], pas: [(String, Double)] = [], autres: [[String: Any]] = [], source = "sante"
        func plus(_ k: String, _ l: [(String, Double)]) { for (j, v) in l { autres.append(["k": k, "j": j, "v": (v * 10).rounded() / 10]) } }
        if HKHealthStore.isHealthDataAvailable() {
            do { try await autoriser() } catch { source = "podometre"; d["note"] = error.localizedDescription }
            pas = (try? await parJour(.stepCount, .count(), .cumulativeSum, debut)) ?? []
            plus("actives", (try? await parJour(.activeEnergyBurned, .kilocalorie(), .cumulativeSum, debut)) ?? [])
            plus("distance", (try? await parJour(.distanceWalkingRunning, .meterUnit(with: .kilo), .cumulativeSum, debut)) ?? [])
            plus("fcrepos", (try? await parJour(.restingHeartRate, HKUnit.count().unitDivided(by: .minute()), .discreteAverage, debut)) ?? [])
            plus("vfc", (try? await parJour(.heartRateVariabilitySDNN, .secondUnit(with: .milli), .discreteAverage, debut)) ?? [])
            plus("sommeil", (try? await nuits(debut)) ?? [])
            if let w = try? await HKSampleQueryDescriptor(predicates: [.workout(HKQuery.predicateForSamples(withStart: debut, end: nil))], sortDescriptors: [SortDescriptor(\.endDate)], limit: 100).result(for: s) {
                var m: [String: Double] = [:]; for x in w { m[jour.string(from: x.startDate), default: 0] += x.duration / 60 }
                plus("sport", m.map { ($0.key, $0.value) })
            }
            if let p = try? await HKSampleQueryDescriptor(predicates: [.quantitySample(type: poids)], sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1).result(for: s).first {
                d["poids"] = ["j": jour.string(from: p.endDate), "v": p.quantity.doubleValue(for: .gramUnit(with: .kilo))] as [String: Any]
            }
        }
        if pas.isEmpty { pas = await podometre(); if !pas.isEmpty { source = "podometre" } }
        d["pas"] = pas.map { ["j": $0.0, "v": Int($0.1)] as [String: Any] }; d["autres"] = autres; d["source"] = source
        return d
    }
    /// minutes dormies, rangées au jour du réveil ; montre et iPhone peuvent noter la même nuit, on fusionne les plages
    private static func nuits(_ debut: Date) async throws -> [(String, Double)] {
        let l = try await HKSampleQueryDescriptor(predicates: [.categorySample(type: sommeil, predicate: HKQuery.predicateForSamples(withStart: debut, end: nil))], sortDescriptors: [SortDescriptor(\.startDate)], limit: 4000).result(for: s)
        let dort = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue)); var m: [String: Double] = [:], fin = Date.distantPast
        for x in l where dort.contains(x.value) {
            let a = max(x.startDate, fin); guard x.endDate > a else { continue }
            // avant 18 h : la nuit qui finit ce jour-là ; après : celle du lendemain
            m[jour.string(from: x.endDate.addingTimeInterval(6 * 3600)), default: 0] += x.endDate.timeIntervalSince(a) / 60; fin = x.endDate
        }
        return m.map { ($0.key, $0.value) }
    }
    static func noterPoids(_ v: Double, _ j: String) async throws {
        guard (35...250).contains(v), let d = jour.date(from: j) else { throw Erreur.texte("Poids non valable.") }
        let q = Calendar.current.isDateInToday(d) ? Date() : d.addingTimeInterval(8 * 3600)
        try await s.save(HKQuantitySample(type: poids, quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: v), start: q, end: q))
    }
}
