# Manuelle Architektur-Abnahme

Stand: 2026-12-09. Diese Anleitung sammelt die noch offenen Abnahmen, die einen echten macOS-Start, Hardware, Rechte oder Nutzerinteraktion benötigen. Sie ergänzt die automatisierten Paket-, Integrations- und ASR-Smokes; sie ersetzt sie nicht.

## Aktueller lokaler Test-Build

- Version: `0.49.3`, Apple Silicon, macOS 26.
- DMG: `artifacts/mac/Cortexa-0.49.3.dmg`.
- Erwartete SHA-256: `b32d60b91961d1d4946ba53577520e5f96abf7b6bf6c267943689d05badd904b`.
- Herkunft: lokaler Test-Build aus `refactor/architecture-foundation-next`; kein veröffentlichter GitHub-Release.
- Signierung: ad-hoc signiert und nicht notarisiert. macOS kann beim ersten Öffnen eine manuelle Freigabe verlangen.
- Inhalt: kein Sprachmodell. Bereits installierte Modelle und lokale App-Daten sollen beim Ersetzen der App erhalten bleiben.
- In dieser Version journalisiert Cortexa Audio in 4.000-Sample-Batches; der Grenzwert für unbestätigtes Audio bleibt eine Sekunde. Bitte den realen Mikrofontest unter Abschnitt C besonders auf die frühere Überlastungsmeldung achten.

Vor Installation lässt sich die Datei im Checkout prüfen:

```bash
cd artifacts/mac
shasum -a 256 -c Cortexa-0.49.3.dmg.sha256
hdiutil verify Cortexa-0.49.3.dmg
```

## Testregeln

1. Keine Cortexa-App-Daten, Modelle oder Berechtigungen zurücksetzen, sofern ein Testschritt dies nicht ausdrücklich verlangt.
2. Für Diktat-Smokes persönliche Inhalte vermeiden und einen eindeutigen, kurzen Testsatz verwenden, zum Beispiel: „Cortexa lokaler Abnahmetest, eins zwei drei.“
3. AI-Nachbearbeitung ausschalten, wenn ein rein lokaler Test gewünscht ist. Die fünf dateibasierten ASR-/Audio-Smokes wurden bereits automatisiert und offline bestanden; dieser Durchlauf prüft die installierte App und das Mikrofon.
4. Pro Schritt Ergebnis, Modell, macOS-Version und gegebenenfalls den genauen Fehlertext notieren. Bei einem Fehler den Job nicht verwerfen, bevor Status und Verlauf dokumentiert wurden.

## Abnahmeschritte

### A. DMG-Installation und Start

- Cortexa vollständig beenden.
- DMG öffnen und `Cortexa.app` nach „Programme“ ziehen; vorhandene App ersetzen.
- DMG auswerfen und die App starten. Eine Gatekeeper-Freigabe nur für genau diesen Test-Build bestätigen.
- Prüfen, dass App und Einstellungen öffnen und kein Fehler zur gebündelten Runtime erscheint, insbesondere nicht `Bundled runtime directory not found`.
- Bestehende Modelle und Einstellungen prüfen; sie sollen nach dem App-Austausch weiter vorhanden sein.

### B. First-Run und Modellwahl

- Die bestehende Installation nicht zurücksetzen. Falls ein First-Run-Onboarding geprüft werden soll, dafür ein separates macOS-Testkonto verwenden; nicht den vorhandenen App-Support-Ordner oder Onboarding-Key löschen.
- Im Testkonto Onboarding, Standardmodell-Download und optional Pro-Modell-Download prüfen. Downloadfortschritt und abschließenden Installationsstatus notieren. Bereits installierte Modelle im Hauptkonto nicht erneut laden.
- Im Hauptkonto ein installiertes Modell auswählen und Cortexa neu starten. Auswahl und Modellstatus müssen konsistent bleiben.

### C. Berechtigungen, Hotkey und Sleep/Wake

- Mikrofon- und Bedienungshilfenstatus in Cortexa beziehungsweise macOS prüfen; zusätzlich die Menüleisten-Auswahl für Sprache/Modus öffnen.
- Ein kurzes Diktat über den konfigurierten Hotkey starten und stoppen.
- Falls macOS eine Berechtigung erneut verlangt: dem explizit angebotenen Ablauf folgen und notieren, ob Cortexa bereits aktiviert war oder erst aktiviert werden musste. Den Accessibility-Eintrag nicht vorsorglich entfernen.
- Mikrofon-/Accessibility-Entzug nur in einem separaten Testkonto ausführen. Erwartung: Cortexa zeigt den fehlenden Zugriff klar an und behauptet keine erfolgreiche Aufnahme oder Einfügung.
- Mit beendeter Aufnahme den Mac kurz schlafen legen und aufwecken. Danach Hotkey und neues Diktat prüfen; keine laufende Aufnahme für diesen Schritt verwenden.

