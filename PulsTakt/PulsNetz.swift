import Foundation

/// Kleines neuronales Netz (15 -> 16 -> 8 -> 1, tanh). Sagt voraus, um wie viel
/// sich der Puls in den nächsten 40 s ändert (Ausgang in 10 bpm).
struct PulsNetz: Codable {
    static let schichten = [15, 16, 8, 1]
    static var anzahl: Int {
        zip(schichten, schichten.dropFirst()).reduce(0) { $0 + ($1.0 + 1) * $1.1 }
    }

    var gewichte: [Double]

    func ausgang(_ x: [Double]) -> Double { vorwaerts(x).last![0] }

    private func vorwaerts(_ x: [Double]) -> [[Double]] {
        var werte = [x]
        var o = 0
        let s = Self.schichten
        for l in 1..<s.count {
            let ein = werte[l - 1], n = s[l - 1]
            var aus = [Double](repeating: 0, count: s[l])
            for j in 0..<s[l] {
                var summe = gewichte[o + n]           // Bias
                for i in 0..<n { summe += gewichte[o + i] * ein[i] }
                aus[j] = l == s.count - 1 ? summe : tanh(summe)
                o += n + 1
            }
            werte.append(aus)
        }
        return werte
    }

    /// Gradient des Huber-Fehlers. Liefert den Fehler (Ausgang - Ziel).
    @discardableResult
    func gradient(_ x: [Double], ziel: Double, in g: inout [Double]) -> Double {
        let w = vorwaerts(x), s = Self.schichten
        let fehler = w.last![0] - ziel
        var delta = [max(-1, min(1, fehler))]
        var o = gewichte.count
        for l in stride(from: s.count - 1, to: 0, by: -1) {
            let n = s[l - 1]
            o -= (n + 1) * s[l]
            var davor = [Double](repeating: 0, count: n)
            for j in 0..<s[l] {
                let b = o + j * (n + 1)
                for i in 0..<n {
                    g[b + i] += delta[j] * w[l - 1][i]
                    davor[i] += delta[j] * gewichte[b + i]
                }
                g[b + n] += delta[j]
            }
            if l > 1 { for i in 0..<n { davor[i] *= 1 - w[l - 1][i] * w[l - 1][i] } }
            delta = davor
        }
        return fehler
    }
}

/// Sammelt die Messwerte und bildet daraus die Eingänge des Netzes.
struct Verlaufsdaten {
    private var puls: [Double] = [], takt: [Double] = [], tempo: [Double] = [], hoehe: [Double] = []
    private(set) var sekunden = 0
    // Langsame Mittel (ca. 5 min): Was ist für DIESE Person bei diesem Lauf normal?
    private var pulsLang = 0.0, tempoLang = 0.0, taktLang = 0.0

    /// Einmal pro Sekunde. `tempo` in m/s, `hoehe` in m relativ zum Start.
    mutating func neu(puls p: Double, takt t: Double, tempo v: Double, hoehe h: Double) {
        sekunden += 1
        let a = max(1 / 300, 1 / Double(sekunden))
        pulsLang += (p - pulsLang) * a
        if v > 0.5 { tempoLang += (v - tempoLang) * a; taktLang += (t - taktLang) * a }
        func rein(_ a: inout [Double], _ x: Double) { a.append(x); if a.count > 60 { a.removeFirst() } }
        rein(&puls, p); rein(&takt, t); rein(&tempo, v); rein(&hoehe, h)
    }

