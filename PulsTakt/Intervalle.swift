import Foundation

struct Intervallplan: Codable, Equatable {
    var aktiv = false
    var einlaufen = 300.0         // s
    var anzahl = 4
    var schnell = 120.0           // s
    var locker = 120.0            // s
    var auslaufen = 300.0         // s
    var plusTakt = 10.0           // Schritte/min über dem Grundtakt
    var maxPuls = 180.0           // darüber endet das schnelle Stück früher
    var pauseGehen = false

    var dauer: Double { einlaufen + Double(anzahl) * schnell + Double(max(0, anzahl - 1)) * locker + auslaufen }
}

/// Läuft durch den Plan. Reine Logik, 1x pro Sekunde aufrufen.
struct Intervalluhr {
    enum Abschnitt: Equatable {
        case einlaufen, schnell(Int), locker(Int), auslaufen, fertig
        var istLocker: Bool { if case .locker = self { return true }; return false }
    }
    enum Ereignis: Equatable { case beginnt(Abschnitt), gleichSchnell, pulsZuHoch }

    let plan: Intervallplan
    private(set) var abschnitt: Abschnitt
    private(set) var rest: Double
    private var zuHoch = 0.0

    init(_ plan: Intervallplan) {
        self.plan = plan
        abschnitt = plan.einlaufen > 0 ? .einlaufen : .schnell(1)
        rest = plan.einlaufen > 0 ? plan.einlaufen : plan.schnell
    }

    mutating func schritt(dt: Double, steht: Bool, puls: Double?) -> [Ereignis] {
        if abschnitt == .fertig { return [] }
        var e: [Ereignis] = []
        if case .schnell = abschnitt {
            zuHoch = !steht && (puls ?? 0) > plan.maxPuls ? zuHoch + dt : 0
            if zuHoch >= 8 { e.append(.pulsZuHoch); weiter(); return e + [.beginnt(abschnitt)] }
        }
        // An der Ampel steht die Uhr, ausser in der Erholung: Dort darf man stehen.
        if steht { if case .locker = abschnitt {} else { return e } }
        let vorher = rest
        rest -= dt
        if vorher > 5, rest <= 5, naechsterIstSchnell { e.append(.gleichSchnell) }
        if rest <= 0 { weiter(); e.append(.beginnt(abschnitt)) }
        return e
    }

    private var naechsterIstSchnell: Bool {
        switch abschnitt { case .einlaufen, .locker: return true; default: return false }
    }

    private mutating func weiter() {
        zuHoch = 0
        switch abschnitt {
        case .einlaufen: abschnitt = .schnell(1); rest = plan.schnell
        case .schnell(let n) where n < plan.anzahl: abschnitt = .locker(n); rest = plan.locker
        case .schnell: abschnitt = plan.auslaufen > 0 ? .auslaufen : .fertig; rest = plan.auslaufen
        case .locker(let n): abschnitt = .schnell(n + 1); rest = plan.schnell
        case .auslaufen, .fertig: abschnitt = .fertig; rest = 0
        }
    }

    func betrieb(grundTakt: Double) -> Lage.Betrieb {
        switch abschnitt {
        case .schnell: return .schnell(takt: grundTakt + plan.plusTakt)
        case .locker: return plan.pauseGehen ? .gehen : .normal
        default: return .normal
        }
    }
}
