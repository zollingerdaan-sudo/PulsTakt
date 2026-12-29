import Charts
import SwiftUI

struct ContentView: View {
    @Bindable var modell: LaufModell
    @Environment(\.openURL) private var oeffnen

    var body: some View {
        NavigationStack {
            Form {
                Section { anzeige }
                if modell.verlauf.count > 1 {
                    Section("Pulsverlauf") { diagramm }
                }
                if let meldung = modell.meldung {
                    Section { Text(meldung).foregroundStyle(.red) }
                }
                Section { startKnopf }
                if modell.simulation {
                    Section("Simulierter Puls: \(Int(modell.simPuls)) bpm") {
                        Slider(value: $modell.simPuls, in: 60...200, step: 1)
                        Toggle("Ich stehe", isOn: $modell.simSteht)
                        Stepper("Steigung: \(Int(modell.simSteigung)) %", value: $modell.simSteigung, in: 0...12, step: 1)
                    }
                }
                if !modell.laeuft { intervalle }
                if !modell.laeuft { pulsoid }
                einstellungen
                if !modell.laeuft { netz }
                if let datei = modell.protokoll, !modell.laeuft {
                    Section { ShareLink("Protokoll (CSV) teilen", item: datei) }
                }
            }
            .navigationTitle("PulsTakt")
        }
    }

