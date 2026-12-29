import AVFoundation

/// Spielt den Schritt-Takt ab, gemischt mit Musik aus anderen Apps, auch bei gesperrtem Bildschirm.
final class TaktTon {

    /// Wird vom Audio-Thread gelesen und vom Haupt-Thread geschrieben.
    private struct Werte {
        var taktProMinute = 156.0
        var lautstaerke = 0.6
        var klickt = false
    }

    private let werte = UnsafeMutablePointer<Werte>.allocate(capacity: 1)
    private let engine = AVAudioEngine()
    private let sprecher = AVSpeechSynthesizer()
    private var laeuft = false
    private var beobachter: [NSObjectProtocol] = []

    init() {
        werte.initialize(to: Werte())
        let rate = 44_100.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let werte = self.werte
        var schlagPhase = 0.0     // 0...1 bis zum nächsten Schlag
        var seitSchlag = 1.0      // Sekunden seit dem letzten Schlag
        var links = false

        let quelle = AVAudioSourceNode(format: format) { _, _, anzahl, puffer in
            let listen = UnsafeMutableAudioBufferListPointer(puffer)
            let w = werte.pointee
            for bild in 0..<Int(anzahl) {
                schlagPhase += w.taktProMinute / 60 / rate
                if schlagPhase >= 1 {
                    schlagPhase -= 1
                    seitSchlag = 0
                    links.toggle()
                }
                var probe: Float = 0
                if w.klickt, seitSchlag < 0.06 {
                    let ton = links ? 1100.0 : 850.0      // links/rechts unterscheidbar
                    let huelle = exp(-seitSchlag * 70) * min(1, seitSchlag * 1000)
                    probe = Float(sin(2 * .pi * ton * seitSchlag) * huelle * w.lautstaerke)
                }
                seitSchlag += 1 / rate
                for b in listen {
                    b.mData?.assumingMemoryBound(to: Float.self)[bild] = probe
                }
            }
            return noErr
        }
        engine.attach(quelle)
        engine.connect(quelle, to: engine.mainMixerNode, format: format)
        sprecher.usesApplicationAudioSession = true
    }

    deinit {
        beobachter.forEach(NotificationCenter.default.removeObserver)
        engine.stop()
        werte.deinitialize(count: 1)
        werte.deallocate()
    }

    func start() throws {
        let sitzung = AVAudioSession.sharedInstance()
        try sitzung.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try sitzung.setActive(true)
        engine.prepare()
        try engine.start()
        laeuft = true
        beobachten()
    }

    func stopp() {
        laeuft = false
        werte.pointee.klickt = false
        beobachter.forEach(NotificationCenter.default.removeObserver)
        beobachter = []
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func setze(takt: Double, lautstaerke: Double, klickt: Bool) {
        werte.pointee.taktProMinute = takt
        werte.pointee.lautstaerke = lautstaerke
        werte.pointee.klickt = klickt
    }

    func sage(_ text: String) {
        let satz = AVSpeechUtterance(string: text)
        satz.voice = AVSpeechSynthesisVoice(language: "de-DE")
        sprecher.speak(satz)
    }

    /// Nach Anrufen oder wenn die AirPods neu verbinden, stoppt iOS die Engine.
    /// Wird zusätzlich jede Sekunde vom Modell aufgerufen.
    func neuStartenFallsNoetig() {
        guard laeuft, !engine.isRunning else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        try? engine.start()
    }

    private func beobachten() {
        guard beobachter.isEmpty else { return }
        let namen: [Notification.Name] = [.AVAudioEngineConfigurationChange,
                                          AVAudioSession.interruptionNotification]
        beobachter = namen.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.neuStartenFallsNoetig()
            }
        }
    }
}
