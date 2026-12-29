import Foundation

/// Lernt aus deinen Läufen, welcher Puls bei welchem Tempo für dich normal ist, und misst
/// am Anfang jedes Laufs, wie weit du heute davon abweichst (Tagesform).
///
/// Puls = Grundwert + Tempo + Anstieg + Zeit + Tagesform.
/// Wie stark Tempo, Anstieg und Zeit wirken, lernt es innerhalb der Läufe. Der Grundwert ist ein
/// Mittel über die Läufe, in dem neuere mehr zählen: So folgt er deinem Fortschritt.
struct Formmodell: Codable {

    /// Summen eines Laufs für die Ausgleichsrechnung. Einzelne Messwerte werden nicht gespeichert.
    struct Lauf: Codable { var datum: Date; var a: [Double]; var b: [Double]; var abweichung: Double }

    static let halbwert = 7.0         // Tage, nach denen ein Lauf nur noch halb zählt
    static let halbwertWirkung = 60.0 // dasselbe für die Wirkung von Tempo, Anstieg und Zeit
    static let maxLaeufe = 60
    // Vorwissen: Mittel und Streuung zwischen Personen (Tempo relativ zu 2.5 m/s)
    private static let mittel = [150.0, 30, 12, 6], streuung = [15.0, 12, 8, 5]
    private static let tagStreuung = 5.0  // bpm von Tag zu Tag
    private static let rauschen = 864.0   // 6 bpm Streuung, 2 min hängen zusammen

    private(set) var laeufe: [Lauf] = []

    // Laufender Lauf (wird nicht gespeichert)
    private var koeff = Formmodell.mittel
    private var vorab = 0.0, vorabStreuung = 12.0
    private var a = [Double](repeating: 0, count: 16), b = [Double](repeating: 0, count: 4)
    private var summe = 0.0, anzahl = 0.0
    private var sekunden = 0, joggt = 0
    private var tempoTraege = 0.0, steigTraege = 0.0, steigKurz = 0.0, tempoKurz = 0.0
    private var letzteHoehe: Double?
    private(set) var tagePause: Double?
    private enum CodingKeys: String, CodingKey { case laeufe }

    init() {}

    /// So viel höher ist der Puls nach einer Trainingspause etwa (bpm).
    static func pausenAufschlag(_ tage: Double) -> Double { tage <= 4 ? 0 : 8 * (1 - exp(-(tage - 4) / 6)) }

    /// Gewicht eines Laufs nach seinem Alter: 1 = heute, 0.5 = eine Halbwertszeit her.
    static func gewicht(_ von: Date, bei jetzt: Date, halbwert: Double = Formmodell.halbwert) -> Double {
        pow(0.5, max(0, jetzt.timeIntervalSince(von)) / 86400 / halbwert)
    }

    mutating func laufBeginnt(am datum: Date) {
        // 1) Wirkung von Tempo, Anstieg, Zeit: nur Unterschiede INNERHALB der Läufe zählen
        var m = [Double](repeating: 0, count: 9), r = [Double](repeating: 0, count: 3)
        for i in 0..<3 {
            let w = 1 / (Self.streuung[i + 1] * Self.streuung[i + 1])
            m[i * 4] = w; r[i] = w * Self.mittel[i + 1]
        }
        for l in laeufe {
            let g = Self.gewicht(l.datum, bei: datum, halbwert: Self.halbwertWirkung) / Self.rauschen, n = l.a[0]
            for i in 1...3 {
                let anteil: Double = l.a[i] / n
                for j in 1...3 {
                    let streu: Double = l.a[i * 4 + j] - anteil * l.a[j]
                    m[(i - 1) * 3 + j - 1] += g * streu
                }
                let gemeinsam: Double = l.b[i] - anteil * l.b[0]
                r[i - 1] += g * gemeinsam
            }
        }
        let wirkung = Self.loese(m, r) ?? Array(Self.mittel[1...])
        // 2) Grundwert: Niveau jedes Laufs, neuere zählen mehr
        var nenner: Double = 1 / (Self.streuung[0] * Self.streuung[0])
        var zaehler: Double = Self.mittel[0] * nenner
        for l in laeufe {
            let g = Self.gewicht(l.datum, bei: datum) / (Self.tagStreuung * Self.tagStreuung)
            let erklaert: Double = Self.skalar(wirkung, Array(l.a[1...3]))
            let niveau: Double = (l.b[0] - erklaert) / l.a[0]
            zaehler += g * niveau; nenner += g
        }
        koeff = [zaehler / nenner] + wirkung
        tagePause = laeufe.map(\.datum).max().map { max(0, datum.timeIntervalSince($0) / 86400) }
        vorab = tagePause.map(Self.pausenAufschlag) ?? 0
        vorabStreuung = laeufe.isEmpty ? 12 : laeufe.count < 3 ? 8 : Self.tagStreuung + vorab / 3
        a = [Double](repeating: 0, count: 16); b = [Double](repeating: 0, count: 4)
        summe = 0; anzahl = 0; sekunden = 0; joggt = 0
        tempoTraege = 0; steigTraege = 0; steigKurz = 0; tempoKurz = 0; letzteHoehe = nil
    }