    private var anzeige: some View {
        VStack(spacing: 12) {
            Text(titel)
                .font(.headline)
                .foregroundStyle(modell.regler.phase == .gehen && modell.laeuft ? Color.orange : Color.secondary)
            HStack {
                wert(pulsText, "Puls")
                wert(modell.laeuft ? "\(Int(modell.regler.takt.rounded()))" : "–", "Takt/min")
                wert(modell.schrittfrequenz.map { "\(Int($0.rounded()))" } ?? "–", "Schritte/min")
            }
            if modell.laeuft {
                if let intervall { Text(intervall).font(.title3.bold()).monospacedDigit() }
                Text(tonText).font(.subheadline).foregroundStyle(.secondary)
                if modell.regler.bergauf {
                    Label("Bergauf, \(Int(modell.steigung.rounded())) %", systemImage: "arrow.up.right")
                        .font(.subheadline)
                }
            }
            Text("\(zeit)  ·  \(String(format: "%.2f", modell.distanz / 1000)) km")
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var titel: String {
        guard modell.laeuft else { return "Bereit" }
        return modell.regler.steht ? "Pause, du stehst" : modell.regler.phase.rawValue
    }

    private var intervall: String? {
        guard let u = modell.uhrwerk else { return nil }
        let rest = String(format: "%d:%02d", Int(u.rest) / 60, Int(u.rest) % 60)
        switch u.abschnitt {
        case .einlaufen: return "Einlaufen · \(rest)"
        case .schnell(let n): return "Schnell \(n)/\(u.plan.anzahl) · \(rest)"
        case .locker(let n): return "Pause \(n)/\(u.plan.anzahl - 1) · \(rest)"
        case .auslaufen: return "Auslaufen · \(rest)"
        case .fertig: return "Training fertig"
        }
    }

    private var tonText: String {
        if modell.regler.steht { return "Takt pausiert" }
        let ton = modell.regler.tonAn ? "Takt an" : "Still, Puls passt"
        guard let v = modell.vorhersage else { return ton }
        return "\(ton)  ·  in 40 s etwa \(Int(v.rounded())) bpm"
    }

    private var pulsText: String {
        guard modell.laeuft, !modell.regler.pulsFehlt, let puls = modell.puls else { return "–" }
        return "\(Int(puls.rounded()))"
    }

    private var zeit: String {
        String(format: "%d:%02d", modell.sekunden / 60, modell.sekunden % 60)
    }

    private func wert(_ zahl: String, _ name: String) -> some View {
        VStack {
            Text(zahl).font(.system(size: 44, weight: .bold)).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var diagramm: some View {
        Chart {
            ForEach(modell.verlauf) { punkt in
                LineMark(x: .value("Minute", Double(punkt.id) / 60),
                         y: .value("Puls", punkt.puls))
            }
            RuleMark(y: .value("Ziel", modell.zielPuls))
                .foregroundStyle(.green)
        }
        .chartYScale(domain: 60...210)
        .chartXAxisLabel("min")
        .frame(height: 180)
    }

    private var startKnopf: some View {
        Button {
            if modell.laeuft {
                modell.stopp()
            } else {
                modell.start()
            }
        } label: {
            Text(modell.laeuft ? "Stopp" : "Start")
                .font(.title2.bold())
                .frame(maxWidth: .infinity)
        }
    }

    private var intervalle: some View {
        Section {
            Toggle("Intervalle", isOn: $modell.plan.aktiv)
            if modell.plan.aktiv {
                Stepper("Einlaufen: \(minuten(modell.plan.einlaufen))", value: $modell.plan.einlaufen, in: 0...1200, step: 60)
                Stepper("Anzahl schnell: \(modell.plan.anzahl)", value: $modell.plan.anzahl, in: 1...15)
                Stepper("Schnell: \(minuten(modell.plan.schnell))", value: $modell.plan.schnell, in: 20...600, step: 10)
                Stepper("Pause: \(minuten(modell.plan.locker))", value: $modell.plan.locker, in: 20...600, step: 10)
                Stepper("Auslaufen: \(minuten(modell.plan.auslaufen))", value: $modell.plan.auslaufen, in: 0...1200, step: 60)
                Stepper("Takt schnell: \(Int(modell.grundTakt + modell.plan.plusTakt))/min", value: $modell.plan.plusTakt, in: 0...24, step: 2)
                Stepper("Abbruch ab Puls: \(Int(modell.plan.maxPuls))", value: $modell.plan.maxPuls, in: 160...195, step: 1)
                Toggle("In der Pause gehen", isOn: $modell.plan.pauseGehen)
            }
        } header: {
            Text("Intervalle")
        } footer: {
            if modell.plan.aktiv { Text("Total \(minuten(modell.plan.dauer)) min") }
        }
    }

    private func minuten(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    private var pulsoid: some View {
        Section("Pulsoid") {
            if modell.verbunden {
                Label("Verbunden", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Trennen", role: .destructive) { modell.pulsoidTrennen() }
            } else if modell.verbindetPulsoid {
                if let code = modell.anmeldeCode, let url = modell.anmeldeURL {
                    LabeledContent("Code", value: code)
                    Button("Im Browser erlauben") { oeffnen(url) }
                    ShareLink("Link teilen", item: url)
                }
                HStack {
                    ProgressView()
                    Text("Warte auf Freigabe …").foregroundStyle(.secondary)
                }
            } else {
                TextField("Client-ID", text: $modell.clientID)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Mit Pulsoid verbinden") {
                    Task { await modell.pulsoidVerbinden() }
                }
                .disabled(modell.clientID.isEmpty)
            }
        }
    }

    private var netz: some View {
        Section("Neuronales Netz") {
            let laeufe = modell.lernmodell.laeufe
            if laeufe.isEmpty {
                Text("Startet mit simulierten und echten Läufen anderer. Ab deinem ersten Lauf über 5 min lernt es dazu.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Fehler der 40-s-Vorhersage pro Lauf (bpm)").font(.footnote).foregroundStyle(.secondary)
                Chart {
                    ForEach(Array(laeufe.enumerated()), id: \.offset) { nr, lauf in
                        LineMark(x: .value("Lauf", nr + 1), y: .value("bpm", lauf.fehlerStart),
                                 series: .value("Netz", "Startnetz"))
                            .foregroundStyle(by: .value("Netz", "Startnetz"))
                        LineMark(x: .value("Lauf", nr + 1), y: .value("bpm", lauf.fehlerTrend),
                                 series: .value("Netz", "Trend"))
                            .foregroundStyle(by: .value("Netz", "Trend"))
                        LineMark(x: .value("Lauf", nr + 1), y: .value("bpm", lauf.fehlerEigen),
                                 series: .value("Netz", "Dein Netz"))
                            .foregroundStyle(by: .value("Netz", "Dein Netz"))
                    }
                    .symbol(.circle)
                }
                .frame(height: 160)
                LabeledContent("Benutzt wird", value: modell.lernmodell.quelle.rawValue)
                Button("Netz zurücksetzen", role: .destructive) { modell.netzZuruecksetzen() }
            }
        }
    }

    private var einstellungen: some View {
        Section("Einstellungen") {
            Stepper("Zielpuls: \(Int(modell.zielPuls)) bpm", value: $modell.zielPuls, in: 110...180, step: 2)
            Stepper("Grundtakt: \(Int(modell.grundTakt))/min", value: $modell.grundTakt, in: 136...184, step: 2)
            VStack(alignment: .leading) {
                Text("Lautstärke Takt")
                Slider(value: $modell.lautstaerke, in: 0.05...1)
            }
            Toggle("Ansagen", isOn: $modell.ansagen)
            Toggle("Simulation (ohne AirPods)", isOn: $modell.simulation)
                .disabled(modell.laeuft)
        }
    }
}
