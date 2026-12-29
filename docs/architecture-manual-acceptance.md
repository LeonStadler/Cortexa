# Manuelle Architektur-Abnahme

Stand: 2026-12-29. Diese Anleitung sammelt die noch offenen Abnahmen mit echtem macOS-Start, Hardware, Rechten oder Nutzerinteraktion. Die automatisierten Paket-, Integrations- und ASR-Smokes sind in [architecture-baseline.md](architecture-baseline.md) dokumentiert.

## Aktueller lokaler Test-Build

- Version `0.69.7`, Apple Silicon, mindestens macOS 26.
- DMG `/private/tmp/cortexa-acceptance-build/artifacts/mac/Cortexa-0.69.7.dmg`.
- SHA-256 `f53ccdfbf99258ed18e3b462c25f845b5588ed7a7c535510b02a43454734a084`.
- Lokaler Release-Build aus Commit `0be51d4` von `refactor/architecture-stabilization`. Der temporäre Pfad kann bei Systembereinigung verschwinden. Kein veröffentlichter GitHub-Release.
- Ad-hoc signiert und nicht notarisiert. macOS kann beim ersten Öffnen eine manuelle Freigabe und erneute Berechtigungen verlangen.
- Der DMG enthält kein Sprachmodell. Bestehende Modelle und lokale Daten bleiben beim Ersetzen der App erhalten. Vor Änderungen an persönlichen Daten ein separates Backup anlegen.
- Audio wird in 4.000-Sample-Batches journalisiert. Beim realen Mikrofontest besonders auf die frühere Überlastungsmeldung achten.

Vor Installation lassen sich Image und Prüfsumme prüfen.