    /// `zielwert`: wohin der Puls laut Formmodell strebt, `tagesform`: Abweichung heute in bpm.
    func eingaenge(zielwert: Double?, tagesform: Double) -> [Double]? {
        guard puls.count >= 30, let p = puls.last, let h = hoehe.last else { return nil }
        func mittel(_ a: [Double], _ n: Int) -> Double { let s = a.suffix(n); return s.reduce(0, +) / Double(s.count) }
        let x = [(p - 150) / 25,
                 (p - puls[puls.count - 20]) / 10,
                 (p - mittel(puls, 60)) / 10,
                 (mittel(takt, 15) - 150) / 20,
                 (mittel(takt, 60) - 150) / 20,
                 (mittel(tempo, 15) - 2.2) / 0.6,
                 (mittel(tempo, 60) - 2.2) / 0.6,
                 (h - hoehe[hoehe.count - 20]) / 2,
                 (h - hoehe[0]) / 4,
                 Double(min(sekunden, 3600)) / 1800 - 1,
                 (p - pulsLang) / 15,
                 (mittel(tempo, 15) - tempoLang) / 0.5,
                 (mittel(takt, 15) - taktLang) / 15,
                 zielwert.map { ($0 - p) / 15 } ?? 0,
                 tagesform / 8]
        return x.map { max(-3, min(3, $0)) }
    }
}

/// Das Netz samt Lernen aus den eigenen Läufen.
struct Lernmodell: Codable {
    struct Beispiel: Codable { var x: [Double]; var y: Double }
    struct Lauf: Codable { var datum: Date; var fehlerTrend: Double; var fehlerStart: Double; var fehlerEigen: Double; var beispiele: [Beispiel] }

    static let horizont = 40
    static let maxLaeufe = 10

    /// Nach Änderungen am Training erhöhen, dann beginnt das Lernen neu.
    static let aktuelleVersion = 4
    private(set) var version = Lernmodell.aktuelleVersion

    private(set) var eigen: PulsNetz
    private(set) var laeufe: [Lauf] = []

    init() { eigen = PulsNetz(gewichte: StartGewichte.werte) }
    init(gewichte: [Double]) { eigen = PulsNetz(gewichte: gewichte) }

    // Laufender Lauf (wird nicht gespeichert)
    private var offen: [(zeit: Int, puls: Double, x: [Double], trend: Double, start: Double, eigen: Double)] = []
    private var neue: [Beispiel] = []
    private var letzteLage = 0
    private var summeTrend = 0.0, summeStart = 0.0, summeEigen = 0.0
    private var zufall: UInt64 = 88172645463325252
    private var ziehen: [Double] = []           // aufsummierte Gewichte der früheren Läufe
    private enum CodingKeys: String, CodingKey { case version, eigen, laeufe }

    enum Quelle: String { case mischung = "Startnetz + Trend", trend = "einfacher Trend", start = "Startnetz", eigen = "dein Netz" }

    /// Benutzt wird, was in den letzten 3 Läufen am besten getroffen hat.
    /// Vor dem ersten Lauf vorsichtig: Mittel aus Startnetz und einfachem Trend.
    var quelle: Quelle {
        let l = laeufe.suffix(3)
        guard !l.isEmpty else { return .mischung }
        // Der neuste Lauf zählt am meisten (1 : 2 : 3)
        func summe(_ f: (Lauf) -> Double) -> Double { l.enumerated().reduce(0) { $0 + Double($1.offset + 1) * f($1.element) } }
        let werte: [(Quelle, Double)] = [(.eigen, summe { $0.fehlerEigen }), (.start, summe { $0.fehlerStart }),
                                         (.trend, summe { $0.fehlerTrend })]
        return werte.min { $0.1 < $1.1 }!.0
    }

    /// Einfacher Trend: Anstieg der letzten 20 s fortgesetzt (in 10 bpm).
    static func trend(_ x: [Double]) -> Double { 0.75 * x[1] }

    mutating func laufBeginnt(am datum: Date) {
        offen = []; neue = []; summeTrend = 0; summeStart = 0; summeEigen = 0
        // Neuere Läufe werden beim Üben öfter gezogen, der laufende (Gewicht 1) am meisten
        var s = 0.0
        ziehen = laeufe.map { s += Formmodell.gewicht($0.datum, bei: datum); return s }
    }

