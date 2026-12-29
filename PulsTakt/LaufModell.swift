import CoreMotion
import Foundation
import Observation

struct Punkt: Identifiable {
    let id: Int          // Sekunden seit Start
    let puls: Double
}

@MainActor
@Observable
final class LaufModell {

    // Einstellungen (bleiben gespeichert)
    var zielPuls: Double { didSet { sichern(); regler.e.zielPuls = zielHeute } }
    var grundTakt: Double { didSet { sichern(); regler.e.grundTakt = grundTakt } }
    var lautstaerke: Double { didSet { sichern() } }
    var ansagen: Bool { didSet { sichern() } }

    var plan: Intervallplan {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(plan), forKey: "intervalle") }
    }

    // Simulation: Puls per Schieber statt Sensor
    var simulation = false
    var simPuls = 120.0
    var simSteht = false
    var simSteigung = 0.0

    // Anzeige
    private(set) var laeuft = false
    private(set) var startet = false
    private(set) var sekunden = 0
    private(set) var puls: Double?
    private(set) var schrittfrequenz: Double?
    private(set) var distanz = 0.0        // m
    private(set) var regler: TaktRegler
    private(set) var verlauf: [Punkt] = []
    private(set) var protokoll: URL?
    private(set) var steigung = 0.0           // %
    private(set) var uhrwerk: Intervalluhr?
    private(set) var vorhersage: Double?      // erwarteter Puls in 40 s
    private(set) var lernmodell = Lernmodell()
    private(set) var form = Formmodell()
    /// Nach zwei Wochen Pause ist das Ziel für einen Lauf etwas tiefer.
    private(set) var zielAbzug = 0.0
    var zielHeute: Double { zielPuls - zielAbzug }
    var meldung: String?

    @ObservationIgnored private let ton = TaktTon()
    @ObservationIgnored private let training = Training()
    @ObservationIgnored private let schrittzaehler = CMPedometer()
    @ObservationIgnored private let hoehenmesser = CMAltimeter()
    @ObservationIgnored private let bewegung = CMMotionManager()
    @ObservationIgnored private var stehmelder = Stehmelder()
    @ObservationIgnored private var ruck = 1.0              // Beschleunigung in g, geglättet
    @ObservationIgnored private var steigungsmesser = Steigungsmesser()
    @ObservationIgnored private var letzterBerg = Date.distantPast
    @ObservationIgnored private let startNetz = PulsNetz(gewichte: StartGewichte.werte)
    @ObservationIgnored private var daten = Verlaufsdaten()
    @ObservationIgnored private var tempo: Double?          // m/s
    @ObservationIgnored private var hoehe = 0.0             // m relativ zum Start
    @ObservationIgnored private var uhr: Timer?
    @ObservationIgnored private var startzeit = Date()
    @ObservationIgnored private var letzterTakt = Date()
    @ObservationIgnored private var letzterSchritt = Date.distantPast
    @ObservationIgnored private var letzteAnsage = Date.distantPast
    @ObservationIgnored private var pulsWarWeg = false
    @ObservationIgnored private var formAngesagt = false
    @ObservationIgnored private var zeilen: [String] = []

    init() {
        let d = UserDefaults.standard
        let ziel = d.object(forKey: "zielPuls") as? Double ?? 148
        let takt = d.object(forKey: "grundTakt") as? Double ?? 156
        zielPuls = ziel
        grundTakt = takt
        lautstaerke = d.object(forKey: "lautstaerke") as? Double ?? 0.6
        ansagen = d.object(forKey: "ansagen") as? Bool ?? true
        plan = d.data(forKey: "intervalle").flatMap { try? JSONDecoder().decode(Intervallplan.self, from: $0) }
            ?? Intervallplan()
        var e = TaktRegler.Einstellungen()
        e.zielPuls = ziel
        e.grundTakt = takt
        regler = TaktRegler(e)

        if let d = try? Data(contentsOf: Self.netzDatei),
           let m = try? JSONDecoder().decode(Lernmodell.self, from: d),
           m.eigen.gewichte.count == PulsNetz.anzahl {
            lernmodell = m
        }
        if let d = try? Data(contentsOf: Self.formDatei), let f = try? JSONDecoder().decode(Formmodell.self, from: d) {
            form = f
        }
        training.beiPuls = { [weak self] bpm in
            MainActor.assumeIsolated { self?.neuerPuls(bpm) }
        }
        training.beiFehler = { [weak self] text in
            MainActor.assumeIsolated { self?.meldung = text }
        }
        // Reste der früheren Pulsoid-Version entfernen
        d.removeObject(forKey: "token")
        d.removeObject(forKey: "clientID")
    }

    func start() async {
        guard !laeuft, !startet else { return }
        startet = true
        defer { startet = false }
        meldung = nil

        startzeit = Date()
        form.laufBeginnt(am: startzeit)
        let pause = simulation ? 0 : form.tagePause ?? 0
        zielAbzug = pause >= 14 ? 4 : 0
        formAngesagt = false
        var e = TaktRegler.Einstellungen()
        e.zielPuls = zielHeute
        e.grundTakt = grundTakt
        regler = TaktRegler(e)
        puls = nil; schrittfrequenz = nil; distanz = 0; sekunden = 0
        verlauf = []; protokoll = nil
        vorhersage = nil; daten = Verlaufsdaten(); tempo = nil; hoehe = 0
        lernmodell.laufBeginnt(am: startzeit)
        stehmelder = Stehmelder(); ruck = 1; steigungsmesser = Steigungsmesser(); steigung = 0
        letzterBerg = .distantPast; simSteht = false
        uhrwerk = plan.aktiv ? Intervalluhr(plan) : nil
        zeilen = ["sekunde;puls_roh;puls_gefiltert;takt;schrittfrequenz;phase;ton;vorhersage_40s;tempo_ms;hoehe_m;steigung;steht;ruck_g;tagesform;zielwert"]
        pulsWarWeg = false

        do {
            try ton.start()
            if !simulation { try await training.start() }
        } catch {
            ton.stopp()
            zielAbzug = 0
            meldung = "Start fehlgeschlagen: \(error.localizedDescription)"
            return
        }

        startzeit = Date()
        letzterTakt = startzeit
        letzteAnsage = startzeit
        laeuft = true
        if !simulation {
            schritteMessen()
            bewegungMessen()
        }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        uhr = t
        sage(pause >= 10 ? "Los geht's. Dein letzter Lauf war vor \(Int(pause)) Tagen. Heute besonders locker."
                         : "Los geht's. Locker einlaufen.")
    }

    func stopp() {
        guard laeuft else { return }
        laeuft = false
        uhr?.invalidate(); uhr = nil
        schrittzaehler.stopUpdates()
        hoehenmesser.stopRelativeAltitudeUpdates()
        bewegung.stopDeviceMotionUpdates()
        if !simulation {
            lernmodell.laufEndet(am: startzeit)
            form.laufEndet(am: startzeit)
            netzSpeichern()
        }
        zielAbzug = 0
        ton.stopp()
        if !simulation { training.stopp() }
        protokollSpeichern()
    }

    // MARK: Ablauf

    private func neuerPuls(_ bpm: Double) {
        guard laeuft else { return }
        puls = bpm
        regler.messwert(bpm)
    }

    private func tick() {
        let jetzt = Date()
        let dt = min(5, jetzt.timeIntervalSince(letzterTakt))
        letzterTakt = jetzt
        sekunden = Int(jetzt.timeIntervalSince(startzeit))
        guard dt > 0 else { return }

        if simulation { neuerPuls(simPuls) }
        if jetzt.timeIntervalSince(letzterSchritt) > 15 { schrittfrequenz = nil; tempo = nil }

        let vorher = regler.phase
        let steht = simulation ? simSteht : stehmelder.steht
        if steht { schrittfrequenz = nil; tempo = nil }
        steigungsmesser.neu(hoehe: hoehe, tempo: steht ? 0 : tempo ?? 0)
        steigung = simulation ? simSteigung : steigungsmesser.prozent
        var lage = Lage(steht: steht, steigung: steigung)
        let ereignisse = uhrwerk?.schritt(dt: dt, steht: steht, puls: regler.pulsFehlt ? nil : regler.pulsGefiltert) ?? []
        if let uhrwerk { lage.betrieb = uhrwerk.betrieb(grundTakt: grundTakt) }

        let tonVorher = regler.tonAn, bergVorher = regler.bergauf
        vorhersage = simulation ? nil : vorhersagen(steht: steht)
        // Schlechter Tag oder lange Pause: 3 bpm früher bremsen
        let vorsichtig = !simulation && form.tagesform > 4 && (form.tagesformSicher || (form.tagePause ?? 0) > 9)
        regler.e.tonAnOben = vorsichtig ? 4 : 7
        regler.e.tonAusOben = vorsichtig ? 1 : 3
        regler.schritt(dt: dt, schrittfrequenz: schrittfrequenz, vorhersage: vorhersage, lage: lage)
        ton.setze(takt: regler.takt, lautstaerke: lautstaerke, klickt: regler.tonAn)
        ton.neuStartenFallsNoetig()
        if !ereignisse.isEmpty {
            intervallAnsagen(ereignisse)
        } else if regler.bergauf, !bergVorher, !steht, regler.phase == .joggen || regler.phase == .einlaufen,
                  let p = regler.pulsGefiltert, p > zielHeute - 5, jetzt.timeIntervalSince(letzterBerg) > 60 {
            letzterBerg = jetzt
            sage("Es geht bergauf. Kleinere Schritte.")
        } else if !steht, !formAngesagt, !simulation, form.tagesformSicher, jetzt.timeIntervalSince(letzteAnsage) > 10 {
            formAngesagt = true
            let f = Int(form.tagesform.rounded())
            sage(f >= 4 ? "Tagesform: Dein Puls ist heute \(f) höher als sonst. Lauf es locker an."
                 : f <= -4 ? "Gute Tagesform. Dein Puls ist \(-f) tiefer als sonst." : "Tagesform normal.")
        } else if !steht {
            ansagenPruefen(vorher: vorher, tonVorher: tonVorher, jetzt: jetzt)
        }

        if sekunden % 5 == 0, let p = regler.pulsGefiltert, !regler.pulsFehlt, verlauf.last?.id != sekunden {
            verlauf.append(Punkt(id: sekunden, puls: p))
        }
        zeilen.append([String(sekunden), text(puls), text(regler.pulsGefiltert), text(regler.takt),
                       text(schrittfrequenz), regler.phase.rawValue, regler.tonAn ? "1" : "0",
                       text(vorhersage), text(tempo), text(hoehe),
                       text(steigung), steht ? "1" : "0", String(format: "%.2f", ruck),
                       simulation ? "" : text(form.tagesform), simulation ? "" : text(form.zielwert)].joined(separator: ";"))
        if zeilen.count % 60 == 0 {
            protokollSpeichern()
            // Falls die App vor dem Stopp beendet wird, ist der Lauf trotzdem gelernt.
            if !simulation {
                var f = form
                f.laufEndet(am: startzeit)
                netzSpeichern(lernmodell.zwischenstand(am: startzeit), form: f)
            }
        }
    }

    private func ansagenPruefen(vorher: TaktRegler.Phase, tonVorher: Bool, jetzt: Date) {
        let pause = jetzt.timeIntervalSince(letzteAnsage)
        if vorher != regler.phase {
            switch regler.phase {
            case .gehen: if uhrwerk?.plan.pauseGehen != true || uhrwerk?.abschnitt.istLocker != true { sage("Puls zu hoch. Jetzt gehen.") }
            case .joggen: if vorher == .gehen { sage("Locker weiterjoggen.") }
            case .einlaufen, .schnell: break
            }
        } else if regler.pulsFehlt, !pulsWarWeg, sekunden > 40 {
            pulsWarWeg = true
            sage("Kein Puls. Der Takt bleibt gleich.")
            meldung = "Kein Puls. Sitzen die AirPods? Prüfe in Health unter Profil > Apps > PulsTakt, ob «Herzfrequenz» lesen erlaubt ist, und stoppe andere Trainings-Apps wie Strava."
        } else if !regler.pulsFehlt, pulsWarWeg {
            pulsWarWeg = false
            sage("Puls ist wieder da.")
            meldung = nil
        } else if regler.tonAn, !tonVorher, pause > 15, let p = regler.pulsGefiltert {
            sage(p > zielHeute ? "Etwas langsamer." : "Du kannst etwas zulegen.")
        } else if regler.tonAn, regler.amAnschlag, pause > 45 {
            sage("Kleinere Schritte.")
        }
    }

    private func intervallAnsagen(_ ereignisse: [Intervalluhr.Ereignis]) {
        var texte: [String] = []
        for e in ereignisse {
            switch e {
            case .gleichSchnell: texte.append("Gleich schnell.")
            case .pulsZuHoch: texte.append("Puls sehr hoch.")
            case .beginnt(.schnell(let n)): texte.append("Schnell. \(n) von \(plan.anzahl).")
            case .beginnt(.locker): texte.append(plan.pauseGehen ? "Pause, gehen." : "Locker.")
            case .beginnt(.auslaufen): texte.append("Geschafft. Locker auslaufen.")
            case .beginnt(.fertig): texte.append("Training fertig. Du kannst stoppen.")
            case .beginnt(.einlaufen): break
            }
        }
        if !texte.isEmpty { sage(texte.joined(separator: " ")) }
    }

    /// Bewegung des iPhones, 20x pro Sekunde. Stillstand = kaum Beschleunigung.
    private func bewegungMessen() {
        guard bewegung.isDeviceMotionAvailable else { return }
        bewegung.deviceMotionUpdateInterval = 0.05
        bewegung.startDeviceMotionUpdates(to: .main) { [weak self] d, _ in
            guard let a = d?.userAcceleration else { return }
            let betrag = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
            MainActor.assumeIsolated {
                guard let self else { return }
                self.ruck += (betrag - self.ruck) * 0.05        // ca. 1 s glätten
                self.stehmelder.neu(bewegung: self.ruck, dt: 0.05)
            }
        }
    }

    /// Füttert das Netz. Liefert den erwarteten Puls in 40 s.
    private func vorhersagen(steht: Bool) -> Double? {
        guard !regler.pulsFehlt, let p = regler.pulsGefiltert else { return nil }
        let schritte = steht ? 0 : schrittfrequenz ?? regler.takt
        // Ohne Tempo vom Schrittzähler: grob aus der Schrittfrequenz schätzen
        let v = steht ? 0 : tempo ?? (schritte > 125 ? schritte / 156 * 2.2 : schritte / 112 * 1.35)
        daten.neu(puls: p, takt: schritte, tempo: v, hoehe: hoehe)
        form.neu(puls: p, tempo: v, hoehe: hoehe, gemessen: tempo != nil)
        let lage = steht ? 2 : regler.phase == .schnell ? 3 : regler.phase == .gehen ? 1 : 0
        return lernmodell.schritt(zeit: sekunden, puls: p, eingaenge: daten.eingaenge(zielwert: form.zielwert, tagesform: form.tagesform), lage: lage, start: startNetz)
    }

    private static var ordner: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private static var netzDatei: URL { ordner.appendingPathComponent("pulsnetz.json") }
    private static var formDatei: URL { ordner.appendingPathComponent("form.json") }

    private func netzSpeichern(_ stand: Lernmodell? = nil, form f: Formmodell? = nil) {
        do {
            try JSONEncoder().encode(stand ?? lernmodell).write(to: Self.netzDatei, options: .atomic)
            try JSONEncoder().encode(f ?? form).write(to: Self.formDatei, options: .atomic)
        }
        catch { meldung = "Netz nicht gespeichert: \(error.localizedDescription)" }
    }

    func netzZuruecksetzen() {
        lernmodell = Lernmodell()
        form = Formmodell()
        netzSpeichern()
    }

    private func schritteMessen() {
        if CMAltimeter.isRelativeAltitudeAvailable() {
            hoehenmesser.startRelativeAltitudeUpdates(to: .main) { [weak self] d, _ in
                guard let h = d?.relativeAltitude.doubleValue else { return }
                MainActor.assumeIsolated { self?.hoehe = h }
            }
        }
        guard CMPedometer.isCadenceAvailable() else { return }
        schrittzaehler.startUpdates(from: startzeit) { [weak self] daten, _ in
            guard let daten else { return }
            let frequenz = daten.currentCadence.map { $0.doubleValue * 60 }   // Schritte/s -> /min
            let meter = daten.distance?.doubleValue
            let pace = daten.currentPace?.doubleValue      // s/m
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.laeuft else { return }
                    if let meter { self.distanz = meter }
                    if let frequenz {
                        self.schrittfrequenz = frequenz
                        self.letzterSchritt = Date()
                        self.tempo = pace.flatMap { $0 > 0.1 ? min(6, 1 / $0) : nil }
                    }
                }
            }
        }
    }

    private func sage(_ text: String) {
        letzteAnsage = Date()
        if ansagen { ton.sage(text) }
    }

    private func text(_ wert: Double?) -> String {
        wert.map { String(format: "%.1f", $0) } ?? ""
    }

    private func protokollSpeichern() {
        let name = DateFormatter()
        name.dateFormat = "yyyy-MM-dd_HH-mm"
        let datei = Self.ordner.appendingPathComponent("Lauf_\(name.string(from: startzeit)).csv")
        do {
            try zeilen.joined(separator: "\n").write(to: datei, atomically: true, encoding: .utf8)
            protokoll = datei
        } catch {
            meldung = "Protokoll nicht gespeichert: \(error.localizedDescription)"
        }
    }

    private func sichern() {
        let d = UserDefaults.standard
        d.set(zielPuls, forKey: "zielPuls")
        d.set(grundTakt, forKey: "grundTakt")
        d.set(lautstaerke, forKey: "lautstaerke")
        d.set(ansagen, forKey: "ansagen")
    }
}