```bash
cd /private/tmp/cortexa-acceptance-build/artifacts/mac
shasum -a 256 -c Cortexa-0.69.7.dmg.sha256
hdiutil verify Cortexa-0.69.7.dmg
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
- Für einen ausdrücklich gewünschten Deinstallationstest: vorhandene Diktate und Einstellungen vorher sichern, mindestens je ein Whisper-, Parakeet-/NeMo- und Core-ML-Modell installieren, die Deinstallation starten und prüfen, dass Cortexa sofort selbst beendet wird und der Helfer die Löschung im Hintergrund abschließt. Genau eine Ergebnis-Meldung erscheint nach Abschluss. Zweimaliges schnelles Bestätigen darf keinen zweiten Helfer starten; ein bereits verschobenes App-Bundle gilt als abgeschlossene Deinstallation.
- Im Menüleisten-Popup `⌘Q` auslösen und prüfen, dass es dieselbe Beenden-Pipeline wie der Menüpunkt „Beenden“ aufruft.

### B. First-Run und Modellwahl

- Die bestehende Installation nicht zurücksetzen. Falls ein First-Run-Onboarding geprüft werden soll, dafür ein separates macOS-Testkonto verwenden; nicht den vorhandenen App-Support-Ordner oder Onboarding-Key löschen.
- „Testkonto“ meint einen separaten lokalen macOS-Benutzer. Es ist kein Cortexa-Konto: Ein frisches Benutzerprofil prüft den Erststart, ohne Daten oder Berechtigungen deines normalen macOS-Profils zurückzusetzen.
- Im Testkonto Onboarding, Standardmodell-Download und optional Pro-Modell-Download prüfen. Ein kompatibles, noch nicht installiertes Modell soll ohne Konfliktdialog heruntergeladen werden. Der Dialog „Modell und Einstellungen anpassen“ ist für tatsächliche Konflikte gedacht, etwa eine Sprache, die das Modell nicht unterstützt, oder eine aktive Funktion wie Live-Text, die das Modell nicht kann. Downloadfortschritt und abschließenden Installationsstatus notieren.
- Im Hauptkonto ein installiertes Modell auswählen und Cortexa neu starten. Auswahl und Modellstatus müssen konsistent bleiben.

### C. Berechtigungen, Hotkey und Sleep/Wake

- Mikrofon- und Bedienungshilfenstatus in Cortexa beziehungsweise macOS prüfen; zusätzlich die Menüleisten-Auswahl für Sprache/Modus öffnen.
- Ein kurzes Diktat über den konfigurierten Hotkey starten und stoppen.
- Falls macOS eine Berechtigung erneut verlangt: dem explizit angebotenen Ablauf folgen und notieren, ob Cortexa bereits aktiviert war oder erst aktiviert werden musste. Den Accessibility-Eintrag nicht vorsorglich entfernen.
- Im Einrichtungsassistenten sollen Berechtigungsstatus nur in den vorhandenen Zeilen erscheinen; es gibt keine zusätzliche orange Warnbox. Bei der Mikrofonfreigabe darf das Assistentenfenster nicht dauerhaft hinter dem Finder verschwinden. Es wird keine erzwungene Aktivierung oder zusätzliche Warnansicht erwartet.
- Mikrofon-/Accessibility-Entzug nur in einem separaten Testkonto ausführen. Erwartung: Cortexa zeigt den fehlenden Zugriff klar an und behauptet keine erfolgreiche Aufnahme oder Einfügung.
- Mit beendeter Aufnahme den Mac kurz schlafen legen und aufwecken. Danach Hotkey und neues Diktat prüfen; keine laufende Aufnahme für diesen Schritt verwenden.

### D. Lokales Mikrofon, Modelle und Zustellung

- AI-Nachbearbeitung für diesen Test deaktivieren.
- In TextEdit je einen Durchlauf mit `Finalize Insert` und `Streaming Insert` machen. Pro Durchlauf mindestens 30 Sekunden sprechen; für den Langlauf zusätzlich mindestens zwei Minuten diktieren. Die Menüleiste darf nicht „Audioverarbeitung ist überlastet“ melden.
- Den deutschen Testsatz verwenden. Wenn Englisch oder automatische Spracherkennung im Alltag genutzt werden, einen kurzen zweiten Durchlauf mit dieser Sprache/Option ergänzen.
- `Streaming Insert` und `Finalize Insert` außerdem in Notes und VS Code prüfen; ein Browser-Textfeld ist ein zusätzlicher Zieltest.
- Prüfen, ob die finale Ausgabe den gestreamten Text ersetzt/abschließt und keinen zweiten Text anhängt.
- Fokuswechsel: Diktat in TextEdit beginnen, während der Aufnahme zu einem anderen Textfeld wechseln und stoppen. Cortexa darf nicht ungefragt in das neue Fokusfeld schreiben. Das Ergebnis muss in Verlauf/Vorschau verfügbar bleiben oder entsprechend der konfigurierten Zustelloption angeboten werden.
- Wenn Cortexa in ein Textfeld einfügt, prüfen, ob ein zuvor vorhandener Clipboard-Inhalt wie konfiguriert wiederhergestellt wird.
- Wenn kein Textfeld aktiv ist und „in Zwischenablage kopieren“ greift, bleibt das Transkript in der Zwischenablage. Es wird nicht automatisch zurückgesetzt, da das den einzigen direkt verfügbaren Zugriff auf das diktierte Ergebnis entfernen würde.

### E. Verlauf, Löschen und „Letztes Diktat kopieren“

- Mit genau einem neuen Testdiktat prüfen, dass der Eintrag im Verlauf erscheint.
- Den Testtext einmal über „Letztes Diktat kopieren“ kopieren und in ein temporäres Textfeld einfügen.
- Den letzten Verlaufseintrag löschen.
- Erwartung: Wenn dadurch der Verlauf leer ist, wird „Letztes Diktat kopieren“ deaktiviert. Wenn weitere Einträge verbleiben, bezieht sich die Aktion auf den neuesten verbleibenden Eintrag.
- Bereits vor dem Löschen in die macOS-Zwischenablage kopierter Text darf dort weiterhin liegen. Das Löschen des Verlaufseintrags löscht nicht nachträglich die systemweite Zwischenablage.

### F. Abbruch, Neustart und Wiederaufnahme

- Eine kurze Aufnahme starten und den vorgesehenen Abbruchpfad verwenden. Prüfen, dass abgebrochene Eingabe nicht automatisch zugestellt wird und als wiederherstellbarer Job angeboten wird.
- In TextEdit mit einem kurzen, nicht privaten Testsatz eine neue Aufnahme beginnen und während der Aufnahme `⌘Q` wählen. Erwartet wird ein Dialog mit `Fertigstellen & Beenden`, `Sichern & Beenden` und `Weiterarbeiten`.
- `Weiterarbeiten` wählen: Cortexa darf nicht beenden; die Aufnahme muss weiterlaufen und anschließend normal gestoppt werden können.
- Mit einer neuen kurzen Aufnahme `Fertigstellen & Beenden` wählen. Cortexa muss die normale Finalisierung und konfigurierte Zustellung vor dem Beenden abschließen.
- Mit einer weiteren kurzen Aufnahme `Sichern & Beenden` wählen. Cortexa muss den bestätigten Job lokal sichern, ohne automatische Zustellung. App neu öffnen und prüfen, dass der Job in Recovery sichtbar ist.
- Die Wiederaufnahme für diesen Job ausdrücklich starten. Prüfen, dass das Ergebnis lokal gesichert wird und Cortexa nicht automatisch in das aktuelle Fokusfeld einfügt oder Auto-Send ausführt.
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
   ⌘Q während Aufnahme (alle drei Optionen):
Fehlertext oder weitere Beobachtungen:
```