    /// Einmal pro Sekunde. `tempo` in m/s, `gemessen`: false, wenn das Tempo nur geschätzt ist.
    mutating func neu(puls: Double, tempo: Double, hoehe: Double, gemessen: Bool = true) {
        sekunden += 1
        let dh = max(-1, min(1, hoehe - (letzteHoehe ?? hoehe)))
        letzteHoehe = hoehe
        // Der Puls folgt träge, darum auch Tempo und Anstieg träge vergleichen
        tempoTraege += (tempo - tempoTraege) / 45; steigTraege += (dh - steigTraege) / 45
        tempoKurz += (tempo - tempoKurz) / 10; steigKurz += (dh - steigKurz) / 15
        joggt = tempo > 1.7 && gemessen ? joggt + 1 : 0
        guard sekunden >= 90, sekunden % 5 == 0, joggt > 60 else { return }
        let x = merkmale(tempoTraege, steigTraege)
        for i in 0..<4 {
            for j in 0..<4 { a[i * 4 + j] += x[i] * x[j] }
            b[i] += x[i] * puls
        }
        summe += puls - Self.skalar(koeff, x); anzahl += 1
    }

    /// Abweichung von deinem Normalpuls heute in bpm. Positiv = Puls höher als sonst.
    /// Beginnt mit dem Aufschlag für die Trainingspause und folgt dann den Messwerten.
    var tagesform: Double {
        let v = 1 / (vorabStreuung * vorabStreuung)
        return (vorab * v + summe / Self.rauschen) / (v + anzahl / Self.rauschen)
    }

    /// Erst nach 5 min Joggen und mit mindestens 3 früheren Läufen aussagekräftig.
    var tagesformSicher: Bool { anzahl >= 60 && laeufe.count >= 3 }

    /// Wohin der Puls beim jetzigen Tempo strebt (bpm). nil, wenn nicht gejoggt wird.
    var zielwert: Double? {
        joggt > 20 ? Self.skalar(koeff, merkmale(tempoKurz, steigKurz)) + tagesform : nil
    }

    mutating func laufEndet(am datum: Date) {
        defer { laufBeginnt(am: datum) }
        guard anzahl >= 48 else { return }       // unter 4 min Joggen nicht werten
        laeufe.append(Lauf(datum: datum, a: a, b: b, abweichung: summe / anzahl))
        if laeufe.count > Self.maxLaeufe { laeufe.removeFirst() }
    }

    private func merkmale(_ v: Double, _ w: Double) -> [Double] {
        [1, max(-1.5, min(2.5, v - 2.5)), max(-2, min(2, w * 10)), Double(min(sekunden, 5400)) / 1800]
    }

    private static func skalar(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }

    /// Lineares Gleichungssystem (Gauss mit Pivot).
    private static func loese(_ m: [Double], _ r: [Double]) -> [Double]? {
        var m = m, r = r
        let n = r.count
        for s in 0..<n {
            let p = (s..<n).max { abs(m[$0 * n + s]) < abs(m[$1 * n + s]) }!
            guard abs(m[p * n + s]) > 1e-12 else { return nil }
            if p != s { for j in 0..<n { m.swapAt(p * n + j, s * n + j) }; r.swapAt(p, s) }
            for i in 0..<n where i != s {
                let f = m[i * n + s] / m[s * n + s]
                for j in s..<n { m[i * n + j] -= f * m[s * n + j] }
                r[i] -= f * r[s]
            }
        }
        return (0..<n).map { r[$0] / m[$0 * n + $0] }
    }
}
