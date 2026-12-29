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
    var zielPuls: Double { didSet { sichern(); regler.e.zielPuls = zielPuls } }
    var grundTakt: Double { didSet { sichern(); regler.e.grundTakt = grundTakt } }
    var lautstaerke: Double { didSet { sichern() } }
    var ansagen: Bool { didSet { sichern() } }

    // Pulsoid
    var clientID: String { didSet { UserDefaults.standard.set(clientID, forKey: "clientID") } }
    private(set) var verbindetPulsoid = false
    private(set) var anmeldeCode: String?
    private(set) var anmeldeURL: URL?
    private var token: String? { didSet { UserDefaults.standard.set(token, forKey: "token") } }
    var verbunden: Bool { token != nil }

    // Simulation: Puls per Schieber statt Sensor
    var simulation = false
    var simPuls = 120.0

    // Anzeige
    private(set) var laeuft = false
    private(set) var sekunden = 0
    private(set) var puls: Double?
    private(set) var schrittfrequenz: Double?
    private(set) var distanz = 0.0        // m
    private(set) var regler: TaktRegler
    private(set) var verlauf: [Punkt] = []
    private(set) var protokoll: URL?
    private(set) var vorhersage: Double?      // erwarteter Puls in 40 s
    private(set) var lernmodell = Lernmodell()
    var meldung: String?

    @ObservationIgnored private let ton = TaktTon()
    @ObservationIgnored private let strom = PulsoidStrom()
    @ObservationIgnored private let schrittzaehler = CMPedometer()
    @ObservationIgnored private let hoehenmesser = CMAltimeter()
    @ObservationIgnored private let startNetz = PulsNetz(gewichte: StartGewichte.werte)
    @ObservationIgnored private var daten = Verlaufsdaten()
    @ObservationIgnored private var tempo: Double?          // m/s
    @ObservationIgnored private var hoehe = 0.0             // m relativ zum Start
    @ObservationIgnored private var uhr: Timer?
    @ObservationIgnored private var startzeit = Date()
    @ObservationIgnored private var letzterTakt = Date()
    @ObservationIgnored private var letzterSchritt = Date.distantPast
    @ObservationIgnored private var letzteAnsage = Date.distantPast
    @ObservationIgnored private var letzteVerbindung = Date()
    @ObservationIgnored private var pulsWarWeg = false
    @ObservationIgnored private var zeilen: [String] = []

    init() {
        let d = UserDefaults.standard
        let ziel = d.object(forKey: "zielPuls") as? Double ?? 148
        let takt = d.object(forKey: "grundTakt") as? Double ?? 156
        zielPuls = ziel
        grundTakt = takt
        lautstaerke = d.object(forKey: "lautstaerke") as? Double ?? 0.6
        ansagen = d.object(forKey: "ansagen") as? Bool ?? true
        clientID = d.string(forKey: "clientID") ?? "e07656d4-f666-4452-ab42-71e2dadc62ee"
        token = d.string(forKey: "token")
        var e = TaktRegler.Einstellungen()
        e.zielPuls = ziel
        e.grundTakt = takt
        regler = TaktRegler(e)

        if let d = try? Data(contentsOf: Self.netzDatei),
           let m = try? JSONDecoder().decode(Lernmodell.self, from: d),
           m.eigen.gewichte.count == PulsNetz.anzahl {
            lernmodell = m
        }
        strom.beiPuls = { [weak self] bpm in self?.neuerPuls(bpm) }
        strom.beiHinweis = { [weak self] text in self?.meldung = text }
        strom.beiUngueltigemToken = { [weak self] in
            self?.token = nil
            self?.meldung = "Pulsoid-Anmeldung ist abgelaufen. Bitte neu verbinden."
        }
    }

    // MARK: Pulsoid

    func pulsoidVerbinden() async {
        guard !verbindetPulsoid else { return }
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        meldung = nil
        verbindetPulsoid = true
        defer { verbindetPulsoid = false; anmeldeCode = nil; anmeldeURL = nil }
        do {
            let anmeldung = PulsoidAnmeldung()
            let sitzung = try await anmeldung.starten(clientID: id)
            anmeldeCode = sitzung.user_code
            anmeldeURL = URL(string: sitzung.verification_uri_complete)
            token = try await anmeldung.warten(auf: sitzung, clientID: id)
        } catch {
            meldung = error.localizedDescription
        }
    }

    func pulsoidTrennen() { token = nil }

    func start() {
        guard !laeuft else { return }
        guard simulation || verbunden else {
            meldung = "Verbinde zuerst Pulsoid oder schalte die Simulation ein."
            return
        }
        meldung = nil

        var e = TaktRegler.Einstellungen()
        e.zielPuls = zielPuls
        e.grundTakt = grundTakt
        regler = TaktRegler(e)
        puls = nil; schrittfrequenz = nil; distanz = 0; sekunden = 0
        verlauf = []; protokoll = nil
        vorhersage = nil; daten = Verlaufsdaten(); tempo = nil; hoehe = 0
        lernmodell.laufBeginnt()
        zeilen = ["sekunde;puls_roh;puls_gefiltert;takt;schrittfrequenz;phase;ton;vorhersage_40s;tempo_ms;hoehe_m"]
        pulsWarWeg = false

        do {
            try ton.start()
        } catch {
            ton.stopp()
            meldung = "Start fehlgeschlagen: \(error.localizedDescription)"
            return
        }

        startzeit = Date()
        letzterTakt = startzeit
        letzteAnsage = startzeit
        letzteVerbindung = startzeit
        laeuft = true
        if !simulation {
            schritteMessen()
            if let token { strom.start(token: token) }
        }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        uhr = t
        sage("Los geht's. Locker einlaufen.")
    }

    func stopp() {
        guard laeuft else { return }
        laeuft = false
        uhr?.invalidate(); uhr = nil
        schrittzaehler.stopUpdates()
        hoehenmesser.stopRelativeAltitudeUpdates()
        if !simulation {
            lernmodell.laufEndet(am: startzeit)
            netzSpeichern()
        }
        ton.stopp()
        strom.stopp()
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
        // Bleibt der Puls aus (z. B. Funkloch), Verbindung alle 30 s neu aufbauen
        if !simulation, regler.pulsFehlt, jetzt.timeIntervalSince(letzteVerbindung) > 30, let token {
            letzteVerbindung = jetzt
            strom.start(token: token)
        }
        if jetzt.timeIntervalSince(letzterSchritt) > 15 { schrittfrequenz = nil; tempo = nil }

        let vorher = regler.phase
        let tonVorher = regler.tonAn
        vorhersage = simulation ? nil : vorhersagen()
        regler.schritt(dt: dt, schrittfrequenz: schrittfrequenz, vorhersage: vorhersage)
        ton.setze(takt: regler.takt, lautstaerke: lautstaerke, klickt: regler.tonAn)
        ton.neuStartenFallsNoetig()
        ansagenPruefen(vorher: vorher, tonVorher: tonVorher, jetzt: jetzt)

        if sekunden % 5 == 0, let p = regler.pulsGefiltert, !regler.pulsFehlt, verlauf.last?.id != sekunden {
            verlauf.append(Punkt(id: sekunden, puls: p))
        }
        zeilen.append([String(sekunden), text(puls), text(regler.pulsGefiltert), text(regler.takt),
                       text(schrittfrequenz), regler.phase.rawValue, regler.tonAn ? "1" : "0",
                       text(vorhersage), text(tempo), text(hoehe)].joined(separator: ";"))
        if zeilen.count % 60 == 0 { protokollSpeichern() }
    }

    private func ansagenPruefen(vorher: TaktRegler.Phase, tonVorher: Bool, jetzt: Date) {
        let pause = jetzt.timeIntervalSince(letzteAnsage)
        if vorher != regler.phase {
            switch regler.phase {
            case .gehen: sage("Puls zu hoch. Jetzt gehen.")
            case .joggen: sage(vorher == .gehen ? "Locker weiterjoggen." : "Eingelaufen. Folge dem Takt.")
            case .einlaufen: break
            }
        } else if regler.pulsFehlt, !pulsWarWeg, sekunden > 40 {
            pulsWarWeg = true
            sage("Kein Puls. Der Takt bleibt gleich.")
        } else if !regler.pulsFehlt, pulsWarWeg {
            pulsWarWeg = false
            sage("Puls ist wieder da.")
        } else if regler.tonAn, !tonVorher, pause > 15, let p = regler.pulsGefiltert {
            sage(p > zielPuls ? "Etwas langsamer." : "Du kannst etwas zulegen.")
        } else if regler.tonAn, regler.amAnschlag, pause > 45 {
            sage("Kleinere Schritte.")
        }
    }

    /// Füttert das Netz. Liefert den erwarteten Puls in 40 s.
    private func vorhersagen() -> Double? {
        guard !regler.pulsFehlt, let p = regler.pulsGefiltert else { return nil }
        let schritte = schrittfrequenz ?? regler.takt
        // Ohne Tempo vom Schrittzähler: grob aus der Schrittfrequenz schätzen
        let v = tempo ?? (schritte > 125 ? schritte / 156 * 2.2 : schritte / 112 * 1.35)
        daten.neu(puls: p, takt: schritte, tempo: v, hoehe: hoehe)
        return lernmodell.schritt(zeit: sekunden, puls: p, eingaenge: daten.eingaenge, start: startNetz)
    }

    private static var netzDatei: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pulsnetz.json")
    }

    private func netzSpeichern() {
        do { try JSONEncoder().encode(lernmodell).write(to: Self.netzDatei, options: .atomic) }
        catch { meldung = "Netz nicht gespeichert: \(error.localizedDescription)" }
    }

    func netzZuruecksetzen() {
        lernmodell = Lernmodell()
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
        let ordner = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let datei = ordner.appendingPathComponent("Lauf_\(name.string(from: startzeit)).csv")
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