    /// Einmal pro Sekunde mit aktuellem Puls. Liefert den erwarteten Puls in 40 s.
    /// `lage`: 0 joggen, 1 gehen, 2 stehen, 3 schnell. Wechselt sie, werden offene
    /// Vorhersagen verworfen: Das Netz soll lernen, was passiert, wenn man SO weitermacht.
    mutating func schritt(zeit: Int, puls: Double, eingaenge x: [Double]?, lage: Int, start: PulsNetz) -> Double? {
        if lage != letzteLage { offen = []; letzteLage = lage }
        while let o = offen.first, zeit - o.zeit >= Self.horizont {
            offen.removeFirst()
            guard zeit - o.zeit <= Self.horizont + 3 else { continue }
            let y = max(-4, min(4, (puls - o.puls) / 10))
            summeTrend += abs(o.trend - y); summeStart += abs(o.start - y); summeEigen += abs(o.eigen - y)
            neue.append(Beispiel(x: o.x, y: y))
            lerne()
        }
        guard let x else { return nil }
        let t = Self.trend(x), a = start.ausgang(x), b = eigen.ausgang(x)
        if zeit % 5 == 0 { offen.append((zeit, puls, x, t, a, b)) }
        let wahl: Double
        switch quelle {
        case .mischung: wahl = (t + a) / 2
        case .trend: wahl = t
        case .start: wahl = a
        case .eigen: wahl = b
        }
        return puls + max(-30, min(30, 10 * wahl))
    }

    /// Kopie mit dem bisherigen Lauf, zum Sichern, falls die App vor dem Stopp beendet wird.
    func zwischenstand(am datum: Date) -> Lernmodell {
        var k = self
        k.laufEndet(am: datum, nacharbeiten: false)
        return k
    }

    mutating func laufEndet(am datum: Date, nacharbeiten: Bool = true) {
        guard neue.count >= 60 else { laufBeginnt(am: datum); return }      // unter ~5 min nicht werten
        let n = Double(neue.count) / 10
        laeufe.append(Lauf(datum: datum, fehlerTrend: summeTrend / n, fehlerStart: summeStart / n, fehlerEigen: summeEigen / n, beispiele: neue))
        if laeufe.count > Self.maxLaeufe { laeufe.removeFirst() }
        var s = 0.0
        ziehen = laeufe.map { s += Formmodell.gewicht($0.datum, bei: datum); return s }
        if nacharbeiten { for _ in 0..<(neue.count * 3) { lerne() } }
        laufBeginnt(am: datum)
    }

    /// Ein kleiner Lernschritt: neuestes Beispiel plus 7 zufällige aus den letzten Läufen.
    private mutating func lerne() {
        guard let letztes = neue.last else { return }
        var g = [Double](repeating: 0, count: eigen.gewichte.count)
        eigen.gradient(letztes.x, ziel: letztes.y, in: &g)
        for _ in 0..<7 {
            let z = Double(naechste() % 1_000_000) / 1_000_000 * ((ziehen.last ?? 0) + 1)
            let k = ziehen.firstIndex { z < $0 }
            let quelle = k.map { laeufe[$0].beispiele } ?? neue
            let b = quelle[Int(naechste() % UInt64(quelle.count))]
            eigen.gradient(b.x, ziel: b.y, in: &g)
        }
        let start = StartGewichte.werte
        for i in g.indices {
            eigen.gewichte[i] -= 0.01 * max(-1, min(1, g[i] / 8))
            // sanft zum Startnetz ziehen, damit es sich nicht verrennt
            if start.count == g.count { eigen.gewichte[i] += 0.0002 * (start[i] - eigen.gewichte[i]) }
        }
    }

    private mutating func naechste() -> UInt64 {
        zufall ^= zufall << 13; zufall ^= zufall >> 7; zufall ^= zufall << 17
        return zufall
    }
}
