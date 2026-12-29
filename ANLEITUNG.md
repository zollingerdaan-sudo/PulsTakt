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
- Still, solange der Puls passt. Der Takt kommt ab etwa 7 bpm über oder 12 bpm unter dem Ziel und hört wieder auf, wenn es passt. Die ersten 30 s spielt er als Tempo-Hilfe.
- Ist er an, verstellt ein PI-Regler den Takt um höchstens 12 Schritte/min.
- Gehpause, wenn der Puls 15 s lang mehr als 14 über dem Ziel liegt oder dorthin steigt.

## Stehen, Anstiege, Intervalle
- Stehen: Der Bewegungssensor merkt nach etwa 3-4 s, dass du stehst. Der Takt pausiert, die Intervalluhr auch (ausser in der Pause zwischen schnellen Stücken).
- Anstiege: Barometer und Tempo ergeben die Steigung. Ab 4 % wird der Takt langsamer und kommt früher.
- Intervalle: in der App einstellbar. Über dem Abbruch-Puls endet ein schnelles Stück früher.

## Neuronales Netz (PulsTakt/PulsNetz.swift)
- 13 Eingänge, 369 Gewichte, sagt den Puls in 40 s voraus.
- Vortrainiert mit 1600 simulierten und 40 echten Läufen. Echte Laufdaten: github.com/rikluost/athlete_hr_predict, MIT-Lizenz, Copyright (c) 2021 Riku.
- Lernt während des Laufs und danach aus deinen letzten 10 Läufen (ab etwa 6 min).
- Benutzt wird, was in deinen letzten 3 Läufen am besten traf: dein Netz, das Startnetz oder ein einfacher Trend.
- Alles bleibt auf dem iPhone. Die Grenzen für Gehpausen werden nicht gelernt.
