import Foundation
import HealthKit

/// Lecture seule : les pas des 14 derniers jours (montre et iPhone sans doublon) et le dernier poids.
enum Sante {
    static func lire() async throws -> [String: Any] {
        guard HKHealthStore.isHealthDataAvailable() else { throw Erreur.texte("Santé n’est pas disponible.") }
        let s = HKHealthStore(), pas = HKQuantityType(.stepCount), poids = HKQuantityType(.bodyMass)
        try await s.requestAuthorization(toShare: [], read: [pas, poids])
        let cal = Calendar.current, auj = cal.startOfDay(for: .now), debut = cal.date(byAdding: .day, value: -13, to: auj)!
        let q = HKStatisticsCollectionQueryDescriptor(predicate: .quantitySample(type: pas, predicate: HKQuery.predicateForSamples(withStart: debut, end: nil)), options: .cumulativeSum, anchorDate: auj, intervalComponents: DateComponents(day: 1))
        let r = try await q.result(for: s), f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        var l: [[String: Any]] = []
        r.enumerateStatistics(from: debut, to: .now) { x, _ in if let v = x.sumQuantity()?.doubleValue(for: .count()), v > 0 { l.append(["j": f.string(from: x.startDate), "v": Int(v)]) } }
        let p = try await HKSampleQueryDescriptor(predicates: [.quantitySample(type: poids)], sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1).result(for: s).first
        var d: [String: Any] = ["pas": l]
        if let p { d["poids"] = ["j": f.string(from: p.endDate), "v": p.quantity.doubleValue(for: .gramUnit(with: .kilo))] }
        return d
    }
}
