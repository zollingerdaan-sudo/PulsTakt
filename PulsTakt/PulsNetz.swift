import Foundation

/// Kleines neuronales Netz (10 -> 16 -> 8 -> 1, tanh). Sagt voraus, um wie viel
/// sich der Puls in den nächsten 40 s ändert (Ausgang in 10 bpm).
struct PulsNetz: Codable {
    static let schichten = [10, 16, 8, 1]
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

    /// Einmal pro Sekunde. `tempo` in m/s, `hoehe` in m relativ zum Start.
    mutating func neu(puls p: Double, takt t: Double, tempo v: Double, hoehe h: Double) {
        sekunden += 1
        func rein(_ a: inout [Double], _ x: Double) { a.append(x); if a.count > 60 { a.removeFirst() } }
        rein(&puls, p); rein(&takt, t); rein(&tempo, v); rein(&hoehe, h)
    }

    var eingaenge: [Double]? {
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
                 Double(min(sekunden, 3600)) / 1800 - 1]
        return x.map { max(-3, min(3, $0)) }
    }
}

/// Das Netz samt Lernen aus den eigenen Läufen.
struct Lernmodell: Codable {
    struct Beispiel: Codable { var x: [Double]; var y: Double }
    struct Lauf: Codable { var datum: Date; var fehlerStart: Double; var fehlerEigen: Double; var beispiele: [Beispiel] }

    static let horizont = 40
    static let maxLaeufe = 10

    private(set) var eigen: PulsNetz
    private(set) var laeufe: [Lauf] = []

    init() { eigen = PulsNetz(gewichte: StartGewichte.werte) }
    init(gewichte: [Double]) { eigen = PulsNetz(gewichte: gewichte) }

    // Laufender Lauf (wird nicht gespeichert)
    private var offen: [(zeit: Int, puls: Double, x: [Double], start: Double, eigen: Double)] = []
    private var neue: [Beispiel] = []
    private var summeStart = 0.0, summeEigen = 0.0
    private var zufall: UInt64 = 88172645463325252
    private enum CodingKeys: String, CodingKey { case eigen, laeufe }

    /// Das eigene Netz zählt erst, wenn es in den letzten Läufen besser war als das Startnetz.
    var eigenAktiv: Bool {
        let l = laeufe.suffix(3)
        guard !l.isEmpty else { return false }
        return l.reduce(0) { $0 + $1.fehlerEigen } < l.reduce(0) { $0 + $1.fehlerStart }
    }

    mutating func laufBeginnt() { offen = []; neue = []; summeStart = 0; summeEigen = 0 }

    /// Einmal pro Sekunde mit aktuellem Puls. Liefert den erwarteten Puls in 40 s.
    mutating func schritt(zeit: Int, puls: Double, eingaenge x: [Double]?, start: PulsNetz) -> Double? {
        while let o = offen.first, zeit - o.zeit >= Self.horizont {
            offen.removeFirst()
            guard zeit - o.zeit <= Self.horizont + 3 else { continue }
            let y = max(-4, min(4, (puls - o.puls) / 10))
            summeStart += abs(o.start - y); summeEigen += abs(o.eigen - y)
            neue.append(Beispiel(x: o.x, y: y))
            lerne()
        }
        guard let x else { return nil }
        let a = start.ausgang(x), b = eigen.ausgang(x)
        if zeit % 5 == 0 { offen.append((zeit, puls, x, a, b)) }
        return puls + max(-30, min(30, 10 * (eigenAktiv ? b : a)))
    }

    mutating func laufEndet(am datum: Date) {
        guard neue.count >= 60 else { laufBeginnt(); return }      // unter ~5 min nicht werten
        let n = Double(neue.count) / 10
        laeufe.append(Lauf(datum: datum, fehlerStart: summeStart / n, fehlerEigen: summeEigen / n, beispiele: neue))
        if laeufe.count > Self.maxLaeufe { laeufe.removeFirst() }
        for _ in 0..<(neue.count * 3) { lerne() }                  // nacharbeiten
        laufBeginnt()
    }

    /// Ein kleiner Lernschritt: neuestes Beispiel plus 7 zufällige aus den letzten Läufen.
    private mutating func lerne() {
        guard let letztes = neue.last else { return }
        var g = [Double](repeating: 0, count: eigen.gewichte.count)
        eigen.gradient(letztes.x, ziel: letztes.y, in: &g)
        for _ in 0..<7 {
            let k = Int(naechste() % UInt64(laeufe.count + 1))
            let quelle = k < laeufe.count ? laeufe[k].beispiele : neue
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
