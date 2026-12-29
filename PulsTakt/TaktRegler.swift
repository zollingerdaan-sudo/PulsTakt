import Foundation

/// Regelt den Schritt-Takt (Schritte pro Minute) nach dem Puls.
///
/// Still: Solange Puls und Vorhersage im guten Bereich sind, gibt es keinen Ton.
/// Fein:  Sonst verstellt ein PI-Regler den Takt um höchstens ±`bereich` um den Grundtakt.
/// Grob:  Reicht das nicht, schaltet er auf Gehen um, bis der Puls unten ist.
///
/// Reine Rechenlogik ohne Apple-Frameworks. `schritt` wird 1x pro Sekunde aufgerufen.
struct TaktRegler {

    enum Phase: String { case einlaufen = "Einlaufen", joggen = "Joggen", gehen = "Gehen", schnell = "Schnell" }

    struct Einstellungen {
        var zielPuls = 148.0          // bpm
        var grundTakt = 156.0         // Schritte/min (156 = 2.6 Hz)
        var gehTakt = 112.0           // Schritte/min
        var bereich = 12.0            // max. Abweichung vom Grundtakt
        var gehenAb = 14.0            // so viel über Ziel -> Gehen
        var joggenAb = 8.0            // so viel unter Ziel -> wieder joggen

        // PI-Regler für den Takt
        var kp = 0.8                  // Schritte/min pro bpm
        var tn = 60.0                 // Nachstellzeit in s
        var gewichtVorhersage = 0.5   // Regelgrösse = Mischung aus Puls und Vorhersage

        // Ton: an, sobald der Puls daneben ist, aus, wenn er wieder passt (Hysterese)
        var tonAnOben = 7.0           // bpm über Ziel
        var tonAusOben = 3.0
        var tonAnUnten = 12.0         // bpm unter Ziel
        var tonAusUnten = 6.0
        var tonVerzoegerung = 8.0     // s
        var startTon = 30.0           // s Takt als Tempo-Hilfe am Anfang
        var gehTon = 10.0             // s Gehtakt nach dem Umschalten
        var totband = 2.0             // bpm
        var maxAenderung = 0.3        // Schritte/min pro Sekunde

        var maxEinlaufen = 300.0      // s
        var minGehen = 40.0           // s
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

