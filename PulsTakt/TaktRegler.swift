import Foundation

/// Regelt den Schritt-Takt (Schritte pro Minute) nach dem Puls.
///
/// Fein:  PI-Regler verstellt den Takt um höchstens ±`bereich` um den Grundtakt.
/// Grob:  Reicht das nicht, schaltet er auf Gehen um, bis der Puls unten ist.
///
/// Reine Rechenlogik ohne Apple-Frameworks. `schritt` wird 1x pro Sekunde aufgerufen.
struct TaktRegler {

    enum Phase: String { case einlaufen = "Einlaufen", joggen = "Joggen", gehen = "Gehen" }

    struct Einstellungen {
        var zielPuls = 148.0          // bpm
        var grundTakt = 156.0         // Schritte/min (156 = 2.6 Hz)
        var gehTakt = 112.0           // Schritte/min
        var bereich = 12.0            // max. Abweichung vom Grundtakt
        var gehenAb = 12.0            // so viel über Ziel -> Gehen
        var joggenAb = 14.0           // so viel unter Ziel -> wieder joggen

        // PI-Regler für den Takt
        var kp = 0.8                  // Schritte/min pro bpm
        var tn = 60.0                 // Nachstellzeit in s
        // Der D-Anteil macht den Takt nur unruhig. Der Puls-Trend wird darum
        // für den Entscheid «Gehen» benutzt: Puls, der in `vorschau` s zu erwarten ist.
        var vorschau = 20.0           // s
        var totband = 2.0             // bpm
        var maxAenderung = 0.3        // Schritte/min pro Sekunde

        var maxEinlaufen = 300.0      // s
        var minGehen = 60.0           // s
        var schonzeit = 45.0          // s nach Gehpause ohne Beschleunigen
        var pulsVeraltetNach = 20.0   // s
    }

    var e: Einstellungen
    private(set) var phase: Phase = .einlaufen
    private(set) var takt: Double
    private(set) var pulsGefiltert: Double?
    private(set) var pulsFehlt = true
    /// Der Takt ist am unteren Anschlag und der Puls trotzdem zu hoch.
    private(set) var amAnschlag = false

    private var rohwerte: [Double] = []
    private var steigung = 0.0        // bpm pro s, geglättet
    private var iAnteil = 0.0
    private var alter = Double.infinity
    private var zeitInPhase = 0.0
    private var zeitZuHoch = 0.0
    private var zeitAnschlag = 0.0
    private var schonRest = 0.0

    init(_ e: Einstellungen) {
        self.e = e
        takt = e.grundTakt
    }

    /// Neuer Messwert vom Sensor.
    mutating func messwert(_ bpm: Double) {
        guard bpm > 35, bpm < 230 else { return }
        if alter > 60 { rohwerte.removeAll(); pulsGefiltert = nil; steigung = 0 }
        rohwerte.append(bpm)
        if rohwerte.count > 5 { rohwerte.removeFirst() }
        alter = 0
    }

    /// `schrittfrequenz`: gemessene Schritte/min, nil = unbekannt.
    mutating func schritt(dt: Double, schrittfrequenz: Double?) {
        alter += dt
        zeitInPhase += dt
        schonRest = max(0, schonRest - dt)
        pulsFehlt = alter > e.pulsVeraltetNach

        // Ohne aktuellen Puls: Takt einfrieren, nicht blind weiterregeln.
        guard !pulsFehlt, let puls = filtern(dt) else {
            zeitZuHoch = 0; zeitAnschlag = 0; amAnschlag = false
            return
        }

        if phase == .gehen {
            if zeitInPhase >= e.minGehen, puls <= e.zielPuls - e.joggenAb {
                wechsle(.joggen)
                iAnteil = max(-e.bereich, min(iAnteil, 0) - 2)   // etwas ruhiger weiter
                takt = e.grundTakt + iAnteil
                schonRest = e.schonzeit
            }
            return
        }

        // Sicherung: deutlich zu hoch -> gehen
        let erwartet = puls + max(0, steigung) * e.vorschau
        zeitZuHoch = erwartet > e.zielPuls + e.gehenAb ? zeitZuHoch + dt : 0
        amAnschlag = takt <= e.grundTakt - e.bereich + 0.5 && puls > e.zielPuls + 5
        zeitAnschlag = amAnschlag ? zeitAnschlag + dt : 0
        if zeitZuHoch >= 15 || zeitAnschlag >= 90 {
            wechsle(.gehen)
            takt = e.gehTakt
            return
        }

        if phase == .einlaufen, puls >= e.zielPuls - 8 || zeitInPhase >= e.maxEinlaufen {
            wechsle(.joggen)
        }

        // Regelabweichung mit Totband (positiv = Puls zu tief)
        let roh = e.zielPuls - puls
        let fehler = abs(roh) <= e.totband ? 0 : roh - (roh > 0 ? e.totband : -e.totband)

        let ohneBeschleunigen = phase == .einlaufen || schonRest > 0
        let oben = ohneBeschleunigen ? min(0, iAnteil) : e.bereich
        let u = e.kp * fehler + iAnteil

        // I-Anteil nur, wenn der Läufer dem Takt folgt und kein Anschlag erreicht ist
        let folgt = schrittfrequenz.map { abs($0 - takt) < 10 } ?? true
        let imAnschlag = (u >= oben && fehler > 0) || (u <= -e.bereich && fehler < 0)
        if folgt, !imAnschlag, e.tn > 0 {
            iAnteil += e.kp / e.tn * fehler * dt
            iAnteil = max(-e.bereich, min(e.bereich, iAnteil))
        }

        let soll = e.grundTakt + max(-e.bereich, min(oben, u))
        let schrittweite = e.maxAenderung * dt
        takt += max(-schrittweite, min(schrittweite, soll - takt))
    }

    private mutating func wechsle(_ neu: Phase) {
        phase = neu
        zeitInPhase = 0; zeitZuHoch = 0; zeitAnschlag = 0; amAnschlag = false
    }

    /// Median über 5 Werte gegen Ausreisser, danach Tiefpass (8 s).
    private mutating func filtern(_ dt: Double) -> Double? {
        guard !rohwerte.isEmpty else { return nil }
        let median = rohwerte.sorted()[rohwerte.count / 2]
        guard let alt = pulsGefiltert else { pulsGefiltert = median; return median }
        let neu = alt + (median - alt) * min(1, dt / 8)
        steigung += ((neu - alt) / dt - steigung) * min(1, dt / 10)
        pulsGefiltert = neu
        return neu
    }
}
