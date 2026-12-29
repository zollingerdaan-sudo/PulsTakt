import Foundation

/// Anmeldung bei Pulsoid über den OAuth «Device Authorization Flow».
/// Braucht nur eine Client-ID, kein bezahltes Token und kein Client-Secret.
struct PulsoidAnmeldung {

    struct Sitzung: Decodable {
        let device_code: String
        let user_code: String
        let verification_uri_complete: String
        let expires_in: Double
        let interval: Double
    }

    enum Fehler: LocalizedError {
        case text(String)
        var errorDescription: String? { if case .text(let t) = self { return t }; return nil }
    }

    private struct Token: Decodable { let access_token: String }
    private struct Antwort: Decodable { let error: String?; let error_description: String? }

    var basis = "https://pulsoid.net/oauth2"

    func starten(clientID: String) async throws -> Sitzung {
        let (daten, status) = try await post("device_authorization",
                                             ["client_id": clientID, "scope": "data:heart_rate:read"])
        guard status == 200 else {
            throw Fehler.text("Pulsoid lehnt die Client-ID ab (\(status)). Stimmt sie?")
        }
        return try JSONDecoder().decode(Sitzung.self, from: daten)
    }

    /// Fragt nach, bis der Zugriff im Browser erlaubt wurde. Liefert das Token.
    func warten(auf sitzung: Sitzung, clientID: String) async throws -> String {
        let ende = Date().addingTimeInterval(sitzung.expires_in)
        while Date() < ende {
            try await Task.sleep(nanoseconds: UInt64(max(1, sitzung.interval) * 1e9))
            // Netzfehler (z. B. App war kurz im Hintergrund): einfach nochmals versuchen
            guard let (daten, status) = try? await post("token", [
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                "device_code": sitzung.device_code,
                "client_id": clientID]) else { continue }
            if status == 200 {
                return try JSONDecoder().decode(Token.self, from: daten).access_token
            }
            let antwort = try? JSONDecoder().decode(Antwort.self, from: daten)
            switch antwort?.error {
            case "authorization_pending", "slow_down", nil: continue
            case "expired_token": throw Fehler.text("Der Code ist abgelaufen. Bitte nochmals verbinden.")
            default: throw Fehler.text("Nicht verbunden: \(antwort?.error_description ?? "abgelehnt")")
            }
        }
        throw Fehler.text("Zeit abgelaufen. Bitte nochmals verbinden.")
    }

    private func post(_ pfad: String, _ felder: [String: String]) async throws -> (Data, Int) {
        var anfrage = URLRequest(url: URL(string: "\(basis)/\(pfad)")!)
        anfrage.httpMethod = "POST"
        anfrage.timeoutInterval = 15
        anfrage.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let erlaubt = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        anfrage.httpBody = felder.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: erlaubt) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let (daten, antwort) = try await URLSession.shared.data(for: anfrage)
        return (daten, (antwort as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// Meldungen des Pulsoid-Datenstroms (WebSocket v2).
enum PulsoidMeldung: Equatable {
    case puls(Double)
    case pause(bis: String)

    init?(_ text: String) {
        struct Roh: Decodable {
            struct Puls: Decodable { let bpm: Double }
            struct Pause: Decodable { let ends_at: String }
            let type: String
            let heartRate: Puls?
            let ingestionPause: Pause?
        }
        guard let roh = try? JSONDecoder().decode(Roh.self, from: Data(text.utf8)) else { return nil }
        if roh.type == "heart_rate", let p = roh.heartRate { self = .puls(p.bpm) }
        else if roh.type == "ingestion_pause", let p = roh.ingestionPause { self = .pause(bis: p.ends_at) }
        else { return nil }
    }
}

/// Empfängt den Live-Puls und verbindet nach Unterbrüchen selbst neu.
@MainActor
final class PulsoidStrom {
    var beiPuls: ((Double) -> Void)?
    var beiHinweis: ((String) -> Void)?
    var beiUngueltigemToken: (() -> Void)?

    private var aufgabe: Task<Void, Never>?

    func start(token: String) {
        stopp()
        aufgabe = Task { [weak self] in
            var wartezeit = 1.0
            while !Task.isCancelled {
                let empfangen = await self?.verbinden(token) ?? nil
                guard let empfangen else { return }          // Token ungültig oder Objekt weg
                wartezeit = empfangen ? 1 : min(15, wartezeit * 2)
                try? await Task.sleep(nanoseconds: UInt64(wartezeit * 1e9))
            }
        }
    }

    func stopp() {
        aufgabe?.cancel()
        aufgabe = nil
    }

    /// true/false: es kamen Daten bzw. keine, nochmals versuchen. nil: Token ungültig.
    private func verbinden(_ token: String) async -> Bool? {
        var anfrage = URLRequest(url: URL(
            string: "wss://dev.pulsoid.net/api/v2/data/real_time?types=heart_rate,ingestion_pause")!)
        anfrage.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let ws = URLSession.shared.webSocketTask(with: anfrage)
        ws.resume()
        var empfangen = false
        return await withTaskCancellationHandler {
            do {
                while !Task.isCancelled {
                    guard case .string(let text) = try await ws.receive() else { continue }
                    switch PulsoidMeldung(text) {
                    case .puls(let bpm):
                        empfangen = true
                        guard !Task.isCancelled else { break }
                        beiPuls?(bpm)
                    case .pause(let bis):
                        beiHinweis?("Pulsoid pausiert die Übertragung bis \(bis).")
                    case nil:
                        break
                    }
                }
            } catch {
                if (ws.response as? HTTPURLResponse)?.statusCode == 401, !Task.isCancelled {
                    beiUngueltigemToken?()
                    return nil
                }
            }
            ws.cancel(with: .goingAway, reason: nil)
            return empfangen
        } onCancel: {
            ws.cancel(with: .goingAway, reason: nil)
        }
    }
}