## Rückmeldung zum Test-Build 0.49.3 (2026-12-09)

Der Nutzer hat eine alte Cortexa-Version mit dem Deinstaller entfernt und anschließend einen früheren Test-DMG installiert. DMG-Auswurf, Onboarding, Mikrofon- und Bedienungshilfenfreigabe verliefen ohne sichtbaren Fehler. Das Standardmodell wurde heruntergeladen und als installiert gemeldet. Die folgenden Tests liefen ohne AI-Nachbearbeitung; aktiv waren leise Eingänge verstärken, Stille entfernen, Störgeräusche filtern (35 %), dynamische Normalisierung und Musik während der Eingabe pausieren. Sie sind keine Abnahme des oben genannten neueren Test-Builds.

- Ein kurzer `Streaming Insert` mit „Cortexa lokaler Abnahmetest, eins zwei drei“ wurde in TextEdit aufgenommen und zugestellt. Das erkannte Ergebnis wich deutlich vom gesprochenen Satz ab (unter anderem „Cortexel, lokale Abnamen …“). Das bestätigt Aufnahme und Zustellung, aber keine ausreichende Erkennungsqualität.
- Ein weiterer Test ohne lokale Einfügung wurde als „Cortexer, lokale Abnahmetest 1, 2, 3“ wiedergegeben, ebenfalls abweichend vom Sollsatz. Die Rückmeldung ordnet diesen Test keinem eindeutigen Pipeline-Modus zu; die Diagnostik enthält zusätzlich einen `Finalize Insert`-Lauf. Deshalb ist die Zuordnung des zweiten Ergebnisses zu `Finalize Insert` nicht bestätigt.
- Die Diagnostik enthält zwei erfolgreiche `Streaming Insert`- und einen erfolgreichen `Finalize Insert`-Abschluss mit History-Speicherung und finaler Einfügung. In den gemeldeten Durchläufen erschien keine Meldung „Audioverarbeitung ist überlastet“.
- Tests über mindestens 30 Sekunden, ein mindestens zweiminütiger Langlauf, ein 23-minütiger Lauf, weitere Ziel-Apps, Sleep/Wake, Fokuswechsel sowie Abbruch/Recovery und die drei `⌘Q`-Optionen wurden noch nicht durchgeführt.

Damit sind Installation, Erststart/Berechtigungen und kurze reale Mikrofon-/Zustellungs-Smokes teilweise bestätigt. Die auffälligen Erkennungsabweichungen und die übrigen noch offenen Schritte verhindern die vollständige manuelle Abnahme. Für einen belastbaren Qualitätsvergleich bitte beim nächsten Lauf Modus, Ziel-App, Dauer und tatsächlichen gesprochenen Satz je Durchlauf getrennt festhalten.