    /// Soll der Takt gerade zu hören sein?
    private(set) var tonAn = true
    private(set) var steht = false
    private(set) var bergauf = false
    private var vorgegeben = false    // Phase kommt vom Intervallplan
    private var gehSperre = 0.0       // s ohne Gehpause nach einem schnellen Stück
    private var zeitTonWechsel = 0.0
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
    /// `vorhersage`: erwarteter Puls in 40 s, nil = Trend verwenden.
    mutating func schritt(dt: Double, schrittfrequenz: Double?, vorhersage: Double? = nil, lage: Lage = Lage()) {
        alter += dt
        pulsFehlt = alter > e.pulsVeraltetNach
        let aktuell = pulsFehlt ? nil : filtern(dt)

        // Stehen (Ampel, Schuhe binden): sofort still, alle Zeiten anhalten
        if lage.steht {
            steht = true; tonAn = false
            zeitZuHoch = 0; zeitAnschlag = 0; zeitTonWechsel = 0; amAnschlag = false
            return
        }
        if steht { steht = false; schonRest = max(schonRest, e.schonzeit) }

        zeitInPhase += dt
        schonRest = max(0, schonRest - dt)
        gehSperre = max(0, gehSperre - dt)
        bergauf = lage.steigung > (bergauf ? 2 : 4)

        switch lage.betrieb {
        case .schnell(let ziel):
            if phase != .schnell {
                if phase == .gehen { takt = e.grundTakt }
                wechsle(.schnell); vorgegeben = true
            }
            tonAn = true
            takt += max(-dt, min(dt, ziel - takt))
            return
        case .gehen:
            if !(phase == .gehen && vorgegeben) { wechsle(.gehen); vorgegeben = true; takt = e.gehTakt }
            tonAn = zeitInPhase <= e.gehTon
            return
        case .normal:
            if vorgegeben {
                wechsle(.joggen); vorgegeben = false
                takt = e.grundTakt; iAnteil = 0; tonAn = false
                schonRest = e.schonzeit; gehSperre = 60
            }
        }

        // Ohne aktuellen Puls: Takt einfrieren, nicht blind weiterregeln.
        guard let puls = aktuell else {
            if zeitInPhase > e.startTon { tonAn = false }
            zeitZuHoch = 0; zeitAnschlag = 0; amAnschlag = false
            return
        }

        if phase == .gehen {
            tonAn = zeitInPhase <= e.gehTon
            if zeitInPhase >= e.minGehen, puls <= e.zielPuls - e.joggenAb {
                wechsle(.joggen)
                iAnteil = max(-e.bereich, min(iAnteil, 0) - 2)   // etwas ruhiger weiter
                takt = e.grundTakt + iAnteil
                schonRest = e.schonzeit
                tonAn = false
            }
            return
        }

        // Sicherung: deutlich zu hoch -> gehen
        // Gehen nur, wenn auch der Puls selbst schon über dem Ziel ist, nicht allein auf Verdacht.
        let erwartet = vorhersage ?? puls + max(-15, min(15, steigung * 20))
        let gehen = puls > e.zielPuls + e.gehenAb || (puls > e.zielPuls + 5 && erwartet > e.zielPuls + e.gehenAb)
        zeitZuHoch = gehen && gehSperre == 0 ? zeitZuHoch + dt : 0
        amAnschlag = takt <= e.grundTakt - e.bereich + 0.5 && puls > e.zielPuls + 5
        zeitAnschlag = amAnschlag ? zeitAnschlag + dt : 0
        if zeitZuHoch >= 15 || zeitAnschlag >= 90 {
            wechsle(.gehen)
            takt = e.gehTakt
            tonAn = true
            return
        }

        if phase == .einlaufen, puls >= e.zielPuls - 8 || zeitInPhase >= e.maxEinlaufen {
            wechsle(.joggen)
        }

        // Regelgrösse: Mischung aus jetzigem und erwartetem Puls
        let mix = puls + e.gewichtVorhersage * (erwartet - puls)
        tonPruefen(mix - e.zielPuls, dt: dt, schrittfrequenz: schrittfrequenz)
        guard tonAn else { return }

        // Regelabweichung mit Totband (positiv = Puls zu tief)
        let roh = e.zielPuls - mix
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

        let berg = bergauf ? min(6, lage.steigung - 2) : 0        // bergauf früher bremsen
        let soll = e.grundTakt + max(-e.bereich, min(oben, u - berg))
        let schrittweite = e.maxAenderung * dt
        takt += max(-schrittweite, min(schrittweite, soll - takt))
    }

    /// `daneben`: Abweichung vom Ziel in bpm, positiv = zu hoch.
    private mutating func tonPruefen(_ daneben: Double, dt: Double, schrittfrequenz: Double?) {
        if phase == .einlaufen, zeitInPhase <= e.startTon { tonAn = true; return }
        // Zu tief zählt beim Einlaufen und direkt nach einer Gehpause nicht.
        let tiefZaehlt = phase == .joggen && schonRest == 0 && !bergauf
        let soll = tonAn
            ? daneben > e.tonAusOben || (tiefZaehlt && daneben < -e.tonAusUnten)
            : daneben > e.tonAnOben - (bergauf ? 3 : 0) || (tiefZaehlt && daneben < -e.tonAnUnten)
        zeitTonWechsel = soll == tonAn ? 0 : zeitTonWechsel + dt
        guard zeitTonWechsel >= e.tonVerzoegerung else { return }
        zeitTonWechsel = 0
        tonAn = soll
        if soll {
            // Beim eigenen Schritt abholen statt bei einem fremden Takt
            let eigen = max(-e.bereich, min(e.bereich, (schrittfrequenz ?? takt) - e.grundTakt))
            takt = e.grundTakt + eigen
            iAnteil = eigen
        }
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
