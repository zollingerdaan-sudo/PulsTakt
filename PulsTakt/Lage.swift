import Foundation

/// Was der Läufer gerade tut und was vorgegeben ist.
struct Lage {
    enum Betrieb: Equatable { case normal, schnell(takt: Double), gehen }
    var steht = false
    var steigung = 0.0            // %, positiv = bergauf
    var betrieb = Betrieb.normal
}

/// Erkennt Stehenbleiben an der Bewegung des iPhones (Mittel der Beschleunigung in g).
struct Stehmelder {
    private(set) var steht = false
    private var zeit = 0.0

    mutating func neu(bewegung: Double, dt: Double) {
        let wechsel = steht ? bewegung > 0.15 : bewegung < 0.08
        zeit = wechsel ? zeit + dt : 0
        if zeit >= (steht ? 1.5 : 3) { steht.toggle(); zeit = 0 }
    }
}

/// Steigung in % aus Barometer-Höhe und gelaufener Strecke der letzten 20 s.
struct Steigungsmesser {
    private var hoehen: [Double] = [], wege: [Double] = []
    private(set) var prozent = 0.0

    /// Einmal pro Sekunde.
    mutating func neu(hoehe: Double, tempo: Double) {
        hoehen.append(hoehe); wege.append(tempo)
        if hoehen.count > 21 { hoehen.removeFirst(); wege.removeFirst() }
        guard hoehen.count == 21 else { return }
        let weg = wege.dropFirst().reduce(0, +)
        guard weg > 15 else { prozent = 0; return }
        // je 3 Werte mitteln gegen Rauschen (Wind, Türen)
        let h = (hoehen.suffix(3).reduce(0, +) - hoehen.prefix(3).reduce(0, +)) / 3
        prozent = max(-25, min(25, h / (weg * 18 / 20) * 100))
    }
}