## Rückmeldung zum Nutzerlauf (2026-12-10; App-Version nicht angegeben)

- Ein erzwungenes Beenden während der Aufnahme hinterließ einen als `interrupted` angezeigten Job. Der Nutzer startete die erneute Transkription; der kurze Satz wurde korrekt erkannt. Das ist ein erfolgreicher Recovery-Nachweis für genau diesen Lauf.
- Nach erfolgreicher Verarbeitung meldete die History, dass Audio gemäß Aufbewahrung entfernt wurde und das gespeicherte Transkript weiter mit Snippets und Text-AI bearbeitet werden kann. Das entspricht der aktuellen Standardaufbewahrung: ASR-Audio ist danach nicht erneut verfügbar, der gespeicherte Text bleibt bestehen.
- Nach dem Löschen eines Verlaufseintrags kopierte „Letztes Diktat kopieren“ noch einen Text. Wenn weitere Einträge verbleiben, ist das der neueste verbleibende Verlaufseintrag. Zu prüfen bleibt nur der Fall, in dem der Verlauf tatsächlich leer ist.
- Bei einem Diktat ohne Textfeld wurde ein vorhandener Clipboard-Inhalt nicht wiederhergestellt. Das ist bei aktiviertem Clipboard-Fallback beabsichtigt: Das neue Transkript bleibt für manuelles Einfügen verfügbar.
- Beim Wechsel vom zuerst fokussierten Textfeld zu einem anderen Feld während derselben Aufnahme blieb Cortexa am Startfeld. Das ist die vorgesehene Bindung pro Aufnahme und verhindert, dass ein laufendes Diktat unerwartet in ein neues Feld springt. Ob der beobachtete ChatGPT/TextEdit-Fall dazu gehört, hängt davon ab, welches Feld beim Start fokussiert war.
- Beim Download eines kompatiblen, noch nicht installierten Modells erschien entgegen der erwarteten Regel der Konfliktdialog. Das ist ein bestätigter Fehler und wird in Version 0.49.5 korrigiert.
- Für den Deinstallationslauf ist in der Rückmeldung keine App-Version angegeben. Wiederholte Deinstallationsstarts und das Rennen beim Verschieben desselben Bundles wurden für Version 0.49.4 korrigiert; die vollständige manuelle Wiederholung auf dem aktuellen DMG steht noch aus.
- Das Zurückfallen des Onboarding-Fensters hinter den Finder nach der Mikrofonfreigabe muss erneut praktisch geprüft werden. Der aktuelle Stand holt das Fenster nach der Freigabe nicht automatisch nach vorne; das normale Fensterverhalten soll erhalten bleiben.

## Deinstaller-Retest mit Version 0.49.4 (2026-12-10)

- Mehrfaches Betätigen von „Cortexa vollständig deinstallieren“ beendete Cortexa nicht sichtbar. `⌘Q` funktionierte ebenfalls nicht wie erwartet. Ein späterer Versuch zeigte die Meldung „Cortexa wurde deinstalliert“ erst nach manuellem Beenden über Cortexas Menüleisten-Popup.
- Die erfolgreiche Meldung bestätigt mindestens einen vollständigen Lauf bis zum Verschieben des App-Bundles. Ob bei den früheren Versuchen der Helfer gestartet war und welche Daten-/Modelldateien tatsächlich entfernt wurden, wurde nicht separat geprüft.
- Die Implementierung startet den Helfer separat, lässt ihn auf das Ende des Elternprozesses warten und fordert anschließend AppKit zur Beendigung auf. Der Beenden-Delegate führt regulär asynchrone Lifecycle-Aufräumarbeiten aus; der Helfer kann deshalb auf den Exit warten. Der sichtbare `⌘Q`-Hinweis war nicht an eine tatsächliche Tastenkombination gebunden. Version 0.49.6 ergänzt einen dedizierten Helfer-Übergabepfad und registriert `⌘Q`.
- Noch manuell zu bestätigen: App-Prozess beendet sich ohne Force Quit, nur ein Ergebnisdialog erscheint und Cortexa-Modelle sowie Nutzerdaten werden aus einem separaten Testkonto entfernt.
