# PulsTakt mit Pulsoid

Ablauf: AirPods Pro 3 > Pulsoid (iPhone-App) > Internet > PulsTakt > Beat in den AirPods.
Du brauchst kein Xcode. Alles geht vom Windows-PC aus.

## 1. Pulsoid einrichten
1. Pulsoid auf dem iPhone installieren, Konto erstellen, AirPods Pro 3 auswählen, Start.
2. Test: iPhone sperren, Spotify laufen lassen, nach 5 Minuten auf pulsoid.net prüfen, ob der Puls noch kommt. Wenn nicht: hier stoppen.
3. Die Client-ID ist in der App schon eingetragen. Das Client-Secret brauchst du nicht, gib es niemandem.

## 2. App bauen lassen
1. Auf https://github.com/new ein **öffentliches** Repository «PulsTakt» erstellen.
2. ZIP entpacken. Auf der Repository-Seite «uploading an existing file» wählen und den **Inhalt** des Ordners PulsTakt hineinziehen, auch den Ordner `.github`. Dann «Commit changes».
3. Tab «Actions»: warten, bis «App bauen» grün ist, Lauf öffnen, unten «PulsTakt-IPA» herunterladen und entpacken.
   Ist der Lauf rot: Fehlermeldung kopieren und mir schicken.
   Fehlt die Action, wurde `.github` nicht mit hochgeladen.

## 3. Installieren
1. Sideloadly nur von https://sideloadly.io laden und installieren.
2. iPhone per Kabel verbinden, «Vertrauen» antippen.
3. PulsTakt.ipa in Sideloadly ziehen, Apple-ID eingeben (am besten eine zweite), Start.
4. iPhone: Einstellungen > Allgemein > VPN & Geräteverwaltung > der Apple-ID vertrauen.
5. iPhone: Einstellungen > Datenschutz & Sicherheit > Entwicklermodus einschalten, neu starten.
6. In Sideloadly das automatische Erneuern einschalten.

## 4. Verbinden und laufen
1. PulsTakt: zuerst «Simulation» einschalten und den Beat zu Hause testen.
2. «Mit Pulsoid verbinden», im Browser erlauben, zurück in die App.
3. Vor jedem Lauf: Pulsoid starten, Spotify starten, dann in PulsTakt auf Start. Bildschirm sperren.

Strava nicht gleichzeitig aufzeichnen lassen, das kann die Puls-Messung in Pulsoid stoppen.
Fehlt der Puls (z. B. Funkloch), bleibt der Takt stehen und die App verbindet sich neu.

## Regelung (PulsTakt/TaktRegler.swift)
PI-Regler (kp 0.8, Nachstellzeit 60 s), höchstens 12 Schritte/min um den Grundtakt. Gehpause, wenn der erwartete Puls 15 s lang mehr als 12 über dem Ziel liegt. Nach dem Lauf kannst du ein CSV teilen und die Werte damit anpassen.
