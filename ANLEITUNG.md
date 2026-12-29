# PulsTakt

Ablauf: AirPods Pro 3 > Apple Health (auf dem iPhone) > PulsTakt > Beat in den AirPods.
Kein Internet, kein Abo und keine andere App nötig.

## Installieren (Windows)
1. GitHub baut die App bei jeder Änderung: Tab «Actions», neuster grüner Lauf, unten «PulsTakt-IPA» herunterladen und entpacken.
2. iloader von https://github.com/nab138/iloader/releases installieren (iTunes von Apple muss installiert sein).
   Sideloadly geht nicht: Es schaltet die Health-Berechtigung nicht frei.
3. iPhone per Kabel verbinden, in iloader mit der Apple-ID anmelden, «Import IPA» wählen, PulsTakt.ipa öffnen.
   Fehler 503 bei der Anmeldung: in den Einstellungen von iloader einen anderen Anisette-Server wählen.
4. iPhone: Einstellungen > Allgemein > VPN & Geräteverwaltung > der Apple-ID vertrauen. Entwicklermodus an.

Mit einer Gratis-Apple-ID läuft die App 7 Tage und muss danach erneuert werden.

## Laufen
1. AirPods einsetzen, Spotify starten, in PulsTakt auf Start. Beim ersten Mal in Health alles erlauben.
2. Der Puls erscheint nach einigen Sekunden bis etwa einer Minute. Dann Bildschirm sperren.
3. Keine andere Trainings-App gleichzeitig laufen lassen (Strava, Fitness): iOS erlaubt nur ein Training.
4. Läufe ab 3 Minuten werden in Health gespeichert, kürzere Tests nicht.

## Regelung (PulsTakt/TaktRegler.swift)
- Still, solange der Puls passt. Der Takt kommt ab etwa 7 bpm über oder 12 bpm unter dem Ziel und hört wieder auf, wenn es passt. Die ersten 30 s spielt er als Tempo-Hilfe.
- Ist er an, verstellt ein PI-Regler den Takt um höchstens 12 Schritte/min.
- Gehpause, wenn der Puls 15 s lang mehr als 14 über dem Ziel liegt oder dorthin steigt.

## Stehen, Anstiege, Intervalle
- Stehen: Der Bewegungssensor merkt nach etwa 3-4 s, dass du stehst. Der Takt pausiert, die Intervalluhr auch (ausser in der Pause zwischen schnellen Stücken).
- Anstiege: Barometer und Tempo ergeben die Steigung. Ab 4 % wird der Takt langsamer und kommt früher.
- Intervalle: in der App einstellbar. Über dem Abbruch-Puls endet ein schnelles Stück früher.

## Tagesform, Fortschritt, Pausen (PulsTakt/Form.swift)
- Lernt, welcher Puls bei welchem Tempo für dich normal ist. Nach 7 Tagen zählt ein Lauf nur noch halb, so folgt der Normalwert deinem Fortschritt.
- Misst ab dem 4. Lauf in den ersten etwa 7 Minuten (davon 5 min Joggen), wie weit dein Puls heute abweicht, und sagt es an. Hitze, Schlaf, Stress oder ein anderer Platz fürs Handy wirken auch.
- Nach mehr als 4 Tagen ohne Lauf erwartet es einen höheren Puls (nach 14 Tagen etwa 6 bpm). Ab 14 Tagen ist das Ziel für einen Lauf 4 bpm tiefer.
- Liegt der Puls heute mehr als 4 bpm höher als sonst, kommt der Takt 3 bpm früher.

## Neuronales Netz (PulsTakt/PulsNetz.swift)
- 15 Eingänge, darunter Tagesform und erwarteter Zielpuls, 401 Gewichte, sagt den Puls in 40 s voraus.
- Vortrainiert mit 1620 simulierten und 40 echten Läufen. Echte Laufdaten: github.com/rikluost/athlete_hr_predict, MIT-Lizenz, Copyright (c) 2021 Riku.
- Lernt während des Laufs und danach aus deinen letzten 10 Läufen (ab etwa 6 min). Neuere Läufe übt es öfter.
- Benutzt wird, was in deinen letzten 3 Läufen am besten traf: dein Netz, das Startnetz oder ein einfacher Trend.
- Alles bleibt auf dem iPhone. Die Grenzen für Gehpausen werden nicht gelernt.
