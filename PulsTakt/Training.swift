import Foundation
import HealthKit

/// Startet ein Health-Training auf dem iPhone. Nur solange eines läuft, schaltet iOS den
/// Pulssensor der AirPods Pro 3 ein und liefert die Werte live, auch bei gesperrtem Bildschirm.
final class Training: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {

    enum Fehler: LocalizedError {
        case nichtVerfuegbar, berechtigungFehlt
        var errorDescription: String? {
            switch self {
            case .nichtVerfuegbar: return "Apple Health ist auf diesem Gerät nicht verfügbar."
            case .berechtigungFehlt:
                return "Der App fehlt die Health-Berechtigung. Sie muss mit Impactor installiert werden, nicht mit Sideloadly."
            }
        }
    }

    /// Beide werden auf dem Haupt-Thread aufgerufen.
    var beiPuls: ((Double) -> Void)?
    var beiFehler: ((String) -> Void)?

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var letzteMessung = Date.distantPast
    private var beginn = Date()
    private let pulsTyp = HKQuantityType(.heartRate)

    func start() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw Fehler.nichtVerfuegbar }
        do {
            try await store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [pulsTyp])
        } catch {
            if error.localizedDescription.contains("entitlement") { throw Fehler.berechtigungFehlt }
            throw error
        }

        let konfig = HKWorkoutConfiguration()
        konfig.activityType = .running
        konfig.locationType = .outdoor

        let session = try HKWorkoutSession(healthStore: store, configuration: konfig)
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: konfig)
        session.delegate = self
        builder.delegate = self
        self.session = session
        self.builder = builder
        letzteMessung = .distantPast
        beginn = Date()

        session.startActivity(with: beginn)
        do {
            try await builder.beginCollection(at: beginn)
        } catch {
            stopp()
            throw error
        }
    }

    /// Stoppt das Training. Aufgeräumt wird, sobald iOS den Stopp bestätigt.
    func stopp() {
        session?.stopActivity(with: Date())
        session = nil
        builder = nil
    }

    // MARK: HKLiveWorkoutBuilderDelegate

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        guard collectedTypes.contains(pulsTyp),
              let statistik = workoutBuilder.statistics(for: pulsTyp),
              let menge = statistik.mostRecentQuantity() else { return }
        let bpm = menge.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        let zeit = statistik.mostRecentQuantityDateInterval()?.end ?? Date()
        DispatchQueue.main.async {
            guard zeit > self.letzteMessung else { return }   // nur neue Messwerte
            self.letzteMessung = zeit
            self.beiPuls?(bpm)
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    // MARK: HKWorkoutSessionDelegate

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        guard toState == .stopped else { return }
        let builder = workoutSession.associatedWorkoutBuilder()
        let kurz = date.timeIntervalSince(beginn) < 180      // Tests nicht in Health speichern
        Task {
            do {
                try await builder.endCollection(at: date)
                if kurz { builder.discardWorkout() } else { _ = try await builder.finishWorkout() }
            } catch {
                self.melde("Training nicht in Health gespeichert: \(error.localizedDescription)")
            }
            workoutSession.end()
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        melde("Puls-Messung gestoppt: \(error.localizedDescription)")
    }

    private func melde(_ text: String) {
        DispatchQueue.main.async { self.beiFehler?(text) }
    }
}