### D. Lokales Mikrofon, Modelle und Zustellung

- AI-Nachbearbeitung für diesen Test deaktivieren.
- In TextEdit je einen Durchlauf mit `Finalize Insert` und `Streaming Insert` machen. Pro Durchlauf mindestens 30 Sekunden sprechen; für den Langlauf zusätzlich mindestens zwei Minuten diktieren. Die Menüleiste darf nicht „Audioverarbeitung ist überlastet“ melden.
- Den deutschen Testsatz verwenden. Wenn Englisch oder automatische Spracherkennung im Alltag genutzt werden, einen kurzen zweiten Durchlauf mit dieser Sprache/Option ergänzen.
- `Streaming Insert` und `Finalize Insert` außerdem in Notes und VS Code prüfen; ein Browser-Textfeld ist ein zusätzlicher Zieltest.
- Prüfen, ob die finale Ausgabe den gestreamten Text ersetzt/abschließt und keinen zweiten Text anhängt.
- Fokuswechsel: Diktat in TextEdit beginnen, während der Aufnahme zu einem anderen Textfeld wechseln und stoppen. Cortexa darf nicht ungefragt in das neue Fokusfeld schreiben. Das Ergebnis muss in Verlauf/Vorschau verfügbar bleiben oder entsprechend der konfigurierten Zustelloption angeboten werden.
- Wenn Clipboard-Zustellung aktiv ist, prüfen, ob der Text wie konfiguriert kopiert und ein zuvor vorhandener Clipboard-Inhalt wie vorgesehen wiederhergestellt wird.

### E. Verlauf, Löschen und „Letztes Diktat kopieren“

- Mit genau einem neuen Testdiktat prüfen, dass der Eintrag im Verlauf erscheint.
- Den Testtext einmal über „Letztes Diktat kopieren“ kopieren und in ein temporäres Textfeld einfügen.
- Den letzten Verlaufseintrag löschen.
- Erwartung: Wenn dadurch der Verlauf leer ist, wird „Letztes Diktat kopieren“ deaktiviert. Wenn weitere Einträge verbleiben, bezieht sich die Aktion auf den neuesten verbleibenden Eintrag.
- Bereits vor dem Löschen in die macOS-Zwischenablage kopierter Text darf dort weiterhin liegen. Das Löschen des Verlaufseintrags löscht nicht nachträglich die systemweite Zwischenablage.

### F. Abbruch, Neustart und Wiederaufnahme

- Eine weitere kurze Aufnahme starten und den vorgesehenen Abbruchpfad verwenden. Prüfen, dass abgebrochene Eingabe nicht automatisch zugestellt wird und als wiederherstellbarer Job angeboten wird.
- App regulär beenden, während ein gespeicherter Job auf Wiederaufnahme wartet. Cortexa neu öffnen und prüfen, dass der Job sichtbar bleibt.
- Wiederaufnahme ausdrücklich auswählen. Prüfen, dass das Ergebnis lokal gesichert wird und keine automatische externe Zustellung oder Auto-Send erfolgt.
- Falls kein sicherer Abbruch-/Wiederaufnahmefall angeboten wird, als „nicht ausführbar“ mit sichtbarem UI-Zustand melden; keinen Prozess-Kill auf laufende persönliche Diktate anwenden.

## Ergebnis zurückmelden

Pro Schritt `Bestanden`, `Fehlgeschlagen` oder `Nicht ausführbar` eintragen. Fehler bitte mit sichtbarem Text und dem gerade ausgeführten Schritt melden. Keine Audiodateien, privaten Diktate, API-Schlüssel oder persönlichen Prompts mitsenden.

```text
Build/DMG-Version:
macOS-Version und Mac-Modell:
A. Installation und Start:
B. First-Run/Modellwahl:
C. Rechte/Hotkey/Sleep-Wake:
D. Lokales Mikrofon/Modelle/Zustellung (Modus, Ziel-App, Dauer):
E. Verlauf/Löschen/Kopieren:
F. Abbruch/Neustart/Wiederaufnahme:
Fehlertext oder weitere Beobachtungen:
```
